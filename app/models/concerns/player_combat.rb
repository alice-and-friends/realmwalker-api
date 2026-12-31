# frozen_string_literal: true

# What a player's level, gear and ability scores are worth in a fight. Monster spawn answers the same two questions with the
# numbers of its monster. See docs/battles.md.
module PlayerCombat
  extend ActiveSupport::Concern

  # The damage of a move that uses the formula, before the opponent's defense. Every whole number in it is as likely.
  # Alice's formula from BattleHelper2#player_damage_formula, in whole numbers, but without the penalty for having no
  # weapon: the Unarmed Strike has an attack of its own instead (Alice, 2026-12-26).
  # attack and ability: the move's own, instead of the equipped weapon's. The attack of other gear always counts.
  def damage_range_against(opponent, attack: nil, ability: nil)
    classification = monster_classification(opponent)
    total_attack = attack ? attack + attack_without_weapon(classification) : self.attack(classification)
    ability ||= weapon&.item&.weapon_ability
    score = ability ? ability_score(ability) : AbilityScores::ABILITY_SCORE_BASE

    half_level = (level + 1) / 2 # Rounded up
    average = half_level + [score * total_attack * 2 / 10, 0].max
    [average - half_level, 1].max..[average + half_level, 1].max
  end

  def defense_against(opponent)
    defense(monster_classification(opponent))
  end

  # What the player can do with what they have now. Flee is not in it: that is part of every battle.
  def action_types
    action_type_sources.keys
  end

  # Each of those, with the inventory item that gives it. Gear gives its moves while it is worn, and any other item while
  # it is carried. The weapon's come first, then those of other gear. Without a weapon there is the Unarmed Strike, which
  # no item gives (Alice, 2026-12-31).
  def action_type_sources
    usable = inventory_items.includes(:item).order(:id).select { |owned| owned.is_equipped || !owned.item.equipable? }
    weapon, others = usable.partition { |owned| owned.item.weapon? }
    gear, carried = others.partition { |owned| owned.item.equipable? }

    sources = weapon.empty? ? { ActionTypes.find('unarmed_strike') => nil } : {}
    [*weapon, *gear, *carried].each do |owned|
      owned.item.action_types.each { |action_type| sources[action_type] ||= owned unless action_type.weapon == 'required' && weapon.empty? }
    end
    sources
  end

  # From what the player wears now
  def damage_protection
    immunities, resistances = equipped_items.pluck('items.immunities', 'items.resistances').transpose
    DamageProtection.new((immunities || []).flatten.uniq, (resistances || []).flatten.uniq)
  end

  private

  def attack_without_weapon(classification)
    other_gear = equipped_items.where.not(items: { type: Item::WEAPON_TYPES })
    bonus = classification ? other_gear.where(items: { classification_bonus: classification }).sum('items.classification_attack_bonus') : 0
    other_gear.sum('items.attack') + bonus
  end

  # Gear can have a bonus against a kind of monster. Players have none.
  def monster_classification(opponent)
    opponent.monster.classification if opponent.is_a?(MonsterSpawn)
  end
end
