# frozen_string_literal: true

# Action types are now defined in code (ActionTypes), so actions store a key instead of a row id.
# See docs/effects.md. No production environment: existing action rows (never written by the app,
# since outcomes were never applied before this change) are deleted rather than migrated.
class MoveActionTypesToCode < ActiveRecord::Migration[7.0]
  def up
    execute 'DELETE FROM actions'
    remove_reference :actions, :action_type, index: true
    add_column :actions, :action_type_key, :string, null: false
    add_index :actions, :action_type_key
    drop_table :action_types
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
