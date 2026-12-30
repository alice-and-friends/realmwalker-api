# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# A monster spawn at 0 HP is defeated, whatever took it there (docs/battles.md). Turns in battle: battle_round_test.rb.
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack, every 60 seconds, 10 ticks.
class MonsterSpawnDefeatTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @user = User.first # The API user in tests
    equip_shortsword(@user)
    @monster_spawn = MonsterSpawn.create!
    [@user, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  def json
    response.parsed_body
  end

  def assert_defeated(at: Time.current)
    assert_equal ['defeated', at, 0], [@monster_spawn.reload.status, @monster_spawn.defeated_at, @monster_spawn[:hp]]
    assert_empty MonsterSpawn.active.where(hp: 0)
  end

  test 'a tick by time defeats it, and the settled object shows that' do
    @monster_spawn.apply_condition!('poison', source: @user)
    @monster_spawn.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    @monster_spawn.settle!

    assert @monster_spawn.defeated?
    assert_equal Time.current, @monster_spawn.defeated_at
    assert_not @monster_spawn.changed?
    assert_defeated
    assert_empty @monster_spawn.defeated_by
  end

  test 'settling keeps the unsaved changes of the caller' do
    @monster_spawn.apply_condition!('poison', source: @user)
    @monster_spawn.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    @monster_spawn.expires_at = @t0 + 1.day
    @monster_spawn.settle!
    assert_equal({ 'expires_at' => [nil, @t0 + 1.day] }, @monster_spawn.changes)
    assert @monster_spawn.defeated?
  end

  test 'loading the monster spawn settles it and shows it as defeated' do
    @monster_spawn.apply_condition!('poison', source: @user)
    @monster_spawn.update_columns(hp: 3)
    Timecop.freeze(@t0 + 90.seconds)
    get "/api/v1/monster_spawns/#{@monster_spawn.id}", headers: generate_headers

    assert_response :ok
    assert_equal ['defeated', 0, true, false, []], json.values_at('status', 'hp', 'searchable', 'alreadySearched', 'defeatedBy')
    assert_defeated
  end

  test 'an action outside battle defeats it' do
    @monster_spawn.update_columns(hp: 1)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute!
    assert_defeated
  end

  test 'a defeat has the same side effects as in the old battle, once' do
    @monster_spawn.spooks.create!(npc: Npc.first!)
    @monster_spawn.schedule_expiration!
    @monster_spawn.update_columns(hp: 1)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute!
    assert_defeated
    assert_equal [nil, nil, 0], [@monster_spawn.expiry_job_id, @monster_spawn.expires_at, @monster_spawn.spooks.count]

    Timecop.freeze(@t0 + 1.hour)
    ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute!
    assert_defeated(at: @t0)
  end

  test 'a rolled back change does not defeat it' do
    @monster_spawn.update_columns(hp: 1)
    ActiveRecord::Base.transaction(requires_new: true) do
      ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute!
      raise ActiveRecord::Rollback
    end
    assert_equal ['active', 1], [@monster_spawn.reload.status, @monster_spawn[:hp]]
  end

  test 'the expiry job is deleted when the defeat commits, and kept when it is rolled back' do
    deleted = []
    job_set = Object.new
    job_set.define_singleton_method(:find_job) { |id| Struct.new(:id, :log) { def delete; log << id; end }.new(id, deleted) } # rubocop:disable Style/SingleLineMethods
    strike = -> { ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute! }
    @monster_spawn.schedule_expiration!
    job_id = @monster_spawn.expiry_job_id
    @monster_spawn.update_columns(hp: 1)

    Sidekiq::ScheduledSet.stub(:new, job_set) do
      ActiveRecord::Base.transaction(requires_new: true) do
        strike.call
        assert_empty deleted
        raise ActiveRecord::Rollback
      end
      assert_empty deleted
      assert_equal ['active', job_id], [@monster_spawn.reload.status, @monster_spawn.expiry_job_id]

      ActiveRecord::Base.transaction(requires_new: true) do
        MonsterSpawn.find(@monster_spawn.id).touch # Another object that saved the same row first
        strike.call
        assert_empty deleted
      end
      assert_equal [job_id], deleted
      assert_defeated
    end
  end

  def run_expiry_job(job_id)
    capture_io { MonsterSpawnExpirationWorker.new.tap { |job| job.jid = job_id }.perform(@monster_spawn.id) }.first
  end

  test 'an expiry job that had already started when the monster spawn was defeated does nothing' do
    @monster_spawn.schedule_expiration!
    cancelled = @monster_spawn.expiry_job_id
    @monster_spawn.defeated!
    assert_empty run_expiry_job(cancelled)
    assert @monster_spawn.reload.defeated?

    @monster_spawn.schedule_expiration! # As the scheduler does two days after the defeat
    assert_empty run_expiry_job(cancelled)
    assert_empty run_expiry_job(nil)
    assert @monster_spawn.reload.defeated?

    assert_match(/Expired 1/, run_expiry_job(@monster_spawn.expiry_job_id))
    assert @monster_spawn.reload.expired?
    assert_not_nil @monster_spawn.expires_at, 'or it would never be deleted'
  end

  test 'monster spawns near a new boss expire at once, and are deleted a day later like any other' do
    planned, defeated, already_expired, far = Array.new(4) { MonsterSpawn.create!(level: 1) }
    boss_location = RealWorldLocation.available.for_monster_spawn.first!
    near = [@monster_spawn, planned, defeated, already_expired]
    # In a row northwards from the boss, away from other locations: 100 metres apart, and the last one 1.1 km away
    { boss_location => 0, @monster_spawn => 0.0009, planned => 0.0018, defeated => 0.0027, already_expired => 0.0036, far => 0.01 }.each do |place, north|
      location = place.is_a?(MonsterSpawn) ? place.real_world_location : place
      location.update_columns(coordinates: RealWorldLocation.point_factory.point(-30, 40 + north))
    end
    defeated.defeated!
    planned.schedule_expiration!
    already_expired.update_columns(status: 'expired', expires_at: @t0 - 20.hours)

    boss = Monster.first!.tap { |monster| monster.update_columns(level: 90) }
    assert MonsterSpawn.create!(monster: boss, real_world_location: boss_location).boss?
    assert_equal [@t0, @t0 + 10.minutes, @t0, @t0 - 20.hours], near.map { |monster_spawn| monster_spawn.reload.expires_at }
    assert near.all?(&:expired?)
    assert_equal ['active', nil], [far.reload.status, far.expires_at]

    left_after = lambda do |time|
      Timecop.freeze(time)
      capture_io { MonsterSpawnDestroyWorker.new.perform }
      near.map { |monster_spawn| MonsterSpawn.exists?(monster_spawn.id) }
    end
    assert_equal [true, true, true, true], left_after.call(@t0 + 1.hour)
    assert_equal [false, true, false, false], left_after.call(@t0 + 1.day + 1.minute)
    assert_equal [false] * 4, left_after.call(@t0 + 1.day + 11.minutes)
  end

  test 'the expiry job expires an active monster spawn' do
    @monster_spawn.schedule_expiration!
    run_expiry_job(@monster_spawn.expiry_job_id)
    assert @monster_spawn.reload.expired?
  end

  test 'what the API answers for a monster spawn defeated in a battle' do
    battle = Battle.start!(@user, @monster_spawn)
    @monster_spawn.update_columns(hp: 1)
    battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('hit'))

    get "/api/v1/monster_spawns/#{@monster_spawn.id}", headers: generate_headers
    assert_response :ok
    assert_equal ['defeated', 0, [{ 'name' => @user.name }]], json.values_at('status', 'hp', 'defeatedBy')

    post '/api/v1/battles', params: { battle: { opponentType: 'MonsterSpawn', opponentId: @monster_spawn.id } }, headers: generate_headers, as: :json
    assert_response :unprocessable_entity
    assert_equal({ 'error' => 'cannot_start', 'reason' => 'opponent_defeated' }, json)
  end

  test 'the map lists it as defeated' do
    location = @monster_spawn.coordinates
    @monster_spawn.defeated!
    headers = { Geolocation: "#{location.latitude} #{location.longitude}" }
    get '/api/v1/realm_locations', headers: headers
    assert_response :ok
    assert_equal 'defeated', json.find { |entry| entry['id'] == @monster_spawn.id }['status']
    get '/api/v1/home', headers: headers
    assert_equal 'defeated', json['locations'].find { |entry| entry['id'] == @monster_spawn.id }['status']
  end

  test 'an attack still accepts a defeated target, but its damage is skipped at 0 HP' do
    @monster_spawn.update_columns(hp: 0, status: 'defeated', defeated_at: @t0)
    assert ActionResolver.new(actor: @user, action_type: 'basic_attack', target: @monster_spawn, roll: 'hit').execute!.persisted?
    assert_defeated(at: @t0)
  end
end
