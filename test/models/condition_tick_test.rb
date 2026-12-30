# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# The tick log is written with one INSERT per settling (ConditionTick.log!)
class ConditionTickTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @player.update_columns(hp: 100, max_hp: 100)
    @monster_spawns = Array.new(3) { MonsterSpawn.create! }
  end

  teardown do
    Timecop.return
  end

  def writes_during(&block)
    writes = []
    record = ->(*, payload) { writes << payload[:sql] if payload[:sql].match?(/\A\s*(INSERT|UPDATE|DELETE)/i) }
    ActiveSupport::Notifications.subscribed(record, 'sql.active_record', &block)
    writes
  end

  def new_tick(**attributes)
    ConditionTick.new(
      subject: @player, condition_key: 'poison', due_at: @t0, effect_type: 'damage', hp_before: 10, hp_delta: -3, hp_after: 7, **attributes,
    )
  end

  test 'three poisons with five overdue ticks each are logged with one insert, in the order they ticked' do
    conditions = @monster_spawns.map { |monster_spawn| @player.apply_condition!('poison', source: monster_spawn) }
    now = @t0 + 5.minutes
    Timecop.freeze(now)
    result = nil
    writes = writes_during { result = @player.evaluate_conditions! }

    assert_equal 1, writes.grep(/INSERT INTO "condition_ticks"/).size
    assert_equal 6, writes.size, writes.join("\n") # And the regeneration clock, HP and three conditions

    logged = @player.condition_ticks.order(:id).to_a
    assert_equal 15, logged.size
    expected_order = (1..5).flat_map { |n| conditions.map { |condition| [@t0 + n.minutes, condition.id] } }
    assert_equal(expected_order, logged.map { |tick| [tick.due_at, tick.condition_id] })
    assert_equal logged, @player.condition_ticks.chronological.to_a
    ignored = %w[id created_at]
    returned, stored = [result.ticks, logged].map { |ticks| ticks.map { |tick| tick.attributes.except(*ignored) } }
    assert_equal returned, stored
    assert_equal [now], logged.map(&:created_at).uniq

    first = logged.first
    assert_equal [@player, @monster_spawns.first, 'poison', 'time', 'tick', 'damage'],
                 [first.subject, first.source, first.condition_key, first.trigger, first.event, first.effect_type]
    assert_equal [100, -3, 97, 0, 0], [first.hp_before, first.hp_delta, first.hp_after, first.overkill, first.overheal]
    assert_equal [-3, 'poison'], first.result.values_at('hp_delta', 'damage_type')
    assert_equal logged.last.hp_after, @player.reload.hp
  end

  test 'overkill is stored' do
    @player.apply_condition!('poison', source: @monster_spawns.first)
    @player.update_columns(hp: 2)
    Timecop.freeze(@t0 + 1.minute)
    @player.evaluate_conditions!

    tick = @player.condition_ticks.last
    assert_equal [2, -2, 0, 1], [tick.hp_before, tick.hp_delta, tick.hp_after, tick.overkill]
  end

  test 'nothing to log writes nothing' do
    assert_empty(writes_during { ConditionTick.log!([]) })
  end

  test 'one invalid tick stops all of them' do
    [
      { event: 'typo' }, { trigger: 'typo' }, { effect_type: nil }, { condition_key: nil }, { due_at: nil }, { subject: nil },
    ].each do |invalid|
      assert_no_difference -> { ConditionTick.count }, invalid.inspect do
        assert_raises(ActiveRecord::RecordInvalid) { ConditionTick.log!([new_tick, new_tick(**invalid)]) }
      end
    end
  end

  test 'a logged tick cannot be saved again' do
    tick = new_tick
    ConditionTick.log!([tick])
    assert_raises(ActiveRecord::ReadOnlyRecord) { tick.save! }
    assert_equal 1, @player.condition_ticks.count
  end
end
