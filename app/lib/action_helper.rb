# frozen_string_literal: true

class ActionHelper
  def self.actor(actor)
    new(actor)
  end

  def initialize(actor)
    @actor = actor
  end

  def available_actions(context: nil)
    ActionTypes.all
  end

  # def available_attack_actions
  #   available_actions.select { |action| action[:type] == 'attack' }
  # end

  def can_use_action_type?(action_type, in_battle:)
    true # TODO
    # action_id.in? gather_action_ids
  end

  private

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
