# frozen_string_literal: true

require 'test_helper'

class Api::V1::ActionControllerTest < ActionDispatch::IntegrationTest
  test 'Should get list of available actions' do
    get '/api/v1/actions', params: { action_intent: { action_type_key: nil } },
                           headers: generate_headers
    assert_response :ok
    assert_instance_of Array, response.parsed_body['availableActions']
  end
  test 'Should handle incorrect action_type_key' do
    post '/api/v1/actions', params: { action_intent: { action_type_key: nil } },
                            headers: generate_headers
    assert_response :bad_request
    post '/api/v1/actions', params: { action_intent: { action_type_key: 'some nonsense' } },
                            headers: generate_headers
    assert_response :not_found
  end
  test 'Drink a potion' do
    user = users(:jane_doe)
    inventory_item = give_test_potion(user)
    post '/api/v1/actions', params: { action_intent: { action_type_key: 'test_potion', inventory_item_id: inventory_item.id } },
                            headers: generate_headers
    assert_response :ok
  end

  # --- Only on yourself, outside battle

  setup do
    @user = User.first # The API user in tests
    @user.update_columns(hp: 100, max_hp: 100)
  end

  def act(key, **intent)
    post '/api/v1/actions', params: { actionIntent: { actionTypeKey: key, **intent } }, headers: generate_headers, as: :json
    response.parsed_body
  end

  def attacks
    ActionTypes.all.select(&:hostile?)
  end

  test 'every attack is refused outside battle, on a monster spawn and on a player' do
    monster_spawn = MonsterSpawn.create!
    other = User.where.not(id: @user.id).first!
    [monster_spawn, other].each { |target| target.update_columns(hp: 100, max_hp: 100) }
    assert_includes attacks.map(&:key), 'test_venom'

    assert_no_difference(-> { Action.count }) do
      attacks.product([['MonsterSpawn', monster_spawn], ['User', other]]).each do |attack, (type, target)|
        answer = act(attack.key, targetType: type, targetId: target.id)
        assert_response :unprocessable_entity
        assert_equal({ 'success' => false, 'error' => 'not_in_battle', 'message' => "#{attack.name} is only possible in battle." }, answer)
        assert_equal 100, target.reload[:hp]
        assert_empty target.conditions.reload
      end
    end
    assert_equal 100, @user.reload[:hp]
  end

  test 'attacks are refused in battle too: those are played as turns' do
    monster_spawn = MonsterSpawn.create!.tap { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    Battle.start!(@user, monster_spawn)
    attacks.each do |attack|
      assert_equal({ 'success' => false, 'error' => 'You are in a battle.' }, act(attack.key, targetType: 'MonsterSpawn', targetId: monster_spawn.id))
      assert_response :unprocessable_entity
    end
    assert_equal 100, monster_spawn.reload[:hp]
  end

  test 'what a player does to themselves still works' do
    equip_shortsword(@user) # It has test_cleanse
    @user.apply_condition!('poison')
    act('test_cleanse')
    assert_response :ok
    assert_empty @user.conditions.reload

    @user.update_columns(hp: 50)
    potion = give_test_potion(@user)
    act('test_potion', inventoryItemId: potion.id)
    assert_response :ok
    assert_operator @user.reload[:hp], :>=, 75
  end

  test 'attacks are not offered outside battle, and what the player has no item for neither' do
    equip_shortsword(@user)
    get '/api/v1/actions', headers: generate_headers
    assert_equal %w[test_cleanse], response.parsed_body['availableActions'].pluck('key')

    give_test_potion(@user)
    get '/api/v1/actions', headers: generate_headers
    assert_equal %w[test_cleanse test_potion], response.parsed_body['availableActions'].pluck('key').sort
  end
end
