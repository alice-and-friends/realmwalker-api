# frozen_string_literal: true

# A played round: the player's move, the monster spawn's reply and the turn tick. See BattleRoundResolver.
# events: [{ facts, player: { hp, conditions }, opponent: { hp, conditions } }], in order, each with the state after it.
# facts: what happened, see BattleFacts. Older rounds have the text of it instead, for the player.
class BattleRound < ApplicationRecord
  belongs_to :battle, touch: true # Battle.stale goes by updated_at

  validates :turn, numericality: { only_integer: true, greater_than: 0 }

  scope :chronological, -> { order(:turn) }

  # The events with text and parts (TypedText) instead of the facts, as this viewer reads them. Without the ones that
  # don't concern them. Reads nothing from the database.
  def told_to(viewer)
    narrator = BattleNarrator.new(viewer)
    events.filter_map do |event|
      next event unless event.key?('facts')

      line = narrator.tell(event['facts'])
      { **line.to_h, **event.except('facts') }.deep_stringify_keys if line
    end
  end
end
