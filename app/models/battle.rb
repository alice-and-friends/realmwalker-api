# frozen_string_literal: true

class Battle < ApplicationRecord
  belongs_to :monster, optional: true # Useful for information retrieval after the Dungeon has been deleted
  belongs_to :player, class_name: 'User'
  belongs_to :opponent, polymorphic: true # User or Dungeon
  has_many :actions, dependent: :delete_all
  alias_attribute :turns, :actions

  enum status: {
    ongoing: 'ongoing',
    completed: 'completed',
    abandoned: 'abandoned',
  }, _prefix: :battle

  validate :opponent_is_of_allowed_class, on: :create
  validate :must_fight_one_battle_at_a_time, on: :create

  before_validation :set_defaults, on: :create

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

  def must_fight_one_battle_at_a_time
    ongoing_battles = Battle.ongoing.where(player_id: player_id).or(Battle.ongoing.where(opponent: player_id)).pluck(:id)
    return if ongoing_battles.empty?

    errors.add(:player, "Cannot start battle, player is already in ongoing battle(s): #{ongoing_battles}")
  end

  def opponent_is_of_allowed_class
    return if Battle.valid_opponent_type? opponent.class.name

    errors.add(:opponent, 'class not allowed for association')
  end
end
