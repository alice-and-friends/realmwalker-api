# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'

# The effects engine on its own: resolve without writing, hit rolls, crits, stacks and HP capping.
class EffectsTest < ActiveSupport::TestCase
  include FixedCombatNumbers

  setup do
    @actor = generate_test_user
    @actor.update_columns(hp: 100, max_hp: 100)
    @target = generate_test_user
    @target.update_columns(hp: 100, max_hp: 100)
  end

  def ctx(roll: nil, hostile: true, trigger: 'on_use', stacks: 1)
    roles = trigger == 'on_use' ? { 'self' => @actor, 'target' => @target } : { 'self' => @target, 'source' => @actor }
    EffectContext.new(roles: roles, trigger: trigger, roll: roll, hostile: hostile, stacks: stacks)
  end

  def damage(on:, amount:, **extra)
    { 'type' => 'damage', 'on' => on, 'amount' => amount, 'damage_type' => 'piercing' }.merge(extra.stringify_keys)
  end

  test 'the maximum stacks of a move must be possible' do
    poison = { 'type' => 'apply_condition', 'on' => 'target', 'condition' => 'poison' }
    [{ 'max_stacks' => 1 }, { 'stacks' => 2, 'max_stacks' => 3 }].each do |extra|
      assert Effects.validate_definition!(poison.merge(extra), trigger: 'on_use')
    end
    [{ 'max_stacks' => 0 }, { 'max_stacks' => 'one' }, { 'stacks' => 2, 'max_stacks' => 1 }, { 'max_stacks' => 99 }].each do |extra|
      assert_raises(Effects::DefinitionError, extra.inspect) { Effects.validate_definition!(poison.merge(extra), trigger: 'on_use') }
    end
  end

  test 'resolving writes nothing until apply!' do
    context = Effects.run([damage(on: 'target', amount: 10)], ctx(roll: 'hit'))
    assert_equal 100, @target.reload.hp
    assert_equal(-10, context.results.first['hp_delta'])

    context.apply!
    assert_equal 90, @target.reload.hp
  end

  test 'a miss cancels effects on the target but not on yourself' do
    context = Effects.run([damage(on: 'self', amount: 5), damage(on: 'target', amount: 12)], ctx(roll: 'miss'))

    assert_equal(-5, context.results.first['hp_delta'])
    assert_equal 'miss', context.results.second['skipped']
  end

  test 'requires_hit can be set per effect' do
    context = Effects.run([damage(on: 'target', amount: 5, requires_hit: false)], ctx(roll: 'miss'))
    assert_equal(-5, context.results.first['hp_delta'])
  end

  test 'a crit doubles direct damage on the target only' do
    context = Effects.run([damage(on: 'self', amount: 5), damage(on: 'target', amount: 10)], ctx(roll: 'crit'))

    assert_equal(-5, context.results.first['hp_delta'])
    assert_not context.results.first['critical']
    assert_equal(-20, context.results.second['hp_delta'])
    assert context.results.second['critical']
  end

  test 'damage reports overkill and later effects on a downed target are skipped' do
    @target.update_columns(hp: 3)
    context = Effects.run([damage(on: 'target', amount: 10), damage(on: 'target', amount: 10)], ctx(roll: 'hit'))

    assert_equal(-3, context.results.first['hp_delta'])
    assert_equal 7, context.results.first['overkill']
    assert_equal 'down', context.results.second['skipped']
  end

  # --- The outcome is decided between every effect

  test 'once the actor goes down, nothing after it in the move happens' do
    @actor.update_columns(hp: 5)
    schemas = [damage(on: 'target', amount: 1), damage(on: 'self', amount: 5), damage(on: 'target', amount: 12),
               { 'type' => 'apply_condition', 'on' => 'target', 'condition' => 'poison' },
               { 'type' => 'heal', 'on' => 'self', 'amount' => 25, 'revives' => true },]
    %w[hit miss].each do |roll|
      results = Effects.run(schemas, ctx(roll: roll)).results
      assert_equal [nil, 'down', 'down', 'down'], results.drop(1).pluck('skipped'), roll
    end
    context = Effects.run(schemas, ctx(roll: 'hit'))
    context.apply!
    assert_equal [0, 99], [@actor.reload.hp, @target.reload.hp], 'what came before the cost still counts'
  end

  test 'once the target goes down, a cost listed after the hit is not paid' do
    @target.update_columns(hp: 5)
    results = Effects.run([damage(on: 'target', amount: 5), damage(on: 'self', amount: 5)], ctx(roll: 'hit')).results
    assert_equal [nil, 'down'], results.pluck('skipped')
  end

  test 'a condition stops between effects in battle, but not by real time' do
    @target.update_columns(hp: 3) # Has the condition; @actor is its source
    schemas = [damage(on: 'self', amount: 3), damage(on: 'source', amount: 3)]
    roles = { 'self' => @target, 'source' => @actor }
    in_battle = EffectContext.new(roles: roles, trigger: 'on_tick', sides: [@target, @actor])
    assert_equal [nil, 'down'], Effects.run(schemas, in_battle).results.pluck('skipped')
    assert_equal [nil, nil], Effects.run(schemas, ctx(trigger: 'on_tick')).results.pluck('skipped')
  end

  test 'in battle nothing runs at all if a side is already down' do
    @actor.update_columns(hp: 0)
    context = EffectContext.new(roles: { 'self' => @target }, trigger: 'on_tick', sides: [@target, @actor])
    assert_equal ['down'], Effects.run([damage(on: 'self', amount: 3)], context).results.pluck('skipped')
  end

  test 'healing is capped at max hp and reports overheal' do
    @actor.update_columns(hp: 90)
    context = Effects.run([{ 'type' => 'heal', 'on' => 'self', 'amount' => 25 }], ctx(hostile: false))

    assert_equal 10, context.results.first['hp_delta']
    assert_equal 15, context.results.first['overheal']
  end

  test 'condition effects scale with stacks, never roll, and land on the subject, not the source' do
    source = MonsterSpawn.create!
    source.update_columns(hp: 50, max_hp: 50)
    context = EffectContext.new(roles: { 'self' => @target, 'source' => source }, trigger: 'on_tick', stacks: 4)
    Effects.run([damage(on: 'self', amount: 3)], context)

    result = context.results.first
    assert_equal(-12, result['hp_delta'])
    assert_equal 'User', result['recipient_type']
    assert_equal @target.id, result['recipient_id']

    context.apply!
    assert_equal 88, @target.reload.hp
    assert_equal 50, source.reload.hp, "the source's HP is unchanged"
  end

  test 'healing does not revive someone at 0 hp' do
    @actor.update_columns(hp: 0)
    context = Effects.run([{ 'type' => 'heal', 'on' => 'self', 'amount' => 25 }], ctx(hostile: false))

    assert_equal 'down', context.results.first['skipped']
    context.apply!
    assert_equal 0, @actor.reload.hp
  end

  test 'a heal with revives: true heals from 0 hp' do
    @actor.update_columns(hp: 0)
    context = Effects.run([{ 'type' => 'heal', 'on' => 'self', 'amount' => 25, 'revives' => true }], ctx(hostile: false))

    assert_equal 25, context.results.first['hp_delta']
    assert_raises(Effects::DefinitionError) do
      Effects.validate_definition!({ 'type' => 'heal', 'amount' => 1, 'revives' => 'yes' }, trigger: 'on_use')
    end
  end

  test 'definitions are validated' do
    assert Effects.validate_definition!(damage(on: 'target', amount: 5), trigger: 'on_use')
    assert_raises(Effects::DefinitionError) { Effects.validate_definition!(damage(on: 'target', amount: 0), trigger: 'on_use') }
    assert_raises(Effects::DefinitionError) { Effects.validate_definition!(damage(on: 'source', amount: 5), trigger: 'on_use') }
    assert_raises(Effects::DefinitionError) { Effects.validate_definition!(damage(on: 'self', amount: 5, requires_hit: true), trigger: 'on_tick') }
    assert_raises(Effects::DefinitionError) { Effects.validate_definition!({ 'type' => 'modifier', 'stat' => 'defense', 'amount' => -2 }, trigger: 'on_use') }
  end

  # Conditions settle HP only: an evaluation never applies these, so they are rejected when a condition type is
  # defined (at boot) instead of being silently dropped
  test 'condition triggers reject effects that change conditions or items' do
    [{ 'type' => 'apply_condition', 'condition' => 'poison' }, { 'type' => 'remove_condition', 'condition' => 'poison' },
     { 'type' => 'consume_item' }].each do |schema|
      %w[on_apply on_tick on_expire].each do |trigger|
        assert_raises(Effects::DefinitionError, "#{schema['type']} on #{trigger}") { Effects.validate_definition!(schema, trigger: trigger) }
      end
    end
  end

end
