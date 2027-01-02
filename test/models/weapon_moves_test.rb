# frozen_string_literal: true

require 'test_helper'

# Every weapon has at least one move, and the move carries the damage type (Alice, 2026-12-31)
class WeaponMovesTest < ActiveSupport::TestCase
  include RealActionTypes

  test 'there is a move for each physical damage type that weapons do' do
    { 'bash' => 'bludgeoning', 'slash' => 'slashing', 'stab' => 'piercing' }.each do |key, damage_type|
      move = ActionTypes.find(key)
      assert_equal ['required', [damage_type]], [move.weapon, move.damage_types], key
    end
  end

  test 'a new player can slash with their Shortsword and flee, and nothing else' do
    player = generate_test_user
    battle = Battle.start!(player, MonsterSpawn.create!)

    assert_equal %w[slash flee], ActionHelper.actor(player).available_battle_actions(battle).pluck(:key)
  end

  test 'a Health Potion has its move' do
    assert_equal %w[health_potion], Item.find_by!(name: 'Health Potion').action_types.map(&:key)
  end
end
