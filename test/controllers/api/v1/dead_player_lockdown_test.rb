# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Every write route is in exactly one of these lists. A new one fails the first test until you have decided:
# locked while dead (the default, nothing to do in the controller) or open (allow_while_dead in the controller).
class Api::V1::DeadPlayerLockdownTest < ActionDispatch::IntegrationTest
  LOCKED = %w[
    actions#create
    base#create
    battles#create
    daily_rewards#claim
    monster_spawns#search
    inventory#set_equipped
    inventory#split
    inventory#combine
    inventory_items#update
    ley_lines#capture
    renewables#collect_all
    runestones#add_to_journal
    trade_offers#buy
    trade_offers#sell
    users#improve_ability
  ].freeze

  OPEN = {
    'users#respawn' => 'the way back',
    'users#update' => 'display name, not gameplay',
    'users#update_preference' => 'settings, not gameplay',
    'battles#take_action' => 'the battle is over, but sending the losing move again must return the stored result',
    'battles#abandon' => 'the battle is over, so it only returns it',
  }.freeze

  # HP set to 0 by hand: dead, but no death was recorded
  PLAYER_DEAD = { 'error' => 'player_dead', 'death' => nil }.freeze

  WriteRoute = Struct.new(:verb, :path, :name, :controller, keyword_init: true)

  setup do
    @user = User.first # The API user in tests
    @user.settle!
  end

  # Framework routes (/rails/...) are left out. A route without a verb accepts all of them, so it counts as a write.
  def write_routes
    Rails.application.routes.routes.reject { |route| route.internal || route.path.spec.to_s.start_with?('/rails/') }.flat_map do |route|
      next [] if route.defaults[:controller].nil? # A mounted app (Sidekiq's web UI)

      verbs = route.verb.presence&.split('|') || ['POST']
      (verbs - %w[GET HEAD]).map do |verb|
        WriteRoute.new(
          verb: verb,
          path: route.path.spec.to_s.sub('(.:format)', '').gsub(/:\w+/, SecureRandom.uuid),
          name: "#{route.defaults[:controller].delete_prefix('api/v1/')}##{route.defaults[:action]}",
          controller: "#{route.defaults[:controller]}_controller".camelize.constantize,
        )
      end
    end
  end

  def request_route(route)
    process(route.verb.downcase.to_sym, route.path, headers: generate_headers)
  end

  def die!
    @user.update_columns(hp: 0)
  end

  test 'every write route is known to be locked or open while dead' do
    assert_equal (LOCKED + OPEN.keys).sort, write_routes.map(&:name).uniq.sort,
                 'Add new write routes to LOCKED or OPEN, and to allow_while_dead in the controller if open'
    assert_empty LOCKED & OPEN.keys
  end

  test 'the controllers open exactly the actions listed here' do
    opened = write_routes.map(&:controller).uniq.flat_map do |controller|
      assert_operator controller, :<, Api::V1::ApiController, 'only ApiController has the lockdown'
      controller.actions_allowed_while_dead.map { |action| "#{controller.controller_path.delete_prefix('api/v1/')}##{action}" }
    end
    assert_equal OPEN.keys.sort, opened.sort
  end

  # The ids don't exist, so this also shows that the refusal comes before anything is looked up
  test 'every locked route refuses a dead player' do
    die!
    write_routes.select { |route| route.name.in?(LOCKED) }.each do |route|
      request_route(route)
      assert_response :conflict, "#{route.verb} #{route.name}"
      assert_equal PLAYER_DEAD, response.parsed_body, "#{route.verb} #{route.name}"
    end
  end

  test 'no write route says player_dead to someone alive' do
    write_routes.each do |route|
      request_route(route)
    rescue StandardError
      next # Some endpoints raise without parameters or for an unknown id. They got past the lockdown.
    else
      assert_not_includes response.body, 'player_dead', "#{route.verb} #{route.name}"
    end
  end

  test 'a dead player can neither trade, collect, search nor equip, and can again after respawning' do
    npc = Npc.find_by!(role: 'shopkeeper', shop_type: 'armorer')
    offer = npc.trade_offers.joins(:item).find_by!('items.name': 'Leather Armor')
    renewable = generate_test_renewable
    renewable.inventory_items.create!(item: Item.find_by!(name: 'Shortsword')) if renewable.inventory_items.empty?
    monster_spawn = MonsterSpawn.create!
    monster_spawn.defeated!
    equipped = @user.gain_item(Item.find_by!(name: 'Shortsword'))
    equipped.update!(is_equipped: true)
    emerald = Item.find_by!(name: 'Small Emerald')
    stack, other = Array.new(2) { @user.inventory.inventory_items.create!(item: emerald, quantity: 3) }
    writes = {
      sell: ["/api/v1/npcs/#{npc.id}/trade_offers/#{offer.id}/sell", {}],
      collect: ["/api/v1/renewables/#{renewable.id}/collect_all", {}],
      search: ["/api/v1/monster_spawns/#{monster_spawn.id}/search", {}],
      unequip: ['/api/v1/inventory/set_equipped', { item_id: equipped.id, equipped: false }],
      split: ['/api/v1/inventory/split', { item_id: stack.id, amount: 1 }],
      combine: ['/api/v1/inventory/combine', { item_id: stack.id, with_id: other.id }],
    }
    @user.gain_item(offer.item)
    state = lambda do
      [@user.inventory.reload.gold, @user.inventory_items.reload.pluck(:id).sort, renewable.inventory_items.reload.count,
       MonsterSpawnSearch.where(user: @user).count, equipped.reload.is_equipped,]
    end

    die!
    before = state.call
    writes.each do |name, (path, params)|
      post path, params: params, headers: generate_headers
      assert_response :conflict, name.to_s
      assert_equal PLAYER_DEAD, response.parsed_body
    end
    assert_equal before, state.call

    post '/api/v1/users/me/respawn', headers: generate_headers
    assert_response :ok
    writes.each do |name, (path, params)|
      post path, params: params, headers: generate_headers
      assert_response :ok, name.to_s
    end
    assert_not_equal before, state.call
  end

  test 'a dead player can read, and change their name and settings' do
    die!
    %w[users/me inventory actions home daily_rewards].each do |path|
      get "/api/v1/#{path}", headers: generate_headers
      assert_response :ok, path
    end
    patch '/api/v1/users/me', params: { user: { display_name: 'Ghost' } }, headers: generate_headers
    assert_response :ok
    patch '/api/v1/users/me/preferences', params: { preferences: { sound: false } }, headers: generate_headers
    assert_response :ok
    assert @user.reload.dead?
  end

  test 'a player at 0 HP in an ongoing battle is not dead yet and can finish it' do
    battle = Battle.start!(@user, MonsterSpawn.create!)
    die!
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :ok
    assert_equal 'lost', response.parsed_body['battle']['endReason']

    post '/api/v1/daily_rewards/claim', headers: generate_headers
    assert_response :conflict
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :ok, 'the lost battle can still be fetched this way'
  end
end

# Alice's scenario (2026-12-25): you leave a battle at 1 HP while poisoned, and the poison kills you while the client still
# offers the loot. The first poison tick after the battle (3 damage) comes due 60 seconds later.
class Api::V1::DeathAfterBattleTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  LETHAL_AFTER = 60.seconds

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @user = User.first # The API user in tests
    @user.settle!
    @user.gains_or_loses_xp(700)
    give_spare_shortsword(@user)

    npc = Npc.find_by!(role: 'shopkeeper', shop_type: 'armorer')
    offer = npc.trade_offers.joins(:item).find_by!('items.name': 'Leather Armor')
    @user.gain_item(offer.item)
    @renewable = generate_test_renewable
    @renewable.inventory_items.create!(item: Item.find_by!(name: 'Shortsword'))
    @searchable = MonsterSpawn.create!
    @searchable.defeated!
    @writes = {
      'collect' => "/api/v1/renewables/#{@renewable.id}/collect_all",
      'search' => "/api/v1/monster_spawns/#{@searchable.id}/search",
      'trade' => "/api/v1/npcs/#{npc.id}/trade_offers/#{offer.id}/sell",
    }

    monster_spawn = MonsterSpawn.create!
    battle = Battle.start!(@user, monster_spawn)
    @user.apply_condition!('poison', source: monster_spawn, battle: battle)
    @user.update_columns(hp: 1)
    post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
    assert_response :ok
    assert_equal 'fled', response.parsed_body['battle']['endReason']
    assert_nil response.parsed_body['battle']['death']
  end

  teardown do
    Timecop.return
  end

  def world
    [@user.inventory.reload.gold, @renewable.inventory_items.reload.count, MonsterSpawnSearch.where(user: @user).count]
  end

  %w[collect search trade].each do |name|
    test "#{name} is refused once the poison has killed the player, and says what the death cost" do
      before = world
      xp = @user.reload.xp
      Timecop.freeze(@t0 + LETHAL_AFTER)
      post @writes.fetch(name), headers: generate_headers

      assert_response :conflict
      assert_equal 'player_dead', response.parsed_body['error']
      death = response.parsed_body['death']
      assert_operator death['xpLost'], :>, 0
      assert_includes death['itemsLost'], { 'name' => 'Shortsword', 'quantity' => 1, 'text' => 'a Shortsword' }
      assert_equal xp - death['xpLost'], @user.reload.xp
      assert_equal before, world, 'nothing collected, searched or sold'
      assert_empty @user.inventory_items.reload.where(is_equipped: false)
      get '/api/v1/users/me', headers: generate_headers
      assert_equal death, response.parsed_body['death'], 'the same death as in my user'
    end

    test "#{name} still works just before the poison kills" do
      before = world
      Timecop.freeze(@t0 + LETHAL_AFTER - 1.second)
      post @writes.fetch(name), headers: generate_headers

      assert_response :ok
      assert_not_equal before, world
      assert_equal [1, 0], [@user.reload.hp, Action.deaths_of(@user).count]
    end
  end

  test 'trying everything while dead costs one death, and respawning unlocks it' do
    Timecop.freeze(@t0 + LETHAL_AFTER)
    post @writes['collect'], headers: generate_headers
    first = response.parsed_body
    xp = @user.reload.xp

    Timecop.freeze(@t0 + 10.minutes)
    @writes.each_value do |path|
      post path, headers: generate_headers
      assert_response :conflict
      assert_equal first, response.parsed_body
    end
    assert_equal [xp, 1], [@user.reload.xp, Action.deaths_of(@user).count]

    post '/api/v1/users/me/respawn', headers: generate_headers
    assert_response :ok
    post @writes['collect'], headers: generate_headers
    assert_response :ok
  end
end
