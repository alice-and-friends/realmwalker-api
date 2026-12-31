# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# Leaving a battle from outside it, also when the battle is broken (docs/battles.md).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack each 60 s, 10 ticks.
class BattleEscapeTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = generate_test_user
    @other_player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    [@player, @other_player, @monster_spawn].each { |entity| entity.update_columns(hp: 80, max_hp: 100) }
  end

  teardown do
    Timecop.return
  end

  # A player poisoned before the battle and in it, who poisoned the monster spawn; one minute has passed
  def poisoned_battle(player = @player, monster_spawn = @monster_spawn)
    player.apply_condition!('poison')
    Timecop.freeze(@t0 + 20.seconds)
    battle = Battle.start!(player, monster_spawn)
    player.apply_condition!('poison', source: monster_spawn, battle: battle, stacks: 2)
    monster_spawn.apply_condition!('poison', source: player, battle: battle)
    Timecop.freeze(@t0 + 80.seconds)
    battle
  end

  def conditions_of(subject)
    subject.conditions.reload.order(:id).map do |condition|
      [condition.key, condition.stacks, condition.source_id == @monster_spawn.id, condition.next_tick_at, condition.expires_at, condition.paused_at, condition.battle_id]
    end
  end

  def state_after(battle)
    player = User.find(battle.player_id)
    { player: [player.hp, player.xp, player.conditions_paused_at, player.hp_regen_settled_at], conditions: conditions_of(player),
      monster_spawn: [@monster_spawn.reload.hp, @monster_spawn.status], monster_spawn_conditions: conditions_of(@monster_spawn) }
  end

  def logged_errors(&block)
    errors = []
    Rails.logger.stub(:error, ->(message = nil, &_block) { errors << message }, &block)
    errors
  end

  def failed_steps(errors)
    errors.map { |error| error[/: (.*?) failed\./, 1] }
  end

  def rolled_back
    result = nil
    Battle.transaction(requires_new: true) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  # A round that breaks after it has already changed something
  def with_broken_rounds(&block)
    broken = Object.new
    player = @player
    broken.define_singleton_method(:play!) do
      User.where(id: player.id).update_all(hp: 1)
      raise 'broken combat code'
    end
    BattleRoundResolver.stub(:new, broken, &block)
  end

  # Neither a round nor Battle#end! can run without these locks
  def with_broken_locks(&block)
    ConditionLocks.stub(:lock!, ->(*) { raise 'broken locks' }, &block)
  end

  def with_unsaveable(*conditions)
    ids = conditions.map(&:id)
    Condition.define_method(:refuse_in_test) { raise 'cannot be saved' if ids.include?(id) }
    Condition.before_save(:refuse_in_test)
    yield
  ensure
    Condition.skip_callback(:save, :before, :refuse_in_test)
    Condition.remove_method(:refuse_in_test)
  end

  test 'leaving is the same as fleeing' do
    battle = poisoned_battle
    fled = rolled_back do
      battle.take_turn!(action_type_key: 'flee', turn: 1)
      state_after(battle)
    end

    assert_empty(logged_errors { assert_equal %w[completed fled], BattleEscape.flee!(battle).values_at(:status, :end_reason) })
    assert_equal fled, state_after(battle)
    assert_equal [80, 0], fled[:player].first(2)
    assert_equal [[80, 'active'], []], fled.values_at(:monster_spawn, :monster_spawn_conditions)
    assert_equal 1, battle.rounds.count

    BattleEscape.flee!(battle)
    assert_equal [fled, 1], [state_after(battle), battle.rounds.count], 'again changes nothing'
  end

  test 'a broken round is undone, and the battle ends with the same result as fleeing' do
    battle = poisoned_battle
    fled = rolled_back do
      battle.take_turn!(action_type_key: 'flee', turn: 1)
      state_after(battle)
    end

    errors = logged_errors { with_broken_rounds { assert_equal %w[abandoned abandoned], BattleEscape.flee!(battle).values_at(:status, :end_reason) } }
    assert_equal fled, state_after(battle)
    assert_equal ['flee'], failed_steps(errors)
    assert_match(/##{battle.id} \(user #{@player.id}\).*RuntimeError: broken combat code/, errors.first)
  end

  test 'when neither a round nor Battle#end! works, nothing is lost either' do
    battle = poisoned_battle
    fled = rolled_back do
      battle.take_turn!(action_type_key: 'flee', turn: 1)
      state_after(battle)
    end

    errors = logged_errors { with_broken_locks { assert_equal 'abandoned', BattleEscape.flee!(battle).end_reason } }
    assert_equal ['flee', 'Battle#end!'], failed_steps(errors)
    assert_equal fled, state_after(battle)
  end

  test 'a condition that cannot be saved stays paused, and the others run on' do
    battle = poisoned_battle
    healthy, broken = @player.conditions.order(:id).to_a
    errors = logged_errors { with_unsaveable(broken) { assert_equal 'abandoned', BattleEscape.flee!(battle).end_reason } }
    assert_includes failed_steps(errors), "resuming condition #{broken.id}"
    assert_equal [false, true], [healthy, broken].map { |condition| condition.reload.paused? }
    assert_equal @t0 + 2.minutes, healthy.next_tick_at, '40 seconds after the battle, as when it began'
    assert_empty @monster_spawn.conditions.reload
    Timecop.freeze(@t0 + 2.minutes)
    assert_equal 77, @player.reload.settle!.value
  end

  test 'a condition that cannot be merged into the one from before the battle still runs' do
    old = @player.apply_condition!('poison', source: @monster_spawn)
    battle = Battle.start!(@player, @monster_spawn)
    copy = old.dup.tap { |condition| condition.update!(battle: battle, stacks: 2, paused_at: @t0) }

    logged_errors { with_unsaveable(old) { BattleEscape.flee!(battle) } }
    assert_equal [true, false], [old, copy].map { |condition| condition.reload.paused? }
    Timecop.freeze(@t0 + 1.minute)
    assert_equal 74, @player.reload.settle!.value
    assert_not Battle.ongoing_for(@player).exists?
  end

  test 'nobody escapes death through a broken battle' do
    battle = poisoned_battle
    give_spare_shortsword(@player)
    @player.update_columns(hp: 0)
    logged_errors { with_broken_locks { BattleEscape.flee!(battle) } }

    assert @player.reload.dead?
    assert_equal [battle.id], Action.deaths_of(@player).pluck(:battle_id)
    assert_includes @monster_spawn.reload.inventory.inventory_items.map(&:name), 'Shortsword'
  end

  test 'a death that cannot be applied does not keep the battle going' do
    battle = poisoned_battle
    @player.update_columns(hp: 0)
    errors = Action.stub(:create!, ->(*) { raise 'no deaths today' }) { logged_errors { with_broken_locks { BattleEscape.flee!(battle) } } }
    assert_equal "the death of user #{@player.id}", failed_steps(errors).last
    assert_equal 'abandoned', battle.reload.end_reason
    assert @player.reload.dead?
  end

  test 'a monster spawn that someone else has defeated is won, as with any move' do
    battle = Battle.start!(@player, @monster_spawn)
    @monster_spawn.defeated!
    assert_equal 'won', BattleEscape.flee!(battle).end_reason
  end

  test 'without a monster spawn, or against a player, it ends without a round' do
    gone = Battle.start!(@player, @monster_spawn)
    gone.update_columns(opponent_id: SecureRandom.uuid)
    assert_empty(logged_errors { assert_equal 'abandoned', BattleEscape.flee!(gone).end_reason })

    duel = Battle.start!(@player, @other_player)
    assert_empty(logged_errors { assert_equal 'abandoned', BattleEscape.flee!(duel).end_reason })
    assert_not @other_player.reload.conditions_paused?
  end

  test 'a temporary database error ends nothing, so it can be tried again' do
    battle = poisoned_battle
    BattleRoundResolver.stub(:new, ->(*) { raise ActiveRecord::QueryCanceled, 'try again' }) do
      assert_raises(ActiveRecord::QueryCanceled) { BattleEscape.flee!(battle) }
    end
    assert battle.reload.battle_ongoing?
  end

  # --- Timing out

  test 'a battle without a move for an hour times out, as if the player had fled' do
    battle = poisoned_battle
    fled = rolled_back do
      Timecop.freeze(@t0 + 80.seconds + 60.minutes) { battle.take_turn!(action_type_key: 'flee', turn: 1) && state_after(battle) }
    end
    fresh = Battle.start!(@other_player, MonsterSpawn.create!)
    fresh.update_columns(updated_at: @t0 + 10.minutes)

    Timecop.freeze(@t0 + 80.seconds + 60.minutes)
    capture_io { BattleTimeoutWorker.new.perform }
    assert_equal %w[completed timed_out], battle.reload.values_at(:status, :end_reason)
    assert_equal fled, state_after(battle)
    assert fresh.reload.battle_ongoing?
  end

  test 'each turn restarts the hour, also one played just before the timeout' do
    battle = Battle.start!(@player, @monster_spawn)
    Timecop.freeze(@t0 + 61.minutes)
    assert Battle.stale.exists?(battle.id)
    battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('miss', 'miss'))
    assert BattleEscape.time_out!(battle).battle_ongoing?
  end

  test 'the time counts from the last turn or the start, whatever conditions do and however often it is looked at' do
    @player.apply_condition!('poison', source: @monster_spawn)
    Timecop.freeze(@t0 + 5.minutes)
    battle = Battle.start!(@player.reload, @monster_spawn)
    Timecop.freeze(@t0 + 64.minutes)
    assert_not Battle.stale.exists?(battle.id), 'the poison is older than an hour, the battle is not'

    battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('miss', 'miss'))
    Timecop.freeze(@t0 + 123.minutes)
    @player.reload.apply_condition!('poison', source: @monster_spawn, battle: battle)
    BattleSerializer.new(battle.reload).as_json
    assert_not Battle.stale.exists?(battle.id)
    Timecop.freeze(@t0 + 125.minutes)
    assert Battle.stale.exists?(battle.id), 'neither looking nor a new condition restarts it'
  end

  test 'one battle that cannot be timed out does not stop the others' do
    battles = [Battle.start!(@player, @monster_spawn), Battle.start!(@other_player, MonsterSpawn.create!)]
    Timecop.freeze(@t0 + 61.minutes)
    original = BattleEscape.method(:time_out!)
    failing = ->(battle) { battle.id == battles.first.id ? raise('broken') : original.call(battle) }
    errors = BattleEscape.stub(:time_out!, failing) { logged_errors { capture_io { BattleTimeoutWorker.new.perform } } }
    assert_equal %w[ongoing completed], battles.map { |battle| battle.reload.status }
    assert_match(/Battle ##{battles.first.id} .*broken/, errors.first)
  end

  test 'the timeout job is scheduled' do
    schedule = YAML.load_file(Rails.root.join('config/schedule.yml'))
    assert_equal '*/5 * * * *', schedule.values.find { |job| job['class'] == 'BattleTimeoutWorker' }['cron']
  end
end
