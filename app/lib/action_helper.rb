# frozen_string_literal: true

# Lists the moves to offer a player. It only reads, and a listed move can still be refused: moves are checked when they
# are played, by ActionResolver and, in a battle, also by BattleRoundResolver.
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
    ActionTypes.all.reject { |action_type| action_type.battle_only? || action_type.hostile? || action_type.monster_only? }
  end

  # What the player can do this turn, for BattleSerializer. PLACEHOLDER: no gear or level grants moves yet, so everyone has
  # every move that needs no item, and one of the two basic attacks (with or without a weapon). A move that needs an item
  # is offered while the player carries one.
  # A condition that prevents acting prevents every move, fleeing too; then 'skip' is the only one.
  def available_battle_actions(battle)
    return [] unless battle.battle_ongoing?
    return [battle_action(ActionTypes.find('skip'), battle)] if @actor.conditions_prevent_action?(battle: battle)

    possible = ActionTypes.all.reject do |action_type|
      action_type.key == 'skip' || action_type.monster_only? || action_type.gear_problem(@actor)
    end
    possible.filter_map do |action_type|
      next battle_action(action_type, battle) unless action_type.requires_item?

      inventory_item = @actor.inventory_items.joins(:item).where(items: { name: action_type.item_name }).order(:id).first
      battle_action(action_type, battle, inventory_item) if inventory_item
    end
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
