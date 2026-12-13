# frozen_string_literal: true

class Effects::Factory
  MAP = {
    'heal' => Effects::HealEffect,
    'damage' => Effects::DamageEffect,
    # 'condition_add' => Effects::ConditionAddEffect,
    'consume_item' => Effects::ConsumeItemEffect,
    # ... add more as you go
  }.freeze

  def self.class_for(effect_type)
    MAP[effect_type] or raise(ArgumentError, "Invalid effect type: #{effect_type}")
  end

  def self.build(schema, ctx:)
    effect_type = schema['type']
    class_for(effect_type).new(schema, ctx: ctx)
  end
end
