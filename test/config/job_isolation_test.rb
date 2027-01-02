# frozen_string_literal: true

require 'test_helper'

# Test runs must not reach the development Redis: a development Sidekiq would run their jobs on development data.
class JobIsolationTest < ActiveSupport::TestCase
  test 'jobs are faked, not queued in Redis' do
    assert Sidekiq::Testing.fake?
    AreaActivationWorker.clear
    AreaActivationWorker.perform_async(1.0, 2.0)
    assert_equal 1, AreaActivationWorker.jobs.size
    assert_equal 0, Sidekiq::Queue.new('environment-normal').size
  ensure
    AreaActivationWorker.clear
  end

  test 'Redis is the test one, not the one in .env' do
    assert_equal ENV.fetch('TEST_REDIS_URL', 'redis://localhost:6379/15'), ENV.fetch('REDIS_URL')
    env_file = ['.env', '.env.example'].map { |name| Rails.root.join(name) }.find(&:exist?)
    development = Dotenv.parse(env_file).fetch('REDIS_URL')
    assert_not_equal development, ENV.fetch('REDIS_URL')
    database = Sidekiq.redis { |connection| connection.call('CLIENT', 'INFO') }[/ db=(\d+)/, 1]
    assert_equal URI(ENV.fetch('REDIS_URL')).path.delete('/').to_i, database.to_i
  end
end
