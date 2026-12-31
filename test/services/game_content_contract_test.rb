# frozen_string_literal: true

require 'test_helper'

class GameContentContractTest < ActiveSupport::TestCase
  include RealActionTypes # They are what the file is about

  test 'config/contract.json is up to date' do
    assert_equal GameContent::Contract.new.to_json, GameContent::Contract::PATH.read,
                 "config/contract.json doesn't match the code. Run `rake content:contract` and commit the file."
  end

  test 'every list has values, each once' do
    lists = contract.except('contract_version')

    lists.each do |name, values|
      assert_predicate values, :any?, "#{name} is empty"
      keys = name == 'action_types' ? values.pluck('key') : values
      assert_equal keys.uniq, keys, "#{name} has a value twice"
    end
  end

  test 'the values are those of the code' do
    assert_equal ActionTypes.keys, contract['action_types'].pluck('key')
    assert_equal Monster.classifications.keys, contract['classifications']
    assert_equal ['any_time', *Monster.spawn_times.keys, 'never'], contract['spawns']
    assert_equal Item::RARITIES, contract['rarities']
    assert_equal Item::ITEM_TYPES, contract['item_types']
    assert_equal Item::EQUIPMENT_TYPES, contract['equipment_types']
    assert_equal DamageTypes::RESISTIBLE, contract['resistible_damage_types']
    assert_equal ConditionTypes.keys, contract['conditions']
    assert_equal [*Npc::SHOP_TYPES, 'elf'].sort, contract['trade_offer_lists'].sort
  end

  test 'the item types come in two levels, each with a key and a name' do
    categories = contract['item_categories']

    assert_equal Item::CATEGORIES.keys, categories.pluck('key')
    weapons = categories.find { |category| category['key'] == 'weapons' }
    assert_equal 'Weapons', weapons['name']
    assert_equal [{ 'key' => 'melee_weapon', 'name' => 'Melee Weapons' }, { 'key' => 'ranged_weapon', 'name' => 'Ranged Weapons' }],
                 weapons['types']
  end

  test 'an item type key is in one category only, so an item needs to store nothing else' do
    keys = contract['item_categories'].flat_map { |category| category['types'].pluck('key') }

    assert_equal keys.uniq, keys
    keys.each { |key| assert_match(/\A[a-z]+(_[a-z]+)*\z/, key) }
  end

  test 'the version follows the content' do
    version = contract['contract_version']

    assert_match(/\A[0-9a-f]{12}\z/, version)
    assert_equal version, contract['contract_version']
    assert_not_equal version, contract([*ActionTypes.all, definition('roar')])['contract_version']
  end

  test 'a new action type is in it, and a removed one is not' do
    keys = contract([definition('roar', monster_only: true)])['action_types']

    assert_equal ['roar'], keys.pluck('key')
    assert keys.first['monster_only']
    assert_not keys.first['battle_only']
  end

  test 'says whether monsters and items can have it' do
    users = contract['action_types'].to_h { |type| [type['key'], type.values_at('for_monsters', 'for_items')] }

    expected = { 'basic_attack' => [true, true], 'unarmed_strike' => [true, false], 'health_potion' => [false, true],
                 'bite_poison' => [true, false], 'flee' => [false, false], }
    assert_equal expected, users.slice(*expected.keys)
  end

  test 'says in words what each effect does' do
    {
      { type: 'damage', on: 'target', amount: 4, damage_type: 'fire' } => 'Deals 4 fire damage to the target.',
      { type: 'damage', on: 'self', amount: 5, damage_type: 'necrotic' } => 'Deals 5 necrotic damage to the user.',
      { type: 'damage', on: 'target', amount: 'formula', damage_type: 'cold' } =>
        "Deals cold damage to the target, worked out from the user's weapon or the monster's own damage.",
      { type: 'damage', on: 'target', amount: 'formula', attack: 3, ability: 'STR', damage_type: 'cold' } =>
        'Deals cold damage to the target, worked out from attack 3 and STR.',
      { type: 'heal', on: 'target', amount: 25 } => 'Heals the target by 25 HP.',
      { type: 'heal', amount: 2 } => 'Heals the user by 2 HP.',
      { type: 'apply_condition', on: 'target', condition: 'poison' } => 'Gives the target 1 stack of poison.',
      { type: 'apply_condition', on: 'target', condition: 'poison', stacks: 2, max_stacks: 3 } =>
        'Gives the target 2 stacks of poison, up to 3 from the same user.',
      { type: 'apply_condition', on: 'self', condition: 'regeneration' } => 'Gives the user regeneration.',
      { type: 'remove_condition', condition: 'poison' } => 'Removes poison from the user.',
      { type: 'consume_item' } => 'Uses up the item.',
    }.each do |effect, sentence|
      assert_equal sentence, effects_of(definition('move', effects: [effect]))
    end
  end

  test 'joins the sentences, and uses the description when there are no effects' do
    two = definition('move', effects: [{ type: 'consume_item' }, { type: 'heal', amount: 2 }])

    assert_equal 'Uses up the item. Heals the user by 2 HP.', effects_of(two)
    assert_equal 'Ends the battle.', effects_of(ActionTypes.find('flee'))
  end

  test "a monster's move doesn't mention weapons" do
    move = definition('move', monster_only: true, effects: [{ type: 'damage', on: 'target', amount: 'formula', damage_type: 'cold' }])

    assert_equal "Deals cold damage to the target, worked out from the monster's own damage.", effects_of(move)
  end

  test 'refuses an effect it has no words for' do
    error = assert_raises(GameContent::Contract::NoWords) { effects_of(definition('move', effects: [{ type: 'teleport' }])) }

    assert_equal "move: GameContent::Contract has no words for the effect 'teleport'. Add them to #sentence.", error.message
  end

  private

  def contract(action_types = ActionTypes.all)
    JSON.parse(GameContent::Contract.new(action_types: action_types).to_json)
  end

  def effects_of(definition)
    contract([definition])['action_types'].first['effects']
  end

  def definition(key, effects: [], **)
    ActionTypes::Definition.new(
      key: key, name: key.titleize, description: TypedText.new('Does something'), targets: 'enemy',
      effects: effects.map(&:deep_stringify_keys), battle_only: false, monster_only: false, **,
    )
  end
end
