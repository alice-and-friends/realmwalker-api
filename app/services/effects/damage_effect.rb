# frozen_string_literal: true

# { type: 'damage', on: 'target', amount: 5, damage_type: 'piercing' }
# Amount is multiplied by the condition's stacks, and doubled on a crit (direct damage only). In an action it can also be
# FORMULA: a random number in the actor's own range against this target (damage_range_against). A player's range comes from
# their equipped weapon, unless the move brings its own numbers:
#
#   { type: 'damage', on: 'target', amount: 'formula', attack: 3, ability: 'STR', damage_type: 'bludgeoning' }
#
# The target of a hostile action then subtracts its defense. If that leaves nothing, it is a miss. What someone does to
# themselves, and every condition, ignores defense (Alice, 2026-12-26).
# Last come immunity and resistance to the damage type (DamageProtection), also for conditions, but not for what a move
# costs its user.
class Effects::DamageEffect < Effects::BaseEffect
  self.type_key = 'damage'
  self.triggers = %w[on_use on_apply on_tick on_expire].freeze

  FORMULA = 'formula'
  WEAPON_ABILITIES = %w[STR DEX].freeze

  def self.validate_definition!(schema, trigger:)
    if schema['amount'] == FORMULA && trigger != 'on_use'
      raise Effects::DefinitionError, "damage: '#{FORMULA}' is only allowed on actions, conditions have a fixed amount"
    end

    super
  end

  def self.validate_params!(schema)
    validate_own_attack!(schema) if schema.key?('attack') || schema.key?('ability')
    require_positive_integer!(schema, 'amount') unless schema['amount'] == FORMULA
    return if DamageTypes.valid?(schema['damage_type'])

    raise Effects::DefinitionError, "damage: invalid damage_type #{schema['damage_type'].inspect}"
  end

  def self.validate_own_attack!(schema)
    raise Effects::DefinitionError, "damage: 'attack' and 'ability' only work with amount '#{FORMULA}'" unless schema['amount'] == FORMULA

    require_positive_integer!(schema, 'attack')
    return if schema['ability'].in?(WEAPON_ABILITIES)

    raise Effects::DefinitionError, "damage: 'ability' must be one of #{WEAPON_ABILITIES.join(', ')}"
  end

  # The range a FORMULA effect gives this actor, for the roll and for the button
  def self.range(schema, actor:, target:)
    actor.damage_range_against(target, attack: schema['attack'], ability: schema['ability'])
  end

  def skip_when_down?
    true
  end

  def resolve!
    damage = base_amount * ctx.stacks
    damage *= Effects::CRIT_DAMAGE_MULTIPLIER if critical?
    details = { 'damage_type' => schema['damage_type'], 'critical' => critical? }
    if defended?
      defense = recipient.defense_against(ctx.entity('self'))
      details = details.merge('damage_before_defense' => damage, 'defense' => defense)
      return ctx.absorbed!(self, details) if damage <= defense

      damage -= defense
    end
    if resistible?
      protection = ctx.ledger.protection_of(recipient)
      return ctx.skip(self, 'immune', details) if protection.immune_to?(schema['damage_type'])

      damage = protection.reduce(damage, schema['damage_type'])
    end
    ctx.change_hp(self, recipient, -damage, details)
  end

  private

  def base_amount
    return schema['amount'] unless schema['amount'] == FORMULA

    ctx.rng.rand(self.class.range(schema, actor: ctx.entity('self'), target: recipient))
  end

  def resistible?
    ctx.trigger != 'on_use' || role == 'target'
  end

  def defended?
    ctx.trigger == 'on_use' && ctx.hostile? && role == 'target'
  end
end
