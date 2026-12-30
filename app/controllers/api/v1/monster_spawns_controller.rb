# frozen_string_literal: true

class Api::V1::MonsterSpawnsController < Api::V1::ApiController
  skip_settling_for :show # find_monster_spawn settles the monster spawn
  before_action :geolocate
  before_action :find_monster_spawn
  before_action :location_inspected, only: %i[show]
  before_action :must_not_be_expired

  def show
    render json: @monster_spawn, serializer: MonsterSpawnSerializer, seen_from: @current_user_geolocation, user: @current_user
  end

  def search

    # Check if monster spawn is searchable right now
    if @monster_spawn.active?
      render json: ErrorResponse.new(
        message: 'Not possible on active monster spawn, try defeating any monster(s) first.',
      ), status: :conflict and return
    end

    # Check if the user has already searched this monster spawn
    return render_already_searched if @current_user.searched_monster_spawn? @monster_spawn

    # Execute on request
    loot_container = @monster_spawn.handle_search_by @current_user
    render json: {
      monster_spawn: ActiveModelSerializers::SerializableResource.new(@monster_spawn, serializer: MonsterSpawnSerializer, user: @current_user),
      loot: loot_container,
    }
  rescue MonsterSpawn::AlreadySearched # By another request at the same moment
    render_already_searched
  end

  private

  def render_already_searched
    render json: ErrorResponse.new(
      message: 'You have already searched this monster spawn.',
    ).to_h, status: :forbidden
  end

  def find_monster_spawn
    monster_spawn_id = params[:action] == 'show' ? params[:id] : params[:monster_spawn_id]
    @monster_spawn = MonsterSpawn.find_by(id: monster_spawn_id)
    render status: :not_found and return unless @monster_spawn

    HpSettlement.settle_all([@monster_spawn]) # Its HP is shown and used below
  end

  def location_inspected
    @monster_spawn.real_world_location.inspected!
  end

  def must_not_be_expired
    return unless @monster_spawn.expired?

    render json: {
      message: 'This monster spawn is no longer active (expired).',
    }, status: :gone
  end
end
