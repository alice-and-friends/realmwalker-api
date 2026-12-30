# frozen_string_literal: true

require 'test_helper'
require Rails.root.join('db/migrate/711_add_combat_numbers_to_monsters')

# rubocop:disable Rails/SkipsModelValidations
# Migration 711 on a database with players and monster spawns in it. PostgreSQL rolls the columns back after each test.
class CombatNumbersMigrationTest < ActiveSupport::TestCase
  setup do
    @users = Array.new(4) { generate_test_user }
    @spawns = Array.new(3) { MonsterSpawn.create!(level: 5) }
    # What monster spawns were saved as when migration 711 ran (renamed by 715)
    RealmLocation.where(id: @spawns.map(&:id)).update_all(type: 'Dungeon')
    migrate(:down)
  end

  teardown { Monster.reset_column_information }

  def migrate(direction)
    ActiveRecord::Migration.suppress_messages { AddCombatNumbersToMonsters.new.public_send(direction) }
    Monster.reset_column_information
  end

  def set(record, **values)
    record.update_columns(values)
  end

  def health(records)
    records.map { |record| record.class.base_class.where(id: record.id).pick(:hp, :max_hp) }
  end

  test 'monsters get their numbers from their level' do
    levels = { 1 => 1, 5 => 5, 30 => 30, 100 => 100 }
    Monster.order(:id).first(4).zip(levels.keys) { |monster, level| set(monster, level: level) }
    ids = Monster.order(:id).first(4).map(&:id)
    migrate(:up)
    numbers = ids.map { |id| Monster.find(id).attributes.values_at('hp', 'defense', 'min_damage', 'max_damage') }
    assert_equal [[10, 0, 1, 3], [50, 1, 4, 12], [300, 6, 36, 108], [1000, 20, 160, 479]], numbers
    assert(%w[hp defense min_damage max_damage].none? { |column| Monster.columns_hash[column].null })
  end

  test 'everyone keeps their share of HP: 0 stays 0, and nobody else ends up there' do
    set(@users[0], level: 1, hp: 50, max_hp: 100)
    set(@users[1], level: 10, hp: 0, max_hp: 100)
    set(@users[2], level: 100, hp: 100, max_hp: 100)
    set(@users[3], level: 3, hp: 1, max_hp: 1000)
    set(@spawns[0], hp: 11, max_hp: 22)
    set(@spawns[1], hp: 0, max_hp: 22, status: 'defeated', defeated_at: Time.current)
    set(@spawns[2], hp: nil, max_hp: nil)
    migrate(:up)
    assert_equal [[60, 120], [0, 300], [2100, 2100], [1, 160]], health(@users)
    assert_equal [[25, 50], [0, 50], [50, 50]], health(@spawns)
  end

  test 'back again: 100 HP for players, the old formula for monster spawns, and the same shares' do
    migrate(:up)
    set(@users[0], hp: 60)
    set(@spawns[0], hp: 25)
    migrate(:down)
    assert_equal [[50, 100], [100, 100]], health(@users.first(2))
    assert_equal [[11, 22], [22, 22]], health(@spawns.first(2)) # (5 * 1.5)**1.367 is 15.7
    assert_not_includes Monster.column_names, 'defense'
    migrate(:up)
  end
end
# rubocop:enable Rails/SkipsModelValidations
