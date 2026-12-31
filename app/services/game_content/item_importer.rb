# frozen_string_literal: true

module GameContent
  # drop_max_amount isn't imported, so every item drops one at a time: the client can't show stacks yet (Alice, 2026-12-26)
  class ItemImporter < RecordImporter
    COLUMNS = %w[
      draft type icon stackable weapon_ability two_handed attack defense classification_bonus classification_attack_bonus
      classification_defense_bonus xp_bonus loot_bonus rarity dropped_by_monsters
    ].freeze

    def initialize(sheet, monsters:, report:)
      super(sheet, report: report)
      @monster_sheet = monsters
    end

    def call
      @monsters = Monster.all.index_by(&:id)
      super
    end

    private

    def model
      Item
    end

    def required_cells
      %w[type icon]
    end

    def existing_records
      Item.includes(:monsters)
    end

    def attributes(row)
      {
        name: row.name,
        type: row.key('type'),
        icon: row.text('icon'),
        stackable: row.boolean('stackable'),
        weapon_ability: row.one_of('weapon_ability', User.abilities.values),
        two_handed: row.boolean('two_handed'),
        attack: small_integer(row, 'attack'),
        defense: small_integer(row, 'defense'),
        classification_bonus: row.one_of('classification_bonus', Monster.classifications.keys),
        classification_attack_bonus: small_integer(row, 'classification_attack_bonus'),
        classification_defense_bonus: small_integer(row, 'classification_defense_bonus'),
        xp_bonus: row.decimal('xp_bonus'),
        loot_bonus: row.decimal('loot_bonus'),
        rarity: row.key('rarity'),
        **optional_lists(row, 'immunities', 'resistances'),
        **(row.column?('basic_attack') ? { basic_attack: row.key('basic_attack') } : {}),
      }
    end

    def small_integer(row, column)
      row.integer(column, max: Row::MAX_SMALL_INTEGER)
    end

    def save(record, row)
      row.note("'actions' isn't imported yet") if row.text('actions')
      before = record.monsters.to_a
      after = dropped_by(row)
      record.monsters = after if before.to_set != after.to_set
      super(record, row, changed_drops(before, after))
    end

    # A retired item no longer drops. Players keep the ones they have.
    def dropped_by(row)
      ids = row.ids('dropped_by_monsters')
      unknown = ids.reject { |id| @monster_sheet.ids.include?(id) }
      row.problem("dropped_by_monsters has unknown #{'monster'.pluralize(unknown.size)} #{unknown.join(', ')}") if unknown.any?
      note_outdated_names(row, ids - unknown)

      row.retired? ? [] : @monsters.values_at(*ids).compact
    end

    # The 'monsters' column is only for reading, but it shows when ids no longer mean what they did
    def note_outdated_names(row, ids)
      return unless row.column?('monsters')

      names = row.names('monsters')
      expected = ids.map { |id| @monster_sheet.find(id).name }
      return if names.sort == expected.sort

      row.note("dropped_by_monsters means #{expected.join(', ').presence || 'no monsters'}, " \
               "but 'monsters' #{names.any? ? "says #{names.join(', ')}" : 'is empty'}. The ids count.")
    end

    def changed_drops(before, after)
      (after - before).map { |monster| "now dropped by #{monster.name}" } +
        (before - after).map { |monster| "no longer dropped by #{monster.name}" }
    end
  end
end
