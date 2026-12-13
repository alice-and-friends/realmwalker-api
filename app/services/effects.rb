# frozen_string_literal: true

# The effects engine, shared by actions and conditions. See docs/effects.md.
#
# An effect is a small rule from a definition, e.g. { 'type' => 'damage', 'on' => 'target', 'amount' => 5,
# 'damage_type' => 'piercing' }. Action types run their effects once (trigger 'on_use'). Condition types attach
# effects to triggers: 'on_apply', 'on_tick', 'on_expire', and 'while_active' (queried, never run).
module Effects
  TRIGGERS = %w[on_use on_apply on_tick on_expire while_active].freeze
  RUN_TRIGGERS = %w[on_use on_apply on_tick on_expire].freeze
  CONDITION_TRIGGERS = %w[on_apply on_tick on_expire while_active].freeze

  # 'self' is the actor (actions) or whoever has the condition (conditions).
  # 'target' is the action's chosen target. 'source' is whoever applied the condition.
  ACTION_ROLES = %w[self target].freeze
  CONDITION_ROLES = %w[self source].freeze

  ROLLS = %w[miss hit crit].freeze
  CRIT_DAMAGE_MULTIPLIER = 2 # Crits double direct damage only (Alice, 2026-12-13). Placeholder value.

  class DefinitionError < ArgumentError; end

  def self.validate_definition!(schema, trigger:)
    schema = schema.stringify_keys
    Effects::Factory.class_for(schema['type']).validate_definition!(schema, trigger: trigger)
  end

  # Runs effect definitions in order against a context. Results are collected in ctx.results;
  # nothing is written until ctx.apply! (or, for conditions, the evaluator persists).
  def self.run(schemas, ctx)
    schemas.each { |schema| Effects::Factory.build(schema, ctx).run! }
    ctx
  end
end
