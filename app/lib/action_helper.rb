# frozen_string_literal: true

# Lists the moves to offer a player. It only reads, and a listed move can still be refused: moves are checked when they
# are played, by ActionResolver and, in a battle, also by BattleRoundResolver.
#
#   ActionHelper.actor(user).available_actions                # outside battle (ActionsController)
#   ActionHelper.actor(user).available_battle_actions(battle) # this turn in a battle (BattleReport)
class ActionHelper
  def self.actor(actor)
    new(actor)
  end

  def initialize(actor)
    @actor = actor
  end

  # Outside battle. No attacks (ActionsController)
  def available_actions(context: nil)
    ActionTypes.all.reject { |action_type| action_type.battle_only? || action_type.hostile? }
  end

  # What the player can do this turn, for BattleReport. PLACEHOLDER: no gear or level grants moves yet, so everyone has
  # every move that needs no item. A move that needs an item is offered while the player carries one.
  # A condition that prevents acting prevents every move, fleeing too; then 'skip' is the only one.
  def available_battle_actions(battle)
    return [] unless battle.battle_ongoing?
    return [battle_action(ActionTypes.find('skip'))] if @actor.conditions_prevent_action?(battle: battle)

    ActionTypes.all.reject { |action_type| action_type.key == 'skip' }.filter_map do |action_type|
      next battle_action(action_type) unless action_type.requires_item?

      inventory_item = @actor.inventory_items.joins(:item).where(items: { name: action_type.item_name }).order(:id).first
      battle_action(action_type, inventory_item) if inventory_item
    end
  end

  private

  def battle_action(action_type, inventory_item = nil)
    {
      key: action_type.key,
      name: action_type.name,
      description: action_type.description.text,
      description_parts: action_type.description.parts,
      inventory_item_id: inventory_item&.id,
      disabled: false, # Impossible moves are left out for now
    }
  end
end
