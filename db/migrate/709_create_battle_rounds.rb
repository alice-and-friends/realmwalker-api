# frozen_string_literal: true

# One row per played round of a battle, with the events the API answered with. The unique turn number makes a move
# idempotent: sending an already played turn again returns the stored events instead of playing another round.
class CreateBattleRounds < ActiveRecord::Migration[7.0]
  def change
    create_table :battle_rounds do |t|
      t.references :battle, null: false, foreign_key: true, index: false # Covered by the unique index
      t.integer :turn, null: false
      t.jsonb :events, null: false, default: []
      t.timestamps
    end
    add_index :battle_rounds, %i[battle_id turn], unique: true
  end
end
