# frozen_string_literal: true

# Action types are defined in code (moved out of the action_types table on 2026-12-13, see docs/effects.md).
# All moves and numbers here are PLACEHOLDERS showing what the engine can express, not designed content.
module ActionTypes
  TARGETS = %w[enemy self self_or_ally none].freeze
  DEFAULT_HIT_CHANCES = { 'miss' => 0.1, 'crit' => 0.1 }.freeze # Placeholder; the rest is a plain hit

  class UnknownActionType < ArgumentError; end

  # weapon: for a player's basic attacks. 'required' or 'forbidden': only one of them is possible, the one
  # ActionTypes.basic_attack_of gives for what is equipped. A monster spawn has no gear, so it doesn't matter for its moves.
  # monster_only: an ability, which players don't get (Monster#abilities)
  Definition = Struct.new(:key, :name, :description, :targets, :item_name, :effects, :hit_chances,
                          :battle_only, :weapon, :monster_only, keyword_init: true,) do
    # Why this player can't use it with the gear they have equipped, nil if they can
    def gear_problem(player)
      return if weapon.nil?

      if (weapon == 'required') != player.weapon.present?
        return weapon == 'required' ? "#{name} needs a weapon. Equip one first." : "#{name} is only possible without a weapon."
      end

      usual = ActionTypes.basic_attack_of(player)
      "Your weapon can't do that. It attacks with #{usual.name}." unless usual.key == key
    end

    # The battle log doesn't name it
    def basic?
      weapon.present?
    end

    # With the player's own numbers against this opponent, before its defense. Moves with fixed numbers don't need them.
    def description_against(opponent, player:)
      range = damage_range(actor: player, target: opponent)
      range ? description_with(range) : description
    end

    # "Deals damage and poison" becomes "Deals 4-12 damage and poison". Moves with fixed numbers have them already.
    def description_with(range)
      return description if formula_effect.nil?

      first, *rest = description.parts
      TypedText.new('Deals ', [range.minmax.uniq.join('-'), formula_effect['damage_type']],
                    first[:text].delete_prefix('Deals'), *rest.map { |part| part.values_at(:text, :damage_type) },)
    end

    # What it can do to this target before its defense, nil for a move with fixed numbers
    def damage_range(actor:, target:)
      formula_effect && Effects::DamageEffect.range(formula_effect, actor: actor, target: target)
    end

    def formula_effect
      effects.find { |effect| effect['amount'] == Effects::DamageEffect::FORMULA }
    end

    def hostile?
      targets == 'enemy'
    end

    def requires_target?
      targets == 'enemy'
    end

    # No effects: the battle round itself decides what happens (BattleRoundResolver)
    def battle_only?
      battle_only.present?
    end

    def monster_only?
      monster_only.present?
    end

    def requires_item?
      item_name.present?
    end

    # One hit roll per action, only if some effect depends on it
    def rolls?
      effects.any? { |effect| effect.fetch('requires_hit') { effect.fetch('on', 'self') == 'target' && hostile? } }
    end

    def damage_types
      effects.map { |effect| effect['damage_type'] }.compact.uniq
    end

    def as_json(*)
      {
        key: key,
        name: name,
        description: description.text,
        description_parts: description.parts,
        targets: targets,
        requires_item: requires_item?,
        item_name: item_name,
        damage_types: damage_types,
      }
    end

    def validate!
      raise Effects::DefinitionError, "#{key}: targets must be one of #{TARGETS.join(', ')}" unless TARGETS.include?(targets)
      raise Effects::DefinitionError, "#{key}: needs at least one effect" if effects.empty? && !battle_only?
      unless weapon.in?([nil, 'required', 'forbidden'])
        raise Effects::DefinitionError, "#{key}: weapon must be 'required' or 'forbidden', not #{weapon.inspect}"
      end

      effects.each_with_index do |effect, index|
        Effects.validate_definition!(effect, trigger: 'on_use')
        if effect.fetch('on', 'self') == 'target' && targets == 'none'
          raise Effects::DefinitionError, "#{key}: effect ##{index} targets 'target' but the action has no target"
        end
      rescue Effects::DefinitionError => e
        raise Effects::DefinitionError, "#{key}: effect ##{index}: #{e.message}"
      end
      true
    end
  end

  # Descriptions go on the battle screen's buttons: 25 characters at most. They repeat the effects' numbers,
  # with their damage types (TypedText). One with FORMULA damage starts with "Deals damage", where the numbers go
  # (#description_with).
  RAW_DEFINITIONS = {
    # With the equipped weapon's attack and ability. Also what every monster spawn does, with its monster's damage.
    'basic_attack' => {
      name: 'Attack',
      description: TypedText.new('Deals damage'), # In battle with the numbers: #description_against
      targets: 'enemy',
      weapon: 'required',
      effects: [
        { type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, damage_type: 'bludgeoning' },
      ],
    },
    # What a weapon attacks with is the item's basic_attack, one of these or another move that needs a weapon
    # (Alice, 2026-12-31). The one above is for monsters and for weapons without a move of their own.
    'bash' => {
      name: 'Bash',
      description: TypedText.new('Deals damage'),
      targets: 'enemy',
      weapon: 'required',
      effects: [{ type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, damage_type: 'bludgeoning' }],
    },
    'slash' => {
      name: 'Slash',
      description: TypedText.new('Deals damage'),
      targets: 'enemy',
      weapon: 'required',
      effects: [{ type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, damage_type: 'slashing' }],
    },
    'stab' => {
      name: 'Stab',
      description: TypedText.new('Deals damage'),
      targets: 'enemy',
      weapon: 'required',
      effects: [{ type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, damage_type: 'piercing' }],
    },
    # Fists count as a weak weapon (Alice, 2026-12-26)
    'unarmed_strike' => {
      name: 'Unarmed Strike',
      description: TypedText.new('Deals damage'),
      targets: 'enemy',
      weapon: 'forbidden',
      effects: [
        { type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, attack: 3, ability: 'STR', damage_type: 'bludgeoning' },
      ],
    },
    # 'venom_strike' => {
    #   name: 'Venom Strike',
    #   description: TypedText.new(%w[4 piercing], ' damage and ', %w[poison poison]),
    #   targets: 'enemy',
    #   item_name: 'Poison Dagger',
    #   effects: [
    #     { type: 'damage', on: 'target', amount: 4, damage_type: 'piercing' },
    #     { type: 'apply_condition', on: 'target', condition: 'poison' },
    #   ],
    # },
    # 'blood_maledict' => {
    #   name: 'Blood Maledict',
    #   description: TypedText.new('Lose ', ['5 HP', 'necrotic'], ' to deal ', %w[12 necrotic]),
    #   targets: 'enemy',
    #   effects: [
    #     { type: 'damage', on: 'self', amount: 5, damage_type: 'necrotic' },
    #     { type: 'damage', on: 'target', amount: 12, damage_type: 'necrotic' },
    #   ],
    # },
    'health_potion' => {
      name: 'Health Potion',
      description: TypedText.new('Heals ', ['25 HP', 'healing']),
      targets: 'self_or_ally',
      item_name: 'Health Potion',
      effects: [
        { type: 'consume_item' },
        { type: 'heal', on: 'target', amount: 25 },
      ],
    },
    # 'cleanse' => {
    #   name: 'Cleanse',
    #   description: TypedText.new('Removes ', %w[poison poison]),
    #   targets: 'self',
    #   effects: [
    #     { type: 'remove_condition', condition: 'poison' },
    #   ],
    # },
    # A monster's ability: its normal damage, and one stack of poison (Alice, 2026-12-27). Which monsters have it is
    # in the monsters sheet.
    'bite_poison' => {
      name: 'Bite',
      description: TypedText.new('Deals damage and ', %w[poison poison]),
      targets: 'enemy',
      monster_only: true,
      effects: [
        { type: 'damage', on: 'target', amount: Effects::DamageEffect::FORMULA, damage_type: 'piercing' },
        { type: 'apply_condition', on: 'target', condition: 'poison', stacks: 1, max_stacks: 1 },
      ],
    },
    # Ends the battle, for now always successfully (Alice, 2026-12-25)
    'flee' => {
      name: 'Flee',
      description: TypedText.new('Ends the battle'),
      targets: 'none',
      battle_only: true,
      effects: [],
    },
    # The only possible move while a condition prevents acting, and refused otherwise
    'skip' => {
      name: 'Continue',
      description: TypedText.new("You can't act this turn"),
      targets: 'none',
      battle_only: true,
      effects: [],
    },
  }.freeze

  DEFINITIONS = RAW_DEFINITIONS.to_h do |key, raw|
    definition = Definition.new(
      key: key,
      name: raw[:name],
      description: raw[:description],
      targets: raw[:targets],
      item_name: raw[:item_name],
      effects: raw[:effects].map { |effect| effect.deep_stringify_keys.freeze }.freeze,
      hit_chances: DEFAULT_HIT_CHANCES.merge((raw[:hit_chances] || {}).stringify_keys).freeze,
      battle_only: raw.fetch(:battle_only, false),
      weapon: raw[:weapon],
      monster_only: raw.fetch(:monster_only, false),
    )
    [key, definition.freeze]
  end.freeze

  def self.all
    DEFINITIONS.values
  end

  def self.keys
    DEFINITIONS.keys
  end

  # What the abilities of a monster can be
  def self.monster_keys
    all.select(&:monster_only?).map(&:key)
  end

  def self.valid?(key)
    DEFINITIONS.key?(key.to_s)
  end

  def self.find(key)
    DEFINITIONS.fetch(key.to_s) { raise UnknownActionType, "Unknown action type: #{key.inspect}" }
  end

  # The basic attack that is possible now
  def self.basic_attack_of(actor)
    return find('basic_attack') unless actor.is_a?(User)

    weapon = actor.weapon
    return find('unarmed_strike') if weapon.nil?

    key = weapon.item.basic_attack
    find(valid?(key) && find(key).weapon == 'required' ? key : 'basic_attack')
  end

  def self.validate_all!
    all.each(&:validate!)
  end
end
