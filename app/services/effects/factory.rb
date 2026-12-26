# frozen_string_literal: true

class Effects::Factory
  def self.map
    @map ||= [
      Effects::DamageEffect,
      Effects::HealEffect,
      Effects::ConsumeItemEffect,
      Effects::ApplyConditionEffect,
      Effects::RemoveConditionEffect,
      Effects::ModifierEffect,
      Effects::PreventActionEffect,
      Effects::PreventRegenerationEffect,
    ].index_by(&:type_key).freeze
  end

  def self.class_for(effect_type)
    map[effect_type.to_s] or raise(Effects::DefinitionError, "Unknown effect type: #{effect_type.inspect}")
  end

  def self.build(schema, ctx)
    schema = schema.stringify_keys
    class_for(schema['type']).new(schema, ctx)
  end
end
