# frozen_string_literal: true

class CreateEvents < ActiveRecord::Migration[7.0]
  def change
    create_table :effect_resolutions do |t|
      t.string :name, null: false
      t.text :description
      t.datetime :start_at
      t.datetime :finish_at
      t.boolean :announce, null: false, default: true
      t.timestamps
    end
  end
end
