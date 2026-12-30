# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'

# The damage types in the lines of a battle (TypedText). What the lines say is in battle_round_test.rb.
class BattleNarratorTest < ActiveSupport::TestCase
  include FixedCombatNumbers

  setup do
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.update_columns(name: 'Ladybug', hp: 100, max_hp: 100) # Its monster is random, and may have less HP than the damage
    @narrator = BattleNarrator.new(@player, @monster_spawn)
  end

  # The line with its colored parts marked: "You strike the ladybug for [4 piercing]."
  def marked(line)
    assert_equal line.text, line.parts.pluck(:text).join
    line.parts.map { |part| part[:damage_type] ? "[#{part[:text]}|#{part[:damage_type]}]" : part[:text] }.join
  end

  def action(key, roll, actor: @player, target: @monster_spawn, **options)
    resolver = ActionResolver.new(actor: actor, action_type: key, target: target, roll: roll, **options)
    marked(@narrator.action(actor, ActionTypes.find(key), resolver.resolve!))
  end

  def tick(key, source:, recipient: @monster_spawn, **result)
    marked(@narrator.tick(ConditionTick.new(condition_key: key, source: source, hp_delta: result[:hp_delta],
                                            result: { recipient_id: recipient.id, **result }.stringify_keys)))
  end

  test 'each number and condition has its own type, also in a critical hit' do
    assert_equal 'You strike the ladybug for [4|piercing] with Venom Strike. The ladybug is [poisoned|poison].', action('venom_strike', 'hit')
    assert_equal 'Critical hit! You strike the ladybug for [10|bludgeoning].', action('basic_attack', 'crit')
    assert_equal 'The ladybug strikes you for [5|bludgeoning].', action('basic_attack', 'hit', actor: @monster_spawn, target: @player)
    assert_equal 'You lose [5 HP|necrotic] to Blood Maledict. You strike the ladybug for [12|necrotic] with Blood Maledict.', action('blood_maledict', 'hit')
  end

  test 'getting a condition, with its adjective if it has one' do
    applied = ->(key, recipient) do
      result = { 'effect' => 'apply_condition', 'recipient_id' => recipient.id, 'condition' => key }
      marked(@narrator.action(@player, ActionTypes.find('venom_strike'), { 'effects' => [result] }))
    end
    assert_equal 'You are [poisoned|poison].', applied.call('poison', @player)
    assert_equal 'The ladybug is [bleeding|bleeding].', applied.call('bleeding', @monster_spawn)
    assert_equal 'You are affected by [regeneration|healing].', applied.call('regeneration', @player)
  end

  test 'healing and removing a condition' do
    @player.update_columns(hp: 50)
    potion = @player.gain_item(Item.find_by!(name: 'Health Potion'))
    assert_equal 'You use a Health Potion. You recover [25 HP|healing].', action('health_potion', nil, target: nil, inventory_item: potion)
    assert_equal 'You are free of [poison|poison].', action('cleanse', nil, target: nil)
  end

  test 'a miss has no types' do
    assert_equal 'You miss.', action('basic_attack', 'miss')
  end

  test 'ticks, whoever caused them, and a condition that wears off' do
    assert_equal 'Your [poison|poison] hurts the ladybug for [6|poison].', tick('poison', source: @player, hp_delta: -6, damage_type: 'poison')
    assert_equal "The ladybug's [poison|poison] hurts you for [3|poison].",
                 tick('poison', source: @monster_spawn, recipient: @player, hp_delta: -3, damage_type: 'poison')
    assert_equal '[Bleeding|bleeding] hurts you for [2|bleeding].', tick('bleeding', source: nil, recipient: @player, hp_delta: -2, damage_type: 'bleeding')
    assert_equal '[Regeneration|healing] heals you for [1|healing].', tick('regeneration', source: nil, recipient: @player, hp_delta: 1)
    assert_equal 'The [bleeding|bleeding] on you wears off.', marked(@narrator.expired(@player, Condition.new(key: 'bleeding')))
  end
end
