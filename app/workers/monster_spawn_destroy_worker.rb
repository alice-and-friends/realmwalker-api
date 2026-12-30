# frozen_string_literal: true

class MonsterSpawnDestroyWorker
  include Sidekiq::Job
  sidekiq_options queue: 'slow'

  # Not while someone fights it: a win makes it a battle site (Monster spawn#defeated_by_win!)
  def perform
    in_battle = Battle.ongoing.where(opponent_type: MonsterSpawn.polymorphic_name).select(:opponent_id)
    destroyed_monster_spawns = MonsterSpawn.expired.where('expires_at < ?', MonsterSpawn::EXPIRED_DURATION.ago).where.not(id: in_battle).destroy_all

    puts "❌ Destroyed #{destroyed_monster_spawns.count} monster spawns."
  end
end
