# frozen_string_literal: true

require 'test_helper'

class ActionResolverTest < ActiveSupport::TestCase
  setup do
    @actor = Player.create!(name: "Alice", hp: 100, conditions: [])
    @target = Monster.create!(name: "Goblin", hp: 100, conditions: [])
  end

  test "resolves damage effect" do
    action_type = ActionType.create!(
      key: "test_damage",
      name: "Test Damage",
      effects: [{ "type" => "damage", "target" => "target" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert result[:success]
    assert_equal 1, result[:hp_deltas].size
    hp = result[:hp_deltas].first
    assert_equal "Monster", hp[:target_type]
    assert_equal @target.id, hp[:target_id]
    assert_operator hp[:delta], :<, 0
  end

  test "resolves heal effect" do
    action_type = ActionType.create!(
      key: "test_heal",
      name: "Test Heal",
      effects: [{ "type" => "heal", "target" => "actor" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert_equal 1, result[:hp_deltas].size
    hp = result[:hp_deltas].first
    assert_equal "Player", hp[:target_type]
    assert_equal @actor.id, hp[:target_id]
    assert_operator hp[:delta], :>, 0
  end

  test "resolves add_condition effect" do
    action_type = ActionType.create!(
      key: "test_add_condition",
      name: "Test Add Condition",
      effects: [{ "type" => "add_condition", "target" => "target", "condition" => "stunned" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert_equal 1, result[:condition_deltas].size
    cond = result[:condition_deltas].first
    assert_equal "Monster", cond[:target_type]
    assert_equal "stunned", cond[:condition]
    assert_equal "add", cond[:operation]
  end

  test "resolves remove_condition effect" do
    @target.update!(conditions: ["frozen"])

    action_type = ActionType.create!(
      key: "test_remove_condition",
      name: "Test Remove Condition",
      effects: [{ "type" => "remove_condition", "target" => "target", "condition" => "frozen" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert_equal 1, result[:condition_deltas].size
    cond = result[:condition_deltas].first
    assert_equal "remove", cond[:operation]
    assert_equal "frozen", cond[:condition]
  end

  test "resolves consume_item effect" do
    action_type = ActionType.create!(
      key: "test_consume_item",
      name: "Test Consume Item",
      effects: [{ "type" => "consume_item", "item_id" => "potion_small" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert_equal 1, result[:items_consumed].size
    item = result[:items_consumed].first
    assert_equal "Player", item[:actor_type]
    assert_equal @actor.id, item[:actor_id]
    assert_equal "potion_small", item[:item_id]
  end

  test "resolves flee effect" do
    action_type = ActionType.create!(
      key: "test_flee",
      name: "Test Flee",
      effects: [{ "type" => "flee_battle" }]
    )

    result = ActionResolver.new(@actor, @target, action_type, {}).resolve!

    assert result[:fled]
  end
end