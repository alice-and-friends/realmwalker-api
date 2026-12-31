# frozen_string_literal: true

# An event in GET /home. When it starts and finishes can depend on the place, so it needs the player's time zone, which
# is nil if the lookup failed.
class EventSerializer < ActiveModel::Serializer
  attributes :id, :name, :description, :start_at, :finish_at
  attribute(:active) { object.active?(timezone) }

  delegate :name, :description, to: :object

  def id
    object.key
  end

  def start_at
    object.starts_at(timezone)
  end

  def finish_at
    object.finishes_at(timezone)
  end

  private

  def timezone
    instance_options.fetch(:timezone)
  end
end
