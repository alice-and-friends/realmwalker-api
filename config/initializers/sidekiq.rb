# frozen_string_literal: true

require 'sidekiq'
require 'sidekiq/web'
require 'sidekiq-cron'
require 'sidekiq/cron/web'

Sidekiq.configure_client do |config|
  Sidekiq.logger.level = Logger::WARN
end

Sidekiq.configure_server do |config|
  config.average_scheduled_poll_interval = 5
  config.queues = %w[
    critical
    user-feedback
    user-inventory
    environment-fast
    default
    environment-normal
    slow
  ]

  schedule_file = 'config/schedule.yml'
  if File.exist?(schedule_file) && Sidekiq.server?
    # With the !, jobs that are no longer in the file are removed from Redis too
    Sidekiq::Cron::Job.load_from_hash! YAML.load_file(schedule_file)
  end
end

Rails.application.config.after_initialize do
  next if Rails.env.test? # Nothing runs jobs in test

  RenewableGrowthWorker.schedule_next
end
