# frozen_string_literal: true

require 'test_helper'

class HealEffectTest < ActiveSupport::TestCase
  # Build a minimal resolution context; no DB writes, just objects with ids.
  def build_ctx(actor:, target: nil, rng_seed: 123, dry_run: true, verbose: false)
    action      = Action.new # unsaved; that's fine for effect-level tests
    action_type = ActionType.new(key: 'test_heal') # not persisted; not used by Heal itself
    ActionResolutionContext.new(
      actor: actor,
      action_type: action_type,
      target: target,
      inventory_item: nil,
      battle: nil,
      # action: action,
      dry_run: dry_run,
      verbose: verbose,
      rng: Random.new(rng_seed),
    )
  end

  test 'validate_schema! fails when target_method missing or wrong' do
    assert_nothing_raised { Effects::HealEffect.validate_schema!({ 'type' => 'heal', 'target_method' => 'self' }) }
    assert_nothing_raised { Effects::HealEffect.validate_schema!({ 'type' => 'heal', 'target_method' => 'specify' }) }
    assert_raise(ArgumentError) { Effects::HealEffect.validate_schema!({ 'type' => 'heal', 'target_method' => 'specify_other' }) }
    assert_raise(ArgumentError) { Effects::HealEffect.validate_schema!({ 'type' => 'heal', 'target_method' => 'everyone' }) }
    assert_raise(ArgumentError) { Effects::HealEffect.validate_schema!({ 'type' => 'heal' }) }
  end

  test 'validate! fails when target is required by config but not provided' do
    actor = generate_test_user
    ctx   = build_ctx(actor: actor, target: nil)

    effect = Effects::HealEffect.new({ 'type' => 'heal', 'target_method' => 'target' }, ctx: ctx)
    assert_raises { effect.validate! }
  end

  test 'heal with min/max uses seeded RNG and applies to explicit target' do
    actor  = generate_test_user
    target = actor

    # Same seed -> deterministic result
    ctx1 = build_ctx(actor: actor, target: target, rng_seed: 777)
    effect1 = Effects::HealEffect.new({ 'type' => 'heal', 'target_method' => 'self' }, ctx: ctx1)
    effect1.validate!
    effect1.resolve!
    out1 = ctx1.outcome_hash[:effect_resolutions].first

    ctx2 = build_ctx(actor: actor, target: target, rng_seed: 777)
    effect2 = Effects::HealEffect.new({ 'type' => 'heal', 'target_method' => 'self' }, ctx: ctx2)
    effect2.validate!
    effect2.resolve!
    out2 = ctx2.outcome_hash[:effect_resolutions].first

    assert out1[:requested_delta].positive?
    assert_equal out1[:requested_delta], out2[:requested_delta], 'Seeded RNG should produce identical deltas'
    assert_equal out1[:applied_delta], 0, 'Should not have applied any healing since the generated user was at 100% health'
    assert_equal out1[:final_hp], out1[:max_hp]
    assert_equal target.class.name, out1[:target_type]
    assert_equal target.id, out1[:target_id]
  end

  test 'reports overheal accurately' do
    actor = generate_test_user
    ctx1 = build_ctx(actor: actor, target: nil)
    effect1 = Effects::HealEffect.new({ 'type' => 'heal', 'target_method' => 'self' }, ctx: ctx1)
    effect1.validate!
    effect1.resolve!
    out1 = ctx1.outcome_hash[:effect_resolutions].first

    assert out1[:requested_delta].positive? # The intended healing value should be positive
    assert_equal 0, out1[:applied_delta] # The actual healing should be 0 since the actor was already at 100% health
    assert_equal out1[:requested_delta], out1[:overheal] # The intended healing should report as overheal
  end
end
