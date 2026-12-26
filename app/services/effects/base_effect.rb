# frozen_string_literal: true

# Base class for effects. Subclasses set type_key and triggers, validate their own params,
# and implement resolve!, which reports results to the context without writing anything.
class Effects::BaseEffect
  class_attribute :type_key, :triggers

  attr_reader :schema, :ctx

  # Static check of one effect definition, e.g. at boot and in tests
  def self.validate_definition!(schema, trigger:)
    raise Effects::DefinitionError, "#{type_key}: not allowed on #{trigger}" unless triggers.include?(trigger)

    role = schema.fetch('on', 'self')
    roles = trigger == 'on_use' ? Effects::ACTION_ROLES : Effects::CONDITION_ROLES
    raise Effects::DefinitionError, "#{type_key}: role '#{role}' is not allowed on #{trigger}" unless roles.include?(role)
    if schema.key?('requires_hit') && trigger != 'on_use'
      raise Effects::DefinitionError, "#{type_key}: requires_hit only applies to actions"
    end

    validate_params!(schema)
    true
  end

  def self.validate_params!(_schema); end

  def self.require_positive_integer!(schema, key)
    return if schema[key].is_a?(Integer) && schema[key].positive?

    raise Effects::DefinitionError, "#{type_key}: '#{key}' must be a positive integer"
  end

  def initialize(schema, ctx)
    @schema = schema
    @ctx = ctx
  end

  def role
    schema.fetch('on', 'self')
  end

  def recipient
    ctx.entity(role)
  end

  # Only actions roll. By default an effect needs a hit when it lands on the target of a hostile action;
  # effects on yourself (costs, self-curses, drinking a potion) always happen. Definitions can override this.
  def requires_hit?
    return false unless ctx.rolled?

    schema.fetch('requires_hit') { role == 'target' && ctx.hostile? }
  end

  def critical?
    requires_hit? && ctx.roll == 'crit'
  end

  # Effects on someone already at 0 HP are skipped where that makes sense (see skip_when_down?)
  def skip_when_down?
    false
  end

  def run!
    return ctx.skip(self, 'no_recipient') if recipient.nil?
    return ctx.skip(self, 'miss') if requires_hit? && ctx.roll == 'miss'
    return ctx.skip(self, 'down') if skip_when_down? && ctx.hp_of(recipient) <= 0

    resolve!
  end

  def resolve!
    raise NotImplementedError
  end
end
