# frozen_string_literal: true

class Effects::ConsumeItemEffect < Effects::BaseEffect
  # Static schema validation (called by ActionType validation)
  def self.validate_schema!(schema)
    schema_validation(schema) do
      require_presence(:item_id)
    end
  end

  def validate!
    # Check that it's the right kind of item (specified in the schema)
    raise ArgumentError, 'An inventory item is required for ConsumeItemEffect' unless ctx.inventory_item

    item_match = ctx.inventory_item.item_id == schema[:item_id]
    raise ArgumentError, "Wrong item_id (#{ctx.inventory_item.item_id}), expected #{schema[:item_id]}" unless item_match
  end

  def resolve!
    transaction = InventoryTransaction.new(description: "#{ctx.action_type.name} ConsumeItemEffect #{@schema}")
    transaction.order_destroy_item(ctx.inventory_item)
    transaction.save_and_apply!
    ctx.emit_inventory_transaction(transaction)
    ctx.log("Consume #{ctx.inventory_item.item.name}(#{ctx.inventory_item.id})") if ctx.verbose
  end
end
