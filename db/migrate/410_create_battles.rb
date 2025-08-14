# frozen_string_literal: true

class CreateBattles < ActiveRecord::Migration[7.0]
  def change
    create_table :battles do |t|
      t.references :player, foreign_key: { to_table: :users }, null: false, type: :uuid
      t.references :opponent, polymorphic: true, null: false, type: :uuid
      t.references :winner, polymorphic: true, null: true, type: :uuid
      t.string :status, null: false

      t.timestamps
    end

    add_index :battles, :status
    add_index :battles, [:player_id, :opponent_id, :status] # Used to find all ongoing battles for a given player
    add_index :battles, [:winner_id, :opponent_id, :status] # Used to find all winners for a given dungeon
    add_index :battles, [:status, :updated_at]
  end
end
