# frozen_string_literal: true

# { type: 'apply_condition', on: 'target', condition: 'poison', stacks: 1 }
# The condition's source is the actor. Crits don't strengthen conditions (Alice, 2026-12-13).
class Effects::ApplyConditionEffect < Effects::BaseEffect
  self.type_key = 'apply_condition'
  self.triggers = %w[on_use].freeze

  def self.validate_params!(schema)
    raise Effects::DefinitionError, "apply_condition: unknown condition #{schema['condition'].inspect}" unless ConditionTypes.valid?(schema['condition'])
    return unless schema.key?('stacks')

    require_positive_integer!(schema, 'stacks')
  end

  def skip_when_down?
    true
  end

  def resolve!
    ctx.queue_condition(self, recipient, :apply, schema['condition'], stacks: schema.fetch('stacks', 1))
  end
end
