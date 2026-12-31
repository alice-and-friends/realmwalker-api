# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

class Api::V1::BattlesControllerTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    Timecop.freeze(Time.zone.parse('2026-01-01 12:00:00'))
    @user, @other_user = User.order(:id).first(2) # The API user in tests is the first one, so don't create more
    equip_shortsword(@user)
    @monster_spawn = MonsterSpawn.create!(level: 1) # The XP of the strongest monsters is over the maximum a player can have
    @monster_spawn.update_columns(name: 'Cave Troll')
    [@user, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  def json
    response.parsed_body
  end

  def start(opponent = @monster_spawn, type: 'MonsterSpawn')
    post '/api/v1/battles', params: { battle: { opponentType: type, opponentId: opponent.id } }, headers: generate_headers, as: :json
  end

  def started_battle
    start
    assert_response :created
    Battle.find(json['battleId'])
  end

  def act(battle, key, *rolls, turn: 1, item: nil)
    original = BattleRoundResolver.method(:new)
    with_rolls = ->(*args, **options) { original.call(*args, **options, rng: FixedRolls.new(*rolls)) }
    BattleRoundResolver.stub(:new, with_rolls) do
      post "/api/v1/battles/#{battle.id}/actions", params: { actionIntent: { actionTypeKey: key, inventoryItemId: item }, turn: turn },
                                                   headers: generate_headers, as: :json
    end
  end

  # --- POST /battles

  test 'starts a battle, then returns the same one' do
    battle = started_battle
    assert_equal({ 'battleId' => battle.id }, json)
    start
    assert_response :ok
    assert_equal({ 'battleId' => battle.id }, json)
  end

  test 'refuses a second battle against someone else' do
    battle = started_battle
    start(MonsterSpawn.create!)
    assert_response :conflict
    assert_equal({ 'error' => 'already_in_battle', 'battleId' => battle.id }, json)
  end

  test 'says why a battle cannot start' do
    { 'opponent_down' => -> { @monster_spawn.update_columns(hp: 0) },
      'opponent_defeated' => -> { @monster_spawn.update_columns(status: 'defeated', defeated_at: Time.current) },
      'opponent_expired' => -> { @monster_spawn.update_columns(status: 'expired') } }.each do |reason, arrange|
      [@user, @monster_spawn].each { |entity| entity.update_columns(hp: 100) }
      arrange.call
      start
      assert_response :unprocessable_entity
      assert_equal({ 'error' => 'cannot_start', 'reason' => reason }, json)
    end
    assert_equal 0, Battle.count
  end

  test 'a dead player cannot start a battle' do
    @user.update_columns(hp: 0)
    start
    assert_response :conflict
    assert_equal({ 'error' => 'player_dead', 'death' => nil }, json) # HP set by hand: dead, but it cost nothing
    assert_equal 0, Battle.count
  end

  test 'only against an existing monster spawn' do
    start(@other_user, type: 'User')
    assert_response :unprocessable_entity
    start(@other_user)
    assert_response :not_found
  end

  # --- GET /battles/:id

  def announcement(text)
    { 'text' => text, 'parts' => [{ 'text' => text }] }
  end

  test 'shows the battle' do
    battle = started_battle
    potion = give_test_potion(@user)
    @monster_spawn.apply_condition!('poison', source: @user, battle: battle, stacks: 2)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_response :ok

    shown = json['battle']
    assert_equal %w[availableActions death endReason endedAt id log opponent player rewards status turn winner], shown.keys.sort
    assert_equal [battle.id, 'ongoing', nil, nil, nil, 1, nil, []],
                 shown.values_at('id', 'status', 'endReason', 'endedAt', 'rewards', 'turn', 'winner', 'log')
    assert_equal({ 'id' => @user.id, 'name' => @user.name, 'level' => @user.level, 'hp' => 100, 'maxHp' => 100, 'conditions' => [] }, shown['player'])
    assert_equal({ 'id' => @monster_spawn.id, 'name' => 'Cave Troll', 'level' => @monster_spawn.level, 'hp' => 100, 'maxHp' => 100,
                   'conditions' => [{ 'key' => 'poison', 'name' => 'Poisoned', 'harmful' => true, 'damageType' => 'poison', 'stacks' => 2, 'expiresInSeconds' => nil,
                                     'nextTickInSeconds' => nil, 'damagePerTick' => 6, 'blocksRegeneration' => false, 'turnsLeft' => 10 }],
                   'icon' => @monster_spawn.monster.name.downcase.tr(' ', '-') }, shown['opponent'])
    assert_equal %w[basic_attack test_venom test_sacrifice test_potion test_cleanse flee], shown['availableActions'].pluck('key')
    assert_equal({ 'key' => 'test_potion', 'name' => 'Test Potion', 'description' => 'Heals 25 HP',
                   'descriptionParts' => [{ 'text' => 'Heals ' }, { 'text' => '25 HP', 'damageType' => 'healing' }],
                   'announcement' => announcement('You use Test Potion.'),
                   'inventoryItemId' => potion.id, 'disabled' => false }, shown['availableActions'].fourth)
  end

  # Or another request could play a round in between
  test 'the battle is read under the lock, not later while rendering' do
    battle = started_battle
    locked = false
    read_under_lock = []
    lock = ConditionLocks.method(:lock!)
    actor = ActionHelper.method(:actor)
    tracked_lock = lambda do |*args, &block|
      lock.call(*args) do |rows|
        before = locked
        locked = true
        block.call(rows)
      ensure
        locked = before
      end
    end
    tracked_actor = lambda do |player|
      read_under_lock << locked
      actor.call(player)
    end
    ConditionLocks.stub(:lock!, tracked_lock) do
      ActionHelper.stub(:actor, tracked_actor) { get "/api/v1/battles/#{battle.id}", headers: generate_headers }
    end
    assert_response :ok
    assert_equal [true], read_under_lock
  end

  # Pinned damage: 5 (FixedCombatNumbers)
  test 'offers one basic attack, with or without a weapon, and refuses the other' do
    battle = started_battle
    basic = lambda do
      get "/api/v1/battles/#{battle.id}", headers: generate_headers
      json['battle']['availableActions'].select { |action| action['key'].in?(%w[basic_attack unarmed_strike]) }
    end
    parts = [{ 'text' => 'Deals ' }, { 'text' => '5', 'damageType' => 'bludgeoning' }, { 'text' => ' damage' }]
    shown = { 'description' => 'Deals 5 damage', 'descriptionParts' => parts, 'inventoryItemId' => nil, 'disabled' => false }
    assert_equal [{ 'key' => 'basic_attack', 'name' => 'Attack', 'announcement' => announcement('You use Attack.'), **shown }], basic.call
    act(battle, 'unarmed_strike', 'hit', 'hit')
    assert_response :unprocessable_entity
    assert_equal({ 'error' => 'invalid_move', 'message' => 'Unarmed Strike is only possible without a weapon.' }, json)

    @user.unequip_item(@user.weapon)
    assert_equal [{ 'key' => 'unarmed_strike', 'name' => 'Unarmed Strike', 'announcement' => announcement('You use Unarmed Strike.'), **shown }], basic.call
    act(battle, 'basic_attack', 'hit', 'hit')
    assert_equal({ 'error' => 'invalid_move', 'message' => 'Attack needs a weapon. Equip one first.' }, json)
    act(battle, 'unarmed_strike', 'hit', 'hit')
    assert_equal ['You use Unarmed Strike.', 'The cave troll loses 5 hitpoints due to your attack.', 'You lose 5 hitpoints due to an attack by the cave troll.'],
                 json['events'].pluck('text')
  end

  test 'both sides are settled before they are shown' do
    battle = started_battle
    @monster_spawn.apply_condition!('poison', source: @user) # From outside the battle: real time
    Timecop.freeze(Time.current + 2.minutes)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_equal 94, json['battle']['opponent']['hp']
  end

  test "someone else's battle is not found" do
    battle = Battle.start!(@other_user, @monster_spawn)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_response :not_found
    act(battle, 'flee')
    assert_response :not_found
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :not_found
    assert battle.reload.battle_ongoing?
  end

  # --- POST /battles/:id/actions

  test 'plays a round' do
    battle = started_battle
    act(battle, 'basic_attack', 'hit', 'hit')
    assert_response :ok

    five = { 'text' => '5', 'damageType' => 'bludgeoning' }
    lines = [announcement('You use Attack.'),
             { 'text' => 'The cave troll loses 5 hitpoints due to your attack.',
               'parts' => [{ 'text' => 'The cave troll loses ' }, five, { 'text' => ' hitpoints due to ' }, { 'text' => 'your attack' }, { 'text' => '.' }] },
             { 'text' => 'You lose 5 hitpoints due to an attack by the cave troll.',
               'parts' => [{ 'text' => 'You lose ' }, five, { 'text' => ' hitpoints due to ' }, { 'text' => 'an attack by the cave troll' }, { 'text' => '.' }] }]
    assert_equal [lines.first.merge('player' => { 'hp' => 100, 'conditions' => [] }, 'opponent' => { 'hp' => 100, 'conditions' => [] }),
                  lines.second.merge('player' => { 'hp' => 100, 'conditions' => [] }, 'opponent' => { 'hp' => 95, 'conditions' => [] }),
                  lines.last.merge('player' => { 'hp' => 95, 'conditions' => [] }, 'opponent' => { 'hp' => 95, 'conditions' => [] })], json['events']
    assert_equal [2, 95, 95], [json['battle']['turn'], json['battle']['player']['hp'], json['battle']['opponent']['hp']]
    assert_equal [{ 'turn' => 1, 'lines' => lines }], json['battle']['log']
  end

  # The client shows it before the answer is there
  test 'every action announces the line its turn starts with' do
    give_test_potion(@user)
    actions = lambda do |battle|
      get "/api/v1/battles/#{battle.id}", headers: generate_headers
      json['battle']['availableActions']
    end
    battle = started_battle
    actions.call(battle).each do |action|
      Battle.transaction do
        act(battle, action['key'], 'miss', 'miss', item: action['inventoryItemId'])
        assert_equal action['announcement'], json['events'].first.slice('text', 'parts'), action['key']
        raise ActiveRecord::Rollback
      end
    end
  end

  test 'the overkill of the last blow is muted' do
    battle = started_battle
    battle.opponent.update_columns(hp: 2)
    act(battle, 'basic_attack', 'hit')
    assert_equal 'The cave troll loses 5 hitpoints due to your attack. (3 overkill)', json['events'].second['text']
    assert_equal({ 'text' => '(3 overkill)', 'muted' => true }, json['events'].second['parts'].last)
    assert_equal json['events'].map { |event| event.slice('text', 'parts') }, json['battle']['log'].last['lines']
  end

  test 'a round stored without parts still has its text in the log' do
    battle = started_battle
    battle.rounds.create!(turn: 1, events: [{ text: 'You strike the cave troll for 5.', player: {}, opponent: {} }])
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_equal [{ 'turn' => 1, 'lines' => [{ 'text' => 'You strike the cave troll for 5.' }] }], json['battle']['log']
  end

  test 'sending a played turn again returns the same events, also for the move that ended the battle' do
    battle = started_battle
    act(battle, 'test_venom', 'hit', 'hit')
    first = json
    act(battle, 'test_venom')
    assert_response :ok
    assert_equal first, json

    @monster_spawn.update_columns(hp: 1)
    act(battle, 'basic_attack', 'hit', turn: 2)
    last = json
    assert_equal %w[completed won player], last['battle'].values_at('status', 'endReason', 'winner')
    assert_empty last['battle']['availableActions']
    xp = @monster_spawn.monster.xp
    assert_equal xp, last['battle']['rewards']['xpGained']
    assert_equal %w[levelAfter levelBefore loot xpGained], last['battle']['rewards'].keys.sort
    assert_equal Time.current, Time.zone.parse(last['battle']['endedAt'])

    Timecop.freeze(Time.current + 1.minute)
    assert_no_difference(-> { @user.reload.xp }) do
      act(battle, 'basic_attack', turn: 2)
      assert_response :ok
      assert_equal last['battle'].slice('rewards', 'endedAt'), json['battle'].slice('rewards', 'endedAt')
      assert_equal last['events'], json['events']
      get "/api/v1/battles/#{battle.id}", headers: generate_headers
      assert_equal last['battle'].slice('rewards', 'endedAt'), json['battle'].slice('rewards', 'endedAt')
      post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
      assert_equal last['battle']['rewards'], json['battle']['rewards']
    end
  end

  test 'a lost battle names the winner and says what the death cost, once' do
    @user.inventory_items.destroy_all # Equipped gear has a chance of being lost too
    2.times { @user.gain_item(Item.find_by!(name: 'Shortsword')) }
    battle = started_battle
    @user.update_columns(hp: 1, xp: 700, level: 3)
    act(battle, 'unarmed_strike', 'miss', 'hit')
    lost = json
    assert_equal %w[completed lost opponent], lost['battle'].values_at('status', 'endReason', 'winner')
    assert_equal ['The cave troll defeats you.', 'You are dead.'], lost['events'].pluck('text').last(2)
    death = lost['battle']['death']
    assert_equal [214, 3, nil], death.values_at('xpLost', 'levelBefore', 'amuletUsed')
    assert_includes death['itemsLost'], { 'name' => 'Shortsword', 'quantity' => 2, 'text' => '2 Shortswords' }
    assert_equal 486, @user.reload.xp

    act(battle, 'unarmed_strike', turn: 1)
    assert_response :ok
    assert_equal lost, json
    assert_equal 486, @user.reload.xp
    assert_equal 1, Action.deaths_of(@user).count
  end

  test 'a new turn on an ended battle and a wrong turn are conflicts' do
    battle = started_battle
    act(battle, 'basic_attack', 'hit', 'hit', turn: 5)
    assert_response :conflict
    assert_equal ['stale_turn', 1], [json['error'], json['battle']['turn']]

    act(battle, 'flee')
    assert_response :ok
    assert_equal [['You flee.'], 'fled', nil], [json['events'].pluck('text'), json['battle']['endReason'], json['battle']['winner']]

    act(battle, 'basic_attack', 'hit', 'hit', turn: 2)
    assert_response :conflict
    assert_equal %w[battle_ended completed], [json['error'], json['battle']['status']]
  end

  test 'refuses impossible moves' do
    battle = started_battle
    [['no_such_move', 1], ['test_potion', 1], ['skip', 1], [nil, 1], ['basic_attack', nil], ['basic_attack', 'x']].each do |key, turn|
      act(battle, key, 'hit', 'hit', turn: turn)
      assert_response :unprocessable_entity, key.inspect
      assert_equal 'invalid_move', json['error']
    end
    assert_equal 1, battle.next_turn
  end

  test 'while the player cannot act, skip is the only action' do
    battle = started_battle
    @user.apply_condition!('test_stun', source: @monster_spawn, battle: battle)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_equal [{ 'key' => 'skip', 'name' => 'Continue', 'description' => "You can't act this turn",
                    'descriptionParts' => [{ 'text' => "You can't act this turn" }],
                    'announcement' => announcement("You can't act this turn."), 'inventoryItemId' => nil,
                    'disabled' => false }], json['battle']['availableActions']
    act(battle, 'flee')
    assert_response :unprocessable_entity

    act(battle, 'skip', 'hit')
    assert_response :ok
    assert_equal ["You can't act this turn.", 'You lose 5 hitpoints due to an attack by the cave troll.'], json['events'].pluck('text').first(2)
    assert_includes json['battle']['availableActions'].pluck('key'), 'flee'
  end

  # --- POST /battles/:id/abandon

  test 'abandoning is fleeing, also when repeated' do
    battle = started_battle
    2.times do
      post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
      assert_response :ok
      assert_equal %w[completed fled], json['battle'].values_at('status', 'endReason')
    end
    assert_not @user.reload.conditions_paused?
  end

  test "abandoning doesn't dodge death" do
    battle = started_battle
    @user.update_columns(hp: 0)
    abandon(battle)
    assert_equal 'lost', json['battle']['endReason']
    assert_not_nil json['battle']['death']
  end

  test 'abandoning works while a condition prevents acting' do
    battle = started_battle
    @user.apply_condition!('test_stun', source: @monster_spawn, battle: battle)
    act(battle, 'flee')
    assert_response :unprocessable_entity
    abandon(battle)
    assert_equal 'fled', json['battle']['endReason']
  end

  def abandon(battle)
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :ok
  end

  def logged_errors(&block)
    errors = []
    Rails.logger.stub(:error, ->(message = nil, &_block) { errors << message }, &block)
    errors
  end

  test 'abandoning works when settling, the round and serializing the battle all fail' do
    battle = started_battle
    @user.apply_condition!('poison', source: @monster_spawn, battle: battle)

    errors = ConditionLocks.stub(:lock!, ->(*) { raise 'broken locks' }) do
      assert_raises(RuntimeError) { @user.settle! }
      logged_errors { 2.times { abandon(battle) } }
    end
    assert_equal({ 'ended' => true, 'battleId' => battle.id }, json)
    assert_equal 'abandoned', battle.reload.end_reason
    assert_not @user.reload.conditions_paused?
    assert_equal ['flee', 'Battle#end!', 'serializing the battle', 'serializing the battle'], (errors.map { |error| error[/: (.*?) failed\./, 1] })
    assert(errors.all? { |error| error.include?("##{battle.id} (user #{@user.id})") && error.include?('RuntimeError: broken locks') })
  end

  test 'a forgotten battle is not in the way of a new one' do
    battle = started_battle
    Timecop.freeze((Battle::TIMEOUT + 1.second).from_now)
    start(MonsterSpawn.create!)
    assert_response :created
    assert_equal 'timed_out', battle.reload.end_reason
    assert_not_equal battle.id, json['battleId']
  end

  test 'a battle whose monster spawn is gone can still be abandoned' do
    battle = started_battle
    battle.update_columns(opponent_id: SecureRandom.uuid)
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :ok
    assert_equal 'abandoned', json['battle']['endReason']
    assert_not @user.reload.conditions_paused?
  end

  # --- POST /actions

  test 'the actions endpoint refuses moves while in battle' do
    battle = started_battle
    post '/api/v1/actions', params: { actionIntent: { actionTypeKey: 'basic_attack', targetType: 'MonsterSpawn', targetId: @monster_spawn.id, battleId: battle.id } },
                            headers: generate_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal 100, @monster_spawn.reload.hp

    get '/api/v1/actions', headers: generate_headers
    assert_empty json['availableActions'].pluck('key') & %w[flee skip]
  end
end
