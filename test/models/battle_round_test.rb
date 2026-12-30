# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# One round: the player's move, the monster spawn's reply and the turn tick (docs/battles.md).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack, 10 ticks. An unarmed strike does 5, crits double.
class BattleRoundTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @other_player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    @monster_spawn.update_columns(name: 'Cave Troll')
    [@player, @other_player, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    @battle = Battle.start!(@player, @monster_spawn)
  end

  teardown do
    Timecop.return
  end

  def play(key, *rolls, turn: @battle.next_turn, battle: @battle, item: nil)
    battle.take_turn!(action_type_key: key, turn: turn, inventory_item_id: item&.id, rng: FixedRolls.new(*rolls))
  end

  def all_texts(round)
    round.told_to(round.battle.player).pluck('text')
  end

  # What came of the move, without the line that says what it was
  def texts(round)
    all_texts(round).drop_while { |text| text.start_with?('You use ') }
  end

  def hps
    [@player.reload.hp, @monster_spawn.reload.hp]
  end

  # What the levels that a win gave added to the player's HP
  def hp_from_levels
    User.max_hp_for_level(@player.reload.level) - 100
  end

  # --- The player's move and the reply

  test 'both sides hit' do
    round = play('basic_attack', 'hit', 'hit')

    assert_equal ['The cave troll loses 5 hitpoints due to your attack.', 'You lose 5 hitpoints due to an attack by the cave troll.'], texts(round)
    assert_equal([[100, 100], [100, 95], [95, 95]], round.events.map { |event| [event['player']['hp'], event['opponent']['hp']] })
    assert_equal [95, 95], hps
    assert_equal [1, 2], [round.turn, @battle.next_turn]
    assert_equal([@player, @monster_spawn], @battle.actions.order(:id).map(&:actor))
    assert @battle.reload.battle_ongoing?
  end

  test "every turn starts with the player's move, before anything has come of it" do
    @player.update_columns(hp: 50)
    potion = @player.gain_item(Item.find_by!(name: 'Health Potion'))
    round = play('health_potion', 'hit', 'miss', item: potion)
    assert_equal ['You use Health Potion.', 'You are healed for 25 hitpoints.', "The cave troll's attack missed."], all_texts(round)
    assert_equal([50, 75, 75], round.events.map { |event| event['player']['hp'] })
    assert_equal "#{@player.name} uses Health Potion.", round.told_to(@other_player).first['text']

    assert_equal ['You use Cleanse.', 'You are free of poison.', "The cave troll's attack missed."], all_texts(play('cleanse', 'hit', 'miss'))
    assert_equal ['You flee.'], all_texts(play('flee'))
  end

  test 'a move that is not played, because the opponent is down already, is not in the round' do
    @monster_spawn.update_columns(hp: 0, status: 'defeated')
    assert_equal ['The cave troll has already been defeated.'], all_texts(play('basic_attack')).first(1)
  end

  test 'the round is told to whoever reads it' do
    @player.update_columns(display_name: 'Jane', hp: 3)
    round = play('basic_attack', 'hit', 'hit')
    from_the_other_side = ['Jane uses Attack.', 'You lose 5 hitpoints due to an attack by Jane.', 'Jane loses 5 hitpoints due to your attack. (2 overkill)',
                           'You defeat Jane.',]
    watching = ['Jane uses Attack.', 'The cave troll loses 5 hitpoints due to an attack by Jane.',
                'Jane loses 5 hitpoints due to an attack by the cave troll. (2 overkill)', 'The cave troll defeats Jane.',]
    assert_equal ['You are dead.', from_the_other_side, watching],
                 [texts(round).last, *[@monster_spawn, @other_player].map { |viewer| round.told_to(viewer).pluck('text') }]
    assert_equal([3, 3, 0, 0], round.told_to(@other_player).map { |event| event['player']['hp'] })
  end

  test 'misses and critical hits' do
    assert_equal ['Your attack missed.', "The cave troll's attack missed."], texts(play('basic_attack', 'miss', 'miss'))
    assert_equal [100, 100], hps
    assert_equal 'Critical hit! The cave troll loses 10 hitpoints due to your attack.', texts(play('basic_attack', 'crit', 'miss')).first
    assert_equal [100, 90], hps
  end

  # A monster with an ability rolls for its move first
  def play_against_ability(move_roll, *rolls)
    @monster_spawn.monster.update!(abilities: %w[bite_poison])
    seeds = FixedRolls.new(*rolls)
    rng = Object.new
    rng.define_singleton_method(:rand) { |max| max == 2 ? move_roll : seeds.rand(max) }
    @battle.take_turn!(action_type_key: 'basic_attack', turn: @battle.next_turn, rng: rng)
  end

  test 'a monster with Bite does its normal damage with it, and poisons' do
    round = play_against_ability(1, 'miss', 'hit')

    assert_equal ['Your attack missed.', 'You lose 5 hitpoints due to an attack by the cave troll. You are poisoned.',
                  "You lose 3 hitpoints due to the cave troll's poison.",], texts(round)
    assert_equal [92, 100], hps
    assert_equal %w[basic_attack bite_poison], @battle.actions.order(:id).pluck(:action_type_key)
  end

  test 'another Bite keeps the poison at one stack, and makes it last longer' do
    2.times { play_against_ability(1, 'miss', 'hit') }
    poison = @player.conditions.reload.first
    assert_equal 1, poison.stacks
    assert_equal 9, poison.ticks_left, 'the full 10 turns, of which this one is over'
    assert_equal [84, 100], hps # Twice 5 and 3
  end

  test 'a Bite that misses does nothing' do
    assert_equal ['Your attack missed.', "The cave troll's attack missed."], texts(play_against_ability(1, 'miss', 'miss'))
    assert_equal [100, 100], hps
    assert_empty @player.conditions.reload
  end

  test 'a monster with Bite uses its basic attack in its other turns' do
    assert_equal ['Your attack missed.', 'You lose 5 hitpoints due to an attack by the cave troll.'], texts(play_against_ability(0, 'miss', 'hit'))
    assert_equal [95, 100], hps
  end

  test "a player can't use a monster's ability" do
    error = assert_raises(Battle::InvalidMove) { play('bite_poison', 'hit', 'hit') }
    assert_equal 'Bite is only for monsters.', error.message
    assert_equal [100, 100], hps
    assert_equal 0, @battle.rounds.count
  end

  test 'the same seed plays the same round' do
    other_battle = Battle.start!(@other_player, @monster_spawn)
    rounds = [@battle, other_battle].map { |battle| battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: Random.new(7)) }
    assert_equal texts(rounds.first), texts(rounds.second)
  end

  test 'a potion uses the turn and the item' do
    @player.update_columns(hp: 50)
    potion = @player.gain_item(Item.find_by!(name: 'Health Potion'))
    round = play('health_potion', 'hit', 'miss', item: potion) # A potion never rolls

    assert_equal ['You are healed for 25 hitpoints.', "The cave troll's attack missed."], texts(round)
    assert_not InventoryItem.exists?(potion.id)
  end

  test 'refused moves change nothing' do
    others_potion = @other_player.gain_item(Item.find_by!(name: 'Health Potion'))
    [['no_such_move', nil], ['health_potion', nil], ['health_potion', others_potion], ['skip', nil]].each do |key, item|
      assert_raises(Battle::InvalidMove, key) { play(key, 'hit', 'hit', item: item) }
    end
    assert_equal [100, 100], hps
    assert_equal [0, 0], [@battle.rounds.count, @battle.actions.count]
    assert InventoryItem.exists?(others_potion.id)
  end

  # --- The turn tick

  test 'poison from this battle ticks once per turn, whatever the time' do
    round = play('venom_strike', 'hit', 'miss')
    assert_equal 'The cave troll loses 4 hitpoints due to your attack. The cave troll is poisoned.', texts(round).first
    assert_equal 'The cave troll loses 3 hitpoints due to your poison.', texts(round).last
    assert_equal [{ 'key' => 'poison', 'name' => 'Poisoned', 'harmful' => true, 'damage_type' => 'poison', 'stacks' => 1, 'expires_in_seconds' => nil,
                    'next_tick_in_seconds' => nil, 'damage_per_tick' => 3, 'blocks_regeneration' => false, 'turns_left' => 10 }], round.events.second['opponent']['conditions']
    assert_equal 9, round.events.last['opponent']['conditions'].first['turns_left']
    assert_equal 93, @monster_spawn.reload.hp

    Timecop.freeze(@t0 + 1.hour)
    play('basic_attack', 'miss', 'miss')
    assert_equal 90, @monster_spawn.reload.hp
  end

  test "poison from another player's battle and from outside battles doesn't tick on this battle's turns" do
    other_battle = Battle.start!(@other_player, @monster_spawn)
    @monster_spawn.apply_condition!('poison', source: @other_player, battle: other_battle)
    outside = @monster_spawn.apply_condition!('poison', source: @other_player)

    3.times { play('basic_attack', 'miss', 'miss') }
    assert_equal 100, @monster_spawn.reload.hp

    round = play('basic_attack', 'miss', 'miss', battle: other_battle, turn: 1)
    assert_match(/due to your poison\.\z/, texts(round).last)
    assert_equal 97, @monster_spawn.reload.hp

    Timecop.freeze(@t0 + 1.minute)
    play('basic_attack', 'miss', 'miss')
    assert_equal 94, @monster_spawn.reload.hp, 'the one from outside runs on real time'
    assert_not outside.reload.paused?
  end

  test 'every condition the player has ticks, also from before the battle, and wears off' do
    @battle.abandon!
    @player.apply_condition!('poison', source: @monster_spawn, duration_seconds: 60)
    @battle = Battle.start!(@player, @monster_spawn)

    round = play('basic_attack', 'miss', 'miss')
    assert_equal ["You lose 3 hitpoints due to the cave troll's poison.", 'The poison on you wears off.'], texts(round).last(2)
    assert_empty round.events.last['player']['conditions']
    assert_equal 97, @player.reload.hp
  end

  # --- The order of the ticks: first applied first, across both sides

  # Poison on both sides (3 damage per stack), the player's applied `player_at` seconds after t0 and the monster spawn's `monster_spawn_at`
  def poison_both(player_at:, monster_spawn_at:)
    { @player => [player_at, @monster_spawn], @monster_spawn => [monster_spawn_at, @player] }.sort_by { |_, (at, _)| at }.map do |subject, (at, source)|
      Timecop.freeze(@t0 + at.seconds) { subject.apply_condition!('poison', source: source, battle: @battle) }
    end
    Timecop.freeze(@t0 + 10.seconds)
  end

  YOUR_POISON = 'The cave troll loses 3 hitpoints due to your poison.'
  ITS_POISON = "You lose 3 hitpoints due to the cave troll's poison."

  test 'the older condition ticks first, whichever side it is on' do
    poison_both(player_at: 2, monster_spawn_at: 1)
    round = play('basic_attack', 'miss', 'miss')
    assert_equal [YOUR_POISON, ITS_POISON], texts(round).last(2)
    assert_equal([[100, 97], [97, 97]], round.events.last(2).map { |event| [event['player']['hp'], event['opponent']['hp']] })
    assert_equal([9, 10], round.events[-2].values_at('opponent', 'player').map { |side| side['conditions'].first['turns_left'] },
                 'each event shows the conditions right after it')
    assert_equal [YOUR_POISON, ITS_POISON], texts(play('basic_attack', 'miss', 'miss')).last(2), 'the same order every turn'
  end

  test 'the older condition ticks first when it is on the player' do
    poison_both(player_at: 1, monster_spawn_at: 2)
    assert_equal [ITS_POISON, YOUR_POISON], texts(play('basic_attack', 'miss', 'miss')).last(2)
  end

  test 'both would go down: the older poison on the monster spawn wins the battle, and the player lives' do
    poison_both(player_at: 2, monster_spawn_at: 1)
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 3) }
    round = play('basic_attack', 'miss', 'miss')

    assert_equal [YOUR_POISON, 'You defeat the cave troll.'], texts(round).last(2)
    assert_equal 'won', @battle.reload.end_reason
    assert_equal [3 + hp_from_levels, 0], hps
    assert_equal 0, Action.deaths_of(@player).count
    assert_equal 0, @player.condition_ticks.count, "the player's poison didn't tick"
    assert_equal 10, @player.conditions.first.ticks_left, 'and kept that tick'
  end

  test 'both would go down: the older poison on the player loses the battle, and the monster spawn lives' do
    poison_both(player_at: 1, monster_spawn_at: 2)
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 3) }
    round = play('basic_attack', 'miss', 'miss')

    assert_equal [ITS_POISON, 'The cave troll defeats you.', 'You are dead.'], texts(round).last(3)
    assert_equal 'lost', @battle.reload.end_reason
    assert_equal [0, 3], hps
    assert_equal 1, Action.deaths_of(@player).count
    assert_equal 0, @monster_spawn.condition_ticks.count
  end

  test 'conditions applied at the same moment tick in the order they were created' do
    [[@monster_spawn, @player], [@player, @monster_spawn]].each do |first, second|
      battle = @battle
      first.apply_condition!('poison', source: second, battle: battle)
      second.apply_condition!('poison', source: first, battle: battle)
      expected = first == @player ? [ITS_POISON, YOUR_POISON] : [YOUR_POISON, ITS_POISON]
      assert_equal expected, texts(play('basic_attack', 'miss', 'miss')).last(2)

      @battle.abandon!
      [@player, @monster_spawn].each { |entity| entity.conditions.delete_all }
      @battle = Battle.start!(@player, @monster_spawn)
    end
  end

  test 'applied_at decides before the id' do
    poison_both(player_at: 1, monster_spawn_at: 2)
    @monster_spawn.conditions.first.update_columns(applied_at: @t0)
    assert_equal [YOUR_POISON, ITS_POISON], texts(play('basic_attack', 'miss', 'miss')).last(2)
  end

  test 'stacks tick together as one event, in the place of the first one' do
    poison_both(player_at: 2, monster_spawn_at: 1)
    Timecop.freeze(@t0 + 20.seconds)
    @monster_spawn.apply_condition!('poison', source: @player, battle: @battle, stacks: 2)
    round = play('basic_attack', 'miss', 'miss')

    assert_equal ['The cave troll loses 9 hitpoints due to your poison.', ITS_POISON], texts(round).last(2)
    assert_equal 1, @monster_spawn.condition_ticks.count
  end

  test 'a poison that kills with its last tick is gone' do
    @player.apply_condition!('poison', source: @monster_spawn, battle: @battle, duration_seconds: 60)
    @player.update_columns(hp: 3)
    round = play('basic_attack', 'miss', 'miss')
    assert_equal [ITS_POISON, 'The cave troll defeats you.', 'You are dead.'], texts(round).last(3)
    assert_not @player.reload.affected_by?('poison')
  end

  # --- Unable to act (test-only condition: no game condition prevents acting now)

  test 'a player who cannot act can only skip; the monster spawn still replies and the turn ticks' do
    @player.apply_condition!('test_stun', source: @monster_spawn, battle: @battle)
    @player.apply_condition!('poison', source: @monster_spawn, battle: @battle)
    %w[basic_attack flee].each { |key| assert_raises(Battle::InvalidMove, key) { play(key, 'hit', 'hit') } }

    round = play('skip', 'hit')
    assert_equal ["You can't act this turn.", 'You lose 5 hitpoints due to an attack by the cave troll.', 'The test stun on you wears off.',
                  "You lose 3 hitpoints due to the cave troll's poison."], texts(round)
    assert_equal [92, 100], hps

    assert_raises(Battle::InvalidMove) { play('skip', 'hit') }
    assert_equal 2, play('basic_attack', 'hit', 'miss').turn
  end

  test 'what a player puts on a monster spawn only counts in their own battle' do
    other_battle = Battle.start!(@other_player, @monster_spawn)
    @monster_spawn.apply_condition!('test_stun', source: @player, battle: @battle)
    @monster_spawn.apply_condition!('test_sunder', source: @player, battle: @battle)
    assert_equal([-2, 0, 0], [@battle, other_battle, nil].map { |battle| @monster_spawn.condition_modifier(:defense, battle: battle) })

    other_round = play('basic_attack', 'miss', 'hit', battle: other_battle, turn: 1)
    assert_equal 'You lose 5 hitpoints due to an attack by the cave troll.', texts(other_round).last
    assert_empty other_round.events.last['opponent']['conditions']

    round = play('basic_attack', 'miss')
    assert_equal "The cave troll can't act this turn.", texts(round).second
    assert_equal ['Your attack missed.', 'You lose 5 hitpoints due to an attack by the cave troll.'], texts(play('basic_attack', 'miss', 'hit')).first(2)
  end

  # --- Endings

  # What a win gives is tested in BattleRewardsTest. The monster always drops this one item, so nothing depends on luck.
  test 'the last event of a win shows the HP from before the new level, which only the battle itself has' do
    @player.update_columns(hp: 90)
    @monster_spawn.update_columns(hp: 5)
    round = play('basic_attack', 'hit')

    assert_operator @player.reload.level, :>, 1
    assert_equal([90, 90, 90], round.events.map { |event| event['player']['hp'] })
    assert_equal 90 + hp_from_levels, @player.hp
  end

  test 'the monster spawn at 0 HP ends the battle as won, without a reply, and gives its loot' do
    @monster_spawn.update_columns(hp: 5)
    crystal = Item.always.first!
    @monster_spawn.monster.lootable_items = [crystal]
    items = @player.inventory.inventory_items.pluck(:item_id)
    round = play('basic_attack', 'hit')

    assert_equal ['The cave troll loses 5 hitpoints due to your attack.', 'You defeat the cave troll.'], texts(round)
    @battle.reload
    assert_equal ['completed', 'won', @player], [@battle.status, @battle.end_reason, @battle.winner]
    assert_not @player.reload.conditions_paused?
    assert_equal (items + [crystal.id]).sort, @player.inventory.inventory_items.reload.pluck(:item_id).sort
    assert_equal ['defeated', @t0], [@monster_spawn.reload.status, @monster_spawn.defeated_at]
    assert_equal [@player], @monster_spawn.defeated_by.to_a
  end

  test 'another player still in battle with a defeated monster spawn wins on the next move, and it is not defeated twice' do
    other_battle = Battle.start!(@other_player, @monster_spawn)
    @monster_spawn.update_columns(hp: 5)
    play('basic_attack', 'hit')

    Timecop.freeze(@t0 + 1.minute)
    round = play('basic_attack', battle: other_battle, turn: 1)
    assert_equal ['The cave troll has already been defeated.'], texts(round)
    assert_equal ['won', @other_player], [other_battle.reload.end_reason, other_battle.winner]
    assert_equal ['defeated', @t0], [@monster_spawn.reload.status, @monster_spawn.defeated_at]
  end

  test 'losing and fleeing leave the monster spawn active' do
    play('flee')
    assert @monster_spawn.reload.active?

    @battle = Battle.start!(@player, @monster_spawn)
    @player.update_columns(hp: 5)
    play('basic_attack', 'miss', 'hit')
    assert_equal 'lost', @battle.reload.end_reason
    assert @monster_spawn.reload.active?
  end

  test 'the player at 0 HP loses the battle and dies, and the monster spawn takes the items' do
    @player.gains_or_loses_xp(700)
    shortsword = give_spare_shortsword(@player) # Not equipped
    @player.update_columns(hp: 5)
    round = play('unarmed_strike', 'miss', 'hit')

    assert_equal ['The cave troll defeats you.', 'You are dead.'], texts(round).last(2)
    @battle.reload
    assert_equal ['completed', 'lost', @monster_spawn], [@battle.status, @battle.end_reason, @battle.winner]
    assert_operator @player.reload.xp, :<, 700
    assert @player.dead?
    assert_equal @monster_spawn.inventory, shortsword.reload.inventory
    assert_includes @battle.death['items_lost'], { 'name' => 'Shortsword', 'quantity' => 1, 'text' => 'a Shortsword' }
  end

  # What the summary lists as lost is exactly what moved from the player to the monster spawn
  test 'a monster spawn without an inventory gets one to take the items of a dead player' do
    @monster_spawn.inventory.destroy!
    give_spare_shortsword(@player)
    before = @player.inventory.inventory_items.reload.map(&:name)
    @player.update_columns(hp: 5)
    play('unarmed_strike', 'miss', 'hit')

    kept = Inventory.find_by!(user: @player).inventory_items.map(&:name)
    taken = MonsterSpawn.find(@monster_spawn.id).inventory.inventory_items.map(&:name)
    lost = @battle.reload.death['items_lost'].flat_map { |item| [item['name']] * item['quantity'] }
    assert_includes taken, 'Shortsword'
    assert_equal lost.sort, taken.sort
    assert_equal before.sort, (kept + taken).sort
  end

  test 'if the items cannot be moved, the death is rolled back too' do
    give_spare_shortsword(@player)
    @player.update_columns(hp: 5)
    InventoryItem.set_callback(:save, :before, :refuse_in_test)
    InventoryItem.define_method(:refuse_in_test) { throw :abort }
    assert_raises(ActiveRecord::RecordNotSaved) { play('unarmed_strike', 'miss', 'hit') }

    assert_equal [5, 100], hps
    assert @battle.reload.battle_ongoing?
    assert_equal 0, Action.deaths_of(@player).count
  ensure
    InventoryItem.skip_callback(:save, :before, :refuse_in_test)
    InventoryItem.remove_method(:refuse_in_test)
  end

  test 'a move whose cost kills the player never hits, and loses the battle' do
    @player.update_columns(hp: 5)
    @monster_spawn.update_columns(hp: 12)
    round = play('blood_maledict', 'hit')
    assert_equal ['You lose 5 hitpoints due to your own attack.', 'The cave troll defeats you.', 'You are dead.'], texts(round)
    assert_equal ['lost', @monster_spawn], [@battle.reload.end_reason, @battle.winner]
    assert_equal [0, 12], hps
    assert_equal 1, Action.deaths_of(@player).count
  end

  test 'a move whose cost the player survives hits, and can win' do
    @player.update_columns(hp: 6)
    @monster_spawn.update_columns(hp: 12)
    round = play('blood_maledict', 'hit')
    assert_equal 'You defeat the cave troll.', texts(round).last
    assert_equal 'won', @battle.reload.end_reason
    assert_equal [1 + hp_from_levels, 0], hps
    assert_equal 0, Action.deaths_of(@player).count
  end

  # Effects can't do this: each has one recipient, and the first to go down decides. Only setting HP by hand can.
  test 'if both are down the player wins, but dies too' do
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 0) }
    round = play('basic_attack')
    assert_equal ['The cave troll has already been defeated.', 'You are dead.'], texts(round)
    assert_equal 'won', @battle.reload.end_reason
    assert_equal 1, Action.deaths_of(@player).count
  end

  # Plays with a reply that has these effects, instead of the unarmed strike
  def play_with_reply(*effects)
    reply = ActionTypes.find('basic_attack').dup
    reply.effects = effects
    original = ActionTypes.method(:find)
    ActionTypes.stub(:find, ->(key) { key == 'basic_attack' ? reply : original.call(key) }) do
      play('cleanse', 'hit', 'hit')
    end
  end

  test 'the first effect of a reply that takes the player down decides, and the rest of the reply does not run' do
    kill = { 'type' => 'damage', 'on' => 'target', 'amount' => 5, 'damage_type' => 'piercing' }
    monster_spawns_own_cost = { 'type' => 'damage', 'on' => 'self', 'amount' => 100, 'damage_type' => 'necrotic' }
    @player.update_columns(hp: 5)
    @monster_spawn.apply_condition!('poison', source: @player, battle: @battle)
    play_with_reply(kill, monster_spawns_own_cost)

    assert_equal 'lost', @battle.reload.end_reason
    assert_equal [0, 100], hps, "neither the monster spawn's own cost nor the poison on it"
    assert_equal [nil, 'down'], @battle.actions.find_by!(actor: @monster_spawn, action_type_key: 'basic_attack').result_data['effects'].pluck('skipped')
    assert_equal 0, @monster_spawn.condition_ticks.count
  end

  test 'the first effect of a reply that takes the monster spawn down decides too' do
    monster_spawns_own_cost = { 'type' => 'damage', 'on' => 'self', 'amount' => 100, 'damage_type' => 'necrotic' }
    kill = { 'type' => 'damage', 'on' => 'target', 'amount' => 100, 'damage_type' => 'piercing' }
    play_with_reply(monster_spawns_own_cost, kill)

    assert_equal 'won', @battle.reload.end_reason
    assert_equal [100, 0], hps
  end

  test 'one tick with two effects is decided by the first, and wearing off does nothing then' do
    recoil = TestConditionTypes::SUNDER.dup
    hurt = ->(role, amount) { { 'type' => 'damage', 'on' => role, 'amount' => amount, 'damage_type' => 'necrotic' } }
    recoil.duration_seconds = 60 # One turn
    recoil.effects = { 'on_tick' => [hurt.call('self', 3), hurt.call('source', 100)], 'on_expire' => [hurt.call('source', 100)] }
    replace_constant(ConditionTypes, :DEFINITIONS, ConditionTypes::DEFINITIONS.merge('test_sunder' => recoil).freeze)
    @player.apply_condition!('test_sunder', source: @monster_spawn, battle: @battle)
    @player.update_columns(hp: 3)
    play('basic_attack', 'miss', 'miss')

    assert_equal 'lost', @battle.reload.end_reason
    assert_equal [0, 100], hps
    assert_not @player.reload.affected_by?('test_sunder')
  end

  test 'a refused move applies no penalties' do
    @player.update_columns(hp: 0)
    assert_raises(Battle::InvalidMove) { play('no_such_move') }
    assert_equal 0, Action.deaths_of(@player).count
  end

  test 'a tick can end the battle, either way' do
    @monster_spawn.update_columns(hp: 7)
    round = play('venom_strike', 'hit', 'miss')
    assert_equal ['The cave troll loses 3 hitpoints due to your poison.', 'You defeat the cave troll.'], texts(round).last(2)
    assert @monster_spawn.reload.defeated?

    @monster_spawn.update_columns(hp: 100, status: 'active', defeated_at: nil)
    @battle = Battle.start!(@player, @monster_spawn)
    @player.apply_condition!('poison', source: @monster_spawn, battle: @battle)
    @player.update_columns(hp: 3)
    play('basic_attack', 'miss', 'miss')
    assert_equal 'lost', @battle.reload.end_reason
  end

  test 'a monster spawn that went down since the last turn ends the battle on the next move' do
    @monster_spawn.update_columns(hp: 0)
    round = play('basic_attack')
    assert_equal ['The cave troll has already been defeated.'], texts(round)
    assert_equal 'won', @battle.reload.end_reason
    assert @monster_spawn.reload.defeated?, 'also if its HP was set to 0 by hand'
  end

  # --- Flee

  test 'fleeing ends the battle with the carry-over rules and without a reply' do
    @player.apply_condition!('poison', source: @monster_spawn, battle: @battle)
    @monster_spawn.apply_condition!('poison', source: @player, battle: @battle)
    round = play('flee')

    assert_equal ['You flee.'], texts(round)
    assert_equal %w[completed fled], [@battle.reload.status, @battle.end_reason]
    assert_nil @battle.winner_id
    assert_equal ['poison'], round.events.last['player']['conditions'].pluck('key')
    assert_empty round.events.last['opponent']['conditions']
    assert_not @monster_spawn.reload.affected_by?('poison')
    assert_not @player.reload.conditions_paused?
    assert_equal [100, 100], hps
  end

  # --- Playing a turn again

  test 'a turn that was already played returns the stored round, also after the battle ended' do
    first = play('basic_attack', 'hit', 'hit')
    assert_equal first, play('venom_strike', turn: 1)
    assert_equal [95, 95], hps
    assert_equal 2, @battle.actions.count

    last = play('flee')
    assert_equal last, play('flee', turn: 2)
    assert_raises(Battle::NotOngoing) { play('basic_attack', turn: 3) }
  end

  test 'refuses a turn that is not the next one' do
    [0, 2].each { |turn| assert_raises(Battle::StaleTurn) { play('basic_attack', 'hit', 'hit', turn: turn) } }
  end

  # --- Outside the round

  test 'a player in battle cannot act outside it, and battle moves need a battle' do
    outside = ActionResolver.new(actor: @player, action_type: 'basic_attack', target: @monster_spawn)
    error = assert_raises(ActionResolverError) { outside.execute! }
    assert_equal 'You are in a battle.', error.message
    assert_raises(ActionResolverError) { ActionResolver.new(actor: @other_player, action_type: 'flee').execute! }
  end
end

# Two real database connections: the same turn sent twice at once is played once. Transactional tests share one
# connection between threads, so they are off here and the test removes its own rows.
class BattleRoundConcurrencyTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  self.use_transactional_tests = false

  setup do
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    @battle = Battle.start!(@player, @monster_spawn)
  end

  teardown do
    @battle.destroy!
    @monster_spawn.destroy!
    @player.destroy!
  end

  test 'the same turn sent twice at once is played once' do
    rounds = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Battle.find(@battle.id).take_turn!(action_type_key: 'basic_attack', turn: 1)
        end
      end
    end.map(&:value)

    assert_equal 1, rounds.map(&:id).uniq.size
    assert_equal 2, @battle.actions.count
  end
end
