# frozen_string_literal: true

module ActiveRecord
  # TODO: Update to Rails 7.1, which includes this error class. Then remove this.
  class ReadonlyAttributeError < ActiveRecordError; end unless defined?(ReadonlyAttributeError)
end

class ActionType < ApplicationRecord
  attr_readonly :effects

  validates :key, presence: true, uniqueness: true
  validates :name, presence: true
  validate :validate_effects

  def effect_data
    self[:effects] || []
  end

  def effects
    effect_data.map { |e| ActionEffect.new(**e.symbolize_keys) }.freeze
  end

  # TODO: Update to Rails 7.1, which allows setting config.active_record.raise_on_assign_to_attr_readonly = true
  # ...which should mean we can get rid of this custom setter.
  def effects=(*args)
    raise ActiveRecord::ReadonlyAttributeError unless new_record?

    super
  end

  # Returns true if any effect is targeted at an external entity
  def requires_target?
    effect_data.any? { |effect| effect['target'] == 'target' }
  end

  private

  def validate_effects
    effects.each_with_index do |effect, index|
      next if effect.valid?

      effect.errors.full_messages.each do |msg|
        errors.add(:effects, "Effect ##{index + 1}: #{msg}")
      end
    end
  end
end
