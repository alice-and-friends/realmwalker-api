# frozen_string_literal: true

# Damage types (DamageTypes::RESISTIBLE), from the columns with the same names in the monsters and items sheets
class AddImmunitiesAndResistances < ActiveRecord::Migration[7.0]
  def change
    %i[monsters items].each do |table|
      %i[immunities resistances].each { |column| add_column table, column, :string, array: true, default: [], null: false }
    end
  end
end
