# frozen_string_literal: true

# The way out of a battle that works even if the battle is broken (Alice, 2026-12-26), from outside the battle:
# - flee!: the player leaves (POST /battles/:id/abandon)
# - time_out!: nobody has played a turn for Battle::TIMEOUT (BattleTimeoutWorker)
#
# It must never be better than fleeing, so it is fleeing: same HP, no XP or loot of its own, the monster spawn stays, and the
# carry-over rules apply. If that raises, it ends the battle in a simpler way, and then in the simplest one:
#   1. 'flee' as a move, through BattleRoundResolver
#   2. Battle#end!, without a round
#   3. end_by_force!: marks the battle as ended, then repairs whatever it can, step by step
# Each step runs in its own savepoint, so a failed one leaves nothing behind. Each failure is logged as an error (Sentry).
class BattleEscape
  # Trying again later helps with these, and a rougher ending doesn't. The whole escape is rolled back.
  TEMPORARY_ERRORS = [ActiveRecord::TransactionRollbackError, ActiveRecord::LockWaitTimeout, ActiveRecord::QueryCanceled,
                      ActiveRecord::ConnectionNotEstablished].freeze

  MAX_ATTEMPTS = 3

  class StillOngoing < StandardError; end

  # Both return the battle, reloaded. One that has already ended is returned as it is.
  def self.flee!(battle)
    new(battle).end!
  end

  # Does nothing if a turn was played in the meantime
  def self.time_out!(battle)
    new(battle, timed_out: true).end!
  end

  def self.log_failure(step, battle_id, user_ids, error)
    Rails.logger.error "Leaving battle ##{battle_id} (user #{user_ids.join(', ')}): #{step} failed. " \
                       "#{error.class}: #{error.message.truncate(500)} at #{error.backtrace&.first}"
  end

  def initialize(battle, timed_out: false)
    @battle_id = battle.id
    @timed_out = timed_out
  end

  # The steps lock the sources of conditions after the battle, out of order (ConditionLocks). A turn played at the same
  # moment can then cause a deadlock, which PostgreSQL ends by refusing one of the two.
  def end!
    attempts ||= 0
    Battle.transaction do
      lock!
      end_locked! if @timed_out ? Battle.stale.exists?(@battle_id) : @battle.battle_ongoing?
    end
    Battle.find(@battle_id)
  rescue ActiveRecord::Deadlocked
    raise if (attempts += 1) >= MAX_ATTEMPTS || Battle.connection.transaction_open?

    retry
  end

  private

  # In the order of ConditionLocks, but without reading any condition: one of those may be what is broken
  def lock!
    battle = Battle.find(@battle_id)
    @monster_spawn = RealmLocation.lock.find_by(id: battle.opponent_id) unless battle.opponent_type == User.polymorphic_name
    @users = User.where(id: user_ids(battle)).order(:id).lock.to_a
    @battle = Battle.lock.find(@battle_id)
    ActiveRecord::Base.connection.clear_query_cache # See ConditionLocks.lock_sorted
  end

  def user_ids(battle)
    [battle.player_id, (battle.opponent_id if battle.opponent_type == User.polymorphic_name)].compact
  end

  def end_locked!
    return if @monster_spawn.is_a?(MonsterSpawn) && attempt('flee') { flee_as_a_move! }
    return if attempt('Battle#end!') { must_have_ended { Battle.find(@battle_id).end!(reason: reason) } }

    end_by_force!
  end

  def flee_as_a_move!
    must_have_ended do
      battle = Battle.find(@battle_id)
      BattleRoundResolver.new(battle, action_type_key: 'flee', turn: battle.next_turn, leaving_as: @timed_out ? 'timed_out' : 'fled').play!
    end
  end

  def must_have_ended
    yield
    raise StillOngoing, 'it is still ongoing' if Battle.ongoing.exists?(@battle_id)
  end

  def reason
    @timed_out ? 'timed_out' : 'abandoned'
  end

  # --- The last resort. Only the first statement has to work; it depends on nothing but the battle's own row.

  # rubocop:disable Rails/SkipsModelValidations
  def end_by_force!
    now = Time.current
    down = @users.select { |user| user[:hp].to_i.zero? } # Before the clocks resume, as in Battle#end!
    @battle.update_columns(status: @timed_out ? 'completed' : 'abandoned', end_reason: reason, ended_at: now, updated_at: now)

    @users.each { |user| release_user!(user, now) }
    release_monster_spawn!(now) if @monster_spawn
    down.each { |user| attempt("the death of user #{user.id}") { user.die_without_lock!(battle: @battle, monster_spawn: @monster_spawn) } }
    attempt('defeating the monster spawn') { @monster_spawn.defeated_if_down! } if @monster_spawn.is_a?(MonsterSpawn)
  end

  def release_user!(user, now)
    together = attempt("the conditions of user #{user.id}") do
      @battle.release_conditions_of!(user, now)
      user.resume_conditions_without_lock!(now)
    end
    return if together

    user.reload # The savepoint undid the rows, not this object
    # One by one, so a broken condition doesn't take the others with it
    user.conditions.where(battle_id: @battle_id).order(:id).to_a.each do |condition|
      attempt("releasing condition #{condition.id}") { @battle.release_condition!(user, condition, now) }
    end
    user.conditions.paused.order(:id).to_a.each do |condition|
      # One that fails stays paused: running, it could make settling fail or never end, on every request
      attempt("resuming condition #{condition.id}") do
        condition.resume!(now)
        condition.save!
      end
    end
    user.update_columns(conditions_paused_at: nil, hp_regen_settled_at: now)
  end

  def release_monster_spawn!(now)
    return if attempt('the conditions of the monster spawn') { @battle.release_conditions_of!(@monster_spawn, now) }

    # The default rule for a monster spawn: what a battle put on it goes when that battle ends
    Condition.where(subject: @monster_spawn, battle_id: @battle_id).delete_all
  end
  # rubocop:enable Rails/SkipsModelValidations

  # True if the block worked. If not, what it wrote is undone and the error is logged.
  def attempt(step, &block)
    Battle.transaction(requires_new: true, &block)
    true
  rescue *TEMPORARY_ERRORS
    raise
  rescue StandardError, ScriptError, SystemStackError => e
    self.class.log_failure(step, @battle_id, @users.map(&:id), e)
    false
  end
end
