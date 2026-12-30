# frozen_string_literal: true

# Runs once, when the full moon ends (Event)
class LycanthropeExpirationWorker
  include Sidekiq::Job
  sidekiq_options queue: 'environment-normal'

  # Those that already have an expiry job, or have expired, are left as they are. One that fails doesn't stop the others.
  # The job fails afterwards, so Sidekiq tries again, and then only those that are left.
  def perform
    werewolf = Monster.find_by(name: 'Werewolf')
    monster_spawns = MonsterSpawn.visible.where(monster_id: werewolf.id, expiry_job_id: nil).to_a
    failed = monster_spawns.reject { |monster_spawn| schedule_expiration(monster_spawn) }
    raise "#{failed.size} werewolf monster spawns could not be scheduled to expire: #{failed.map(&:id).join(', ')}" if failed.any?

    puts '🟠 Expired all werewolves.'
  end

  private

  def schedule_expiration(monster_spawn)
    monster_spawn.schedule_expiration!
    true
  rescue StandardError => e
    Rails.logger.error "Monster spawn #{monster_spawn.id} could not be scheduled to expire. #{e.class}: #{e.message.truncate(500)}"
    false
  end
end
