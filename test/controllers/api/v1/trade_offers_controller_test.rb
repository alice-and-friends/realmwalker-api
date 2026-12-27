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

  def emerald_trade(amount)
    emerald = Item.find_by!(name: 'Small Emerald')
    offer = TradeOffer.where(item: emerald).where.not(buy_offer: nil).first
    npc = Npc.where(role: 'shopkeeper').find { |shop| shop.trade_offers.include?(offer) }
    user = User.first
    user.inventory_items.where(item: emerald).destroy_all
    amount.times { user.gain_item emerald }
    [user, offer, user.inventory_items.find_by!(item: emerald), "/api/v1/npcs/#{npc.id}/trade_offers/#{offer.id}/sell"]
  end

  test 'sells one from a stack unless told how many' do
    user, offer, stack, path = emerald_trade(5)
    gold = user.gold

    post path, params: {}, headers: generate_headers

    assert_equal 200, status
    assert_equal 4, stack.reload.quantity
    assert_equal gold + offer.buy_offer, user.inventory.reload.gold
  end

  test 'sells several from the chosen stack at once' do
    user, offer, stack, path = emerald_trade(5)
    gold = user.gold

    post path, params: { quantity: 2, inventory_item_id: stack.id }, headers: generate_headers

    assert_equal 200, status
    assert_equal 3, stack.reload.quantity
    assert_equal gold + (2 * offer.buy_offer), user.inventory.reload.gold
  end

  test 'sells no more than the stack holds, and nothing for a bad number' do
    user, _offer, stack, path = emerald_trade(2)
    gold = user.gold

    [3, 0, -1, 'x'].each do |quantity|
      post path, params: { quantity: quantity, inventory_item_id: stack.id }, headers: generate_headers
      assert_equal 422, status, "sold #{quantity}"
    end
    assert_equal 2, stack.reload.quantity
    assert_equal gold, user.inventory.reload.gold
  end
end
