# frozen_string_literal: true

require 'test_helper'
require Rails.root.join('db/migrate/714_add_quantity_to_inventory_items')

# Migration 714 on a database where players already carry several of a thing
class ItemStacksMigrationTest < ActiveSupport::TestCase
  setup do
    @user = generate_test_user
    @emerald = Item.find_by!(name: 'Small Emerald')
    @sword = Item.find_by!(name: 'Shortsword')
    @user.inventory.inventory_items.destroy_all
    @ids = Array.new(3) { @user.inventory.inventory_items.create!(item: @emerald).id }
    2.times { @user.inventory.inventory_items.create!(item: @sword) }
    migrate(:down) # The rows as they were before stacks
  end

  teardown { InventoryItem.reset_column_information }

  def migrate(direction)
    ActiveRecord::Migration.suppress_messages { AddQuantityToInventoryItems.new.public_send(direction) }
    InventoryItem.reset_column_information
  end

  def rows(item)
    InventoryItem.where(inventory_id: @user.inventory.id, item_id: item.id).order(:id)
  end

  test 'what stacks is folded into one row, and back again into one row each' do
    migrate(:up)
    assert_equal [[@ids.first, 3]], rows(@emerald).pluck(:id, :quantity)
    assert_equal [1, 1], rows(@sword).pluck(:quantity)

    migrate(:down)
    assert_equal 3, rows(@emerald).count
    assert_equal 2, rows(@sword).count
    migrate(:up)
  end
end
