# frozen_string_literal: true

class MonsterSpawnExpirationWorker
  include Sidekiq::Job
  sidekiq_options queue: 'environment-normal'

  def perform(monster_spawn_id)
    puts '🟠 Expired 1 monster spawns.' if MonsterSpawn.expire_as_scheduled!(monster_spawn_id, jid)
  end
end
