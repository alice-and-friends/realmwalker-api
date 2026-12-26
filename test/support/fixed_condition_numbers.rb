# frozen_string_literal: true

require 'support/test_condition_types'

# Pins tick intervals, durations and the basic regeneration rate, so tests of the mechanics don't change
# when the placeholder numbers in ConditionTypes and Regenerates are balanced. The real numbers are tested
# in test/services/condition_baseline_test.rb.
#
# Also adds the test-only condition types (TestConditionTypes).
#
# Pinned: every type ticks every 60 s; players regenerate to full in 8 hours (12.5 HP/h at 100 max HP).
module FixedConditionNumbers
  TICK_INTERVAL_SECONDS = 60
  DURATION_SECONDS = { 'poison' => 600, 'regeneration' => nil, 'bleeding' => 300 }.freeze
  MINUTES_TO_FULL_HP = 8 * 60

  def before_setup
    @real_definitions = ConditionTypes::DEFINITIONS
    @real_minutes_to_full_hp = Regenerates::PLAYER_MINUTES_TO_FULL_HP
    pinned = @real_definitions.to_h do |key, definition|
      copy = definition.dup
      copy.tick_interval_seconds = TICK_INTERVAL_SECONDS
      copy.duration_seconds = DURATION_SECONDS.fetch(key)
      [key, copy.freeze]
    end
    replace_constant(ConditionTypes, :DEFINITIONS, pinned.merge(TestConditionTypes::ALL).freeze)
    replace_constant(Regenerates, :PLAYER_MINUTES_TO_FULL_HP, MINUTES_TO_FULL_HP)
    super
  end

  def after_teardown
    super
  ensure
    replace_constant(ConditionTypes, :DEFINITIONS, @real_definitions)
    replace_constant(Regenerates, :PLAYER_MINUTES_TO_FULL_HP, @real_minutes_to_full_hp)
  end

  private

  def replace_constant(owner, name, value)
    owner.send(:remove_const, name)
    owner.const_set(name, value)
  end
end
