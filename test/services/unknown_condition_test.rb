# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# A condition type can be renamed or removed in code while a player still has it. Its rows must not break
# settling (which runs on every API request): they do nothing, stay in the table, and are reported once.
class UnknownConditionTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = User.first # The API user in tests
    @player.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: @t0, hp_regen_progress: 0) # rubocop:disable Rails/SkipsModelValidations
    @dragon = MonsterSpawn.create!
    Timecop.freeze(@t0)
    @poison = @player.apply_condition!('poison', source: @dragon)
    @removed = @player.apply_condition!('test_sunder', source: @dragon)
    @removed.update_columns(key: 'retired_type') # rubocop:disable Rails/SkipsModelValidations
    ConditionTypes.reported_unknown_keys.clear
  end

  teardown do
    Timecop.return
    ConditionTypes.reported_unknown_keys.clear
  end

  def capture_reports(&block)
    reports = []
    Rails.logger.stub(:error, ->(message = nil, &_block) { reports << message }, &block)
    reports
  end

  test 'settling skips an unknown condition, applies the others and reports it once' do
    reports = capture_reports do
      Timecop.freeze(@t0 + 1.minute)
      assert_equal 47, @player.settle!.value, 'the poison tick still applies'
      Timecop.freeze(@t0 + 1.day) # Far past the unknown condition's expiry
      @player.settle!
    end

    assert_equal 1, reports.size
    assert_match(/retired_type/, reports.first)
    assert Condition.exists?(@removed.id), 'the row is kept, so a renamed type can be migrated'
    assert_equal @t0 + 60.seconds, @removed.reload.next_tick_at, 'and untouched'
    assert_not Condition.exists?(@poison.id), 'known conditions still expire'
  end

  test 'the queries and battle calls survive an unknown condition' do
    capture_reports do
      assert @player.can_act?
      assert_equal 0, @player.condition_modifier('defense')
      assert_not @player.regeneration_blocked?
      @player.pause_conditions!
      Timecop.freeze(@t0 + 10.seconds)
      assert_equal 47, @player.tick_conditions_for_turn!.hp_after
      @player.resume_conditions!
      assert_not @removed.reload.paused?
      assert_equal 'Retired type', @removed.name
      assert_not @removed.harmful?
    end
  end

  test 'an unknown condition can be removed, but not applied' do
    capture_reports do
      assert_equal 1, @player.remove_condition!('retired_type')
      assert_not Condition.exists?(@removed.id)
      assert_raises(ConditionTypes::UnknownConditionType) { @player.apply_condition!('retired_type') }
    end
  end
end

class UnknownConditionRequestTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  test 'a player with an unknown condition can still use the API' do
    condition = User.first.apply_condition!('test_sunder')
    condition.update_columns(key: 'retired_type') # rubocop:disable Rails/SkipsModelValidations
    Rails.logger.stub(:error, nil) { get '/api/v1/users/me', headers: generate_headers }
    assert_equal 200, status
  end
end
