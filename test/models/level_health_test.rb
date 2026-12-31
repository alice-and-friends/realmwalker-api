# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'

# rubocop:disable Rails/SkipsModelValidations
# A player's max HP is 100 + 20 per level, and stays right when the level changes (LevelHealth).
# Pinned: poison does 3 damage per stack every 60 s, a basic attack does 5.
class LevelHealthTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
  end

  teardown { Timecop.return }

  def health(player = @player)
    player.reload.attributes.values_at('level', 'hp', 'max_hp')
  end

  def in_memory
    [@player.level, @player[:hp], @player[:max_hp]]
  end

  def xp_for(level)
    User.total_xp_needed_for_level(level)
  end

  test 'a new player has 120 HP, and one created at a higher level has that much' do
    assert_equal [1, 120, 120], health
    assert_equal [2100, 2100], [User.new(level: 100).hp, User.new(level: 100).max_hp]
  end

  test 'a new level raises HP by as much as the maximum' do
    @player.update_columns(hp: 50)
    @player.gains_or_loses_xp(xp_for(3))
    assert_equal [3, 90, 160], in_memory
    assert_equal [3, 90, 160], health
  end

  test 'XP without a new level changes nothing' do
    @player.update_columns(hp: 50)
    @player.gains_or_loses_xp(10)
    assert_equal [1, 50, 120], health
  end

  test 'a lost level caps HP at the new maximum' do
    @player.gains_or_loses_xp(xp_for(5))
    assert_equal [5, 200, 200], health
    @player.gains_or_loses_xp(xp_for(3) - xp_for(5))
    assert_equal [3, 160, 160], health
    @player.update_columns(hp: 30)
    @player.gains_or_loses_xp(-xp_for(3))
    assert_equal [1, 30, 120], health
  end

  test '0 HP stays 0' do
    @player.update_columns(hp: 0)
    @player.gains_or_loses_xp(xp_for(5))
    assert_equal [5, 0, 200], health
    @player.gains_or_loses_xp(-xp_for(5))
    assert_equal [1, 0, 120], health
  end

  test 'saving a level directly works too, and HP that is set with it is kept' do
    @player.update!(level: 4)
    assert_equal [4, 180, 180], health
    @player.update!(level: 6, hp: 7)
    assert_equal [6, 7, 220], health
    assert_not @player.update(level: 0)
  end

  test 'a copy that is out of date adds to the real HP, not to what it remembers' do
    stale = User.find(@player.id)
    @player.update_columns(hp: 40)
    stale.gains_or_loses_xp(xp_for(2))
    assert_equal [2, 60, 140], health

    stale = User.find(@player.id)
    @player.update_columns(hp: 30)
    stale.update!(level: 3)
    assert_equal [3, 50, 160], health
  end

  # Pinned: full HP in 8 hours, so 15 HP an hour at 120
  test 'the time until the new level regenerates at the old rate' do
    @player.settle!
    @player.update_columns(hp: 50)
    Timecop.freeze(@t0 + 2.hours)
    @player.gains_or_loses_xp(xp_for(2))
    assert_equal [2, 100, 140], health
    assert_equal @t0 + 2.hours, @player.hp_regen_settled_at
  end

  # --- Winning

  def battle_against(level)
    @monster_spawn = MonsterSpawn.create!(level: level)
    Battle.start!(@player, @monster_spawn)
  end

  def play(battle, *rolls)
    battle.take_turn!(action_type_key: 'basic_attack', turn: battle.next_turn, rng: FixedRolls.new(*rolls))
  end

  test 'levelling up after a win' do
    battle = battle_against(3)
    @player.update_columns(hp: 50)
    @monster_spawn.update_columns(hp: 1)
    play(battle, 'hit')
    level = @player.reload.level
    assert_operator level, :>, 1
    assert_equal [level, 50 + (20 * (level - 1)), 100 + (20 * level)], health
  end

  test 'poison that is due right after the win does not kill twice or take the XP back' do
    battle = battle_against(3)
    @player.apply_condition!('poison', source: @monster_spawn)
    @player.update_columns(hp: 3)
    @monster_spawn.update_columns(hp: 1)
    play(battle, 'hit')
    xp = @player.reload.xp
    level = @player.level
    assert_equal 1200, xp
    Timecop.freeze(@t0 + 60)
    @player.settle!
    assert_equal [level, 20 * (level - 1), 100 + (20 * level), 1200], health + [@player.xp]
  end

  test 'a tick that comes due while the win is being paid waits until after it' do
    @player.apply_condition!('poison')
    @player.update_columns(hp: 3)
    Timecop.freeze(@t0 + 59.5)
    battle = battle_against(3)
    @monster_spawn.update_columns(hp: 1)
    clock = Time.current
    Time.stub(:current, -> { clock += 1.second }) { play(battle, 'hit') } # Every read of the clock is a second later
    assert_equal [1200, 0], [@player.reload.xp, deaths]
    assert_equal 3 + (20 * (@player.level - 1)), @player[:hp]
  end

  # --- Dying

  def deaths
    Action.deaths_of(@player).count
  end

  test 'dying in battle with a level loss' do
    @player.gains_or_loses_xp(xp_for(5))
    battle = battle_against(1)
    @player.update_columns(hp: 5)
    play(battle, 'miss', 'hit')
    assert_equal 'lost', battle.reload.end_reason
    level = @player.reload.level
    assert_operator level, :<, 5
    assert_equal [level, 0, 100 + (20 * level)], health
    assert_equal [1, [5, level]], [deaths, battle.death.values_at('level_before', 'level_after')]

    @player.respawn!
    assert_equal [level, 100 + (20 * level), 100 + (20 * level)], health
  end

  test 'dying of poison on the map with a level loss' do
    @player.gains_or_loses_xp(xp_for(5))
    @player.update_columns(hp: 3)
    2.times { |i| @player.apply_condition!('poison', source: (MonsterSpawn.first if i.zero?)) } # Both are due at once
    copy = User.find(@player.id)
    Timecop.freeze(@t0 + 60)
    @player.settle!
    level = @player.level
    assert_operator level, :<, 5
    assert_equal [level, 0, 100 + (20 * level)], in_memory, "the caller's object knows the new maximum"
    assert_equal in_memory, health

    copy.settle! # As another request would
    assert_equal [@player.level, 0, @player.max_hp], [copy.level, copy.hp, copy.max_hp]
    assert_equal 1, deaths
    assert_equal 1, ConditionTick.where(subject: @player, event: 'tick').count
  end

  test 'dying of the cost of a move, while the target is hit by nothing' do
    @player.gains_or_loses_xp(xp_for(5))
    @player.update_columns(hp: 5)
    monster_spawn = MonsterSpawn.create!
    ActionResolver.new(actor: @player, action_type: 'test_sacrifice', target: monster_spawn, roll: 'hit').execute!
    level = @player.reload.level
    assert_equal [level, 0, 100 + (20 * level), 1], health + [deaths]
    assert_operator level, :<, 5
    assert_equal monster_spawn.max_hp, monster_spawn.reload.hp
  end

  test 'a rolled back death takes the level and the maximum back' do
    @player.gains_or_loses_xp(xp_for(5))
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison')
    Timecop.freeze(@t0 + 60)
    ActiveRecord::Base.transaction(requires_new: true) do
      User.find(@player.id).settle!
      raise ActiveRecord::Rollback
    end
    assert_equal [5, 3, 200, 0], health + [deaths]
  end

  test 'XP for someone whose poison turns out to be deadly: the death counts, then the XP' do
    @player.gains_or_loses_xp(xp_for(5))
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison')
    stale = User.find(@player.id)
    Timecop.freeze(@t0 + 60)
    stale.gains_or_loses_xp(1)
    after_death = xp_for(5) - Action.deaths_of(@player).last.result_data['xp_lost']
    assert_equal [after_death + 1, 0, 1], [@player.reload.xp, @player[:hp], deaths]
  end
end
# rubocop:enable Rails/SkipsModelValidations
