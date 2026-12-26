# frozen_string_literal: true

# Guards against reading stored HP that hasn't been settled (Alice, 2026-12-22: "reviewers' direction").
#
# HP is stored. Regeneration and condition ticks are only written when a subject is settled (its conditions
# evaluated), so a plain read of the column can be out of date. Inside a tracked scope (every API request, and
# any job wrapped in HpSettlement.track), this registry records which rows were settled, as [base class, id].
# Reading `hp` on a row that wasn't settled in that scope raises UnsettledRead in development and test, and in
# production reports to Sentry and returns the stored value. Outside a tracked scope (scripts, migrations) there
# is no guard; the Rails console prints a warning instead (HpConsoleWarning). See docs/conditions.md, "Where HP is settled".
class HpSettlement < ActiveSupport::CurrentAttributes
  class UnsettledRead < StandardError; end

  attribute :settled_keys # nil outside a tracked scope

  # Enrolled in the open transaction like a saved record would be. When a transaction (or savepoint) commits,
  # Rails hands its records to the parent, so a rollback at any level around the settling takes the key back.
  class RollbackEntry
    def initialize(keys, key)
      @keys = keys
      @key = key
    end

    def rolledback!(**)
      @keys.delete(@key)
    end

    def trigger_transactional_callbacks?
      true
    end

    def before_committed!(*); end

    def committed!(**); end
  end

  class << self
    # Runs the block as a tracked scope. Nested calls join the outer scope.
    def track(&block)
      return yield if tracking?

      set(settled_keys: Set.new, &block)
    end

    def tracking?
      !settled_keys.nil?
    end

    def key_for(subject)
      [subject.class.base_class.name, subject.id.to_s]
    end

    # The settled HP is only real once its transaction commits, e.g. a refused action rolls it back. So the key is
    # dropped again on rollback, unless the row was already settled before (that settling still stands).
    def settled!(subject)
      return unless tracking? && subject.id

      key = key_for(subject)
      return unless settled_keys.add?(key)

      connection = subject.class.connection
      connection.add_transaction_record(RollbackEntry.new(settled_keys, key)) if connection.transaction_open?
    end

    def settled?(subject)
      !tracking? || subject.new_record? || settled_keys.include?(key_for(subject))
    end

    # Called by the public hp reader
    def check_read!(subject)
      return HpConsoleWarning.check(subject) if !tracking? && HpConsoleWarning.enabled?
      return if settled?(subject)

      message = "#{subject.class.name} #{subject.id}: hp read before it was settled in this request or job " \
                '(call settle! first, or settle it where the request loads it)'
      raise UnsettledRead, message unless Rails.env.production?

      Rails.logger.error(message) # SentryLogger forwards errors to Sentry
    end

    # Settles many subjects. One query finds which have conditions; those with no conditions and no regeneration
    # can't change over time, so they are only marked as settled. The rest are settled one by one, each under its
    # own lock, so the cost grows with the subjects that can change, not with the list. Returns the subjects.
    def settle_all(subjects)
      subjects = subjects.compact
      return subjects if subjects.empty?

      with_conditions = Condition.where(subject: subjects).distinct.pluck(:subject_type, :subject_id)
                                 .map { |type, id| [type, id.to_s] }.to_set
      subjects.each do |subject|
        if with_conditions.include?(key_for(subject)) || subject.regeneration_per_hour.to_f.positive?
          subject.settle!
        else
          settled!(subject)
        end
      end
    end
  end
end
