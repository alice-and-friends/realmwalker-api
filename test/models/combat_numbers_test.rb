# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

# rubocop:disable Rails/SkipsModelValidations
# How much damage fighters do and how much their defense takes off. The rest of a battle's rules are tested with pinned
# numbers (FixedCombatNumbers). See docs/battles.md.
class CombatNumbersTest < ActiveSupport::TestCase
  setup do
    @player = generate_test_user # Level 1 with a Shortsword (attack 8, STR), Leather Armor and Brass Helmet
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.update_columns(name: 'Snake', hp: 1000, max_hp: 1000)
    @monster_spawn.monster.update_columns(classification: 'beast', defense: 1, min_damage: 4, max_damage: 12)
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

  def resolver(key, roll: 'hit', actor: @player, target: @monster_spawn, **options)
    ActionResolver.new(actor: actor, action_type: key, target: target, roll: roll, **options)
  end

  # The result of the first effect on the target
  def hit(key, **options)
    resolver(key, **options).resolve!['effects'].find { |result| result['role'] == 'target' }
  end

  # --- A player's range

  test 'a new player with a Shortsword does 12 to 14' do
    assert_equal 12..14, @player.damage_range_against(@monster_spawn)
  end

  test 'a level 100 player with STR 16 and attack 14 does 44 to 144' do
    @player.update!(level: 100, ability_score_improvements: ['STR'] * 8)
    equip item('weapon', attack: 14, weapon_ability: 'STR')
    assert_equal 44..144, @player.damage_range_against(@monster_spawn)
  end

  test 'the weapon decides which ability counts' do
    @player.update!(level: 10, ability_score_improvements: ['DEX'] * 2)
    equip item('weapon', attack: 10, weapon_ability: 'STR')
    assert_equal 16..26, @player.damage_range_against(@monster_spawn) # 5 + 8 * 10 * 2 / 10, give or take 5
    equip item('weapon', attack: 10, weapon_ability: 'DEX')
    assert_equal 20..30, @player.damage_range_against(@monster_spawn) # 5 + 10 * 10 * 2 / 10
  end

  test 'gear with a bonus against this kind of monster counts against it, and not against a player' do
    equip item('ring', classification_bonus: 'beast', classification_attack_bonus: 5, classification_defense_bonus: 4)
    assert_equal 20..22, @player.damage_range_against(@monster_spawn) # 1 + 8 * 13 * 2 / 10
    assert_equal 12..14, @player.damage_range_against(generate_test_user)
    armor = @player.defense
    assert_equal [armor + 4, armor], [@player.defense_against(@monster_spawn), @player.defense_against(generate_test_user)]
    @monster_spawn.monster.update_columns(classification: 'undead')
    assert_equal 12..14, @player.damage_range_against(@monster_spawn)
  end

  test 'fists have attack 3 with STR: 4 to 6 for a new player' do
    unarm
    fists = ActionTypes.find('unarmed_strike')
    assert_equal fists, ActionTypes.basic_attack_of(@player)
    assert_equal 4..6, fists.damage_range(actor: @player, target: @monster_spawn)

    equip item('ring', attack: 2)
    assert_equal 8..10, fists.damage_range(actor: @player, target: @monster_spawn), 'other gear counts: 1 + 8 * 5 * 2 / 10'
  end

  test "a move's own attack replaces the weapon's, not the attack of other gear" do
    equip item('ring', attack: 2, classification_bonus: 'beast', classification_attack_bonus: 1)
    assert_equal 9..11, @player.damage_range_against(@monster_spawn, attack: 3, ability: 'STR') # 1 + 8 * 6 * 2 / 10
  end

  test 'the damage of a hit is in the range, and reaches both ends' do
    @monster_spawn.monster.update_columns(defense: 0)
    damage = Array.new(60) { |seed| -hit('basic_attack', rng_seed: seed)['hp_delta'] }
    assert_equal [12, 13, 14], damage.uniq.sort
    damage = Array.new(200) { |seed| hit('basic_attack', actor: @monster_spawn, target: @player, rng_seed: seed)['damage_before_defense'] }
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

  test 'a player can only use the basic attack that goes with their gear, a monster spawn always the same' do
    assert_raises(ActionResolverError) { resolver('unarmed_strike').resolve! }
    unarm
    error = assert_raises(ActionResolverError) { resolver('basic_attack').resolve! }
    assert_equal 'Attack needs a weapon. Equip one first.', error.message
    assert resolver('unarmed_strike').resolve!
    assert resolver('basic_attack', actor: @monster_spawn, target: @player).resolve!
  end

  test 'the button shows the range before defense, or one number if there is only one' do
    attack = ActionTypes.find('basic_attack')
    description = attack.description_against(@monster_spawn, player: @player)
    assert_equal ['Deals 12-14 damage', { text: '12-14', damage_type: 'bludgeoning' }], [description.text, description.parts.second]
    @player.stub(:damage_range_against, 7..7) { assert_equal 'Deals 7 damage', attack.description_against(@monster_spawn, player: @player).text }
    @player.stub(:damage_range_against, 1000..1100) do
      assert_operator attack.description_against(@monster_spawn, player: @player).text.length, :<=, 25
    end
    venom_strike = ActionTypes.find('venom_strike')
    assert_equal '4 damage and poison', venom_strike.description_against(@monster_spawn, player: @player).text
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
    @monster_spawn.monster.update_columns(defense: 3)
    seed = 7
    normal = hit('basic_attack', rng_seed: seed)
    critical = hit('basic_attack', roll: 'crit', rng_seed: seed)
    assert_equal normal['damage_before_defense'] * 2, critical['damage_before_defense']
    [normal, critical].each { |result| assert_equal [3, 3 - result['damage_before_defense']], result.values_at('defense', 'hp_delta') }
  end

  # What the player reads about it
  def told(actor, action_type, outcome)
    BattleNarrator.new(@player).tell(BattleFacts.new(@player, @monster_spawn).action(actor, action_type, outcome)).text
  end

  test 'if defense takes everything it is a miss, for the poison too' do
    @monster_spawn.monster.update_columns(defense: 4)
    resolver = resolver('venom_strike')
    resolver.execute!
    first, second = resolver.outcome['effects']
    assert_equal ['miss', true, 4, 4], first.values_at('skipped', 'absorbed', 'damage_before_defense', 'defense')
    assert_equal 'miss', second['skipped']
    assert_equal [1000, false], [@monster_spawn.reload.hp, @monster_spawn.affected_by?('poison')]
    assert_equal 'Your attack missed.', told(@player, resolver.action_type, resolver.outcome)

    resolver('venom_strike', roll: 'crit').execute!
    assert_equal [996, true], [@monster_spawn.reload.hp, @monster_spawn.affected_by?('poison')]
  end

  test 'the monster misses a player whose armor takes everything' do
    @monster_spawn.monster.update_columns(min_damage: 1, max_damage: 3) # Leather Armor and Brass Helmet: 3
    outcome = resolver('basic_attack', actor: @monster_spawn, target: @player).resolve!
    assert_equal 3, @player.defense
    assert_equal "The snake's attack missed.", told(@monster_spawn, ActionTypes.find('basic_attack'), outcome)
  end

  test 'a cost you pay yourself ignores your defense, and is paid when the hit is absorbed' do
    @monster_spawn.monster.update_columns(defense: 12)
    resolver('blood_maledict').execute!
    assert_equal [115, 1000], [@player.reload.hp, @monster_spawn.reload.hp]
    @monster_spawn.monster.update_columns(defense: 5)
    resolver('blood_maledict').execute!
    assert_equal [110, 993], [@player.reload.hp, @monster_spawn.reload.hp]
  end

  test 'conditions ignore defense' do
    @monster_spawn.monster.update_columns(defense: 50)
    @monster_spawn.apply_condition!('poison', source: @player)
    result = Timecop.freeze(1.minute.from_now) { @monster_spawn.evaluate_conditions! }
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
