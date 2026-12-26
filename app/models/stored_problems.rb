# frozen_string_literal: true

# Reports something wrong with a stored row that settling works around. Settling runs on almost every request, so each
# problem is reported once per process.
module StoredProblems
  @reported = Concurrent::Set.new

  class << self
    attr_reader :reported

    def report(key, problem, record)
      return unless reported.add?(key)

      # SentryLogger forwards errors to Sentry
      Rails.logger.error "#{record.class.name} #{record.id} of #{record.subject_type} #{record.subject_id} #{problem}"
    end
  end
end
