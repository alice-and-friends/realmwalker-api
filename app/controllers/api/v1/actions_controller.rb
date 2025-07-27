# frozen_string_literal: true

class Api::V1::ActionsController < Api::V1::ApiController
  before_action :find_action, only: [:submit_action]
  before_action :find_battle, only: [:submit_action]

  def index
    # Returns list of available actions
    available_actions = ActionHelper.actor(@current_user).available_actions
    render json: available_actions
  end

  def submit_action
    http_status = :ok

    intended_action = Action.new(action_params.merge(actor: @current_user))
    applied_action = intended_action.resolve!.apply!

    render json: {
      battle: @battle,
      action: applied_action,
    }, user: @current_user, status: http_status
  end

  private

  def action_params
    params.require(:player_action).permit(:id, :target_id, :inventory_item_id, :battle_id)
  end

  def find_battle
    id = params[:battle_id]
    return if id.blank?

    @battle = Battle.with_preloads.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Battle##{id} not found" }, status: :not_found
  end

  def find_action
    action_id = action_params[:id]
    @action = ActionRegistry.find(action_id)
  rescue ArgumentError
    render json: { error: "Invalid action ID: #{action_id}" }, status: :unprocessable_entity
  end
end
