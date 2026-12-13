# frozen_string_literal: true

# One active condition instance on a subject (User or Dungeon), e.g. "poisoned by Bob".
# Conditions are time-based: they tick every tick_interval_seconds until expires_at (nil = permanent).
# Ticks are applied lazily by ConditionEvaluator and logged as ConditionTicks.
class Condition < ApplicationRecord
  TIMINGS = %w[time turn].freeze # 'turn' is reserved for stun-style effects and not evaluated yet

  belongs_to :subject, polymorphic: true
  belongs_to :source, polymorphic: true, optional: true # nil for innate conditions such as regeneration
  belongs_to :source_action, class_name: 'Action', optional: true

  validates :key, presence: true, inclusion: { in: ->(_condition) { ConditionTypes.keys } }
  validates :timing, inclusion: { in: TIMINGS }
  validates :tick_interval_seconds, numericality: { only_integer: true, greater_than: 0 }
  validates :hp_per_tick, numericality: { only_integer: true }
  validates :stacks, numericality: { only_integer: true, greater_than_or_equal_to: 1 }
  validates :applied_at, :next_tick_at, presence: true
  validate :must_expire_after_being_applied

  scope :permanent, -> { where(expires_at: nil) }
  scope :due, ->(now = Time.current) { where('next_tick_at <= :now OR expires_at <= :now', now: now) }

  def definition
    ConditionTypes.find(key)
  end

  def name
    definition[:name]
  end

  def harmful?
    definition[:harmful]
  end

  def permanent?
    expires_at.nil?
  end

  def tick_interval
    tick_interval_seconds.seconds
  end

  # HP change for one tick, before capping
  def hp_change_per_tick
    hp_per_tick * stacks
  end

  # A tick is due if its time has come and the condition hadn't expired by then
  def tick_due?(now)
    timing == 'time' && next_tick_at <= now && (expires_at.nil? || next_tick_at <= expires_at)
  end

  def expired?(now)
    expires_at.present? && expires_at <= now
  end

  # Marks the next tick as done and schedules the one after it
  def advance_tick!
    self.last_ticked_at = next_tick_at
    self.next_tick_at = next_tick_at + tick_interval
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

  def must_expire_after_being_applied
    return if expires_at.nil? || applied_at.nil?

    errors.add(:expires_at, 'must be after applied_at') if expires_at <= applied_at
  end
end
