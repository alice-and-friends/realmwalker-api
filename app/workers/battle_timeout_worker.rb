# frozen_string_literal: true

# Ends battles in which nobody has played a turn for Battle::TIMEOUT, as if the player had fled (BattleEscape)
class BattleTimeoutWorker
  include Sidekiq::Job
  sidekiq_options queue: 'slow'

  def perform
    ended = Battle.stale.ids.count { |id| time_out(id) }
    puts "⏰ Timed out #{ended} battles." if ended.positive?
  end

  private

  # Each in its own transaction. One that fails is logged and tried again the next time; the others go on.
  def time_out(id)
    !BattleEscape.time_out!(Battle.find(id)).battle_ongoing?
  rescue StandardError => e
    Rails.logger.error "Battle ##{id} could not be timed out. #{e.class}: #{e.message.truncate(500)}"
    false
  end
end
