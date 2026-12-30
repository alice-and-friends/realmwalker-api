# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'

# What a battle's lines say, from every viewer's side, and the damage types in them (TypedText). The facts come from
# BattleFacts, as in a battle. Storybook has the same lines: Components / Battle Log.
class BattleNarratorTest < ActiveSupport::TestCase
  include FixedCombatNumbers

  setup do
    @jane = generate_test_user
    @john = generate_test_user
    @jane.update_columns(display_name: 'Jane', hp: 100, max_hp: 100)
    @john.update_columns(display_name: 'John', hp: 100, max_hp: 100)
    @snake = snake
    @facts = BattleFacts.new(@jane, @snake)
  end

  def snake
    # Its monster is random, and may have less HP than the damage
    MonsterSpawn.create!.tap { |spawn| spawn.update_columns(name: 'Snake', hp: 100, max_hp: 100) }
  end

  # The line with its parts marked: "The snake loses [4|piercing] hitpoints due to your attack. {(3 overkill)}"
  def told(facts, viewer = @jane)
    line = BattleNarrator.new(viewer).tell(facts)
    return if line.nil?

    assert_equal line.text, line.parts.pluck(:text).join
    line.parts.map do |part|
      if part[:damage_type] then "[#{part[:text]}|#{part[:damage_type]}]"
      elsif part[:muted] then "{#{part[:text]}}"
      else part[:text]
      end
    end.join
  end

  # As the attacker or whoever acts, the other side, and someone who only watches
  def told_to_all(facts)
    [@jane, @snake, @john].map { |viewer| told(facts, viewer) }
  end

  def action(key, roll, actor: @jane, target: @snake, facts: @facts, **options)
    resolver = ActionResolver.new(actor: actor, action_type: key, target: target, roll: roll, **options)
    facts.action(actor, resolver.resolve!)
  end

  def tick(key, source:, recipient: @jane, facts: @facts, **result)
    facts.tick(ConditionTick.new(condition_key: key, source: source, result: { recipient_id: recipient.id, **result }.stringify_keys))
  end

  # --- Every viewer's side

  test 'an attack, as the attacker, the target and someone watching' do
    facts = action('basic_attack', 'hit')
    assert_equal ['The snake loses [5|bludgeoning] hitpoints due to your attack.',
                  'You lose [5|bludgeoning] hitpoints due to an attack by Jane.',
                  'The snake loses [5|bludgeoning] hitpoints due to an attack by Jane.'], told_to_all(facts)
  end

  test 'a miss' do
    assert_equal ['Your attack missed.', "Jane's attack missed.", "Jane's attack missed."], told_to_all(action('basic_attack', 'miss'))
    assert_equal "The snake's attack missed.", told(action('basic_attack', 'miss', actor: @snake, target: @jane))
  end

  test 'what an attack costs whoever makes it' do
    facts = action('blood_maledict', 'hit')
    assert_equal ['You lose [5|necrotic] hitpoints due to your own attack. The snake loses [12|necrotic] hitpoints due to your attack.',
                  'Jane loses [5|necrotic] hitpoints due to their own attack. You lose [12|necrotic] hitpoints due to an attack by Jane.',
                  'Jane loses [5|necrotic] hitpoints due to their own attack. The snake loses [12|necrotic] hitpoints due to an attack by Jane.'],
                 told_to_all(facts)
    assert_match(/\AThe snake loses .* due to its own attack\./, told(action('blood_maledict', 'hit', actor: @snake, target: @jane)))
  end

  test 'a tick of a condition' do
    facts = tick('poison', source: @snake, hp_delta: -3, damage_type: 'poison')
    assert_equal ["You lose [3|poison] hitpoints due to the snake's [poison|poison].",
                  'Jane loses [3|poison] hitpoints due to your [poison|poison].',
                  "Jane loses [3|poison] hitpoints due to the snake's [poison|poison]."], told_to_all(facts)
  end

  test 'the end' do
    assert_equal ['You defeat the snake.', 'Jane defeats you.', 'Jane defeats the snake.'], told_to_all(@facts.defeat(@snake, by: @jane))
    assert_equal ['The snake defeats you.', 'You defeat Jane.', 'The snake defeats Jane.'], told_to_all(@facts.defeat(@jane, by: @snake))
    assert_equal ['You are dead.', nil, nil], told_to_all(@facts.dead(@jane))
    assert_equal ['You flee.', 'Jane flees.', 'Jane flees.'], told_to_all(@facts.flee(@jane))
    assert_equal ["You can't act this turn.", "Jane can't act this turn.", "Jane can't act this turn."], told_to_all(@facts.cannot_act(@jane))
    assert_equal 'The snake has already been defeated.', told(@facts.already_defeated(@snake))
    assert_equal 'The battle ends, because nobody has made a move for 60 minutes.', told(@facts.timed_out)
  end

  # --- Overkill and overheal

  test 'the number is the whole blow, with what was too much of it after it' do
    @snake.update_columns(hp: 2)
    facts = action('basic_attack', 'crit')
    assert_equal ['Critical hit! The snake loses [10|bludgeoning] hitpoints due to your attack. {(8 overkill)}',
                  'Critical hit! You lose [10|bludgeoning] hitpoints due to an attack by Jane. {(8 overkill)}',
                  'Critical hit! The snake loses [10|bludgeoning] hitpoints due to an attack by Jane. {(8 overkill)}'], told_to_all(facts)
    assert_equal "You lose [3|poison] hitpoints due to the snake's [poison|poison]. {(1 overkill)}",
                 told(tick('poison', source: @snake, hp_delta: -2, overkill: 1, damage_type: 'poison'))
  end

  test 'a blow that is resisted down to nothing still has its number' do
    nothing = { 'effect' => 'damage', 'recipient_id' => @snake.id, 'hp_delta' => 0, 'overkill' => 0, 'damage_type' => 'piercing' }
    assert_equal 'The snake loses [0|piercing] hitpoints due to your attack.',
                 told(@facts.action(@jane, { 'effects' => [nothing] }))
  end

  test 'healing, and what was too much of it' do
    potion = @jane.gain_item(Item.find_by!(name: 'Health Potion'))
    heal = -> { action('health_potion', nil, target: nil, inventory_item: potion) }
    @jane.update_columns(hp: 50)
    assert_equal ['You are healed for [25|healing] hitpoints.', *(['Jane is healed for [25|healing] hitpoints.'] * 2)], told_to_all(heal.call)
    @jane.update_columns(hp: 90)
    assert_equal 'You are healed for [25|healing] hitpoints. {(15 overheal)}', told(heal.call)
    @jane.update_columns(hp: 100)
    assert_equal 'You are healed for [25|healing] hitpoints. {(25 overheal)}', told(heal.call)
  end

  # --- Conditions

  test 'each number and condition has its own type, and what came of a move does not name it' do
    assert_equal 'The snake loses [4|piercing] hitpoints due to your attack. The snake is [poisoned|poison].', told(action('venom_strike', 'hit'))
    assert_equal 'You lose [5|bludgeoning] hitpoints due to an attack by the snake.', told(action('basic_attack', 'hit', actor: @snake, target: @jane))
  end

  test 'getting a condition, with its adjective if it has one' do
    applied = ->(key, recipient) do
      result = { 'effect' => 'apply_condition', 'recipient_id' => recipient.id, 'condition' => key }
      told(@facts.action(@jane, { 'effects' => [result] }))
    end
    assert_equal 'You are [poisoned|poison].', applied.call('poison', @jane)
    assert_equal 'The snake is [bleeding|bleeding].', applied.call('bleeding', @snake)
    assert_equal 'You are affected by [regeneration|healing].', applied.call('regeneration', @jane)
  end

  test 'losing a condition' do
    assert_equal ['You are free of [poison|poison].', *(['Jane is free of [poison|poison].'] * 2)], told_to_all(action('cleanse', nil, target: nil))
    assert_equal ['The [bleeding|bleeding] on you wears off.', *(['The [bleeding|bleeding] on Jane wears off.'] * 2)],
                 told_to_all(@facts.expired(@jane, Condition.new(key: 'bleeding')))
  end

  test 'ticks, whoever caused them' do
    hurt = { hp_delta: -6, damage_type: 'poison' }
    assert_equal 'The snake loses [6|poison] hitpoints due to your [poison|poison].', told(tick('poison', source: @jane, recipient: @snake, **hurt))
    assert_equal "The snake loses [6|poison] hitpoints due to John's [poison|poison].", told(tick('poison', source: @john, recipient: @snake, **hurt))
    assert_equal 'You lose [1|bleeding] hitpoint due to [bleeding|bleeding].', told(tick('bleeding', source: nil, hp_delta: -1, damage_type: 'bleeding'))
    assert_equal 'You are healed for [2|healing] hitpoints due to [regeneration|healing].', told(tick('regeneration', source: nil, hp_delta: 2))
  end

  test 'immunity is said once' do
    immune = %w[damage apply_condition].map do |effect|
      { 'effect' => effect, 'skipped' => 'immune', 'damage_type' => 'poison', 'recipient_id' => @snake.id }
    end
    facts = @facts.action(@jane, { 'effects' => immune })
    assert_equal ['The snake is immune to [poison|poison].', 'You are immune to [poison|poison].', 'The snake is immune to [poison|poison].'],
                 told_to_all(facts)
  end

  test 'two equal hits are both told' do
    hit = { 'effect' => 'damage', 'recipient_id' => @snake.id, 'hp_delta' => -5, 'damage_type' => 'piercing' }
    facts = @facts.action(@jane, { 'effects' => [hit, hit.dup] })
    assert_equal ['The snake loses [5|piercing] hitpoints due to your attack.'] * 2, facts.map { |fact| told([fact]) }
  end

  test 'the line a turn starts with is the only one that names the move' do
    announced = ->(key) { told_to_all(@facts.announcement(@jane, ActionTypes.find(key))) }
    assert_equal ['You use Venom Strike.', 'Jane uses Venom Strike.', 'Jane uses Venom Strike.'], announced.call('venom_strike')
    assert_equal ['You flee.', 'Jane flees.', 'Jane flees.'], announced.call('flee')
    assert_equal ["You can't act this turn.", "Jane can't act this turn.", "Jane can't act this turn."], announced.call('skip')
  end

  test 'nothing came of a move' do
    assert_empty @facts.action(@jane, { 'effects' => [] })
  end

  # --- More than two in a battle

  test 'monsters of the same kind are "a snake", the only one of its kind is "the"' do
    troll = snake.tap { |spawn| spawn.update_columns(name: 'Cave Troll') }
    facts = BattleFacts.new(@jane, @john, @snake, snake, troll)
    assert_equal ['A snake loses [5|bludgeoning] hitpoints due to your attack.', 'You lose [5|bludgeoning] hitpoints due to an attack by Jane.',
                  'A snake loses [5|bludgeoning] hitpoints due to an attack by Jane.'], told_to_all(action('basic_attack', 'hit', facts: facts))
    assert_equal "A snake's attack missed.", told(action('basic_attack', 'miss', actor: @snake, target: @john, facts: facts))
    assert_equal 'John loses [5|bludgeoning] hitpoints due to an attack by the cave troll.',
                 told(action('basic_attack', 'hit', actor: troll, target: @john, facts: facts))
    assert_equal 'John defeats a snake.', told(facts.defeat(@snake, by: @john))
  end

  test 'an owl, not a owl' do
    owls = Array.new(2) { snake.tap { |spawn| spawn.update_columns(name: 'Owl') } }
    assert_equal 'You lose [5|bludgeoning] hitpoints due to an attack by an owl.',
                 told(action('basic_attack', 'hit', actor: owls.first, target: @jane, facts: BattleFacts.new(@jane, *owls)))
  end

  test 'the poison of a snake that is not in this battle is not that of the one that is' do
    assert_equal "You lose [3|poison] hitpoints due to a snake's [poison|poison].",
                 told(tick('poison', source: snake, hp_delta: -3, damage_type: 'poison'))
  end

  test 'a tick on someone outside this battle has their name' do
    hurt = { recipient_type: 'User', hp_delta: -3, damage_type: 'poison' }
    assert_equal 'John loses [3|poison] hitpoints due to your [poison|poison].', told(tick('poison', source: @jane, recipient: @john, **hurt))
  end

  # --- As they are stored

  test 'facts tell the same after a round trip through JSON, without the database' do
    facts = action('venom_strike', 'hit') + tick('poison', source: @john, recipient: @snake, hp_delta: -3, damage_type: 'poison')
    stored = JSON.parse(facts.to_json)
    narrator = BattleNarrator.new(@john)
    queries = 0
    counter = ->(*) { queries += 1 }
    text = ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { narrator.tell(stored).text }
    assert_equal ['The snake loses 4 hitpoints due to an attack by Jane. The snake is poisoned. The snake loses 3 hitpoints due to your poison.', 0],
                 [text, queries]
  end
end
