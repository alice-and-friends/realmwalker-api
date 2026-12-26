# frozen_string_literal: true

class CreateItems < ActiveRecord::Migration[7.0]
  def change
    create_table(:items, id: false) do |t|
      t.integer :id,                            primary_key: true, auto_increment: false
      t.string :name,                           null: false, index: { unique: true }
      t.string :type,                           null: false
      t.string :icon,                           null: false
      t.boolean :stackable,                     null: false, default: false

      # Obtainability
      t.string :rarity
      t.integer :dropped_by_monsters,           array: true, default: []
      t.integer :drop_max_amount,               null: false, default: 1

      # Equipment
      t.string :weapon_ability
      t.boolean :two_handed,                    null: false, default: false
      t.integer :attack,                        default: 0, limit: 2
      t.integer :defense,                       default: 0, limit: 2
      t.string :classification_bonus
      t.integer :classification_attack_bonus,   default: 0, limit: 1
      t.integer :classification_defense_bonus,  default: 0, limit: 1
      t.float :xp_bonus,                        default: 0.0
      t.float :loot_bonus,                      default: 0.0
      t.boolean :consumable,                    null: false, default: false

      t.timestamps
    end
  end
end
