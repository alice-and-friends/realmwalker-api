# frozen_string_literal: true

require 'test_helper'
require 'sidekiq/scheduled'

# Sidekiq's scheduler starts the timed jobs (new monster spawns, expirations, ...). connection_pool 3 crashes its thread, and
# Sidekiq then goes on without timed jobs. No other test sees that, because jobs are faked in tests.
class JobSchedulerTest < ActiveSupport::TestCase
  test 'the scheduler can wait for its next round' do
    poller = Sidekiq::Scheduled::Poller.new(Sidekiq.default_configuration)
    poller.define_singleton_method(:random_poll_interval) { 0.01 }
    poller.define_singleton_method(:handle_exception) { |error, *| raise error } # Sidekiq only logs it

    assert_nothing_raised { poller.send(:wait) }
  end
end
