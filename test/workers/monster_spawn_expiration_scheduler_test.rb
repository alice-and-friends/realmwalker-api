# frozen_string_literal: true

require 'test_helper'

# Which monsters leave the map when day turns to night, and the other way around (21:00 to 08:00)
# or an event ends
class MonsterSpawnExpirationSchedulerTest < ActiveSupport::TestCase
  DAY = '12:00'
  NIGHT = '23:00'

  setup do
    @any_time, @day_only, @night_only = [nil, 'day', 'night'].zip(Monster.order(:id).first(3)).map do |spawn_time, monster|
      monster.update_columns(spawn_time: spawn_time)
      MonsterSpawn.create!(monster: monster).tap { |spawn| spawn.update_columns(timezone: 'Europe/Oslo') }
    end
  end

  teardown { Timecop.return }

  def leaving_at(time)
    Timecop.freeze(ActiveSupport::TimeZone['Europe/Oslo'].parse("#{Date.current} #{time}"))
    MonsterSpawn.update_all(created_at: 1.hour.ago)
    capture_io { MonsterSpawnExpirationScheduler.new.perform }
    [@any_time, @day_only, @night_only].select { |spawn| spawn.reload.expires_at }
  end

  test 'by day, only the monsters of the night leave' do
    assert_equal [@night_only], leaving_at(DAY)
    assert_equal MonsterSpawn::EXPIRATION_TIMER_LENGTH.from_now, @night_only.expires_at
  end

  test 'by night, only the monsters of the day leave' do
    assert_equal [@day_only], leaving_at(NIGHT)
  end

  test 'each place has its own day and night' do
    @day_only.update_columns(timezone: 'Asia/Tokyo') # 20:00 there at 12:00 in Oslo, and 07:00 at 23:00
    @night_only.update_columns(timezone: 'Asia/Tokyo')
    assert_equal [@night_only], leaving_at(DAY)
    MonsterSpawn.update_all(expires_at: nil, expiry_job_id: nil)
    @day_only.update_columns(timezone: 'America/New_York') # 17:00 there
    assert_empty leaving_at(NIGHT)
  end

  # The monsters of an event, here the full moon's Werewolf

  def leaving_werewolves(time, *spawns)
    Timecop.freeze(time)
    MonsterSpawn.update_all(created_at: 1.hour.ago)
    capture_io { MonsterSpawnExpirationScheduler.new.perform }
    spawns.select { |spawn| spawn.reload.expires_at }
  end

  def spawn_werewolves(count)
    Array.new(count) { MonsterSpawn.create!(monster: Monster.find_by!(name: 'Werewolf')) }.sort_by(&:id)
  end

  test 'the monsters of an event stay while it lasts and leave afterwards, defeated ones too' do
    active, defeated = werewolves = spawn_werewolves(2)
    defeated.defeated!
    defeated.update_columns(defeated_at: Time.utc(2027, 1, 15, 12))
    assert_empty leaving_werewolves(Time.utc(2027, 1, 15, 23, 59), *werewolves)
    assert_equal [active, defeated], leaving_werewolves(Time.utc(2027, 1, 16), *werewolves)
    assert_equal Time.utc(2027, 1, 16, 0, 10), active.expires_at
  end

  test 'one that is already leaving keeps its job, and an expired one is left alone' do
    leaving, expired = werewolves = spawn_werewolves(2)
    leaving.schedule_expiration!
    expired.expired!
    before = werewolves.map { |spawn| spawn.reload.attributes.slice('expiry_job_id', 'expires_at') }
    leaving_werewolves(Time.utc(2027, 1, 16), *werewolves)
    assert_equal(before, werewolves.map { |spawn| spawn.reload.attributes.slice('expiry_job_id', 'expires_at') })
  end

  test 'a monster that also spawns without the event stays' do
    werewolves = spawn_werewolves(1)
    werewolves.first.monster.update_columns(auto_spawn: true)
    assert_empty leaving_werewolves(Time.utc(2027, 1, 16), *werewolves)
  end

  test 'one that fails does not stop the others' do
    broken, *others = werewolves = spawn_werewolves(3)
    broken.update_columns(level: 0) # Invalid
    @night_only.update_columns(level: 0)
    assert_equal others, leaving_werewolves(Time.utc(2027, 1, 16, 12), *werewolves)
  end
end
