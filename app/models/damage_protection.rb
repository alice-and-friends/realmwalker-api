# frozen_string_literal: true

# What someone in a fight is immune and resistant to: a player from equipped items, a monster spawn from its monster
# (#damage_protection). As in 5e, several resistances count once (Alice, 2026-12-27).
# A snapshot, so that many ticks need only one query. Within an action or evaluation it comes from HpLedger.
DamageProtection = Struct.new(:immunities, :resistances) do
  def immune_to?(damage_type)
    immunities.include?(damage_type)
  end

  # Nothing if immune, half if resistant, rounded down
  def reduce(damage, damage_type)
    return 0 if immune_to?(damage_type)

    resistances.include?(damage_type) ? damage / 2 : damage
  end
end
