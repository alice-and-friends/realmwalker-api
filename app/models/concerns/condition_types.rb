# frozen_string_literal: true

# Definitions of the condition types a player or dungeon can have.
# Kept in code for now (a decision still open for Alice: code vs. seeded data, see docs/conditions.md).
# All numbers are PLACEHOLDERS for development and testing, not designed values.
module ConditionTypes
  DEFINITIONS = {
    'poison' => {
      name: 'Poisoned',
      hp_per_tick: -5,
      tick_interval_seconds: 60,
      duration_seconds: 10 * 60,
      harmful: true,
    },
    'regeneration' => {
      name: 'Regeneration',
      hp_per_tick: 1,
      tick_interval_seconds: 60,
      duration_seconds: nil, # Permanent
      harmful: false,
    },
  }.freeze

  def self.keys
    DEFINITIONS.keys
  end

  def self.valid?(key)
    DEFINITIONS.key?(key.to_s)
  end

  def self.find(key)
    DEFINITIONS.fetch(key.to_s) { raise ArgumentError, "Unknown condition type: #{key.inspect}" }
  end
end
