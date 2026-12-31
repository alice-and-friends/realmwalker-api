# frozen_string_literal: true

# { type: 'consume_item' } — uses up the inventory item the action was used with.
# The item must have the action type in its list; the resolver checks it before anything runs.
class Effects::ConsumeItemEffect < Effects::BaseEffect
  self.type_key = 'consume_item'
  self.triggers = %w[on_use].freeze

  def self.validate_params!(schema)
    return if schema.fetch('on', 'self') == 'self'

    raise Effects::DefinitionError, 'consume_item: only the actor can consume an item'
  end

  def resolve!
    raise ActionResolverError, 'An inventory item is required' if ctx.inventory_item.nil?

    ctx.consume_item(self, ctx.inventory_item)
  end
end
