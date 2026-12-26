# frozen_string_literal: true

class DungeonDestroyWorker
  include Sidekiq::Job
  sidekiq_options queue: 'slow'

  # Not while someone fights it: a win makes it a battle site (Dungeon#defeated_by_win!)
  def perform
    in_battle = Battle.ongoing.where(opponent_type: Dungeon.polymorphic_name).select(:opponent_id)
    destroyed_dungeons = Dungeon.expired.where('expires_at < ?', Dungeon::EXPIRED_DURATION.ago).where.not(id: in_battle).destroy_all

    puts "❌ Destroyed #{destroyed_dungeons.count} dungeons."
  end
end
