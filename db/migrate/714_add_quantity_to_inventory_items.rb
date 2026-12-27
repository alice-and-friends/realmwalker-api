# frozen_string_literal: true

# Stackable things that a player or a base holds become one row with a quantity. Going back gives each its own row again.
class AddQuantityToInventoryItems < ActiveRecord::Migration[7.0]
  # Where stacks exist: players and bases, not what grows or lies in the world
  HELD = <<~SQL.squish
    inventory_id IN (SELECT id FROM inventories WHERE user_id IS NOT NULL
      OR realm_location_id IN (SELECT id FROM realm_locations WHERE type = 'Base'))
    AND item_id IN (SELECT id FROM items WHERE stackable)
    AND writing_id IS NULL
  SQL

  def up
    add_column :inventory_items, :quantity, :integer, default: 1, null: false
    add_check_constraint :inventory_items, 'quantity > 0', name: 'inventory_items_quantity_positive'

    # Some things nobody can wear are marked equipped, which would keep them out of the stack
    execute "UPDATE inventory_items SET is_equipped = FALSE WHERE is_equipped AND #{HELD}"
    execute <<~SQL.squish
      UPDATE inventory_items SET quantity = stacks.total
      FROM (SELECT MIN(id) AS keep, COUNT(*) AS total FROM inventory_items WHERE #{HELD} GROUP BY inventory_id, item_id) AS stacks
      WHERE inventory_items.id = stacks.keep
    SQL
    execute <<~SQL.squish
      DELETE FROM inventory_items WHERE #{HELD}
      AND id NOT IN (SELECT MIN(id) FROM inventory_items WHERE #{HELD} GROUP BY inventory_id, item_id)
    SQL
  end

  def down
    execute <<~SQL.squish
      INSERT INTO inventory_items (inventory_id, item_id, writing_id, is_equipped, created_at, updated_at)
      SELECT inventory_id, item_id, writing_id, is_equipped, created_at, updated_at
      FROM inventory_items, generate_series(2, quantity)
    SQL
    remove_check_constraint :inventory_items, name: 'inventory_items_quantity_positive'
    remove_column :inventory_items, :quantity
  end
end
