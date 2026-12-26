# frozen_string_literal: true

# Log entry for one effect result of a condition (e.g. "the dragon took 3 poison damage from Bob's poison").
# `event` is what happened to the condition (tick, apply, expire, remove), `trigger` is the clock (time or turn),
# `result` is the effect result hash, the same shape actions produce. hp_* describe the effect's recipient and
# are nil for effects that don't change HP. Kept after the condition itself is gone, so condition_id may dangle.
class ConditionTick < ApplicationRecord
  include ReadableSource

  belongs_to :subject, polymorphic: true
  belongs_to :source, polymorphic: true, optional: true
  belongs_to :condition, optional: true

  TRIGGERS = %w[time turn].freeze # 'turn' = applied by a battle turn while the clock was paused
  EVENTS = %w[tick apply expire remove].freeze

  validates :condition_key, :due_at, :effect_type, presence: true
  validates :trigger, inclusion: { in: TRIGGERS }
  validates :event, inclusion: { in: EVENTS }

  scope :chronological, -> { order(:due_at, :id) }

  # Saves new ticks with one INSERT, however many there are: a player who comes back after a while can have many.
  # insert_all! skips validations and callbacks, so they are validated here first (there are no callbacks). Ids follow
  # the given order, which `chronological` relies on for ticks due at the same time.
  # The given objects don't get their id, so they are made readonly: saving one would log it twice.
  def self.log!(ticks)
    return if ticks.empty?

    ticks.each(&:validate!)
    now = Time.current
    insert_all!(ticks.map { |tick| tick.attributes.except('id').merge('created_at' => now) }) # rubocop:disable Rails/SkipsModelValidations
    ticks.each(&:readonly!)
  end
end
