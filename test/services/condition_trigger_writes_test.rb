# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# A condition's triggers run in a non-live EffectContext that only settles HP. Effects that would change
# conditions or items there are rejected when the condition type is defined (effects_test). If one gets past
# that (e.g. a definition built without validation), evaluating it raises instead of silently dropping it.
class ConditionTriggerWritesTest < ActiveSupport::TestCase
  SPREADING = ConditionTypes::Definition.new(
    key: 'test_spreading', name: 'Test Spreading', harmful: true, stacking: 'unique', max_stacks: 1,
    tick_interval_seconds: 60, duration_seconds: 600,
    effects: { 'on_tick' => [{ 'type' => 'apply_condition', 'on' => 'self', 'condition' => 'poison' }.freeze].freeze }.freeze,
  ).freeze

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
  end

  teardown do
    Timecop.return
  end

  test 'a tick that would apply a condition raises instead of being dropped' do
    with_spreading do
      Timecop.freeze(@t0)
      @player.apply_condition!('test_spreading')
      Timecop.freeze(@t0 + 1.minute)

      error = assert_raises(Effects::DefinitionError) { @player.evaluate_conditions! }
      assert_match(/test_spreading/, error.message)
      assert_not @player.affected_by?('poison')
    end
  end

  def with_spreading(&block)
    find = ConditionTypes.method(:find)
    ConditionTypes.stub(:find, ->(key) { key.to_s == 'test_spreading' ? SPREADING : find.call(key) }) do
      ConditionTypes.stub(:keys, ConditionTypes::DEFINITIONS.keys + ['test_spreading'], &block)
    end
  end
end
