# frozen_string_literal: true

require 'test_helper'

# Which monsters leave the map when day turns to night, and the other way around (Event::NIGHT_TIME: 21:00 to 08:00)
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
end
