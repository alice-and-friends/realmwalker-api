# frozen_string_literal: true

# Actions outside battle, only on yourself: attacks are refused (Alice, 2026-12-26), because nothing would hit back.
# In a battle, the player acts through BattlesController (this one refuses).
class Api::V1::ActionsController < Api::V1::ApiController
  skip_settling_for :index # The list doesn't depend on HP or conditions
  before_action :find_action_type, only: [:create]
  before_action :refuse_attacks, only: [:create]
  before_action :find_target, only: [:create]
  before_action :find_inventory_item, only: [:create]

  def index
    # Returns list of available actions
    available_actions = ActionHelper.actor(@current_user).available_actions
    render json: { available_actions: available_actions.map { |action_type| ActionTypeSerializer.new(action_type).as_json } }
  end

  def create
    resolver = ActionResolver.new(
      actor: @current_user,
      action_type: @action_type,
      target: @target,
      inventory_item: @inventory_item,
    )
    action = resolver.execute!

    render json: { success: true, action_id: action.id, outcome: resolver.outcome }
  rescue ActionResolverError => e
    render json: { success: false, error: e.message }, status: :unprocessable_entity
  end

  private

  def action_params
    @action_params ||= params.require(:action_intent).permit(:action_type_key, :target_type, :target_id, :inventory_item_id)
  end

  def find_action_type
    action_type_key = action_params[:action_type_key]

    if action_type_key.blank?
      return render json: { error: 'action_type_key is required' }, status: :bad_request
    end

    @action_type = ActionTypes.find(action_type_key)
  rescue ActionTypes::UnknownActionType
    render json: { error: "Invalid action_type_key '#{action_type_key}', valid keys are: #{ActionTypes.keys.join(', ')}" }, status: :not_found
  end

  # In battle too, whatever ActionResolver finds later: the battle can end in the meantime
  def refuse_attacks
    return unless @action_type.hostile?
    return render json: { success: false, error: 'You are in a battle.' }, status: :unprocessable_entity if Battle.ongoing_for(@current_user).exists?

    render json: { success: false, error: 'not_in_battle', message: "#{@action_type.name} is only possible in battle." }, status: :unprocessable_entity
  end

  def find_target
    type = action_params[:target_type]
    id = action_params[:target_id]
    return if type.blank? && id.blank?

    unless Battle.valid_opponent_type?(type)
      return render json: { error: "Invalid target_type '#{type}'" }, status: :bad_request
    end

    @target = type.constantize.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "#{type}##{id} not found" }, status: :not_found
  end

  def find_inventory_item
    id = action_params[:inventory_item_id]
    return if id.blank?

    @inventory_item = InventoryItem.find(id)
  rescue ActiveRecord::RecordNotFound
    render json: { error: "InventoryItem##{id} not found" }, status: :not_found
  end
end
