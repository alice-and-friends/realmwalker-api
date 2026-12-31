# frozen_string_literal: true

module GameContent
  # Makes the records of one model match their sheet. A row and a record belong together if they have the same id, so
  # rows can be renamed and moved. Subclasses say which columns become which attributes.
  class RecordImporter
    def initialize(sheet, report:)
      @sheet = sheet
      @report = report
    end

    def call
      @records = existing_records.index_by(&:id)
      refuse_vanished_rows
      free_changed_names
      @sheet.rows.each { |row| import(row) }
    end

    private

    # Nothing is deleted because its row is gone: that could be a bad export, and players may have it
    def refuse_vanished_rows
      @records.each_value do |record|
        next if @sheet.ids.include?(record.id)

        @report.problem("#{@sheet.file_name}: #{kind} #{record.id} (#{record.name}) is in the game but has no row. " \
                        "Put the row back, with TRUE in a 'retired' column if it should leave the game.")
      end
    end

    # Names are unique, so two rows couldn't swap names one at a time
    def free_changed_names
      renamed = @sheet.rows.select { |row| @records[row.id] && @records[row.id].name != row.name }
      model.where(id: renamed.map(&:id)).update_all("name = 'renaming ' || id") # rubocop:disable Rails/SkipsModelValidations
    end

    def import(row)
      record = @records[row.id]
      if row.draft?
        row.problem("is already in the game, so it can't be a draft. Use a 'retired' column instead.") if record
        return
      end
      return if record.nil? && row.retired? # Never was in this database

      record ||= model.new(id: row.id)
      row.require(*required_cells)
      record.assign_attributes(attributes(row))
      save(record, row)
    end

    def save(record, row, details = [])
      return if row.problems?

      details = changed_attributes(record) + details unless record.new_record?
      action = record.new_record? ? :create : :update
      return error_messages(record, row).each { |message| row.problem(message) } unless record.valid?

      record.save! if record.changed?
      @report.change(action, kind, "#{row.id} (#{row.name})", details) if action == :create || details.any?
    end

    def error_messages(record, _row)
      record.errors.full_messages
    end

    # Lists of damage types and the like. Without the column, the records keep what they have.
    def optional_lists(row, *columns)
      columns.select { |column| row.column?(column) }.to_h { |column| [column.to_sym, row.names(column).map(&:downcase)] }
    end

    # From the 'actions' column of both sheets: 'Bash, Slash' or 'bash, slash'. Without it, the records keep what they have.
    def action_types(row)
      row.column?('actions') ? { action_type_keys: row.keys('actions') } : {}
    end

    def changed_attributes(record)
      record.changes.map { |attribute, (before, after)| "#{attribute} #{before.inspect} → #{after.inspect}" }
    end

    def kind
      model.name.downcase
    end
  end
end
