# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# A dungeon at 0 HP is defeated, whatever took it there (docs/battles.md). Turns in battle: battle_round_test.rb.
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack, every 60 seconds, 10 ticks.
class DungeonDefeatTest < ActionDispatch::IntegrationTest
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @user = User.first # The API user in tests
    @dungeon = Dungeon.create!
    [@user, @dungeon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  def json
    response.parsed_body
  end

  def assert_defeated(at: Time.current)
    assert_equal ['defeated', at, 0], [@dungeon.reload.status, @dungeon.defeated_at, @dungeon[:hp]]
    assert_empty Dungeon.active.where(hp: 0)
  end

  test 'a tick by time defeats it, and the settled object shows that' do
    @dungeon.apply_condition!('poison', source: @user)
    @dungeon.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    @dungeon.settle!

    assert @dungeon.defeated?
    assert_equal Time.current, @dungeon.defeated_at
    assert_not @dungeon.changed?
    assert_defeated
    assert_empty @dungeon.defeated_by
  end

  test 'settling keeps the unsaved changes of the caller' do
    @dungeon.apply_condition!('poison', source: @user)
    @dungeon.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    @dungeon.expires_at = @t0 + 1.day
    @dungeon.settle!
    assert_equal({ 'expires_at' => [nil, @t0 + 1.day] }, @dungeon.changes)
    assert @dungeon.defeated?
  end

  test 'loading the dungeon settles it and shows it as defeated' do
    @dungeon.apply_condition!('poison', source: @user)
    @dungeon.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    get "/api/v1/dungeons/#{@dungeon.id}", headers: generate_headers

    assert_response :ok
    assert_equal ['defeated', 0, true, false, []], json.values_at('status', 'hp', 'searchable', 'alreadySearched', 'defeatedBy')
    assert_defeated
  end

  test 'an action outside battle defeats it' do
    @dungeon.update_columns(hp: 1)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @dungeon, roll: 'hit').execute!
    assert_defeated
  end

  test 'a defeat has the same side effects as in the old battle, once' do
    @dungeon.spooks.create!(npc: Npc.first!)
    @dungeon.schedule_expiration!
    @dungeon.update_columns(hp: 1)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @dungeon, roll: 'hit').execute!
    assert_defeated
    assert_equal [nil, nil, 0], [@dungeon.expiry_job_id, @dungeon.expires_at, @dungeon.spooks.count]

    Timecop.freeze(@t0 + 1.hour)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @dungeon, roll: 'hit').execute!
    assert_defeated(at: @t0)
  end

  test 'a rolled back change does not defeat it' do
    @dungeon.update_columns(hp: 1)
    ActiveRecord::Base.transaction(requires_new: true) do
      ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @dungeon, roll: 'hit').execute!
      raise ActiveRecord::Rollback
    end
    assert_equal ['active', 1], [@dungeon.reload.status, @dungeon[:hp]]
  end

  test 'the expiry job is deleted when the defeat commits, and kept when it is rolled back' do
    deleted = []
    job_set = Object.new
    job_set.define_singleton_method(:find_job) { |id| Struct.new(:id, :log) { def delete; log << id; end }.new(id, deleted) } # rubocop:disable Style/SingleLineMethods
    strike = -> { ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @dungeon, roll: 'hit').execute! }
    @dungeon.schedule_expiration!
    job_id = @dungeon.expiry_job_id
    @dungeon.update_columns(hp: 1)

    Sidekiq::ScheduledSet.stub(:new, job_set) do
      ActiveRecord::Base.transaction(requires_new: true) do
        strike.call
        assert_empty deleted
        raise ActiveRecord::Rollback
      end
      assert_empty deleted
      assert_equal ['active', job_id], [@dungeon.reload.status, @dungeon.expiry_job_id]

      ActiveRecord::Base.transaction(requires_new: true) do
        Dungeon.find(@dungeon.id).touch # Another object that saved the same row first
        strike.call
        assert_empty deleted
      end
      assert_equal [job_id], deleted
      assert_defeated
    end
  end

  def run_expiry_job(job_id)
    capture_io { DungeonExpirationWorker.new.tap { |job| job.jid = job_id }.perform(@dungeon.id) }.first
  end

  test 'an expiry job that had already started when the dungeon was defeated does nothing' do
    @dungeon.schedule_expiration!
    cancelled = @dungeon.expiry_job_id
    @dungeon.defeated!
    assert_empty run_expiry_job(cancelled)
    assert @dungeon.reload.defeated?

    @dungeon.schedule_expiration! # As the scheduler does two days after the defeat
    assert_empty run_expiry_job(cancelled)
    assert_empty run_expiry_job(nil)
    assert @dungeon.reload.defeated?

    assert_match(/Expired 1/, run_expiry_job(@dungeon.expiry_job_id))
    assert @dungeon.reload.expired?
    assert_not_nil @dungeon.expires_at, 'or it would never be deleted'
  end

  test 'the expiry job expires an active dungeon' do
    @dungeon.schedule_expiration!
    run_expiry_job(@dungeon.expiry_job_id)
    assert @dungeon.reload.expired?
  end

  test 'what the API answers for a dungeon defeated in a battle' do
    battle = Battle.start!(@user, @dungeon)
    @dungeon.update_columns(hp: 1)
    battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('hit'))

    get "/api/v1/dungeons/#{@dungeon.id}", headers: generate_headers
    assert_response :ok
    assert_equal ['defeated', 0, [{ 'name' => @user.name }]], json.values_at('status', 'hp', 'defeatedBy')

    post '/api/v1/battles', params: { battle: { opponentType: 'Dungeon', opponentId: @dungeon.id } }, headers: generate_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal({ 'error' => 'cannot_start', 'reason' => 'opponent_defeated' }, json)

    before = @user.reload.xp
    post "/api/v1/dungeons/#{@dungeon.id}/battle", headers: generate_headers
    assert_response :method_not_allowed
    assert_equal ['message'], json.keys
    assert_equal before, @user.reload.xp
  end

  test 'the map lists it as defeated' do
    location = @dungeon.coordinates
    @dungeon.defeated!
    headers = { Geolocation: "#{location.latitude} #{location.longitude}" }
    get '/api/v1/realm_locations', headers: headers
    assert_response :ok
    assert_equal 'defeated', json.find { |entry| entry['id'] == @dungeon.id }['status']
    get '/api/v1/home', headers: headers
    assert_equal 'defeated', json['locations'].find { |entry| entry['id'] == @dungeon.id }['status']
  end

  test 'POST /actions still accepts a defeated target, but its damage is skipped at 0 HP' do
    @dungeon.update_columns(hp: 0, status: 'defeated', defeated_at: @t0)
    post '/api/v1/actions', params: { actionIntent: { actionTypeKey: 'basic_attack', targetType: 'Dungeon', targetId: @dungeon.id } },
                            headers: generate_headers, as: :json
    assert_response :ok
    assert json['success']
    assert_defeated(at: @t0)
  end
end
