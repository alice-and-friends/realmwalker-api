# frozen_string_literal: true

module GameContent
  # Notes items that players have no way to get: no monster drops them, no shop sells them and the code doesn't hand them
  # out. Only a note, because it can be on purpose. Retired items are left out.
  class ItemSources
    def initialize(items:, report:)
      @item_sheet = items
      @report = report
    end

    # Call this before the import, to tell what the import itself makes unobtainable
    def remember
      @obtainable_before = Item.where.not(id: unobtainable.map(&:id)).pluck(:id).to_set
    end

    def call
      rows = unobtainable.filter_map { |item| @item_sheet.find(item.id) }.select(&:live?)
      lost, already = rows.partition { |row| @obtainable_before.include?(row.id) }

      lost.each { |row| row.note('players can no longer get this: no monster drops it and no shop sells it') }
      return if already.empty?

      @report.note("#{@item_sheet.file_name}: nothing drops, sells or hands out #{already.map(&:name).sort.join(', ')}")
    end

    private

    def unobtainable
      Item.includes(:monsters, :trade_offers).order(:id).reject do |item|
        item.name.in?(NamesInCode.given_out_items) || item.trade_offers.any?(&:sell_offer) || dropped?(item)
      end
    end

    def dropped?(item)
      item.type.in?(LootGenerator::DROPPED_TYPES) && item.monsters.any? { |monster| spawns?(monster) }
    end

    def spawns?(monster)
      monster.auto_spawn || monster.name.in?(NamesInCode::EVENT_MONSTERS)
    end
  end
end
