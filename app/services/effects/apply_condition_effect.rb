# frozen_string_literal: true

# { type: 'apply_condition', on: 'target', condition: 'poison', stacks: 1 }
# max_stacks: optional, a lower maximum than the condition type's. At the maximum it only restarts the duration.
# The condition's source is the actor. Crits don't strengthen conditions (Alice, 2026-12-13).
class Effects::ApplyConditionEffect < Effects::BaseEffect
  self.type_key = 'apply_condition'
  self.triggers = %w[on_use].freeze

  def self.validate_params!(schema)
    raise Effects::DefinitionError, "apply_condition: unknown condition #{schema['condition'].inspect}" unless ConditionTypes.valid?(schema['condition'])
    require_positive_integer!(schema, 'stacks') if schema.key?('stacks')
    return unless schema.key?('max_stacks')

    require_positive_integer!(schema, 'max_stacks')
    return if schema['max_stacks'].between?(schema.fetch('stacks', 1), ConditionTypes.find(schema['condition']).max_stacks)

    raise Effects::DefinitionError, "apply_condition: 'max_stacks' can't be less than 'stacks' or more than the condition's own maximum"
  end

  def skip_when_down?
    true
  end

  # Whoever is immune to the damage it does doesn't get it (Alice, 2026-12-27)
  def resolve!
    damage_type = ConditionTypes.find(schema['condition']).damage_type
    return ctx.skip(self, 'immune', 'damage_type' => damage_type) if ctx.ledger.protection_of(recipient).immune_to?(damage_type)

    ctx.queue_condition(self, recipient, :apply, schema['condition'], stacks: schema.fetch('stacks', 1), max_stacks: schema['max_stacks'])
  end
end
