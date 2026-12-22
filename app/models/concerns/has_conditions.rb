# frozen_string_literal: true

# Conditions (poison, bonus regeneration, ...) for anything with hitpoints. See docs/conditions.md.
module HasConditions
  extend ActiveSupport::Concern

  included do
    # Named condition_instances because users and realm_locations still have an old, unused `conditions` text[] column
    has_many :condition_instances, class_name: 'Condition', as: :subject, dependent: :delete_all
    has_many :condition_ticks, as: :subject, dependent: :delete_all

    before_validation :settle_before_max_hp_change, on: :update, if: :will_save_change_to_max_hp?
  end

  # Options apply_condition! accepts on top of its keywords (see there)
  CONDITION_OVERRIDES = %i[tick_interval_seconds duration_seconds].freeze

  # Applies a condition to this subject. Due ticks are settled first. What reapplying does depends on the
  # condition type's stacking rule (ConditionTypes): 'stack' adds stacks up to max_stacks, 'refresh' keeps one
  # stack per source, 'unique' keeps one instance whatever the source. Reapplying always restarts the duration,
  # counted from now (or from when the clock paused, in battle) but keeps the next tick where it was, so
  # reapplying quickly can't postpone ticks. Different sources get separate instances (except 'unique').
  # Runs the type's on_apply effects with the stacks just added. Returns the condition.
  # overrides: tick_interval_seconds, duration_seconds (for tests and special cases; new instances only use the interval).
  # It uses the current time, like the other public methods that settle or change conditions (Alice, 2026-12-20).
  def apply_condition!(key, source: nil, source_action: nil, stacks: 1, **overrides)
    apply_condition_at!(Time.current, key, source: source, source_action: source_action, stacks: stacks, **overrides)
  end

  # Internal: apply_condition! at a given time, for an operation that must use one timestamp throughout
  # (ActionResolver, through EffectContext). Everything else calls apply_condition!.
  def apply_condition_at!(now, key, source: nil, source_action: nil, stacks: 1, **overrides)
    raise ArgumentError, "stacks must be an Integer >= 1, got #{stacks.inspect}" unless stacks.is_a?(Integer) && stacks >= 1

    must_be_known_overrides(overrides)

    definition = ConditionTypes.find(key)
    interval = overrides.fetch(:tick_interval_seconds, definition.tick_interval_seconds)
    duration = overrides.fetch(:duration_seconds, definition.duration_seconds)

    with_condition_lock do |locked|
      evaluator = ConditionEvaluator.new(locked, now: now)
      evaluator.evaluate_without_lock!

      scope = locked.condition_instances.where(key: definition.key)
      condition =
        if definition.stacking == 'unique'
          scope.order(:id).first
        else
          scope.find_by(source_type: source&.class&.polymorphic_name, source_id: source&.id)
        end

      if condition.nil?
        added = definition.stacking == 'stack' ? [stacks, definition.max_stacks].min : 1
        condition = scope.new(
          source: source,
          source_action: source_action,
          tick_interval_seconds: interval,
          stacks: added,
          applied_at: now,
          next_tick_at: now + interval.seconds,
          expires_at: duration && now + duration.seconds,
          paused_at: locked.conditions_paused? ? now : nil, # Applied during battle: starts paused
        )
      else
        before = condition.stacks
        condition.stacks = [before + stacks, definition.max_stacks].min if definition.stacking == 'stack'
        added = condition.stacks - before
        frame = condition.paused_at || now
        condition.expires_at = duration && frame + duration.seconds
        condition.source_action = source_action if source_action
      end
      condition.save!

      evaluator.run_event_without_lock!(condition, 'on_apply', event: 'apply', stacks: added) if added.positive?
      condition
    end
  end

  # Removes conditions of a type (from any source, or from one source). Due ticks are settled first,
  # and each removed instance runs its on_expire effects. Returns the number of removed instances.
  def remove_condition!(key, source: :any)
    remove_condition_at!(Time.current, key, source: source)
  end

  # Internal: remove_condition! at a given time (see apply_condition_at!)
  def remove_condition_at!(now, key, source: :any)
    with_condition_lock do |locked|
      evaluator = ConditionEvaluator.new(locked, now: now)
      evaluator.evaluate_without_lock!

      scope = locked.condition_instances.where(key: key.to_s)
      scope = scope.where(source_type: source&.class&.polymorphic_name, source_id: source&.id) unless source == :any
      removed = scope.to_a
      removed.each { |condition| evaluator.run_event_without_lock!(condition, 'on_expire', event: 'remove') }
      Condition.where(id: removed.map(&:id)).delete_all
      removed.size
    end
  end

  # --- while_active effects: queried, never run. Both settle due ticks and expiries first.

  # Sum of every active 'modifier' effect for a stat (attack, defense, hit_chance), each times its stacks.
  # Instances from different sources add up (placeholder; docs/effects.md).
  def condition_modifier(stat)
    active_condition_instances.sum do |condition|
      amounts = condition.effects_for('while_active').select { |e| e['type'] == 'modifier' && e['stat'] == stat.to_s }
      amounts.sum { |e| e['amount'] } * condition.stacks
    end
  end

  # False while a condition with a 'prevent_action' effect is active (e.g. stunned). Settles due ticks first.
  def can_act?
    now = Time.current
    ConditionEvaluator.evaluate!(self, now: now)
    !conditions_prevent_action?(now)
  end

  # True while a condition with a 'prevent_regeneration' effect is active (e.g. bleeding): basic HP
  # regeneration (Regenerates) is stopped. Settles due ticks first.
  def regeneration_blocked?
    active_condition_instances.any? do |condition|
      condition.effects_for('while_active').any? { |e| e['type'] == 'prevent_regeneration' }
    end
  end

  # Settles due ticks and expiries, then returns the conditions still active
  def active_condition_instances
    now = Time.current
    ConditionEvaluator.evaluate!(self, now: now)
    conditions_active_at(now)
  end

  # Read-only: the conditions not expired by `now`, without settling anything (no ticks are written).
  # Takes a time so one operation can use one timestamp throughout (ActionResolver); it defaults to now.
  # Callers that need an exact answer settle first (can_act?, or ActionResolver#execute!).
  def conditions_active_at(now = Time.current)
    condition_instances.reload.reject { |condition| condition.expired?(now) }
  end

  # Read-only variant of !can_act?
  def conditions_prevent_action?(now = Time.current)
    conditions_active_at(now).any? do |condition|
      condition.effects_for('while_active').any? { |e| e['type'] == 'prevent_action' }
    end
  end

  # Applies every condition tick and regeneration due by now and returns a ConditionEvaluator::Result.
  # It always uses the current time (Alice, 2026-12-20); tests move the clock with Timecop.
  def evaluate_conditions!
    ConditionEvaluator.evaluate!(self, now: Time.current)
  end

  # Settles this subject (regeneration and due condition ticks, written) and returns an HpReading.
  # The same work as evaluate_conditions!, for code that wants the HP rather than the evaluation details.
  def settle!
    now = Time.current
    result = ConditionEvaluator.evaluate!(self, now: now)
    HpReading.new(value: result.hp_after, max_hp: self[:max_hp], as_of: now)
  end

  # Locks this subject's row in a transaction and yields a freshly loaded, locked copy. The rows of sources its
  # conditions can write to are locked too, all in one global order (ConditionLocks).
  # Rails' with_lock refuses records with unsaved changes, and User sets defaults in after_initialize,
  # so we lock a separate copy instead. Afterwards this object's hp, regeneration and pause state are synced
  # without marking it dirty.
  SYNCED_AFTER_LOCK = %i[hp hp_regen_settled_at hp_regen_progress conditions_paused_at].freeze

  def with_condition_lock
    ConditionLocks.lock!([self]) do |locked_rows|
      locked = locked_rows.fetch(ConditionLocks.sort_key(self))
      result = yield locked
      SYNCED_AFTER_LOCK.each { |attribute| self[attribute] = locked[attribute] }
      clear_attribute_changes(SYNCED_AFTER_LOCK)
      result
    end
  end

  # --- Battle: the condition clock pauses while the subject is in battle, and each turn counts as one tick.
  # The battle code calls these; a skipped turn (turn timer) should still call tick_conditions_for_turn!.

  def conditions_paused?
    conditions_paused_at.present?
  end

  # Settles everything due up to now, then stops the clock. Conditions applied while paused start paused.
  def pause_conditions!
    now = Time.current
    with_condition_lock do |locked|
      next if locked.conditions_paused?

      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!
      locked.condition_instances.running.update_all(paused_at: now) # rubocop:disable Rails/SkipsModelValidations
      locked.update_columns(conditions_paused_at: now) # rubocop:disable Rails/SkipsModelValidations
    end
  end

  # Restarts the clock: remaining time is pushed back by the time spent paused. Call this whenever a battle
  # ends, including when it is abandoned or the player is dropped for skipping turns.
  # Basic regeneration restarts from now: the time in battle gives none.
  def resume_conditions!
    now = Time.current
    with_condition_lock do |locked|
      next unless locked.conditions_paused?

      locked.update_columns(hp_regen_settled_at: now) # rubocop:disable Rails/SkipsModelValidations

      locked.condition_instances.paused.each do |condition|
        condition.resume!(now)
        condition.save!
      end
      locked.update_columns(conditions_paused_at: nil) # rubocop:disable Rails/SkipsModelValidations
      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!
    end
  end

  # One battle turn: one tick of every paused condition. Returns a ConditionEvaluator::Result.
  def tick_conditions_for_turn!
    ConditionEvaluator.tick_turn!(self, now: Time.current)
  end

  def affected_by?(key)
    condition_instances.exists?(key: key.to_s)
  end

  private

  # The regeneration rate and the HP cap depend on max_hp, so the time until now is settled with the old value
  # (the evaluator works on a freshly loaded copy) before a new one is saved. HP set in the same save is kept.
  # Writes that skip callbacks (update_columns, update_all) or validations skip this too.
  def settle_before_max_hp_change
    new_hp = self[:hp] if will_save_change_to_hp?
    settle!
    self.hp = new_hp unless new_hp.nil?
  end

  # Catches typos, and a time passed in out of habit: these methods always use the current time
  def must_be_known_overrides(overrides)
    unknown = overrides.keys - CONDITION_OVERRIDES
    raise ArgumentError, "unknown options: #{unknown.join(', ')}" if unknown.any?
  end
end
