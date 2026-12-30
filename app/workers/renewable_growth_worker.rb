# frozen_string_literal: true

# Grows every renewable, and schedules the next run. Only one may be scheduled: a second one would never go away, and
# everything would grow twice as fast.
class RenewableGrowthWorker
  include Sidekiq::Job
  sidekiq_options queue: 'environment-fast'

  def perform
    Renewable.find_each { |renewable| grow(renewable) }
    puts '♻️ Renewables increased'
    self.class.schedule_next
  end

  # Also called by every process that starts (config/initializers/sidekiq.rb), possibly while the job is running
  def self.schedule_next
    return if scheduled.any?

    perform_at(Renewable.next_growth_at)
    # Another process may have done the same since the check. Both then keep the same one.
    scheduled.sort_by { |job| [job.score, job.jid] }.drop(1).each(&:delete)
  end

  def self.scheduled
    Sidekiq::ScheduledSet.new.select { |job| job.klass == name }
  end
  private_class_method :scheduled

  private

  # One that fails doesn't stop the others or the next run. The job doesn't fail afterwards: Sidekiq would run it again,
  # and those that worked would grow twice.
  def grow(renewable)
    renewable.grow!
  rescue StandardError => e
    Rails.logger.error "Renewable #{renewable.id} could not grow. #{e.class}: #{e.message.truncate(500)}"
  end
end
