# frozen_string_literal: true

# Conditions are time-based effects on a player or dungeon (poison, regeneration, ...).
# One row per active condition instance. Ticks are logged in condition_ticks.
# See docs/conditions.md.
class CreateConditions < ActiveRecord::Migration[7.0]
  def change
    create_table :conditions do |t|
      t.references :subject, polymorphic: true, type: :uuid, null: false # User or Dungeon
      t.string :key, null: false # ConditionTypes key, e.g. "poison"
      t.references :source, polymorphic: true, type: :uuid # Who caused it; nil for innate conditions
      t.references :source_action # The Action that applied it, if any
      t.string :timing, null: false, default: 'time' # 'time' now; 'turn' reserved for stun-style effects
      t.integer :hp_per_tick, null: false, default: 0 # Negative = damage, positive = healing
      t.integer :tick_interval_seconds, null: false
      t.integer :stacks, null: false, default: 1
      t.datetime :applied_at, null: false
      t.datetime :last_ticked_at
      t.datetime :next_tick_at, null: false
      t.datetime :expires_at # nil = permanent
      t.timestamps
    end
    add_index :conditions, %i[subject_type subject_id next_tick_at], name: 'index_conditions_on_subject_and_next_tick_at'
    add_index :conditions, %i[subject_type subject_id key source_type source_id],
              unique: true, name: 'index_conditions_on_subject_key_and_source'

    create_table :condition_ticks do |t|
      t.references :subject, polymorphic: true, type: :uuid, null: false
      t.references :condition # Not a foreign key: the condition row is deleted when it expires, the log is kept
      t.string :condition_key, null: false
      t.references :source, polymorphic: true, type: :uuid
      t.datetime :due_at, null: false # When the tick was due, not when it was evaluated
      t.integer :hp_before, null: false
      t.integer :hp_delta, null: false # What was actually applied, after capping
      t.integer :hp_after, null: false
      t.integer :overkill, null: false, default: 0
      t.integer :overheal, null: false, default: 0
      t.datetime :created_at, null: false
    end
    add_index :condition_ticks, %i[subject_type subject_id due_at], name: 'index_condition_ticks_on_subject_and_due_at'
  end
end
