# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class UserTest < ActiveSupport::TestCase
  setup do
    diversify_monster_spawns
  end
  test 'user fixtures loaded' do
    assert_operator User.count, :>, 0
  end
  test 'user receives starting equipment when created' do
    assert_not_empty generate_test_user.inventory_items
  end
  test 'new user starts with a small amount of gold' do
    u = generate_test_user
    assert_includes 1..100, u.inventory.reload.gold
  end
  test 'user gains and loses gold' do
    u = generate_test_user
    starting_gold = u.gold
    u.gains_or_loses_gold(2)
    assert_equal starting_gold + 2, u.gold
    u.gains_or_loses_gold(-1)
    assert_equal starting_gold + 1, u.gold
  end
  test "user can't have less than 0 gold" do
    u = User.first
    u.gains_or_loses_gold(-999_999_999)
    assert_equal 0, u.gold
  end
  test 'can destroy user' do
    c = User.count
    u = generate_test_user
    u.destroy
    assert_equal c, User.count
  end
  test 'no xp needed for level 1' do
    assert_equal User.total_xp_needed_for_level(1), 0
  end
  test 'user starts with 0 xp at level 1' do
    u = User.first
    assert_equal 0, u.xp
    assert_equal 1, u.level
  end
  test 'user levels up' do
    u = User.first

    # FYI: The xp threshold for advancing to level 2 is expected to be 200xp.
    u.gains_or_loses_xp(199)
    assert_equal 199, u.xp
    assert_equal 1, u.level

    u.gains_or_loses_xp(1)
    assert_equal 200, u.xp
    assert_equal 2, u.level

    u.gains_or_loses_xp(700)
    assert_equal 900, u.xp
    assert_equal 3, u.level

    assert_equal u.xp_level_report[:next_level_progress], 50.0
  end
  test "user can't exceed 1M xp / level 100" do
    u = User.first
    u.gains_or_loses_xp(User::MAX_XP + 999_999_999)
    assert_equal User::MAX_XP, u.xp
    assert_equal 100, u.level
  end
  test "user can't have less than 0 xp / level 1" do
    u = User.first
    u.gains_or_loses_xp(-(User::MAX_XP + 999_999_999))
    assert_equal 0, u.xp
    assert_equal 1, u.level
  end
  test 'new user gains loot at standard rate' do
    assert_equal 0.0, generate_test_user.loot_bonus
  end
  test 'user has a loot bonus when wearing something with a loot bonus' do
    Item.find_by!(name: 'Leather Armor').update!(loot_bonus: 0.1) # Every new player wears it
    u = generate_test_user
    assert u.loot_bonus.positive?
  end
  test 'new user gains xp at standard rate' do
    u = generate_test_user
    assert_equal 1, u.xp_multiplier
    u.gains_or_loses_xp 100
    assert_equal 100, u.xp
  end
  test 'user gains more xp when wearing something with an xp bonus' do
    Item.find_by!(name: 'Leather Armor').update!(xp_bonus: 0.1) # Every new player wears it
    u = generate_test_user
    assert_operator u.xp_multiplier, :>, 1.0
    u.gains_or_loses_xp 100
    assert_operator u.xp, :>, 100
  end
  test 'user cannot exceed equipment quotas' do
    # Prepare a user a bunch of items to use for the test
    u = User.first
    HELMET_1 = u.gain_item Item.find_by(type: 'helmet')
    HELMET_2 = u.gain_item Item.find_by(type: 'helmet')
    ARMOR_1 = u.gain_item Item.find_by(type: 'armor')
    ARMOR_2 = u.gain_item Item.find_by(type: 'armor')
    SHIELD_1 = u.gain_item Item.find_by(type: 'shield')
    SHIELD_2 = u.gain_item Item.find_by(type: 'shield')
    AMULET_1 = u.gain_item Item.find_by(type: 'amulet')
    AMULET_2 = u.gain_item Item.find_by(type: 'amulet')
    RING_1 = u.gain_item Item.find_by(type: 'ring')
    RING_2 = u.gain_item Item.find_by(type: 'ring')
    RING_3 = u.gain_item Item.find_by(type: 'ring')
    ONE_HANDED_WEAPON_1 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: false)
    ONE_HANDED_WEAPON_2 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: false)
    TWO_HANDED_WEAPON_1 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: true)
    TWO_HANDED_WEAPON_2 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: true)
    assert_equal 15, u.inventory_items.count

    # Test equipping a bunch of stuff - it should only be possible to equip one item of each type
    u.equip_item(HELMET_1, true)
    u.equip_item(HELMET_2, true)
    assert_equal 1, u.equipped_items.where('item.type': 'helmet').count

    u.equip_item(ARMOR_1, true)
    u.equip_item(ARMOR_2, true)
    assert_equal 1, u.equipped_items.where('item.type': 'armor').count

    u.equip_item(SHIELD_1, true)
    u.equip_item(SHIELD_2, true)
    assert_equal 1, u.equipped_items.where('item.type': 'shield').count

    u.equip_item(AMULET_1, true)
    u.equip_item(AMULET_2, true)
    assert_equal 1, u.equipped_items.where('item.type': 'amulet').count

    u.equip_item(ONE_HANDED_WEAPON_1, true)
    u.equip_item(ONE_HANDED_WEAPON_2, true)
    assert_equal 1, u.equipped_items.where('item.type': Item::WEAPON_TYPES).count

    # With rings, we allow equipping 2 rather than 1
    u.equip_item(RING_1, true)
    u.equip_item(RING_2, true)
    u.equip_item(RING_3, true)
    assert_equal 2, u.equipped_items.where('item.type': 'ring').count

    # Two handed weapons also work differently, in that you can't use them together with a shield
    u.equip_item(TWO_HANDED_WEAPON_1, true)
    assert_equal 0, u.equipped_items.where('item.type': 'shield').count # <- Shield should no longer be equipped
    u.equip_item(TWO_HANDED_WEAPON_2, true)
    assert_equal 1, u.equipped_items.where('item.type': Item::WEAPON_TYPES).count
    u.equip_item(SHIELD_1, true)
    assert_equal 0, u.equipped_items.where('item.type': Item::WEAPON_TYPES).count # <- Weapon should no longer be equipped
  end
  test 'a melee and a ranged weapon are never worn together' do
    user = generate_test_user # Wears a Shortsword
    melee, ranged = Item::WEAPON_TYPES.map.with_index(1) do |type, index|
      user.gain_item(Item.create!(id: Item.maximum(:id) + index, name: "Test #{type}", type: type, icon: 'test', rarity: 'common',
                                  attack: 1, weapon_ability: 'STR', action_type_keys: %w[basic_attack],))
    end
    worn = -> { User.find(user.id).equipped_items.where(items: { type: Item::WEAPON_TYPES }).map(&:name) }

    equipped, in_the_way = user.equip_item(ranged)
    assert_not equipped
    assert_equal ['Shortsword'], in_the_way.map(&:name)

    user.equip_item(ranged, true)
    assert_equal ['Test ranged_weapon'], worn.call
    assert_equal 'Test ranged_weapon', User.find(user.id).weapon.name

    User.find(user.id).equip_item(melee, true)
    assert_equal ['Test melee_weapon'], worn.call
  end

  test 'user has higher defense bonus after equipping legendary shield' do
    u = generate_test_user
    initial_defense_stat = u.defense
    shield = u.gain_item Item.find_by(type: 'shield', rarity: 'legendary')
    u.equip_item(shield, true)
    assert_operator u.defense, :>, initial_defense_stat
  end
  test 'user loses experience upon death' do
    u = generate_test_user
    u.gains_or_loses_xp User.total_xp_needed_for_level(5)
    assert_equal 5, u.level
    u.handle_death
    assert_equal 4, u.level
    assert_operator u.xp, :<, User.total_xp_needed_for_level(5)
  end
  test 'user loses inventory upon death' do
    u = generate_test_user
    u.gain_item Item.first
    u.handle_death
    assert_equal 0, u.inventory_items.where(is_equipped: false).count
  end
  test 'user discovers runestones' do
    runestone = RunestonesHelper.first
    u = generate_test_user

    # Invalid runestone id
    assert_throws :invalid do
      u.discover_runestone('I do not exist')
    end

    # First discovery of valid runestone
    return_value = u.discover_runestone(runestone.id)
    assert return_value
    assert_equal 1, u.discovered_runestones.length

    # Re-discovery of the same stone
    return_value = u.discover_runestone(runestone.id)
    assert_not return_value
    assert_equal 1, u.discovered_runestones.length
  end
  test 'user has discovered runestone' do
    runestone = RunestonesHelper.first
    u = generate_test_user
    u.discover_runestone runestone.id
    assert u.discovered_runestone? runestone.id
  end
  test 'user has not discovered runestone' do
    runestone = RunestonesHelper.first
    u = generate_test_user
    assert_not u.discovered_runestone? runestone.id
  end
  test 'user inventory is captured by monster spawn upon death' do
    # User has item
    user = generate_test_user
    particular_item = user.gain_item Item.find_by(type: 'valuable')

    # User dies at monster spawn
    monster_spawn = MonsterSpawn.create!
    user.handle_death(monster_spawn)

    # Monster spawn has item
    assert_includes monster_spawn.inventory_items, particular_item
  end
  test 'a monster spawn without an inventory gets one for the items and the piece of equipment a dead user loses' do
    user = generate_test_user
    user.gain_item(Item.find_by!(name: 'Shortsword'))
    user = User.find(user.id) # Equipped items are memoized
    user.define_singleton_method(:rand) { |*| 1 } # 1 in 10: loses equipment too
    monster_spawn = MonsterSpawn.create!
    monster_spawn.inventory # Loaded, then removed by someone else, e.g. a search
    Inventory.find_by!(realm_location: monster_spawn).destroy!

    _, changes = user.handle_death(monster_spawn)
    taken = MonsterSpawn.find(monster_spawn.id).inventory.inventory_items
    assert changes[:equipment_lost]
    assert_equal changes[:items_lost].sort, taken.map(&:name).sort
    assert_equal 2, taken.size
    assert taken.none?(&:equipped?)
  end
  test 'a death where the items cannot be moved changes nothing' do
    user = generate_test_user
    user.gains_or_loses_xp(700)
    2.times { user.gain_item(Item.find_by!(name: 'Shortsword')) }
    monster_spawn = MonsterSpawn.create!
    monster_spawn.inventory # Loaded, then removed by someone else
    Inventory.find_by!(realm_location: monster_spawn).destroy!
    moved = 0
    InventoryItem.define_method(:refuse_second) { throw :abort if (moved += 1) == 2 }
    InventoryItem.before_save(:refuse_second)
    assert_raises(ActiveRecord::RecordNotSaved) { user.handle_death(monster_spawn) }

    assert_equal 700, user.reload.xp
    assert_equal 2, user.inventory.inventory_items.where(is_equipped: false).count
    assert_nil MonsterSpawn.find(monster_spawn.id).inventory
  ensure
    InventoryItem.skip_callback(:save, :before, :refuse_second)
    InventoryItem.remove_method(:refuse_second)
  end
  test "user can't have dirty name" do
    user = generate_test_user

    dirty_word = 'penis'
    user.update!(display_name: dirty_word)
    assert_not_equal dirty_word, user.reload.display_name
  end
  test 'remove disallowed characters from username' do
    user = generate_test_user

    user.update!(display_name: 'Alice%✨🙅‍♀️')
    assert_equal 'Alice', user.reload.display_name
  end
  test 'searched_monster_spawn? returns true if the user has searched the monster spawn' do
    user = generate_test_user
    monster_spawn = MonsterSpawn.defeated.first
    MonsterSpawnSearch.create!(user: user, monster_spawn: monster_spawn)

    assert user.searched_monster_spawn?(monster_spawn)
  end
  test 'searched_monster_spawn? returns false if the user has not searched the monster spawn' do
    user = generate_test_user
    monster_spawn = MonsterSpawn.defeated.first

    assert_not user.searched_monster_spawn?(monster_spawn)
  end
  test 'raises an error if parameter is not a Monster spawn object' do
    user = generate_test_user
    invalid_param = 123

    assert_raises(ArgumentError, 'Expected a Monster spawn object') do
      user.searched_monster_spawn?(invalid_param)
    end
  end
  test 'does not raise an error for valid Monster spawn objects' do
    user = generate_test_user
    monster_spawn = MonsterSpawn.defeated.first

    assert_nothing_raised do
      user.searched_monster_spawn?(monster_spawn)
    end
  end
  test 'give_assorted_loot gives the listed items in development, duplicates included' do
    u = generate_test_user
    in_development { u.give_assorted_loot }

    assert_equal 1, u.inventory_count_by_item_id(Item.find_by!(name: 'Spear').id)
    assert_equal 3, u.inventory_count_by_item_id(Item.find_by!(name: 'Small Emerald').id)
  end
  test 'give_assorted_loot skips items that no longer exist' do
    Item.find_by!(name: 'Spear').update!(name: 'Renamed Spear')
    u = generate_test_user
    in_development { u.give_assorted_loot }

    assert_equal 3, u.inventory_count_by_item_id(Item.find_by!(name: 'Small Emerald').id)
  end
  test 'give_assorted_loot does nothing outside development' do
    u = generate_test_user

    assert_no_difference('InventoryItem.count') { u.give_assorted_loot }
  end

  private

  def in_development(&block)
    Rails.stub(:env, ActiveSupport::EnvironmentInquirer.new('development'), &block)
  end
end
