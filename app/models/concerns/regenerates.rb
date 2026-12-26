# frozen_string_literal: true

# Basic HP regeneration. It is part of HP, not a condition (Alice, 2026-12-13): ConditionEvaluator accrues it
# lazily whenever conditions are evaluated, interleaved in time order with condition ticks. See docs/conditions.md.
#
# Rules: no regeneration while the condition clock is paused (in battle), at 0 HP (it never revives),
# while a 'prevent_regeneration' condition is active (e.g. bleeding), or at max HP (nothing is banked).
# Fractions of a point carry over in hp_regen_progress; hp_regen_settled_at is when it was last settled.
#
# The 'regeneration' condition is separate: bonus regeneration on top of this (e.g. a potion).
module Regenerates
  extend ActiveSupport::Concern

  # PLACEHOLDER, Tibia baseline (Alice, 2026-12-24): a player regenerates from 0 to full HP in this many minutes,
  # i.e. 1 HP every 6 seconds at 100 max HP
  PLAYER_MINUTES_TO_FULL_HP = 10

  # How far ahead #hp_report looks for a death. Also keeps a long or permanent condition from needing endless ticks.
  DEATH_FORECAST_LIMIT = 1.hour

  # HP per hour, may be fractional. Subjects override this; nothing regenerates by default.
  def regeneration_per_hour
    0.0
  end

  # HP for a client that shows it between requests (GET /users/me). Settle first: it reads the guarded `hp`, and
  # describes the moment it was last settled. It writes nothing. Seconds are relative, so client clocks don't matter.
  # - regen_per_hour: the rate in effect right now, 0 when a rule above stops it (not the subject's normal rate)
  # - progress: the fraction (0 to 1) towards the next point
  # - next_change_in_seconds: when a condition next ticks or expires, so the client knows when to ask again.
  #   nil if none will. Basic regeneration isn't counted: the client can predict that itself.
  # - dies_in_seconds: when the running conditions take HP to 0 if nothing else happens, regeneration included.
  #   nil if they won't (within DEATH_FORECAST_LIMIT), in battle, and at 0 HP
  def hp_report
    running = conditions_active_at(hp_regen_settled_at || Time.current).reject(&:paused?)
    {
      current: hp,
      max: max_hp,
      regen_per_hour: effective_regeneration_per_hour(running),
      progress: hp.between?(1, max_hp - 1) ? hp_regen_progress.to_f : 0.0, # Settling resets it at 0 and max HP
      next_change_in_seconds: seconds_until_next_change(running),
      dies_in_seconds: seconds_until_death(running),
    }
  end

  private

  # The same rules as ConditionEvaluator#accrue_regeneration_to and #accrue_regeneration
  def effective_regeneration_per_hour(running_conditions)
    return 0.0 if conditions_paused? || hp <= 0 || hp >= max_hp
    return 0.0 if running_conditions.any?(&:blocks_regeneration?)

    regeneration_per_hour.to_f
  end

  # Rounded up, so the change is due once this many seconds have passed. 0 if it became due after settling.
  def seconds_until_next_change(running_conditions)
    next_change_at = running_conditions.filter_map(&:next_change_at).min
    next_change_at && [(next_change_at - Time.current).ceil, 0].max
  end

  # Runs the evaluator ahead to when the last condition that does damage is over, without writing anything
  def seconds_until_death(running_conditions)
    return if conditions_paused? || hp <= 0
    damaging = running_conditions.select { |condition| damaging?(condition) } # Not those with impossible numbers
    return if damaging.empty?

    now = Time.current
    limit = now + DEATH_FORECAST_LIMIT
    over_at = damaging.map { |condition| condition.expires_at || limit }.max
    ticks = ConditionEvaluator.preview(self, now: [over_at, limit].min)&.ticks.to_a
    fatal = ticks.find { |tick| tick.hp_after&.zero? && tick.result['recipient_id'] == id }
    fatal && [(fatal.due_at - now).ceil, 0].max
  end

  def damaging?(condition)
    %w[on_tick on_expire].any? { |trigger| condition.effects_for(trigger).any? { |effect| effect['type'] == 'damage' } }
  end
end
