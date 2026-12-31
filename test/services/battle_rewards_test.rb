# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'

# XP for a won battle: everyone who helped gets the full XP, once (BattleRewards).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack every 60 seconds or once per turn. A strike does 5.
class BattleRewardsTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @killer = generate_test_user
    @other = generate_test_user
    @monster_spawn = MonsterSpawn.create!(level: 3)
    [@killer, @other, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    @xp = @monster_spawn.monster.xp
    @battle = Battle.start!(@killer, @monster_spawn)
  end

  teardown do
    Timecop.return
  end

  def play(battle, key, *rolls)
    battle.take_turn!(action_type_key: key, turn: battle.next_turn, rng: FixedRolls.new(*rolls))
  end

  def kill!
    @monster_spawn.update_columns(hp: 1)
    play(@battle, 'basic_attack', 'hit')
  end

  def later(seconds = 10)
    Timecop.freeze(Time.current + seconds)
  end

  def gained(player, battle)
    [player.reload.xp, battle.reload.rewards&.fetch('xp_gained')]
  end

  test 'the killer gets the full XP of the monster and can level up' do
    assert_equal 1200, @xp
    kill!
    assert_equal [@xp, @xp], gained(@killer, @battle)
    assert_equal({ 'xp_gained' => 1200, 'level_before' => 1, 'level_after' => @killer.level }, @battle.rewards.except('loot'))
    assert_operator @killer.level, :>, 1
    assert_equal @killer.level, @battle.player.level
  end

  test 'a helper gets the full XP too, on their next move, even if that is fleeing' do
    %w[basic_attack flee].each do |move|
      @monster_spawn.update_columns(hp: 100, status: 'active', defeated_at: nil)
      @battle = Battle.start!(@killer, @monster_spawn) unless @battle.battle_ongoing?
      helping = Battle.start!(@other, @monster_spawn)
      play(helping, 'basic_attack', 'hit', 'miss')
      later
      kill!
      later
      assert_difference(-> { @other.reload.xp }, @xp) { play(helping, move) }
      assert_equal ['won', @xp], [helping.reload.end_reason, helping.rewards['xp_gained']]
      later
      @battle.reload
    end
  end

  test 'poison alone is help' do
    helping = Battle.start!(@other, @monster_spawn)
    @monster_spawn.apply_condition!('poison', source: @other, battle: helping)
    play(helping, 'basic_attack', 'miss', 'miss')
    kill!
    play(helping, 'basic_attack')
    assert_equal [@xp, @xp], gained(@other, helping)
  end

  test 'poison from before the battle counts only if it hurt the monster spawn during the battle' do
    @monster_spawn.apply_condition!('poison', source: @other)
    later 65
    @monster_spawn.settle!
    helping = Battle.start!(@other, @monster_spawn)
    kill!
    play(helping, 'basic_attack')
    assert_equal [0, 0], gained(@other, helping)

    @monster_spawn.update_columns(hp: 100, status: 'active', defeated_at: nil)
    later
    @battle = Battle.start!(@killer, @monster_spawn)
    helping = Battle.start!(@other, @monster_spawn)
    later 60
    @monster_spawn.settle!
    kill!
    play(helping, 'basic_attack')
    assert_equal [@xp, @xp], gained(@other, helping)
  end

  test 'a bystander who did no damage wins, with 0 XP' do
    watching = Battle.start!(@other, @monster_spawn)
    play(watching, 'basic_attack', 'miss', 'miss')
    play(watching, 'test_cleanse', 'miss', 'miss')
    kill!
    play(watching, 'basic_attack')
    assert_equal 'won', watching.reload.end_reason
    assert_equal({ 'xp_gained' => 0, 'level_before' => 1, 'level_after' => 1 }, watching.rewards)
    assert_equal 0, @other.reload.xp
  end

  test 'a cost the player pays is not damage to the monster spawn' do
    watching = Battle.start!(@other, @monster_spawn)
    play(watching, 'test_sacrifice', 'miss', 'miss')
    assert_operator @other.reload[:hp], :<, 100
    kill!
    play(watching, 'basic_attack')
    assert_equal [0, 0], gained(@other, watching)
  end

  test 'whoever fled before the defeat gets nothing, and their old damage does not count in a new battle' do
    fled = Battle.start!(@other, @monster_spawn)
    play(fled, 'test_venom', 'hit', 'miss')
    play(fled, 'flee')
    later
    again = Battle.start!(@other, @monster_spawn)
    kill!
    assert_equal [0, nil], gained(@other, fled)
    play(again, 'basic_attack')
    assert_equal [0, 0], gained(@other, again)
  end

  test 'losing gives nothing, and neither does abandoning' do
    @killer.update_columns(hp: 5)
    play(@battle, 'basic_attack', 'hit', 'hit')
    assert_equal ['lost', nil], [@battle.reload.end_reason, @battle.rewards]

    battle = Battle.start!(@other, @monster_spawn)
    play(battle, 'basic_attack', 'hit', 'miss')
    battle.abandon!
    assert_equal [0, nil], gained(@other, battle)
  end

  test 'a winner who is dead gets no XP' do
    play(@battle, 'basic_attack', 'hit', 'miss')
    [@killer, @monster_spawn].each { |entity| entity.update_columns(hp: 0) }
    play(@battle, 'basic_attack')
    assert_not @battle.reload.rewards.key?('loot')
    assert_equal ['won', 0], [@battle.reload.end_reason, @battle.rewards['xp_gained']]
    assert_equal 0, @killer.reload.xp
  end

  # --- Loot

  # The monster drops this in every roll, and gold
  def drops!
    @crystal = Item.always.first!
    @monster_spawn.monster.lootable_items = [@crystal]
    @monster_spawn.monster.update_columns(drops_gold: true)
  end

  # What the player has now: gold, and how many crystals
  def owns(player)
    [player.inventory.reload.gold, player.inventory_items.where(item: @crystal).count]
  end

  def loot_of(battle)
    battle.reload.rewards['loot']
  end

  test 'the loot is in the inventory when the battle ends, and stored with it' do
    drops!
    gold, = owns(@killer)
    kill!
    assert_equal [gold + loot_of(@battle)['gold'], 1], owns(@killer)
    crystal = ItemSerializer.new(@crystal).as_json.deep_stringify_keys
    assert_equal({ 'empty' => false, 'items' => [crystal] }, loot_of(@battle).except('gold'))
  end

  test 'every player who helped gets loot of their own, others get none' do
    drops!
    helping = Battle.start!(@other, @monster_spawn)
    play(helping, 'basic_attack', 'hit', 'miss')
    bystander = generate_test_user
    watching = Battle.start!(bystander, @monster_spawn)
    kill!
    [helping, watching].each { |battle| play(battle, 'basic_attack') }
    assert_equal([1, 1, 0], [@killer, @other, bystander].map { |player| owns(player).last })
    assert_not watching.reload.rewards.key?('loot')
  end

  test 'a monster that carried nothing gives empty loot' do
    drops!
    @monster_spawn.monster.lootable_items = []
    @monster_spawn.monster.update_columns(drops_gold: false)
    assert_no_difference(-> { InventoryTransaction.count }) { kill! }
    assert_equal({ 'empty' => true, 'gold' => 0, 'items' => [] }, loot_of(@battle))
  end

  test 'what a dead player lost stays for whoever searches the site first' do
    drops!
    lost = InventoryItem.create!(item: Item.find_by!(name: 'Amulet of Loss'), inventory: @monster_spawn.inventory)
    kill!
    assert_equal [@crystal.id], loot_of(@battle)['items'].pluck('id')
    first, second = [@other, @killer].map { |player| MonsterSpawn.find(@monster_spawn.id).handle_search_by(player).items }
    assert_includes first, lost.item
    assert_not_includes second, lost.item
  end

  test 'if the loot cannot be given, the battle is not won either, and the same turn can be played again' do
    drops!
    missing = Item.new(@crystal.attributes.merge('id' => 0)) # Not in the database
    generator = LootGenerator.instance_method(:generate_loot)
    LootGenerator.define_method(:generate_loot) { LootContainer.new.tap { |container| container.add_item(missing) } }
    begin
      assert_raises(LootContainer::NotGranted) { kill! }
    ensure
      LootGenerator.define_method(:generate_loot, generator)
    end
    assert_equal [[0, nil], true, 0], [gained(@killer, @battle), @battle.battle_ongoing?, owns(@killer).last]
    @battle = Battle.find(@battle.id)
    kill!
    assert_equal 1, owns(@killer).last
  end

  test 'it is paid once' do
    drops!
    round = kill!
    loot = loot_of(@battle)
    assert_no_difference([-> { @killer.reload.xp }, -> { @killer.inventory.reload.gold }, -> { @killer.inventory_items.count }]) do
      assert_equal round, @battle.take_turn!(action_type_key: 'basic_attack', turn: round.turn)
      assert_raises(Battle::NotOngoing) { @battle.end!(reason: 'won', winner: @killer) }
      assert_raises(Battle::NotOngoing) { @battle.take_turn!(action_type_key: 'basic_attack', turn: round.turn + 1) }
    end
    assert_equal loot, loot_of(@battle)
  end

  test 'at the XP limit it says what was really added' do
    @killer.gains_or_loses_xp(User::MAX_XP - 100)
    kill!
    assert_equal [User::MAX_XP, 100], gained(@killer, @battle)
  end

  test 'if the battle is rolled back, so is the XP' do
    ActiveRecord::Base.transaction(requires_new: true) do
      kill!
      raise ActiveRecord::Rollback
    end
    assert_equal [0, nil], gained(@killer, @battle)
    assert @battle.battle_ongoing?
  end
end
