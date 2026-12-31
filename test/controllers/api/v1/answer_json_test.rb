# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'support/fixed_combat_numbers'
require 'support/fixed_rolls'

# The exact JSON of GET /actions, loot, the journal and the events in GET /home, which the client reads: keys, values,
# types, nesting and order. assert_json compares the answers as text, because comparing hashes would ignore the order.
class Api::V1::AnswerJsonTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers

  setup do
    @user = User.first # The API user in tests
  end

  teardown do
    Timecop.return
  end

  def assert_json(expected, actual)
    assert_equal JSON.pretty_generate(expected), JSON.pretty_generate(actual)
  end

  def answer
    response.parsed_body
  end

  # --- GET /actions

  # A move of the tests that does damage and is only for its user, so the list has one with damage types
  def with_bleeding_move
    bleed = ActionTypes::Definition.new(
      **TestActionTypes::ALL.fetch('test_cleanse').to_h,
      key: 'test_bleed', name: 'Test Bleed', description: TypedText.new('Lose ', ['5 HP', 'necrotic']),
      effects: [{ 'type' => 'damage', 'on' => 'self', 'amount' => 5, 'damage_type' => 'necrotic' }],
    )
    TestActionTypes.put_in(TestActionTypes::ALL.merge('test_bleed' => bleed))
    yield
  ensure
    TestActionTypes.put_in(TestActionTypes::ALL)
  end

  test 'the available actions' do
    with_bleeding_move do
      equip_shortsword(@user) # It has test_cleanse
      give_test_potion(@user)
      amulet = { id: Item.maximum(:id) + 1, type: 'amulet', icon: 'test', rarity: 'common', action_type_keys: %w[test_bleed] }
      @user.equip_item(@user.gain_item(Item.create!(name: 'Test Amulet', **amulet)), true)

      get '/api/v1/actions', headers: generate_headers
      assert_response :ok
      assert_json({ 'availableActions' => [
                    {
                      'key' => 'test_cleanse', 'name' => 'Test Cleanse', 'description' => 'Removes poison',
                      'descriptionParts' => [{ 'text' => 'Removes ' }, { 'text' => 'poison', 'damageType' => 'poison' }],
                      'targets' => 'self', 'requiresItem' => false, 'damageTypes' => [],
                    },
                    {
                      'key' => 'test_bleed', 'name' => 'Test Bleed', 'description' => 'Lose 5 HP',
                      'descriptionParts' => [{ 'text' => 'Lose ' }, { 'text' => '5 HP', 'damageType' => 'necrotic' }],
                      'targets' => 'self', 'requiresItem' => false, 'damageTypes' => ['necrotic'],
                    },
                    {
                      'key' => 'test_potion', 'name' => 'Test Potion', 'description' => 'Heals 25 HP',
                      'descriptionParts' => [{ 'text' => 'Heals ' }, { 'text' => '25 HP', 'damageType' => 'healing' }],
                      'targets' => 'self_or_ally', 'requiresItem' => true, 'damageTypes' => [],
                    },
                  ] }, answer,)
    end
  end

  test 'no available actions' do
    get '/api/v1/actions', headers: generate_headers
    assert_json({ 'availableActions' => [] }, answer)
  end

  # --- The journal

  def journal_entry(id)
    runestone = RunestonesHelper.find(id)
    { 'id' => id, 'name' => runestone.name, 'text' => runestone.text }
  end

  test 'the runestones in the journal, in the order they were discovered' do
    @user.discover_runestone('hope')
    @user.discover_runestone('elements')

    get '/api/v1/journal/runestones', headers: generate_headers
    assert_response :ok
    assert_json({
                  'discoveredRunestones' => [journal_entry('hope'), journal_entry('elements')],
                  'discoveredCount' => 2,
                  'undiscoveredCount' => RunestonesHelper.count - 2,
                }, answer,)
  end

  test 'an empty journal' do
    get '/api/v1/journal/runestones', headers: generate_headers
    assert_json({ 'discoveredRunestones' => [], 'discoveredCount' => 0, 'undiscoveredCount' => RunestonesHelper.count }, answer)
  end

  # --- The events

  def events_at(*time)
    Timecop.freeze(Time.utc(*time)) { get '/api/v1/home', headers: generate_headers }
    assert_response :ok
    answer['events']
  end

  def event(key, start_at, finish_at, active:)
    definition = Event.find(key)
    { 'id' => key, 'name' => definition.name, 'description' => definition.description,
      'startAt' => start_at, 'finishAt' => finish_at, 'active' => active, }
  end

  # An event on server time has UTC times, and one on local time has the offset of the place
  test 'the active events' do
    assert_json({
                  'eventsTimezone' => 'Europe/Oslo',
                  'active' => [
                    event('full_moon', '2027-01-13T00:00:00.000Z', '2027-01-16T00:00:00.000Z', active: true),
                    event('night_time', '2027-01-13T21:00:00.000+01:00', '2027-01-14T08:00:00.000+01:00', active: true),
                  ],
                  'upcoming' => [],
                }, events_at(2027, 1, 13, 22),)
  end

  test 'the upcoming events' do
    assert_json({
                  'eventsTimezone' => 'Europe/Oslo',
                  'active' => [],
                  'upcoming' => [
                    event('full_moon', '2027-01-13T00:00:00.000Z', '2027-01-16T00:00:00.000Z', active: false),
                    event('night_time', '2027-01-12T21:00:00.000+01:00', '2027-01-13T08:00:00.000+01:00', active: false),
                  ],
                }, events_at(2027, 1, 12, 12),)
  end

  test 'the events without a time zone' do
    failing = ->(*) { raise 'No answer' }
    events = DateTimeHelper.stub(:timezone_at_coordinates, failing) { events_at(2027, 1, 13, 22) }
    assert_json({
                  'eventsTimezone' => 'error',
                  'active' => [event('full_moon', '2027-01-13T00:00:00.000Z', '2027-01-16T00:00:00.000Z', active: true)],
                  'upcoming' => [],
                }, events,)
  end

  # --- Loot

  # Of the tests, because Alice may change the game's items
  def loot_items
    amulet = Item.create!(id: Item.maximum(:id) + 1, name: 'Test Charm', type: 'amulet', icon: 'test charm', rarity: 'rare', xp_bonus: 0.5)
    gem = Item.create!(id: amulet.id + 1, name: 'Test Gem', type: 'valuable', icon: 'test gem', rarity: 'common', stackable: true)
    [amulet, gem]
  end

  def loot_item_json(item, type:, name:, icon:, rarity:, bonuses:, equipable:)
    { 'id' => item.id, 'type' => type, 'name' => name, 'icon' => icon, 'rarity' => rarity, 'bonuses' => bonuses,
      'attack' => 0, 'defense' => 0, 'equipable' => equipable, 'twoHanded' => false, 'dropMaxAmount' => 1, }
  end

  def expected_loot_items(amulet, gem)
    [
      loot_item_json(amulet, type: 'amulet', name: 'Test Charm', icon: 'test charm', rarity: 'rare', bonuses: ['+50% xp'], equipable: true),
      loot_item_json(gem, type: 'valuable', name: 'Test Gem', icon: 'test gem', rarity: 'common', bonuses: [], equipable: false),
    ]
  end

  # Every loot roll gives this
  def with_loot(gold:, items:)
    original = LootGenerator.instance_method(:generate_loot)
    LootGenerator.define_method(:generate_loot) do
      LootContainer.new.tap do |loot|
        loot.add_gold(gold)
        items.each { |item| loot.add_item(item) }
      end
    end
    yield
  ensure
    LootGenerator.define_method(:generate_loot, original)
  end

  def search_battle_site
    monster_spawn = MonsterSpawn.create!(level: 1)
    monster_spawn.defeated!
    post "/api/v1/monster_spawns/#{monster_spawn.id}/search", headers: generate_headers
    assert_response :ok
    assert_equal %w[monsterSpawn loot], answer.keys
    answer['loot']
  end

  test 'the loot of a searched battle site' do
    amulet, gem = loot_items
    loot = with_loot(gold: 7, items: [amulet, gem]) { search_battle_site }
    assert_json({ 'empty' => false, 'gold' => 7, 'items' => expected_loot_items(amulet, gem) }, loot)
  end

  test 'a searched battle site with nothing left' do
    loot = with_loot(gold: 0, items: []) { search_battle_site }
    assert_json({ 'empty' => true, 'gold' => 0, 'items' => [] }, loot)
  end

  # What BattleRewards gets to store, before the database has its say. The keys aren't in camel case yet
  test 'loot as a battle stores it' do
    amulet, gem = loot_items
    loot = LootContainer.new
    loot.add_gold(7)
    [amulet, gem].each { |item| loot.add_item(item) }
    items = expected_loot_items(amulet, gem).map { |item| item.transform_keys(&:underscore) }
    assert_json({ 'empty' => false, 'gold' => 7, 'items' => items }, loot.as_json)
  end

  # The database doesn't keep the order of keys, so this one ignores it
  test 'the loot of a won battle' do
    amulet, gem = loot_items
    equip_shortsword(@user)
    monster_spawn = MonsterSpawn.create!(level: 1)
    [@user, monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) } # rubocop:disable Rails/SkipsModelValidations
    battle = Battle.start!(@user, monster_spawn)
    monster_spawn.update_columns(hp: 1) # rubocop:disable Rails/SkipsModelValidations
    with_loot(gold: 7, items: [amulet, gem]) do
      battle.take_turn!(action_type_key: 'basic_attack', turn: battle.next_turn, rng: FixedRolls.new('hit'))
    end

    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_response :ok
    loot = answer.dig('battle', 'rewards', 'loot')
    assert_json(with_sorted_keys({ 'empty' => false, 'gold' => 7, 'items' => expected_loot_items(amulet, gem) }), with_sorted_keys(loot))
  end

  def with_sorted_keys(value)
    case value
    when Hash then value.sort.to_h.transform_values { |inner| with_sorted_keys(inner) }
    when Array then value.map { |inner| with_sorted_keys(inner) }
    else value
    end
  end
end
