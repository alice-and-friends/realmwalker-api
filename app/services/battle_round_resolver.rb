# frozen_string_literal: true

# Plays one round of a battle between a player and a dungeon, under one lock (Battle#take_turn! is the way in):
#
#  1. the player's move ('skip' if a condition prevents acting)
#  2. the dungeon's reply: always an unarmed strike for now (Alice, 2026-12-25)
#  3. one turn tick: the player's conditions and what this battle put on the dungeon, first applied first
#
# After each step, and after each condition's tick, the battle ends if someone is at 0 HP. If both are (one move or tick
# that took both down), the player wins, but dies too.
# PLACEHOLDER ending: a win gives no rewards. A player at 0 HP dies in Battle#end! (Mortal). 'flee' ends the battle at once, without a reply or a tick. See docs/battles.md.
class BattleRoundResolver
  DUNGEON_ACTION = 'basic_attack' # Named "Unarmed Strike"

  # rng: makes the hit rolls reproducible
  def initialize(battle, action_type_key:, turn:, inventory_item_id: nil, rng: Random.new)
    @battle_id = battle.id
    @participants = battle.participants.compact # The opponent can be gone (a deleted dungeon)
    @action_type_key = action_type_key.to_s
    @inventory_item_id = inventory_item_id
    @turn = turn
    @rng = rng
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
    raise ArgumentError, 'only battles against a dungeon have rounds' unless @opponent.is_a?(Dungeon)

    @battle.player = @player
    @battle.opponent = @opponent
    @narrator = BattleNarrator.new(@player, @opponent)
    Battle.settle_locked!([@player, @opponent], Time.current)
    must_be_a_possible_move!
    play_steps!
    @battle.rounds.create!(turn: @turn, events: @events)
  end

  def play_steps!
    return if finish_if_down!(@narrator.already_defeated) # E.g. in another player's battle, since the last turn
    return flee! if @action_type_key == 'flee'

    player_move!
    return if finish_if_down!

    dungeon_reply!
    return if finish_if_down!

    tick_turn!
    finish_if_down!
  end

  def must_be_a_possible_move!
    raise Battle::InvalidMove, "Unknown action #{@action_type_key.inspect}." unless ActionTypes.valid?(@action_type_key)

    prevented = @player.conditions_prevent_action?(battle: @battle)
    raise Battle::InvalidMove, "You can't act this turn." if prevented && @action_type_key != 'skip'
    raise Battle::InvalidMove, 'You can only skip a turn when you are unable to act.' if !prevented && @action_type_key == 'skip'
  end

  def player_move!
    return skip!(@player, @opponent) if @action_type_key == 'skip'

    action_type = ActionTypes.find(@action_type_key)
    target = @opponent if action_type.requires_target?
    execute!(@player, action_type, target, inventory_item: inventory_item_for(action_type))
  end

  def dungeon_reply!
    return skip!(@opponent, @player) if @opponent.conditions_prevent_action?(battle: @battle)

    execute!(@opponent, ActionTypes.find(DUNGEON_ACTION), @player)
  end

  def execute!(actor, action_type, target, inventory_item: nil)
    resolver = ActionResolver.new(
      actor: actor, action_type: action_type, target: target, inventory_item: inventory_item, battle: @battle, rng_seed: @rng.rand(2**31),
    )
    resolver.execute!
    add_event(@narrator.action(actor, action_type, resolver.outcome))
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
    add_event(@narrator.cannot_act(actor))
  end

  def flee!
    @battle.actions.create!(actor: @player, target: @opponent, action_type_key: 'flee', executed_at: Time.current)
    @battle.end!(reason: 'fled')
    add_event(@narrator.flee)
  end

  # What the player has ticks here whatever its source; on the dungeon only what this battle put there. Both sides'
  # conditions take turns in one queue, first applied first, and it stops as soon as someone is at 0 HP: the rest of
  # the queue doesn't tick this turn (Alice, 2026-12-25).
  def tick_turn!
    now = Time.current
    queue = [@player, @opponent].flat_map do |subject|
      evaluator = ConditionEvaluator.new(subject, now: now)
      evaluator.turn_conditions(@battle).map { |condition| [evaluator, subject, condition] }
    end
    queue.sort_by! { |_, _, condition| ConditionEvaluator.turn_order(condition) }

    queue.each do |evaluator, subject, condition|
      refresh_hp! # The previous condition can have changed either side
      add_tick_events(subject, evaluator.tick_condition_for_turn_without_lock!(condition))
      break if anyone_down?
    end
  end

  # One event per effect that did something (stacks add up in one), then one if the condition wore off
  def add_tick_events(subject, result)
    hp = { @player.id => @player[:hp], @opponent.id => @opponent[:hp] }
    refresh_hp!
    result.ticks.each do |tick|
      hp[tick.result['recipient_id']] = tick.hp_after if tick.hp_after
      add_event(@narrator.tick(tick), hp: hp)
    end
    result.expired.each { |condition| add_event(@narrator.expired(subject, condition)) }
  end

  def anyone_down?
    refresh_hp!
    [@player, @opponent].any? { |participant| participant[:hp].zero? }
  end

  # PLACEHOLDER (see the class comment). True if the battle ended.
  def finish_if_down!(won_text = @narrator.won)
    refresh_hp!
    if @opponent[:hp].zero? || @opponent.defeated?
      end_battle!('won', @player)
      add_event(won_text)
    elsif @player[:hp].zero?
      end_battle!('lost', @opponent)
      add_event(@narrator.lost)
    else
      return false
    end
    add_event(@narrator.dead) if @player.dead?
    true
  end

  # Actions reload the battle, which drops its participants. Battle#end! must bring ours up to date, not other copies.
  def end_battle!(reason, winner)
    @battle.player = @player
    @battle.opponent = @opponent
    @battle.end!(reason: reason, winner: winner)
  end

  def add_event(text, hp: nil)
    refresh_hp! # Actions work on their own locked copies
    hp ||= { @player.id => @player[:hp], @opponent.id => @opponent[:hp] }
    state = { player: @player, opponent: @opponent }.transform_values do |participant|
      { hp: hp.fetch(participant.id), conditions: BattleReport.conditions_of(participant, @battle) }
    end
    @events << { text: text, **state }
  end

  def refresh_hp!
    [@player, @opponent].each { |participant| HpLedger.refresh_hp!(participant) }
  end
end
