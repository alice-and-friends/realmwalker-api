# frozen_string_literal: true

# Applies every condition tick that is due for one subject (User or Dungeon), lazily.
#
# Conditions are time-based, so instead of a background job ticking every player, we evaluate a subject
# whenever it is read or acts. Due ticks from all of its conditions are applied in time order (ties by
# condition id), HP is capped between 0 and max_hp, each tick that changed HP is logged as a ConditionTick,
# and expired conditions are removed. Evaluating twice for the same `now` changes nothing.
#
# Reaching 0 HP is only reported (Result#reached_zero). What it means outside battle is an open decision
# (docs/conditions.md), so nothing dies here yet.
class ConditionEvaluator
  MAX_TICKS_PER_EVALUATION = 10_000 # Safety net; fast-forwarding normally keeps this far lower

  Result = Struct.new(:ticks, :expired, :hp_before, :hp_after, :reached_zero, keyword_init: true) do
    def changed?
      ticks.any? || expired.any?
    end
  end

  def self.evaluate!(subject, now: Time.current)
    new(subject, now: now).evaluate!
  end

  # One battle turn = one tick of every paused condition (see #tick_turn_without_lock!)
  def self.tick_turn!(subject, now: Time.current)
    new(subject, now: now).tick_turn!
  end

  def initialize(subject, now: Time.current)
    @subject = subject
    @now = now
  end

  # Locks the subject row, then evaluates
  def evaluate!
    @subject.with_condition_lock do |locked_subject|
      self.class.new(locked_subject, now: @now).evaluate_without_lock!
    end
  end

  def tick_turn!
    @subject.with_condition_lock do |locked_subject|
      self.class.new(locked_subject, now: @now).tick_turn_without_lock!
    end
  end

  # While the subject is in battle its conditions are paused, and each battle turn applies exactly one tick
  # of every paused, time-based condition that has ticks left, in the order they were applied.
  # Ticks are logged with trigger 'turn' and due_at = now. A condition whose last tick was used up is removed.
  # Running (unpaused) conditions are not touched, so calling this outside battle does nothing.
  def tick_turn_without_lock!
    conditions = @subject.condition_instances.paused.where(timing: 'time').order(:id).to_a
    hp = hp_before = current_hp
    ticks = []

    conditions.select(&:ticks_remaining?).each do |condition|
      new_hp = (hp + condition.hp_change_per_tick).clamp(0, max_hp)
      ticks << build_tick(condition, hp, new_hp, due_at: @now, trigger: 'turn') if new_hp != hp
      hp = new_hp
      condition.advance_tick!
    end

    expired = conditions.reject(&:ticks_remaining?)
    persist!(conditions - expired, expired, ticks, hp_before, hp)

    Result.new(
      ticks: ticks,
      expired: expired,
      hp_before: hp_before,
      hp_after: hp,
      reached_zero: hp.zero? && ticks.any? { |tick| tick.hp_delta.negative? },
    )
  end

  # For callers that already hold the subject's lock (e.g. HasConditions#apply_condition!)
  def evaluate_without_lock!
    conditions = @subject.condition_instances.due(@now).order(:id).to_a
    hp = current_hp
    return Result.new(ticks: [], expired: [], hp_before: hp, hp_after: hp, reached_zero: false) if conditions.empty?

    hp_before = hp
    ticks = []
    tick_count = 0

    loop do
      due = conditions.select { |condition| condition.tick_due?(@now) }
      break if due.empty?

      # Nothing would change (e.g. regeneration at full HP, poison at 0 HP): skip ahead instead of looping
      if nothing_would_change?(due, hp)
        due.each { |condition| condition.fast_forward!(@now) }
        next
      end

      condition = due.min_by { |c| [c.next_tick_at, c.id] }
      new_hp = (hp + condition.hp_change_per_tick).clamp(0, max_hp)
      ticks << build_tick(condition, hp, new_hp) if new_hp != hp
      hp = new_hp
      condition.advance_tick!

      tick_count += 1
      raise "ConditionEvaluator: more than #{MAX_TICKS_PER_EVALUATION} ticks for #{@subject.class.name} #{@subject.id}" if tick_count > MAX_TICKS_PER_EVALUATION
    end

    expired = conditions.select { |condition| condition.expired?(@now) }
    persist!(conditions - expired, expired, ticks, hp_before, hp)

    Result.new(
      ticks: ticks,
      expired: expired,
      hp_before: hp_before,
      hp_after: hp,
      reached_zero: hp.zero? && ticks.any? { |tick| tick.hp_delta.negative? },
    )
  end

  private

  def current_hp
    (@subject.hp || max_hp).to_i
  end

  def max_hp
    @subject.max_hp.to_i
  end

  def nothing_would_change?(due, hp)
    (hp >= max_hp && due.all? { |c| c.hp_change_per_tick >= 0 }) ||
      (hp <= 0 && due.all? { |c| c.hp_change_per_tick <= 0 })
  end

  def build_tick(condition, hp_before, hp_after, due_at: condition.next_tick_at, trigger: 'time')
    intended = condition.hp_change_per_tick
    applied = hp_after - hp_before
    ConditionTick.new(
      subject: @subject,
      condition_id: condition.id,
      condition_key: condition.key,
      source_type: condition.source_type,
      source_id: condition.source_id,
      due_at: due_at,
      trigger: trigger,
      hp_before: hp_before,
      hp_delta: applied,
      hp_after: hp_after,
      overkill: intended.negative? ? (applied - intended) : 0,
      overheal: intended.positive? ? (intended - applied) : 0,
    )
  end

  def persist!(remaining, expired, ticks, hp_before, hp_after)
    remaining.each { |condition| condition.save! if condition.changed? }
    Condition.where(id: expired.map(&:id)).delete_all if expired.any?
    ticks.each(&:save!)
    @subject.update_columns(hp: hp_after) if hp_after != hp_before # rubocop:disable Rails/SkipsModelValidations
  end
end
