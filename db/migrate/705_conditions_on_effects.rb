# frozen_string_literal: true

# Conditions now run effects from their condition type (docs/effects.md), so the per-instance hp_per_tick goes,
# and the tick log records every effect result. Breaking change: no production environment (Alice, 2026-12-13).
class ConditionsOnEffects < ActiveRecord::Migration[7.0]
  def up
    execute 'DELETE FROM condition_ticks'
    remove_column :conditions, :hp_per_tick

    add_column :condition_ticks, :event, :string, null: false, default: 'tick'
    add_column :condition_ticks, :effect_type, :string, null: false
    add_column :condition_ticks, :result, :jsonb, null: false, default: {}
    change_column_null :condition_ticks, :hp_before, true
    change_column_null :condition_ticks, :hp_delta, true
    change_column_null :condition_ticks, :hp_after, true
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
