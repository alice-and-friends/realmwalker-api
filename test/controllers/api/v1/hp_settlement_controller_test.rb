# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Every API request is a tracked scope (HpSettlement): the current user is settled right after authorization,
# and a monster spawn is settled when the API loads it.
class Api::V1::HpSettlementControllerTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @user = User.first # The API user in tests
    @user.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: nil, hp_regen_progress: 0) # rubocop:disable Rails/SkipsModelValidations
  end

  teardown do
    Timecop.return
  end

  test 'the current user is settled on every request' do
    Timecop.freeze(@t0)
    get '/api/v1/users/me', headers: generate_headers
    assert_equal 200, status
    assert_equal @t0, @user.reload.hp_regen_settled_at, 'the first request starts the regeneration clock'

    Timecop.freeze(@t0 + 2.hours)
    get '/api/v1/users/me', headers: generate_headers
    assert_equal 75, @user.reload.hp
  end

  test 'my user includes settled hp' do
    rate = @user.regeneration_per_hour
    @user.update_columns(hp_regen_settled_at: @t0) # rubocop:disable Rails/SkipsModelValidations
    Timecop.freeze(@t0 + (12.5 / rate).hours)
    get '/api/v1/users/me', headers: generate_headers

    assert_response :ok
    hp = response.parsed_body['hp']
    assert_in_delta 0.5, hp['progress'], 1e-6
    assert_equal({ 'current' => 62, 'max' => 100, 'regenPerHour' => rate, 'nextChangeInSeconds' => nil, 'diesInSeconds' => nil }, hp.except('progress'))
  end

  test 'my user shows when a condition changes next' do
    Timecop.freeze(@t0)
    @user.apply_condition!('bleeding', tick_interval_seconds: 60, duration_seconds: 300)
    Timecop.freeze(@t0 + 70.seconds)
    get '/api/v1/users/me', headers: generate_headers

    assert_response :ok
    assert_equal @user.reload.hp, response.parsed_body['hp']['current']
    assert_equal 0.0, response.parsed_body['hp']['regenPerHour']
    assert_equal 50, response.parsed_body['hp']['nextChangeInSeconds']
    assert response.parsed_body['hp'].key?('diesInSeconds')
  end

  test 'my user includes my conditions' do
    Timecop.freeze(@t0)
    get '/api/v1/users/me', headers: generate_headers
    assert_equal [], response.parsed_body['conditions']

    @user.apply_condition!('bleeding', stacks: 2, duration_seconds: 300)
    Timecop.freeze(@t0 + 70.seconds)
    get '/api/v1/users/me', headers: generate_headers

    assert_response :ok
    expected = { 'key' => 'bleeding', 'name' => 'Bleeding', 'harmful' => true, 'damageType' => 'bleeding', 'stacks' => 2, 'expiresInSeconds' => 230,
                 'nextTickInSeconds' => 50, 'damagePerTick' => 4, 'blocksRegeneration' => true, }
    assert_equal [expected], response.parsed_body['conditions']
  end

  test 'editing my user returns settled hp too' do
    @user.update_columns(hp_regen_settled_at: @t0) # rubocop:disable Rails/SkipsModelValidations
    Timecop.freeze(@t0 + (25 / @user.regeneration_per_hour).hours)
    patch '/api/v1/users/me', headers: generate_headers, params: { user: { display_name: 'Princess Bubblegum' } }

    assert_response :ok
    assert_equal 75, response.parsed_body['hp']['current']
  end

  test 'a monster spawn is settled before its hp is shown' do
    monster_spawn = MonsterSpawn.create!(level: 1)
    monster_spawn.update_columns(hp: 100, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    Timecop.freeze(@t0)
    monster_spawn.apply_condition!('poison', source: @user)

    Timecop.freeze(@t0 + 3.minutes)
    get "/api/v1/monster_spawns/#{monster_spawn.id}", headers: generate_headers
    assert_equal 200, status
    assert_equal monster_spawn.reload.hp, response.parsed_body['hp']
    assert_equal 91, response.parsed_body['hp'], 'three poison ticks were settled'
  end

  test 'the tracked scope ends with the request' do
    get '/api/v1/users/me', headers: generate_headers
    assert_not HpSettlement.tracking?
  end
end
