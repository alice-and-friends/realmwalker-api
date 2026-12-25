# frozen_string_literal: true

class UserSerializer < ActiveModel::Serializer
  attributes :id, :name, :xp_level_report, :base, :preferences, :daily_reward, :ability_scores, :hp, :conditions

  # An object, not the bare number (Regenerates#hp_report). The user must have been settled in this request.
  def hp
    object.hp_report
  end

  # HasConditions#conditions_report, for the same moment as hp
  def conditions
    object.conditions_report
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
