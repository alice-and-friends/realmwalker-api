# frozen_string_literal: true

# Log entry for one applied condition tick (e.g. "the dragon took 5 poison damage from Bob's poison").
# Kept after the condition itself expires, so condition_id may point to a deleted row.
class ConditionTick < ApplicationRecord
  belongs_to :subject, polymorphic: true
  belongs_to :source, polymorphic: true, optional: true
  belongs_to :condition, optional: true

  TRIGGERS = %w[time turn].freeze # 'turn' = applied by a battle turn while the clock was paused

  validates :condition_key, :due_at, :hp_before, :hp_delta, :hp_after, presence: true
  validates :trigger, inclusion: { in: TRIGGERS }

  scope :chronological, -> { order(:due_at, :id) }
end
