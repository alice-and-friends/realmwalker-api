# frozen_string_literal: true

# Plays one round of a battle between a player and a monster spawn, under one lock (Battle#take_turn! is the way in):
#
#  1. the player's move ('skip' if a condition prevents acting): first a line that says what it is, then what came of it
#  2. the monster spawn's reply: one of its monster's action types (Monster#choose_move)
#  3. one turn tick: the player's conditions and what this battle put on the monster spawn, first applied first
#
# The battle is decided the moment an effect takes someone to 0 HP: Effects.run lets nothing after it happen, and
# finish_if_down! ends the battle after the step (a move, the reply or one condition's tick) it was in.
# A win defeats the monster spawn (HpLedger) and gives XP and loot (BattleRewards). A player at 0 HP dies in Battle#end!
# (Mortal). 'flee' ends the battle at once, without a reply or a tick. See docs/battles.md.
class BattleRoundResolver
  # rng: makes the hit rolls reproducible
  # leaving_as: only for BattleEscape, with 'flee'. The end reason, and nothing can prevent this move.
  def initialize(battle, action_type_key:, turn:, inventory_item_id: nil, rng: Random.new, leaving_as: nil)
    @battle_id = battle.id
    @participants = battle.participants.compact # The opponent can be gone (a deleted monster spawn)
    @action_type_key = action_type_key.to_s
    @inventory_item_id = inventory_item_id
    @turn = turn
    @rng = rng
    @leaving_as = leaving_as
    @events = []
  end

  # Returns the BattleRound. A turn that was already played returns its stored round, also when it ended the battle.
  def play!
    ConditionLocks.lock!(@participants) do |locked|
      # Participants first, then the battle: the same order as Battle#end!
      @battle = Battle.lock.find(@battle_id)
      @battle.rounds.find_by(turn: @turn) || play_new_round!(locked)
    end
  end

  private

  def play_new_round!(locked)
    raise Battle::NotOngoing, "battle ##{@battle.id} has already ended" unless @battle.battle_ongoing?
    raise Battle::StaleTurn, "turn #{@turn.inspect} is not the next turn (#{@battle.next_turn})" unless @turn == @battle.next_turn

    @player, @opponent = @participants.map { |participant| locked.fetch(ConditionLocks.sort_key(participant)) }
    raise Battle::InvalidMove, 'Your opponent is gone.' if @opponent.nil?
    raise ArgumentError, 'only battles against a monster spawn have rounds' unless @opponent.is_a?(MonsterSpawn)

    @battle.player = @player
    @battle.opponent = @opponent
    @facts = BattleFacts.new(@player, @opponent)
    Battle.settle_locked!([@player, @opponent], Time.current)
    must_be_a_possible_move!
    play_steps!
    @battle.rounds.create!(turn: @turn, events: @events)
  end

  def play_steps!
    return if finish_if_down!(@facts.already_defeated(@opponent)) # E.g. in another player's battle, since the last turn
    return flee! if @action_type_key == 'flee'

    player_move!
    return if finish_if_down!

    monster_spawn_reply!
    return if finish_if_down!

    turn_queue.each do |evaluator, subject, condition|
      tick!(evaluator, subject, condition)
      break if finish_if_down!
    end
  end

  def must_be_a_possible_move!
    raise Battle::InvalidMove, "Unknown action #{@action_type_key.inspect}." unless ActionTypes.valid?(@action_type_key)

    return if @leaving_as

    prevented = @player.conditions_prevent_action?(battle: @battle)
    raise Battle::InvalidMove, "You can't act this turn." if prevented && @action_type_key != 'skip'
    raise Battle::InvalidMove, 'You can only skip a turn when you are unable to act.' if !prevented && @action_type_key == 'skip'
  end

  def player_move!
    action_type = ActionTypes.find(@action_type_key)
    add_event(@facts.announcement(@player, action_type))
    return skip!(@player, @opponent) if action_type.key == 'skip'

    target = @opponent if action_type.requires_target?
    execute!(@player, action_type, target, inventory_item: inventory_item_for(action_type))
  end

  def monster_spawn_reply!
    if @opponent.conditions_prevent_action?(battle: @battle)
      skip!(@opponent, @player)
      return add_event(@facts.cannot_act(@opponent))
    end

    move = @opponent.monster.choose_move(@rng)
    move ? execute!(@opponent, move, @player) : skip!(@opponent, @player)
  end

  def execute!(actor, action_type, target, inventory_item: nil)
    resolver = ActionResolver.new(
      actor: actor, action_type: action_type, target: target, inventory_item: inventory_item, battle: @battle, rng_seed: @rng.rand(2**31),
    )
    resolver.execute!
    facts = @facts.action(actor, resolver.outcome)
    add_event(facts) if facts.any?
  rescue ActionResolverError => e
    raise Battle::InvalidMove, e.message
  end

  def inventory_item_for(action_type)
    return unless action_type.requires_item? && @inventory_item_id.present?

    @player.inventory&.inventory_items&.find_by(id: @inventory_item_id) or raise Battle::InvalidMove, 'Item is not in your inventory.'
  end

  # Recorded as an action too, so whose turn it is (Battle#next_actor) stays right
  def skip!(actor, target)
    @battle.actions.create!(actor: actor, target: target, action_type_key: 'skip', executed_at: Time.current)
  end

  def flee!
    @battle.actions.create!(actor: @player, target: @opponent, action_type_key: 'flee', executed_at: Time.current)
    @battle.end!(reason: @leaving_as || 'fled')
    add_event(@leaving_as == 'timed_out' ? @facts.timed_out : @facts.announcement(@player, ActionTypes.find('flee')))
  end

  # The conditions that tick this turn: everything the player has, whatever its source, and what this battle put on the
  # monster spawn. Both sides share one queue, first applied first (Alice, 2026-12-25).
  def turn_queue
    now = Time.current
    queue = [@player, @opponent].flat_map do |subject|
      evaluator = ConditionEvaluator.new(subject, now: now, sides: [@player, @opponent])
      evaluator.turn_conditions(@battle).map { |condition| [evaluator, subject, condition] }
    end
    queue.sort_by { |_, _, condition| ConditionEvaluator.turn_order(condition) }
  end

  # One event per effect that did something (stacks add up in one), then one if the condition wore off
  def tick!(evaluator, subject, condition)
    refresh_hp! # The previous condition can have changed either side
    hp = hp_now
    result = evaluator.tick_condition_for_turn_without_lock!(condition)
    refresh_hp!
    result.ticks.each do |tick|
      hp[tick.result['recipient_id']] = tick.hp_after if tick.hp_after
      add_event(@facts.tick(tick), hp: hp)
    end
    return if hp.value?(0) # Decided. A used up condition is still gone, but that isn't worth a line now

    result.expired.each { |expired| add_event(@facts.expired(subject, expired)) }
  end

  # True if the battle ended. Only one side can go down in a battle. If both are at
  # 0 HP anyway (set by hand), the player wins, but dies too.
  def finish_if_down!(won_facts = @facts.defeat(@opponent, by: @player))
    refresh_hp!
    if @opponent[:hp].zero? || @opponent.defeated?
      hp = hp_now # The client shows a new level's HP only with its new maximum, after the events
      end_battle!('won', @player)
      add_event(won_facts, hp: hp)
    elsif @player[:hp].zero?
      end_battle!('lost', @opponent)
      add_event(@facts.defeat(@player, by: @opponent))
    else
      return false
    end
    add_event(@facts.dead(@player)) if @player.dead?
    true
  end

  # Actions reload the battle, which drops its participants. Battle#end! must bring ours up to date, not other copies.
  def end_battle!(reason, winner)
    @battle.player = @player
    @battle.opponent = @opponent
    @battle.end!(reason: reason, winner: winner)
  end

  # facts: what happened, from BattleFacts
  def add_event(facts, hp: nil)
    refresh_hp! # Actions work on their own locked copies
    hp ||= hp_now
    state = { player: @player, opponent: @opponent }.transform_values do |participant|
      { hp: hp.fetch(participant.id), conditions: participant.conditions_report_in(@battle) }
    end
    @events << { facts: facts, **state }
  end

  def hp_now
    { @player.id => @player[:hp], @opponent.id => @opponent[:hp] }
  end

  def refresh_hp!
    [@player, @opponent].each { |participant| HpLedger.refresh_hp!(participant) }
  end
end
