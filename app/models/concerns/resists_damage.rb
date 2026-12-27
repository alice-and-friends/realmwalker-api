# frozen_string_literal: true

# Immunity and resistance to damage types, for who fights: a player (from equipped items) and a dungeon (from its
# monster). They answer #immunities and #resistances. As in 5e, several resistances count once (Alice, 2026-12-27).
module ResistsDamage
  def immune_to?(damage_type)
    immunities.include?(damage_type)
  end

  # Nothing if immune, half if resistant, rounded down
  def damage_after_resistance(damage, damage_type)
    return 0 if immune_to?(damage_type)

    resistances.include?(damage_type) ? damage / 2 : damage
  end
end
