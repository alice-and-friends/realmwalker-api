# frozen_string_literal: true

# { type: 'damage', on: 'target', amount: 5, damage_type: 'piercing' }
# Amount is multiplied by the condition's stacks, and doubled on a crit (direct damage only).
class Effects::DamageEffect < Effects::BaseEffect
  self.type_key = 'damage'
  self.triggers = %w[on_use on_apply on_tick on_expire].freeze

  def self.validate_params!(schema)
    require_positive_integer!(schema, 'amount')
    return if DamageTypes.valid?(schema['damage_type'])

    raise Effects::DefinitionError, "damage: invalid damage_type #{schema['damage_type'].inspect}"
  end

  def skip_when_down?
    true
  end

  def resolve!
    amount = schema['amount'] * ctx.stacks
    amount *= Effects::CRIT_DAMAGE_MULTIPLIER if critical?
    ctx.change_hp(self, recipient, -amount, 'damage_type' => schema['damage_type'], 'critical' => critical?)
  end
end
