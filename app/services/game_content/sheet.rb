# frozen_string_literal: true

require 'csv'

module GameContent
  # One CSV file exported from Google Sheets. Problems with the file or its ids go to the report.
  class Sheet
    attr_reader :file_name, :rows, :headers

    def initialize(path, id_column:, required_columns:, report:)
      @file_name = File.basename(path)
      @id_column = id_column
      @report = report
      @rows = []
      @headers = []

      table = read(path)
      return if table.nil?

      @headers = table.headers.compact
      return unless columns_complete?([id_column, 'name', *required_columns])

      read_rows(table)
      refuse_repeated_ids
    end

    def ids
      @ids ||= rows.to_set(&:id)
    end

    def find(id)
      @rows_by_id ||= rows.index_by(&:id)
      @rows_by_id[id]
    end

    def live_names
      rows.select(&:live?).map(&:name)
    end

    def names
      rows.reject(&:draft?).map(&:name)
    end

    private

    def read(path)
      CSV.parse(File.read(path, encoding: 'bom|utf-8'), headers: true)
    rescue Errno::ENOENT
      @report.problem("#{file_name}: the file is missing")
      nil
    rescue CSV::MalformedCSVError, ArgumentError => e
      @report.problem("#{file_name}: can't be read as CSV (#{e.message})")
      nil
    end

    def columns_complete?(required)
      missing = required - headers
      @report.problem("#{file_name}: missing #{'column'.pluralize(missing.size)} #{missing.join(', ')}") if missing.any?
      repeated = headers.tally.select { |_, times| times > 1 }.keys
      @report.problem("#{file_name}: more than one column named #{repeated.join(', ')}") if repeated.any?

      missing.empty? && repeated.empty?
    end

    def read_rows(table)
      table.each_with_index do |cells, index|
        next if cells.fields.all?(&:blank?)

        # Row 1 is the header, so this is the row number in Google Sheets
        @rows << Row.new(cells, id_column: @id_column, place: "#{file_name} row #{index + 2}", report: @report)
      end
      @report.problem("#{file_name}: has no rows") if @rows.empty?
    end

    def refuse_repeated_ids
      rows.select(&:id).group_by(&:id).each_value do |same_id|
        next if same_id.one?

        @report.problem("#{file_name}: id #{same_id.first.id} is used by #{same_id.map(&:name).join(' and ')}")
      end
    end
  end
end
