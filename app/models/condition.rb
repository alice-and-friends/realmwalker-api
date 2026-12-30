# frozen_string_literal: true

# One active condition instance on a subject (User or Monster spawn), e.g. "poisoned by Bob".
# Conditions are time-based: they tick every tick_interval_seconds until expires_at (nil = permanent).
# What a tick does comes from the condition type's effects (ConditionTypes, docs/effects.md), scaled by stacks.
# Ticks are applied lazily by ConditionEvaluator and every effect result is logged as a ConditionTick.
class Condition < ApplicationRecord
  include ReadableSource

  TIMINGS = %w[time turn].freeze # 'turn' is reserved for stun-style effects and not evaluated yet

  belongs_to :subject, polymorphic: true
  belongs_to :source, polymorphic: true, optional: true # nil for innate conditions such as regeneration
  belongs_to :source_action, class_name: 'Action', optional: true
  belongs_to :battle, optional: true # The ongoing battle it was applied in; cleared or deleted when that ends (Battle#end!)

  validates :key, presence: true
  # Only when it's set: a row whose type was removed later must still be saveable (e.g. when a battle ends)
  validates :key, inclusion: { in: ->(_condition) { ConditionTypes.keys } }, if: -> { new_record? || will_save_change_to_key? }
  validates :timing, inclusion: { in: TIMINGS }
  # Like the key, only when set: a row that is already wrong (see usable?), or has more stacks than a maximum that was
  # lowered later, must still be saveable
  validates :tick_interval_seconds, numericality: { only_integer: true, greater_than: 0 }, if: :will_save_change_to_tick_interval_seconds?
  validates :stacks, numericality: { only_integer: true, greater_than_or_equal_to: 1 }, if: :will_save_change_to_stacks?
  validate :stacks_within_max, if: :will_save_change_to_stacks?
  validates :applied_at, :next_tick_at, presence: true
  validate :must_expire_after_being_applied

  scope :permanent, -> { where(expires_at: nil) }
  scope :running, -> { where(paused_at: nil) }
  scope :paused, -> { where.not(paused_at: nil) }
  # Running conditions that have a tick due or have expired. Paused conditions are never due by time.
  scope :due, ->(now = Time.current) { running.where('next_tick_at <= :now OR expires_at <= :now', now: now) }

  def definition
    ConditionTypes.find(key)
  end

  # False if the type was renamed or removed in code while this row was active. Such a condition does nothing and
  # stays in the table, so it can be migrated; settling runs on every API request and must not fail on it.
  def known_type?
    ConditionTypes.find(key)
    true
  rescue ConditionTypes::UnknownConditionType
    ConditionTypes.report_unknown(key)
    false
  end

  # False if it can't be worked out what this does: its type is unknown, or its numbers are impossible (only possible if
  # they were written past the validations). Such a condition does nothing, never expires and is reported. Its ticks could
  # otherwise raise or go on forever, on every request.
  # More stacks than the maximum are reported too, but they count: damage is never dropped if it can be worked out.
  def usable?
    return false unless known_type?

    unless possible_numbers?
      StoredProblems.report("condition #{id} numbers", "(#{key}) has impossible numbers, skipped: #{attributes.slice('stacks', 'tick_interval_seconds', 'next_tick_at', 'expires_at')}", self)
      return false
    end

    if stacks > definition.max_stacks
      StoredProblems.report("condition #{id} stacks", "(#{key}) has #{stacks} stacks, more than the maximum of #{definition.max_stacks}. They all count", self)
    end
    true
  end

  def name
    known_type? ? definition.name : key.to_s.humanize
  end

  def harmful?
    known_type? && definition.harmful?
  end

  def damage_type
    definition.damage_type if known_type?
  end

  def effects_for(trigger)
    usable? ? definition.effects_for(trigger) : []
  end

  # What one tick takes from whoever has it, with their resistance, before the limit at 0 HP
  def damage_per_tick(protection = subject.damage_protection)
    effects = effects_for('on_tick').select { |effect| effect['type'] == 'damage' && effect.fetch('on', 'self') == 'self' }
    effects.sum { |effect| protection.reduce(effect['amount'] * stacks, effect['damage_type']) }
  end

  # True if basic HP regeneration (Regenerates) stops while this is active, e.g. bleeding
  def blocks_regeneration?
    effects_for('while_active').any? { |effect| effect['type'] == 'prevent_regeneration' }
  end

  # What happens to it when the battle it was applied in ends. An unknown type follows the default rule.
  def battle_end_rule
    known_type? ? definition.battle_end_rule(subject) : ConditionTypes::DEFAULT_BATTLE_END.fetch(ConditionTypes.battle_side(subject))
  end

  def permanent?
    expires_at.nil?
  end

  def tick_interval
    tick_interval_seconds.seconds
  end

  def paused?
    paused_at.present?
  end

  # False once the last tick before expiry has been applied (the row then lingers until expires_at)
  def ticks_remaining?
    expires_at.nil? || next_tick_at <= expires_at
  end

  # How many ticks it still has: the battle turns it lasts, in battle. nil = permanent.
  def ticks_left
    return if permanent?
    return 0 unless usable? && ticks_remaining?

    ((expires_at - next_tick_at) / tick_interval_seconds).floor + 1
  end

  # A tick is due by time if the condition is running, its time has come and it hadn't expired by then
  def tick_due?(now)
    timing == 'time' && !paused? && next_tick_at <= now && ticks_remaining?
  end

  # Paused conditions don't expire by the clock; in battle they run out by turns (ticks_remaining?)
  def expired?(now)
    !paused? && expires_at.acts_like?(:time) && expires_at <= now
  end

  # When settling next does something with this condition by time: its next tick that has effects, or its expiry.
  # nil if never: paused, permanent without tick effects, or a type that no longer exists (settling skips those).
  def next_change_at
    return if paused? || !usable?

    ticks = timing == 'time' && ticks_remaining? && effects_for('on_tick').any?
    [(next_tick_at if ticks), expires_at].compact.min
  end

  # Marks the next tick as done and schedules the one after it
  def advance_tick!
    self.last_ticked_at = next_tick_at
    self.next_tick_at = next_tick_at + tick_interval
  end

  # Uses up one tick for a battle turn, while the clock stands still. The tick comes off the end: the expiry moves one
  # interval closer, and the time left until the next tick stays what it was at the pause. Moving next_tick_at instead
  # would delay the first tick after the battle by an interval for every turn played.
  def use_tick_for_turn!(now)
    self.last_ticked_at = now
    self.expires_at -= tick_interval if expires_at.present?
  end

  # Restarts the clock after a pause. Everything still ahead is pushed back by the time spent paused,
  # so ticks consumed by battle turns stay consumed and the time left until the next tick is kept.
  def resume!(now)
    return unless paused?

    paused_for = now - paused_at
    self.next_tick_at = next_tick_at + paused_for
    self.expires_at = expires_at + paused_for if expires_at.present?
    self.paused_at = nil
  end

  # Time left on its own clock (which stands still while paused). nil = permanent.
  def time_left(now)
    expires_at && (expires_at - (paused_at || now))
  end

  # Up to the maximum, but never fewer than it has (see usable?)
  # max: a lower maximum than the type's. Stacks that are already there stay.
  def stacks_after_adding(added, max: nil)
    [stacks, [stacks + added, max, definition.max_stacks].compact.min].max
  end

  # Takes over another instance of the same condition: adds its stacks and keeps the longest time left
  def absorb!(other, now)
    self.stacks = stacks_after_adding(other.stacks) if known_type? && definition.stacking == 'stack'
    left = [time_left(now), other.time_left(now)]
    self.expires_at = left.include?(nil) ? nil : (paused_at || now) + left.max
    other.destroy!
    save!
  end

  # Skips every due tick up to now (or expiry) without applying them.
  # Used when ticks would change nothing, e.g. regeneration at full HP.
  def fast_forward!(now)
    limit = expires_at.present? && expires_at < now ? expires_at : now
    return if next_tick_at > limit

    skipped = ((limit - next_tick_at) / tick_interval_seconds).floor + 1
    self.next_tick_at = next_tick_at + (skipped * tick_interval_seconds).seconds
    self.last_ticked_at = next_tick_at - tick_interval
  end

  private

  def possible_numbers?
    tick_interval_seconds.to_i.positive? && stacks.to_i.positive? &&
      next_tick_at.acts_like?(:time) && (expires_at.nil? || expires_at.acts_like?(:time)) # Not 'infinity'
  end

  def stacks_within_max
    return unless ConditionTypes.valid?(key) && stacks.is_a?(Integer)

    errors.add(:stacks, "can't be more than #{definition.max_stacks}") if stacks > definition.max_stacks
  end

  def must_expire_after_being_applied
    return unless expires_at.acts_like?(:time) && applied_at.acts_like?(:time)

    errors.add(:expires_at, 'must be after applied_at') if expires_at <= applied_at
  end
end
