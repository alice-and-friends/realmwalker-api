# frozen_string_literal: true

module ActiveRecord
  # TODO: Update to Rails 7.1, which includes this error class. Then remove this.
  class ReadonlyAttributeError < ActiveRecordError; end unless defined?(ReadonlyAttributeError)
end

class ActionType < ApplicationRecord
  attr_readonly :effects_schemas

  validates :key, presence: true, uniqueness: true
  validates :name, presence: true
  validate :validate_effect_schemas

  after_initialize do
    effect_schemas&.freeze #unless new_record?
  end

  # TODO: Update to Rails 7.1, which allows setting config.active_record.raise_on_assign_to_attr_readonly = true
  # ...which should mean we can get rid of this custom setter.
  def effect_schemas=(*args)
    raise ActiveRecord::ReadonlyAttributeError unless new_record?

    super
  end

  # Returns true if any effect uses a target_method that requires an explicit target
  def requires_target?
    @requires_target ||= effect_schemas.any? { |schema| Effects::SchemaHelper.requires_target?(schema) }
  end

  # Returns true if any effect requires an item
  def requires_item?
    @requires_item ||= effect_schemas.any? { |schema| Effects::SchemaHelper.requires_item?(schema) }
  end

  private

  # Compile-time validation of effect schemas (shape + known types).
  def validate_effect_schemas
    unless effect_schemas.is_a?(Array)
      errors.add(:effect_schemas, 'must be an array (of effect schemas)')
      return
    end

    # Ensure Effects::Factory is loaded if effects live with the resolver code.
    require_dependency 'action_resolver'

    effect_schemas.each_with_index do |effect_schema, index|
      Effects::SchemaHelper.validate!(effect_schema)
    rescue StandardError => e
      errors.add(:effect_schemas, "##{index} invalid: #{e.message}")
    end
  end
end
