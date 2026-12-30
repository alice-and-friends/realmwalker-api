# frozen_string_literal: true

require 'test_helper'
require 'benchmark'

class MonsterSpawnTest < ActiveSupport::TestCase
  setup do
    diversify_monster_spawns
  end
  test 'there are monster spawns in the test database' do
    assert_operator MonsterSpawn.count, :>, 0
    assert_operator MonsterSpawn.active.count, :>, 0
    assert_operator MonsterSpawn.defeated.count, :>, 0
  end
  test 'can create random monster spawn' do
    initial_count = MonsterSpawn.count
    MonsterSpawn.create!
    assert_operator MonsterSpawn.count, :>, initial_count
  end
  test 'can create monster spawns fast' do
    3.times do
      time = Benchmark.measure do
        MonsterSpawn.create!
      end
      assert_operator time.real, :<=, 0.1
    end
  end
  test 'can create level 7 monster spawn' do
    initial_count = MonsterSpawn.count
    d = MonsterSpawn.create!(level: 7)
    assert_operator MonsterSpawn.count, :>, initial_count
    assert_equal 7, d.level
  end
  test 'monster spawn gets hp from monster' do
    d = MonsterSpawn.create!
    assert_equal d.monster.hp, d.hp
  end
  test 'validates presence of hp' do
    d = MonsterSpawn.active.last
    d.hp = nil
    assert_not d.valid?
  end
  test 'an active monster spawn must have hp left' do
    d = MonsterSpawn.active.last
    d.hp = 0
    assert_not d.valid?
    assert_equal ["can't be active at 0 HP"], d.errors[:status]

    d.reload.defeated!
    assert d.update(hp: 0)
    assert_not d.update(status: 'active')

    # A row from before this rule can still be scheduled for expiry and expired
    old = MonsterSpawn.active.last
    old.update_columns(hp: 0)
    old.schedule_expiration!
    old.expired!
    assert old.reload.expired?
  end
  test 'test environment monster spawn always uses Europe/Oslo timezone' do
    new_monster_spawn = MonsterSpawn.create!
    assert_equal 'Europe/Oslo', new_monster_spawn.timezone
    assert_not_nil new_monster_spawn.approximate_local_time
  end
end
