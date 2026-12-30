# frozen_string_literal: true

class Event
  # Whole days, the same every month: DaysOfMonth.new(13..15, clock: :server)
  class DaysOfMonth < Schedule
    def initialize(days, clock:)
      super(clock: clock)
      raise ArgumentError, "Every month must have the days #{days}" unless days.first >= 1 && days.last.between?(days.first, 28)

      @days = days
    end

    private

    def periods_near(date, zone)
      [date, date.next_month].map do |month|
        first = month.change(day: @days.first)
        start_of(first, zone)...start_of(first + @days.count, zone)
      end
    end
  end
end
