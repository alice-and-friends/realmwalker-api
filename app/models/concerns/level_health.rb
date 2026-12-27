# frozen_string_literal: true

# A player's max HP follows from their level (Alice, 2026-12-26). It is stored in users.max_hp, because SQL and the
# evaluator need it, and this keeps it right whenever a save changes the level, up or down (update_columns skips it).
#
# - Level up: HP rises by as much as the maximum. Level down (a death): HP is capped at the new maximum.
# - 0 HP stays 0: a new level never revives.
module LevelHealth
  extend ActiveSupport::Concern

  BASE_MAX_HP = 100
  MAX_HP_PER_LEVEL = 20

  included do
    before_validation :set_max_hp_for_level, on: :update, if: :will_save_change_to_level?
  end

  class_methods do
    def max_hp_for_level(level)
      BASE_MAX_HP + (MAX_HP_PER_LEVEL * level)
    end
  end

  private

  # Validations run inside the save's transaction, so the lock that settling takes lasts until the new HP is saved, and
  # no other request can change HP in between. HP set in the same save is kept.
  def set_max_hp_for_level
    return unless level.to_i.positive? # Invalid, so it isn't saved

    chosen_hp = self[:hp] if will_save_change_to_hp?
    # Up to now, HP regenerated at the old rate. A caller that has settled holds the lock: just read what it wrote.
    settled_by_caller? ? HpLedger.refresh_hp!(self) : settle!
    increase = User.max_hp_for_level(level) - self[:max_hp]
    self.max_hp += increase
    new_hp = chosen_hp || self[:hp]
    new_hp += increase if chosen_hp.nil? && new_hp.positive? && increase.positive?
    self.hp = [new_hp, self[:max_hp]].min
  end
end
