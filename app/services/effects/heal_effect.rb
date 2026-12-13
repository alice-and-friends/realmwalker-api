# frozen_string_literal: true

# { type: 'heal', on: 'self', amount: 25 }
class Effects::HealEffect < Effects::BaseEffect
  self.type_key = 'heal'
  self.triggers = %w[on_use on_apply on_tick on_expire].freeze

  def self.validate_params!(schema)
    require_positive_integer!(schema, 'amount')
  end

  def resolve!
    ctx.change_hp(self, recipient, schema['amount'] * ctx.stacks)
  end
end
