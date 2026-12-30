# frozen_string_literal: true

require 'test_helper'
require Rails.root.join('db/migrate/715_rename_dungeons_to_monster_spawns')

# rubocop:disable Rails/SkipsModelValidations
# Migration 715 on a database with players and saved history. PostgreSQL rolls the renames back after each test.
class MonsterSpawnRenameMigrationTest < ActiveSupport::TestCase
  setup do
    @user = generate_test_user
    @spawn = MonsterSpawn.create!(level: 1)
    @spawn.defeated!
    MonsterSpawnSearch.create!(user: @user, monster_spawn: @spawn)
    clear_redis
    migrate(:down)
  end

  teardown do
    clear_redis
    [MonsterSpawnSearch, Spook].each(&:reset_column_information)
  end

  def migrate(direction)
    ActiveRecord::Migration.suppress_messages { RenameDungeonsToMonsterSpawns.new.public_send(direction) }
    [MonsterSpawnSearch, Spook].each(&:reset_column_information)
  end

  def clear_redis
    Sidekiq::ScheduledSet.new.clear
    Sidekiq::RetrySet.new.clear
    Sidekiq::Cron::Job.destroy_all!
  end

  def select_value(sql)
    ActiveRecord::Base.connection.select_value(sql)
  end

  def death_of_spawn(recipient_type)
    Action.create!(actor: @user, target: @spawn, action_type_key: Action::DEATH, executed_at: Time.current,
                   result_data: { 'effects' => [{ 'recipient_type' => recipient_type }] },)
  end

  test 'down restores the old names' do
    assert_equal 'Dungeon', select_value("SELECT type FROM realm_locations WHERE id = '#{@spawn.id}'")
    assert_equal 1, select_value('SELECT COUNT(*) FROM dungeon_searches')
  end

  test 'saved rows get the new names' do
    action = death_of_spawn('Dungeon')
    @user.update_columns(preferences: { 'dungeon_levels' => true, 'sound' => true })
    migrate(:up)

    assert_equal 'MonsterSpawn', select_value("SELECT type FROM realm_locations WHERE id = '#{@spawn.id}'")
    assert_equal @spawn.id, MonsterSpawnSearch.sole.monster_spawn_id
    assert_equal 'MonsterSpawn', action.reload.result_data.dig('effects', 0, 'recipient_type')
    preferences = User.find(@user.id).preferences
    assert_equal [true, nil], preferences.values_at('monster_spawn_levels', 'dungeon_levels')
    assert_not preferences.key?('dungeon_levels')
    assert_includes Spook.column_names, 'monster_spawn_id'
  end

  test 'nothing in the database is named after the old word' do
    migrate(:up)
    names = select_value(<<~SQL.squish)
      SELECT string_agg(name, ', ') FROM (
        SELECT relname AS name FROM pg_class
        UNION SELECT column_name FROM information_schema.columns
        UNION SELECT conname FROM pg_constraint
      ) AS names WHERE name ILIKE '%dungeon%'
    SQL
    assert_nil names
  end

  test 'a planned expiry keeps its time and job id under the new worker' do
    at = 5.minutes.from_now.to_f
    # Testing.fake! keeps pushed jobs out of Redis, where the migration looks for them
    Sidekiq::Testing.disable! do
      Sidekiq::Client.push('class' => 'DungeonExpirationWorker', 'args' => [@spawn.id], 'jid' => 'abc123',
                           'queue' => 'environment-normal', 'at' => at,)
      migrate(:up)
    end

    job = Sidekiq::ScheduledSet.new.sole
    assert_equal ['MonsterSpawnExpirationWorker', [@spawn.id], 'abc123'], [job.klass, job.args, job.jid]
    assert_in_delta at, job.at.to_f, 1
  end

  test 'rolling back hands a planned expiry to the old worker' do
    Sidekiq::Testing.disable! do
      migrate(:up)
      Sidekiq::Client.push('class' => 'MonsterSpawnExpirationWorker', 'args' => [@spawn.id], 'jid' => 'abc123',
                           'queue' => 'environment-normal', 'at' => 5.minutes.from_now.to_f,)
      migrate(:down)
    end

    job = Sidekiq::ScheduledSet.new.sole
    assert_equal %w[DungeonExpirationWorker abc123], [job.klass, job.jid]
  end

  test 'the old timed jobs are removed, so only the new ones run' do
    Sidekiq::Cron::Job.create(name: 'Create new dungeons', cron: '0/2 * * * *', class: 'DungeonCreateWorker')
    migrate(:up)
    assert_nil Sidekiq::Cron::Job.find('Create new dungeons')
  end
end
# rubocop:enable Rails/SkipsModelValidations
