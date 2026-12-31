# frozen_string_literal: true

# A battle as its player sees it, for every answer of BattlesController that shows one.
#
# Unlike most serializers, this one can't be passed to `render json:`. That would read the battle while rendering, when
# another request may already have played the next round. So BattlesController#serialized_battle locks and settles both
# sides, and calls as_json before it lets go. Everything here must be read right then: nest other serializers with
# as_json too, not with SerializableResource, which waits until it is rendered.
class BattleSerializer < ActiveModel::Serializer
  attributes :id, :status, :end_reason, :ended_at, :turn, :winner, :death, :rewards, :player, :opponent, :available_actions, :log

  def turn
    object.next_turn
  end

  def winner
    return if object.winner_id.nil?

    object.winner_id == object.player_id ? 'player' : 'opponent'
  end

  def player
    participant(object.player)
  end

  # nil when the monster spawn is gone: it is deleted some time after it expires
  def opponent
    participant(object.opponent) if object.opponent
  end

  def available_actions
    ActionHelper.actor(object.player).available_battle_actions(object)
  end

  # Told from the player's side
  def log
    object.rounds.chronological.map do |round|
      { turn: round.turn, lines: round.told_to(object.player).map { |event| event.slice('text', 'parts') } }
    end
  end

  private

  def participant(player_or_monster_spawn)
    BattleParticipantSerializer.new(player_or_monster_spawn, battle: object).as_json
  end
end
