# frozen_string_literal: true

# { type: 'modifier', stat: 'defense', amount: -2 } — while_active only. Never runs: it's queried with
# HasConditions#condition_modifier. Multiplied by the condition's stacks.
class Effects::ModifierEffect < Effects::BaseEffect
  STATS = %w[attack defense hit_chance].freeze

  self.type_key = 'modifier'
  self.triggers = %w[while_active].freeze

  def self.validate_params!(schema)
    raise Effects::DefinitionError, "modifier: stat must be one of #{STATS.join(', ')}" unless STATS.include?(schema['stat'])
    return if schema['amount'].is_a?(Integer) && !schema['amount'].zero?

    raise Effects::DefinitionError, 'modifier: amount must be a non-zero integer'
  end

  def resolve!
    raise NotImplementedError, 'while_active effects are queried, not run'
  end
end
