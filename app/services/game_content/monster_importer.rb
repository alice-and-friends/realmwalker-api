# frozen_string_literal: true

module GameContent
  class MonsterImporter < RecordImporter
    # The sheet calculates these from the level. What is filled in under '<column>_override' wins (Alice, 2026-12-26).
    FIGHT_COLUMNS = { hp: 'health', defense: 'defense', min_damage: 'damage_min', max_damage: 'damage_max' }.freeze
    COLUMNS = (
      %w[level classification description drops_gold auto_spawn spawn_time] +
      FIGHT_COLUMNS.values.flat_map { |column| [column, "#{column}_override"] }
    ).freeze

    private

    def model
      Monster
    end

    def required_cells
      %w[level classification description] + FIGHT_COLUMNS.values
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
        **FIGHT_COLUMNS.transform_values { |column| row.integer_with_override(column) },
      }
    end
  end
end
