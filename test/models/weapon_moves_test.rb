# frozen_string_literal: true

require 'test_helper'

# Every weapon names the move it attacks with, and the move carries the damage type (Alice, 2026-12-31)
class WeaponMovesTest < ActiveSupport::TestCase
  include RealActionTypes

  setup do
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
  end

  def weapon(move)
    Item.create!(id: Item.maximum(:id) + 1, name: "Test weapon #{Item.count}", type: 'weapon', icon: 'test', rarity: 'common',
                 attack: 8, weapon_ability: 'STR', basic_attack: move,)
  end

  def wield(move)
    @player.equip_item(@player.gain_item(weapon(move)), true)
    @player.reload.remove_instance_variable(:@equipped_items)
  end

  def refusal(move)
    assert_raises(ActionResolverError) { ActionResolver.new(actor: @player, action_type: move, target: @monster_spawn).resolve! }.message
  end

  test 'there is a move for each physical damage type' do
    { 'bash' => 'bludgeoning', 'slash' => 'slashing', 'stab' => 'piercing' }.each do |key, damage_type|
      move = ActionTypes.find(key)
      assert_equal ['required', [damage_type]], [move.weapon, move.damage_types], key
    end
  end

  test "a player attacks with their weapon's move, and with no other basic attack" do
    wield('slash')
    battle = Battle.start!(@player, @monster_spawn)
    offered = ActionHelper.actor(@player).available_battle_actions(battle).pluck(:key)

    assert_equal ['slash'], offered & %w[basic_attack bash slash stab unarmed_strike]
    assert_equal "Your weapon can't do that. It attacks with Slash.", refusal('stab')
    assert_equal "Your weapon can't do that. It attacks with Slash.", refusal('basic_attack')
  end

  test 'a weapon without a move still has the plain attack' do
    wield(nil)

    assert_equal 'basic_attack', ActionTypes.basic_attack_of(@player).key
  end

  test 'a monster spawn keeps the plain attack for now' do
    assert_equal 'basic_attack', ActionTypes.basic_attack_of(@monster_spawn).key
  end

  test 'only a weapon has a basic attack, and only a move that needs a weapon can be it' do
    %w[flee unarmed_strike health_potion nonsense].each do |key|
      item = Item.new(id: Item.maximum(:id) + 1, name: 'Stick', type: 'weapon', icon: 'test', rarity: 'common', attack: 1,
                      weapon_ability: 'STR', basic_attack: key,)
      assert_not item.valid?, key
      assert item.errors.key?(:basic_attack), key
    end
    ring = Item.new(id: Item.maximum(:id) + 1, name: 'Band', type: 'ring', icon: 'test', rarity: 'common', basic_attack: 'slash')
    assert_not ring.valid?
  end

  test 'the starting Shortsword slashes' do
    assert_equal 'slash', Item.find_by!(name: 'Shortsword').basic_attack
  end
end
