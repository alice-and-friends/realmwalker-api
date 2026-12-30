# frozen_string_literal: true

class MonsterSpawnExpirationScheduler
  include Sidekiq::Job
  sidekiq_options queue: 'slow'

  def perform
    initial_count = MonsterSpawn.where(expiry_job_id: nil).count

    # Expire monster spawns that have been active for too long
    schedule_expirations MonsterSpawn.active.where('created_at < ?', MonsterSpawn::ACTIVE_DURATION.ago)

    # Expire monster spawns that have been defeated for too long
    schedule_expirations MonsterSpawn.defeated.where('defeated_at < ?', MonsterSpawn::DEFEATED_DURATION.ago)

    # Expire night time monsters when it's day
    schedule_expirations MonsterSpawn.active.where(timezone: MonsterSpawn.day_time_zones, monster: Monster.night_only)

    # Expire day time monsters when it's night
    schedule_expirations MonsterSpawn.active.where(timezone: MonsterSpawn.night_time_zones, monster: Monster.day_only)

    # Expire the monsters of events that are over, defeated ones too
    event_monsters = Monster.where(name: Event.monster_names, auto_spawn: false)
    schedule_expirations(MonsterSpawn.visible.where(monster: event_monsters)) { |monster_spawn| event_over?(monster_spawn) }

    new_count = MonsterSpawn.where(expiry_job_id: nil).count

    total = initial_count - new_count
    puts "⏰ Scheduled #{total} monster spawn expirations." if total.positive?
  end

  private

  # With a block, only those it is true for. One that fails doesn't stop the others, and is tried again the next time.
  def schedule_expirations(monster_spawns)
    monster_spawns.where(expiry_job_id: nil).find_each do |monster_spawn|
      next if block_given? && !yield(monster_spawn)

      monster_spawn.schedule_expiration!
    rescue StandardError => e
      Rails.logger.error "Monster spawn #{monster_spawn.id} could not be scheduled to expire. #{e.class}: #{e.message.truncate(500)}"
    end
  end

  def event_over?(monster_spawn)
    Event.effects(:special_monster, monster_spawn).pluck(:name).exclude?(monster_spawn.monster.name)
  end
end
