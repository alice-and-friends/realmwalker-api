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
  test 'Drink health potion' do
    user = users(:jane_doe)
    inventory_item = user.gain_item Item.find_by!(name: 'Health Potion')
    post '/api/v1/actions', params: { action_intent: { action_type_key: 'health_potion', inventory_item_id: inventory_item.id } },
                            headers: generate_headers
    assert_response :ok
  end
end
