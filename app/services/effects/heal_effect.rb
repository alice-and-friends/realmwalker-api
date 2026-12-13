# frozen_string_literal: true

class Effects::HealEffect < Effects::BaseEffect
  # Static schema validation (called by ActionType validation)
  def self.validate_schema!(schema)
    schema_validation(schema) do
      require_inclusion(
        :target_method,
        [Effects::TargetMethods::SELF, Effects::TargetMethods::SELF_UNLESS_SPECIFIED, Effects::TargetMethods::SPECIFY],
      )
    end
  end

  def validate!
    target = resolve_target
    raise ActionResolverError, 'Resolved target does not respond to hp' unless target.respond_to?(:hp)
  end

  def resolve!
    min = 10
    max = 10
    amount = min == max ? min : ctx.rng.rand(min..max)

    target = resolve_target
    ctx.emit_hp_delta(target, amount)
    ctx.log("Heal #{target.class}(#{target.id}) +#{amount}") if ctx.verbose
  end
end
