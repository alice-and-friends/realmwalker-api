# frozen_string_literal: true

require 'test_helper'

class ActionResolverTest < ActiveSupport::TestCase
  setup do
    @test_consumable = Item.create!(
      id: 1_000_000,
      name: 'Test consumable',
      type: 'miscellaneous',
      icon: 'test',
      consumable: true,
    )
    @test_action_type = ActionType.create!(
      key: 'drink_health_potion_test',
      name: 'Drink Health Potion Test',
      description: 'Test action should consume item and heal.',
      effect_schemas: [
        { 'type' => 'consume_item', 'item_id' => @test_consumable.id },
        { 'type' => 'heal', 'target_method' => 'self' },
      ],
    )
    @actor = generate_test_user
    @actor.update_attribute('hp', 1)
    @inventory_item = @actor.gain_item @test_consumable
  end

  test 'Resolves healing potion action' do

    # Test action
    resolver = ActionResolver.new(
      actor: @actor,
      action_type: @test_action_type,
      target: @actor,
      inventory_item: @inventory_item,
    )

    outcome = resolver.resolve!(verbose: true)

    # Persist AFTER successful resolution
    action = resolver.action
    action.save!
    @actor.reload

    # Healed
    assert_operator @actor.hp, :>, 1

    # Consumable inventory item destroyed
    expected_transaction = outcome[:inventory_transactions].first
    assert_instance_of InventoryTransaction, expected_transaction
    assert_equal @inventory_item.id, expected_transaction[:destroy_items].first[:inventory_item_id]
    assert_not InventoryItem.exists?(@inventory_item.id)
  end
end
