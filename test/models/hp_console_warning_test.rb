# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# In the Rails console, reading hp that settle! would change prints one warning and still returns the stored number.
# The console is simulated by its config flag (config/application.rb sets it in a `console` block).
# With FixedConditionNumbers a player at 100 max HP regenerates 12.5 HP/h: one point every 4.8 minutes.
class HpConsoleWarningTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: @t0, hp_regen_progress: 0) # rubocop:disable Rails/SkipsModelValidations
    @dragon = MonsterSpawn.create!
    Rails.application.config.x.warn_about_stale_hp = true
    HpConsoleWarning.reset!
  end

  teardown do
    Rails.application.config.x.warn_about_stale_hp = nil
    HpConsoleWarning.reset!
    Timecop.return
  end

  # Reads hp, checks the stored number is returned, and returns what was printed to stderr
  def warning_for(subject, expected_hp)
    _out, err = capture_io { assert_equal expected_hp, subject.hp }
    err
  end

  test 'hp set and saved after a settle warns once regeneration has added a whole point' do
    @player.settle!
    @player.hp = 90
    assert_empty warning_for(@player, 90), 'an unsaved hp is not stale'
    @player.save!
    assert_empty warning_for(@player.reload, 90)

    Timecop.freeze(@t0 + 4.minutes + 47.seconds)
    assert_empty warning_for(@player.reload, 90), 'the stored 90 is accurate until a whole point is due'

    Timecop.freeze(@t0 + 4.minutes + 48.seconds)
    warning = warning_for(@player.reload, 90)
    assert_equal 1, warning.lines.size
    assert_match(/⚠ hp may be stale \(would be 91 after settle!; 1 HP regenerated\)/, warning)

    assert_equal 91, @player.settle!.value, 'settle! gives what the warning said'
    assert_empty warning_for(@player.reload, 91)
  end

  test 'saving hp does not move the regeneration clock, and the warning says what settle! will really do' do
    Timecop.freeze(@t0 + 2.hours) # Not settled for 2 hours: 25 HP are due
    @player.hp = 60
    @player.save!
    assert_match(/would be 85 after settle!/, warning_for(@player.reload, 60))
    assert_equal 85, @player.settle!.value
  end

  test 'due ticks and expiries warn, and the check writes nothing' do
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 2.minutes)
    before = [@player.reload.attributes.to_json, @player.conditions.reload.map(&:attributes)]
    assert_match(/would be 44 after settle!; 2 ticks due\)/, warning_for(@player, 50))
    assert_equal before, [@player.reload.attributes.to_json, @player.conditions.reload.map(&:attributes)]
    assert_equal 0, @player.condition_ticks.count

    HpConsoleWarning.reset!
    Timecop.freeze(@t0 + 10.minutes)
    assert_match(/10 ticks due; 1 expiry due\)/, warning_for(@player, 50))
  end

  test 'the check only reads: no writes and no locks' do
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 10.minutes)
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == 'SCHEMA' }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') { assert_match(/stale/, warning_for(@player, 50)) }
    assert queries.any?
    assert queries.all? { |sql| sql.start_with?('SELECT') && sql.exclude?('FOR UPDATE') }, queries.inspect
  end

  test 'monster spawns warn too' do
    @dragon.update_columns(hp: 100, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    @dragon.apply_condition!('poison', source: @player)
    Timecop.freeze(@t0 + 1.minute)
    assert_match(/would be 97 after settle!; 1 tick due\)/, warning_for(@dragon, 100))
  end

  test 'the no-regeneration rules are respected' do
    Timecop.freeze(@t0 + 1.hour)
    @player.update_columns(hp: 0) # rubocop:disable Rails/SkipsModelValidations
    assert_empty warning_for(@player, 0), 'down'
    @player.update_columns(hp: 100) # rubocop:disable Rails/SkipsModelValidations
    assert_empty warning_for(@player, 100), 'at max HP'
    @player.update_columns(hp: 50, conditions_paused_at: @t0) # rubocop:disable Rails/SkipsModelValidations
    assert_empty warning_for(@player, 50), 'in battle'
  end

  test 'bleeding blocks regeneration, so only its ticks count' do
    @player.apply_condition!('bleeding', source: @dragon)
    Timecop.freeze(@t0 + 5.minutes - 1.second)
    warning = warning_for(@player, 50)
    assert_match(/would be 42 after settle!; 4 ticks due\)/, warning)
  end

  test 'ticks that do nothing are not worth a warning' do
    @player.update_columns(hp: 100) # rubocop:disable Rails/SkipsModelValidations
    @player.apply_condition!('regeneration') # Heals 1 per tick, but the player is at full HP
    Timecop.freeze(@t0 + 3.minutes)
    assert_empty warning_for(@player, 100)
  end

  test 'an object loaded before the row was settled elsewhere warns' do
    old = User.find(@player.id)
    Timecop.freeze(@t0 + 1.hour)
    @player.settle!
    assert_match(/would be 62 after settle!; 62 is stored now\)/, warning_for(old, 50))
  end

  test 'the same row and value is not repeated for a few seconds' do
    Timecop.freeze(@t0 + 1.hour)
    assert_equal 1, capture_io { 20.times { User.find(@player.id).hp } }.last.lines.size
    Timecop.freeze(@t0 + 1.hour + 4.seconds)
    assert_empty warning_for(@player, 50)
    Timecop.freeze(@t0 + 1.hour + 5.seconds)
    assert_match(/stale/, warning_for(@player, 50))

    @player.update_columns(hp: 40) # rubocop:disable Rails/SkipsModelValidations
    assert_match(/stale/, warning_for(@player, 40), 'a new stored value is reported at once')
  end

  test 'a failing check never breaks the read' do
    ConditionEvaluator.stub(:preview, ->(_subject) { raise 'broken' }) do
      assert_match(/Couldn't check whether hp is up to date: broken/, warning_for(@player, 50))
    end
  end

  test 'opening the Rails console turns the warning on, and nothing else does' do
    Rails.application.config.x.warn_about_stale_hp = nil
    assert_not HpConsoleWarning.enabled?
    Rails.application.class.console.each { |block| block.call(Rails.application) } # What `rails console` runs
    assert HpConsoleWarning.enabled?
  end

  test 'outside the console nothing is printed' do
    Rails.application.config.x.warn_about_stale_hp = nil
    Timecop.freeze(@t0 + 1.hour)
    assert_empty warning_for(@player, 50)
  end

  test 'a tracked request or job still raises, also in the console' do
    HpSettlement.track { assert_raises(HpSettlement::UnsettledRead) { User.find(@player.id).hp } }
  end

  test 'new records do not warn' do
    assert_empty warning_for(User.new, 120)
  end
end
