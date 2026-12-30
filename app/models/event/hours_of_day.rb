# frozen_string_literal: true

class Event
  # The same hours every day. It can go past midnight: HoursOfDay.new(from: 21, to: 8, clock: :local)
  class HoursOfDay < Schedule
    def initialize(from:, to:, clock:)
      super(clock: clock)
      raise ArgumentError, "Not two different hours: #{from}, #{to}" unless [from, to].all?(0..23) && from != to

      @from = from
      @to = to
    end

    private

    def periods_near(date, zone)
      [date.yesterday, date, date.tomorrow].map do |day|
        last_day = @to > @from ? day : day.tomorrow
        start_of(day, zone, hour: @from)...start_of(last_day, zone, hour: @to)
      end
    end
  end
end
