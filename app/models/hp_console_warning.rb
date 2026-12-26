# frozen_string_literal: true

# In the Rails console, reading `hp` prints one line to stderr when settle! would change it right now, and still
# returns the stored number (Alice, 2026-12-22). config/application.rb turns it on for the console only; API requests
# are guarded by HpSettlement, and scripts, the runner and migrations get neither. See docs/conditions.md.
#
# The check is a dry run of the evaluator (ConditionEvaluator.preview), so it follows the same rules as settle!
# (paused, 0 HP, max HP, blocked) and writes and locks nothing.
class HpConsoleWarning
  REPEAT_AFTER = 5.seconds # The same row and stored value isn't reported again sooner, e.g. in a loop

  class << self
    def enabled?
      Rails.application.config.x.warn_about_stale_hp == true
    end

    def check(subject)
      # An unsaved hp is what was just typed, not a stale value
      return if subject.id.nil? || !subject.persisted? || subject.will_save_change_to_hp? || shown_recently?(subject)

      result = quietly { ConditionEvaluator.preview(subject) }
      return if result.nil? || (!result.changed? && result.hp_after == subject[:hp])

      shown[HpSettlement.key_for(subject)] = [subject[:hp], Time.current]
      warn "⚠ hp may be stale (#{details(subject, result)}). Call settle! on it to update."
    rescue StandardError => e
      warn "⚠ Couldn't check whether hp is up to date: #{e.message}" # Never let the check break a read
    end

    # Forgets what was reported (tests)
    def reset!
      shown.clear
    end

    private

    def details(subject, result)
      ticks = result.ticks.select { |tick| tick.event == 'tick' }.uniq { |tick| [tick.condition_id, tick.due_at] }.size
      parts = ["would be #{result.hp_after} after settle!"]
      parts << "#{result.regenerated} HP regenerated" if result.regenerated.positive?
      parts << "#{ticks} #{'tick'.pluralize(ticks)} due" if ticks.positive?
      parts << "#{result.expired.size} #{'expiry'.pluralize(result.expired.size)} due" if result.expired.any?
      parts << "#{result.hp_before} is stored now" if result.hp_before != subject[:hp] # Loaded before another write
      parts.join('; ')
    end

    def shown_recently?(subject)
      value, time = shown[HpSettlement.key_for(subject)]
      time.present? && value == subject[:hp] && (Time.current - time).abs < REPEAT_AFTER
    end

    def shown
      @shown ||= {}
    end

    # The console logs SQL; the check's own queries would bury the warning
    def quietly(&block)
      logger = ActiveRecord::Base.logger
      logger.respond_to?(:silence) ? logger.silence(&block) : yield
    end
  end
end
