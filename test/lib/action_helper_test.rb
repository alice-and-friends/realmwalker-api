# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_rolls'

# Which moves a player has: those of the gear they wear and of the other items they carry (Alice, 2026-12-31)
class ActionHelperTest < ActiveSupport::TestCase
  setup do
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.monster.update!(min_damage: 1, max_damage: 1) # Any monster can be picked, and a strong one would kill the player
    @player.inventory_items.destroy_all
  end

  def carry(*keys, type: 'tool', **)
    item = Item.create!(id: Item.maximum(:id) + 1, name: "Test item #{Item.count}", type: type, icon: 'test', rarity: 'common',
                        action_type_keys: keys, **,)
    @player.gain_item(item)
  end

  def wear(*keys, type: 'ring', **)
    carry(*keys, type: type, **).tap do |inventory_item|
      @player.equip_item(inventory_item, true)
      @player = User.find(@player.id)
    end
  end

  def wield(*keys)
    wear(*keys, type: 'melee_weapon', attack: 8, weapon_ability: 'STR')
  end

  def battle
    @battle ||= Battle.start!(@player, @monster_spawn)
  end

  def offered
    ActionHelper.actor(@player).available_battle_actions(battle).pluck(:key)
  end

  def refusal(key, **)
    assert_raises(ActionResolverError) { ActionResolver.new(actor: @player, action_type: key, target: @monster_spawn, **).resolve! }.message
  end

  test 'without anything, a player has the Unarmed Strike and can flee' do
    assert_equal %w[unarmed_strike flee], offered
  end

  test 'a weapon gives all of its moves, in its order, and takes the place of the Unarmed Strike' do
    wield('test_stab', 'basic_attack')

    assert_equal %w[test_stab basic_attack flee], offered
    assert_equal 'Unarmed Strike is only possible without a weapon.', refusal('unarmed_strike')
  end

  test 'other gear adds its moves after those of the weapon, and the same move is there once' do
    wear('test_cleanse', 'test_stab')
    wield('test_stab')

    assert_equal %w[test_stab test_cleanse flee], offered
  end

  test 'gear only counts when it is worn, and anything else when it is carried' do
    carry('test_venom', type: 'ring')
    carry('test_cleanse', type: 'musical_instrument')

    assert_equal %w[unarmed_strike test_cleanse flee], offered
    assert_equal 'Nothing you wear or carry lets you use Test Venom.', refusal('test_venom')
  end

  test 'a move with a weapon needs one, whatever item has it' do
    wear('test_stab')

    assert_equal %w[unarmed_strike flee], offered
    assert_equal 'Test Stab needs a weapon. Equip one first.', refusal('test_stab')
  end

  test 'a move that uses up its item says which one, and any item can have it' do
    first = carry('test_potion', type: 'potion')
    carry('test_potion', type: 'food')
    actions = ActionHelper.actor(@player).available_battle_actions(battle)

    assert_equal({ 'unarmed_strike' => nil, 'test_potion' => first.id, 'flee' => nil },
                 actions.to_h { |action| action.values_at(:key, :inventory_item_id) },)
  end

  test 'an item is only used up by a move that it has, and gear only while it is worn' do
    potion = carry('test_potion', type: 'potion')
    stone = carry
    ring = carry('test_potion', type: 'ring')
    use = ->(item) { ActionResolver.new(actor: @player, action_type: 'test_potion', inventory_item: item).resolve! }

    assert use.call(potion)
    [stone, ring].each { |item| assert_raises(ActionResolverError) { use.call(item) } }
    @player.equip_item(ring, true)
    assert use.call(ring.reload)
  end

  test 'outside battle only what is not an attack' do
    wield('test_stab', 'test_cleanse')
    carry('test_potion', type: 'potion')

    assert_equal %w[test_cleanse test_potion], ActionHelper.actor(@player).available_actions.map(&:key)
  end

  test 'a move is played with the item that gives it' do
    wield('test_stab')
    battle.take_turn!(action_type_key: 'test_stab', turn: battle.next_turn, rng: FixedRolls.new('hit', 'miss'))

    assert_equal ['test_stab'], battle.actions.where(actor: @player).pluck(:action_type_key)
    assert_raises(Battle::InvalidMove) { battle.reload.take_turn!(action_type_key: 'test_venom', turn: battle.next_turn) }
  end

  test 'a weapon whose moves are all gone from the code still leaves fleeing' do
    wield('test_stab').item.update_columns(action_type_keys: %w[gone]) # rubocop:disable Rails/SkipsModelValidations

    assert_equal %w[flee], offered
  end

  test 'a monster whose moves are all gone from the code skips its turn' do
    wield('test_stab')
    @monster_spawn.monster.update_columns(action_type_keys: %w[gone]) # rubocop:disable Rails/SkipsModelValidations
    battle.take_turn!(action_type_key: 'test_stab', turn: 1, rng: FixedRolls.new('miss'))

    assert_equal ['skip'], battle.actions.where(actor: @monster_spawn).pluck(:action_type_key)
  end
end
