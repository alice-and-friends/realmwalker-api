# frozen_string_literal: true

require 'test_helper'

class DamageEffectTest < ActiveSupport::TestCase
  # Build a minimal resolution context; no DB writes, just objects with ids.
  def build_ctx(actor:, target: nil, rng_seed: 123, dry_run: true, verbose: false)
    ActionResolutionContext.new(
      actor: actor,
      action_type: ActionType.new(key: 'test_damage'), # not persisted; not used by Heal itself
      target: target,
      inventory_item: nil,
      battle: nil,
      dry_run: dry_run,
      verbose: verbose,
      rng: Random.new(rng_seed),
    )
  end

  test 'reports overkill accurately' do
    actor = generate_test_user
    target = generate_test_user
    target.hp = 1
    ctx1 = build_ctx(actor: actor, target: target)
    effect1 = Effects::DamageEffect.new({ 'type' => 'damage', 'target_method' => 'specify' }, ctx: ctx1)
    effect1.validate!
    effect1.resolve!
    out1 = ctx1.outcome_hash[:effect_resolutions].first

    assert out1[:requested_delta].negative? # The initial hp delta should be negative
    assert_equal -1, out1[:applied_delta] # The actual damage should be 1 since the target had 1 hp
    assert_equal 9, out1[:overkill] # The remaining damage should report as overheal
  end
end
