# frozen_string_literal: true

# Death and respawning for players (Alice, 2026-12-25, inspired by Tibia). See docs/death.md.
#
# Dead means 0 HP outside battle. Nothing regenerates at 0 HP, so a dead player stays dead until respawn!.
# Each death is one row in `actions` (key Action::DEATH) with what it cost in result_data.
#
# There are two ways to die, and each penalises a death once, because it only acts when HP goes from above 0 to 0,
# or when a battle ends, under the player's lock:
# - outside battle: HpLedger#apply!, which writes every HP change
# - in battle: Battle#end!. Until then a player at 0 HP isn't dead yet.
module Mortal
  extend ActiveSupport::Concern

  class InBattle < StandardError; end

  # Decided by Alice (2026-12-25): respawning clears harmful conditions, so poison can't kill you straight away again
  RESPAWN_CLEARS_HARMFUL_CONDITIONS = true
  # Decided by Alice (2026-12-25): dying outside battle costs the same as in battle. No monster spawn can hold the items, so
  # the lost ones are deleted.
  PENALTIES_OUTSIDE_BATTLE = true

  # Raw column: settle first for an exact answer
  def dead?
    self[:hp].to_i.zero? && !conditions_paused?
  end

  # Applies the penalties and records the death. The caller holds this player's lock and calls it once per death.
  # monster_spawn: gets the lost items. Without one they are deleted.
  def die_without_lock!(battle: nil, monster_spawn: nil)
    summary = battle || PENALTIES_OUTSIDE_BATTLE ? without_settling { death_penalties!(monster_spawn) } : no_penalties
    @died = true
    Action.create!(
      actor: self, target: monster_spawn, battle: battle, action_type_key: Action::DEATH, result_data: summary, executed_at: Time.current,
    )
  end

  # What the current death cost, nil if alive (or if HP was set to 0 by hand)
  def current_death
    return unless dead?

    Action.deaths_of(self).last&.then { |death| death.death_summary unless death.result_data['respawned_at'] }
  end

  # Back to full HP. Does nothing if the player is alive. Raises InBattle during a battle.
  def respawn!
    with_condition_lock do |locked|
      raise InBattle, 'You are in a battle.' if Battle.ongoing_for(locked).exists?

      now = Time.current
      ConditionEvaluator.new(locked, now: now).evaluate_without_lock!
      locked.respawn_without_lock!(now) if locked.dead?
    end
    self
  end

  # The caller holds the lock and has settled this player
  def respawn_without_lock!(now)
    if RESPAWN_CLEARS_HARMFUL_CONDITIONS
      harmful = conditions.reload.select { |condition| condition.known_type? && condition.harmful? }
      Condition.where(id: harmful.map(&:id)).delete_all
    end
    update_columns(hp: max_hp, hp_regen_settled_at: now, hp_regen_progress: 0.0) # rubocop:disable Rails/SkipsModelValidations
    death = Action.deaths_of(self).last
    death&.update!(result_data: death.result_data.merge('respawned_at' => now.iso8601))
  end

  CHANGED_BY_DEATH = %i[xp level max_hp ability_score_improvements].freeze

  # A death also changes xp, level (and with it max HP) and items, and settling can cause one or find one that another request settled. So
  # the caller's object must not keep the old values, or saving them later could undo the penalty. Its own unsaved
  # changes are kept.
  def sync_from_locked!(locked)
    super
    outdated = CHANGED_BY_DEATH.reject { |attribute| will_save_change_to_attribute?(attribute) || self[attribute] == locked[attribute] }
    outdated.each { |attribute| self[attribute] = locked[attribute] }
    clear_attribute_changes(outdated)
    forget_items! if locked.died? || outdated.any?
    @died = true if locked.died? # In case this is a locked copy itself
  end

  # True if this object went through a death since it was loaded
  def died?
    @died == true
  end

  private

  def death_penalties!(monster_spawn)
    level_before = level
    xp_level_change, inventory_changes = handle_death(monster_spawn)
    forget_items!
    {
      xp_lost: -xp_level_change[:xp_diff],
      level_before: level_before,
      level_after: level,
      items_lost: inventory_changes[:items_lost].tally.map { |name, quantity| { name: name, quantity: quantity } },
      amulet_used: amulet_used(inventory_changes),
    }
  end

  def no_penalties
    { xp_lost: 0, level_before: level, level_after: level, items_lost: [], amulet_used: nil }
  end

  def amulet_used(inventory_changes)
    return 'Amulet of Life' if inventory_changes[:amulet_of_life_consumed]

    'Amulet of Loss' if inventory_changes[:amulet_of_loss_consumed]
  end

  def forget_items!
    association(:inventory).reset
    @equipped_items = @consumable_items = nil
  end
end
