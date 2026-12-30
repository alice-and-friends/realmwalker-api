# frozen_string_literal: true

class MonsterSpawnExpirationScheduler
  include Sidekiq::Job
  sidekiq_options queue: 'slow'

  def perform
    initial_count = MonsterSpawn.where(expiry_job_id: nil).count

    # Expire monster spawns that have been active for too long
    MonsterSpawn.active
           .where(expiry_job_id: nil)
           .where('created_at < ?', MonsterSpawn::ACTIVE_DURATION.ago)
           .find_each(&:schedule_expiration!)

    # Expire monster spawns that have been defeated for too long
    MonsterSpawn.defeated
           .where(expiry_job_id: nil)
           .where('defeated_at < ?', MonsterSpawn::DEFEATED_DURATION.ago)
           .find_each(&:schedule_expiration!)

    # Expire night time monsters when it's day
    night_zones = MonsterSpawn.night_time_zones
    night_monsters = Monster.night_only
    MonsterSpawn.active
           .where(expiry_job_id: nil)
           .where(timezone: night_zones, monster: night_monsters)
           .find_each(&:schedule_expiration!)

    # Expire day time monsters when it's night
    day_zones = MonsterSpawn.day_time_zones
    day_monsters = Monster.day_only
    MonsterSpawn.active
           .where(expiry_job_id: nil)
           .where(timezone: day_zones, monster: day_monsters)
           .find_each(&:schedule_expiration!)


    new_count = MonsterSpawn.where(expiry_job_id: nil).count

    total = initial_count - new_count
    puts "⏰ Scheduled #{total} monster spawn expirations." if total.positive?
  end
end
