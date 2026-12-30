# frozen_string_literal: true

# Tracks HP in memory while effects resolve, so each effect sees the result of the ones before it.
#
# Locking: ActionResolver#execute! locks the actor and target, and condition code locks its subject, before
# HP is read here, so those reads are current. apply! still writes the net change per entity as one relative,
# clamped SQL update (hp = hp + delta), because some entities are not locked: e.g. a condition's source, which
# an on_tick 'source' effect (a life drain) can heal while someone else's conditions are evaluated.
class HpLedger
  # Reads hp from the database into the object without marking it dirty (after writes by other code)
  def self.refresh_hp!(entity)
    return entity if entity.nil? || entity.id.nil?

    entity.hp = entity.class.base_class.where(id: entity.id).pick(:hp)
    entity.clear_attribute_changes([:hp])
    entity
  end

  def initialize
    @entries = {}
  end

  def hp_of(entity)
    entry(entity)[:hp]
  end

  def max_hp_of(entity)
    entry(entity)[:max]
  end

  # What the entity is immune and resistant to, read once
  def protection_of(entity)
    entry(entity)[:protection] ||= entity.damage_protection
  end

  # Returns the result fields for an HP change, capped between 0 and max_hp
  def change(entity, intended)
    en = entry(entity)
    before = en[:hp]
    after = (before + intended).clamp(0, en[:max])
    applied = after - before
    en[:hp] = after
    en[:delta] += applied
    {
      'hp_before' => before,
      'hp_after' => after,
      'hp_delta' => applied,
      'overkill' => intended.negative? ? applied - intended : 0,
      'overheal' => intended.positive? ? intended - applied : 0,
    }
  end

  def changed?
    @entries.values.any? { |en| en[:delta].nonzero? }
  end

  def apply!
    @entries.each_value do |en|
      next if en[:delta].zero?

      entity = en[:entity]
      entity.class.base_class.where(id: entity.id).update_all( # rubocop:disable Rails/SkipsModelValidations
        ['hp = LEAST(GREATEST(COALESCE(hp, max_hp) + ?, 0), max_hp)', en[:delta]],
      )
      entity.hp = en[:hp]
      entity.clear_attribute_changes([:hp])
      # Outside battle, a player who just reached 0 HP dies here. In battle, Battle#end! decides (Mortal).
      entity.die_without_lock! if en[:delta].negative? && entity.is_a?(User) && entity.dead?
      # A monster spawn is defeated at 0 HP whatever took it there: a move, a battle turn's tick or a tick by time
      entity.defeated_if_down! if en[:delta].negative? && entity.is_a?(MonsterSpawn)
    end
  end

  # Forgets everything tracked so far (call after apply!), so later reads start again from the entities' hp.
  # Used when other code wrote HP in between (e.g. a condition's on_apply effects in a live action).
  def reset!
    @entries = {}
  end

  private

  def entry(entity)
    @entries[[entity.class.base_class.name, entity.id]] ||= {
      entity: entity,
      hp: (entity[:hp] || entity.max_hp).to_i, # Raw column: this is the settle path (HpSettlement)
      max: entity.max_hp.to_i,
      delta: 0,
    }
  end
end
