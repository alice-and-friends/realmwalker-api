# frozen_string_literal: true

# conditions.battle_id: the battle a condition was applied in, while that battle is ongoing. When it ends, the
# condition type's battle_end rule decides whether the condition stays (battle_id is cleared) or goes. See docs/conditions.md.
# The unique index is split in two, so a monster can have a player's poison from before the battle (real time) next to
# the same player's poison from the battle (that battle's turns).
class AddBattleToConditions < ActiveRecord::Migration[7.0]
  SAME_CONDITION = %i[subject_type subject_id key source_type source_id].freeze

  def change
    add_reference :conditions, :battle, null: true, index: true, foreign_key: { on_delete: :nullify }
    remove_index :conditions, SAME_CONDITION, unique: true, name: 'index_conditions_on_subject_key_and_source'
    add_index :conditions, SAME_CONDITION, unique: true, where: 'battle_id IS NULL', name: 'index_conditions_on_subject_key_and_source'
    add_index :conditions, SAME_CONDITION + [:battle_id], unique: true, where: 'battle_id IS NOT NULL',
                                                          name: 'index_conditions_on_subject_key_source_and_battle'

    add_column :battles, :end_reason, :string
    add_column :battles, :ended_at, :datetime
  end
end
