# frozen_string_literal: true

module Effects
  module TargetMethods
    SELF = 'self'
    EVERYONE = 'everyone'
    SPECIFY = 'specify'
    SPECIFY_OTHER = 'specify_other'
    SELF_UNLESS_SPECIFIED = 'self_unless_specified'

    EXPLICIT = [SPECIFY, SPECIFY_OTHER].freeze
    IMPLICIT = [SELF, SELF_UNLESS_SPECIFIED, EVERYONE].freeze
    ALL = (EXPLICIT + IMPLICIT).freeze

    def self.valid?(value)
      ALL.include?(value)
    end
  end
end
