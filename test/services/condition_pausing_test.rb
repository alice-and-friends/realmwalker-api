# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# In battle the condition clock pauses and each battle turn counts as one tick.
# Pinned numbers (FixedConditionNumbers): poison 3 damage every 60 s for 10 min (10 ticks), regeneration +1 HP every 60 s.
# Basic regeneration (Regenerates, 12.5 HP/h at 100 max HP) stops while paused; tests account for it explicitly.
class ConditionPausingTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 100, max_hp: 100)
    @dragon = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  test 'pausing and resuming sets the pause state' do
    assert_not @player.conditions_paused?
    Timecop.freeze(@t0)
    @player.pause_conditions!
    assert @player.conditions_paused?
    assert @player.reload.conditions_paused?

    Timecop.freeze(@t0 + 1.minute)
    @player.pause_conditions!
    assert_equal @t0, @player.reload.conditions_paused_at, 'pausing twice keeps the first pause time'

    Timecop.freeze(@t0 + 2.minutes)
    @player.resume_conditions!
    assert_not @player.reload.conditions_paused?
  end

  test 'pausing settles due ticks, then time stops counting' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 2.minutes)
    @player.pause_conditions!
    assert_equal 94, @player.reload.hp

    Timecop.freeze(@t0 + 1.hour)
    result = @player.evaluate_conditions!
    assert_empty result.ticks
    assert_equal 94, @player.reload.hp
  end

  test 'each battle turn applies one tick' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    @player.pause_conditions!

    3.times { |turn| Timecop.freeze(@t0 + (turn * 10).seconds) { @player.tick_conditions_for_turn! } }
    assert_equal 91, @player.reload.hp

    ticks = @player.condition_ticks.chronological
    assert_equal %w[turn turn turn], ticks.map(&:trigger)
    assert_equal [@t0, @t0 + 10.seconds, @t0 + 20.seconds], ticks.map(&:due_at)
    assert_equal [@dragon.id] * 3, ticks.map(&:source_id)
  end

  test 'poison runs out after its number of ticks when counted in turns' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    @player.pause_conditions!

    10.times { |turn| Timecop.freeze(@t0 + turn.seconds) { @player.tick_conditions_for_turn! } }
    assert_equal 70, @player.reload.hp
    assert_not @player.affected_by?('poison')

    Timecop.freeze(@t0 + 20.seconds)
    @player.tick_conditions_for_turn!
    assert_equal 70, @player.reload.hp
  end

  test 'resuming keeps used-up ticks and the time left until the next tick' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 90.seconds)
    @player.evaluate_conditions! # 1 tick by time, next due at t0 + 120 s
    @player.pause_conditions!
    2.times { Timecop.freeze(@t0 + 100.seconds) { @player.tick_conditions_for_turn! } } # 2 ticks by turns
    assert_equal 91, @player.reload.hp

    resumed_at = @t0 + 1.hour + 90.seconds # Paused for exactly 1 hour
    Timecop.freeze(resumed_at)
    @player.resume_conditions!
    poison = @player.conditions.find_by!(key: 'poison')
    assert_equal @t0 + 1.hour + 120.seconds, poison.next_tick_at, 'still 30 s away, as at the pause'
    assert_equal @t0 + 1.hour + 480.seconds, poison.expires_at, 'two ticks sooner'

    Timecop.freeze(@t0 + 1.hour + 120.seconds)
    @player.evaluate_conditions!
    assert_equal 88, @player.reload.hp

    Timecop.freeze(@t0 + 2.hours)
    @player.evaluate_conditions! # 10 ticks in total, then gone
    assert_equal(-30, @player.condition_ticks.where(condition_key: 'poison').sum(:hp_delta))
    # Basic regeneration ran below max HP for 30 s before the pause (60-90 s) and from the resume to 2 h (3510 s),
    # not during the hour in battle: 3540 s at 12.5 HP/h = 12.29, so +12 HP (it would be +24 with the battle hour).
    assert_equal 82, @player.reload.hp
    assert_not @player.affected_by?('poison')
  end

  test 'no extra tick after resume' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon, duration_seconds: 120) # 2 ticks
    @player.pause_conditions!
    Timecop.freeze(@t0 + 10.seconds)
    @player.tick_conditions_for_turn!

    Timecop.freeze(@t0 + 1.hour)
    @player.resume_conditions!
    Timecop.freeze(@t0 + 30.days)
    @player.evaluate_conditions!

    ticks = @player.condition_ticks.where(condition_key: 'poison', event: 'tick')
    assert_equal 2, ticks.count
    assert_equal %w[time turn], ticks.pluck(:trigger).sort
    assert_equal(-6, ticks.sum(:hp_delta))
    assert_equal 100, @player.reload.hp, 'basic regeneration has healed it back in 30 days'
    assert_not @player.affected_by?('poison')
  end

  test 'no extra tick after resume when battle turns used up every tick' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon, duration_seconds: 120) # 2 ticks
    @player.pause_conditions!
    Timecop.freeze(@t0 + 10.seconds)
    @player.tick_conditions_for_turn!
    Timecop.freeze(@t0 + 20.seconds)
    @player.tick_conditions_for_turn!
    assert_not @player.affected_by?('poison'), 'deleted at the second turn tick'

    Timecop.freeze(@t0 + 1.hour)
    @player.resume_conditions!
    Timecop.freeze(@t0 + 30.days)
    @player.evaluate_conditions!

    ticks = @player.condition_ticks.where(condition_key: 'poison', event: 'tick')
    assert_equal 2, ticks.count
    assert_equal(-6, ticks.sum(:hp_delta))
    assert_equal 100, @player.reload.hp, 'basic regeneration has healed it back in 30 days'
  end

  test 'a condition applied during battle starts paused' do
    Timecop.freeze(@t0)
    @player.pause_conditions!
    Timecop.freeze(@t0 + 10.seconds)
    poison = @player.apply_condition!('poison', source: @dragon)
    assert poison.paused?

    Timecop.freeze(@t0 + 1.hour)
    @player.evaluate_conditions!
    assert_equal 100, @player.reload.hp

    @player.tick_conditions_for_turn!
    assert_equal 97, @player.reload.hp
  end

  test 'a turn tick outside battle does nothing' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 10.seconds)
    result = @player.tick_conditions_for_turn!

    assert_empty result.ticks
    assert_equal 100, @player.reload.hp
  end

  test 'after the battle the next tick comes when it was due at the pause, and the ticks left are the ones not used' do
    Timecop.freeze(@t0)
    poison = @player.apply_condition!('poison', source: @dragon) # Ticks every 60 s, 10 times
    Timecop.freeze(@t0 + 20.seconds) # 40 s to the next tick
    @player.pause_conditions!
    3.times { @player.tick_conditions_for_turn! }
    assert_equal 7, poison.reload.ticks_left

    resumed_at = @t0 + 1.hour
    Timecop.freeze(resumed_at)
    @player.resume_conditions!
    assert_equal [resumed_at + 40.seconds, resumed_at + 40.seconds + 6.minutes], [poison.reload.next_tick_at, poison.expires_at]
    assert_equal 7, poison.ticks_left

    Timecop.freeze(resumed_at + 39.seconds)
    assert_empty @player.evaluate_conditions!.ticks
    Timecop.freeze(resumed_at + 40.seconds)
    assert_equal 1, @player.evaluate_conditions!.ticks.size
    Timecop.freeze(resumed_at + 1.hour)
    assert_equal 6, @player.evaluate_conditions!.ticks.size
    assert_not @player.affected_by?('poison')
  end

  test 'reapplying after some battle turns gives a full duration again' do
    Timecop.freeze(@t0)
    @player.pause_conditions!
    @player.apply_condition!('poison', source: @dragon)
    3.times { @player.tick_conditions_for_turn! }
    assert_equal 10, @player.apply_condition!('poison', source: @dragon).ticks_left
  end

  test 'regeneration also ticks once per turn in battle' do
    @player.update_columns(hp: 90)
    Timecop.freeze(@t0)
    @player.apply_condition!('regeneration')
    @player.pause_conditions!

    3.times { Timecop.freeze(@t0 + 5.seconds) { @player.tick_conditions_for_turn! } }
    assert_equal 93, @player.reload.hp
  end

  test 'a stun applied in battle lasts one turn' do
    Timecop.freeze(@t0)
    @player.pause_conditions!
    @player.apply_condition!('test_stun', source: @dragon)
    Timecop.freeze(@t0 + 1.hour)
    assert_not @player.can_act?

    @player.tick_conditions_for_turn!
    assert @player.can_act?
  end

  test 'reapplying during battle restarts the duration from the pause' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 5.minutes)
    @player.pause_conditions!
    Timecop.freeze(@t0 + 1.hour)
    poison = @player.apply_condition!('poison', source: @dragon)

    assert_equal 2, poison.stacks
    assert_equal @t0 + 15.minutes, poison.expires_at, 'counted from when the clock paused'
  end
end
