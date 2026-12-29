# frozen_string_literal: true

require 'test_helper'

# These columns are JSON columns that hold a string of YAML or JSON. Rows that are already in a database must stay
# readable, and new ones must look the same, whatever the version of Rails.
class SerializedColumnsTest < ActiveSupport::TestCase
  STORED_ITEMS = "---\n- :item_id: 101\n  :name: Shortsword\n"
  STORED_PREFERENCES = "---\nsound: true\nmusic: false\nitem_frames: Rarity\n"
  STORED_AUTH0_USER_DATA = '{"sub":"test|1","given_name":"Jane","family_name":"Doe","email":"jane@example.com"}'

  test 'reads the orders of a stored inventory transaction' do
    transaction = InventoryTransaction.create!(description: 'Test')
    store(transaction, 'create_items', STORED_ITEMS)

    assert_equal [{ item_id: 101, name: 'Shortsword' }], transaction.reload.create_items
    assert_equal [], transaction.add_gold
  end

  test 'a new inventory transaction starts without orders, in its own lists' do
    InventoryTransaction.new.create_items << { item_id: 101 }

    assert_equal [], InventoryTransaction.new.create_items
  end

  test 'stores the orders of an inventory transaction as YAML' do
    transaction = InventoryTransaction.create!(description: 'Test', create_items: [{ item_id: 101, name: 'Shortsword' }])

    assert_equal STORED_ITEMS, stored(transaction, 'create_items')
  end

  test 'reads the stored preferences of a player' do
    user = generate_test_user
    store(user, 'preferences', STORED_PREFERENCES)

    preferences = User.find(user.id).preferences
    assert_equal true, preferences['sound']
    assert_equal 'Rarity', preferences['item_frames']
  end

  test 'stores the preferences of a player as YAML' do
    user = generate_test_user
    user.update!(preferences: { 'sound' => true, 'music' => false, 'item_frames' => 'Rarity' })

    assert_equal STORED_PREFERENCES, stored(user, 'preferences')
  end

  test 'reads and stores the Auth0 data of a player as JSON' do
    user = generate_test_user
    store(user, 'auth0_user_data', STORED_AUTH0_USER_DATA)

    data = User.find(user.id).auth0_user_data
    assert_instance_of Auth0UserData, data
    assert_equal 'Jane', data.given_name

    user.update!(auth0_user_data: Auth0UserData.new(sub: 'test|1', given_name: 'Jane', family_name: 'Doe', email: 'jane@example.com'))
    assert_equal JSON.parse(STORED_AUTH0_USER_DATA), JSON.parse(stored(user, 'auth0_user_data'))
  end

  private

  # Past the model: the column holds one JSON string
  def store(record, column, text)
    record.class.where(id: record.id).update_all(["#{column} = ?::json", text.to_json])
  end

  def stored(record, column)
    JSON.parse(record.class.connection.select_value(record.class.where(id: record.id).select("#{column}::text").to_sql))
  end
end
