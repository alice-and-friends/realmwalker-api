# frozen_string_literal: true

require_relative 'boot'
require_relative '../lib/sentry_logger'

require 'rails/all'

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

# Load dotenv only in development or test environment
if %w[development test].include? ENV['RAILS_ENV']
  Dotenv::Railtie.load
end

module RealmwalkerApi
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 7.0

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true

    # Raise error when trying to write to readonly attr. (Requires upgrade to Rails 7.1)
    # https://apidock.com/rails/ActiveRecord/ReadonlyAttributes/ClassMethods/attr_readonly
    # config.active_record.raise_on_assign_to_attr_readonly = true

    # Configure Sidekiq as the queue adapter for Active Job
    config.active_job.queue_adapter = :sidekiq

    # Olive branch lets your API users pass in and receive camelCased or dash-cased keys,
    # while your Rails app receives and produces snake_cased ones.
    # https://github.com/vigetlabs/olive_branch
    excluded_routes = ->(env) { !env['PATH_INFO'].start_with?('/api') }
    config.middleware.use OliveBranch::Middleware,
                          inflection:       'camel',
                          exclude_params:   excluded_routes,
                          exclude_response: excluded_routes

    # Use RackAttack to prevent DDOS and similar
    config.middleware.use Rack::Attack

    # In the Rails console, reading hp that a settle would change prints a warning (HpConsoleWarning). A config value,
    # because it has to survive reload!
    console { |app| app.config.x.warn_about_stale_hp = true }

    # Log errors to Sentry (see Sentry initializer for additional config)
    if defined? SentryLogger
      Rails.application.configure do
        config.logger = SentryLogger.new($stdout) unless Rails.env.test?
      end
    end
  end
end
