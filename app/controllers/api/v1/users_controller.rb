# frozen_string_literal: true

class Api::V1::UsersController < Api::V1::ApiController
  skip_settling_for :experience_table
  allow_while_dead :update, :update_preference # Account and settings, not gameplay
  allow_while_dead :respawn

  def me
    render json: @current_user
  end

  def update
    if @current_user.update(user_params)
      render json: @current_user
    else
      render json: @current_user.errors, status: :unprocessable_entity
    end
  end

  def update_preference
    # Convert parameters to a hash and merge with existing preferences to retain other preferences
    updated_preferences = @current_user.preferences.merge(preference_params.to_h)

    if @current_user.update(preferences: updated_preferences)
      render json: @current_user.preferences
    else
      render json: @current_user.errors, status: :unprocessable_entity
    end
  end

  # TODO: Consider caching for this API endpoint
  def experience_table
    xp_table = []
    # Index 0 will correspond to level 1 and so forth
    100.times do |i|
      xp_table << User.total_xp_needed_for_level(i + 1)
    end

    render json: xp_table
  end

  def improve_ability
    ability_key = params[:ability]
    unless User.abilities.value?(ability_key)
      return render status: :unprocessable_entity, json: { error: "'#{ability_key}' is not a valid ability" }
    end

    render json: @current_user.improve_ability!(ability_key)
  rescue ActiveRecord::RecordInvalid => e # No points left to spend
    render status: :unprocessable_entity, json: { error: e.message }
  end

  # Safe to repeat: someone who is alive is returned as they are
  def respawn
    render json: @current_user.respawn!
  rescue Mortal::InBattle
    render json: { error: 'in_battle' }, status: :conflict
  end

  private

  def user_params
    params.require(:user).permit(:display_name)
  end

  def preference_params
    params.require(:preferences).permit(:sound, :music, :developer, :item_frames, :monster_spawn_levels)
  end
end
