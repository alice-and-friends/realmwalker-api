# frozen_string_literal: true

class Event
  # When an event happens. A subclass says when, with periods_near(date, zone): the periods around that date, in order,
  # with at least one that finishes later than the date.
  #
  # Periods are made from dates and hours in the zone (zone.local), never by adding hours, so they keep to the clock on
  # the wall when it goes forward or back.
  class Schedule
    CLOCKS = %i[server local].freeze
    SERVER_ZONE = ActiveSupport::TimeZone['UTC']

    def initialize(clock:)
      raise ArgumentError, "Unknown clock #{clock.inspect}, use one of #{CLOCKS.join(', ')}" unless CLOCKS.include?(clock)

      @clock = clock
    end

    def local?
      @clock == :local
    end

    # The period that is going on at that time, or else the next one. The end isn't part of it.
    def period(place, time)
      zone = zone_of(place)
      return if zone.nil?

      periods_near(time.in_time_zone(zone).to_date, zone).find { |period| period.end > time }
    end

    private

    def zone_of(place)
      return SERVER_ZONE unless local?

      name = place.respond_to?(:timezone) ? place.timezone : place
      return if name.blank?

      ActiveSupport::TimeZone[name] || raise(ArgumentError, "Unknown time zone #{name}")
    end

    def start_of(date, zone, hour: 0)
      zone.local(date.year, date.month, date.day, hour)
    end
  end
end
