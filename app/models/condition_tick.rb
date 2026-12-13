# frozen_string_literal: true

# Log entry for one effect result of a condition (e.g. "the dragon took 3 poison damage from Bob's poison").
# `event` is what happened to the condition (tick, apply, expire, remove), `trigger` is the clock (time or turn),
# `result` is the effect result hash, the same shape actions produce. hp_* describe the effect's recipient and
# are nil for effects that don't change HP. Kept after the condition itself is gone, so condition_id may dangle.
class ConditionTick < ApplicationRecord
  belongs_to :subject, polymorphic: true
  belongs_to :source, polymorphic: true, optional: true
  belongs_to :condition, optional: true

  TRIGGERS = %w[time turn].freeze # 'turn' = applied by a battle turn while the clock was paused
  EVENTS = %w[tick apply expire remove].freeze

  validates :condition_key, :due_at, :effect_type, presence: true
  validates :trigger, inclusion: { in: TRIGGERS }
  validates :event, inclusion: { in: EVENTS }

  scope :chronological, -> { order(:due_at, :id) }
end
