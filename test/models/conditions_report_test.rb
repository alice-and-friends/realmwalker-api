# frozen_string_literal: true

require 'test_helper'

# HasConditions#conditions_report: the active conditions as a client shows them, one entry per type.
# Durations are placeholders that will be balanced, so expected values come from the definitions or are set here.
class ConditionsReportTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @dragon = MonsterSpawn.create!
    @wolf = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  def report_at(time)
    Timecop.freeze(time)
    @player.settle!
    @player.conditions_report
  end

  def interval(key)
    ConditionTypes.find(key).tick_interval_seconds
  end

  def damage(key)
    ConditionTypes.find(key).effects_for('on_tick').sum { |effect| effect['amount'] }
  end

  def next_tick(report)
    report.first.values_at(:next_tick_in_seconds, :damage_per_tick)
  end

  test 'the next tick is the soonest one, with the damage of only the sources that tick then' do
    @player.apply_condition!('poison', source: @dragon, stacks: 2, tick_interval_seconds: 10, duration_seconds: 100)
    @player.apply_condition!('poison', source: @wolf, stacks: 3, tick_interval_seconds: 15, duration_seconds: 100)

    assert_equal [10, 2 * damage('poison')], next_tick(report_at(@t0))
    assert_equal [4, 3 * damage('poison')], next_tick(report_at(@t0 + 11.4.seconds))
    assert_equal [10, 5 * damage('poison')], next_tick(report_at(@t0 + 20.seconds)), 'both tick at 30 seconds'
  end

  test 'in battle there is no next tick by time, and the damage is that of all sources in one turn' do
    @player.apply_condition!('poison', source: @dragon, stacks: 2, duration_seconds: 100)
    @player.apply_condition!('poison', source: @wolf, stacks: 1, duration_seconds: 100)
    @player.pause_conditions!
    assert_equal [nil, 3 * damage('poison')], next_tick(report_at(@t0 + 1.minute))
  end

  test 'a condition that heals does no damage' do
    @player.apply_condition!('regeneration')
    assert_equal [interval('regeneration'), 0], next_tick(report_at(@t0))
  end

  test 'the damage type is that of the damage it does, healing if it only heals, or none' do
    @player.apply_condition!('bleeding')
    @player.apply_condition!('regeneration')
    assert_equal(%w[bleeding healing], report_at(@t0).pluck(:damage_type))

    drain = ConditionTypes.find('poison').dup
    drain.effects = { 'on_tick' => [{ 'type' => 'heal', 'on' => 'source', 'amount' => 1 },
                                    { 'type' => 'damage', 'on' => 'self', 'amount' => 1, 'damage_type' => 'life-drain' }] }
    assert_equal 'life-drain', drain.damage_type
    drain.effects = { 'while_active' => [{ 'type' => 'prevent_action' }] }
    assert_nil drain.damage_type
  end

  test 'no conditions' do
    assert_equal [], report_at(@t0)
  end

  test 'poison with stacks' do
    @player.apply_condition!('poison', source: @dragon, stacks: 2)
    duration = ConditionTypes.find('poison').duration_seconds

    expected = { key: 'poison', name: 'Poisoned', harmful: true, damage_type: 'poison', stacks: 2, expires_in_seconds: duration,
                 next_tick_in_seconds: interval('poison'), damage_per_tick: 2 * damage('poison'), blocks_regeneration: false }
    assert_equal [expected], report_at(@t0)
    assert_equal duration - 5, report_at(@t0 + 5.4.seconds).first[:expires_in_seconds], 'rounded up'
  end

  test 'two sources of one type are one entry, with all stacks and the longest time left' do
    @player.apply_condition!('poison', source: @dragon, stacks: 2, duration_seconds: 100)
    @player.apply_condition!('poison', source: @wolf, stacks: 3, duration_seconds: 30)

    report = report_at(@t0)
    assert_equal 1, report.size
    assert_equal 5, report.first[:stacks]
    assert_equal 100, report.first[:expires_in_seconds]

    report = report_at(@t0 + 30.seconds)
    assert_equal 2, report.first[:stacks], 'the source that expired no longer counts'
    assert_equal 70, report.first[:expires_in_seconds]
  end

  test 'a permanent condition has no time left, also next to one that expires' do
    @player.apply_condition!('poison', source: @dragon, duration_seconds: nil)
    @player.apply_condition!('poison', source: @wolf, duration_seconds: 30)
    @player.apply_condition!('regeneration')

    report = report_at(@t0)
    assert_equal(%w[poison regeneration], report.pluck(:key))
    assert_equal([nil, nil], report.pluck(:expires_in_seconds))
    assert_not report.last[:harmful]
  end

  test 'in battle they are listed without time left, and with it again afterwards' do
    @player.apply_condition!('bleeding', duration_seconds: 100)
    Timecop.freeze(@t0 + 40.seconds)
    @player.pause_conditions!

    assert_nil report_at(@t0 + 1.hour).first[:expires_in_seconds]

    @player.resume_conditions!
    assert_equal 60, @player.conditions_report.first[:expires_in_seconds]
  end

  test 'an expired condition is gone' do
    @player.apply_condition!('bleeding', duration_seconds: 20)

    assert_equal 1, report_at(@t0 + 19.seconds).size
    assert_equal [], report_at(@t0 + 20.seconds)
  end

  test 'bleeding blocks regeneration' do
    @player.apply_condition!('bleeding')

    assert report_at(@t0).first[:blocks_regeneration]
  end

  test 'a condition whose type no longer exists is left out' do
    condition = @player.apply_condition!('poison')
    @player.apply_condition!('bleeding')
    condition.update_columns(key: 'removed_type') # rubocop:disable Rails/SkipsModelValidations

    assert_equal(['bleeding'], report_at(@t0).pluck(:key))
  end

  test 'two queries (conditions and gear) however many conditions, and no writes' do
    @player.apply_condition!('poison', source: @dragon)
    few = queries { @player.conditions_report }
    %w[poison bleeding regeneration].each { |key| @player.apply_condition!(key, source: @wolf) }
    many = queries { @player.conditions_report }

    assert_equal 2, few.size
    assert_equal 2, many.size
    assert(many.all?(/\ASELECT/))
  end

  def queries(&block)
    found = []
    callback = ->(*, payload) { found << payload[:sql] unless payload[:name] == 'SCHEMA' }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &block)
    found
  end
end
