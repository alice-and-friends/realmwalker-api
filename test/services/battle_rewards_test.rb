# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'

# XP for a won battle: everyone who helped gets the full XP, once (BattleRewards).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack every 60 seconds or once per turn. A strike does 5.
class BattleRewardsTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @killer = generate_test_user
    @other = generate_test_user
    @dungeon = Dungeon.create!(level: 3)
    [@killer, @other, @dungeon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    @xp = @dungeon.monster.xp
    @battle = Battle.start!(@killer, @dungeon)
  end

  teardown do
    Timecop.return
  end

  def play(battle, key, *rolls)
    battle.take_turn!(action_type_key: key, turn: battle.next_turn, rng: FixedRolls.new(*rolls))
  end

  def kill!
    @dungeon.update_columns(hp: 1)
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
    assert_equal({ 'xp_gained' => 1200, 'level_before' => 1, 'level_after' => @killer.level }, @battle.rewards)
    assert_operator @killer.level, :>, 1
    assert_equal @killer.level, @battle.player.level
  end

  test 'a helper gets the full XP too, on their next move, even if that is fleeing' do
    %w[basic_attack flee].each do |move|
      @dungeon.update_columns(hp: 100, status: 'active', defeated_at: nil)
      @battle = Battle.start!(@killer, @dungeon) unless @battle.battle_ongoing?
      helping = Battle.start!(@other, @dungeon)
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
    helping = Battle.start!(@other, @dungeon)
    @dungeon.apply_condition!('poison', source: @other, battle: helping)
    play(helping, 'basic_attack', 'miss', 'miss')
    kill!
    play(helping, 'basic_attack')
    assert_equal [@xp, @xp], gained(@other, helping)
  end

  test 'poison from before the battle counts only if it hurt the dungeon during the battle' do
    @dungeon.apply_condition!('poison', source: @other)
    later 65
    @dungeon.settle!
    helping = Battle.start!(@other, @dungeon)
    kill!
    play(helping, 'basic_attack')
    assert_equal [0, 0], gained(@other, helping)

    @dungeon.update_columns(hp: 100, status: 'active', defeated_at: nil)
    later
    @battle = Battle.start!(@killer, @dungeon)
    helping = Battle.start!(@other, @dungeon)
    later 60
    @dungeon.settle!
    kill!
    play(helping, 'basic_attack')
    assert_equal [@xp, @xp], gained(@other, helping)
  end

  test 'a bystander who did no damage wins, with 0 XP' do
    watching = Battle.start!(@other, @dungeon)
    play(watching, 'basic_attack', 'miss', 'miss')
    play(watching, 'cleanse', 'miss', 'miss')
    kill!
    play(watching, 'basic_attack')
    assert_equal 'won', watching.reload.end_reason
    assert_equal({ 'xp_gained' => 0, 'level_before' => 1, 'level_after' => 1 }, watching.rewards)
    assert_equal 0, @other.reload.xp
  end

  test 'a cost the player pays is not damage to the dungeon' do
    watching = Battle.start!(@other, @dungeon)
    play(watching, 'blood_maledict', 'miss', 'miss')
    assert_operator @other.reload[:hp], :<, 100
    kill!
    play(watching, 'basic_attack')
    assert_equal [0, 0], gained(@other, watching)
  end

  test 'whoever fled before the defeat gets nothing, and their old damage does not count in a new battle' do
    fled = Battle.start!(@other, @dungeon)
    play(fled, 'venom_strike', 'hit', 'miss')
    play(fled, 'flee')
    later
    again = Battle.start!(@other, @dungeon)
    kill!
    assert_equal [0, nil], gained(@other, fled)
    play(again, 'basic_attack')
    assert_equal [0, 0], gained(@other, again)
  end

  test 'losing gives nothing, and neither does abandoning' do
    @killer.update_columns(hp: 5)
    play(@battle, 'basic_attack', 'hit', 'hit')
    assert_equal ['lost', nil], [@battle.reload.end_reason, @battle.rewards]

    battle = Battle.start!(@other, @dungeon)
    play(battle, 'basic_attack', 'hit', 'miss')
    battle.abandon!
    assert_equal [0, nil], gained(@other, battle)
  end

  test 'a winner who is dead gets no XP' do
    play(@battle, 'basic_attack', 'hit', 'miss')
    [@killer, @dungeon].each { |entity| entity.update_columns(hp: 0) }
    play(@battle, 'basic_attack')
    assert_equal ['won', 0], [@battle.reload.end_reason, @battle.rewards['xp_gained']]
    assert_equal 0, @killer.reload.xp
  end

  test 'it is paid once' do
    round = kill!
    assert_no_difference(-> { @killer.reload.xp }) do
      assert_equal round, @battle.take_turn!(action_type_key: 'basic_attack', turn: round.turn)
      assert_raises(Battle::NotOngoing) { @battle.end!(reason: 'won', winner: @killer) }
      assert_raises(Battle::NotOngoing) { @battle.take_turn!(action_type_key: 'basic_attack', turn: round.turn + 1) }
    end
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
