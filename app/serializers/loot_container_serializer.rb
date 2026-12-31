# frozen_string_literal: true

# What searching a battle site or winning a battle gave. Used through LootContainer#as_json.
class LootContainerSerializer < ActiveModel::Serializer
  attribute(:empty) { object.empty? }
  attributes :gold, :items

  delegate :gold, to: :object

  # as_json and not SerializableResource, which waits until it is rendered: a battle stores this first (BattleRewards)
  def items
    object.items.map { |item| ItemSerializer.new(item).as_json }
  end
end
