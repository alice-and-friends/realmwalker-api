# frozen_string_literal: true

require 'test_helper'

class ActionTest < ActiveSupport::TestCase
  setup do
    @basic_attack = ActionRegistry.find('basic_attack')
    @player = users(:jane_doe)
    @target = users(:john_doe)
  end
  test 'uses healing potion' do
    user = generate_test_user
    user.hp = 1
    action = Action.new(
      actor_id: user.id,
      action_id: 'use_healing_potion',
      target_id: user.id,
    ).resolve!

    heal_amount = action.hp_deltas.first.value
    assert heal_amount.positive?

    action.apply!
    assert_operator user.reload.hp, :>, 1
  end
  test 'resolves and applies damage' do
    # Jane attacks John!
    battle = Battle.create!(player: @player, opponent: @target)
    action = Action.new(
      actor_id: @player.id,
      action_id: @basic_attack[:id],
      battle_id: battle.id,
      target_id: @target.id,
    ).resolve!

    assert action.resolved_at
    assert_equal 'hit', action.hit_type
    assert_not_empty action.hp_deltas

    hp_delta = action.hp_deltas.last[:value]
    assert hp_delta.negative?

    assert_difference -> { @target.reload.hp }, hp_delta, 'Targets hp should change' do
      action.apply!
    end
    assert action.applied_at
  end

  test 'to_log_message formats perspective for actor, target, and spectator' do
    # Jane attacks John!
    battle = Battle.create!(player: @player, opponent: @target)
    action = Action.new(
      actor_id: @player.id,
      action_id: @basic_attack[:id],
      battle_id: battle.id,
      target_id: @target.id,
    ).resolve!.apply!

    # simulate log from actor's perspective
    actor_log = action.to_log_message(spectator: @player).first
    assert_match /John loses \d+ hitpoints due to your attack\./, actor_log

    # simulate log from target's perspective
    target_log = action.to_log_message(spectator: @target).first
    assert_match /You lose \d+ hitpoints due to an attack by Jane\./, target_log

    # simulate log from a third party
    third_party = generate_test_user
    spectator_log = action.to_log_message(spectator: third_party).first
    assert_match /John loses \d+ hitpoints due to an attack by Jane\./, spectator_log
  end

  test 'to_log_message reports overkill' do
    @target.update_columns(hp: 1) # John has 1 hp

    # Jane attacks John!
    battle = Battle.create!(player: @player, opponent: @target)
    action = Action.new(
      actor_id: @player.id,
      action_id: @basic_attack[:id],
      battle_id: battle.id,
      target_id: @target.id,
    ).resolve!

    # Since it's a basic attach, we can assume that there is only one hp delta
    # Let's hack the delta to ensure some good damage
    action.hp_deltas.first[:value] = -10
    action.apply!

    assert action.target_died
    assert_equal 9, action.hp_deltas.first[:overkill]

    # simulate log from actor's perspective
    actor_log = action.to_log_message(spectator: @player).first
    assert_match /(9 overkill)/, actor_log
  end

  test "log ends with 'You are dead.'" do
    @player.update_columns(hp: 1) # Jane has 1 hp

    # Jane starts a fight with John, and John kills Jane!
    battle = Battle.create!(player: @player, opponent: @target)
    action = Action.new(
      actor_id: @target.id,
      action_id: @basic_attack[:id],
      battle_id: battle.id,
      target_id: @player.id,
    ).resolve!

    # Since it's a basic attach, we can assume that there is only one hp delta
    # Let's hack the delta to ensure some good damage
    action.hp_deltas.first[:value] = -10
    action.apply!

    assert action.target_died

    # simulate log from Jane's perspective
    actor_log = action.to_log_message(spectator: @player)
    assert_equal 2, actor_log.length
    assert_equal 'You are dead.', actor_log.last
  end
end
