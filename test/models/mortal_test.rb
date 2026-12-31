# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Dying outside battle and respawning (docs/death.md). Dying in battle: battle_round_test.rb.
# Pinned: poison does 3 damage per stack every 60 s, 10 times.
class MortalTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @player.gains_or_loses_xp(700) # Level 3
    @shortsword = give_spare_shortsword(@player)
  end

  teardown { Timecop.return }

  def poison_to_death
    @player.settle!
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison')
    Timecop.freeze(1.minute.from_now)
    @player.settle!
  end

  def deaths
    Action.deaths_of(@player).count
  end

  test 'poison on the map kills with full penalties, once, and the items are gone' do
    poison_to_death
    assert @player.dead?
    assert_equal 486, @player.xp, "the caller's object shows the loss too"
    assert_equal 486, @player.reload.xp
    assert_not InventoryItem.exists?(@shortsword.id)
    assert_equal [214, 3], @player.current_death.values_at('xp_lost', 'level_before')
    assert_includes @player.current_death['items_lost'], { 'name' => 'Shortsword', 'quantity' => 1, 'text' => 'a Shortsword' }

    Timecop.freeze(1.hour.from_now)
    @player.settle!
    assert_equal [0, 486, 1], [@player.hp, @player.reload.xp, deaths]
  end

  test 'a stale copy of the player that settles later applies no second penalty' do
    @player.settle!
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison')
    copies = Array.new(2) { User.find(@player.id) }
    Timecop.freeze(@t0 + 5.minutes)
    copies.each(&:settle!)
    assert_equal [486, 486, 1], copies.map(&:xp) + [deaths]
  end

  test 'a rolled back death leaves nothing behind' do
    @player.settle!
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison')
    Timecop.freeze(@t0 + 1.minute)
    ActiveRecord::Base.transaction(requires_new: true) do
      User.find(@player.id).settle!
      raise ActiveRecord::Rollback
    end
    assert_equal [700, 0], [@player.reload.xp, deaths]
    @player.settle!
    assert_equal [486, 1], [@player.xp, deaths]
  end

  test 'an action outside battle can kill too' do
    monster_spawn = MonsterSpawn.create!
    equip_shortsword(@player) # It has the move
    @player.update_columns(hp: 5)
    ActionResolver.new(actor: @player, action_type: 'test_sacrifice', target: monster_spawn, roll: 'miss').execute!
    assert @player.reload.dead?
    assert_equal [486, 1], [@player.xp, deaths]
  end

  test 'an amulet of life saves xp and items and is used up' do
    amulet = @player.gain_item(Item.find_by!(name: 'Amulet of Life'))
    @player.equip_item(amulet, true)
    poison_to_death
    assert_equal ['Amulet of Life', 0, []], @player.current_death.values_at('amulet_used', 'xp_lost', 'items_lost')
    assert_not InventoryItem.exists?(amulet.id)
    assert InventoryItem.exists?(@shortsword.id)
  end

  test 'an amulet of loss saves the items only' do
    amulet = @player.gain_item(Item.find_by!(name: 'Amulet of Loss'))
    @player.equip_item(amulet, true)
    poison_to_death
    assert_equal ['Amulet of Loss', 214, []], @player.current_death.values_at('amulet_used', 'xp_lost', 'items_lost')
    assert InventoryItem.exists?(@shortsword.id)
  end

  test 'respawning gives full HP and clears harmful conditions only' do
    poison_to_death
    @player.apply_condition!('regeneration')
    @player.respawn!
    assert_equal [@player.max_hp, ['regeneration']], [@player.hp, @player.conditions.map(&:key)]
    assert_not @player.dead?
    assert_nil @player.current_death

    Timecop.freeze(1.hour.from_now)
    @player.settle!
    assert_equal @player.max_hp, @player.hp
  end

  test 'respawning does nothing to someone who is alive' do
    @player.settle!
    @player.update_columns(hp: 40)
    @player.apply_condition!('poison')
    @player.respawn!
    assert_equal [40, true], [@player.hp, @player.affected_by?('poison')]
  end

  test 'a second death after respawning counts' do
    poison_to_death
    @player.respawn!
    poison_to_death
    assert_equal 2, deaths
    assert_not_nil @player.current_death
  end

  test 'no respawn during a battle, and 0 HP is not dead until it ends' do
    monster_spawn = MonsterSpawn.create!
    battle = Battle.start!(@player, monster_spawn)
    @player.update_columns(hp: 0)
    assert_not @player.dead?
    assert_raises(Mortal::InBattle) { @player.respawn! }

    battle.abandon!
    assert_equal [true, 1], [@player.reload.dead?, deaths]
    assert_equal monster_spawn.inventory, @shortsword.reload.inventory
  end
end
