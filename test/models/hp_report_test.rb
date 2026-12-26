# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# Regenerates#hp_report: what a client needs to show HP and predict regeneration between requests.
# The rates are placeholders that will be balanced, so expected values come from the definitions.
class HpReportTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: @t0, hp_regen_progress: 0) # rubocop:disable Rails/SkipsModelValidations
    @rate = @player.regeneration_per_hour
    @point = 3600.0 / @rate # Seconds per HP
  end

  teardown do
    Timecop.return
  end

  def report_at(time)
    Timecop.freeze(time)
    @player.settle!
    @player.hp_report
  end

  def interval(key)
    ConditionTypes.find(key).tick_interval_seconds
  end

  def tick_damage(key)
    ConditionTypes.find(key).effects_for('on_tick').sum { |effect| effect['amount'] }
  end

  test 'healthy and regenerating' do
    assert_operator @rate, :>, 0
    assert_equal({ current: 50, max: 100, regen_per_hour: @rate, progress: 0.0, next_change_in_seconds: nil, dies_in_seconds: nil }, report_at(@t0))
  end

  test 'partial progress towards the next point' do
    report = report_at(@t0 + (12.5 * @point))

    assert_equal 62, report[:current]
    assert_in_delta 0.5, report[:progress], 1e-6
    assert_equal @rate, report[:regen_per_hour]
  end

  test 'full hp does not regenerate' do
    report = report_at(@t0 + (60 * @point))

    assert_equal 100, report[:current]
    assert_equal 0.0, report[:regen_per_hour]
    assert_equal 0.0, report[:progress]
  end

  test '0 hp does not regenerate' do
    @player.update_columns(hp: 0) # rubocop:disable Rails/SkipsModelValidations
    report = report_at(@t0 + (10 * @point))

    assert_equal 0, report[:current]
    assert_equal 0.0, report[:regen_per_hour]
  end

  test 'no progress is reported at 0 or max hp, whatever is stored' do
    @player.update_columns(hp_regen_progress: 0.5) # rubocop:disable Rails/SkipsModelValidations
    [0, 100].each do |hp|
      @player.update_columns(hp: hp) # rubocop:disable Rails/SkipsModelValidations
      assert_equal 0.0, @player.hp_report[:progress]
    end
  end

  test 'no progress is reported when a tick has just brought hp to 0' do
    @player.update_columns(hp: 1, hp_regen_progress: 0.1) # rubocop:disable Rails/SkipsModelValidations
    @player.apply_condition!('poison')
    report = report_at(@t0 + interval('poison'))

    assert_equal 0, report[:current]
    assert_operator @player.hp_regen_progress, :>, 0, 'the fraction is still stored until the next settling'
    assert_equal 0.0, report[:progress]
  end

  test 'in battle nothing regenerates, and paused conditions are not a coming change' do
    @player.apply_condition!('poison')
    @player.pause_conditions!
    report = report_at(@t0 + (10 * @point))

    assert_equal 50, report[:current]
    assert_equal 0.0, report[:regen_per_hour]
    assert_nil report[:next_change_in_seconds]
  end

  test 'after battle it regenerates again' do
    @player.pause_conditions!
    Timecop.freeze(@t0 + 1.hour)
    @player.resume_conditions!

    assert_equal @rate, @player.hp_report[:regen_per_hour]
  end

  test 'bleeding stops regeneration until it expires' do
    @player.apply_condition!('bleeding', tick_interval_seconds: 60, duration_seconds: 5 * 60)
    report = report_at(@t0 + 30.seconds)
    assert_equal 0.0, report[:regen_per_hour]
    assert_equal 30, report[:next_change_in_seconds]

    report = report_at(@t0 + 5.minutes)
    assert_equal 50 - (5 * tick_damage('bleeding')), report[:current]
    assert_equal @rate, report[:regen_per_hour]
    assert_nil report[:next_change_in_seconds]
  end

  test 'poison: regeneration goes on, and the next change is its next tick' do
    seconds = interval('poison') + 1
    @player.apply_condition!('poison')
    report = report_at(@t0 + seconds)

    assert_equal 50 - tick_damage('poison') + (seconds / @point).floor, report[:current]
    assert_equal @rate, report[:regen_per_hour]
    assert_equal interval('poison') - 1, report[:next_change_in_seconds]
  end

  test 'the next change is the earliest of all conditions, rounded up' do
    @player.apply_condition!('poison', tick_interval_seconds: 60, duration_seconds: 600)
    @player.apply_condition!('bleeding', tick_interval_seconds: 60, duration_seconds: 20)

    assert_equal 20, report_at(@t0)[:next_change_in_seconds]
    assert_equal 15, report_at(@t0 + 5.4.seconds)[:next_change_in_seconds]
    assert_equal 40, report_at(@t0 + 20.seconds)[:next_change_in_seconds], 'the expired condition no longer counts'
  end

  test 'a condition without tick effects only changes when it expires' do
    without_ticks = ConditionTypes.find('bleeding').dup
    without_ticks.effects = without_ticks.effects.except('on_tick')
    ConditionTypes.stub(:find, ->(key) { { 'bleeding' => without_ticks }.fetch(key) }) do
      @player.apply_condition!('bleeding', tick_interval_seconds: 60, duration_seconds: 300)

      assert_equal 300, report_at(@t0)[:next_change_in_seconds]
      assert_equal 210, report_at(@t0 + 90.seconds)[:next_change_in_seconds]
    end
  end

  test 'a change that became due after settling gives 0, not a negative number' do
    @player.apply_condition!('poison')
    report_at(@t0)
    Timecop.freeze(@t0 + (1.5 * interval('poison')))

    assert_equal 0, @player.hp_report[:next_change_in_seconds]
  end

  test 'a condition whose type no longer exists is not a coming change' do
    condition = @player.apply_condition!('poison')
    condition.update_columns(key: 'removed_type') # rubocop:disable Rails/SkipsModelValidations

    report = report_at(@t0 + (3 * @point))
    assert_equal @rate, report[:regen_per_hour]
    assert_nil report[:next_change_in_seconds]
  end

  test 'what the client predicts from a report is what settling gives' do
    start = @t0 + (3.3 * @point)
    first = report_at(start)
    [0.5, 12.6, 30.1, 90].each do |points|
      elapsed = points * @point
      predicted = [first[:current] + (first[:progress] + (first[:regen_per_hour] * elapsed / 3600.0) + 1e-9).floor, first[:max]].min
      assert_equal predicted, report_at(start + elapsed)[:current], "after #{points} points"
    end
  end

  test 'it writes nothing, and the guard on unsettled hp still applies' do
    @player.apply_condition!('poison')
    Timecop.freeze(@t0 + 3.minutes)
    HpSettlement.track do
      assert_raises(HpSettlement::UnsettledRead) { User.find(@player.id).hp_report }
    end
    assert_no_changes -> { [User.find(@player.id).attributes.except('auth0_user_data'), @player.conditions.reload.map(&:attributes)] } do
      @player.hp_report
    end
  end
end
