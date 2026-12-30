# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# Uses the placeholder moves in ActionTypes. Rolls are forced so the tests don't depend on the RNG.
class ActionResolverTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @actor = generate_test_user
    @actor.update_columns(hp: 100, max_hp: 100)
    @dragon = MonsterSpawn.create!
    @dragon.update_columns(hp: 200, max_hp: 200)
  end

  teardown do
    Timecop.return
  end

  def execute(action_type, roll: nil, target: @dragon, **options)
    Timecop.freeze(@t0)
    ActionResolver.new(actor: @actor, action_type: action_type, target: target, roll: roll, **options).execute!
  end

  test 'action type definitions are valid' do
    assert ActionTypes.validate_all!
    assert_raises(ActionTypes::UnknownActionType) { ActionTypes.find('not_a_move') }
  end

  test 'descriptions fit on a button in the battle screen' do
    too_long = ActionTypes.all.select { |action_type| action_type.description.text.length > 25 }
    assert_empty too_long.map(&:key)
  end

  test 'the numbers and conditions in a description have the damage type of the effect they are about' do
    ActionTypes.all.each do |action_type|
      typed = action_type.description.parts.select { |part| part[:damage_type] }.map { |part| [part[:text].delete_suffix(' HP'), part[:damage_type]] }
      expected = action_type.effects.reject { |effect| effect['type'] == 'consume_item' || effect['amount'] == 'formula' }.map do |effect|
        next [effect['condition'], ConditionTypes.find(effect['condition']).damage_type] if effect['condition']

        [effect['amount'].to_s, effect['damage_type'] || 'healing']
      end
      assert_equal expected, typed, action_type.key
    end
  end

  test 'a hit deals damage and applies poison, attributed to the actor and the action' do
    action = execute('venom_strike', roll: 'hit')

    assert action.persisted?
    assert_equal 'venom_strike', action.action_type_key
    assert_equal 196, @dragon.reload.hp

    poison = @dragon.conditions.find_by!(key: 'poison')
    assert_equal @actor.id, poison.source_id
    assert_equal action.id, poison.source_action_id
    assert_equal 1, poison.stacks
  end

  test 'a miss does neither' do
    action = execute('venom_strike', roll: 'miss')

    assert_equal 200, @dragon.reload.hp
    assert_not @dragon.affected_by?('poison')
    assert_equal %w[miss miss], action.result_data['effects'].map { |r| r['skipped'] }
  end

  test 'a crit doubles the damage but not the poison' do
    execute('venom_strike', roll: 'crit')

    assert_equal 192, @dragon.reload.hp
    assert_equal 1, @dragon.conditions.find_by!(key: 'poison').stacks
  end

  test 'a self-inflicted cost happens even on a miss' do
    execute('blood_maledict', roll: 'miss')

    assert_equal 95, @actor.reload.hp
    assert_equal 200, @dragon.reload.hp
  end

  test 'a cost that kills the actor spares the target' do
    @actor.update_columns(hp: 5)
    action = execute('blood_maledict', roll: 'hit')

    assert_equal [0, 200], [@actor.reload.hp, @dragon.reload.hp]
    assert_equal [nil, 'down'], action.result_data['effects'].pluck('skipped')
  end

  test 'conditions an action applies use the action timestamp' do
    clock = @t0
    Time.stub(:current, -> { clock += 1.second }) do # Every read of the clock is a second later
      action = ActionResolver.new(actor: @actor, action_type: 'venom_strike', target: @dragon, roll: 'hit').execute!
      assert_equal action.executed_at, @dragon.conditions.find_by!(key: 'poison').applied_at
    end
  end

  test 'the roll is reproducible from the seed' do
    Timecop.freeze(@t0)
    first = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, rng_seed: 42)
    second = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, rng_seed: 42)

    assert_equal first.resolve!['roll'], second.resolve!['roll']
  end

  test 'a move that has no hit roll says so, whatever roll is forced' do
    assert_nil ActionResolver.new(actor: @actor, action_type: 'cleanse', roll: 'hit').resolve!['roll']
  end

  test 'resolve! alone writes nothing' do
    Timecop.freeze(@t0)
    resolver = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, roll: 'hit')
    resolver.resolve!

    assert_equal 200, @dragon.reload.hp
    assert_not resolver.action.persisted?
  end

  test 'health potion consumes the item and heals' do
    @actor.update_columns(hp: 50)
    inventory_item = @actor.gain_item Item.find_by!(name: 'Health Potion')

    execute('health_potion', target: nil, inventory_item: inventory_item)

    assert_equal 75, @actor.reload.hp
    assert_not InventoryItem.exists?(inventory_item.id)
  end

  test 'health potion needs the right item' do
    assert_raises(ActionResolverError) { execute('health_potion', target: nil) }
  end

  test 'cleanse removes poison' do
    Timecop.freeze(@t0)
    @actor.apply_condition!('poison', source: @dragon)
    execute('cleanse', target: nil)

    assert_not @actor.affected_by?('poison')
  end

  test 'hostile actions need an enemy target' do
    assert_raises(ActionResolverError) { execute('basic_attack', target: nil) }
    assert_raises(ActionResolverError) { execute('basic_attack', target: @actor) }
  end

  test 'a stunned actor cannot act' do
    Timecop.freeze(@t0)
    @actor.apply_condition!('test_stun', source: @dragon)
    assert_raises(ActionResolverError) { execute('basic_attack', roll: 'hit') }
  end

  test 'a downed actor cannot act' do
    @actor.update_columns(hp: 0)
    assert_raises(ActionResolverError) { execute('basic_attack', roll: 'hit') }
  end

  test 'execute! applies effects in listed order, a condition before a later hit' do
    poison_then_hit = ActionTypes::Definition.new(
      key: 'basic_attack', # Action validates the key; the effects are what's under test
      name: 'Poison, then hit',
      targets: 'enemy',
      effects: [
        { 'type' => 'apply_condition', 'on' => 'target', 'condition' => 'poison' },
        { 'type' => 'damage', 'on' => 'target', 'amount' => 5, 'damage_type' => 'piercing' },
      ],
      hit_chances: ActionTypes::DEFAULT_HIT_CHANCES,
    )
    assert poison_then_hit.validate!

    action = execute(poison_then_hit, roll: 'hit')

    assert_equal(%w[apply_condition damage], action.result_data['effects'].pluck('effect'))
    assert_equal 195, action.result_data['effects'].second['hp_after']
    assert_equal 195, @dragon.reload.hp
    poison = @dragon.conditions.find_by!(key: 'poison')
    assert_equal action.id, poison.source_action_id
  end

  test 'resolve! is a pure preview, even for a stunned or poisoned actor' do
    Timecop.freeze(@t0 - 5.minutes)
    @actor.apply_condition!('poison', source: @dragon)
    @actor.apply_condition!('test_stun', source: @dragon) # Expired by @t0
    ticks_before = ConditionTick.count
    hp_before = @actor.reload.hp

    Timecop.freeze(@t0)
    resolver = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, roll: 'hit')
    resolver.resolve!
    assert_equal ticks_before, ConditionTick.count
    assert_equal hp_before, @actor.reload.hp

    @actor.apply_condition!('test_stun', source: @dragon)
    ticks_before = ConditionTick.count
    Timecop.freeze(@t0 + 30.seconds)
    stunned = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, roll: 'hit')
    assert_raises(ActionResolverError) { stunned.resolve! }
    assert_equal ticks_before, ConditionTick.count
    assert_equal 200, @dragon.reload.hp
  end

  test 'execute! settles due condition ticks on both participants before resolving' do
    Timecop.freeze(@t0 - 2.minutes)
    @dragon.apply_condition!('poison', source: @actor)
    Timecop.freeze(@t0 - 1.minute)
    @actor.apply_condition!('poison', source: @dragon)

    action = execute('basic_attack', roll: 'hit')

    assert_equal 2, @dragon.condition_ticks.where(event: 'tick').count
    assert_equal 1, @actor.condition_ticks.where(event: 'tick').count
    hit = action.result_data['effects'].first
    assert_equal 194, hit['hp_before'], 'the hit lands after the two poison ticks'
    assert_equal 189, @dragon.reload.hp
    assert_equal 97, @actor.reload.hp
  end

  test 'the caller can use the same object as actor and target' do
    @actor.update_columns(hp: 50)
    inventory_item = @actor.gain_item Item.find_by!(name: 'Health Potion')
    execute('health_potion', target: @actor, inventory_item: inventory_item)

    assert_equal 75, @actor.reload.hp
  end
end
