# frozen_string_literal: true

class Api::V1::NpcsController < Api::V1::ApiController
  skip_settling_for :show # Sorts its offers by what the player carries; that order may briefly be out of date
  before_action :geolocate
  before_action :find_npc, only: [:show]
  before_action :location_inspected, only: [:show]

  def show
    render json: @npc, serializer: NpcSerializer, user: @current_user, seen_from: @current_user_geolocation
  end

  private

  def find_npc
    @npc = Npc.find_by(id: params[:id])
    render json: { error: 'NPC not found' }, status: :not_found unless @npc
  end

  def location_inspected
    @npc.real_world_location.inspected!
  end
end
