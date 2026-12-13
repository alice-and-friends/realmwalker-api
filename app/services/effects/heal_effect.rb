# frozen_string_literal: true

# { type: 'heal', on: 'self', amount: 25 }
# Heals never revive someone at 0 HP (Alice, 2026-12-13). Reviving would be its own effect.
# Exception for now: 'revives: true' (only regeneration uses it; pending Alice, see docs/effects.md).
class Effects::HealEffect < Effects::BaseEffect
  self.type_key = 'heal'
  self.triggers = %w[on_use on_apply on_tick on_expire].freeze

  def self.validate_params!(schema)
    require_positive_integer!(schema, 'amount')
    return if !schema.key?('revives') || [true, false].include?(schema['revives'])

    raise Effects::DefinitionError, "heal: 'revives' must be true or false"
  end

  def skip_when_down?
    !schema['revives']
  end

  def resolve!
    ctx.change_hp(self, recipient, schema['amount'] * ctx.stacks)
  end
end
