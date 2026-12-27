# frozen_string_literal: true

require 'test_helper'

class Api::V1::TradeOffersControllerTest < ActionDispatch::IntegrationTest
  test 'should sell leather armor to armorer' do
    user = User.first
    user.gain_item Item.find_by(name: 'Leather Armor')
    npc = Npc.find_by(role: 'shopkeeper', shop_type: 'armorer')
    trade_offer = npc.trade_offers.joins(:item).find_by('items.name': 'Leather Armor')
    post "/api/v1/npcs/#{npc.id}/trade_offers/#{trade_offer.id}/sell", params: {}, headers: generate_headers
    assert_equal 200, status
  end

  test 'selling a spare copy keeps the equipped one' do
    user = User.first
    npc = Npc.find_by(role: 'shopkeeper', shop_type: 'armorer')
    trade_offer = npc.trade_offers.joins(:item).find_by('items.name': 'Leather Armor')
    user.inventory_items.where(item: trade_offer.item).destroy_all
    worn = user.inventory.inventory_items.create!(item: trade_offer.item)
    worn.update!(is_equipped: true) # A new row starts unequipped
    spare = user.inventory.inventory_items.create!(item: trade_offer.item)

    post "/api/v1/npcs/#{npc.id}/trade_offers/#{trade_offer.id}/sell", params: {}, headers: generate_headers

    assert_equal 200, status
    assert InventoryItem.exists?(worn.id), 'the equipped copy was sold'
    assert_not InventoryItem.exists?(spare.id)
  end
end
