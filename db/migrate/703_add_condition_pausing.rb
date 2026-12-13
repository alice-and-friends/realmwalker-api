# frozen_string_literal: true

# While a player is in battle their condition clock is paused and each battle turn counts as one tick.
# See docs/conditions.md.
class AddConditionPausing < ActiveRecord::Migration[7.0]
  def change
    add_column :users, :conditions_paused_at, :datetime
    add_column :realm_locations, :conditions_paused_at, :datetime
    add_column :conditions, :paused_at, :datetime
    add_column :condition_ticks, :trigger, :string, null: false, default: 'time' # 'time' or 'turn'
  end
end
