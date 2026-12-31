# frozen_string_literal: true

# A move in the list of GET /actions, with its description as it is without an opponent
class ActionTypeSerializer < ActiveModel::Serializer
  attributes :key, :name, :description, :description_parts, :targets
  attribute(:requires_item) { object.requires_item? }
  attribute :damage_types

  delegate :key, :name, :targets, :damage_types, to: :object

  def description
    object.description.text
  end

  def description_parts
    object.description.parts
  end
end
