# frozen_string_literal: true

class CreateActions < ActiveRecord::Migration[7.0]
  def change
    create_table :actions do |t|
      t.references :actor, polymorphic: true, null: false
      t.references :action_type, null: false
      t.references :target, polymorphic: true
      t.references :battle
      t.integer :sequence
      t.jsonb :input_data, default: {}
      t.jsonb :result_data, default: {}
      t.datetime :executed_at
      t.timestamps
    end
  end
end
