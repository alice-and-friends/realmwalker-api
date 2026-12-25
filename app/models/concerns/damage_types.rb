# frozen_string_literal: true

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

  ALL = PHYSICAL + OTHER

  def self.valid?(type)
    ALL.include?(type.to_s)
  end

  def self.physical?(type)
    PHYSICAL.include?(type.to_s)
  end
end
