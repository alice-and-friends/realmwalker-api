# frozen_string_literal: true

# Keys of moves for monsters, from the 'abilities' column of the monsters sheet
class AddAbilitiesToMonsters < ActiveRecord::Migration[7.0]
  def change
    add_column :monsters, :abilities, :string, array: true, default: [], null: false
  end
end
