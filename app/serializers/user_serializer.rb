# frozen_string_literal: true

class UserSerializer < ActiveModel::Serializer
  attributes :id, :name, :xp_level_report, :base, :preferences, :daily_reward, :ability_scores, :hp, :conditions, :dead, :death,
             :battle

  # An object, not the bare number (Regenerates#hp_report). The user must have been settled in this request.
  def hp
    object.hp_report
  end

  # HasConditions#conditions_report, for the same moment as hp
  def conditions
    object.conditions_report
  end

  # 0 HP outside battle: the client offers to respawn (Mortal)
  def dead
    object.dead?
  end

  # What the death cost, null while alive
  def death
    object.current_death
  end

  # The battle the client leads the player back to, null when they aren't in one (Battle#summary_for)
  def battle
    # take: first would add ORDER BY id, which can make PostgreSQL walk through all battles
    Battle.ongoing_for(object).take&.summary_for(object)
  end

  def base
    return nil if object.base.nil?

    {
      id: object.base.id,
      coordinates: object.base.coordinates,
    }
  end

  def daily_reward
    DailyReward.new(object).json
  end
end
