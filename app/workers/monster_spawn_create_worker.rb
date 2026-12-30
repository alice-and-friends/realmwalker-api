# frozen_string_literal: true

class MonsterSpawnCreateWorker
  include Sidekiq::Job
  sidekiq_options queue: 'environment-normal'

  def perform
    all_known_regions = RealWorldLocation.distinct.pluck(:region)
    active_monster_spawns_count = MonsterSpawn.active.group(:region).count

    all_known_regions.each do |region|
      active_monster_spawns = active_monster_spawns_count[region] || 0
      expected_monster_spawns = MonsterSpawn.min_active_monster_spawns(region)
      missing_monster_spawns = expected_monster_spawns - active_monster_spawns
      next unless missing_monster_spawns >= 1

      # Create new monster spawns in the region
      monster_spawn_specs = []
      batch_size = [missing_monster_spawns, 100].min # Upper limit for monster spawns created at once
      RealWorldLocation.available.for_monster_spawn.where(region: region).order('RANDOM()').limit(batch_size).each do |rwl|
        monster_spawn_specs << {
          real_world_location_id: rwl.id,
          created_at: rand(0..200).seconds.ago, # Introduce some variance, to avoid everything getting expired and respawned at the same time
        }
      end
      MonsterSpawn.create!(monster_spawn_specs)

      puts "📌 Spawned #{batch_size} monster spawns in #{region}."
    end
  end
end
