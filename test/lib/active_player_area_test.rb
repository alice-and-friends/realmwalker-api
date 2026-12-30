# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class ActivePlayerAreaTest < ActiveSupport::TestCase
  HERE = RealWorldLocation.point_factory.point(8, 58) # In Norway, with nothing around it

  teardown { Timecop.return }

  def spawn_times_at(time)
    MonsterSpawn.destroy_all
    Timecop.freeze(ActiveSupport::TimeZone['Europe/Oslo'].parse("#{Date.current} #{time}"))
    spawns = ActivePlayerArea.add_monster_spawns(HERE)
    assert_not_empty spawns
    spawns.map { |spawn| spawn.monster.spawn_time }.uniq
  end

  setup do
    Monster.order(:level, :id).each_with_index { |monster, index| monster.update_columns(spawn_time: index.even? ? 'day' : 'night') }
    # Spots 100 metres apart
    RealWorldLocation.available.for_monster_spawn.limit(20).each_with_index do |location, index|
      spot = RealWorldLocation.point_factory.point(HERE.longitude, HERE.latitude + (index * 0.0009))
      location.update_columns(coordinates: spot, timezone: 'Europe/Oslo')
    end
  end

  # The server keeps running when night falls
  test 'spawns the monsters of the day by day and those of the night by night' do
    assert_equal ['day'], spawn_times_at('12:00')
    assert_equal ['night'], spawn_times_at('23:00')
    assert_equal ['day'], spawn_times_at('12:00')
  end

  # Else the monsters across a border would leave again within minutes (MonsterSpawnExpirationScheduler)
  test 'goes by the time where the monster is, not where the player is' do
    RealWorldLocation.update_all(timezone: 'Asia/Tokyo') # 23:00 there or later at 16:00 in Oslo
    assert_equal ['night'], spawn_times_at('16:00')
  end

  test 'skips a place whose timezone could not be looked up' do
    RealWorldLocation.update_all(timezone: nil)
    DateTimeHelper.stub(:timezone_at_coordinates, ->(*) { raise 'No answer' }) do
      Rails.env.stub(:test?, false) { assert_empty ActivePlayerArea.add_monster_spawns(HERE) }
    end
  end

  test 'does not spawn more than a layer asks for after a place was skipped' do
    RealWorldLocation.update_all(timezone: nil)
    answers = [-> { raise 'No answer' }]
    stub_const(ActivePlayerArea, :DESIRED_MONSTER_SPAWNS, [{ target: 5, level_range: 1..100, distance: 10_000, stop_after: 1 }]) do
      DateTimeHelper.stub(:timezone_at_coordinates, ->(*) { answers.shift&.call || 'Europe/Oslo' }) do
        Rails.env.stub(:test?, false) { assert_equal 1, ActivePlayerArea.add_monster_spawns(HERE).size }
      end
    end
  end
end
