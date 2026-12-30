# frozen_string_literal: true

# A battle as the API shows it to its player (BattlesController), whose side the log is told from. Both sides must have
# been settled; it writes nothing.
class BattleReport
  # The conditions that count in this battle, as in GET /users/me (HasConditions#conditions_report), plus turns_left:
  # the ticks left, one per battle turn, nil if permanent. What a monster spawn has from outside this battle ticks by real
  # time, so there it is only a count of the ticks left.
  def self.conditions_of(participant, battle)
    active = participant.conditions_counting_in(battle)
    ticks_left = active.group_by(&:key).transform_values { |instances| instances.map(&:ticks_left) }
    participant.conditions_report(active).map do |entry|
      ticks = ticks_left.fetch(entry[:key])
      entry.merge(turns_left: ticks.include?(nil) ? nil : ticks.max)
    end
  end

  def initialize(battle)
    @battle = battle
  end

  def as_json(*)
    {
      id: @battle.id,
      status: @battle.status,
      end_reason: @battle.end_reason,
      ended_at: @battle.ended_at,
      turn: @battle.next_turn,
      winner: winner,
      death: @battle.death,
      rewards: @battle.rewards, # BattleRewards, nil unless won
      player: participant(@battle.player),
      opponent: @battle.opponent && participant(@battle.opponent), # A monster spawn is deleted some time after it expires
      available_actions: ActionHelper.actor(@battle.player).available_battle_actions(@battle),
      log: log,
    }
  end

  private

  def log
    @battle.rounds.chronological.map do |round|
      { turn: round.turn, lines: round.told_to(@battle.player).map { |event| event.slice('text', 'parts') } }
    end
  end

  def winner
    return if @battle.winner_id.nil?

    @battle.winner_id == @battle.player_id ? 'player' : 'opponent'
  end

  def participant(entity)
    report = {
      id: entity.id,
      name: entity.name,
      level: entity.level,
      hp: entity[:hp], # Settled by the controller
      max_hp: entity[:max_hp],
      conditions: self.class.conditions_of(entity, @battle),
    }
    report[:icon] = entity.icon if entity.is_a?(MonsterSpawn)
    report
  end
end
