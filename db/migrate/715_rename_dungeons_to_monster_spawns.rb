# frozen_string_literal: true

# A single monster on the map is a MonsterSpawn (Alice, 2026-12-30). It was called Dungeon until now, and that word is
# free for later. Renames the table and columns, what is saved in rows, and what Sidekiq has waiting in Redis.
# Stop Sidekiq before running this.
class RenameDungeonsToMonsterSpawns < ActiveRecord::Migration[7.0]
  CLASSES = { from: 'Dungeon', to: 'MonsterSpawn' }.freeze
  PREFERENCES = { from: 'dungeon_levels', to: 'monster_spawn_levels' }.freeze
  # The jsonb columns that record who an effect landed on
  HISTORY = { actions: :result_data, battle_rounds: :events, condition_ticks: :result }.freeze
  CRON_JOBS = ['Create new dungeons', 'Schedule dungeon expirations', 'Destroy expired dungeons'].freeze

  def up
    rename_table :dungeon_searches, :monster_spawn_searches
    rename_column :spooks, :dungeon_id, :monster_spawn_id
    rename_saved_rows(CLASSES[:from], CLASSES[:to], PREFERENCES[:from], PREFERENCES[:to])
    rename_waiting_jobs
  end

  def down
    rename_table :monster_spawn_searches, :dungeon_searches
    rename_column :spooks, :monster_spawn_id, :dungeon_id
    rename_saved_rows(CLASSES[:to], CLASSES[:from], PREFERENCES[:to], PREFERENCES[:from])
  end

  private

  def rename_saved_rows(from, to, old_preference, new_preference)
    execute "UPDATE realm_locations SET type = '#{to}' WHERE type = '#{from}'"

    HISTORY.each do |table, column|
      old = %("recipient_type": "#{from}")
      execute <<~SQL.squish
        UPDATE #{table}
        SET #{column} = REPLACE(#{column}::text, '#{old}', '"recipient_type": "#{to}"')::jsonb
        WHERE #{column}::text LIKE '%#{old}%'
      SQL
    end

    # Not real JSON objects: User serializes preferences as a YAML document inside a JSON string
    execute <<~SQL.squish
      UPDATE users
      SET preferences = REPLACE(preferences::text, '#{old_preference}:', '#{new_preference}:')::json
      WHERE preferences::text LIKE '%#{old_preference}:%'
    SQL
  end

  # A planned expiry keeps its job id, which the spawn has saved. The other old jobs are timed ones, which the new
  # schedule (config/schedule.yml) brings back under their new names.
  def rename_waiting_jobs
    [Sidekiq::ScheduledSet.new, Sidekiq::RetrySet.new].each do |set|
      set.select { |job| job.klass == 'DungeonExpirationWorker' }.each do |job|
        Sidekiq::Client.push(job.item.merge('class' => 'MonsterSpawnExpirationWorker', 'at' => job.score))
        job.delete
      end
      set.select { |job| job.klass.start_with?('Dungeon') }.each(&:delete)
    end
    Sidekiq::Queue.all.each { |queue| queue.select { |job| job.klass.start_with?('Dungeon') }.each(&:delete) }
    CRON_JOBS.each { |name| Sidekiq::Cron::Job.destroy(name) }
  end
end
