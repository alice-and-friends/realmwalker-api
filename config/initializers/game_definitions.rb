# frozen_string_literal: true

# Validates the action and condition types defined in code (every effect, damage type, condition key, ...),
# so a typo stops the app from booting instead of failing mid-battle. Runs again on each code reload in development.
Rails.application.config.to_prepare do
  ActionTypes.validate_all!
  ConditionTypes.validate_all!
end
