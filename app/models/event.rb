# frozen_string_literal: true

# Something that happens in the game at certain times. Everything about an event is described here, and the clock decides
# whether it is active, so nothing has to be saved or scheduled. The rest of the game never names an event. It asks what
# the active ones change: Event.effects(:spawn_rate).
#
# To add an event: describe it in DEFINITIONS, and add its icon in the client as assets/icon/event/<name>.svg, such as
# full-moon.svg. Its schedule is one of the classes in app/models/event/. Each says which clock it follows:
# - clock: :server - server time (UTC). It starts and finishes at the same moment for everyone.
# - clock: :local  - the local time of each place. It starts and finishes when the clock on the wall there says so.
#
# Effects, all optional:
# - spawn_rate: how many monsters there should be, times this. Counted per region, which can have several time zones, so
#   only for events on server time.
# - special_monster: { name:, chance: } A new monster is this one instead, by that chance. It leaves when the event is
#   over, unless it also spawns without the event (auto_spawn in the sheet).
# - growing_item: { name:, renewable_type:, chance: } What grows in renewables of that type is this item, by that chance.
# - extra_renewable_items: how many more items renewables have room for.
# The content import refuses to rename or retire the monsters and items named here (GameContent::NamesInCode).
#
# A place is anything with a time zone: a location, or the name of a zone. Without one (nil), events on local time are
# never active: that is the world as a whole, or a place whose time zone couldn't be looked up.
#
# To try an event in development, start the API and Sidekiq with FORCE_EVENTS=full_moon (separate several with commas).
class Event
  EFFECTS = %i[spawn_rate special_monster growing_item extra_renewable_items].freeze
  UPCOMING = 24.hours

  attr_reader :key, :name, :description, :schedule, :effects

  def initialize(key:, name:, description:, schedule:, effects: {})
    unknown = effects.keys - EFFECTS
    raise ArgumentError, "#{key}: unknown effects #{unknown.join(', ')}" if unknown.any?
    raise ArgumentError, "#{key}: spawn_rate needs server time" if effects.key?(:spawn_rate) && schedule.local?

    @key = key
    @name = name
    @description = description
    @schedule = schedule
    @effects = effects.freeze
  end

  DEFINITIONS = [
    new(
      key: 'full_moon',
      name: 'Full moon',
      description: 'The moon is full! Beware, traveler, for werewolves roam the lands beneath the silvered light. ' \
                   'Sages search for a cure for the were-sickness.',
      schedule: DaysOfMonth.new(13..15, clock: :server),
      effects: {
        spawn_rate: 1.2,
        special_monster: { name: 'Werewolf', chance: 0.25 },
        growing_item: { name: 'Nightshade Blossom', renewable_type: 'flower_forest', chance: 0.5 },
        extra_renewable_items: 1,
      },
    ),
    # Which monsters come out by day and by night is in the monsters sheet (spawn_time)
    new(
      key: 'night_time',
      name: 'Night time',
      description: 'As night falls, the undead rise. Brave the darkness to encounter unique monsters only found under ' \
                   "the moon's gaze. Will you prevail against the night's shadows?",
      schedule: HoursOfDay.new(from: 21, to: 8, clock: :local),
    ),
  ].index_by(&:key).freeze

  class << self
    def all
      DEFINITIONS.values
    end

    def find(key)
      DEFINITIONS.fetch(key)
    end

    def active(place = nil)
      all.select { |event| event.active?(place) }
    end

    def upcoming(place = nil)
      all.select { |event| event.upcoming?(place) }
    end

    # What the active events say about this effect, one for each event that has it
    def effects(effect, place = nil)
      raise ArgumentError, "Unknown effect #{effect}" unless EFFECTS.include?(effect)

      all.select { |event| event.effects.key?(effect) && event.active?(place) }.map { |event| event.effects[effect] }
    end

    def monster_names
      all.filter_map { |event| event.effects.dig(:special_monster, :name) }.uniq
    end

    def item_names
      all.filter_map { |event| event.effects.dig(:growing_item, :name) }.uniq
    end
  end

  def active?(place = nil, at: Time.current)
    return true if forced?

    period = schedule.period(place, at)
    period.present? && period.cover?(at)
  end

  def upcoming?(place = nil)
    starts_at = starts_at(place)
    starts_at.present? && !active?(place) && starts_at <= UPCOMING.from_now
  end

  # Of the time that is going on, or else the next one. nil for an event on local time without a place.
  def starts_at(place = nil)
    schedule.period(place, Time.current)&.begin
  end

  def finishes_at(place = nil)
    schedule.period(place, Time.current)&.end
  end

  private

  def forced?
    Rails.env.development? && ENV.fetch('FORCE_EVENTS', '').split(',').include?(key)
  end
end
