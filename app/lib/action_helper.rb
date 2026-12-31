# frozen_string_literal: true

# Lists the moves to offer a player: those of the items they wear and carry (User#action_types). It only reads, and a
# listed move can still be refused: moves are checked when they are played, by ActionResolver and, in a battle, also by
# BattleRoundResolver.
#
#   ActionHelper.actor(user).available_actions                # outside battle (ActionsController)
#   ActionHelper.actor(user).available_battle_actions(battle) # this turn in a battle (BattleSerializer)
class ActionHelper
  def self.actor(actor)
    new(actor)
  end

  def initialize(actor)
    @actor = actor
  end

  # Outside battle. No attacks (ActionsController)
  def available_actions(context: nil)
    @actor.action_types.reject(&:hostile?)
  end

  # What the player can do this turn, for BattleSerializer: their own moves, and fleeing
  # A condition that prevents acting prevents every move, fleeing too; then 'skip' is the only one.
  def available_battle_actions(battle)
    return [] unless battle.battle_ongoing?
    return [battle_action(ActionTypes.find('skip'), battle)] if @actor.conditions_prevent_action?(battle: battle)

    moves = @actor.action_type_sources.map do |action_type, inventory_item|
      battle_action(action_type, battle, (inventory_item if action_type.requires_item?))
    end
    [*moves, battle_action(ActionTypes.find('flee'), battle)]
  end

  private

  def battle_action(action_type, battle, inventory_item = nil)
    description = action_type.description_against(battle.opponent, player: @actor)
    {
      key: action_type.key,
      name: action_type.name,
      description: description.text,
      description_parts: description.parts,
      announcement: announcement(action_type, battle).to_h,
      inventory_item_id: inventory_item&.id,
      disabled: false, # Impossible moves are left out for now
    }
  end

  # The first line of the turn if the player chooses this, as the battle log will have it. So the client can show it
  # before the answer is there.
  def announcement(action_type, battle)
    BattleNarrator.new(@actor).tell(BattleFacts.new(*battle.participants.compact).announcement(@actor, action_type))
  end
end
