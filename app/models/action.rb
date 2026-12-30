# frozen_string_literal: true

# Every ACTION has an ACTOR and a TARGET, each referencing a player or monster spawn object.
# They are usually separate objects, but they can sometimes be the same object.
# In an attack, the ACTOR attempts to deal damage to the TARGET.
# If the ACTOR heals itself, they are considered the both ACTOR and TARGET of the healing ACTION.
# A single ACTION can have multiple outcomes, one per effect, stored in result_data (ActionResolver#outcome).
# Each one has its own recipient, which should not be confused with the ACTION TARGET.

class Action < ApplicationRecord
  # A player's death (Mortal). It is recorded here but isn't something anyone can choose, so it is not in ActionTypes.
  DEATH = 'death'

  # Context
  belongs_to :battle, optional: true

  # Intention. Action types live in code (ActionTypes), so actions store the key.
  validates :action_type_key, inclusion: { in: ->(_action) { ActionTypes.keys + [DEATH] } }
  belongs_to :actor, polymorphic: true
  belongs_to :target, polymorphic: true, optional: true

  scope :deaths_of, ->(user) { where(action_type_key: DEATH, actor: user).order(:id) }

  # What a death cost, for the client
  def death_summary
    items_lost = result_data['items_lost'].map { |item| item.merge('text' => Item.quantity_text(*item.values_at('name', 'quantity'))) }
    result_data.slice('xp_lost', 'level_before', 'level_after', 'amulet_used').merge('items_lost' => items_lost, 'died_at' => executed_at)
  end

  def action_type
    ActionTypes.find(action_type_key)
  end
end
