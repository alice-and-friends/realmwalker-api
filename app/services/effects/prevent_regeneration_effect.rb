# frozen_string_literal: true

# { type: 'prevent_regeneration' } — while_active only: no basic HP regeneration while the condition is active
# (Regenerates, ConditionEvaluator). Doesn't stop heals or the bonus 'regeneration' condition.
class Effects::PreventRegenerationEffect < Effects::BaseEffect
  self.type_key = 'prevent_regeneration'
  self.triggers = %w[while_active].freeze

  def resolve!
    raise NotImplementedError, 'while_active effects are queried, not run'
  end
end
