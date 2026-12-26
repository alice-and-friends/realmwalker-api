# frozen_string_literal: true

# What a player gets for winning a battle against a dungeon: XP, no loot yet. See docs/battles.md.
#
# Who gets XP is decided in #earned? and nowhere else. Everyone who helped gets the full XP (Alice, 2026-12-26): a
# player whose battle ends as won, so they were still in it when the dungeon was defeated, who is alive and did damage
# to the dungeon during that battle. Whoever fled or abandoned before that has no won battle and gets nothing.
class BattleRewards
  # player and dungeon: the copies locked by Battle#end!, which calls this once per battle, before it saves the result
  def initialize(battle, player:, dungeon:)
    @battle = battle
    @player = player
    @dungeon = dungeon
  end

  # Pays the player and returns what they got, to store with the battle. A win without damage gives 0 XP, not nil.
  def grant!
    change = @player.gains_or_loses_xp(earned? ? @dungeon.monster.xp : 0)
    { xp_gained: change[:xp_diff], level_before: change[:prev_level], level_after: change[:current_level] }
  end

  private

  def earned?
    @player[:hp].positive? && damaged?
  end

  # HP the dungeon really lost, by the player's moves in this battle or by a condition of theirs while it lasted. That
  # includes poison they gave it before the battle. A player is in one battle at a time, so the time tells which battle.
  def damaged?
    by_move = @battle.actions.where(actor: @player).flat_map { |action| action.result_data.to_h.fetch('effects', []) }
    return true if by_move.any? { |result| hurt_dungeon?(result) }

    ConditionTick.where(subject: @dungeon, source: @player).where('due_at >= ?', @battle.created_at).where('hp_delta < 0')
                 .any? { |tick| hurt_dungeon?(tick.result) }
  end

  # An effect's recipient isn't always the target: a move can cost its own actor HP
  def hurt_dungeon?(result)
    result['recipient_id'] == @dungeon.id && result['hp_delta'].to_i.negative?
  end
end
