# frozen_string_literal: true

require 'test_helper'

# Uses the placeholder moves in ActionTypes. Rolls are forced so the tests don't depend on the RNG.
class ActionResolverTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @actor = generate_test_user
    @actor.update_columns(hp: 100, max_hp: 100)
    @dragon = Dungeon.create!
    @dragon.update_columns(hp: 200, max_hp: 200)
  end

  def execute(action_type, roll: nil, target: @dragon, **options)
    ActionResolver.new(actor: @actor, action_type: action_type, target: target, roll: roll, now: @t0, **options).execute!
  end

  test 'action type definitions are valid' do
    assert ActionTypes.validate_all!
    assert_raises(ActionTypes::UnknownActionType) { ActionTypes.find('not_a_move') }
  end

  test 'a hit deals damage and applies poison, attributed to the actor and the action' do
    action = execute('venom_strike', roll: 'hit')

    assert action.persisted?
    assert_equal 'venom_strike', action.action_type_key
    assert_equal 196, @dragon.reload.hp

    poison = @dragon.condition_instances.find_by!(key: 'poison')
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
    assert_equal 1, @dragon.condition_instances.find_by!(key: 'poison').stacks
  end

  test 'a self-inflicted cost happens even on a miss' do
    execute('blood_maledict', roll: 'miss')

    assert_equal 95, @actor.reload.hp
    assert_equal 200, @dragon.reload.hp
  end

  test 'the roll is reproducible from the seed' do
    first = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, rng_seed: 42, now: @t0)
    second = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, rng_seed: 42, now: @t0)

    assert_equal first.resolve!['roll'], second.resolve!['roll']
  end

  test 'resolve! alone writes nothing' do
    resolver = ActionResolver.new(actor: @actor, action_type: 'basic_attack', target: @dragon, roll: 'hit', now: @t0)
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
    @actor.apply_condition!('poison', source: @dragon, now: @t0)
    execute('cleanse', target: nil)

    assert_not @actor.affected_by?('poison')
  end

  test 'hostile actions need an enemy target' do
    assert_raises(ActionResolverError) { execute('basic_attack', target: nil) }
    assert_raises(ActionResolverError) { execute('basic_attack', target: @actor) }
  end

  test 'a stunned actor cannot act' do
    @actor.apply_condition!('stunned', source: @dragon, now: @t0)
    assert_raises(ActionResolverError) { execute('basic_attack', roll: 'hit') }
  end

  test 'a downed actor cannot act' do
    @actor.update_columns(hp: 0)
    assert_raises(ActionResolverError) { execute('basic_attack', roll: 'hit') }
  end
end
