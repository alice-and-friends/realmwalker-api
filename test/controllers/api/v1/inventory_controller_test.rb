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
    WEAPON_1 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: false)
    WEAPON_2 = u.gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: false)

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
    other = users(:john_doe).gain_item Item.find_by(type: Item::WEAPON_TYPES, two_handed: false)

    post SET_EQUIPPED_PATH, params: { item_id: other.id, equipped: true }, headers: generate_headers
    assert_equal 404, status
    assert_not other.reload.equipped?

    other.update!(is_equipped: true)
    post SET_EQUIPPED_PATH, params: { item_id: other.id, equipped: false }, headers: generate_headers
    assert_equal 404, status
    assert other.reload.equipped?
  end

  def stack_of(amount, user = User.first)
    emerald = Item.find_by!(name: 'Small Emerald')
    user.inventory_items.where(item: emerald).destroy_all
    amount.times { user.gain_item emerald }
    user.inventory_items.find_by!(item: emerald)
  end

  def quantities(row)
    InventoryItem.where(inventory_id: row.inventory_id, item_id: row.item_id).order(:id).pluck(:quantity)
  end

  test 'splits a stack in two' do
    stack = stack_of(5)

    post '/api/v1/inventory/split', params: { item_id: stack.id, amount: 2 }, headers: generate_headers

    assert_equal 200, status
    assert_equal [3, 2], quantities(stack)
    sent = response.parsed_body['items'].select { |item| item['name'] == 'Small Emerald' }
    assert_equal [3, 2], sent.pluck('quantity')
    assert_equal [true, true], sent.pluck('stackable')
  end

  test 'splits off at least one and leaves at least one' do
    stack = stack_of(3)

    [0, 3, -1, 'two'].each do |amount|
      post '/api/v1/inventory/split', params: { item_id: stack.id, amount: amount }, headers: generate_headers
      assert_equal 422, status, "split off #{amount}"
    end
    assert_equal [3], quantities(stack)
  end

  test 'combines two stacks of the same thing' do
    stack = stack_of(5)
    post '/api/v1/inventory/split', params: { item_id: stack.id, amount: 2 }, headers: generate_headers
    other = InventoryItem.where(inventory_id: stack.inventory_id, item_id: stack.item_id).order(:id).last

    post '/api/v1/inventory/combine', params: { item_id: stack.id, with_id: other.id }, headers: generate_headers

    assert_equal 200, status
    assert_equal [5], quantities(stack)
    assert_not InventoryItem.exists?(other.id)
  end

  test 'combines only different stacks of one item' do
    stack = stack_of(2)
    sword = User.first.gain_item Item.find_by(name: 'Shortsword')

    [stack.id, sword.id].each do |with_id|
      post '/api/v1/inventory/combine', params: { item_id: stack.id, with_id: with_id }, headers: generate_headers
      assert_equal 422, status
    end
    assert_equal [2], quantities(stack)
  end

  test "does not split or combine another player's stack" do
    theirs = stack_of(3, users(:john_doe))
    mine = stack_of(2)

    post '/api/v1/inventory/split', params: { item_id: theirs.id, amount: 1 }, headers: generate_headers
    assert_equal 404, status
    post '/api/v1/inventory/combine', params: { item_id: mine.id, with_id: theirs.id }, headers: generate_headers
    assert_equal 404, status
    assert_equal [3], quantities(theirs)
    assert_equal [2], quantities(mine)
  end
end
