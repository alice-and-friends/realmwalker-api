# frozen_string_literal: true

module GameContent
  class MonsterImporter < RecordImporter
    COLUMNS = %w[level classification description drops_gold auto_spawn spawn_time].freeze

    private

    def model
      Monster
    end

    def required_cells
      %w[level classification description]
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
      }
    end
  end
end
