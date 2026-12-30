# frozen_string_literal: true

# Condition types that only exist in tests. They exercise engine features no game condition uses right now:
# 'prevent_action', 'modifier', the 'unique' stacking of a condition with a duration, and a battle_end exception.
# FixedConditionNumbers adds them to ConditionTypes for the tests that include it.
module TestConditionTypes
  STUN = ConditionTypes::Definition.new(
    key: 'test_stun', name: 'Test Stun', harmful: true, stacking: 'unique', max_stacks: 1,
    tick_interval_seconds: 60, duration_seconds: 60, # One turn in battle
    battle_end: { player: 'remove', monster_spawn: 'remove' }.freeze,
    effects: { 'while_active' => [{ 'type' => 'prevent_action' }.freeze].freeze }.freeze,
  ).freeze

  SUNDER = ConditionTypes::Definition.new(
    key: 'test_sunder', name: 'Test Sunder', harmful: true, stacking: 'stack', max_stacks: 3,
    tick_interval_seconds: 60, duration_seconds: 300,
    battle_end: ConditionTypes::DEFAULT_BATTLE_END,
    effects: { 'while_active' => [{ 'type' => 'modifier', 'stat' => 'defense', 'amount' => -2 }.freeze].freeze }.freeze,
  ).freeze

  ALL = [STUN, SUNDER].index_by(&:key).freeze
end
