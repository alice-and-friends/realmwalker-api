# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class LootGeneratorTest < ActiveSupport::TestCase
  test 'should generate loot container' do
    generator = LootGenerator.new
    generator.set_dungeon Dungeon.first
    generator.set_player User.first
    container = generator.generate_loot
    assert_instance_of LootContainer, container
    assert_instance_of Integer, container.gold
    assert_instance_of Array, container.items
  end
  test 'should include loot from dungeon inventory' do
    amulet_of_loss = Item.find_by(name: 'Amulet of Loss')
    raise 'test failure; could not find amulet of loss' if amulet_of_loss.nil?

    dungeon = Dungeon.create!(level: 1)

    # Add an item to the dungeon's inventory. This represents an item that a player has lost here (upon death)
    InventoryItem.create!(item: amulet_of_loss, inventory: dungeon.inventory)

    generator = LootGenerator.new
    generator.set_dungeon dungeon
    generator.set_player User.first
    container = generator.generate_loot

    # Ensure that the item has been moved to the loot container
    assert_includes container.items, amulet_of_loss
    assert_empty dungeon.inventory_items
  end
  # A monster that drops this item in every set, and no gold unless told otherwise
  def dungeon_with_loot(gold: false)
    dungeon = Dungeon.create!(level: 1)
    dungeon.monster.update_columns(drops_gold: gold)
    dungeon.monster.lootable_items = [Item.always.first!]
    dungeon
  end

  def generator_for(dungeon, player = generate_test_user)
    LootGenerator.new.tap do |generator|
      generator.set_dungeon dungeon
      generator.set_player player
    end
  end

  test 'gear with a loot bonus adds a second set, without duplicating what is in the dungeon' do
    dungeon = dungeon_with_loot
    lost = Item.find_by!(name: 'Amulet of Loss')
    InventoryItem.create!(item: lost, inventory: dungeon.inventory)
    player = generate_test_user
    ring = player.gain_item(Item.find_by!(name: 'Ring of Treasure Hunter'))
    ring.update!(is_equipped: true)
    assert_predicate player.reload.loot_bonus, :positive?
    generator = generator_for(dungeon, player)
    container = generator.stub(:rand, 0.0) { generator.generate_loot }
    assert_equal({ Item.always.first! => 2, lost => 1 }, container.items.tally)
    assert_not container.empty?
  end
  test 'an item that always drops can be found in a search too, one time in ten' do
    found = [0.05, 0.15].map do |roll|
      generator = generator_for(dungeon_with_loot)
      generator.reduced_mode!
      generator.stub(:rand, roll) { generator.generate_loot.items }
    end
    assert_equal [[Item.always.first!], []], found
  end
  test 'leaves the inventory of the dungeon alone if told to' do
    dungeon = dungeon_with_loot
    lost = InventoryItem.create!(item: Item.find_by!(name: 'Amulet of Loss'), inventory: dungeon.inventory)
    generator = generator_for(dungeon)
    generator.leave_dungeon_inventory!
    assert_equal [Item.always.first!], generator.generate_loot.items
    assert_equal [lost], dungeon.reload.inventory.inventory_items
  end
  test 'monsters above level 10 give no gold' do
    dungeon = dungeon_with_loot(gold: true)
    dungeon.level = 11
    assert_equal 0, generator_for(dungeon).generate_loot.gold
  end
  test 'should always return an item' do
    dungeon = Dungeon.first

    # Ensure that our particular dungeon has droppable loot
    dungeon.monster.lootable_items << Item.last

    generator = LootGenerator.new
    generator.set_dungeon dungeon
    generator.set_player User.first

    3.times do
      result = generator.random_item(force: true)
      assert result.instance_of? Item
    end
  end
end
