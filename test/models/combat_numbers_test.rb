# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# rubocop:disable Rails/SkipsModelValidations
# How much damage fighters do and how much their defense takes off. The rest of a battle's rules are tested with pinned
# numbers (FixedCombatNumbers). See docs/battles.md.
class CombatNumbersTest < ActiveSupport::TestCase
  setup do
    @player = generate_test_user # Level 1 with a Shortsword (attack 8, STR), Leather Armor and Brass Helmet
    @dungeon = Dungeon.create!
    @dungeon.update_columns(name: 'Snake', hp: 1000, max_hp: 1000)
    @dungeon.monster.update_columns(classification: 'beast', defense: 1, min_damage: 4, max_damage: 12)
  end

  def item(type, **attributes)
    Item.create!(id: Item.maximum(:id) + 1, name: "Test #{type} #{Item.count}", type: type, icon: 'test', rarity: 'common', **attributes)
  end

  def equip(item, player = @player)
    player.equip_item(player.gain_item(item), true)
    player.reload.remove_instance_variable(:@equipped_items)
  end

  def unarm(player = @player)
    player.unequip_item(player.weapon)
  end

  def resolver(key, roll: 'hit', actor: @player, target: @dungeon, **options)
    ActionResolver.new(actor: actor, action_type: key, target: target, roll: roll, **options)
  end

  # The result of the first effect on the target
  def hit(key, **options)
    resolver(key, **options).resolve!['effects'].find { |result| result['role'] == 'target' }
  end

  # --- A player's range

  test 'a new player with a Shortsword does 12 to 14' do
    assert_equal 12..14, @player.damage_range_against(@dungeon)
  end

  test 'a level 100 player with STR 16 and attack 14 does 44 to 144' do
    @player.update!(level: 100, ability_score_improvements: ['STR'] * 8)
    equip item('weapon', attack: 14, weapon_ability: 'STR')
    assert_equal 44..144, @player.damage_range_against(@dungeon)
  end

  test 'the weapon decides which ability counts' do
    @player.update!(level: 10, ability_score_improvements: ['DEX'] * 2)
    equip item('weapon', attack: 10, weapon_ability: 'STR')
    assert_equal 16..26, @player.damage_range_against(@dungeon) # 5 + 8 * 10 * 2 / 10, give or take 5
    equip item('weapon', attack: 10, weapon_ability: 'DEX')
    assert_equal 20..30, @player.damage_range_against(@dungeon) # 5 + 10 * 10 * 2 / 10
  end

  test 'gear with a bonus against this kind of monster counts against it, and not against a player' do
    equip item('ring', classification_bonus: 'beast', classification_attack_bonus: 5, classification_defense_bonus: 4)
    assert_equal 20..22, @player.damage_range_against(@dungeon) # 1 + 8 * 13 * 2 / 10
    assert_equal 12..14, @player.damage_range_against(generate_test_user)
    armor = @player.defense
    assert_equal [armor + 4, armor], [@player.defense_against(@dungeon), @player.defense_against(generate_test_user)]
    @dungeon.monster.update_columns(classification: 'undead')
    assert_equal 12..14, @player.damage_range_against(@dungeon)
  end

  test 'fists have attack 3 with STR: 4 to 6 for a new player' do
    unarm
    fists = ActionTypes.find('unarmed_strike')
    assert_equal fists, ActionTypes.basic_attack_of(@player)
    assert_equal 4..6, fists.damage_range(actor: @player, target: @dungeon)

    equip item('ring', attack: 2)
    assert_equal 8..10, fists.damage_range(actor: @player, target: @dungeon), 'other gear counts: 1 + 8 * 5 * 2 / 10'
  end

  test "a move's own attack replaces the weapon's, not the attack of other gear" do
    equip item('ring', attack: 2, classification_bonus: 'beast', classification_attack_bonus: 1)
    assert_equal 9..11, @player.damage_range_against(@dungeon, attack: 3, ability: 'STR') # 1 + 8 * 6 * 2 / 10
  end

  test 'the damage of a hit is in the range, and reaches both ends' do
    @dungeon.monster.update_columns(defense: 0)
    damage = Array.new(60) { |seed| -hit('basic_attack', rng_seed: seed)['hp_delta'] }
    assert_equal [12, 13, 14], damage.uniq.sort
    damage = Array.new(200) { |seed| hit('basic_attack', actor: @dungeon, target: @player, rng_seed: seed)['damage_before_defense'] }
    assert_equal (4..12).to_a, damage.uniq.sort
  end

  # --- Moves with their own attack in their definition

  def valid?(trigger: 'on_use', **schema)
    Effects.validate_definition!({ type: 'damage', damage_type: 'slashing', **schema }, trigger: trigger)
  rescue Effects::DefinitionError
    false
  end

  test 'a definition brings an attack and an ability together, and only with the formula' do
    assert valid?(amount: 'formula')
    assert valid?(amount: 'formula', attack: 3, ability: 'DEX')
    [
      { attack: 3 }, { ability: 'STR' }, { attack: 0, ability: 'STR' }, { attack: '3', ability: 'STR' }, { attack: 3, ability: 'LUC' },
    ].each do |own|
      assert_not valid?(amount: 'formula', **own), own
    end
    assert_not valid?(amount: 5, attack: 3, ability: 'STR')
    assert_not valid?(amount: 'formla')
    assert_not valid?, 'an amount is required'
    assert_not valid?(amount: 'formula', trigger: 'on_tick'), 'conditions have fixed amounts'
  end

  test 'a player can only use the basic attack that goes with their gear, a dungeon always the same' do
    assert_raises(ActionResolverError) { resolver('unarmed_strike').resolve! }
    unarm
    error = assert_raises(ActionResolverError) { resolver('basic_attack').resolve! }
    assert_equal 'Attack needs a weapon. Equip one first.', error.message
    assert resolver('unarmed_strike').resolve!
    assert resolver('basic_attack', actor: @dungeon, target: @player).resolve!
  end

  test 'the button shows the range before defense, or one number if there is only one' do
    attack = ActionTypes.find('basic_attack')
    description = attack.description_against(@dungeon, player: @player)
    assert_equal ['Deals 12-14 damage', { text: '12-14', damage_type: 'bludgeoning' }], [description.text, description.parts.second]
    @player.stub(:damage_range_against, 7..7) { assert_equal 'Deals 7 damage', attack.description_against(@dungeon, player: @player).text }
    @player.stub(:damage_range_against, 1000..1100) do
      assert_operator attack.description_against(@dungeon, player: @player).text.length, :<=, 25
    end
    venom_strike = ActionTypes.find('venom_strike')
    assert_equal '4 damage and poison', venom_strike.description_against(@dungeon, player: @player).text
  end

  test 'a description with a range keeps the rest of the text and its colors' do
    bite = ActionTypes.find('bite_poison').description_with(4..12)
    assert_equal 'Deals 4-12 damage and poison', bite.text
    assert_equal [%w[4-12 piercing], %w[poison poison]], (bite.parts.filter_map { |part| part.values if part[:damage_type] })
    assert_equal 'Deals 7 damage', ActionTypes.find('basic_attack').description_with(7..7).text
    assert_equal '4 damage and poison', ActionTypes.find('venom_strike').description_with(4..12).text, 'its numbers are fixed'
  end

  # --- Defense

  test 'defense comes off after a critical hit has doubled the damage' do
    @dungeon.monster.update_columns(defense: 3)
    seed = 7
    normal = hit('basic_attack', rng_seed: seed)
    critical = hit('basic_attack', roll: 'crit', rng_seed: seed)
    assert_equal normal['damage_before_defense'] * 2, critical['damage_before_defense']
    [normal, critical].each { |result| assert_equal [3, 3 - result['damage_before_defense']], result.values_at('defense', 'hp_delta') }
  end

  test 'if defense takes everything it is a miss, for the poison too' do
    @dungeon.monster.update_columns(defense: 4)
    resolver = resolver('venom_strike')
    resolver.execute!
    first, second = resolver.outcome['effects']
    assert_equal ['miss', true, 4, 4], first.values_at('skipped', 'absorbed', 'damage_before_defense', 'defense')
    assert_equal 'miss', second['skipped']
    assert_equal [1000, false], [@dungeon.reload.hp, @dungeon.affected_by?('poison')]
    assert_equal 'You miss.', BattleNarrator.new(@player, @dungeon).action(@player, resolver.action_type, resolver.outcome).text

    resolver('venom_strike', roll: 'crit').execute!
    assert_equal [996, true], [@dungeon.reload.hp, @dungeon.affected_by?('poison')]
  end

  test 'the monster misses a player whose armor takes everything' do
    @dungeon.monster.update_columns(min_damage: 1, max_damage: 3) # Leather Armor and Brass Helmet: 3
    outcome = resolver('basic_attack', actor: @dungeon, target: @player).resolve!
    assert_equal 3, @player.defense
    line = BattleNarrator.new(@player, @dungeon).action(@dungeon, ActionTypes.find('basic_attack'), outcome)
    assert_equal 'The snake misses you.', line.text
  end

  test 'a cost you pay yourself ignores your defense, and is paid when the hit is absorbed' do
    @dungeon.monster.update_columns(defense: 12)
    resolver('blood_maledict').execute!
    assert_equal [115, 1000], [@player.reload.hp, @dungeon.reload.hp]
    @dungeon.monster.update_columns(defense: 5)
    resolver('blood_maledict').execute!
    assert_equal [110, 993], [@player.reload.hp, @dungeon.reload.hp]
  end

  test 'conditions ignore defense' do
    @dungeon.monster.update_columns(defense: 50)
    @dungeon.apply_condition!('poison', source: @player)
    result = Timecop.freeze(1.minute.from_now) { @dungeon.evaluate_conditions! }
    assert(result.ticks.any? && result.ticks.all? { |tick| tick.hp_delta == -3 })
  end

  test 'player against player: both the range and the defense are those of the players' do
    other = generate_test_user
    result = hit('basic_attack', target: other)
    assert_includes 12..14, result['damage_before_defense']
    assert_equal [3, 3 - result['damage_before_defense']], result.values_at('defense', 'hp_delta')
  end

  # --- The seed

  test 'the same seed gives the same action, in the preview and for real' do
    20.times do |seed|
      preview = resolver('basic_attack', roll: nil, rng_seed: seed).resolve!
      again = resolver('basic_attack', roll: nil, rng_seed: seed).tap(&:execute!).outcome
      assert_equal preview.merge('effects' => nil), again.merge('effects' => nil)
      damage = [preview, again].map { |outcome| outcome['effects'].first.values_at('skipped', 'damage_before_defense', 'hp_delta') }
      assert_equal(*damage)
    end
  end

  test 'a forced roll does not change the damage that the seed gives' do
    seed = (0..).find { |candidate| resolver('basic_attack', roll: nil, rng_seed: candidate).resolve!['roll'] == 'hit' }
    assert_equal hit('basic_attack', roll: nil, rng_seed: seed), hit('basic_attack', roll: 'hit', rng_seed: seed)
    expected = Random.new(seed).tap(&:rand).rand(12..14)
    assert_equal expected, hit('basic_attack', rng_seed: seed)['damage_before_defense']
  end
end
# rubocop:enable Rails/SkipsModelValidations
