# frozen_string_literal: true

# Basic HP regeneration is part of HP, not a condition (Alice, 2026-12-13). It accrues lazily in
# ConditionEvaluator: hp_regen_settled_at is when it was last settled, hp_regen_progress the fraction of
# an HP point carried over. See docs/conditions.md.
# No back-fill: existing players' regeneration clock starts at their first evaluation after this migration.
class AddHpRegeneration < ActiveRecord::Migration[7.0]
  def change
    %i[users realm_locations].each do |table|
      add_column table, :hp_regen_settled_at, :datetime
      add_column table, :hp_regen_progress, :float, default: 0.0, null: false
    end
  end
end
