# frozen_string_literal: true

require 'test_helper'
require 'open3'

# Boots production in a process of its own, since its logger is set up while the app starts
class ProductionLoggerTest < ActiveSupport::TestCase
  PRINT_LOGGERS = 'puts Rails.logger.broadcasts.map { |logger| logger.class.name }.join(",")'

  test 'reports errors to Sentry when logging to stdout' do
    assert_equal 'SentryLogger', production_loggers('1')
  end

  test 'reports errors to Sentry without RAILS_LOG_TO_STDOUT' do
    assert_equal 'SentryLogger', production_loggers(nil)
  end

  private

  def production_loggers(log_to_stdout)
    env = { 'RAILS_ENV' => 'production', 'RAILS_LOG_TO_STDOUT' => log_to_stdout,
            'SECRET_KEY_BASE_DUMMY' => '1', 'SENTRY_DSN' => nil,
            # config/initializers/cors.rb needs the static file server to boot, and there is no production database:
            # this one is only named, never connected to
            'DATABASE_URL' => 'postgis://localhost/realmwalker_never_used',
            'RAILS_SERVE_STATIC_FILES' => '1',
            'REDIS_URL' => 'redis://localhost:6379/0', }
    output, errors, status = Open3.capture3(env, 'bin/rails', 'runner', PRINT_LOGGERS, chdir: Rails.root.to_s)
    assert status.success?, errors
    output.lines.last.to_s.strip
  end
end
