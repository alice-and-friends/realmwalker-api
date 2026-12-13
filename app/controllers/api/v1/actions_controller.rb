# frozen_string_literal: true

class Api::V1::ActionsController < Api::V1::ApiController
  before_action :find_action_type, only: [:create]
  before_action :find_target, only: [:create]
  before_action :find_inventory_item, only: [:create]
  before_action :find_battle, only: [:create]

  def index
    # Returns list of available actions
    available_actions = ActionHelper.actor(@current_user).available_actions
    render json: { available_actions: available_actions }
  end

  def create
    resolver = ActionResolver.new(
      actor: @current_user,
      action_type: @action_type,
      target: @target,
      inventory_item: @inventory_item,
      battle: @battle,
    )

    outcome = resolver.resolve!

    # Persist AFTER successful resolution
    # action = resolver.action
    # action.save!

    # Now apply domain mutations (hp, conditions, inventory, etc.)
    # resolver.apply_outcome!(outcome)

    # render json: { success: true, action_id: action.id, outcome: outcome }
    render json: { success: true }
  rescue ActionResolverError => e
    render json: { success: false, error: e.message }, status: :unprocessable_entity
  end

  private

  def action_params
    @action_params ||= params.require(:action_intent).permit(:action_type_key, :target_type, :target_id, :inventory_item_id, :battle_id)
  end

  def find_action_type
    action_type_key = action_params[:action_type_key]

    if action_type_key.blank?
      return render json: { error: 'action_type_key is required' }, status: :bad_request
    end

    @action_type = ActionType.find_by!(key: action_type_key)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Invalid action_type_key '#{action_type_key}', valid keys are: #{ActionType.pluck(:key).join(', ')}" }, status: :not_found
  end

  def find_target
    type = action_params[:target_type]
    id = action_params[:target_id]
    return if type.blank? && id.blank?

    @target = type.constantize.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Battle##{id} not found" }, status: :not_found
  end

  def find_inventory_item
    id = action_params[:inventory_item_id]
    return if id.blank?

    @inventory_item = InventoryItem.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Battle##{id} not found" }, status: :not_found
  end

  def find_battle
    id = action_params[:battle_id]
    return if id.blank?

    @battle = Battle.with_preloads.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "Battle##{id} not found" }, status: :not_found
  end
end
