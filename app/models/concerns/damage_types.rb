# frozen_string_literal: true

# What a number or a word in the game is about. Healing is one too: the client gives each type its color.
module DamageTypes
  PHYSICAL = %w[
    bludgeoning
    piercing
    slashing
  ].freeze

  OTHER = %w[
    acid
    bleeding
    cold
    electric
    fire
    necrotic
    poison
    psychic
    radiant
    healing
    life-drain
  ].freeze

  ALL = PHYSICAL + OTHER
  HEALING = 'healing'
  RESISTIBLE = (ALL - [HEALING, 'life-drain']).freeze # What immunities and resistances can be about

  def self.valid?(type)
    ALL.include?(type.to_s)
  end

  def self.physical?(type)
    PHYSICAL.include?(type.to_s)
  end
end
