# frozen_string_literal: true

# { type: 'prevent_action' } — while_active only: the subject can't act (HasConditions#can_act?)
class Effects::PreventActionEffect < Effects::BaseEffect
  self.type_key = 'prevent_action'
  self.triggers = %w[while_active].freeze

  def resolve!
    raise NotImplementedError, 'while_active effects are queried, not run'
  end
end
