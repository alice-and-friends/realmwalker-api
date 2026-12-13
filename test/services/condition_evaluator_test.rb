# frozen_string_literal: true

require 'test_helper'

# Placeholder numbers from ConditionTypes: poison 3 damage per stack every 60 s for 10 min, regeneration (bonus) +1 HP
# every 60 s, permanent. Basic regeneration (Regenerates) also runs: 100 max HP / 8 h = 12.5 HP/h, about 0.21 HP per
# minute below max HP. The tests below account for it explicitly; test/services/regeneration_test.rb tests it.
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
    assert_equal 97, @player.reload.hp

    tick = @player.condition_ticks.chronological.last
    assert_equal 'poison', tick.condition_key
    assert_equal @dragon, tick.source
    assert_equal @t0 + 60.seconds, tick.due_at
    assert_equal(-3, tick.hp_delta)
    assert_equal 'tick', tick.event
    assert_equal 'damage', tick.effect_type
    assert_equal 'poison', tick.result['damage_type']
    assert_equal 'self', tick.result['role']

    result = @player.evaluate_conditions!(now: @t0 + 10.minutes)
    assert_equal 9, result.ticks.size
    # 100 - 30 poison + 1 basic regeneration (9 minutes below max: 1.875 HP, 0.875 carried over)
    assert_equal 71, @player.reload.hp
    assert_not @player.affected_by?('poison'), 'poison should have expired'

    result = @player.evaluate_conditions!(now: @t0 + 1.hour)
    assert_empty result.ticks
    assert_empty result.expired
    assert_equal 11, result.regenerated, '0.875 carried over + 50 minutes at 12.5 HP/h = 11.29'
    assert_equal 82, @player.reload.hp
    assert_equal 10, @player.condition_ticks.count, 'basic regeneration is not logged'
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
    # Basic regeneration adds 1 of the 10 points (after 5 minutes), so bonus regeneration ticks 9 times
    assert_equal 1, result.regenerated
    assert_equal 9, result.ticks.size, 'only ticks that changed hp are logged'
    assert @player.affected_by?('regeneration'), 'regeneration is permanent'

    regeneration = @player.condition_instances.find_by!(key: 'regeneration')
    assert_operator regeneration.next_tick_at, :>, @t0 + 1.hour
    assert_operator regeneration.next_tick_at, :<=, @t0 + 1.hour + 60.seconds
  end

  test 'regeneration does not revive from 0 hp, but heals again once hp is above 0' do
    @player.update_columns(hp: 0)
    @player.apply_condition!('regeneration', now: @t0)

    result = @player.evaluate_conditions!(now: @t0 + 3.minutes)
    assert_empty result.ticks
    assert_equal 0, @player.reload.hp
    assert_equal 0, @player.condition_ticks.count
    regeneration = @player.condition_instances.find_by!(key: 'regeneration')
    assert_operator regeneration.next_tick_at, :>, @t0 + 3.minutes, 'skipped ticks are fast-forwarded'

    @player.update_columns(hp: 10)
    result = @player.evaluate_conditions!(now: @t0 + 6.minutes)
    assert_equal 13, @player.reload.hp
    assert_equal 3, result.ticks.size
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
    # The first regeneration tick is at full hp and does nothing: 100 + 9 - 30 = 79,
    # plus 1 from basic regeneration (9 minutes below max HP).
    result = @player.evaluate_conditions!(now: @t0 + 10.minutes)
    assert_equal 1, result.regenerated
    assert_equal 80, @player.reload.hp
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
    assert_equal(-9, damage_by_source[alice.id])
    assert_equal(-6, damage_by_source[bob.id])
    assert_equal 185, @dragon.reload.hp
  end

  test 'reaching zero hp is reported with overkill, and nothing more is logged at zero' do
    @player.update_columns(hp: 2)
    @player.apply_condition!('poison', source: @dragon, now: @t0)

    result = @player.evaluate_conditions!(now: @t0 + 5.minutes)
    assert result.reached_zero
    assert_equal 0, @player.reload.hp
    assert_equal 1, result.ticks.size
    assert_equal 1, result.ticks.first.overkill
  end

  test 'poison damage scales with stacks' do
    @player.apply_condition!('poison', source: @dragon, stacks: 3, now: @t0)
    @player.evaluate_conditions!(now: @t0 + 2.minutes)

    assert_equal 82, @player.reload.hp
    assert_equal [-9, -9], @player.condition_ticks.chronological.map(&:hp_delta)
  end

  test 'conditions without tick effects tick silently and expire' do
    @player.apply_condition!('sundered', source: @dragon, now: @t0)
    result = @player.evaluate_conditions!(now: @t0 + 4.minutes)
    assert_empty result.ticks
    assert @player.affected_by?('sundered')

    result = @player.evaluate_conditions!(now: @t0 + 5.minutes)
    assert_equal ['sundered'], result.expired.map(&:key)
    assert_not @player.affected_by?('sundered')
  end
end
