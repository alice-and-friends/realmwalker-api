# frozen_string_literal: true

require 'test_helper'

class EventTest < ActiveSupport::TestCase
  FULL_MOON = 'full_moon'
  NIGHT_TIME = 'night_time'

  teardown { Timecop.return }

  def at(*time, &)
    Timecop.freeze(Time.utc(*time), &)
  end

  def active_keys(place = nil)
    Event.active(place).map(&:key)
  end

  def event(schedule, **values)
    Event.new(key: 'test', name: 'Test', description: 'Test', schedule: schedule, **values)
  end

  # When it starts and finishes, in that time zone's own time
  def period(event, zone)
    [event.starts_at(zone), event.finishes_at(zone)].map { |time| time.in_time_zone(zone).strftime('%F %R') }
  end

  # The descriptions

  test 'everything that events name exists' do
    assert_empty Event.monster_names - Monster.pluck(:name)
    assert_empty Event.item_names - Item.pluck(:name)
    types = Event.all.filter_map { |event| event.effects.dig(:growing_item, :renewable_type) }
    assert_empty types - Renewable::RENEWABLE_TYPES
  end

  test 'refuses an effect or clock that does not exist' do
    days = Event::DaysOfMonth.new(13..15, clock: :server)
    assert_raises(ArgumentError) { event(days, effects: { more_gold: 2 }) }
    assert_raises(ArgumentError) { Event.effects(:more_gold) }
    assert_raises(ArgumentError) { Event::DaysOfMonth.new(13..15, clock: :moon) }
    assert_raises(ArgumentError) { Event::DaysOfMonth.new(28..31, clock: :server) } # Not in every month
  end

  # Full moon: server time

  test 'the full moon is the 13th to the 15th, at the same moment everywhere' do
    [nil, 'Pacific/Kiritimati', 'Europe/Oslo', 'Pacific/Pago_Pago'].each do |zone|
      at(2027, 1, 12, 23, 59, 59) { assert_not_includes active_keys(zone), FULL_MOON }
      at(2027, 1, 13) { assert_includes active_keys(zone), FULL_MOON }
      at(2027, 1, 15, 23, 59, 59) { assert_includes active_keys(zone), FULL_MOON }
      at(2027, 1, 16) { assert_not_includes active_keys(zone), FULL_MOON }
    end
  end

  test 'the next full moon after December is in January' do
    at(2026, 12, 16) do
      full_moon = Event.find(FULL_MOON)
      assert_equal [Time.utc(2027, 1, 13), Time.utc(2027, 1, 16)], [full_moon.starts_at, full_moon.finishes_at]
    end
  end

  test 'a full moon that is going on is not upcoming, and one is a day ahead' do
    at(2027, 1, 11, 23, 59) { assert_not_includes Event.upcoming.map(&:key), FULL_MOON }
    at(2027, 1, 12, 0, 0) { assert_includes Event.upcoming.map(&:key), FULL_MOON }
    at(2027, 1, 13) { assert_not_includes Event.upcoming.map(&:key), FULL_MOON }
  end

  # Night: local time

  test 'night is from 21:00 to 08:00' do
    at(2027, 1, 1, 20, 59, 59) { assert_not_includes active_keys('UTC'), NIGHT_TIME }
    at(2027, 1, 1, 21) { assert_includes active_keys('UTC'), NIGHT_TIME }
    at(2027, 1, 2, 7, 59, 59) { assert_includes active_keys('UTC'), NIGHT_TIME }
    at(2027, 1, 2, 8) { assert_not_includes active_keys('UTC'), NIGHT_TIME }
  end

  test 'the night of New Year continues into the next year' do
    [[2026, 12, 31, 22], [2027, 1, 1, 6]].each do |time|
      at(*time) { assert_equal ['2026-12-31 21:00', '2027-01-01 08:00'], period(Event.find(NIGHT_TIME), 'Europe/Oslo') }
    end
  end

  test 'both sides of the date line have the same clock, a day apart' do
    at(2027, 1, 1, 9) do # 23:00 on 1 January in Kiritimati, 23:00 on 31 December in Honolulu
      night = Event.find(NIGHT_TIME)
      assert_equal ['2027-01-01 21:00', '2027-01-02 08:00'], period(night, 'Pacific/Kiritimati')
      assert_equal ['2026-12-31 21:00', '2027-01-01 08:00'], period(night, 'Pacific/Honolulu')
      assert_includes active_keys('Pacific/Kiritimati'), NIGHT_TIME
      assert_includes active_keys('Pacific/Honolulu'), NIGHT_TIME
      assert_not_includes active_keys('Europe/Oslo'), NIGHT_TIME # 10:00
    end
  end

  test 'night keeps to the local clock when it goes forward, and is an hour shorter' do
    night = Event.find(NIGHT_TIME)
    at(2027, 3, 28, 0) do
      assert_equal ['2027-03-27 21:00', '2027-03-28 08:00'], period(night, 'Europe/Oslo')
      assert_equal 10.hours, night.finishes_at('Europe/Oslo') - night.starts_at('Europe/Oslo')
    end
    at(2027, 3, 28, 5, 59, 59) { assert night.active?('Europe/Oslo') }
    at(2027, 3, 28, 6) { assert_not night.active?('Europe/Oslo') }
  end

  test 'night keeps to the local clock when it goes back, and is an hour longer' do
    night = Event.find(NIGHT_TIME)
    at(2027, 10, 31, 1) { assert_equal 12.hours, night.finishes_at('Europe/Oslo') - night.starts_at('Europe/Oslo') }
    at(2027, 10, 31, 6, 59, 59) { assert night.active?('Europe/Oslo') }
    at(2027, 10, 31, 7) { assert_not night.active?('Europe/Oslo') }
  end

  test 'every hour of the year agrees with the clock on the wall, also in zones with half hours' do
    night = Event.find(NIGHT_TIME)
    %w[Europe/Oslo America/St_Johns Asia/Kathmandu Australia/Lord_Howe].each do |name|
      zone = ActiveSupport::TimeZone[name]
      (0...(365 * 24)).each do |hour|
        now = Time.utc(2027, 1, 1) + hour.hours
        local = now.in_time_zone(zone)
        expected = local.hour >= 21 || local.hour < 8
        assert_equal expected, night.active?(name, at: now), "#{name} #{local}"
      end
    end
  end

  # Either schedule can follow either clock

  test 'days of the month can follow the local clock' do
    days = event(Event::DaysOfMonth.new(13..15, clock: :local))
    assert_equal ['2027-01-13 00:00', '2027-01-16 00:00'], at(2027, 1, 14) { period(days, 'Pacific/Kiritimati') }

    at(2027, 1, 12, 10) do # The 13th begins in Kiritimati, 14 hours before it does in London
      assert days.active?('Pacific/Kiritimati')
      assert_not days.active?('Europe/London')
    end
    at(2027, 1, 16, 10, 59) do # The last place to leave the 15th
      assert days.active?('Pacific/Pago_Pago')
      assert_not days.active?('Europe/London')
    end
  end

  test 'local days begin when the day does, where the clock skips midnight' do
    days = event(Event::DaysOfMonth.new(5..5, clock: :local))
    at(2027, 9, 5, 12) { assert_equal ['2027-09-05 01:00', '2027-09-06 00:00'], period(days, 'America/Santiago') }
  end

  test 'local days begin once where midnight comes twice' do
    days = event(Event::DaysOfMonth.new(7..7, clock: :local))
    at(2027, 11, 7, 12) { assert_equal 25.hours, days.finishes_at('America/Havana') - days.starts_at('America/Havana') }
  end

  test 'hours of the day can follow the server clock' do
    hours = event(Event::HoursOfDay.new(from: 18, to: 20, clock: :server))
    at(2027, 1, 1, 19) { assert(['Asia/Tokyo', 'America/New_York', nil].all? { |zone| hours.active?(zone) }) }
    at(2027, 1, 1, 20) { assert_not hours.active?('Asia/Tokyo') }
  end

  # Places

  test 'an event on local time is never active for the world as a whole, or where the time zone is unknown' do
    at(2027, 1, 13, 1) do
      assert_equal [FULL_MOON], active_keys
      assert_equal [FULL_MOON], active_keys(Struct.new(:timezone).new(nil))
      assert_nil Event.find(NIGHT_TIME).starts_at
    end
  end

  test 'a location is only asked for its time zone when an event follows local time' do
    place = Object.new
    place.define_singleton_method(:timezone) { raise 'Not needed' }
    at(2027, 1, 13) { assert Event.find(FULL_MOON).active?(place) }
  end

  test 'the effects of the active events' do
    at(2027, 1, 14) { assert_equal [1.2], Event.effects(:spawn_rate) }
    at(2027, 1, 20) { assert_empty Event.effects(:spawn_rate) }
  end
end
