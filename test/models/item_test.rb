# frozen_string_literal: true

require 'test_helper'

class ItemTest < ActiveSupport::TestCase
  test 'can create item' do
    assert Item.create!(
      id: 1_000_000,
      name: 'Test item',
      type: 'valuable',
      icon: 'test',
    )
  end
  test 'requires explicit id, does not auto increment' do
    assert_raises ActiveRecord::RecordInvalid do
      Item.create!(
        name: 'Test item',
        type: 'valuable',
        icon: 'test',
      )
    end
  end

  def item(type, **attributes)
    Item.new(id: Item.maximum(:id) + 1, name: 'Test item', type: type, icon: 'test', rarity: 'common', **attributes)
  end

  test 'every type in a category is possible, and the old types are not' do
    types = Item::CATEGORIES.values.flat_map { |_name, category_types| category_types.keys }
    assert_equal types, Item::ITEM_TYPES
    (types - Item::WEAPON_TYPES).each { |type| assert_predicate item(type), :valid?, type }
    Item::WEAPON_TYPES.each { |type| assert_predicate item(type, attack: 1, weapon_ability: 'STR', action_type_keys: %w[basic_attack]), :valid?, type }

    %w[weapon miscellaneous food_and_drink].each do |type|
      refused = item(type)
      assert_not refused.valid?, type
      assert_includes refused.errors[:type], "is '#{type}', which is not an item type"
    end
  end

  test 'body equipment and weapons can be worn, and nothing else' do
    worn = %w[helmet armor shield legs boots amulet ring melee_weapon ranged_weapon]

    assert_equal worn.sort, Item::ITEM_TYPES.select { |type| item(type).equipable? }.sort
    assert_equal %w[melee_weapon ranged_weapon], (Item::ITEM_TYPES.select { |type| item(type).weapon? })
  end

  test 'melee and ranged weapons take the same place, other equipment its own' do
    assert_equal %w[melee_weapon ranged_weapon], item('melee_weapon').types_in_same_slot
    assert_equal %w[melee_weapon ranged_weapon], item('ranged_weapon').types_in_same_slot
    assert_equal ['ring'], item('ring').types_in_same_slot
  end

  test 'a key can be as rare as the tools it was one of' do
    assert_predicate item('key', rarity: 'rare'), :valid?
    assert_not item('key', rarity: 'epic').valid?
  end

  test 'names several items in the plural' do
    {
      'Small Emerald' => '3 Small Emeralds',
      'Small Ruby' => '3 Small Rubies',
      'Giant Topaz' => '3 Giant Topazes',
      'Compass' => '3 Compasses',
      'Bone Knife' => '3 Bone Knives',
      'Aetherial Talisman' => '3 Aetherial Talismans',
    }.each { |name, text| assert_equal text, Item.quantity_text(name, 3) }
  end

  test 'the thing itself gets the plural, not what follows it' do
    {
      'Piece of Cloth' => '2 Pieces of Cloth',
      'Ghost in a Jar' => '2 Ghosts in a Jar',
      'Crown of Thorns' => '2 Crowns of Thorns',
      'Robe of the Abyss' => '2 Robes of the Abyss',
    }.each { |name, text| assert_equal text, Item.quantity_text(name, 2) }
  end

  test 'what comes in pairs is counted in pairs' do
    {
      'Leather Boots' => '2 pairs of Leather Boots',
      "Alchemist's Boots" => "2 pairs of Alchemist's Boots",
      'Greaves' => '2 pairs of Greaves',
      'Plate Legs' => '2 pairs of Plate Legs',
      'Compass' => '2 Compasses', # Ends in s, but is one thing
      'Ooze' => '2 Ooze', # The same in the plural, but not a pair
    }.each { |name, text| assert_equal text, Item.quantity_text(name, 2) }
  end

  test 'a single one gets a or an' do
    {
      'Small Emerald' => 'a Small Emerald',
      'Opal' => 'an Opal',
      'Ancient Coin' => 'an Ancient Coin',
      'Ghost in a Jar' => 'a Ghost in a Jar',
      'Leather Boots' => 'a pair of Leather Boots',
      "Alchemist's Boots" => "a pair of Alchemist's Boots",
      'Twin Hooks' => 'a pair of Twin Hooks',
    }.each { |name, text| assert_equal text, Item.quantity_text(name, 1) }
  end
end
