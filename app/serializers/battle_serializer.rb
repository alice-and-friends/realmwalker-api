# frozen_string_literal: true

class BattleSerializer < ActiveModel::Serializer
  include BattleSerializerHelper

  attributes :id, :status, :created_at, :updated_at
  attribute :player
  attribute :opponent
  attribute :turns
  attribute :available_actions, if: :your_turn
  attribute :next_step
  attribute :your_turn

  def ongoing?
    object.battle_ongoing?
  end

  def player
    battle_participant_json(object.player)
  end

  def opponent
    battle_participant_json(object.opponent)
  end

  # def turns
  #   ActiveModelSerializers::SerializableResource.new(
  #     object.turns,
  #     each_serializer: BattleTurnSerializer,
  #     user: current_user,
  #   )
  # end

  def available_actions
    @available_actions ||= ActionHelper.actor(current_user).available_actions
  end

  def next_step
    return 'concluded' if object.battle_completed? || object.battle_abandoned?

    if your_turn
      'your_turn'
    else
      'waiting'
    end
  end

  def your_turn
    @your_turn ||= object.next_actor == current_user
  end
end
