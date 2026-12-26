# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'

# Every GET route is in exactly one of these lists. A new one fails the first test until you have decided: it settles the
# current user (the default, nothing to do in the controller) or skips that (skip_settling_for in the controller).
class Api::V1::SkipSettlingTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  SKIPS = %w[
    actions#index
    base#show
    battles#show
    daily_rewards#show
    dungeons#show
    home#home
    journal#runestones
    ley_lines#show
    npcs#show
    realm_locations#index
    renewables#show
    runestones#show
    users#experience_table
  ].freeze

  SETTLES = {
    'users#me' => 'shows HP, conditions and death',
    'inventory#show' => 'a death takes items',
    'dungeons#analyze' => 'uses level and equipment, which a death can take',
  }.freeze

  NO_USER = %w[compendium#items compendium#monsters compendium#portraits].freeze

  # Skips the settling at the start of the request, but settles both sides itself
  SETTLES_LATER = %w[battles#show].freeze

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @user = User.first # The API user in tests
    @user.settle!
    @user.gain_item(Item.find_by!(name: 'Opal'))
    @dungeon = Dungeon.create!(level: 1)
    battle = Battle.start!(@user, Dungeon.create!)
    battle.abandon!
    @user.construct_base_at(generate_test_user_location) if @user.base.nil?
    @paths = {
      'actions#index' => 'actions',
      'base#show' => 'base',
      'battles#show' => "battles/#{battle.id}",
      'daily_rewards#show' => 'daily_rewards',
      'dungeons#analyze' => "dungeons/#{@dungeon.id}/analyze",
      'dungeons#show' => "dungeons/#{@dungeon.id}",
      'home#home' => 'home',
      'inventory#show' => 'inventory',
      'journal#runestones' => 'journal/runestones',
      'ley_lines#show' => "ley_lines/#{LeyLine.first!.id}",
      'npcs#show' => "npcs/#{Npc.find_by!(role: 'shopkeeper').id}",
      'realm_locations#index' => 'realm_locations',
      'renewables#show' => "renewables/#{generate_test_renewable.id}",
      'runestones#show' => "runestones/#{RealmLocation.find_by!(type: 'Runestone').id}",
      'users#experience_table' => 'users/experience_table',
      'users#me' => 'users/me',
    }
  end

  teardown do
    Timecop.return
  end

  # At 1 HP, with a poison tick due that kills
  def fatal_tick_waiting!
    @user.reload.apply_condition!('poison', source: @dungeon)
    @user.update_columns(hp: 1)
    Timecop.freeze(@t0 + 60.seconds)
  end

  def open_page(name)
    get "/api/v1/#{@paths.fetch(name)}", headers: generate_headers
    assert_response :ok, name
  end

  def deaths
    Action.deaths_of(@user).count
  end

  def stored_player
    @user.reload.attributes.except('auth0_user_data') # An object without ==
  end

  # Row locks on users and changes to users while the block runs
  def user_locks_and_writes(&block)
    count = 0
    record = ->(*, payload) { count += 1 if payload[:sql].match?(/"users".*FOR UPDATE|UPDATE "users"/m) }
    ActiveSupport::Notifications.subscribed(record, 'sql.active_record', &block)
    count
  end

  def api_routes
    Rails.application.routes.routes.select { |route| route.defaults[:controller]&.start_with?('api/') }
  end

  test 'every GET route is known to settle the player or to skip it' do
    names = api_routes.select { |route| route.verb.blank? || route.verb.include?('GET') }.map do |route|
      "#{route.defaults[:controller].delete_prefix('api/v1/')}##{route.defaults[:action]}"
    end
    assert_equal (SKIPS + SETTLES.keys + NO_USER).sort, names.uniq.sort,
                 'Add new GET routes to SKIPS or SETTLES, and to skip_settling_for in the controller if skipped'
    assert_equal (SKIPS + SETTLES.keys).sort, @paths.keys.sort, 'every page is opened by the tests below'
  end

  # Also catches a write listed by mistake: it isn't in SKIPS
  test 'the controllers skip exactly the pages listed here' do
    controllers = api_routes.map { |route| "#{route.defaults[:controller]}_controller".camelize.constantize }.uniq
    skipping = controllers.select { |controller| controller < Api::V1::ApiController }.flat_map do |controller|
      controller.actions_skipping_settling.map { |action| "#{controller.controller_path.delete_prefix('api/v1/')}##{action}" }
    end
    assert_equal SKIPS.sort, skipping.sort
  end

  (SKIPS - SETTLES_LATER).each do |name|
    test "#{name} works with a fatal tick waiting, and neither locks nor changes the player" do
      fatal_tick_waiting!
      before = stored_player
      assert_equal(0, user_locks_and_writes { open_page(name) })
      assert_equal before, stored_player
      assert_equal 0, deaths

      open_page('users#me')
      assert_equal [true, 1], [response.parsed_body['dead'], deaths], 'the next request that settles notices the death'
    end
  end

  (SETTLES.keys + SETTLES_LATER).each do |name|
    test "#{name} applies a fatal tick that is waiting" do
      fatal_tick_waiting!
      open_page(name)
      assert_equal [0, 1], [@user.reload.hp, deaths]
    end
  end

  test 'a write settles even if its action is listed' do
    fatal_tick_waiting!
    listed = Api::V1::DailyRewardsController.actions_skipping_settling
    Api::V1::DailyRewardsController.skip_settling_for :claim
    post '/api/v1/daily_rewards/claim', headers: generate_headers
    assert_response :conflict
    assert_equal ['player_dead', 1], [response.parsed_body['error'], deaths]
  ensure
    Api::V1::DailyRewardsController.actions_skipping_settling = listed
  end
end
