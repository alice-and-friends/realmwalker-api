# frozen_string_literal: true

module DamageTypes
  PHYSICAL = %w[
    bludgeoning
    piercing
    slashing
  ].freeze

  OTHER = %w[
    acid
    cold
    fire
    force
    lightning
    necrotic
    poison
    psychic
    radiant
    thunder
    healing
    life-drain
  ].freeze

  TYPES = PHYSICAL + OTHER

  def self.valid?(type)
    TYPES.include?(type.to_s)
  end

  def self.physical?(type)
    PHYSICAL.include?(type.to_s)
  end
end
