# frozen_string_literal: true

module Effects
  module SchemaHelper
    extend ActiveSupport::Concern

    def self.requires_target?(schema)
      schema[:target_method].present? && schema[:target_method].in?(Effects::TargetMethods::EXPLICIT)
    end

    def self.requires_item?(schema)
      schema[:item_id].present?
    end

    def self.validate!(schema)
      type = schema['type']
      raise ArgumentError, 'A schema type is required' if type.blank?

      effect_class = Effects::Factory.class_for(type)
      effect_class.validate_schema!(schema)
    end

    class SchemaValidator
      def initialize(schema, context:)
        @schema = schema
        @context = context # typically the class name for better error messages
      end

      def require_presence(key)
        key = key.to_s
        if @schema[key].blank?
          raise ArgumentError, error_msg("Missing required key: '#{key}'")
        end
      end

      def require_inclusion(key, allowed_values)
        key = key.to_s
        value = @schema[key]
        unless allowed_values.include?(value)
          raise ArgumentError, error_msg("Invalid value for '#{key}': got '#{value}', expected one of #{allowed_values.join(', ')}")
        end
      end

      def error_msg(msg)
        "[#{@context}] Schema error: #{msg}"
      end
    end

    private

    # Class methods included in each Effect class (e.g. HealEffect)
    class_methods do
      def schema_validation(schema, &block)
        validator = SchemaValidator.new(schema, context: name)
        validator.instance_eval(&block)
        true
      end
    end
  end
end
