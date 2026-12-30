# frozen_string_literal: true

# What a player gets for winning a battle against a monster spawn: XP and loot. See docs/battles.md.
#
# Who gets something is decided in #earned? and nowhere else. Everyone who helped gets the full XP and a loot roll of
# their own (Alice, 2026-12-26): a player whose battle ends as won, so they were still in it when the monster spawn was
# defeated, who is alive and did damage to the monster spawn during that battle. Whoever fled or abandoned before that has no won battle and gets nothing.
class BattleRewards
  # player and monster spawn: the copies locked by Battle#end!, which calls this once per battle, before it saves the result
  def initialize(battle, player:, monster_spawn:)
    @battle = battle
    @player = player
    @monster_spawn = monster_spawn
  end

  # Pays the player and returns what they got, to store with the battle. A win without damage gives 0 XP, not nil, and
  # has no loot key: the monster may have carried something, but not for this player.
  def grant!
    earned = earned?
    change = @player.without_settling { @player.gains_or_loses_xp(earned ? @monster_spawn.monster.xp : 0) } # Battle#end! has settled
    rewards = { xp_gained: change[:xp_diff], level_before: change[:prev_level], level_after: change[:current_level] }
    rewards[:loot] = grant_loot!.as_json if earned
    rewards
  end

  private

  def grant_loot!
    generator = LootGenerator.new
    generator.set_monster_spawn @monster_spawn
    generator.set_player @player
    generator.leave_monster_spawn_inventory!
    loot = generator.generate_loot
    loot.grant_to(@player, "User #{@player.id} won battle #{@battle.id}") unless loot.empty?
    loot
  end

  def earned?
    @player[:hp].positive? && damaged?
  end

  # HP the monster spawn really lost, by the player's moves in this battle or by a condition of theirs while it lasted. That
  # includes poison they gave it before the battle. A player is in one battle at a time, so the time tells which battle.
  def damaged?
    by_move = @battle.actions.where(actor: @player).flat_map { |action| action.result_data.to_h.fetch('effects', []) }
    return true if by_move.any? { |result| hurt_monster_spawn?(result) }

    ConditionTick.where(subject: @monster_spawn, source: @player).where('due_at >= ?', @battle.created_at).where('hp_delta < 0')
                 .any? { |tick| hurt_monster_spawn?(tick.result) }
  end

  # An effect's recipient isn't always the target: a move can cost its own actor HP
  def hurt_monster_spawn?(result)
    result['recipient_id'] == @monster_spawn.id && result['hp_delta'].to_i.negative?
  end
end
