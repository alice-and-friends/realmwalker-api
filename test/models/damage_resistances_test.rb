# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'

# Immunities and resistances of monsters, and of players through what they wear (docs/battles.md).
# Pinned numbers: a basic attack does 5, poison 3 per stack, and nobody has defense.
class DamageResistancesTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.update_columns(name: 'Snake')
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  def monster(**attributes)
    @monster_spawn.monster.update!(abilities: [], **attributes)
    @monster_spawn.reload
  end

  def armor(**attributes)
    Item.find_by!(name: 'Leather Armor').update!(attributes)
    @player = User.find(@player.id)
  end

  def use(key, actor: @player, target: @monster_spawn, roll: 'hit')
    ActionResolver.new(actor: actor, action_type: key, target: target, roll: roll).execute!
  end

  def hps
    [@player.reload[:hp], @monster_spawn.reload[:hp]]
  end

  # --- Damage

  test 'immunity takes away all damage of that type, and only that type' do
    monster(immunities: %w[bludgeoning])
    use('basic_attack')
    assert_equal [100, 100], hps
    use('blood_maledict')
    assert_equal [95, 88], hps
  end

  test 'resistance halves the damage, rounded down, after a critical hit is doubled' do
    monster(resistances: %w[bludgeoning])
    use('basic_attack')
    assert_equal [100, 98], hps
    use('basic_attack', roll: 'crit')
    assert_equal [100, 93], hps
  end

  test 'resistance comes after defense, and a hit that defense absorbs is a miss, not an immunity' do
    FixedCombatNumbers.active = false
    monster(resistances: %w[piercing], immunities: %w[poison], defense: 1)
    use('venom_strike')
    assert_equal 99, hps.last, '(4 - 1) / 2'

    monster(resistances: [], immunities: %w[piercing], defense: 4)
    use('venom_strike')
    assert_empty @monster_spawn.conditions.reload
  end

  test 'what a move costs its user is not reduced' do
    armor(immunities: %w[necrotic])
    use('blood_maledict')
    assert_equal [95, 88], hps
  end

  # --- Conditions

  test 'whoever is immune to the damage of a condition does not get it' do
    monster(immunities: %w[poison])
    use('venom_strike')
    assert_equal [100, 96], hps
    assert_empty @monster_spawn.conditions.reload
  end

  test 'immunity to another part of a hit does not keep the condition away' do
    monster(immunities: %w[piercing])
    use('venom_strike')
    assert_equal 1, @monster_spawn.conditions.reload.count
  end

  test 'a condition does half damage to who resists it, and is reported like that' do
    armor(resistances: %w[poison])
    Timecop.freeze(Time.current) do
      poison = @player.apply_condition!('poison', source: @monster_spawn, stacks: 3)
      assert_equal 4, poison.damage_per_tick, 'half of 9'
      assert_equal(4, @player.conditions_report.find { |entry| entry[:key] == 'poison' }[:damage_per_tick])
      Timecop.travel(poison.next_tick_at)
      @player.settle!
      assert_equal 96, hps.first
    end
  end

  test 'armor that is put on after the poison stops its damage' do
    Timecop.freeze(Time.current) do
      poison = @player.apply_condition!('poison', source: @monster_spawn)
      armor(immunities: %w[poison])
      assert_equal 0, Condition.find(poison.id).damage_per_tick
      Timecop.travel(poison.next_tick_at)
      @player.settle!
      assert_equal 100, hps.first
      assert_equal 1, @player.conditions.count
      Timecop.travel(poison.expires_at)
      User.find(@player.id).settle!
      assert_empty @player.conditions.reload
    end
  end

  test 'the gear is read once, however many ticks are due' do
    poison = @player.apply_condition!('poison', source: @monster_spawn)
    reads = 0
    count = ->(*, payload) { reads += 1 if payload[:sql].include?('immunities') && payload[:sql].include?('inventory_items') }
    ActiveSupport::Notifications.subscribed(count, 'sql.active_record') do
      ConditionEvaluator.evaluate!(User.find(@player.id), now: poison.next_tick_at + (5 * poison.tick_interval_seconds).seconds)
    end
    assert_equal 6, @player.condition_ticks.count
    assert_equal 1, reads
  end

  # --- Gear

  test 'gear only counts when it is worn, does not add up, and immunity beats resistance' do
    armor(resistances: %w[fire])
    Item.find_by!(name: 'Shortsword').update!(resistances: %w[fire cold])
    assert_equal [5, 5, 10], (%w[fire cold acid].map { |type| @player.damage_protection.reduce(10, type) })

    Item.find_by!(name: 'Brass Helmet').update!(immunities: %w[fire])
    assert_equal 0, User.find(@player.id).damage_protection.reduce(10, 'fire')

    @player.inventory_items.each { |item| item.update!(is_equipped: false) }
    assert_equal 10, User.find(@player.id).damage_protection.reduce(10, 'fire')
  end

  test 'an item says what it protects against' do
    item = Item.new(immunities: %w[poison], resistances: %w[fire cold])
    assert_equal ['immune to poison', 'resistant to fire', 'resistant to cold'], item.bonuses
  end

  # --- What is possible

  test 'refuses types that do no damage, repeated types, and the same type twice' do
    [Monster.first!, Item.find_by!(name: 'Leather Armor')].each do |record|
      record.assign_attributes(immunities: %w[poison], resistances: %w[fire bleeding])
      assert_predicate record, :valid?
      [[%w[healing], []], [%w[posion], []], [[], %w[fire fire]], [%w[fire], %w[fire]]].each do |immunities, resistances|
        record.assign_attributes(immunities: immunities, resistances: resistances)
        assert_not record.valid?, [record.class, immunities, resistances].inspect
      end
    end
  end

  test 'refuses protection on an item that nobody can wear' do
    pebble = Item.where.not(type: Item::EQUIPMENT_TYPES).first!
    pebble.resistances = %w[fire]
    assert_not pebble.valid?
  end

  # --- The battle log

  def lines(monster_roll: 'miss', **options)
    battle = Battle.start!(@player, @monster_spawn)
    battle.take_turn!(action_type_key: options.fetch(:key), turn: 1, rng: FixedRolls.new('hit', monster_roll)).told_to(@player)
  end

  test 'the log says who is immune to what, in its color' do
    monster(immunities: %w[poison])
    event = lines(key: 'venom_strike').second
    assert_equal 'The snake loses 4 hitpoints due to your attack. The snake is immune to poison.', event['text']
    assert_includes event['parts'], { 'text' => 'poison', 'damage_type' => 'poison' }
  end

  test 'the log says it too when the hit itself does nothing' do
    armor(immunities: %w[bludgeoning])
    assert_equal 'You are immune to bludgeoning.', lines(key: 'cleanse', monster_roll: 'hit').third['text']
  end
end
