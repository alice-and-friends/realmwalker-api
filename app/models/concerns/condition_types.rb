# frozen_string_literal: true

# Definitions of the condition types a player or dungeon can have, built on the effects engine (docs/effects.md).
# All numbers are PLACEHOLDERS for development and testing, not designed values.
#
# - effects: effect definitions grouped by trigger. on_apply / on_tick / on_expire run through the engine
#   (never roll, never crit); while_active effects are only queried (HasConditions#condition_modifier, #can_act?).
#   In condition effects 'self' is whoever has the condition and 'source' is whoever applied it.
# - stacking: what reapplying does. Decided per condition type (Alice, 2026-12-13):
#     'stack'   - same source adds stacks (up to max_stacks) and restarts the duration. Effects scale with stacks.
#     'refresh' - same source restarts the duration; stays at 1 stack. Other sources get their own instance.
#     'unique'  - one instance per subject whatever the source; reapplying only restarts the duration.
# - tick_interval_seconds / duration_seconds: real time outside battle. In battle each turn is one tick,
#   so duration / interval is also the number of turns it lasts. duration nil = permanent.
# - battle_end: what happens to a condition applied during a battle when that battle ends (Alice, 2026-12-24), for a
#   player and for a dungeon holding it: 'keep' or 'remove'. Types that omit it use DEFAULT_BATTLE_END.
#   Conditions from before the battle are not affected.
module ConditionTypes
  STACKING = %w[stack refresh unique].freeze
  BATTLE_END_RULES = %w[keep remove].freeze
  # Players carry conditions out of battle, dungeons don't
  DEFAULT_BATTLE_END = { player: 'keep', dungeon: 'remove' }.freeze

  class UnknownConditionType < ArgumentError; end

  Definition = Struct.new(:key, :name, :harmful, :stacking, :max_stacks, :tick_interval_seconds, :duration_seconds, :effects,
                          :battle_end, keyword_init: true) do
    def harmful?
      harmful
    end

    def effects_for(trigger)
      effects.fetch(trigger.to_s, [])
    end

    # 'keep' or 'remove', for the player or dungeon holding the condition
    def battle_end_rule(subject)
      battle_end.fetch(ConditionTypes.battle_side(subject))
    end

    def validate!
      raise Effects::DefinitionError, "#{key}: stacking must be one of #{STACKING.join(', ')}" unless STACKING.include?(stacking)
      raise Effects::DefinitionError, "#{key}: max_stacks must be a positive integer" unless max_stacks.is_a?(Integer) && max_stacks.positive?
      raise Effects::DefinitionError, "#{key}: only 'stack' conditions can have max_stacks > 1" if max_stacks > 1 && stacking != 'stack'
      unless tick_interval_seconds.is_a?(Integer) && tick_interval_seconds.positive?
        raise Effects::DefinitionError, "#{key}: tick_interval_seconds must be a positive integer"
      end
      unless duration_seconds.nil? || (duration_seconds.is_a?(Integer) && duration_seconds.positive?)
        raise Effects::DefinitionError, "#{key}: duration_seconds must be nil or a positive integer"
      end
      unless battle_end.is_a?(Hash) && battle_end.keys.sort == DEFAULT_BATTLE_END.keys.sort && (battle_end.values - BATTLE_END_RULES).empty?
        raise Effects::DefinitionError, "#{key}: battle_end must have the keys player and dungeon, each #{BATTLE_END_RULES.join(' or ')}"
      end

      effects.each do |trigger, list|
        raise Effects::DefinitionError, "#{key}: unknown trigger #{trigger}" unless Effects::CONDITION_TRIGGERS.include?(trigger)

        list.each_with_index do |effect, index|
          Effects.validate_definition!(effect, trigger: trigger)
        rescue Effects::DefinitionError => e
          raise Effects::DefinitionError, "#{key}: #{trigger} effect ##{index}: #{e.message}"
        end
      end
      true
    end
  end

  RAW_DEFINITIONS = {
    'poison' => {
      name: 'Poisoned',
      harmful: true,
      stacking: 'stack', # Strength is modulated by stacks (Alice, 2026-12-13)
      max_stacks: 5,
      tick_interval_seconds: 4, # Tibia baseline (Alice, 2026-12-24)
      duration_seconds: 40,
      effects: {
        on_tick: [{ type: 'damage', on: 'self', amount: 3, damage_type: 'poison' }],
      },
    },
    # BONUS regeneration on top of basic regeneration (e.g. from a potion). Basic regeneration is part of HP,
    # not a condition (Regenerates, Alice 2026-12-13). Nothing applies this one yet.
    'regeneration' => {
      name: 'Regeneration',
      harmful: false,
      stacking: 'unique',
      tick_interval_seconds: 60,
      duration_seconds: nil, # Permanent
      effects: {
        # Doesn't revive someone at 0 HP (Alice, 2026-12-13)
        on_tick: [{ type: 'heal', on: 'self', amount: 1 }],
      },
    },
    'bleeding' => {
      name: 'Bleeding',
      harmful: true,
      stacking: 'stack',
      max_stacks: 3,
      tick_interval_seconds: 60,
      duration_seconds: 5 * 60,
      effects: {
        on_tick: [{ type: 'damage', on: 'self', amount: 2, damage_type: 'slashing' }],
        while_active: [{ type: 'prevent_regeneration' }], # Stops basic regeneration (Regenerates)
      },
    },
    'sundered' => {
      name: 'Sundered',
      harmful: true,
      stacking: 'stack',
      max_stacks: 3,
      tick_interval_seconds: 60,
      duration_seconds: 5 * 60,
      effects: {
        while_active: [{ type: 'modifier', stat: 'defense', amount: -2 }],
      },
    },
    'stunned' => {
      name: 'Stunned',
      harmful: true,
      stacking: 'unique', # Like "Frightened": doubling it makes no sense
      tick_interval_seconds: 60,
      duration_seconds: 60, # One turn in battle
      battle_end: { player: 'remove', dungeon: 'remove' }, # Makes no sense outside combat (Alice, 2026-12-24)
      effects: {
        while_active: [{ type: 'prevent_action' }],
      },
    },
  }.freeze

  DEFINITIONS = RAW_DEFINITIONS.to_h do |key, raw|
    effects = raw.fetch(:effects, {}).to_h { |trigger, list| [trigger.to_s, list.map { |e| e.deep_stringify_keys.freeze }.freeze] }
    definition = Definition.new(
      key: key,
      name: raw[:name],
      harmful: raw[:harmful],
      stacking: raw[:stacking],
      max_stacks: raw.fetch(:max_stacks, 1),
      tick_interval_seconds: raw[:tick_interval_seconds],
      duration_seconds: raw[:duration_seconds],
      effects: effects.freeze,
      battle_end: raw.fetch(:battle_end, DEFAULT_BATTLE_END),
    )
    [key, definition.freeze]
  end.freeze

  # Which battle_end rule applies to whoever holds the condition
  def self.battle_side(subject)
    case subject
    when User then :player
    when Dungeon then :dungeon
    else raise ArgumentError, "no battle_end rule for #{subject.class.name}"
    end
  end

  def self.all
    DEFINITIONS.values
  end

  def self.keys
    DEFINITIONS.keys
  end

  def self.valid?(key)
    DEFINITIONS.key?(key.to_s)
  end

  def self.find(key)
    DEFINITIONS.fetch(key.to_s) { raise UnknownConditionType, "Unknown condition type: #{key.inspect}" }
  end

  # Reports a stored condition whose type no longer exists, once per key and process (it is met on every request)
  def self.report_unknown(key)
    return unless reported_unknown_keys.add?(key.to_s)

    message = "Unknown condition type #{key.inspect} on a stored condition: skipped. Was it renamed or removed?"
    Rails.logger.error(message) # SentryLogger forwards errors to Sentry
  end

  @reported_unknown_keys = Concurrent::Set.new

  def self.reported_unknown_keys
    @reported_unknown_keys
  end

  def self.validate_all!
    all.each(&:validate!)
    true
  end
end
