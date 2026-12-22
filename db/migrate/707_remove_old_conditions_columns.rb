# frozen_string_literal: true

# The text[] columns from before the conditions table. Nothing used them, and they hid the `conditions`
# association on users and dungeons (HasConditions). See docs/conditions.md.
class RemoveOldConditionsColumns < ActiveRecord::Migration[7.0]
  def change
    remove_column :users, :conditions, :text, array: true, default: []
    remove_column :realm_locations, :conditions, :text, array: true, default: []
  end
end
