# frozen_string_literal: true

# { key of a move for monsters => percent of its turns }, from the 'abilities' column of the monsters sheet
class AddAbilitiesToMonsters < ActiveRecord::Migration[7.0]
  def change
    add_column :monsters, :abilities, :jsonb, default: {}, null: false
  end
end
