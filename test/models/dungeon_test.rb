# frozen_string_literal: true

require 'test_helper'
require 'benchmark'

class DungeonTest < ActiveSupport::TestCase
  setup do
    diversify_dungeons
  end
  test 'there are dungeons in the test database' do
    assert_operator Dungeon.count, :>, 0
    assert_operator Dungeon.active.count, :>, 0
    assert_operator Dungeon.defeated.count, :>, 0
  end
  test 'can create random dungeon' do
    initial_count = Dungeon.count
    Dungeon.create!
    assert_operator Dungeon.count, :>, initial_count
  end
  test 'can create dungeons fast' do
    3.times do
      time = Benchmark.measure do
        Dungeon.create!
      end
      assert_operator time.real, :<=, 0.1
    end
  end
  test 'can create level 7 dungeon' do
    initial_count = Dungeon.count
    d = Dungeon.create!(level: 7)
    assert_operator Dungeon.count, :>, initial_count
    assert_equal 7, d.level
  end
  test 'dungeon gets hp from monster' do
    d = Dungeon.create!
    assert_equal d.monster.hp, d.hp
  end
  test 'validates presence of hp' do
    d = Dungeon.active.last
    d.hp = nil
    assert_not d.valid?
  end
  test 'an active dungeon must have hp left' do
    d = Dungeon.active.last
    d.hp = 0
    assert_not d.valid?
    assert_equal ["can't be active at 0 HP"], d.errors[:status]

    d.reload.defeated!
    assert d.update(hp: 0)
    assert_not d.update(status: 'active')

    # A row from before this rule can still be scheduled for expiry and expired
    old = Dungeon.active.last
    old.update_columns(hp: 0)
    old.schedule_expiration!
    old.expired!
    assert old.reload.expired?
  end
  test 'test environment dungeon always uses Europe/Oslo timezone' do
    new_dungeon = Dungeon.create!
    assert_equal 'Europe/Oslo', new_dungeon.timezone
    assert_not_nil new_dungeon.approximate_local_time
  end
end
