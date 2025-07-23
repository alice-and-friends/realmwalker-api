# frozen_string_literal: true

class Battle < ApplicationRecord
  belongs_to :monster, optional: true
  belongs_to :player, class_name: 'User'
  belongs_to :opponent, polymorphic: true # User or Dungeon

  enum status: {
    ongoing: 'ongoing',
    completed: 'completed',
    abandoned: 'abandoned',
  }, _prefix: :battle

  validate :opponent_is_of_allowed_class, on: :create
  validate :must_fight_one_battle_at_a_time, on: :create
  # validate :must_have_monster, if: :dungeon?
  # before_validation :set_monster, on: :create, if: :dungeon?

  before_validation :set_defaults, on: :create
  # after_create :initiate_next_turn!

  scope :ongoing, -> { where(status: Battle.statuses[:ongoing]) }
  scope :stale, -> { ongoing.where('updated_at < ?', 1.hour.ago) }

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

  def participants
    [player, opponent]
  end

  def turns
    (turn_log || []).map do |action_data|
      Action.from_h(action_data)
    end
  end

  def last_turn
    Action.from_h(turn_log.last) unless turn_log.empty?
  end

  # Returns the participant which is expected to act next
  def next_actor
    raise errors.inspect unless valid?

    return unless battle_ongoing?

    return opponent if last_turn&.actor == player

    player # Player is the default actor. Generally only applies on the first turn.
  end

  # Returns whichever participant is not the next actor
  def next_actor_inverse
    (participants - [next_actor])[0]
  end

  def handle_new_action!(action)
    raise 'Battle is not ongoing' unless battle_ongoing?
    raise 'Not your turn' unless next_actor == action.actor
    raise 'Action not associated with this battle' unless action.battle_id = id

    action.resolve!
    action.apply!

    self.turn_log ||= []
    self.turn_log << action.attributes.merge(sequence: turns.size + 1)
    save! # Action completed

    # Check if anyone died during the turn
    if action.actor_died?
      battle_completed!
    elsif action.target_died?
      battle_completed!
    end

    action
  end

  private

  def set_defaults
    self.status = self.class.statuses[:ongoing] if status.blank?
  end

  def must_fight_one_battle_at_a_time
    ongoing_battles = Battle.ongoing.where(player_id: player_id).or(Battle.ongoing.where(opponent: player_id)).pluck(:id)
    return if ongoing_battles.empty?

    errors.add(:player, "Cannot start battle, player is already in ongoing battle(s): #{ongoing_battles}")
  end

  def opponent_is_of_allowed_class
    return if Battle.valid_opponent_type? opponent.class.name

    errors.add(:opponent, 'class not allowed for association')
  end

  # def set_monster
  #   self.monster = realm_location.monster if realm_location.present?
  # end
  #
  # def must_have_monster
  #   errors.add(:monster_id, 'can\'t be blank') if monster_id.nil?
  # end
end
