# frozen_string_literal: true

# A monster or an item with the columns immunities and resistances: lists of damage types
module Protects
  extend ActiveSupport::Concern

  included do
    validate :must_protect_against_damage_types
  end

  private

  def must_protect_against_damage_types
    { immunities: immunities, resistances: resistances }.each do |attribute, types|
      unknown = types - DamageTypes::RESISTIBLE
      unknown.each { |type| errors.add(attribute, "has '#{type}', but must be one of #{DamageTypes::RESISTIBLE.join(', ')}") }
      types.tally.each { |type, times| errors.add(attribute, "has #{type} more than once") if times > 1 }
    end
    (immunities & resistances).each { |type| errors.add(:resistances, "has #{type}, which is in immunities already") }
  end
end
