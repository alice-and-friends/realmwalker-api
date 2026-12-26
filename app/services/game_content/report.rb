# frozen_string_literal: true

module GameContent
  # What an import found and did (or would do, in a preview)
  class Report
    Change = Struct.new(:action, :kind, :label, :details, keyword_init: true)
    ACTIONS = { create: 'New', update: 'Changed', delete: 'Removed' }.freeze

    attr_reader :problems, :notes, :changes
    attr_accessor :applied

    def initialize
      @problems = [] # Each one stops the whole import
      @notes = [] # Worth knowing, but doesn't stop anything
      @changes = []
      @applied = false
    end

    def problem(message)
      @problems << message
    end

    def note(message)
      @notes << message
    end

    def change(action, kind, label, details = [])
      @changes << Change.new(action: action, kind: kind, label: label, details: details)
    end

    def problems?
      problems.any?
    end

    def outcome
      return "Nothing was written: fix #{count(problems.size, 'problem')} first." if problems?
      return 'The database already matches the sheets.' if changes.empty?

      applied ? 'Applied.' : 'Preview only: nothing was written.'
    end

    # One line, such as "174 new monsters, 2 changed items"
    def summary
      return 'no changes' if changes.empty?

      changes.group_by { |change| [change.action, change.kind] }.map do |(action, kind), group|
        "#{group.size} #{ACTIONS[action].downcase} #{kind.pluralize(group.size)}"
      end.join(', ')
    end

    def to_s
      lines = section('Problems', problems) + section('Notes', notes)
      ACTIONS.each do |action, title|
        lines += section(title, changes.select { |change| change.action == action }.map { |change| describe(change) })
      end
      (lines << outcome).join("\n")
    end

    private

    def describe(change)
      ["#{change.kind} #{change.label}", change.details.join(', ').presence].compact.join(': ')
    end

    def section(title, entries)
      return [] if entries.empty?

      ["#{title} (#{entries.size})", *entries.map { |entry| "  #{entry}" }, '']
    end

    def count(number, noun)
      "#{number} #{noun.pluralize(number)}"
    end
  end
end
