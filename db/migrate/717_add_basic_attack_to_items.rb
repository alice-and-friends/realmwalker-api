# frozen_string_literal: true

# The move a weapon attacks with, a key of ActionTypes
class AddBasicAttackToItems < ActiveRecord::Migration[8.1]
  def change
    add_column :items, :basic_attack, :string
  end
end
