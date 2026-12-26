# frozen_string_literal: true

# A fight between a player and an opponent (a dungeon, or another player). Start one with Battle.start! and end it with
# end! or abandon!: they pause and resume the players' condition clocks and decide which conditions are carried out of
# the battle. Setting the status directly skips that and leaves the player paused. See docs/conditions.md.
class Battle < ApplicationRecord
  END_REASONS = %w[won lost died fled timed_out abandoned].freeze # 'died' is unused for now
  TIMEOUT = 60.minutes # Alice, 2026-12-26. See BattleEscape

  class NotOngoing < StandardError; end
  class StaleTurn < StandardError; end # Not the next turn
  class InvalidMove < StandardError; end # The message is for the player

  belongs_to :monster, optional: true # Useful for information retrieval after the Dungeon has been deleted
  belongs_to :player, class_name: 'User'
  belongs_to :opponent, polymorphic: true # User or Dungeon
  belongs_to :winner, polymorphic: true, optional: true
  has_many :actions, dependent: :delete_all
  has_many :rounds, class_name: 'BattleRound', dependent: :delete_all
  has_many :conditions, dependent: nil # Applied in this battle, while it's ongoing. Battle#end! releases them
  alias_attribute :turns, :actions

  enum status: {
    ongoing: 'ongoing',
    completed: 'completed',
    abandoned: 'abandoned',
  }, _prefix: :battle

  validate :opponent_is_of_allowed_class, on: :create
  validate :must_fight_one_battle_at_a_time, on: :create
  validate :must_fight_someone_else, on: :create
  validate :must_have_living_participants, on: :create
  validate :must_have_active_opponent, on: :create
  validates :end_reason, inclusion: { in: END_REASONS }, allow_nil: true

  before_validation :set_defaults, on: :create
  before_destroy(prepend: true) { abandon! if Battle.ongoing.exists?(id: id) } # Or its players would stay paused

  scope :ongoing, -> { where(status: Battle.statuses[:ongoing]) }
  # A player can be on either side (PvP)
  scope :ongoing_for, lambda { |user|
    ongoing.where(player_id: user.id).or(ongoing.where(opponent_type: User.polymorphic_name, opponent_id: user.id))
  }
  # Nobody has played a turn for TIMEOUT, counted from the start or the last round: each round touches the battle, and
  # nothing else does (not reading it, nor a condition)
  scope :stale, -> { ongoing.where('battles.updated_at < ?', TIMEOUT.ago) }

  def self.with_preloads
    includes(
      :opponent,
      :player,
      player: {
        inventory: {
          inventory_items: :item,
        },
      },
    )
  end

  def self.valid_opponent_type?(type)
    type.in? %w[User Dungeon]
  end

  # Starts a battle: settles both sides and pauses the players' condition clocks (a dungeon's keeps running).
  # Raises ActiveRecord::RecordInvalid if either side is at 0 HP, the opponent is a defeated dungeon, or a player in it
  # is already in an ongoing battle.
  def self.start!(player, opponent)
    raise ArgumentError, "can't battle a #{opponent.class.name}" unless valid_opponent_type?(opponent.class.name)

    now = Time.current
    battle = ConditionLocks.lock!([player, opponent]) do |locked|
      locked_player, locked_opponent = [player, opponent].map { |participant| locked.fetch(ConditionLocks.sort_key(participant)) }
      settle_locked!([locked_player, locked_opponent], now)
      created = create!(player: locked_player, opponent: locked_opponent)
      created.players.each { |user| user.pause_conditions_without_lock!(now) }
      player.sync_from_locked!(locked_player)
      opponent.sync_from_locked!(locked_opponent)
      created
    end
    # Keep the caller's own objects, so end! brings those up to date too
    battle.player = player
    battle.opponent = opponent
    battle
  end

  # Settles locked participants. One's conditions can change the other's HP (a 'source' effect), so HP is read again.
  def self.settle_locked!(locked_participants, now)
    locked_participants.each do |participant|
      HpLedger.refresh_hp!(participant)
      ConditionEvaluator.new(participant, now: now).evaluate_without_lock!
    end
    locked_participants.each { |participant| HpLedger.refresh_hp!(participant) }
  end

  # Plays one round: the player's move, the dungeon's reply and the turn tick (BattleRoundResolver). Returns the
  # BattleRound. Playing a turn again returns the stored round and changes nothing.
  # Raises InvalidMove, StaleTurn (not the next turn) or NotOngoing.
  def take_turn!(action_type_key:, turn:, inventory_item_id: nil, rng: Random.new)
    BattleRoundResolver.new(
      self, action_type_key: action_type_key, inventory_item_id: inventory_item_id, turn: turn, rng: rng,
    ).play!
  end

  # What this participant needs to find the battle again, or to leave it without opening it. The client shows this
  # before anything else, on every start, so it must not fail on a broken battle: then only the id is there.
  def summary_for(user)
    other = player_id == user.id ? opponent : player
    raise ActiveRecord::RecordNotFound, 'the opponent is gone' if other.nil?

    dungeon = other.is_a?(Dungeon)
    { id: id, opponent_type: dungeon ? 'dungeon' : 'user', opponent_id: other.id, opponent_name: other.name, opponent_icon: (other.icon if dungeon) }
  rescue StandardError => e
    Rails.logger.error "Battle ##{id} (user #{user.id}): can't read the opponent. #{e.class}: #{e.message.truncate(500)}"
    { id: id, opponent_type: nil, opponent_id: nil, opponent_name: nil, opponent_icon: nil }
  end

  def next_turn
    rounds.maximum(:turn).to_i + 1
  end

  # Ends the battle, whatever the reason: applies the battle_end rule of every condition applied in it, then
  # resumes the players' condition clocks. Conditions from before the battle just resume.
  def end!(reason:, winner: nil)
    reason = reason.to_s
    raise ArgumentError, "unknown end reason #{reason.inspect}, valid reasons are: #{END_REASONS.join(', ')}" unless reason.in?(END_REASONS)
    raise ArgumentError, 'the winner must be a participant' unless winner.nil? || participants.include?(winner)

    now = Time.current
    callers_participants = participants.compact # The opponent can be gone (a deleted dungeon)
    ConditionLocks.lock!(callers_participants) do |locked|
      # Participants first, then the battle: the same order as an action, which locks them before it writes to the battle
      battle = Battle.lock.find(id)
      raise NotOngoing, "battle ##{id} has already ended" unless battle.battle_ongoing?

      locked_participants = callers_participants.map { |participant| locked.fetch(ConditionLocks.sort_key(participant)) }
      # Before the clocks resume: a tick that comes due then is a death outside battle (HpLedger)
      down = locked_participants.grep(User).select { |user| user[:hp].zero? }
      locked_participants.each { |participant| battle.release_conditions_of!(participant, now) }
      locked_participants.grep(User).each { |user| user.resume_conditions_without_lock!(now) }

      battle.assign_attributes(
        rewards: battle.grant_rewards!(reason, winner, locked_participants),
        status: reason == 'abandoned' ? 'abandoned' : 'completed',
        end_reason: reason,
        ended_at: now,
        winner_type: winner&.class&.polymorphic_name,
        winner_id: winner&.id,
      )
      battle.save!(validate: false) # The opponent may no longer exist; everything set here is checked above
      # Whatever the reason the battle ended, a player at 0 HP is dead now (Mortal)
      down.each { |user| user.die_without_lock!(battle: battle, dungeon: locked_participants.grep(Dungeon).first) }
      # Normally HpLedger has done this already, but not if the HP was set to 0 some other way
      locked_participants.grep(Dungeon).each { |dungeon| reason == 'won' && winner == player ? dungeon.defeated_by_win! : dungeon.defeated_if_down! }

      locked_participants.each { |participant| HpLedger.refresh_hp!(participant) }
      callers_participants.zip(locked_participants) { |participant, copy| participant.sync_from_locked!(copy) }
    end
    reload
  end

  # Pays for a win against a dungeon and returns what to store in `rewards`, nil if there is nothing to pay for.
  # For end!, which holds the locks and runs once per battle.
  def grant_rewards!(reason, winner, locked_participants)
    dungeon = locked_participants.grep(Dungeon).first
    return unless reason == 'won' && dungeon && winner == player

    BattleRewards.new(self, player: locked_participants.grep(User).first, dungeon: dungeon).grant!
  end

  # What the player's death in this battle cost, nil if they survived it
  def death
    Action.deaths_of(player).find_by(battle_id: id)&.death_summary
  end

  # Cleans up a battle that nobody will finish. Players use 'flee' instead, or BattleEscape from outside the battle.
  def abandon!
    end!(reason: 'abandoned')
  end

  # Applies the battle_end rule to the conditions this participant got in this battle. The caller holds its lock.
  # Removed ones are just deleted (no on_expire); their ticks stay in the log.
  def release_conditions_of!(participant, now)
    participant.conditions.where(battle_id: id).order(:id).each { |condition| release_condition!(participant, condition, now) }
  end

  def release_condition!(participant, condition, now)
    return condition.destroy! if condition.battle_end_rule == 'remove'

    condition.resume!(now) unless participant.conditions_paused? # A dungeon: real time from now on
    existing = same_condition_outside_battle(participant, condition)
    # One that does nothing (Condition#usable?) must not swallow one that does
    return condition.destroy! if existing && !condition.usable?
    existing = nil if existing && !existing.usable? && existing.destroy!

    existing ? existing.absorb!(condition, now) : condition.update!(battle: nil)
  end

  # The participants with a condition clock that stands still during the battle
  def players
    participants.grep(User)
  end

  def participants
    [player, opponent]
  end

  def participant_ids
    [player_id, opponent_id]
  end

  def participant?(identity)
    if identity.respond_to?(:id)
      participant_ids.include? identity.id
    else
      participant_ids.include? identity
    end
  end

  # Returns the participant which is expected to act next (if any)
  def next_actor
    return nil unless battle_ongoing?

    return opponent if actions.last&.actor == player

    player # Player is the default actor. Generally only applies on the first turn.
  end

  # Returns whichever participant is not the next actor
  def next_actor_inverse
    (participants - [next_actor])[0]
  end

  def accept_action_from?(requester)
    requester == next_actor
  end

  private

  def set_defaults
    self.status = self.class.statuses[:ongoing] if status.blank?
  end

  # Holds for a player who is the opponent (PvP) too: a player has one condition clock, so one battle at a time
  def must_fight_one_battle_at_a_time
    { player: player, opponent: opponent }.each do |role, participant|
      next unless participant.is_a?(User)

      ongoing_battles = Battle.ongoing_for(participant).pluck(:id)
      next if ongoing_battles.empty?

      errors.add(role, "Cannot start battle, player is already in ongoing battle(s): #{ongoing_battles}")
    end
  end

  def must_fight_someone_else
    errors.add(:opponent, "can't be the player") if player.present? && player == opponent
  end

  # Raw column: Battle.start! has settled both sides
  def must_have_living_participants
    { player: player, opponent: opponent }.each do |role, participant|
      next unless participant.respond_to?(:max_hp)

      errors.add(role, :no_hp, message: 'has no HP left') if participant[:hp]&.zero?
    end
  end

  def must_have_active_opponent
    return unless opponent.is_a?(Dungeon)

    errors.add(:opponent, :defeated, message: 'is already defeated') if opponent.defeated?
    errors.add(:opponent, :expired, message: 'has expired') if opponent.expired?
  end

  # A condition from before the battle that this one would duplicate once it leaves the battle
  def same_condition_outside_battle(participant, condition)
    scope = participant.conditions.where(battle_id: nil, key: condition.key)
    return scope.order(:id).first if condition.known_type? && condition.definition.stacking == 'unique'

    scope.find_by(source_type: condition.source_type, source_id: condition.source_id)
  end

  def opponent_is_of_allowed_class
    return if Battle.valid_opponent_type? opponent.class.name

    errors.add(:opponent, 'class not allowed for association')
  end
end
