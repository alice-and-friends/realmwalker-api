# frozen_string_literal: true

# A played round: the player's move, the monster spawn's reply and the turn tick. See BattleRoundResolver.
# events: [{ text, parts, player: { hp, conditions }, opponent: { hp, conditions } }], in order, each with the state after it.
# parts: the text in pieces, see TypedText. Rounds from before 2026-12-26 have none.
class BattleRound < ApplicationRecord
  belongs_to :battle, touch: true # Battle.stale goes by updated_at

  validates :turn, numericality: { only_integer: true, greater_than: 0 }

  scope :chronological, -> { order(:turn) }
end
