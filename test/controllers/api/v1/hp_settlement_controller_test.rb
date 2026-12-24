# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Every API request is a tracked scope (HpSettlement): the current user is settled right after authorization,
# and a dungeon is settled when the API loads it.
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

  test 'a dungeon is settled before its hp is shown' do
    dungeon = Dungeon.create!(level: 1)
    dungeon.update_columns(hp: 100, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    Timecop.freeze(@t0)
    dungeon.apply_condition!('poison', source: @user)

    Timecop.freeze(@t0 + 3.minutes)
    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_equal 200, status
    assert_equal dungeon.reload.hp, response.parsed_body['hp']
    assert_equal 91, response.parsed_body['hp'], 'three poison ticks were settled'
  end

  test 'the tracked scope ends with the request' do
    get '/api/v1/users/me', headers: generate_headers
    assert_not HpSettlement.tracking?
  end
end
