# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# Ticks and expiries are handled in one time-ordered queue, with basic regeneration accrued up to each event.
# Ties at the same time: ticks before expiries, then by condition id.
# Uses a temporary condition type with an on_expire heal, because no real condition has on_expire effects yet.
class ConditionEventOrderTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  FLARE = ConditionTypes::Definition.new(
    key: 'test_flare', name: 'Test Flare', harmful: false, stacking: 'unique', max_stacks: 1,
    tick_interval_seconds: 60, duration_seconds: 90,
    effects: { 'on_expire' => [{ 'type' => 'heal', 'on' => 'self', 'amount' => 20 }.freeze] }.freeze,
  ).freeze

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100, hp_regen_progress: 0.9)
    @dragon = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  def with_flare(&block)
    find = ConditionTypes.method(:find)
    ConditionTypes.stub(:find, ->(key) { key.to_s == 'test_flare' ? FLARE : find.call(key) }) do
      ConditionTypes.stub(:keys, ConditionTypes::DEFINITIONS.keys + ['test_flare'], &block)
    end
  end

  test 'an on_expire effect lands between the ticks around it, after the regeneration due before it' do
    with_flare do
      Timecop.freeze(@t0)
      @player.evaluate_conditions! # Starts the regeneration clock
      @player.apply_condition!('poison', source: @dragon)
      @player.apply_condition!('test_flare') # Expires at 1:30
      Timecop.freeze(@t0 + 3.minutes)
      result = @player.evaluate_conditions!

      # 1:00 regeneration 0.9 + 0.21 = +1 (51), poison 51 -> 48; 1:30 flare heals 48 -> 68;
      # 2:00 poison 68 -> 65; 3:00 poison 65 -> 62. Expiring after all ticks would have given hp_before 48, 45, 42.
      events = result.ticks.map { |tick| [tick.condition_key, tick.event, tick.due_at - @t0, tick.hp_before, tick.hp_after] }
      assert_equal [
        ['poison', 'tick', 60, 51, 48],
        ['test_flare', 'expire', 90, 48, 68],
        ['poison', 'tick', 120, 68, 65],
        ['poison', 'tick', 180, 65, 62],
      ], events
      assert_equal 62, @player.reload.hp
      assert_equal ['test_flare'], result.expired.map(&:key)
    end
  end

  test 'a tick due at the same time as an expiry runs first' do
    with_flare do
      @player.update_columns(hp_regen_progress: 0.0)
      Timecop.freeze(@t0)
      @player.evaluate_conditions!
      Timecop.freeze(@t0 - 30.seconds)
      @player.apply_condition!('test_flare') # Expires at 1:00
      Timecop.freeze(@t0)
      @player.apply_condition!('poison', source: @dragon) # First tick at 1:00
      Timecop.freeze(@t0 + 1.minute)
      result = @player.evaluate_conditions!

      events = result.ticks.map { |tick| [tick.condition_key, tick.event] }
      assert_equal [%w[poison tick], %w[test_flare expire]], events
    end
  end
end
