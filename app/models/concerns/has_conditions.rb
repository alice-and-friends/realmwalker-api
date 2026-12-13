# frozen_string_literal: true

# Conditions (poison, regeneration, ...) for anything with hitpoints. See docs/conditions.md.
module HasConditions
  extend ActiveSupport::Concern

  included do
    # Named condition_instances because users and realm_locations still have an old, unused `conditions` text[] column
    has_many :condition_instances, class_name: 'Condition', as: :subject, dependent: :delete_all
    has_many :condition_ticks, as: :subject, dependent: :delete_all
  end

  # Applies a condition to this subject. Due ticks are settled first.
  # Reapplying the same condition from the same source REFRESHES it (new duration and values, stacks unchanged).
  # That is a reversible default; stack vs. refresh is still an open decision (docs/conditions.md).
  # Different sources always get separate instances.
  def apply_condition!(key, source: nil, source_action: nil, now: Time.current, **overrides)
    definition = ConditionTypes.find(key)
    values = definition.slice(:hp_per_tick, :tick_interval_seconds, :duration_seconds).merge(overrides)

    with_condition_lock do |locked|
      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!

      condition = locked.condition_instances.find_or_initialize_by(
        key: key.to_s,
        source_type: source&.class&.polymorphic_name,
        source_id: source&.id,
      )
      condition.assign_attributes(
        source_action: source_action,
        hp_per_tick: values[:hp_per_tick],
        tick_interval_seconds: values[:tick_interval_seconds],
        applied_at: now,
        next_tick_at: now + values[:tick_interval_seconds].seconds,
        expires_at: values[:duration_seconds] && now + values[:duration_seconds].seconds,
        paused_at: locked.conditions_paused_at.present? ? now : nil, # Applied during battle: starts paused
      )
      condition.save!
      condition
    end
  end

  # Removes conditions of a type (from any source, or from one source). Due ticks are settled first.
  # Returns the number of removed instances.
  def remove_condition!(key, source: :any, now: Time.current)
    with_condition_lock do |locked|
      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!

      scope = locked.condition_instances.where(key: key.to_s)
      scope = scope.where(source_type: source&.class&.polymorphic_name, source_id: source&.id) unless source == :any
      scope.delete_all
    end
  end

  # Applies every condition tick that is due by `now` and returns a ConditionEvaluator::Result
  def evaluate_conditions!(now: Time.current)
    ConditionEvaluator.evaluate!(self, now: now)
  end

  # Locks this subject's row in a transaction and yields a freshly loaded, locked copy.
  # Rails' with_lock refuses records with unsaved changes, and User sets defaults in after_initialize,
  # so we lock a separate copy instead. Afterwards this object's hp and pause state are synced without marking it dirty.
  def with_condition_lock
    self.class.transaction do
      locked = self.class.lock.find(id)
      result = yield locked
      self.hp = locked.hp
      self.conditions_paused_at = locked.conditions_paused_at
      clear_attribute_changes(%i[hp conditions_paused_at])
      result
    end
  end

  # --- Battle: the condition clock pauses while the subject is in battle, and each turn counts as one tick.
  # The battle code calls these; a skipped turn (turn timer) should still call tick_conditions_for_turn!.

  def conditions_paused?
    conditions_paused_at.present?
  end

  # Settles everything due up to now, then stops the clock. Conditions applied while paused start paused.
  def pause_conditions!(now: Time.current)
    with_condition_lock do |locked|
      next if locked.conditions_paused?

      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!
      locked.condition_instances.running.update_all(paused_at: now) # rubocop:disable Rails/SkipsModelValidations
      locked.update_columns(conditions_paused_at: now) # rubocop:disable Rails/SkipsModelValidations
    end
  end

  # Restarts the clock: remaining time is pushed back by the time spent paused. Call this whenever a battle
  # ends, including when it is abandoned or the player is dropped for skipping turns.
  def resume_conditions!(now: Time.current)
    with_condition_lock do |locked|
      next unless locked.conditions_paused?

      locked.condition_instances.paused.each do |condition|
        condition.resume!(now)
        condition.save!
      end
      locked.update_columns(conditions_paused_at: nil) # rubocop:disable Rails/SkipsModelValidations
      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!
    end
  end

  # One battle turn: one tick of every paused condition. Returns a ConditionEvaluator::Result.
  def tick_conditions_for_turn!(now: Time.current)
    ConditionEvaluator.tick_turn!(self, now: now)
  end

  def affected_by?(key)
    condition_instances.exists?(key: key.to_s)
  end
end
