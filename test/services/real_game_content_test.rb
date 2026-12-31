# frozen_string_literal: true

require 'test_helper'
require 'csv'

# The real sheets, with the game's own moves, which the monsters in them have
class RealGameContentTest < ActiveSupport::TestCase
  include RealActionTypes

  test 'the sheets have no problems and are already in the database' do
    report = GameContent::Import.new.preview

    assert_empty report.problems
    assert_empty report.changes
    assert_equal 'The database already matches the sheets.', report.outcome
  end

  test 'the sheets fill an empty database' do
    [InventoryItem, TradeOffer, MonsterItem, Item, Monster].each(&:delete_all)
    report = GameContent::Import.new.apply

    assert_empty report.problems
    assert_equal live_rows('monsters.csv'), Monster.count
    assert_equal live_rows('items.csv'), Item.count
    assert_equal [:create], report.changes.map(&:action).uniq
    assert_operator TradeOffer.count, :>, 0
    assert_empty GameContent::Import.new.apply.changes
  end

  def live_rows(file)
    CSV.read(GameContent::Import::DIRECTORY.join(file), headers: true).count { |row| row['draft'] != 'TRUE' }
  end
end
