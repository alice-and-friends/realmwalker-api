# frozen_string_literal: true

class Api::V1::HomeController < Api::V1::ApiController
  skip_settling_for :home
  before_action :geolocate

  def home
    render json: {
      server_time: Time.now.utc,
      events: events,
      locations: realm_locations,
    }
  end

  private

  def events
    timezone = player_timezone
    {
      events_timezone: timezone || 'error',
      active: Event.active(timezone).map { |event| event_json(event, timezone) },
      upcoming: Event.upcoming(timezone).map { |event| event_json(event, timezone) },
    }
  end

  # nil if the lookup failed. The events on server time are still there then.
  def player_timezone
    DateTimeHelper.timezone_at_coordinates(@current_user_geolocation.latitude, @current_user_geolocation.longitude)
  rescue StandardError => e
    Rails.logger.error(e)
    nil
  end

  def event_json(event, timezone)
    {
      id: event.key,
      name: event.name,
      description: event.description,
      start_at: event.starts_at(timezone),
      finish_at: event.finishes_at(timezone),
      active: event.active?(timezone),
    }
  end

  def realm_locations
    # Activate the area around the player (spawn monsters and such)
    ActivePlayerArea.activate(@current_user_geolocation)

    # Get common locations (visible to all players)
    locations = RealmLocation.where.not(type: %w[Npc MonsterSpawn]).player_vision_radius(@current_user_geolocation) +
                Npc.player_vision_radius(@current_user_geolocation).with_spook_status +
                MonsterSpawn.where.not(status: MonsterSpawn.statuses[:expired]).player_vision_radius(@current_user_geolocation)

    # Get personal locations (visible to this player)
    locations << @current_user.base if @current_user.base.present?

    # Mark locations as seen
    LocationRelevanceWorker.perform_async(
      locations.pluck(:real_world_location_id),
      RealWorldLocation.relevance_grades[:seen],
    )

    ActiveModelSerializers::SerializableResource.new(locations, each_serializer: RealmLocationSerializer)
  end
end
