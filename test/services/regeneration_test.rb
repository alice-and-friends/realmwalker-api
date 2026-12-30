# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Basic HP regeneration (Regenerates), accrued lazily by ConditionEvaluator.
# Pinned numbers (FixedConditionNumbers): players regenerate max_hp / 8 per hour, so 12.5 HP/h at 100 max HP.
# Bleeding: 2 damage per stack every 60 s for 5 min, and no basic regeneration while it's active.
class RegenerationTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100)
    @dragon = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  # The first evaluation only starts the regeneration clock
  def settle(subject = @player, at: @t0)
    Timecop.freeze(at)
    subject.evaluate_conditions!
  end

  test 'players regenerate over time' do
    settle
    Timecop.freeze(@t0 + 2.hours)
    result = @player.evaluate_conditions!

    assert_equal 75, @player.reload.hp
    assert_equal 25, result.regenerated
    assert result.changed?
    assert_empty result.ticks
    assert_equal 0, @player.condition_ticks.count, 'regeneration is not logged as a condition tick'
    assert_equal @t0 + 2.hours, @player.hp_regen_settled_at
    assert_in_delta 0.0, @player.hp_regen_progress, 1e-6
  end

  test 'the first evaluation does not back-fill' do
    assert_nil @player.hp_regen_settled_at
    result = settle

    assert_equal 0, result.regenerated
    assert_equal 50, @player.reload.hp
    assert_equal @t0, @player.hp_regen_settled_at

    Timecop.freeze(@t0 + 1.hour)
    @player.evaluate_conditions!
    assert_equal 62, @player.reload.hp
    assert_in_delta 0.5, @player.reload.hp_regen_progress, 1e-6
  end

  test 'fractions carry over: many short evaluations add up to one long one' do
    other = generate_test_user
    other.update_columns(hp: 50, max_hp: 100)
    settle(other)
    Timecop.freeze(@t0 + 2.hours + 30.minutes)
    other.evaluate_conditions!

    settle
    now = @t0
    while now < @t0 + 2.hours + 30.minutes
      now = [now + 7.minutes, @t0 + 2.hours + 30.minutes].min
      Timecop.freeze(now)
      @player.evaluate_conditions!
    end

    assert_equal 81, other.reload.hp # 31.25
    assert_equal 81, @player.reload.hp
    assert_in_delta other.hp_regen_progress, @player.hp_regen_progress, 1e-6
    assert_in_delta 0.25, @player.hp_regen_progress, 1e-6
  end

  test 'one-minute evaluations reach the same whole points' do
    settle
    120.times { |minute| Timecop.freeze(@t0 + (minute + 1).minutes) { @player.evaluate_conditions! } }

    assert_equal 75, @player.reload.hp
  end

  test 'regeneration stops at max hp and does not bank the rest' do
    @player.update_columns(hp: 95)
    settle
    Timecop.freeze(@t0 + 10.hours)
    @player.evaluate_conditions!
    assert_equal 100, @player.reload.hp
    assert_in_delta 0.0, @player.hp_regen_progress, 1e-6

    @player.update_columns(hp: 90) # Hit by something
    Timecop.freeze(@t0 + 10.hours + 1.minute)
    @player.evaluate_conditions!
    assert_equal 90, @player.reload.hp, 'nothing was banked while at max hp'
    assert_in_delta 12.5 / 60, @player.hp_regen_progress, 1e-6
  end

  test 'regeneration never revives from 0 hp' do
    @player.update_columns(hp: 0)
    settle
    Timecop.freeze(@t0 + 24.hours)
    result = @player.evaluate_conditions!

    assert_equal 0, result.regenerated
    assert_equal 0, @player.reload.hp
  end

  test 'no regeneration in battle, and no catch-up after it' do
    settle
    Timecop.freeze(@t0 + 1.hour)
    @player.pause_conditions!
    assert_equal 62, @player.reload.hp # 12.5 before the battle, 0.5 carried

    Timecop.freeze(@t0 + 2.hours)
    @player.evaluate_conditions!
    @player.tick_conditions_for_turn!
    assert_equal 62, @player.reload.hp

    Timecop.freeze(@t0 + 3.hours)
    @player.resume_conditions!
    assert_equal 62, @player.reload.hp
    assert_equal @t0 + 3.hours, @player.hp_regen_settled_at

    Timecop.freeze(@t0 + 4.hours)
    @player.evaluate_conditions!
    assert_equal 75, @player.reload.hp # 0.5 carried + 12.5
  end

  test 'resuming without evaluating during battle gives no regeneration for the battle' do
    settle
    @player.pause_conditions!
    Timecop.freeze(@t0 + 5.hours)
    @player.resume_conditions!
    Timecop.freeze(@t0 + 6.hours)
    @player.evaluate_conditions!

    assert_equal 62, @player.reload.hp
  end

  test 'bleeding blocks regeneration only while it is active' do
    settle
    Timecop.freeze(@t0 + 1.hour)
    @player.apply_condition!('bleeding', source: @dragon)
    assert_equal 62, @player.reload.hp

    Timecop.freeze(@t0 + 1.hour + 2.minutes)
    assert @player.regeneration_blocked?
    assert_equal 58, @player.reload.hp, 'two bleeding ticks, no regeneration'

    Timecop.freeze(@t0 + 2.hours)
    assert_not @player.regeneration_blocked?
    # 5 bleeding ticks (-10). Regeneration only from the expiry at 1:05 to 2:00: 55 min = 11.46 + 0.5 carried.
    assert_equal 63, @player.reload.hp
    assert_in_delta 0.958333, @player.hp_regen_progress, 1e-5
    assert_not @player.affected_by?('bleeding')
  end

  test 'a blocking window inside one evaluation is time-accurate' do
    settle
    Timecop.freeze(@t0 + 1.hour)
    @player.apply_condition!('bleeding', source: @dragon)
    Timecop.freeze(@t0 + 2.hours)
    @player.evaluate_conditions!

    # Same as above, settled in one evaluation: 62 - 10 + 11 = 63
    assert_equal 63, @player.reload.hp
    assert_equal(-10, @player.condition_ticks.sum(:hp_delta))
  end

  test 'regeneration interleaves with poison ticks in time order' do
    @player.update_columns(hp: 100)
    settle
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 10.minutes)
    result = @player.evaluate_conditions!

    # Full hp until the first poison tick at 1:00, so regeneration only counts the 9 minutes after it:
    # 1.875 HP, so +1. Accruing before all ticks would give 0 (70), after all ticks 2 (72).
    assert_equal 71, @player.reload.hp
    assert_equal 1, result.regenerated
    assert_in_delta 0.875, @player.hp_regen_progress, 1e-6
  end

  test 'a regeneration point due before a poison tick lands first' do
    @player.update_columns(hp: 2, hp_regen_progress: 0.9)
    settle
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 1.hour)
    result = @player.evaluate_conditions!

    # 0.9 + 60 s of regeneration = 1.11: +1 is settled up to the tick at 1:00 first, then the tick takes 3 to 0.
    # Nothing more at 0 HP.
    tick = result.ticks.first
    assert_equal 3, tick.hp_before
    assert_equal 0, tick.overkill
    assert result.reached_zero
    assert_equal 0, @player.reload.hp
  end

  test 'time spent at max hp earns nothing, even when a later tick in the same evaluation hurts' do
    @player.update_columns(hp: 100)
    settle
    @player.apply_condition!('regeneration') # Bonus ticks at full hp are fast-forwarded
    @player.apply_condition!('poison', source: @dragon, stacks: 5, tick_interval_seconds: 3600, duration_seconds: 3600)

    Timecop.freeze(@t0 + 1.hour)
    result = @player.evaluate_conditions!
    assert_equal 85, @player.reload.hp
    assert_equal 0, result.regenerated
    assert_in_delta 0.0, @player.hp_regen_progress, 1e-6

    Timecop.freeze(@t0 + 1.hour + 12.minutes)
    @player.evaluate_conditions!
    # Only after the tick: 12 bonus ticks + 12 minutes of basic regeneration (2.5)
    assert_equal 85 + 12 + 2, @player.reload.hp
  end

  test 'partial regeneration is reset at 0 hp' do
    @player.update_columns(hp: 0, hp_regen_progress: 0.9)
    settle
    Timecop.freeze(@t0 + 1.minute)
    @player.evaluate_conditions!
    assert_in_delta 0.0, @player.reload.hp_regen_progress, 1e-6

    @player.update_columns(hp: 10) # Healed by something
    Timecop.freeze(@t0 + 2.minutes)
    @player.evaluate_conditions!
    assert_equal 10, @player.reload.hp, 'the 0.9 from before going down is gone'
    assert_in_delta 12.5 / 60, @player.hp_regen_progress, 1e-6
  end

  test 'regeneration bookkeeping alone does not count as changed' do
    settle
    Timecop.freeze(@t0 + 1.minute)
    result = @player.evaluate_conditions!
    assert_not result.changed?
    assert_in_delta 12.5 / 60, @player.reload.hp_regen_progress, 1e-6
  end

  test 'monster spawns do not regenerate' do
    @dragon.update_columns(hp: 100, max_hp: 200)
    settle(@dragon)
    Timecop.freeze(@t0 + 24.hours)
    result = @dragon.evaluate_conditions!

    assert_equal 0, result.regenerated
    assert_equal 100, @dragon.reload.hp
  end

  test 'the bonus regeneration condition adds to basic regeneration' do
    settle
    @player.apply_condition!('regeneration')
    Timecop.freeze(@t0 + 1.hour)
    @player.evaluate_conditions!

    assert_equal 100, @player.reload.hp
    @player.update_columns(hp: 50)
    Timecop.freeze(@t0 + 1.hour + 10.minutes)
    @player.evaluate_conditions!
    # 10 bonus ticks + 10 minutes of basic regeneration (2.08)
    assert_equal 62, @player.reload.hp
  end

  test 'executing an action settles regeneration first' do
    settle
    Timecop.freeze(@t0 + 2.hours)
    action = ActionResolver.new(actor: @player, action_type: 'blood_maledict', target: @dragon, roll: 'hit').execute!

    self_cost = action.result_data['effects'].first
    assert_equal 75, self_cost['hp_before']
    assert_equal 70, @player.reload.hp
  end

  test 'bleeding is a valid condition type' do
    assert ConditionTypes.validate_all!
    assert_equal ['prevent_regeneration'], ConditionTypes.find('bleeding').effects_for('while_active').pluck('type')
    assert_raises(Effects::DefinitionError) do
      Effects.validate_definition!({ 'type' => 'prevent_regeneration' }, trigger: 'on_tick')
    end
  end

  # --- Changing max_hp changes the rate, so the time until then is settled at the old rate first

  test 'changing max_hp settles the past at the old rate' do
    player = generate_test_user
    player.update_columns(hp: 50, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(t0) { player.settle! }

    Timecop.freeze(t0 + 2.hours) do
      player.update!(max_hp: 200)
      assert_equal 75, player.reload[:hp], '2 h at 12.5 HP/h, not at 25'
      assert_equal t0 + 2.hours, player.hp_regen_settled_at
    end
    Timecop.freeze(t0 + 3.hours) { assert_equal 100, player.settle!.value }
  end

  test 'setting hp together with max_hp keeps the hp that was set' do
    player = generate_test_user
    player.update_columns(hp: 50, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(t0) { player.settle! }

    Timecop.freeze(t0 + 2.hours) do
      player.update!(max_hp: 200, hp: 200)
      assert_equal 200, player.reload[:hp]
      player.update!(max_hp: 300, hp: 200)
      assert_equal [200, 300], player.reload.attributes.values_at('hp', 'max_hp')
    end
  end
end
