# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# The logger outside the tests (config/application.rb): it also reports each error to Sentry
class SentryLoggerTest < ActiveSupport::TestCase
  setup do
    @output = StringIO.new
    @logger = SentryLogger.new(@output)
    @reported = []
  end

  test 'reports a text as a message' do
    log { @logger.error('Something broke') }

    assert_equal [[:message, 'Something broke']], @reported
    assert_match(/Something broke/, @output.string)
  end

  # Sentry only takes text as a message and raises for anything else, which used to break the request that logged it
  test 'reports an exception as an exception' do
    error = RuntimeError.new('Something broke')
    log { @logger.error(error) }

    assert_equal [[:exception, error]], @reported
    assert_match(/Something broke/, @output.string)
  end

  test 'reports nothing for a block, as before' do
    log { @logger.error { 'Something broke' } }

    assert_empty @reported
  end

  # Or an error about a report that failed would be reported too, over and over while Sentry can't be reached
  test "Sentry's own errors don't go through the logger that reports to Sentry" do
    assert_not_same Rails.logger, Sentry.configuration.sdk_logger
    assert_not_kind_of SentryLogger, Sentry.configuration.sdk_logger
  end

  private

  def log(&block)
    message = lambda do |text, **|
      raise ArgumentError, 'expect the argument to be a String' unless text.is_a?(String)

      @reported << [:message, text]
    end
    Sentry.stub(:capture_message, message) do
      Sentry.stub(:capture_exception, ->(error, **) { @reported << [:exception, error] }, &block)
    end
  end
end
