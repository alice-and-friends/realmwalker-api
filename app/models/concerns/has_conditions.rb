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
  # so we lock a separate copy instead. Afterwards this object's hp is synced without marking it dirty.
  def with_condition_lock
    self.class.transaction do
      locked = self.class.lock.find(id)
      result = yield locked
      self.hp = locked.hp
      clear_attribute_changes([:hp])
      result
    end
  end

  def affected_by?(key)
    condition_instances.exists?(key: key.to_s)
  end
end
