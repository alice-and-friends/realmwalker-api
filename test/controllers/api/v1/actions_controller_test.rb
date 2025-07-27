# frozen_string_literal: true

require 'test_helper'

class Api::V1::ActionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @api_user = users(:jane_doe)
  end

  test 'should get action list' do
    get api_v1_actions_url, headers: generate_headers

    assert_equal 200, status
    json = response.parsed_body
    assert_instance_of Array, json
    assert json.length.positive?
  end

  test 'should use health potion' do
    action_params = {
      player_action: {
        action_id: 'use_health_potion',
        target_id: @api_user.id,
      },
    }
    post submit_action_api_v1_actions_url(action_params), headers: generate_headers

    assert_equal 200, status
    json = response.parsed_body
  end

  test 'should show battle' do
    @battle = Battle.create!(player: @player, opponent: @dungeon)
    get api_v1_battle_url(@battle), headers: generate_headers
    assert_response :success
    json = response.parsed_body

    # General
    assert_equal @battle.id, json['id']
    assert_equal Battle.statuses[:ongoing], json['status']

    # Participants
    assert json.key?('player'), 'Expected battle JSON to include player'
    assert_equal @player.name, json['player']['name']
    assert json.key?('opponent'), 'Expected battle JSON to include opponent'
    assert_equal @dungeon.name, json['opponent']['name']

    # State
    assert json.key?('yourTurn')
    assert json.key?('nextStep')

    # Turn history
    assert_instance_of Array, json['turns']
  end

  test 'returns 423 if lock timeout error is raised' do
    @battle = Battle.create!(player: @player, opponent: @dungeon)
    original = Battle.instance_method(:next_actor)

    Battle.define_method(:next_actor) do |*args, &block|
      raise ActiveRecord::StatementInvalid, 'PG::LockNotAvailable: lock timeout'
    end

    get api_v1_battle_path(@battle.id), headers: generate_headers

    assert_response :locked
    assert_includes @response.body, 'locked'
  ensure
    Battle.define_method(:next_actor, original)
  end
end
