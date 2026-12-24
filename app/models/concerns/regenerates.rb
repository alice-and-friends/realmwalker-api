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

  # HP per hour, may be fractional. Subjects override this; nothing regenerates by default.
  def regeneration_per_hour
    0.0
  end
end
