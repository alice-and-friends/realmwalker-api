# frozen_string_literal: true

# What winning the battle gave the player (BattleRewards), so the result screen can be shown again. NULL if the battle
# isn't won, or was won before this existed.
class AddRewardsToBattles < ActiveRecord::Migration[7.0]
  def change
    add_column :battles, :rewards, :jsonb
  end
end
