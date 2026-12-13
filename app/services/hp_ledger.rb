# frozen_string_literal: true

# Tracks HP in memory while effects resolve, so each effect sees the result of the ones before it.
# apply! writes the net change per entity as one clamped SQL update, so it is safe even for rows
# that weren't locked (e.g. the caster of a draining condition).
class HpLedger
  def initialize
    @entries = {}
  end

  def hp_of(entity)
    entry(entity)[:hp]
  end

  def max_hp_of(entity)
    entry(entity)[:max]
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
    end
  end

  private

  def entry(entity)
    @entries[[entity.class.base_class.name, entity.id]] ||= {
      entity: entity,
      hp: (entity.hp || entity.max_hp).to_i,
      max: entity.max_hp.to_i,
      delta: 0,
    }
  end
end
