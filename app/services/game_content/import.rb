# frozen_string_literal: true

module GameContent
  # Makes the monsters, items and trade offers in the database match the CSV files from Google Sheets. All or nothing: a
  # single problem means that nothing is written. See docs/seeding.md.
  class Import
    DIRECTORY = Rails.root.join('lib/seeds')
    LOCK_KEY = 20_261_226 # Any number, as long as nothing else uses it for an advisory lock

    def initialize(directory: DIRECTORY)
      @directory = Pathname(directory)
    end

    # Does everything apply does and then rolls it back, so it shows exactly what apply would do
    def preview
      run(write: false)
    end

    def apply
      run(write: true)
    end

    private

    def run(write:)
      @report = Report.new
      read_sheets
      return @report if @report.problems?

      ActiveRecord::Base.transaction(requires_new: true) do
        wait_for_other_imports
        import
        raise ActiveRecord::Rollback if !write || @report.problems?

        @report.applied = true
      end
      @report
    end

    def read_sheets
      @monsters = sheet('monsters.csv', 'id', MonsterImporter::COLUMNS)
      @items = sheet('items.csv', 'id', ItemImporter::COLUMNS)
      @trade_offers = sheet('trade offers.csv', 'item_id', TradeOfferImporter::COLUMNS)
    end

    def sheet(file_name, id_column, columns)
      Sheet.new(@directory.join(file_name), id_column: id_column, required_columns: columns, report: @report)
    end

    def import
      sources = ItemSources.new(items: @items, report: @report)
      sources.remember
      NamesInCode.new(monsters: @monsters, items: @items, report: @report).call
      MonsterImporter.new(@monsters, report: @report).call
      ItemImporter.new(@items, monsters: @monsters, report: @report).call
      TradeOfferImporter.new(@trade_offers, items: @items, report: @report).call
      sources.call unless @report.problems?
    end

    def wait_for_other_imports
      ActiveRecord::Base.connection.execute("SELECT pg_advisory_xact_lock(#{LOCK_KEY})")
    end
  end
end
