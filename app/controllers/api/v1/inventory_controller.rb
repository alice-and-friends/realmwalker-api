# frozen_string_literal: true

class Api::V1::InventoryController < Api::V1::ApiController
  before_action :find_inventory

  def show
    render json: @current_user_inventory, serializer: InventorySerializer
  end

  def set_equipped
    item = @current_user_inventory.inventory_items.find_by(id: params[:item_id]) # Only what the player carries
    if item.nil?
      render json: { error: 'No such item' }, status: :not_found and return
    end

    if params[:equipped].to_s == 'true'
      equipped, unequip_items = @current_user.equip_item(item, force = params[:force].to_s == 'true')
      render json: {
        equipped: equipped,
        unequip_items: ActiveModelSerializers::SerializableResource.new(unequip_items, each_serializer: InventoryItemSerializer),
        inventory: ActiveModelSerializers::SerializableResource.new(@current_user_inventory, serializer: InventorySerializer),
      }
    else
      @current_user.unequip_item(item)
      render json: {
        equipped: false,
        unequip_items: ActiveModelSerializers::SerializableResource.new([item], each_serializer: InventoryItemSerializer),
        inventory: ActiveModelSerializers::SerializableResource.new(@current_user_inventory, serializer: InventorySerializer),
      }
    end
  end

  # POST /api/v1/inventory/split
  def split
    item = carried(params[:item_id]) or return
    amount = Integer(params[:amount].to_s, 10, exception: false)

    if amount && item.split!(amount)
      show
    else
      render json: { error: 'Split off at least one, and leave at least one' }, status: :unprocessable_entity
    end
  end

  # POST /api/v1/inventory/combine
  def combine
    item = carried(params[:item_id]) or return
    other = carried(params[:with_id]) or return

    if item.combine!(other)
      show
    else
      render json: { error: "Those two don't stack together" }, status: :unprocessable_entity
    end
  end

  private

  # Only what the player carries. Renders 404 for anything else.
  def carried(id)
    item = @current_user_inventory.inventory_items.find_by(id: id)
    render json: { error: 'No such item' }, status: :not_found unless item
    item
  end

  def find_inventory
    @current_user_inventory = @current_user.inventory
  end
end
