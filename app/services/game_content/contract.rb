# frozen_string_literal: true

module GameContent
  # The words that game content may use, for the content workbench: action types, shops, item types and so on.
  # `rake content:contract` writes them to config/contract.json, and a test fails when that file is out of date.
  class Contract
    PATH = Rails.root.join('config/contract.json')

    # Only in the item sheet so far: the game doesn't use them yet. Add a new one here.
    SETS = %w[
      celestial demon dragon druidic fey golden knight leather mechanist nightmare prismatic relic royal sunfire void
    ].freeze
    FACTIONS = %w[druids falcon guardians knights mechanists sorcerers].freeze

    class NoWords < StandardError; end

    def initialize(action_types: ActionTypes.all)
      @action_types = action_types
    end

    # The version is a fingerprint of the rest, so nobody has to raise it by hand
    def to_json(*)
      version = Digest::SHA256.hexdigest(JSON.generate(vocabulary)).first(12)
      "#{JSON.pretty_generate({ contract_version: version, **vocabulary })}\n"
    end

    private

    # Lists are in the order of the code. It has a meaning for some, such as rarities.
    def vocabulary
      @vocabulary ||= {
        statuses: Row::STATUSES,
        classifications: Monster.classifications.keys,
        spawns: ['any_time', *Monster.spawn_times.keys, 'never'], # No spawn_time, and auto_spawn off
        rarities: Item::RARITIES,
        item_types: Item::ITEM_TYPES,
        equipment_types: Item::EQUIPMENT_TYPES,
        damage_types: DamageTypes::ALL,
        resistible_damage_types: DamageTypes::RESISTIBLE,
        action_types: @action_types.map { |definition| action_type(definition) },
        trade_offer_lists: TradeOfferImporter::SHOPS,
        weapon_abilities: Effects::DamageEffect::WEAPON_ABILITIES,
        conditions: ConditionTypes.keys,
        sets: SETS,
        factions: FACTIONS,
      }
    end

    def action_type(definition)
      {
        key: definition.key,
        name: definition.name,
        description: definition.description.text,
        effects: sentences(definition),
        targets: definition.targets,
        monster_only: definition.monster_only?,
        battle_only: definition.battle_only?,
        weapon: definition.weapon,
        item_name: definition.item_name,
      }
    end

    def sentences(definition)
      return "#{definition.description.text}." if definition.effects.empty?

      definition.effects.map { |effect| "#{sentence(effect, definition)}." }.join(' ')
    end

    def sentence(effect, definition)
      who = effect['on'] == 'target' ? 'the target' : 'the user'
      case effect['type']
      when 'damage' then damage(effect, who, definition)
      when 'heal' then "Heals #{who} by #{effect['amount']} HP"
      when 'consume_item' then "Uses up one #{definition.item_name}"
      when 'apply_condition' then "Gives #{who} #{condition(effect)}"
      when 'remove_condition' then "Removes #{effect['condition']} from #{who}"
      else
        raise NoWords, "#{definition.key}: #{self.class} has no words for the effect '#{effect['type']}'. Add them to #sentence."
      end
    end

    def damage(effect, who, definition)
      type = effect['damage_type']
      return "Deals #{effect['amount']} #{type} damage to #{who}" unless effect['amount'] == Effects::DamageEffect::FORMULA

      source =
        if effect['attack'] then "attack #{effect['attack']} and #{effect['ability']}"
        elsif definition.monster_only? then "the monster's own damage"
        else
          "the user's weapon or the monster's own damage"
        end
      "Deals #{type} damage to #{who}, worked out from #{source}"
    end

    def condition(effect)
      name = effect['condition']
      return name unless ConditionTypes.find(name).stacking == 'stack'

      stacks = effect.fetch('stacks', 1)
      "#{stacks} #{'stack'.pluralize(stacks)} of #{name}#{", up to #{effect['max_stacks']} from the same user" if effect['max_stacks']}"
    end
  end
end
