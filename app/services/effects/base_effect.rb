# frozen_string_literal: true

# Base class for all runtime-only effects.
# - schema: static prescription hash from ActionType (effect schema)
# - ctx:    ActionResolutionContext (read-only runtime state + emitters)
class Effects::BaseEffect
  include Effects::SchemaHelper

  attr_reader :schema, :ctx

  def initialize(schema, ctx:)
    @schema = schema.symbolize_keys.freeze
    @ctx    = ctx
  end

  # Compile-time shape check for the schema hash (no runtime state).
  def self.validate_schema!(_schema)
    raise NotImplementedError
  end

  # Runtime validation; subclasses may raise ActionResolverError.
  def validate!; end

  # Compute outcomes and emit them via ctx; must be implemented by subclasses.
  def resolve!
    raise NotImplementedError
  end

  # Helpers
  def resolve_target
    case @schema[:target_method]
    when Effects::TargetMethods::SELF
      raise 'TargetMethods::SELF requires ctx.actor' unless ctx.actor

      ctx.actor
    when Effects::TargetMethods::SELF_UNLESS_SPECIFIED
      raise 'TargetMethods::SELF_UNLESS_SPECIFIED requires one of ctx.actor, ctx.target' unless ctx.actor || ctx.target

      ctx.target || ctx.actor
    when Effects::TargetMethods::SPECIFY
      raise 'TargetMethods::SPECIFY requires ctx.target' unless ctx.target

      ctx.target
    when Effects::TargetMethods::SPECIFY_OTHER
      raise 'TargetMethods::SPECIFY_OTHER requires ctx.actor' unless ctx.actor
      raise 'TargetMethods::SPECIFY_OTHER requires ctx.target' unless ctx.target
      raise 'Targeting self is not allowed' if ctx.target.eql? ctx.actor

      ctx.target
    when Effects::TargetMethods::EVERYONE
      raise NotImplementedError
      # if ctx.battle
      #   ctx.battle.participants
      # else
      #   [ctx.actor, ctx.target].compact
      # end
    else
      raise "Unable to resolve effect target - unsupported target method: #{@schema[:target_method]}."
    end
  end
end
