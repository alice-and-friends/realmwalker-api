# frozen_string_literal: true

module GameContent
  # Some items and monsters are looked up by name in the code. Renaming one in the sheet breaks that, so the import
  # refuses it. Add a name here when new code looks something up by name.
  class NamesInCode
    EVENT_MONSTERS = ['Werewolf'].freeze # Spawns at full moon (Monster spawn)

    # The game hands these out, so they can't be retired either
    def self.given_out_items
      User::STARTING_EQUIPMENT + Renewable::RENEWABLE_ITEMS.values.flatten + [Renewable::FULL_MOON_ITEM]
    end

    def initialize(monsters:, items:, report:)
      @monster_sheet = monsters
      @item_sheet = items
      @report = report
    end

    def call
      refuse_missing(@item_sheet, self.class.given_out_items, @item_sheet.live_names)
      refuse_missing(@item_sheet, other_items, @item_sheet.names)
      refuse_missing(@monster_sheet, EVENT_MONSTERS, @monster_sheet.live_names)
    end

    private

    # These only have to keep their names
    def other_items
      ['Amulet of Loss', 'Amulet of Life'] + ActionTypes.all.filter_map(&:item_name)
    end

    def refuse_missing(sheet, needed, available)
      (needed - available).each do |name|
        @report.problem("#{sheet.file_name}: the code needs '#{name}', but it was renamed, removed, retired or made a draft")
      end
    end
  end
end
