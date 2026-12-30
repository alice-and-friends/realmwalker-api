# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# Starting and ending battles, and which conditions are carried out of them (docs/conditions.md).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack every 60 s for 10 min.
class BattleTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @other_player = generate_test_user
    @dragon = MonsterSpawn.create!
    [@player, @other_player, @dragon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  def at(offset)
    Timecop.freeze(@t0 + offset)
  end

  # --- start!

  test "starting pauses the player's conditions but not the monster spawn's" do
    @player.apply_condition!('poison', source: @dragon)
    @dragon.apply_condition!('poison', source: @other_player)

    at(2.minutes)
    battle = Battle.start!(@player, @dragon)

    assert battle.battle_ongoing?
    assert @player.conditions_paused?, "the caller's object is up to date"
    assert_not @dragon.reload.conditions_paused?
    assert_equal [94, 94], [@player[:hp], @dragon[:hp]], 'both sides are settled first'

    at(4.minutes)
    [@player, @dragon].each(&:evaluate_conditions!)
    assert_equal 94, @player.reload.hp
    assert_equal 88, @dragon.reload.hp
  end

  test 'a PvP battle pauses both players' do
    battle = Battle.start!(@player, @other_player)
    assert @player.conditions_paused?
    assert @other_player.conditions_paused?

    battle.abandon!
    assert_not @player.conditions_paused?
    assert_not @other_player.conditions_paused?
    assert_not @other_player.reload.conditions_paused?
  end

  test 'refuses participants without HP' do
    @player.update_columns(hp: 0)
    error = assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @dragon) }
    assert_match(/Player has no HP left/, error.message)

    @player.update_columns(hp: 50)
    @dragon.update_columns(hp: 0)
    error = assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @dragon) }
    assert_match(/Opponent has no HP left/, error.message)
    assert_not @player.reload.conditions_paused?
    assert_equal 0, Battle.count
  end

  test 'refuses a player whose poison has taken the last HP by now' do
    @player.update_columns(hp: 3)
    @player.apply_condition!('poison', source: @dragon)
    at(2.minutes)
    assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @dragon) }
  end

  test 'refuses a defeated monster spawn, yourself and things that cannot fight' do
    assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @player) }
    assert_raises(ArgumentError) { Battle.start!(@player, Npc.first) }

    @dragon.defeated!
    error = assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @dragon) }
    assert_match(/already defeated/, error.message)
  end

  test 'refuses a player who is already in an ongoing battle, on either side' do
    Battle.start!(@player, @other_player)
    third = generate_test_user

    assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@player, @dragon) }
    assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(@other_player, @dragon) }
    assert_raises(ActiveRecord::RecordInvalid) { Battle.start!(third, @other_player) }
    assert Battle.start!(third, @dragon)
    assert_equal 2, Battle.ongoing.count
  end

  test 'several players can battle the same monster spawn' do
    Battle.start!(@player, @dragon)
    assert Battle.start!(@other_player, @dragon)
  end

  # --- end!

  test "abandoning resumes the player's conditions where they were" do
    @player.apply_condition!('poison', source: @dragon)
    at(90.seconds)
    battle = Battle.start!(@player, @dragon)
    at(1.hour)
    battle.abandon!

    assert battle.battle_abandoned?
    assert_equal ['abandoned', @t0 + 1.hour, nil], [battle.end_reason, battle.ended_at, battle.winner_id]
    assert_not @player.conditions_paused?
    assert_equal 97, @player.reload.hp

    at(1.hour + 29.seconds)
    assert_empty @player.evaluate_conditions!.ticks
    at(1.hour + 30.seconds)
    assert_equal 1, @player.evaluate_conditions!.ticks.size
  end

  test 'ending with a winner completes the battle' do
    battle = Battle.start!(@player, @dragon).end!(reason: :won, winner: @player)
    assert battle.battle_completed?
    assert_equal ['won', @player], [battle.end_reason, battle.reload.winner]

    battle = Battle.start!(@player, @dragon).end!(reason: 'died', winner: @dragon)
    assert_equal @dragon, battle.reload.winner
  end

  test 'refuses a second end, unknown reasons and outside winners' do
    battle = Battle.start!(@player, @dragon)
    assert_raises(ArgumentError) { battle.end!(reason: 'bored') }
    assert_raises(ArgumentError) { battle.end!(reason: 'won', winner: @other_player) }

    stale = Battle.find(battle.id)
    battle.end!(reason: 'fled')
    assert_raises(Battle::NotOngoing) { stale.abandon! }
    assert_equal 'fled', battle.reload.end_reason
  end

  # --- Which conditions are carried out

  test 'poison the player got during battle stays and runs on real time afterwards' do
    battle = Battle.start!(@player, @dragon)
    poison = @player.apply_condition!('poison', source: @dragon, battle: battle)
    assert_equal battle, poison.battle
    assert poison.paused?

    at(10.minutes)
    battle.end!(reason: 'fled')
    poison.reload
    assert_nil poison.battle_id
    assert_not poison.paused?
    assert_equal 100, @player.reload.hp

    at(12.minutes)
    @player.evaluate_conditions!
    assert_equal 94, @player.reload.hp
  end

  test "poison the monster spawn got during battle is removed at the end, but not poison from before or from others' battles" do
    before = @dragon.apply_condition!('poison', source: @player)
    battle = Battle.start!(@player, @dragon)
    other_battle = Battle.start!(@other_player, @dragon)
    during = @dragon.apply_condition!('poison', source: @player, battle: battle)
    others = @dragon.apply_condition!('poison', source: @other_player, battle: other_battle)
    assert_not_equal before, during

    battle.abandon!
    assert_equal [before.id, others.id], @dragon.conditions.order(:id).pluck(:id)
    assert_nil before.reload.paused_at
    assert others.reload.paused?
  end

  test 'a stun is removed from the player at the end' do
    battle = Battle.start!(@player, @dragon)
    @player.apply_condition!('test_stun', source: @dragon, battle: battle)
    battle.abandon!
    assert_not @player.affected_by?('test_stun')
  end

  test 'a stun from before the battle is only removed at the end if it was renewed in battle' do
    @player.apply_condition!('test_stun', source: @dragon)
    Battle.start!(@player, @dragon).abandon!
    assert @player.affected_by?('test_stun')

    battle = Battle.start!(@player, @dragon)
    @player.apply_condition!('test_stun', source: @dragon, battle: battle)
    battle.abandon!
    assert_not @player.affected_by?('test_stun')
  end

  test "a condition on a monster spawn from a battle doesn't tick by real time while the battle runs" do
    battle = Battle.start!(@player, @dragon)
    poison = @dragon.apply_condition!('poison', source: @player, battle: battle)
    at(1.hour)
    assert_empty @dragon.evaluate_conditions!.ticks
    assert_equal 100, @dragon.reload.hp
    assert Condition.exists?(poison.id), "it doesn't expire by real time either"
  end

  test 'reapplying during battle: separate from the old one on a monster spawn, same one on the player' do
    2.times { @dragon.apply_condition!('poison', source: @player) }
    @player.apply_condition!('poison', source: @dragon)
    battle = Battle.start!(@player, @dragon)
    2.times { @dragon.apply_condition!('poison', source: @player, battle: battle) }
    @player.apply_condition!('poison', source: @dragon, battle: battle)

    assert_equal [[nil, 2], [battle.id, 2]], @dragon.conditions.order(:id).pluck(:battle_id, :stacks)
    assert_equal [[nil, 2]], @player.conditions.pluck(:battle_id, :stacks)

    @dragon.apply_condition!('poison', source: @player)
    assert_equal [[nil, 3], [battle.id, 2]], @dragon.conditions.order(:id).pluck(:battle_id, :stacks)
  end

  test 'a type that monster spawns keep runs on real time afterwards, joined with the one from before' do
    with_poison_rule(player: 'keep', monster_spawn: 'keep') do
      battle = Battle.start!(@player, @dragon)
      @dragon.apply_condition!('poison', source: @player, battle: battle)
      at(5.minutes)
      battle.abandon!
      assert_equal [[nil, 1, nil, @t0 + 15.minutes]], @dragon.conditions.pluck(:battle_id, :stacks, :paused_at, :expires_at)

      battle = Battle.start!(@player, @dragon)
      2.times { @dragon.apply_condition!('poison', source: @player, battle: battle) }
      at(6.minutes)
      battle.abandon!
      assert_equal [[nil, 3, nil, @t0 + 16.minutes]], @dragon.conditions.pluck(:battle_id, :stacks, :paused_at, :expires_at)
    end
  end

  test 'a condition can only be applied in an ongoing battle its holder is in' do
    battle = Battle.start!(@player, @dragon)
    assert_raises(ArgumentError) { @other_player.apply_condition!('poison', battle: battle) }
    battle.abandon!
    assert_raises(ArgumentError) { @dragon.apply_condition!('poison', source: @player, battle: battle) }
    assert_equal 0, Condition.count
  end

  test 'conditions applied by an action in a battle belong to that battle' do
    battle = Battle.start!(@player, @dragon)
    ActionResolver.new(actor: @player, action_type: 'venom_strike', target: @dragon, battle: battle, roll: 'hit').execute!
    assert_equal [battle.id], @dragon.conditions.pluck(:battle_id)

    ActionResolver.new(actor: @dragon, action_type: 'venom_strike', target: @player, battle: battle, roll: 'hit').execute!
    stale = Battle.find(battle.id)
    battle.abandon!
    assert_not @dragon.affected_by?('poison')
    assert @player.affected_by?('poison')

    error = assert_raises(ActionResolverError) do
      ActionResolver.new(actor: @player, action_type: 'venom_strike', target: @dragon, battle: stale, roll: 'hit').execute!
    end
    assert_match(/Not your turn/, error.message)
  end

  test 'destroying a monster spawn abandons its ongoing battles and keeps the records' do
    battle = Battle.start!(@player, @dragon)
    @dragon.apply_condition!('poison', source: @player, battle: battle)
    @dragon.destroy!
    assert battle.reload.battle_abandoned?
    assert_equal @dragon.id, battle.opponent_id
    assert_not @player.reload.conditions_paused?
  end

  test 'destroying an ongoing battle ends it first; a bare delete is refused while it has conditions' do
    battle = Battle.start!(@player, @dragon)
    poison = @player.apply_condition!('poison', source: @dragon, battle: battle)
    @dragon.apply_condition!('poison', source: @player, battle: battle)
    assert_raises(ActiveRecord::InvalidForeignKey) { Battle.transaction(requires_new: true) { battle.delete } }

    Battle.find(battle.id).destroy!
    assert_not Battle.exists?(battle.id)
    assert_not @player.reload.conditions_paused?
    assert_equal [poison], Condition.all.to_a
    assert_not poison.reload.paused?
  end

  # --- battle_end definitions

  test 'battle_end defaults and exceptions' do
    poison = ConditionTypes.find('poison')
    assert_equal %w[keep remove], [poison.battle_end_rule(@player), poison.battle_end_rule(@dragon)]
    stunned = ConditionTypes.find('test_stun')
    assert_equal %w[remove remove], [stunned.battle_end_rule(@player), stunned.battle_end_rule(@dragon)]
  end

  test 'validate_all! rejects a bad battle_end' do
    [{ player: 'keep', monster_spawn: 'maybe' }, { player: 'keep' }, { player: 'keep', monster: 'remove' },
     { player: 'keep', monster_spawn: 'remove', npc: 'keep' }, nil].each do |bad|
      with_poison_rule(bad) do
        assert_raises(Effects::DefinitionError, bad.inspect) { ConditionTypes.validate_all! }
      end
    end
    assert ConditionTypes.validate_all!
  end

  private

  def with_poison_rule(rule, &block)
    poison = ConditionTypes.find('poison').dup
    poison.battle_end = rule
    ConditionTypes.stub(:all, [poison]) do
      ConditionTypes.stub(:find, ->(_key) { poison }, &block)
    end
  end
end
