# frozen_string_literal: true

require 'test_helper'

class Api::V1::DungeonsControllerTest < ActionDispatch::IntegrationTest
  setup do
    diversify_dungeons
  end
  test 'should get active dungeon' do
    d = Dungeon.active.first
    get "/api/v1/dungeons/#{d.id}", headers: generate_headers
    assert_equal 200, status
    assert_equal d.id, response.parsed_body['id']
  end
  test 'should get hp' do
    d = Dungeon.active.first
    get "/api/v1/dungeons/#{d.id}", headers: generate_headers
    assert_equal d.hp, response.parsed_body['hp']
  end
  test 'should get defeated dungeon' do
    dungeon = Dungeon.defeated.first
    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers

    # Test that we can see the dungeon has been defeated by someone(s)
    assert_equal 200, status
    assert_equal dungeon.id, response.parsed_body['id']

    # NOTE: defeatedBy can be empty if the user that defeated the dungeon has been deleted, however this should not be the case in this test.
    # assert_not_empty response.parsed_body['defeatedBy']

    # Test the information we get about the user
    # disclosed_user_info = response.parsed_body['defeatedBy'].first
    # assert_equal user.name, disclosed_user_info['name']
    # assert_safe_user_object disclosed_user_info
  end
  test 'should get distance to dungeon' do
    dungeon = Dungeon.first
    test_user_location = generate_test_user_location
    distance_expected = test_user_location.distance(dungeon.coordinates)
    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_equal distance_expected, response.parsed_body['distanceFromUser']
  end
  test 'should not be allowed to search active dungeon' do
    dungeon = Dungeon.create!(level: 1)
    post "/api/v1/dungeons/#{dungeon.id}/search", params: {}, headers: generate_headers
    assert_includes 400..499, status # Should indicate a client error
    assert_nil response.parsed_body['loot']
    assert response.parsed_body['error']
    assert_not_nil response.parsed_body['message']
  end
  test 'should search defeated dungeon' do
    dungeon = Dungeon.create!(level: 1)
    dungeon.defeated!
    post "/api/v1/dungeons/#{dungeon.id}/search", params: {}, headers: generate_headers
    assert_equal 200, status
    assert_not_nil response.parsed_body['loot']
  end
  test 'finds have everything the client shows of an item, and are in the inventory' do
    lost = Item.find_by!(name: 'Amulet of Loss') # By a player who died here
    dungeon = Dungeon.create!(level: 1)
    dungeon.monster.lootable_items = []
    InventoryItem.create!(item: lost, inventory: dungeon.inventory)
    dungeon.defeated!
    owned = -> { User.first.inventory_items.where(item: lost).count }
    assert_difference(owned, 1) { post "/api/v1/dungeons/#{dungeon.id}/search", headers: generate_headers }
    loot = response.parsed_body['loot']
    assert_equal %w[empty gold items], loot.keys.sort
    assert_equal false, loot['empty']
    item = loot['items'].sole
    assert_equal [lost.id, 'amulet', lost.name, lost.icon, lost.rarity, lost.bonuses, true, false],
                 item.values_at('id', 'type', 'name', 'icon', 'rarity', 'bonuses', 'equipable', 'twoHanded')
  end
  test 'says until when a battle site can be searched' do
    dungeon = Dungeon.create!(level: 1)
    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_not response.parsed_body.key?('goneAt')

    dungeon.defeated!
    shown = lambda do
      get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
      Time.zone.parse(response.parsed_body['goneAt'])
    end
    assert_in_delta dungeon.defeated_at + 2.days + 10.minutes, shown.call, 1

    # Once the job that removes it has been planned, its time counts
    Timecop.travel(dungeon.defeated_at + 2.days + 90.seconds) do
      capture_io { DungeonExpirationScheduler.new.perform }
      assert_in_delta dungeon.reload.expires_at, shown.call, 1
      assert_in_delta 10.minutes.from_now, shown.call, 5
    end
  end
  test 'should not allow multiple searches of the same dungeon by the same user' do
    dungeon = Dungeon.create!(level: 1)
    dungeon.defeated!

    # First search should succeed
    post "/api/v1/dungeons/#{dungeon.id}/search", headers: generate_headers
    assert_response :success

    # Second search should fail
    post "/api/v1/dungeons/#{dungeon.id}/search", headers: generate_headers
    assert_response :forbidden
    assert_not_empty response.parsed_body['message']
  end
  test 'should indicate whether defeated dungeon is already searched or searchable' do
    dungeon = Dungeon.create!(level: 1)

    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_equal false, response.parsed_body['searchable']
    assert_equal false, response.parsed_body['alreadySearched']

    dungeon.defeated!

    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_equal true, response.parsed_body['searchable']
    assert_equal false, response.parsed_body['alreadySearched']

    _ = dungeon.handle_search_by users(:jane_doe)

    get "/api/v1/dungeons/#{dungeon.id}", headers: generate_headers
    assert_equal false, response.parsed_body['searchable']
    assert_equal true, response.parsed_body['alreadySearched']
  end
end
