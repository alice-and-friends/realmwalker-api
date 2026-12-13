# frozen_string_literal: true

class CreateActionTypes < ActiveRecord::Migration[7.0]
  def change
    create_table :action_types do |t|
      t.string :key, null: false, index: { unique: true } # e.g. "drink_health_potion"
      t.string :name, null: false                         # e.g. "Drink Health Potion"
      t.text :description
      t.jsonb :effect_schemas, default: [], null: false
      t.timestamps
    end
  end
end
