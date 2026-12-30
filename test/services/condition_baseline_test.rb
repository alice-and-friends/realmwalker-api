# frozen_string_literal: true

require 'test_helper'

# The real placeholder numbers for poison, bleeding and basic regeneration (Tibia baseline, Alice 2026-12-24).
# Tests of the mechanics use FixedConditionNumbers instead, so only this file changes when these are balanced.
class ConditionBaselineTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: @t0, hp_regen_progress: 0) # rubocop:disable Rails/SkipsModelValidations
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.update_columns(hp: 100, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
  end

  teardown do
    Timecop.return
  end

  def hp_after(subject, duration)
    Timecop.freeze(@t0 + duration)
    subject.settle!.value
  end

  test 'poison deals 3 damage every 4 seconds for 40 seconds, 30 in total' do
    @monster_spawn.apply_condition!('poison', source: @player) # Monster spawns don't regenerate, so only the poison counts

    assert_equal 100, hp_after(@monster_spawn, 3.seconds)
    assert_equal 97, hp_after(@monster_spawn, 4.seconds)
    assert_equal 73, hp_after(@monster_spawn, 39.seconds)
    assert_equal 70, hp_after(@monster_spawn, 40.seconds)
    assert_not @monster_spawn.affected_by?('poison')
    assert_equal 70, hp_after(@monster_spawn, 10.minutes)
  end

  test 'bleeding deals 2 bleeding damage every 4 seconds for 20 seconds, 10 in total' do
    @monster_spawn.apply_condition!('bleeding', source: @player)

    assert_equal 100, hp_after(@monster_spawn, 3.seconds)
    assert_equal 98, hp_after(@monster_spawn, 4.seconds)
    assert_equal 92, hp_after(@monster_spawn, 19.seconds)
    assert_equal 90, hp_after(@monster_spawn, 20.seconds)
    assert_not @monster_spawn.affected_by?('bleeding')
    assert_equal ['bleeding'], @monster_spawn.condition_ticks.map { |tick| tick.result['damage_type'] }.uniq
  end

  test 'a player at 100 max HP regenerates 1 HP every 6 seconds' do
    assert_equal 50, hp_after(@player, 5.seconds)
    assert_equal 51, hp_after(@player, 6.seconds)
    assert_equal 60, hp_after(@player, 1.minute)
  end

  test 'regeneration is proportional to max HP: any player is full after 10 minutes' do
    @player.update_columns(hp: 1, max_hp: 250) # rubocop:disable Rails/SkipsModelValidations

    assert_equal 126, hp_after(@player, 5.minutes)
    assert_equal 250, hp_after(@player, 10.minutes)
  end
end
