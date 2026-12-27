# frozen_string_literal: true

module GameContent
  class MonsterImporter < RecordImporter
    # What is filled in here wins over '<column>_on_curve', which the sheet calculates from the level (Alice, 2026-12-26)
    FIGHT_COLUMNS = { hp: 'health', defense: 'defense', min_damage: 'damage_min', max_damage: 'damage_max' }.freeze
    COLUMNS = (
      %w[level classification description drops_gold auto_spawn spawn_time] +
      FIGHT_COLUMNS.values.flat_map { |column| ["#{column}_on_curve", column] }
    ).freeze

    private

    def model
      Monster
    end

    def required_cells
      %w[level classification description] + FIGHT_COLUMNS.values.map { |column| "#{column}_on_curve" }
    end

    def existing_records
      Monster.all
    end

    # A retired monster no longer spawns. Dungeons that already have it stay until they expire.
    def attributes(row)
      {
        name: row.name,
        description: row.text('description'),
        level: row.integer('level'),
        classification: row.one_of('classification', Monster.classifications.keys),
        drops_gold: row.boolean('drops_gold'),
        auto_spawn: row.boolean('auto_spawn') && !row.retired?,
        spawn_time: row.one_of('spawn_time', Monster.spawn_times.keys),
        **FIGHT_COLUMNS.transform_values { |column| row.integer_or_on_curve(column) },
        **abilities(row),
      }
    end

    # Without the column, the monsters keep the abilities they have
    def abilities(row)
      row.column?('abilities') ? { abilities: row.percentages('abilities') } : {}
    end

    # With the sheet's names for the numbers, so it's clear which cell to change
    def error_messages(monster, row)
      columns = FIGHT_COLUMNS.transform_values { |column| row.column_or_on_curve(column) }
      monster.errors.map do |error|
        next error.full_message unless columns.key?(error.attribute)
        next "#{columns[error.attribute]} #{error.message}" unless error.type == :above_max_damage

        "#{columns[:min_damage]} (#{monster.min_damage}) can't be higher than #{columns[:max_damage]} (#{monster.max_damage})"
      end
    end
  end
end
