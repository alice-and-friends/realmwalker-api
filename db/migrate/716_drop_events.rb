# frozen_string_literal: true

# Events are described in the code since 2026-12-30 (app/models/event.rb), and the clock decides whether they are active.
# The table only held the full moon and the night. Rolling back brings it back empty.
class DropEvents < ActiveRecord::Migration[7.0]
  def change
    drop_table :events do |t|
      t.string :name, null: false
      t.text :description
      t.datetime :start_at
      t.datetime :finish_at
      t.boolean :announce, null: false, default: true
      t.timestamps
    end
  end
end
