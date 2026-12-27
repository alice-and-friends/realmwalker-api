# frozen_string_literal: true

class Api::V1::InventoryItemsController < Api::V1::ApiController
  before_action :find_item

  # PATCH /api/v1/inventory_items/:id
  def update
    changes = inventory_item_params
    if changes.key?(:inventory_id)
      destination = Inventory.find_by(id: changes.delete(:inventory_id))
      # Carried or stored at the player's base, never someone else's
      return render json: { error: 'That is not yours' }, status: :forbidden unless destination && own_inventory?(destination)
    end

    if @inventory_item.update(changes)
      # A moved stack joins the one that is already there
      @inventory_item = destination.take_in(@inventory_item) if destination && destination.id != @inventory_item.inventory_id
      render json: @inventory_item
    else
      render json: @inventory_item.errors, status: :unprocessable_entity
    end
  end

  private

  def inventory_item_params
    params.require(:inventory_item).permit(:id, :is_equipped, :inventory_id)
  end

  def find_item
    @inventory_item = InventoryItem.find_by(id: params[:id])
    render json: { error: 'Item not found' }, status: :not_found unless @inventory_item
    render json: { error: 'You are not the owner' }, status: :forbidden unless belongs_to_current_user
  end

  # The player's own, or their base's
  def own_inventory?(inventory)
    inventory.user_id == @current_user.id || Base.exists?(id: inventory.realm_location_id, owner: @current_user)
  end

  def belongs_to_current_user
    @inventory_item.owner == @current_user
  end
end
