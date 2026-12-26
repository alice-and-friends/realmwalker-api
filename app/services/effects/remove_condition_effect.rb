# frozen_string_literal: true

# { type: 'remove_condition', on: 'self', condition: 'poison' } — removes it from every source
class Effects::RemoveConditionEffect < Effects::BaseEffect
  self.type_key = 'remove_condition'
  self.triggers = %w[on_use].freeze

  def self.validate_params!(schema)
    return if ConditionTypes.valid?(schema['condition'])

    raise Effects::DefinitionError, "remove_condition: unknown condition #{schema['condition'].inspect}"
  end

  def resolve!
    ctx.queue_condition(self, recipient, :remove, schema['condition'])
  end
end
