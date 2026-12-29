# frozen_string_literal: true

require 'logger'

if defined? Logger
  class SentryLogger < Logger
    def error(progname = nil, &block)
      super
      return unless progname

      # Sentry raises for a message that isn't text, which would break the request that logs it
      progname.is_a?(Exception) ? Sentry.capture_exception(progname) : Sentry.capture_message(progname.to_s, level: :error)
    end
  end
end
