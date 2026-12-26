# frozen_string_literal: true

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

  # def available_attack_actions
  #   available_actions.select { |action| action[:type] == 'attack' }
  # end

  def can_use_action_type?(action_type, in_battle:)
    true # TODO
    # action_id.in? gather_action_ids
  end

  private

  def battle_action(action_type, inventory_item = nil)
    {
      key: action_type.key,
      name: action_type.name,
      description: action_type.description,
      inventory_item_id: inventory_item&.id,
      disabled: false, # Impossible moves are left out for now
    }
  end

  # def resolve_polymorphic_target(id)
  #   return nil if id.nil?
  #
  #   # Try User first
  #   User.find_by(id: id) || Dungeon.find_by(id: id)
  # end
  #
  # def gather_action_ids
  #   return ['basic_attack'] if @actor.is_a? Dungeon # TODO: Dynamic actions for monsters
  #
  #   ids = []
  #
  #   ids.concat ActionRegistry.universal.pluck(:id)
  #   ids.concat collect_action_ids_from(@actor.equipped_items)
  #   ids.concat collect_action_ids_from(@actor.consumable_items)
  #
  #   ids.uniq
  # end
  #
  # def collect_action_ids_from(inventory_items)
  #   return [] unless inventory_items
  #
  #   inventory_items.flat_map do |inventory_item|
  #     inventory_item.item&.actions || []
  #   end
  # end
end
