# frozen_string_literal: true

require 'test_helper'

# Placeholder numbers from ConditionTypes: poison -5 HP every 60 s for 10 min, regeneration +1 HP every 60 s, permanent.
class ConditionEvaluatorTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 100, max_hp: 100)
    @dragon = Dungeon.create!
    @dragon.update_columns(hp: 200, max_hp: 200)
  end

  test 'nothing is due before the first tick' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    result = @player.evaluate_conditions!(now: @t0 + 59.seconds)

    assert_empty result.ticks
    assert_equal 100, @player.reload.hp
  end

  test 'poison ticks on time, is logged with its source, then expires' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)

    result = @player.evaluate_conditions!(now: @t0 + 60.seconds)
    assert_equal 1, result.ticks.size
    assert_equal 95, @player.reload.hp

    tick = @player.condition_ticks.chronological.last
    assert_equal 'poison', tick.condition_key
    assert_equal @dragon, tick.source
    assert_equal @t0 + 60.seconds, tick.due_at
    assert_equal(-5, tick.hp_delta)

    result = @player.evaluate_conditions!(now: @t0 + 10.minutes)
    assert_equal 9, result.ticks.size
    assert_equal 50, @player.reload.hp
    assert_not @player.affected_by?('poison'), 'poison should have expired'

    result = @player.evaluate_conditions!(now: @t0 + 1.hour)
    assert_not result.changed?
    assert_equal 50, @player.reload.hp
    assert_equal 10, @player.condition_ticks.count
  end

  test 'evaluating twice at the same time changes nothing' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    @player.evaluate_conditions!(now: @t0 + 3.minutes)
    hp = @player.reload.hp
    tick_count = @player.condition_ticks.count

    result = @player.evaluate_conditions!(now: @t0 + 3.minutes)
    assert_not result.changed?
    assert_equal hp, @player.reload.hp
    assert_equal tick_count, @player.condition_ticks.count
  end

  test 'regeneration heals up to max hp and stays' do
    @player.update_columns(hp: 90)
    @player.apply_condition!('regeneration', now: @t0)

    result = @player.evaluate_conditions!(now: @t0 + 1.hour)
    assert_equal 100, @player.reload.hp
    assert_equal 10, result.ticks.size, 'only ticks that changed hp are logged'
    assert @player.affected_by?('regeneration'), 'regeneration is permanent'

    regeneration = @player.condition_instances.find_by!(key: 'regeneration')
    assert_operator regeneration.next_tick_at, :>, @t0 + 1.hour
    assert_operator regeneration.next_tick_at, :<=, @t0 + 1.hour + 60.seconds
  end

  test 'a long absence at full hp is skipped ahead without logging' do
    @player.apply_condition!('regeneration', now: @t0)
    result = @player.evaluate_conditions!(now: @t0 + 30.days)

    assert_empty result.ticks
    regeneration = @player.condition_instances.find_by!(key: 'regeneration')
    assert_operator regeneration.next_tick_at, :>, @t0 + 30.days
    assert_operator regeneration.next_tick_at, :<=, @t0 + 30.days + 60.seconds
  end

  test 'regeneration and poison interleave in time order' do
    @player.apply_condition!('regeneration', now: @t0)
    @player.apply_condition!('poison', source: @dragon, now: @t0)

    # Every minute regeneration ticks first (older condition), then poison.
    # The first regeneration tick is at full hp and does nothing: 100 + 9 - 50 = 59.
    @player.evaluate_conditions!(now: @t0 + 10.minutes)
    assert_equal 59, @player.reload.hp
  end

  test 'poison from two casters is attributed to each caster' do
    alice = generate_test_user
    bob = generate_test_user
    @dragon.apply_condition!('poison', source: alice, now: @t0)
    @dragon.apply_condition!('poison', source: bob, now: @t0 + 30.seconds)
    assert_equal 2, @dragon.condition_instances.count

    result = @dragon.evaluate_conditions!(now: @t0 + 3.minutes)
    sources = result.ticks.map(&:source_id)
    assert_equal [alice.id, bob.id, alice.id, bob.id, alice.id], sources

    damage_by_source = @dragon.condition_ticks.group(:source_id).sum(:hp_delta)
    assert_equal(-15, damage_by_source[alice.id])
    assert_equal(-10, damage_by_source[bob.id])
    assert_equal 175, @dragon.reload.hp
  end

  test 'reaching zero hp is reported with overkill, and nothing more is logged at zero' do
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison', source: @dragon, now: @t0)

    result = @player.evaluate_conditions!(now: @t0 + 5.minutes)
    assert result.reached_zero
    assert_equal 0, @player.reload.hp
    assert_equal 1, result.ticks.size
    assert_equal 2, result.ticks.first.overkill
  end
end
