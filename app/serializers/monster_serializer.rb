# frozen_string_literal: true

class MonsterSerializer < ActiveModel::Serializer
  attributes :id, :name, :description, :level, :classification, :tags
  # The compendium is for developers, so it shows everything
  COMPENDIUM_ONLY = %i[
    hp defense min_damage max_damage attacks immunities resistances spawn_time auto_spawn drops_gold items
  ].freeze
  COMPENDIUM_ONLY.each { |name| attribute name, if: :compendium? }

  def compendium?
    @instance_options[:compendium]
  end

  def attacks
    object.action_types.map do |attack|
      { key: attack.key, name: attack.name, description: attack.description_with(object.damage_range).to_h }
    end
  end

  def items
    ActiveModelSerializers::SerializableResource.new(object.lootable_items.order(:type, :name), each_serializer: ItemSerializer)
  end
end
