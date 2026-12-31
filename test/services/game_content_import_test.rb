# frozen_string_literal: true

require 'test_helper'
require 'csv'

# These tests import their own small sheets, so changing the real content never breaks them. The real sheets have their
# own tests (real_game_content_test.rb).
class GameContentImportTest < ActiveSupport::TestCase
  RAT = 1
  BAT = 2
  PEBBLE = 1 # Dropped by both, and bought by two shops
  TWIG = 2 # Dropped by the bat only
  CURIO = 3 # Can't be obtained
  STARTING_TYPES = {
    'Shortsword' => { 'type' => 'Melee Weapon', 'attack' => '1', 'weapon_ability' => 'STR', 'actions' => 'basic_attack' },
    'Leather Armor' => { 'type' => 'Armor' },
    'Brass Helmet' => { 'type' => 'Helmet' },
  }.freeze

  setup do
    @directory = Pathname(Dir.mktmpdir)
    write('monsters.csv', [monster(RAT, 'Rat'), monster(BAT, 'Bat'), monster(3, 'Werewolf', 'auto_spawn' => 'FALSE')])
    write('items.csv', [
            item(PEBBLE, 'Pebble', 'dropped_by_monsters' => '1, 2', 'monsters' => 'Rat, Bat'),
            item(TWIG, 'Twig', 'dropped_by_monsters' => '2', 'monsters' => 'Bat'),
            item(CURIO, 'Curio'),
            *items_named_in_code,
          ],)
    write('trade offers.csv', [
            offers(PEBBLE, 'Pebble', 'jeweller_buy' => '$100', 'magic_buy' => '$90'),
            offers(TWIG, 'Twig', 'magic_buy' => '$5'),
          ],)
    clear_content
    apply!
  end

  teardown { FileUtils.remove_entry(@directory) }

  test 'a preview reports the changes and writes nothing' do
    edit('monsters.csv', RAT, 'level' => '9')
    before = Monster.find(RAT).attributes
    report = import.preview

    assert_equal [[:update, 'monster', '1 (Rat)', ['level 1 → 9']]], report.changes.map(&:to_a)
    assert_not report.applied
    assert_equal before, Monster.find(RAT).attributes
  end

  test 'a renamed item is the same item, also for a player who has it' do
    owned = give_player(Item.find(PEBBLE))
    edit('items.csv', PEBBLE, 'name' => 'Stone')
    edit('trade offers.csv', PEBBLE, 'name' => 'Stone')
    apply!

    assert_equal 'Stone', owned.reload.name
    assert_equal PEBBLE, owned.item_id
  end

  test 'two items can swap names' do
    first, second = Item.find(PEBBLE, TWIG)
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
                     'stackable' => 'TRUE', 'two_handed' => 'FALSE', 'rarity' => 'Common', 'dropped_by_monsters' => '1, 2',)
    add('trade offers.csv', 'item_id' => '900', 'name' => 'Pocket Lint', 'magic_buy' => '$1,200')
    apply!

    item = Item.find(900)
    assert_equal %w[Bat Rat], item.monsters.pluck(:name).sort
    assert_equal [1200], item.trade_offers.pluck(:buy_offer)
  end

  test 'changed drops are updated and reported' do
    edit('items.csv', PEBBLE, 'dropped_by_monsters' => '2, 3', 'monsters' => 'Bat, Werewolf')
    report = apply!

    assert_equal %w[Bat Werewolf], Item.find(PEBBLE).monsters.pluck(:name).sort
    details = report.changes.sole.details
    assert_includes details, 'now dropped by Werewolf'
    assert_includes details, 'no longer dropped by Rat'
  end

  # --- Action types: the column 'actions' in both sheets, separated by commas

  test 'items and monsters get the action types in their column' do
    edit('items.csv', PEBBLE, 'actions' => 'Test Potion')
    edit('monsters.csv', RAT, 'actions' => ' basic_attack, Test Bite ')
    assert_equal [['action_type_keys ["basic_attack"] → ["basic_attack", "test_bite"]'], ['action_type_keys [] → ["test_potion"]']],
                 import.preview.changes.map(&:details)
    apply!
    assert_equal %w[test_potion], Item.find(PEBBLE).action_type_keys
    assert_equal([%w[basic_attack test_bite], %w[basic_attack]], [RAT, BAT].map { |id| Monster.find(id).action_type_keys })

    edit('items.csv', PEBBLE, 'actions' => '')
    apply!
    assert_empty Item.find(PEBBLE).action_type_keys
  end

  test 'sheets without the column leave them as they are' do
    Monster.find(RAT).update!(action_type_keys: %w[test_bite])
    %w[monsters.csv items.csv].each { |file| rewrite(file) { |rows| rows.map { |row| row.except('actions') } } }

    assert_empty apply!.changes
    assert_equal %w[test_bite], Monster.find(RAT).action_type_keys
  end

  test 'refuses action types that are unknown, repeated or for someone else' do
    edit('monsters.csv', RAT, 'actions' => 'howl')
    edit('monsters.csv', BAT, 'actions' => 'test_bite, test_bite')
    edit('items.csv', PEBBLE, 'actions' => 'flee')
    edit('items.csv', TWIG, 'actions' => 'test_bite')
    assert_refused(
      "row 2 (Rat): Action types has 'howl', but must be one of #{possible(:for_monsters?)}",
      'row 3 (Bat): Action types has test_bite more than once',
      "row 2 (Pebble): Action types has 'flee', but must be one of #{possible(:for_items?)}",
      "row 3 (Twig): Action types has 'test_bite'",
    )
  end

  test 'a monster and a weapon need at least one' do
    edit('monsters.csv', RAT, 'actions' => '')
    edit('items.csv', Item.find_by!(name: 'Shortsword').id, 'actions' => '')
    assert_refused('row 2 (Rat): Action types must have at least one', '(Shortsword): Action types must have at least one on a weapon')
  end

  test 'the names of the types in the sheet become their keys, and an old name is a problem' do
    { 'Quest Item' => 'quest_item', 'Plants and Herbs' => 'plants_and_herbs', 'Key' => 'key' }.each do |name, key|
      edit('items.csv', PEBBLE, 'type' => name)
      apply!
      assert_equal key, Item.find(PEBBLE).type
    end

    edit('items.csv', PEBBLE, 'type' => 'Miscellaneous')
    assert_includes import.preview.problems.join("\n"), "(Pebble): Type is 'miscellaneous', which is not an item type"
  end

  test 'every item still drops one at a time' do
    assert_equal [1], Item.distinct.pluck(:drop_max_amount)
  end

  # What should happen to them is still open (Alice, 2026-12-26), so nothing does
  test 'a retired item leaves the game, but players keep theirs' do
    owned = give_player(Item.find(PEBBLE))
    assert_not_empty TradeOffer.where(item_id: PEBBLE)
    edit('items.csv', PEBBLE, 'retired' => 'TRUE')
    apply!

    assert InventoryItem.exists?(owned.id)
    assert_empty Item.find(PEBBLE).monsters
    assert_empty TradeOffer.where(item_id: PEBBLE)
    assert_empty apply!.changes
  end

  test 'a retired item can come back' do
    edit('items.csv', PEBBLE, 'retired' => 'TRUE')
    apply!
    edit('items.csv', PEBBLE, 'retired' => 'FALSE')
    apply!

    assert_equal 2, Item.find(PEBBLE).monsters.count
    assert_not_empty TradeOffer.where(item_id: PEBBLE)
  end

  test 'a retired monster stops spawning, but its monster spawns stay' do
    monster_spawn = MonsterSpawn.create!(monster: Monster.find(RAT))
    edit('monsters.csv', RAT, 'retired' => 'TRUE')
    apply!

    assert_not Monster.find(RAT).auto_spawn
    assert_equal RAT, monster_spawn.reload.monster_id
  end

  test 'something retired is not created in an empty database' do
    edit('monsters.csv', RAT, 'retired' => 'TRUE')
    clear_content
    apply!

    assert_not Monster.exists?(RAT)
  end

  test 'refuses a row that is gone' do
    rewrite('items.csv') { |rows| rows.reject { |row| row['id'] == PEBBLE.to_s } }
    rewrite('monsters.csv') { |rows| rows.reject { |row| row['id'] == RAT.to_s } }

    assert_refused('item 1 (Pebble) is in the game but has no row', 'monster 1 (Rat) is in the game but has no row')
  end

  test 'refuses to make an existing item a draft' do
    edit('items.csv', PEBBLE, 'draft' => 'TRUE')

    assert_refused("items.csv row 2 (Pebble): is already in the game, so it can't be a draft")
  end

  test 'one problem stops everything' do
    edit('monsters.csv', RAT, 'level' => '9')
    edit('items.csv', PEBBLE, 'type' => 'Necklace')

    assert_refused("Type is 'necklace', which is not an item type")
    assert_equal 1, Monster.find(RAT).level
  end

  test 'reports every problem in the cells at once' do
    edit('monsters.csv', RAT, 'level' => 'high', 'classification' => 'insect', 'description' => '')
    edit('monsters.csv', BAT, 'drops_gold' => 'maybe', 'description' => '#REF!')
    edit('items.csv', PEBBLE, 'dropped_by_monsters' => '1, 9999', 'defense' => '40000')
    edit('trade offers.csv', TWIG, 'magic_buy' => '5 gold')

    assert_refused(
      "level is 'high', but must be a whole number", "classification is 'insect'", 'description is empty',
      'drops_gold must be TRUE or FALSE', 'description has a formula error, #REF!',
      'dropped_by_monsters has unknown monster 9999', "defense is '40000'", "magic_buy is '5 gold', but must be a price",
    )
  end

  # --- The numbers monsters fight with: what is filled in under '<column>' wins over '<column>_on_curve'

  def numbers(id)
    Monster.find(id).attributes.values_at('hp', 'defense', 'min_damage', 'max_damage')
  end

  test 'monsters fight with the numbers on the curve, or with their own where those are filled in' do
    on_curve = { 'health_on_curve' => '50', 'defense_on_curve' => '1', 'damage_min_on_curve' => '4', 'damage_max_on_curve' => '12' }
    edit('monsters.csv', RAT, on_curve)
    edit('monsters.csv', BAT, **on_curve, 'health' => '70', 'defense' => '0', 'damage_max' => ' ')
    apply!
    assert_equal [50, 1, 4, 12], numbers(RAT)
    assert_equal [70, 0, 4, 12], numbers(BAT)

    edit('monsters.csv', RAT, 'damage_min' => '20', 'damage_max' => '30')
    assert_equal [['min_damage 4 → 20', 'max_damage 12 → 30']], import.preview.changes.map(&:details)
    apply!
    assert_equal [50, 1, 20, 30], numbers(RAT)
  end

  test 'a changed monster reaches its living monster spawns, except for their HP' do
    monster_spawn = MonsterSpawn.create!(monster: Monster.find(RAT))
    edit('monsters.csv', RAT, 'health' => '99', 'defense' => '7')
    edit('monsters.csv', RAT, 'damage_min' => '8', 'damage_max' => '9')
    apply!
    monster_spawn = MonsterSpawn.find(monster_spawn.id)
    assert_equal [10, 7, 8..9], [monster_spawn.max_hp, monster_spawn.defense_against(nil), monster_spawn.damage_range_against(nil)]
  end

  test 'refuses monster numbers that are missing, broken or impossible' do
    edit('monsters.csv', RAT, 'health_on_curve' => '', 'health' => '40')
    edit('monsters.csv', RAT, 'defense_on_curve' => '#REF!', 'damage_min_on_curve' => '4.5',
                              'damage_max' => 'lots',)
    edit('monsters.csv', BAT, 'damage_min' => '20')
    edit('monsters.csv', 3, 'health' => '0', 'defense' => '-1', 'damage_min' => '0')
    assert_refused(
      'row 2 (Rat): health_on_curve is empty', 'row 2 (Rat): defense_on_curve has a formula error, #REF!',
      "row 2 (Rat): damage_min_on_curve is '4.5', but must be a whole number",
      "row 2 (Rat): damage_max is 'lots', but must be a whole number",
      "row 3 (Bat): damage_min (20) can't be higher than damage_max_on_curve (3)",
      'row 4 (Werewolf): health must be greater than 0', 'row 4 (Werewolf): defense must be greater than or equal to 0',
      'row 4 (Werewolf): damage_min must be greater than 0',
    )
  end

  test 'a problem names the column that the number came from' do
    edit('monsters.csv', RAT, 'health_on_curve' => '0', 'damage_min_on_curve' => '9', 'damage_max' => '8')
    edit('monsters.csv', BAT, 'damage_min_on_curve' => '9', 'damage_max_on_curve' => '8')
    edit('monsters.csv', 3, 'damage_min' => '9', 'damage_max' => '8')
    assert_refused(
      'row 2 (Rat): health_on_curve must be greater than 0',
      "row 2 (Rat): damage_min_on_curve (9) can't be higher than damage_max (8)",
      "row 3 (Bat): damage_min_on_curve (9) can't be higher than damage_max_on_curve (8)",
      "row 4 (Werewolf): damage_min (9) can't be higher than damage_max (8)",
    )
  end

  test 'refuses a sheet without the columns for the numbers, on the curve or not' do
    rewrite('monsters.csv') { |rows| rows.map { |row| row.except('health_on_curve', 'damage_max') } }
    assert_refused('monsters.csv: missing columns health_on_curve, damage_max')
  end

  test 'refuses a sheet from before the columns got these names, where health was the calculated one' do
    rewrite('monsters.csv') do |rows|
      rows.map { |row| row.transform_keys { |column| column.sub('_on_curve', '_override') } }
    end
    assert_refused('monsters.csv: missing columns health_on_curve, defense_on_curve, damage_min_on_curve, damage_max_on_curve')
  end

  test 'monsters and items get their immunities and resistances' do
    edit('monsters.csv', RAT, 'immunities' => 'Poison', 'resistances' => 'fire, cold')
    edit('items.csv', armor_id, 'resistances' => 'poison')
    apply!
    assert_equal [%w[poison], %w[fire cold]], Monster.find(RAT).attributes.values_at('immunities', 'resistances')
    assert_equal [[], %w[poison]], Item.find(armor_id).attributes.values_at('immunities', 'resistances')

    %w[monsters.csv items.csv].each { |file| rewrite(file) { |rows| rows.map { |row| row.except('immunities', 'resistances') } } }
    assert_empty apply!.changes, 'sheets without the columns leave them as they are'
  end

  test 'refuses immunities and resistances that are not damage types' do
    edit('monsters.csv', RAT, 'immunities' => 'posion')
    edit('items.csv', PEBBLE, 'resistances' => 'fire')
    assert_refused("row 2 (Rat): Immunities has 'posion', but must be one of bludgeoning", 'Resistances are only for equipment')
  end

  def armor_id
    Item.find_by!(name: 'Leather Armor').id
  end

  test 'refuses an id that is used twice, and a name that is used twice' do
    edit('items.csv', TWIG, 'name' => 'Pebble')
    assert_refused('Name has already been taken')

    edit('items.csv', TWIG, 'id' => '1')
    assert_refused('id 1 is used by Pebble and Pebble')
  end

  test 'refuses a missing column, an empty file and a missing file' do
    rewrite('monsters.csv') { |rows| rows.map { |row| row.except('level') } }
    @directory.join('items.csv').write(@directory.join('items.csv').readlines.first)
    @directory.join('trade offers.csv').delete

    assert_refused('monsters.csv: missing column level', 'items.csv: has no rows', 'trade offers.csv: the file is missing')
  end

  test 'refuses to rename or retire what the code looks up by name' do
    edit('items.csv', Item.find_by!(name: 'Shortsword').id, 'retired' => 'TRUE')
    edit('items.csv', Item.find_by!(name: 'Amulet of Life').id, 'name' => 'Amulet of Living')
    edit('monsters.csv', Monster.find_by!(name: 'Werewolf').id, 'name' => 'Wolfman')
    edit('items.csv', Item.find_by!(name: 'Nightshade Blossom').id, 'name' => 'Nightshade')

    assert_refused(
      "the code needs 'Nightshade Blossom'", "the code needs 'Shortsword'", "the code needs 'Amulet of Life'",
      "the code needs 'Werewolf'",
    )
  end

  test 'a changed price keeps the same trade offer' do
    offer = TradeOffer.joins(:trade_offer_list).find_by!(item_id: PEBBLE, trade_offer_lists: { name: 'jeweller' })
    edit('trade offers.csv', PEBBLE, 'jeweller_buy' => '$1')
    apply!

    assert_equal 1, offer.reload.buy_offer
  end

  test 'a trade offer that is no longer in the sheet is deleted' do
    rewrite('trade offers.csv') { |rows| rows.reject { |row| row['item_id'] == PEBBLE.to_s } }
    report = apply!

    assert_empty TradeOffer.where(item_id: PEBBLE)
    assert_equal [:delete], report.changes.map(&:action).uniq
  end

  test 'prices can move past each other, but infinite money is refused' do
    edit('trade offers.csv', PEBBLE, 'jeweller_buy' => '$100', 'jeweller_sell' => '$200', 'magic_buy' => '', 'magic_sell' => '')
    apply!
    edit('trade offers.csv', PEBBLE, 'jeweller_buy' => '$1,000', 'jeweller_sell' => '$2,000')
    apply!
    edit('trade offers.csv', PEBBLE, 'magic_sell' => '$900')

    assert_refused('infinite money with Pebble: magic sells it for $900 and jeweller buys it for $1000')
  end

  test 'refuses offers for an unknown item or an unknown shop' do
    add('trade offers.csv', 'item_id' => '9999', 'name' => 'Nothing', 'magic_buy' => '$5')
    assert_refused('there is no item 9999')

    edit('trade offers.csv', PEBBLE, 'bakery_buy' => '$5')
    assert_refused("unknown shop 'bakery'")
  end

  test 'notes what looks outdated without refusing it' do
    edit('items.csv', PEBBLE, 'monsters' => 'Rat')
    edit('trade offers.csv', PEBBLE, 'name' => 'Old name')
    report = apply!

    assert_equal 2, report.notes.grep(/Pebble/).size
  end

  test 'notes that the names of the monsters are gone, but keeps the drops' do
    edit('items.csv', TWIG, 'monsters' => '')
    report = apply!

    assert(report.notes.any? { |note| note.include?("(Twig): dropped_by_monsters means Bat, but 'monsters' is empty") })
    assert_empty report.changes
  end

  test 'notes an item that players can no longer get' do
    edit('items.csv', TWIG, 'dropped_by_monsters' => '', 'monsters' => '')

    assert_lost 'Twig'
  end

  test 'an item is also lost when the only monster that drops it is retired' do
    edit('monsters.csv', BAT, 'retired' => 'TRUE')

    assert_lost 'Twig'
  end

  test 'an item of a type that monsters never drop is lost without a shop' do
    edit('items.csv', TWIG, 'type' => 'Rubbish', 'rarity' => 'Common')

    assert_lost 'Twig'
  end

  test 'an item that a shop sells is not lost' do
    edit('items.csv', TWIG, 'dropped_by_monsters' => '', 'monsters' => '')
    edit('trade offers.csv', TWIG, 'jeweller_sell' => '$90')

    assert_empty apply!.notes.grep(/Twig.*no longer get/)
  end

  test 'a retired item is not noted as lost' do
    edit('items.csv', TWIG, 'retired' => 'TRUE')

    assert_empty apply!.notes.grep(/Twig/)
  end

  test 'items that players could never get are together in one note' do
    notes = import.preview.notes.grep(/nothing drops, sells or hands out/)

    assert_equal 1, notes.size
    assert_includes notes.first, 'Curio'
  end

  private

  def possible(question)
    ActionTypes.all.select(&question).map(&:key).join(', ')
  end

  def monster(id, name, cells = {})
    blank(GameContent::MonsterImporter::COLUMNS + %w[actions immunities resistances]).merge(
      'id' => id.to_s, 'name' => name, 'level' => '1', 'classification' => 'beast', 'description' => 'For tests',
      'drops_gold' => 'TRUE', 'auto_spawn' => 'TRUE', 'actions' => 'basic_attack',
      'health_on_curve' => '10', 'defense_on_curve' => '0', 'damage_min_on_curve' => '1', 'damage_max_on_curve' => '3', **cells,
    )
  end

  def item(id, name, cells = {})
    blank(GameContent::ItemImporter::COLUMNS + %w[monsters actions immunities resistances]).merge(
      'id' => id.to_s, 'draft' => 'FALSE', 'name' => name, 'type' => 'Valuable', 'icon' => 'test', 'stackable' => 'FALSE',
      'two_handed' => 'FALSE', 'rarity' => 'Common', **cells,
    )
  end

  def offers(item_id, name, prices)
    blank(GameContent::TradeOfferImporter::COLUMNS).merge('item_id' => item_id.to_s, 'name' => name, **prices)
  end

  def blank(columns)
    columns.index_with(nil)
  end

  def items_named_in_code
    names = GameContent::NamesInCode.given_out_items + ['Amulet of Loss', 'Amulet of Life']
    names.uniq.each.with_index(100).map { |name, id| item(id, name, STARTING_TYPES.fetch(name, {})) }
  end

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
    write(file, yield(CSV.read(path, headers: true).map(&:to_h)))
  end

  def write(file, rows)
    headers = rows.flat_map(&:keys).uniq
    CSV.open(@directory.join(file), 'w') do |csv|
      csv << headers
      rows.each { |row| csv << row.values_at(*headers) }
    end
  end
end
