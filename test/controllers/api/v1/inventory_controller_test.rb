# frozen_string_literal: true

require 'test_helper'

class Api::V1::InventoryControllerTest < ActionDispatch::IntegrationTest
  SET_EQUIPPED_PATH = '/api/v1/inventory/set_equipped'
  test 'should return 404 when trying to equip non-existing item' do
    post SET_EQUIPPED_PATH, params: { item_id: 999, equipped: true }, headers: generate_headers
    assert_equal 404, status
  end

  test 'should equip and unequip item' do
    u = User.first
    WEAPON_1 = u.gain_item Item.find_by(type: 'weapon', two_handed: false)
    WEAPON_2 = u.gain_item Item.find_by(type: 'weapon', two_handed: false)

    # Equip a weapon
    post SET_EQUIPPED_PATH, params: {
      item_id: WEAPON_1.id,
      equipped: true,
    }, headers: generate_headers
    assert_equal 200, status
    assert InventoryItem.find(WEAPON_1.id).equipped?
    assert response.parsed_body['equipped']

    # Attempt to equip a second weapon, get a warning that the current weapon would be replaced
    post SET_EQUIPPED_PATH, params: {
      item_id: WEAPON_2.id,
      equipped: true,
    }, headers: generate_headers
    assert_equal 200, status
    assert_not InventoryItem.find(WEAPON_2.id).equipped?
    assert_not response.parsed_body['equipped']
    assert_equal 1, response.parsed_body['unequipItems'].length

    # Confirm weapon switch
    post SET_EQUIPPED_PATH, params: {
      item_id: WEAPON_2.id,
      equipped: true,
      force: true,
    }, headers: generate_headers
    assert_equal 200, status
    assert_not InventoryItem.find(WEAPON_1.id).equipped?
    assert InventoryItem.find(WEAPON_2.id).equipped?
    assert response.parsed_body['equipped']

    # Unequip
    post SET_EQUIPPED_PATH, params: {
      item_id: WEAPON_2.id,
      equipped: false,
    }, headers: generate_headers
    assert_equal 200, status
    assert_not InventoryItem.find(WEAPON_2.id).equipped?
  end

  test 'sends what inspecting an item needs' do
    weapon = User.first.gain_item Item.find_by(name: 'Shortsword')

    get '/api/v1/inventory', headers: generate_headers

    sent = response.parsed_body['items'].find { |item| item['id'] == weapon.id }
    assert_equal weapon.item.attack, sent['attack']
    assert_equal weapon.item.defense, sent['defense']
    assert_equal 'STR', sent['weaponAbility']
    assert_equal weapon.item.value, sent['value']
  end

  test "does not equip or unequip another player's item" do
    # Requests run as User.first, Jane. A newly made user can sort before the fixtures in a fresh database
    other = users(:john_doe).gain_item Item.find_by(type: 'weapon', two_handed: false)

    post SET_EQUIPPED_PATH, params: { item_id: other.id, equipped: true }, headers: generate_headers
    assert_equal 404, status
    assert_not other.reload.equipped?

    other.update!(is_equipped: true)
    post SET_EQUIPPED_PATH, params: { item_id: other.id, equipped: false }, headers: generate_headers
    assert_equal 404, status
    assert other.reload.equipped?
  end
end
