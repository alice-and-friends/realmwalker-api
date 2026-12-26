# frozen_string_literal: true

require 'test_helper'
require 'csv'

# The test database already matches lib/seeds. Each test changes a copy of the CSV files and imports that.
class GameContentImportTest < ActiveSupport::TestCase
  RUBY_NECKLACE = 7
  SCARAB_AMULET = 11 # Only the Sphinx drops it
  LADYBUG = 174
  SHORTSWORD = 'Shortsword'

  setup do
    @directory = Pathname(Dir.mktmpdir)
    ['monsters.csv', 'items.csv', 'trade offers.csv'].each { |name| FileUtils.cp(GameContent::Import::DIRECTORY.join(name), @directory) }
  end

  teardown { FileUtils.remove_entry(@directory) }

  test 'the real sheets have no problems and are already in the database' do
    report = GameContent::Import.new.preview

    assert_empty report.problems
    assert_empty report.changes
    assert_equal 'The database already matches the sheets.', report.outcome
  end

  test 'fills an empty database' do
    clear_content
    report = apply!

    assert_equal live_rows('monsters.csv'), Monster.count
    assert_equal live_rows('items.csv'), Item.count
    assert_operator TradeOffer.count, :>, 200
    assert_equal [:create], report.changes.map(&:action).uniq
    assert_equal ['Vampire', 'Vampire Lord', 'Warlock'], Item.find(RUBY_NECKLACE).monsters.pluck(:name).sort
    assert_empty apply!.changes
  end

  test 'a preview reports the changes and writes nothing' do
    edit('monsters.csv', LADYBUG, 'level' => '9')
    before = Monster.find(LADYBUG).attributes
    report = import.preview

    assert_equal [[:update, 'monster', '174 (Ladybug)', ['level 1 → 9']]], report.changes.map(&:to_a)
    assert_not report.applied
    assert_equal before, Monster.find(LADYBUG).attributes
  end

  test 'a renamed item is the same item, also for a player who has it' do
    owned = give_player(Item.find(RUBY_NECKLACE))
    edit('items.csv', RUBY_NECKLACE, 'name' => 'Garnet Necklace')
    edit('trade offers.csv', RUBY_NECKLACE, 'name' => 'Garnet Necklace')
    apply!

    assert_equal 'Garnet Necklace', owned.reload.name
    assert_equal RUBY_NECKLACE, owned.item_id
  end

  test 'two items can swap names' do
    first, second = Item.find(6, RUBY_NECKLACE)
    edit('items.csv', first.id, 'name' => second.name)
    edit('items.csv', second.id, 'name' => first.name)
    apply!

    assert_equal [second.name, first.name], [first.reload.name, second.reload.name]
  end

  test 'the order of the rows does not matter' do
    %w[monsters.csv items.csv].each { |file| rewrite(file, &:reverse) }

    assert_empty apply!.changes
  end

  test 'a new item is created with its drops and offers' do
    add('items.csv', 'id' => '900', 'draft' => 'FALSE', 'name' => 'Pocket Lint', 'type' => 'Valuable', 'icon' => 'lint',
                     'stackable' => 'TRUE', 'two_handed' => 'FALSE', 'rarity' => 'Common', 'dropped_by_monsters' => '8, 20',)
    add('trade offers.csv', 'item_id' => '900', 'name' => 'Pocket Lint', 'magic_buy' => '$1,200')
    apply!

    item = Item.find(900)
    assert_equal %w[Frog Spider], item.monsters.pluck(:name).sort
    assert_equal [1200], item.trade_offers.pluck(:buy_offer)
  end

  test 'changed drops are updated and reported' do
    edit('items.csv', RUBY_NECKLACE, 'dropped_by_monsters' => '132, 8', 'monsters' => 'Vampire, Spider')
    report = apply!

    assert_equal %w[Spider Vampire], Item.find(RUBY_NECKLACE).monsters.pluck(:name).sort
    details = report.changes.sole.details
    assert_includes details, 'now dropped by Spider'
    assert_includes details, 'no longer dropped by Warlock'
  end

  test 'every item still drops one at a time' do
    assert_equal [1], Item.distinct.pluck(:drop_max_amount)
  end

  # What should happen to them is still open (Alice, 2026-12-26), so nothing does
  test 'a retired item leaves the game, but players keep theirs' do
    owned = give_player(Item.find(RUBY_NECKLACE))
    assert_not_empty TradeOffer.where(item_id: RUBY_NECKLACE)
    edit('items.csv', RUBY_NECKLACE, 'retired' => 'TRUE')
    apply!

    assert InventoryItem.exists?(owned.id)
    assert_empty Item.find(RUBY_NECKLACE).monsters
    assert_empty TradeOffer.where(item_id: RUBY_NECKLACE)
    assert_empty apply!.changes
  end

  test 'a retired item can come back' do
    edit('items.csv', RUBY_NECKLACE, 'retired' => 'TRUE')
    apply!
    edit('items.csv', RUBY_NECKLACE, 'retired' => 'FALSE')
    apply!

    assert_equal 3, Item.find(RUBY_NECKLACE).monsters.count
    assert_not_empty TradeOffer.where(item_id: RUBY_NECKLACE)
  end

  test 'a retired monster stops spawning, but its dungeons stay' do
    monster = Dungeon.active.first!.monster
    edit('monsters.csv', monster.id, 'retired' => 'TRUE')
    dungeons = Dungeon.where(monster_id: monster.id).count
    apply!

    assert_not monster.reload.auto_spawn
    assert_equal dungeons, Dungeon.where(monster_id: monster.id).count
  end

  test 'something retired is not created in an empty database' do
    edit('monsters.csv', LADYBUG, 'retired' => 'TRUE')
    clear_content
    apply!

    assert_not Monster.exists?(LADYBUG)
  end

  test 'refuses a row that is gone' do
    rewrite('items.csv') { |rows| rows.reject { |row| row['id'] == RUBY_NECKLACE.to_s } }
    rewrite('monsters.csv') { |rows| rows.reject { |row| row['id'] == LADYBUG.to_s } }

    assert_refused('item 7 (Ruby Necklace) is in the game but has no row', 'monster 174 (Ladybug) is in the game but has no row')
  end

  test 'refuses to make an existing item a draft' do
    edit('items.csv', RUBY_NECKLACE, 'draft' => 'TRUE')

    assert_refused("items.csv row 8 (Ruby Necklace): is already in the game, so it can't be a draft")
  end

  test 'one problem stops everything' do
    edit('monsters.csv', LADYBUG, 'level' => '9')
    edit('items.csv', RUBY_NECKLACE, 'type' => 'Necklace')

    assert_refused('Type is not included in the list')
    assert_equal 1, Monster.find(LADYBUG).level
  end

  test 'reports every problem in the cells at once' do
    edit('monsters.csv', LADYBUG, 'level' => 'high', 'classification' => 'insect', 'description' => '')
    edit('monsters.csv', 8, 'drops_gold' => 'maybe', 'description' => '#REF!')
    edit('items.csv', RUBY_NECKLACE, 'dropped_by_monsters' => '132, 9999', 'defense' => '40000')
    edit('trade offers.csv', 6, 'magic_buy' => '5 gold')

    assert_refused(
      "level is 'high', but must be a whole number", "classification is 'insect'", 'description is empty',
      'drops_gold must be TRUE or FALSE', 'description has a formula error, #REF!',
      'dropped_by_monsters has unknown monster 9999', "defense is '40000'", "magic_buy is '5 gold', but must be a price",
    )
  end

  test 'refuses an id that is used twice, and a name that is used twice' do
    edit('items.csv', 6, 'name' => 'Ruby Necklace')
    assert_refused('Name has already been taken')

    edit('items.csv', 6, 'id' => '7')
    assert_refused('id 7 is used by Ruby Necklace and Ruby Necklace')
  end

  test 'refuses a missing column, an empty file and a missing file' do
    rewrite('monsters.csv') { |rows| rows.map { |row| row.except('level') } }
    @directory.join('items.csv').write(@directory.join('items.csv').readlines.first)
    @directory.join('trade offers.csv').delete

    assert_refused('monsters.csv: missing column level', 'items.csv: has no rows', 'trade offers.csv: the file is missing')
  end

  test 'refuses to rename or retire what the code looks up by name' do
    edit('items.csv', Item.find_by!(name: SHORTSWORD).id, 'retired' => 'TRUE')
    edit('items.csv', Item.find_by!(name: 'Amulet of Life').id, 'name' => 'Amulet of Living')
    edit('monsters.csv', Monster.find_by!(name: 'Werewolf').id, 'name' => 'Wolfman')

    assert_refused("the code needs 'Shortsword'", "the code needs 'Amulet of Life'", "the code needs 'Werewolf'")
  end

  test 'a changed price keeps the same trade offer' do
    offer = TradeOffer.joins(:trade_offer_list).find_by!(item_id: RUBY_NECKLACE, trade_offer_lists: { name: 'jeweller' })
    edit('trade offers.csv', RUBY_NECKLACE, 'jeweller_buy' => '$1')
    apply!

    assert_equal 1, offer.reload.buy_offer
  end

  test 'a trade offer that is no longer in the sheet is deleted' do
    rewrite('trade offers.csv') { |rows| rows.reject { |row| row['item_id'] == RUBY_NECKLACE.to_s } }
    report = apply!

    assert_empty TradeOffer.where(item_id: RUBY_NECKLACE)
    assert_equal [:delete], report.changes.map(&:action).uniq
  end

  test 'prices can move past each other, but infinite money is refused' do
    edit('trade offers.csv', RUBY_NECKLACE, 'jeweller_buy' => '$100', 'jeweller_sell' => '$200', 'magic_buy' => '', 'magic_sell' => '')
    apply!
    edit('trade offers.csv', RUBY_NECKLACE, 'jeweller_buy' => '$1,000', 'jeweller_sell' => '$2,000')
    apply!
    edit('trade offers.csv', RUBY_NECKLACE, 'magic_sell' => '$900')

    assert_refused('infinite money with Ruby Necklace: magic sells it for $900 and jeweller buys it for $1000')
  end

  test 'refuses offers for an unknown item or an unknown shop' do
    add('trade offers.csv', 'item_id' => '9999', 'name' => 'Nothing', 'magic_buy' => '$5')
    assert_refused('there is no item 9999')

    edit('trade offers.csv', RUBY_NECKLACE, 'bakery_buy' => '$5')
    assert_refused("unknown shop 'bakery'")
  end

  test 'notes what looks outdated without refusing it' do
    edit('items.csv', RUBY_NECKLACE, 'monsters' => 'Imp', 'actions' => 'venom_strike')
    edit('trade offers.csv', RUBY_NECKLACE, 'name' => 'Old name')
    report = apply!

    assert_equal 3, report.notes.grep(/Ruby Necklace/).size
  end

  test 'notes that the names of the monsters are gone, but keeps the drops' do
    edit('items.csv', SCARAB_AMULET, 'monsters' => '')
    report = apply!

    assert(report.notes.any? { |note| note.include?("(Scarab Amulet): dropped_by_monsters means Sphinx, but 'monsters' is empty") })
    assert_empty report.changes
  end

  test 'notes an item that players can no longer get' do
    edit('items.csv', SCARAB_AMULET, 'dropped_by_monsters' => '', 'monsters' => '')

    assert_lost 'Scarab Amulet'
  end

  test 'an item is also lost when the only monster that drops it is retired' do
    edit('monsters.csv', Monster.find_by!(name: 'Sphinx').id, 'retired' => 'TRUE')

    assert_lost 'Scarab Amulet'
  end

  test 'an item of a type that monsters never drop is lost without a shop' do
    edit('items.csv', SCARAB_AMULET, 'type' => 'Miscellaneous', 'rarity' => 'Common')

    assert_lost 'Scarab Amulet'
  end

  test 'an item that a shop sells is not lost' do
    edit('items.csv', SCARAB_AMULET, 'dropped_by_monsters' => '', 'monsters' => '')
    edit('trade offers.csv', SCARAB_AMULET, 'jeweller_sell' => '$90,000')

    assert_empty apply!.notes.grep(/Scarab Amulet.*no longer get/)
  end

  test 'a retired item is not noted as lost' do
    edit('items.csv', SCARAB_AMULET, 'retired' => 'TRUE')

    assert_empty apply!.notes.grep(/Scarab Amulet/)
  end

  test 'items that players could never get are together in one note' do
    notes = import.preview.notes.grep(/nothing drops, sells or hands out/)

    assert_equal 1, notes.size
    assert_includes notes.first, 'Golden Key'
  end

  private

  def assert_lost(name)
    assert(import.preview.notes.any? { |note| note.include?("(#{name}): players can no longer get this") })
  end

  def import
    GameContent::Import.new(directory: @directory)
  end

  def apply!
    report = import.apply
    assert_empty report.problems
    report
  end

  # Every message is reported, and neither content nor offers changed
  def assert_refused(*messages)
    before = content
    report = import.apply

    messages.each { |message| assert report.problems.any? { |problem| problem.include?(message) }, "No '#{message}' in #{report.problems}" }
    assert_not report.applied
    assert_equal before, content
  end

  def content
    [Monster, Item, MonsterItem, TradeOffer].map { |model| model.order(:id).map(&:attributes) }
  end

  def clear_content
    InventoryItem.delete_all
    [TradeOffer, MonsterItem, Item, Monster].each(&:delete_all)
  end

  def give_player(item)
    generate_test_user.gain_item(item)
  end

  def live_rows(file)
    CSV.read(@directory.join(file), headers: true).count { |row| row['draft'] != 'TRUE' }
  end

  def edit(file, id, changes)
    rewrite(file) do |rows|
      row = rows.find { |candidate| (candidate['id'] || candidate['item_id']) == id.to_s }
      row.merge!(changes)
      rows
    end
  end

  def add(file, row)
    rewrite(file) { |rows| rows << row }
  end

  def rewrite(file)
    path = @directory.join(file)
    rows = yield CSV.read(path, headers: true).map(&:to_h)
    headers = rows.flat_map(&:keys).uniq
    CSV.open(path, 'w') do |csv|
      csv << headers
      rows.each { |row| csv << row.values_at(*headers) }
    end
  end
end
