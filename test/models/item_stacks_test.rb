# frozen_string_literal: true

require 'test_helper'

# Stackable things a player or a base holds share one row, with a quantity
class ItemStacksTest < ActiveSupport::TestCase
  setup do
    @user = generate_test_user
    @emerald = Item.find_by!(name: 'Small Emerald')
    @sword = Item.find_by!(name: 'Shortsword')
    @user.inventory.inventory_items.destroy_all
  end

  def quantities(inventory = @user.inventory, item = @emerald)
    inventory.inventory_items.reload.where(item: item).order(:id).pluck(:quantity)
  end

  def apply
    transaction = InventoryTransaction.new(description: 'stack test')
    yield transaction
    assert transaction.save_and_apply!
  end

  test 'gaining the same stackable item again adds to the stack' do
    3.times { @user.gain_item @emerald }
    assert_equal [3], quantities
  end

  test 'things that do not stack keep a row each' do
    2.times { @user.gain_item @sword }
    assert_equal [1, 1], quantities(@user.inventory, @sword)
  end

  test 'loot adds to the stack' do
    @user.gain_item @emerald
    apply { |t| 2.times { t.order_create_item(@emerald, @user.inventory) } }
    assert_equal [3], quantities
  end

  test 'a transferred stack joins the one already there' do
    other = generate_test_user
    other.inventory.inventory_items.destroy_all
    3.times { other.gain_item @emerald }
    @user.gain_item @emerald

    apply { |t| t.order_transfer_item(other.inventory_items.find_by!(item: @emerald), @user.inventory) }

    assert_equal [4], quantities
    assert_equal [], quantities(other.inventory)
  end

  test 'using one up, or losing one, takes one off the stack' do
    3.times { @user.gain_item @emerald }
    apply { |t| t.order_destroy_item(@user.inventory_items.find_by!(item: @emerald)) }
    assert_equal [2], quantities

    @user.lose_item @emerald
    @user.lose_item @emerald
    assert_equal [], quantities
  end

  test 'counting an item counts the whole stack' do
    3.times { @user.gain_item @emerald }
    assert_equal 3, @user.inventory_count_by_item_id(@emerald.id)
  end

  test 'a stack left in a monster spawn is all there to be looted' do
    3.times { @user.gain_item @emerald }
    emeralds = @user.inventory.as_loot_container.items.count { |item| item == @emerald }
    assert_operator emeralds, :>=, 3
  end

  test 'a quantity is at least one' do
    row = @user.gain_item @emerald
    assert_not row.update(quantity: 0)
  end
end
