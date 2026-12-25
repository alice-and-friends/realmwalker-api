# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

class Api::V1::BattlesControllerTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  setup do
    Timecop.freeze(Time.zone.parse('2026-01-01 12:00:00'))
    @user, @other_user = User.order(:id).first(2) # The API user in tests is the first one, so don't create more
    @dungeon = Dungeon.create!
    @dungeon.update_columns(name: 'Cave Troll')
    [@user, @dungeon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  def json
    response.parsed_body
  end

  def start(opponent = @dungeon, type: 'Dungeon')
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
    start(Dungeon.create!)
    assert_response :conflict
    assert_equal({ 'error' => 'already_in_battle', 'battleId' => battle.id }, json)
  end

  test 'says why a battle cannot start' do
    { 'opponent_down' => -> { @dungeon.update_columns(hp: 0) },
      'player_down' => -> { @user.update_columns(hp: 0) },
      'opponent_defeated' => -> { @dungeon.update_columns(status: 'defeated', defeated_at: Time.current) },
      'opponent_expired' => -> { @dungeon.update_columns(status: 'expired') } }.each do |reason, arrange|
      [@user, @dungeon].each { |entity| entity.update_columns(hp: 100) }
      arrange.call
      start
      assert_response :unprocessable_entity
      assert_equal({ 'error' => 'cannot_start', 'reason' => reason }, json)
    end
    assert_equal 0, Battle.count
  end

  test 'only against an existing dungeon' do
    start(@other_user, type: 'User')
    assert_response :unprocessable_entity
    start(@other_user)
    assert_response :not_found
  end

  # --- GET /battles/:id

  test 'shows the battle' do
    battle = started_battle
    potion = @user.gain_item(Item.find_by!(name: 'Health Potion'))
    @dungeon.apply_condition!('poison', source: @user, battle: battle, stacks: 2)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_response :ok

    shown = json['battle']
    assert_equal %w[availableActions endReason id log opponent player status turn winner], shown.keys.sort
    assert_equal [battle.id, 'ongoing', nil, 1, nil, []], shown.values_at('id', 'status', 'endReason', 'turn', 'winner', 'log')
    assert_equal({ 'id' => @user.id, 'name' => @user.name, 'level' => @user.level, 'hp' => 100, 'maxHp' => 100, 'conditions' => [] }, shown['player'])
    assert_equal({ 'id' => @dungeon.id, 'name' => 'Cave Troll', 'level' => @dungeon.level, 'hp' => 100, 'maxHp' => 100,
                   'conditions' => [{ 'key' => 'poison', 'name' => 'Poisoned', 'harmful' => true, 'stacks' => 2, 'expiresInSeconds' => nil,
                                     'blocksRegeneration' => false, 'turnsLeft' => 10 }],
                   'icon' => @dungeon.monster.name.downcase.tr(' ', '-') }, shown['opponent'])
    assert_equal %w[basic_attack venom_strike blood_maledict health_potion cleanse flee], shown['availableActions'].pluck('key')
    assert_equal({ 'key' => 'health_potion', 'name' => 'Drink Health Potion', 'description' => 'Restores a moderate amount of health.',
                   'inventoryItemId' => potion.id, 'disabled' => false }, shown['availableActions'].fourth)
  end

  test 'both sides are settled before they are shown' do
    battle = started_battle
    @dungeon.apply_condition!('poison', source: @user) # From outside the battle: real time
    Timecop.freeze(Time.current + 2.minutes)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_equal 94, json['battle']['opponent']['hp']
  end

  test "someone else's battle is not found" do
    battle = Battle.start!(@other_user, @dungeon)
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

    assert_equal [{ 'text' => 'You strike the cave troll for 5.', 'player' => { 'hp' => 100, 'conditions' => [] },
                    'opponent' => { 'hp' => 95, 'conditions' => [] } },
                  { 'text' => 'The cave troll strikes you for 5.', 'player' => { 'hp' => 95, 'conditions' => [] },
                    'opponent' => { 'hp' => 95, 'conditions' => [] } }], json['events']
    assert_equal [2, 95, 95], [json['battle']['turn'], json['battle']['player']['hp'], json['battle']['opponent']['hp']]
    assert_equal [{ 'turn' => 1, 'lines' => ['You strike the cave troll for 5.', 'The cave troll strikes you for 5.'] }], json['battle']['log']
  end

  test 'sending a played turn again returns the same events, also for the move that ended the battle' do
    battle = started_battle
    act(battle, 'venom_strike', 'hit', 'hit')
    first = json
    act(battle, 'venom_strike')
    assert_response :ok
    assert_equal first, json

    @dungeon.update_columns(hp: 1)
    act(battle, 'basic_attack', 'hit', turn: 2)
    last = json
    assert_equal %w[completed won player], last['battle'].values_at('status', 'endReason', 'winner')
    assert_empty last['battle']['availableActions']
    act(battle, 'basic_attack', turn: 2)
    assert_response :ok
    assert_equal last, json
  end

  test 'a lost battle names the opponent as the winner' do
    battle = started_battle
    @user.update_columns(hp: 1)
    act(battle, 'basic_attack', 'miss', 'hit')
    assert_equal %w[completed lost opponent], json['battle'].values_at('status', 'endReason', 'winner')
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
    [['no_such_move', 1], ['health_potion', 1], ['skip', 1], [nil, 1], ['basic_attack', nil], ['basic_attack', 'x']].each do |key, turn|
      act(battle, key, 'hit', 'hit', turn: turn)
      assert_response :unprocessable_entity, key.inspect
      assert_equal 'invalid_move', json['error']
    end
    assert_equal 1, battle.next_turn
  end

  test 'while the player cannot act, skip is the only action' do
    battle = started_battle
    @user.apply_condition!('test_stun', source: @dungeon, battle: battle)
    get "/api/v1/battles/#{battle.id}", headers: generate_headers
    assert_equal [{ 'key' => 'skip', 'name' => 'Continue', 'description' => "You can't act this turn", 'inventoryItemId' => nil,
                    'disabled' => false }], json['battle']['availableActions']
    act(battle, 'flee')
    assert_response :unprocessable_entity

    act(battle, 'skip', 'hit')
    assert_response :ok
    assert_equal ["You can't act this turn.", 'The cave troll strikes you for 5.'], json['events'].pluck('text').first(2)
    assert_includes json['battle']['availableActions'].pluck('key'), 'flee'
  end

  # --- POST /battles/:id/abandon

  test 'abandons a battle, also when repeated' do
    battle = started_battle
    2.times do
      post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
      assert_response :ok
      assert_equal %w[abandoned abandoned], json['battle'].values_at('status', 'endReason')
    end
    assert_not @user.reload.conditions_paused?
  end

  # --- POST /actions

  test 'the actions endpoint refuses moves while in battle' do
    battle = started_battle
    post '/api/v1/actions', params: { actionIntent: { actionTypeKey: 'basic_attack', targetType: 'Dungeon', targetId: @dungeon.id, battleId: battle.id } },
                            headers: generate_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal 100, @dungeon.reload.hp

    get '/api/v1/actions', headers: generate_headers
    assert_empty json['availableActions'].pluck('key') & %w[flee skip]
  end
end
