# frozen_string_literal: true

# Guards against reading stored HP that hasn't been settled (Alice, 2026-12-22: "reviewers' direction").
#
# HP is stored. Regeneration and condition ticks are only written when a subject is settled (its conditions
# evaluated), so a plain read of the column can be out of date. Inside a tracked scope (every API request, and
# any job wrapped in HpSettlement.track), this registry records which rows were settled, as [base class, id].
# Reading `hp` on a row that wasn't settled in that scope raises UnsettledRead in development and test, and in
# production reports to Sentry and returns the stored value. Outside a tracked scope (console, scripts,
# migrations) there is no guard. See docs/conditions.md, "Where HP is settled".
class HpSettlement < ActiveSupport::CurrentAttributes
  class UnsettledRead < StandardError; end

  attribute :settled_keys # nil outside a tracked scope

  class << self
    # Runs the block as a tracked scope. Nested calls join the outer scope.
    def track(&block)
      return yield if tracking?

      set(settled_keys: Set.new, &block)
    end

    def tracking?
      !settled_keys.nil?
    end

    def key_for(subject)
      [subject.class.base_class.name, subject.id.to_s]
    end

    def settled!(subject)
      settled_keys << key_for(subject) if tracking? && subject.id
    end

    def settled?(subject)
      !tracking? || subject.new_record? || settled_keys.include?(key_for(subject))
    end

    # Called by the public hp reader
    def check_read!(subject)
      return if settled?(subject)

      message = "#{subject.class.name} #{subject.id}: hp read before it was settled in this request or job " \
                '(call settle! first, or settle it where the request loads it)'
      raise UnsettledRead, message unless Rails.env.production?

      Sentry.capture_message(message, level: :warning)
    end

    # Settles many subjects. One query finds which have conditions; those with no conditions and no regeneration
    # can't change over time, so they are only marked as settled. The rest are settled one by one, each under its
    # own lock, so the cost grows with the subjects that can change, not with the list. Returns the subjects.
    def settle_all(subjects)
      subjects = subjects.compact
      return subjects if subjects.empty?

      with_conditions = Condition.where(subject: subjects).distinct.pluck(:subject_type, :subject_id)
                                 .map { |type, id| [type, id.to_s] }.to_set
      subjects.each do |subject|
        if with_conditions.include?(key_for(subject)) || subject.regeneration_per_hour.to_f.positive?
          subject.settle!
        else
          settled!(subject)
        end
      end
    end
  end
end
