# frozen_string_literal: true

# The current user's battles against monster spawns. Moves are idempotent per turn number (BattleRound). See docs/battles.md.
class Api::V1::BattlesController < Api::V1::ApiController
  skip_settling_for :show # serialized_battle settles both sides

  # Dying ends the battle, so these can't change anything while dead. But if the answer to the losing move got lost, the
  # client sends the move again (or abandons) and needs the stored result, with the death in it.
  allow_while_dead :take_action, :abandon

  before_action :find_opponent, only: %i[create]
  before_action :find_battle, only: %i[show take_action abandon]

  def show
    render_battle
  end

  # Starts a battle, or returns the ongoing one against the same opponent
  def create
    return if render_ongoing_battle

    battle = Battle.start!(@current_user, @opponent)
    render json: { battle_id: battle.id }, status: :created
  rescue ActiveRecord::RecordInvalid => e
    # Two requests at once: the other one may have started the battle while this one waited for the lock
    return if render_ongoing_battle

    reason = cannot_start_reason(e.record) or raise
    render json: { error: 'cannot_start', reason: reason }, status: :unprocessable_entity
  end

  def take_action
    turn = Integer(params[:turn], exception: false)
    raise Battle::InvalidMove, 'turn must be a whole number.' if turn.nil?

    round = @battle.take_turn!(**action_intent, turn: turn)
    render json: { battle: serialized_battle, events: round.told_to(@current_user) }
  rescue Battle::InvalidMove => e
    render json: { error: 'invalid_move', message: e.message }, status: :unprocessable_entity
  rescue Battle::NotOngoing
    render json: { error: 'battle_ended', battle: serialized_battle }, status: :conflict
  rescue Battle::StaleTurn
    render json: { error: 'stale_turn', battle: serialized_battle }, status: :conflict
  end

  # Leaves the battle from outside it, by fleeing. Works even if the battle is broken (BattleEscape), so it doesn't depend
  # on anything that reads the battle's or the player's state either: not on settling, nor on serializing the battle.
  # Safe to repeat: a battle that has already ended is returned as it is.
  def abandon
    BattleEscape.flee!(@battle)
    render_battle
  rescue *BattleEscape::TEMPORARY_ERRORS
    raise
  rescue StandardError => e
    raise if Battle.ongoing.exists?(id: @battle.id)

    BattleEscape.log_failure('serializing the battle', @battle.id, [@current_user.id], e)
    render json: { ended: true, battle_id: @battle.id }
  end

  private

  # abandon must work even if settling fails. BattleEscape and serialized_battle settle what they use.
  def skip_settling?
    super || action_name == 'abandon'
  end

  def render_battle
    render json: { battle: serialized_battle }
  end

  # The battle's JSON as it is stored now, with both sides settled. Built under the lock that a round takes too, so another
  # request can't play one in between: the battle, the player and the opponent are from the same moment.
  def serialized_battle
    retried ||= false
    ConditionLocks.lock!([@battle.player, @battle.opponent]) do |locked|
      battle = @current_user.battles_as_player.find(@battle.id)
      battle.player = locked.fetch(ConditionLocks.sort_key(@battle.player))
      battle.opponent = locked.fetch(ConditionLocks.sort_key(@battle.opponent)) if @battle.opponent
      HpSettlement.settle_all([battle.player, battle.opponent])
      BattleSerializer.new(battle).as_json # Here, not in render: the lock is gone by then
    end
  rescue ActiveRecord::RecordNotFound
    raise if retried

    # The monster spawn was deleted while this waited for its lock. Now the battle is shown without an opponent.
    retried = true
    ActiveRecord::Base.connection.clear_query_cache
    @battle = @current_user.battles_as_player.find(@battle.id)
    retry
  end

  def render_ongoing_battle
    battle = Battle.ongoing_for(@current_user).first
    # BattleTimeoutWorker normally does this, but a forgotten battle must not be in the way until it runs
    battle = nil if battle && Battle.stale.exists?(battle.id) && !BattleEscape.time_out!(battle).battle_ongoing?
    return false if battle.nil?

    if battle.player_id == @current_user.id && battle.opponent_id == @opponent.id
      render json: { battle_id: battle.id }
    else
      render json: { error: 'already_in_battle', battle_id: battle.id }, status: :conflict
    end
    true
  end

  def cannot_start_reason(battle)
    if battle.errors.where(:opponent, :defeated).any? then 'opponent_defeated'
    elsif battle.errors.where(:opponent, :expired).any? then 'opponent_expired'
    elsif battle.errors.where(:opponent, :no_hp).any? then 'opponent_down'
    elsif battle.errors.where(:player, :no_hp).any? then 'player_down'
    end
  end

  def action_intent
    intent = params.require(:action_intent).permit(:action_type_key, :inventory_item_id)
    { action_type_key: intent[:action_type_key], inventory_item_id: intent[:inventory_item_id] }
  end

  def find_battle
    @battle = @current_user.battles_as_player.find_by(id: params[:id] || params[:battle_id])
    render json: { error: 'not_found' }, status: :not_found if @battle.nil?
  end

  # Only monster spawns: there is no way yet for another player to take their turn, or to agree to a battle
  def find_opponent
    type, id = params.require(:battle).permit(:opponent_type, :opponent_id).values_at(:opponent_type, :opponent_id)
    return render json: { error: 'invalid_opponent_type' }, status: :unprocessable_entity unless type == 'MonsterSpawn'

    @opponent = MonsterSpawn.find_by(id: id)
    render json: { error: 'not_found' }, status: :not_found if @opponent.nil?
  end
end
