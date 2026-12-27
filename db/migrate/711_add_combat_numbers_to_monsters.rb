# frozen_string_literal: true

# Monsters get their own HP, defense and damage, players get max HP from their level (LevelHealth), and living dungeons
# get their monster's HP. Everyone keeps the same share of their HP, also in the middle of a battle.
# From then on the sheet decides the monsters' numbers (GameContent::MonsterImporter).
class AddCombatNumbersToMonsters < ActiveRecord::Migration[7.0]
  NUMBERS = %i[hp defense min_damage max_damage].freeze

  def up
    NUMBERS.each { |column| add_column :monsters, column, :integer }
    each_monster_level do |level|
      average = [(8 * ((level / 5.0)**1.23)).round, 2].max # round: halves up
      { hp: 10 * level, defense: (level + 1) / 5, min_damage: (average / 2.0).round, max_damage: (average * 1.5).round }
    end
    NUMBERS.each { |column| change_column_null :monsters, column, false }

    set_max_hp('users', '100 + 20 * COALESCE(users.level, 1)')
    set_max_hp('realm_locations', 'monsters.hp', from: 'monsters', where: dungeons_with_monster)
  end

  # Back to 100 HP for every player, and the formula Monster#hp had
  def down
    each_monster_level { |level| { hp: ((level * 1.5)**1.367).floor + 7 } }
    set_max_hp('users', '100')
    set_max_hp('realm_locations', 'monsters.hp', from: 'monsters', where: dungeons_with_monster)

    NUMBERS.each { |column| remove_column :monsters, column }
  end

  private

  def each_monster_level
    select_values('SELECT DISTINCT level FROM monsters').each do |level|
      assignments = yield(level).map { |column, value| "#{column} = #{value}" }.join(', ')
      execute "UPDATE monsters SET #{assignments} WHERE level = #{level}"
    end
  end

  def dungeons_with_monster
    "realm_locations.type = 'Dungeon' AND monsters.id = realm_locations.monster_id"
  end

  # 0 HP stays 0, and whoever is alive keeps at least 1. Without a usable HP or maximum there is no share to keep, so full
  # HP. HP is numeric in the division, or it would be a whole number.
  def set_max_hp(table, new_max, from: nil, where: 'TRUE')
    execute <<~SQL.squish
      UPDATE #{table}
      SET max_hp = #{new_max},
          hp = CASE
            WHEN #{table}.hp <= 0 THEN 0
            WHEN #{table}.hp IS NULL OR COALESCE(#{table}.max_hp, 0) <= 0 THEN #{new_max}
            ELSE LEAST(GREATEST(ROUND(#{table}.hp::numeric * (#{new_max}) / #{table}.max_hp), 1), #{new_max})
          END
      #{"FROM #{from}" if from}
      WHERE #{where}
    SQL
  end
end
