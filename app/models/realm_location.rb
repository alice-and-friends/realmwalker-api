# frozen_string_literal: true

class RealmLocation < ApplicationRecord
  include Coordinates

  PLAYER_VISION_RADIUS = 10_000 # meters

  belongs_to :real_world_location
  has_one :inventory, dependent: :destroy

  # When a RealmLocation (Monster spawn) is deleted, we keep the battle records so that we can show them in player logs etc.
  # (Not dependent: :nullify, since battles.opponent_id can't be null.) Ongoing battles are abandoned first (before_destroy).
  has_many :battles, as: :opponent, dependent: nil

  validates :real_world_location_id, uniqueness: true
  validates :region, presence: true, region: true

  before_validation :set_region_and_coordinates!
  before_destroy { battles.ongoing.each(&:abandon!) }
  validates_associated :real_world_location

  delegate :inventory_items, to: :inventory

  scope :scheduled_for_expiration, -> { where.not(expiry_job_id: nil) }

  scope :player_vision_radius, lambda { |geolocation|
    near(geolocation.latitude, geolocation.longitude, PLAYER_VISION_RADIUS)
  }

  private

  def set_region_and_coordinates!
    raise 'Requires a real world location' if real_world_location.blank?

    self.region = real_world_location.region
    self.coordinates = real_world_location.coordinates
  end

  def set_timezone!
    raise 'Requires a real world location' if real_world_location.blank?

    self.timezone = real_world_location.timezone
  end
end
