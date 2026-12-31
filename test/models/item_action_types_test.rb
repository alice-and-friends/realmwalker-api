# frozen_string_literal: true

require 'test_helper'

# What an item lets a player do: item.action_types (Alice, 2026-12-31)
class ItemActionTypesTest < ActiveSupport::TestCase
  def item(*keys, type: 'ring', **)
    Item.new(id: Item.maximum(:id) + 1, name: "Test item #{Item.count}", type: type, icon: 'test', rarity: 'common',
             action_type_keys: keys, **,)
  end

  def weapon(*keys)
    item(*keys, type: 'melee_weapon', attack: 8, weapon_ability: 'STR')
  end

  test 'gives the definitions, in the order of the list and without those that are no longer in the code' do
    assert_equal [ActionTypes.find('test_venom'), ActionTypes.find('test_stab')], item('test_venom', 'gone', 'test_stab').action_types
  end

  test 'any item can have some, or none' do
    assert_predicate item, :valid?
    assert_predicate item('test_cleanse', 'test_stab'), :valid?
    assert_predicate item('test_potion', type: 'potion'), :valid?
  end

  test 'a weapon needs at least one' do
    assert_predicate weapon('test_stab'), :valid?
    assert_not weapon.valid?
    assert_includes weapon.tap(&:valid?).errors.full_messages, 'Action types must have at least one on a weapon'
  end

  test 'refuses what is unknown, there twice, or not for items' do
    [%w[nonsense], %w[test_stab test_stab], %w[test_bite], %w[flee], %w[skip], %w[unarmed_strike]].each do |keys|
      invalid = weapon(*keys)
      assert_not invalid.valid?, keys.inspect
      assert invalid.errors.key?(:action_types), keys.inspect
    end
  end
end
