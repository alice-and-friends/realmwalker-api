# frozen_string_literal: true

module GameContent
  # One row of a sheet. The readers return nil for an empty cell, and report a cell that can't be understood.
  class Row
    FORMULA_ERROR = %r{\A(#(REF|N/A|VALUE|NAME\?|DIV/0|NUM|NULL|ERROR)!?|Loading\.\.\.)}.freeze
    PERCENTAGES = /\A[a-z_]+\s+\d{1,3}\s*%(\s*,\s*[a-z_]+\s+\d{1,3}\s*%)*\z/i.freeze
    MAX_INTEGER = (2**31) - 1
    MAX_SMALL_INTEGER = (2**15) - 1 # attack, defense and bonuses

    attr_reader :id, :name

    def initialize(cells, id_column:, place:, report:)
      @cells = cells
      @place = place
      @report = report
      @problems = false
      @name = text('name')
      @id = integer(id_column)
      problem("#{id_column} is empty") if cells[id_column].blank?
      problem('name is empty') if cells['name'].blank?
    end

    # Not in the game yet
    def draft?
      return @draft if defined?(@draft)

      @draft = boolean('draft', default: false)
    end

    # No longer in the game, but what players have of it stays
    def retired?
      return @retired if defined?(@retired)

      @retired = boolean('retired', default: false)
    end

    def live?
      !draft? && !retired?
    end

    def column?(column)
      @cells.header?(column)
    end

    def text(column)
      value = @cells[column]&.strip.presence
      return value unless value&.match?(FORMULA_ERROR)

      problem("#{column} has a formula error, #{value}")
      nil
    end

    # 'Creature Product' => 'creature_product'
    def key(column)
      text(column)&.downcase&.tr(' ', '_')
    end

    def one_of(column, allowed)
      value = text(column)
      return value if value.nil? || value.in?(allowed)

      problem("#{column} is '#{value}', but must be one of #{allowed.join(', ')}")
      nil
    end

    def integer(column, max: MAX_INTEGER)
      parse(column, 'a whole number', /\A-?\d+\z/) do |value|
        number = value.to_i
        number if number.abs <= max
      end
    end

    # What is in the column, also 0, or else what is in '<column>_on_curve'. Both are checked.
    def integer_or_on_curve(column)
      on_curve = integer("#{column}_on_curve")
      own = integer(column)
      own.nil? ? on_curve : own
    end

    # The one that integer_or_on_curve takes the number from
    def column_or_on_curve(column)
      @cells[column].blank? ? "#{column}_on_curve" : column
    end

    def decimal(column)
      parse(column, 'a number', /\A-?\d+(\.\d+)?\z/, &:to_f)
    end

    # '$1,500' => 1500
    def price(column)
      parse(column, 'a price such as $1,500', /\A\$?(\d+|\d{1,3}(,\d{3})+)\z/) do |value|
        number = value.delete('^0-9').to_i
        number if number <= MAX_INTEGER
      end
    end

    def boolean(column, default: nil)
      value = text(column)
      return default if value.nil? && !default.nil?
      return value.casecmp?('TRUE') if value&.match?(/\A(TRUE|FALSE)\z/i)

      problem("#{column} must be TRUE or FALSE")
      default
    end

    # '27, 167' => [27, 167]
    def ids(column)
      parse(column, 'ids separated by commas', /\A\d+(\s*,\s*\d+)*\s*,?\z/) { |value| value.split(',').map(&:to_i).uniq } || []
    end

    # 'bite 30%, howl 10%' => { 'bite' => 30, 'howl' => 10 }
    def percentages(column)
      pairs = parse(column, 'abilities with a percentage, such as bite 30%', PERCENTAGES) do |value|
        value.downcase.scan(/([a-z_]+)\s+(\d+)/)
      end || []
      repeated = pairs.map(&:first).tally.select { |_, times| times > 1 }.keys
      problem("#{column} has #{repeated.join(', ')} more than once") if repeated.any?
      pairs.to_h.transform_values(&:to_i)
    end

    def names(column)
      (text(column) || '').split(',').map(&:strip)
    end

    def require(*columns)
      columns.each { |column| problem("#{column} is empty") if @cells[column].blank? }
    end

    def problems?
      @problems
    end

    def problem(message)
      @problems = true
      @report.problem("#{label}: #{message}")
    end

    def note(message)
      @report.note("#{label}: #{message}")
    end

    private

    def label
      "#{@place} (#{name || 'no name'})"
    end

    def parse(column, expected, format)
      value = text(column)
      return if value.nil?

      parsed = yield(value) if value.match?(format)
      problem("#{column} is '#{value}', but must be #{expected}") if parsed.nil?
      parsed
    end
  end
end
