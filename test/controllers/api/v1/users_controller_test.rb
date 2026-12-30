# frozen_string_literal: true

require 'test_helper'

class Api::V1::UsersControllerTest < ActionDispatch::IntegrationTest
  test 'should get my user' do
    api_user = users(:jane_doe)
    get '/api/v1/users/me', headers: generate_headers
    assert_response :ok
    assert_equal api_user.id, response.parsed_body['id']
    assert_equal api_user.name, response.parsed_body['name']

    # Daily Reward
    assert_not_nil response.parsed_body['dailyReward']
    assert response.parsed_body['dailyReward']['claimable']
    assert_instance_of Integer, response.parsed_body['dailyReward']['streak']
    assert response.parsed_body['dailyReward']['nextRewardAt']
    assert_operator Time.zone.parse(response.parsed_body['dailyReward']['nextRewardAt']), :>, Time.zone.now

    # Preferences & Settings
    assert_equal false, response.parsed_body['preferences']['developer']
  end

  test 'should include my ability scores' do
    get '/api/v1/users/me', headers: generate_headers
    assert_response :ok
    assert_instance_of Array, response.parsed_body['abilityScores']
    assert_equal response.parsed_body['abilityScores'].length, User.abilities.length
  end

  test 'should improve ability' do
    api_user = users(:jane_doe)
    api_user.gains_or_loses_xp User.total_xp_needed_for_level 5
    ability_key = User.abilities.values.first
    initial_value = api_user.ability_score(ability_key)

    post '/api/v1/users/me/improve_ability', headers: generate_headers, params: {
      ability: ability_key,
    }
    assert_response :ok
    ability_data = response.parsed_body.find do |item|
      item['key'] == ability_key
    end
    assert_not_nil ability_data
    assert_equal (initial_value + 1), ability_data['value']
  end

  test 'refuses to improve an ability without a point to spend, and says why' do
    post '/api/v1/users/me/improve_ability', headers: generate_headers, params: { ability: 'STR' }

    assert_response :unprocessable_entity
    assert_match(/exceeds maximum of 0/, response.parsed_body['error'])
    assert_empty users(:jane_doe).reload.ability_score_improvements
  end

  test 'refuses to improve an ability that does not exist' do
    post '/api/v1/users/me/improve_ability', headers: generate_headers, params: { ability: 'XYZ' }

    assert_response :unprocessable_entity
    assert_equal "'XYZ' is not a valid ability", response.parsed_body['error']
  end

  test 'should edit my user' do
    new_name = 'Princess Bubblegum'

    patch '/api/v1/users/me', headers: generate_headers, params: {
      user: {
        display_name: new_name,
      },
    }
    assert_response :ok
    assert_equal new_name, response.parsed_body['name']
  end

  test 'says when I am dead, and respawns me' do
    user = User.first
    get '/api/v1/users/me', headers: generate_headers
    assert_equal [false, nil], response.parsed_body.values_at('dead', 'death')

    user.settle!
    user.update_columns(hp: 3)
    user.apply_condition!('poison')
    Timecop.travel(1.minute) do
      get '/api/v1/users/me', headers: generate_headers
      assert response.parsed_body['dead']
      assert_equal 0, response.parsed_body['hp']['current']
      assert_equal %w[amuletUsed diedAt itemsLost levelAfter levelBefore xpLost], response.parsed_body['death'].keys.sort

      2.times do
        post '/api/v1/users/me/respawn', headers: generate_headers
        assert_response :ok
        assert_equal [user.id, false, nil, []], response.parsed_body.values_at('id', 'dead', 'death', 'conditions')
        assert_equal response.parsed_body['hp']['max'], response.parsed_body['hp']['current']
      end
    end
  end

  def my_battle
    get '/api/v1/users/me', headers: generate_headers
    assert_response :ok
    assert response.parsed_body.key?('battle')
    response.parsed_body['battle']
  end

  # The API logs in as User.first, and ids are random: a new user can be the first
  def me_and_another
    generate_test_user
    User.order(:id).first(2)
  end

  test 'says which battle I am in, until it ends' do
    monster_spawn = MonsterSpawn.create!
    me, other = me_and_another
    Battle.start!(other, MonsterSpawn.create!)
    assert_nil my_battle

    battle = Battle.start!(me, monster_spawn)
    expected = { 'id' => battle.id, 'opponentType' => 'monsterSpawn', 'opponentId' => monster_spawn.id, 'opponentName' => monster_spawn.name,
                 'opponentIcon' => monster_spawn.monster.name.gsub(/[\s_]+/, '-').downcase }
    assert_equal expected, my_battle
    patch '/api/v1/users/me', headers: generate_headers, params: { user: { display_name: 'Bubblegum' } }
    assert_equal expected, response.parsed_body['battle']

    battle.end!(reason: 'fled')
    assert_nil my_battle
  end

  test 'a battle whose opponent cannot be read still has its id, so it can be left' do
    battle = Battle.start!(User.first, MonsterSpawn.create!)
    gone = { opponent_id: SecureRandom.uuid }
    nonsense = { opponent_type: 'Nonsense' }
    [gone, nonsense].each do |broken|
      battle.update_columns(opponent_type: 'RealmLocation', **broken)
      errors = []
      Rails.logger.stub(:error, ->(message = nil, &_block) { errors << message }) do
        assert_equal({ 'id' => battle.id, 'opponentType' => nil, 'opponentId' => nil, 'opponentName' => nil, 'opponentIcon' => nil }, my_battle)
      end
      assert_equal 1, errors.size
      assert_match(/Battle ##{battle.id} /, errors.first)
    end

    Rails.logger.stub(:error, nil) { post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers }
    assert_response :ok
    assert_nil my_battle
  end

  test 'in a battle between players, each sees the other' do
    me, other = me_and_another
    battle = Battle.start!(me, other)
    expected = { 'id' => battle.id, 'opponentType' => 'user', 'opponentId' => other.id, 'opponentName' => other.name, 'opponentIcon' => nil }
    assert_equal expected, my_battle
    battle.end!(reason: 'fled')

    battle = Battle.start!(other, me)
    assert_equal expected.merge('id' => battle.id), my_battle
  end

  test 'the battle I died in is over' do
    user = User.first
    battle = Battle.start!(user, MonsterSpawn.create!)
    user.update_columns(hp: 0)
    battle.end!(reason: 'lost')
    assert_nil my_battle
    assert response.parsed_body['dead']
  end

  test 'refuses to respawn me during a battle' do
    Battle.start!(User.first, MonsterSpawn.create!)
    post '/api/v1/users/me/respawn', headers: generate_headers
    assert_response :conflict
    assert_equal({ 'error' => 'in_battle' }, response.parsed_body)
  end

  test 'should get experience table' do
    test_level = 42

    get '/api/v1/users/experience_table', headers: generate_headers
    assert_response :ok
    assert_equal 0, response.parsed_body[0]
    assert_equal User.total_xp_needed_for_level(test_level), response.parsed_body[test_level - 1]
  end
end
