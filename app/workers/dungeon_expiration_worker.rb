# frozen_string_literal: true

class DungeonExpirationWorker
  include Sidekiq::Job
  sidekiq_options queue: 'environment-normal'

  def perform(dungeon_id)
    puts '🟠 Expired 1 dungeons.' if Dungeon.expire_as_scheduled!(dungeon_id, jid)
  end
end
