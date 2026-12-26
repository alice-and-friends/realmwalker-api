# frozen_string_literal: true

class Api::V1::DungeonsController < Api::V1::ApiController
  skip_settling_for :show # find_dungeon settles the dungeon
  before_action :geolocate
  before_action :find_dungeon
  before_action :location_inspected, only: %i[show]
  before_action :must_not_be_expired

  def show
    render json: @dungeon, serializer: DungeonSerializer, seen_from: @current_user_geolocation, user: @current_user
  end

  def search

    # Check if dungeon is searchable right now
    if @dungeon.active?
      render json: ErrorResponse.new(
        message: 'Not possible on active dungeon, try defeating any monster(s) first.',
      ), status: :conflict and return
    end

    # Check if the user has already searched this dungeon
    return render_already_searched if @current_user.searched_dungeon? @dungeon

    # Execute on request
    loot_container = @dungeon.handle_search_by @current_user
    render json: {
      dungeon: ActiveModelSerializers::SerializableResource.new(@dungeon, serializer: DungeonSerializer, user: @current_user),
      loot: loot_container,
    }
  rescue Dungeon::AlreadySearched # By another request at the same moment
    render_already_searched
  end

  private

  def render_already_searched
    render json: ErrorResponse.new(
      message: 'You have already searched this dungeon.',
    ).to_h, status: :forbidden
  end

  def find_dungeon
    dungeon_id = params[:action] == 'show' ? params[:id] : params[:dungeon_id]
    @dungeon = Dungeon.find_by(id: dungeon_id)
    render status: :not_found and return unless @dungeon

    HpSettlement.settle_all([@dungeon]) # Its HP is shown and used below
  end

  def location_inspected
    @dungeon.real_world_location.inspected!
  end

  def must_not_be_expired
    return unless @dungeon.expired?

    render json: {
      message: 'This dungeon is no longer active (expired).',
    }, status: :gone
  end
end
