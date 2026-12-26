# frozen_string_literal: true

# Row locks for condition evaluation and actions, taken up front in one global order (class, then id).
#
# Evaluating a subject writes its own row, and the rows of the sources of its conditions when a condition type
# has effects on its 'source' (e.g. a life drain heals whoever applied it). If those rows were locked as they
# are written, two evaluations that drain each other would lock in opposite orders and deadlock. So every row
# an evaluation or action may write is locked first, sorted, before anything is read for writing.
module ConditionLocks
  MAX_ATTEMPTS = 3

  class SetChanged < StandardError; end

  module_function

  def sort_key(entity)
    [entity.class.base_class.name, entity.id.to_s]
  end

  # The subjects plus the sources their conditions can write to, without duplicates
  def writable_entities(subjects)
    subjects.compact.flat_map { |subject| [subject] + writable_sources(subject) }.uniq { |entity| sort_key(entity) }
  end

  # Sources of this subject's conditions whose type has run effects on 'source'
  def writable_sources(subject)
    return [] unless subject.respond_to?(:conditions)

    # Not includes(:source): that raises for all of them if one has a source of an unknown class (ReadableSource)
    subject.conditions.where.not(source_id: nil).select { |condition| writes_source?(condition) }
           .filter_map(&:source).select { |source| source.respond_to?(:max_hp) }
  end

  def writes_source?(condition)
    Effects::RUN_TRIGGERS.any? do |trigger|
      condition.effects_for(trigger).any? { |effect| effect.stringify_keys.fetch('on', 'self') == 'source' }
    end
  end

  # Locks the subjects and their writable sources in global order and returns locked copies by sort key.
  # The set is read before locking, so a condition applied in between can add a source. Then, at the top
  # level, the transaction is rolled back and retried; nested inside another transaction (which already holds
  # its own locks in order) the extra rows are locked after the others, sorted among themselves.
  def lock!(subjects)
    attempts = 0
    begin
      attempts += 1
      nested = ActiveRecord::Base.connection.transaction_open?
      ActiveRecord::Base.transaction do
        locked = lock_sorted(writable_entities(subjects), {})
        locked_subjects = subjects.compact.map { |subject| locked.fetch(sort_key(subject)) }
        missing = writable_entities(locked_subjects).reject { |entity| locked.key?(sort_key(entity)) }
        if missing.any?
          raise SetChanged if !nested && attempts < MAX_ATTEMPTS

          lock_sorted(missing, locked)
        end
        yield locked
      end
    rescue SetChanged
      retry
    end
  end

  # For a caller that already runs a transaction and keeps the locks to its end (ActionResolver#execute!).
  # It can't retry, so a source added between reading and locking is locked last.
  def lock_in_transaction!(subjects)
    raise ArgumentError, 'call inside a transaction' unless ActiveRecord::Base.connection.transaction_open?

    locked = lock_sorted(writable_entities(subjects), {})
    locked_subjects = subjects.compact.map { |subject| locked.fetch(sort_key(subject)) }
    lock_sorted(writable_entities(locked_subjects).reject { |entity| locked.key?(sort_key(entity)) }, locked)
  end

  def lock_sorted(entities, locked)
    entities.sort_by { |entity| sort_key(entity) }.each do |entity|
      locked[sort_key(entity)] ||= entity.class.base_class.lock.find(entity.id)
    end
    # A request caches what it reads until it writes something. What it read before it waited for these locks can be
    # outdated now, so nothing after this may come from that cache.
    ActiveRecord::Base.connection.clear_query_cache
    locked
  end
end
