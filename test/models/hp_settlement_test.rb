# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# Stored HP plus a guard (HpSettlement): inside a tracked request or job, HP must be settled before it is read.
# Outside a tracked scope (console, scripts, these tests' setup) there is no guard.
class HpSettlementTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 50, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    @dragon = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  test 'outside a tracked scope hp reads are not guarded' do
    assert_not HpSettlement.tracking?
    assert_equal 50, @player.hp
  end

  test 'inside a tracked scope an unsettled hp read raises' do
    HpSettlement.track do
      error = assert_raises(HpSettlement::UnsettledRead) { User.find(@player.id).hp }
      assert_match(/settle!/, error.message)
    end
  end

  test 'settling allows the read, for any object of that row' do
    HpSettlement.track do
      @player.settle!
      assert_equal 50, @player.hp
      assert_equal 50, User.find(@player.id).hp
      assert_raises(HpSettlement::UnsettledRead) { @dragon.hp }
    end
  end

  test 'evaluate_conditions! settles too, and the scope ends with the block' do
    HpSettlement.track { @player.evaluate_conditions! && @player.hp }
    assert_not HpSettlement.tracking?
    HpSettlement.track { assert_raises(HpSettlement::UnsettledRead) { User.find(@player.id).hp } }
  end

  test 'nested track joins the outer scope' do
    HpSettlement.track do
      @player.settle!
      HpSettlement.track { assert_equal 50, @player.hp }
      assert_equal 50, @player.hp
    end
  end

  test 'an action preview works on an unsettled actor in a tracked scope, without settling it' do
    HpSettlement.track do
      actor = User.find(@player.id)
      ActionResolver.new(actor: actor, action_type: 'basic_attack', target: @dragon, roll: 'hit').resolve!
      assert_nil actor.reload[:hp_regen_settled_at], 'a preview writes nothing'
    end
  end

  test 'validations and defaults read the raw column, so saving or loading an unsettled subject works' do
    HpSettlement.track do
      user = User.find(@player.id)
      user.update!(display_name: 'Unsettled but saveable')
      assert_raises(HpSettlement::UnsettledRead) { user.hp }
    end
  end

  test 'new records are not guarded' do
    HpSettlement.track { assert_equal 120, User.new.hp }
  end

  test 'in production an unsettled read is logged as an error and returns the stored value' do
    reported = []
    Rails.env.stub(:production?, true) do
      Rails.logger.stub(:error, ->(message = nil, &_block) { reported << message }) do
        HpSettlement.track { assert_equal 50, User.find(@player.id).hp }
      end
    end
    assert_equal 1, reported.size
    assert_match(/hp read before it was settled/, reported.first)
  end

  test 'settle! returns a frozen reading that matches the evaluator' do
    Timecop.freeze(@t0)
    @player.settle! # Starts the regeneration clock
    Timecop.freeze(@t0 + 1.hour)
    reading = @player.settle!

    assert_instance_of HpReading, reading
    assert_equal 62, reading.value # 12.5 HP/h, 0.5 carried
    assert_equal 62, @player.reload.hp
    assert_equal 100, reading.max_hp
    assert_equal @t0 + 1.hour, reading.as_of
    assert reading.frozen?
  end

  test 'a reading agrees with evaluate_conditions! through ticks and blockers' do
    Timecop.freeze(@t0)
    @player.settle!
    @player.apply_condition!('poison', source: @dragon)
    @player.apply_condition!('bleeding', source: @dragon)
    twin = generate_test_user
    twin.update_columns(hp: 50, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    twin.settle!
    twin.apply_condition!('poison', source: @dragon)
    twin.apply_condition!('bleeding', source: @dragon)

    Timecop.freeze(@t0 + 20.minutes)
    assert_equal twin.evaluate_conditions!.hp_after, @player.settle!.value
  end

  test 'locked copies used by actions count as settled' do
    HpSettlement.track do
      Timecop.freeze(@t0)
      action = ActionResolver.new(actor: @player, action_type: 'basic_attack', target: @dragon, roll: 'hit').execute!
      assert action.persisted?
      assert_equal @dragon.reload[:hp], @dragon.hp, 'the target was settled inside the action lock'
      assert_equal 50, @player.hp
    end
  end

  # A refused action rolls back the settling it did, so what it settled must not count as settled afterwards
  test 'a subject settled in a transaction that rolls back is unsettled again' do
    Timecop.freeze(@t0)
    @dragon.update_columns(hp: 100, max_hp: 100) # rubocop:disable Rails/SkipsModelValidations
    @dragon.apply_condition!('poison', source: @player)
    @player.apply_condition!('test_stun', duration_seconds: 600) # The action is refused after both participants were settled

    Timecop.freeze(@t0 + 1.minute)
    HpSettlement.track do
      resolver = ActionResolver.new(actor: @player, action_type: 'basic_attack', target: @dragon, roll: 'hit')
      assert_raises(ActionResolverError) { resolver.execute! }

      target = MonsterSpawn.find(@dragon.id)
      assert_equal 100, target[:hp], 'the poison tick was rolled back'
      assert_raises(HpSettlement::UnsettledRead) { target.hp }
      assert_equal 97, target.settle!.value
      assert_equal 97, target.hp
    end
  end

  test 'a rollback keeps what was settled before the transaction' do
    HpSettlement.track do
      @player.settle!
      ActiveRecord::Base.transaction do
        User.find(@player.id).settle!
        @dragon.settle!
        raise ActiveRecord::Rollback
      end
      assert_equal 50, @player.hp
      assert_raises(HpSettlement::UnsettledRead) { @dragon.hp }
    end
  end

  test 'settling in a committed inner transaction is undone when the outer one rolls back' do
    HpSettlement.track do
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.transaction(requires_new: true) { @player.settle! }
        assert_equal 50, @player.hp, 'readable inside the transaction that settled it'
        raise ActiveRecord::Rollback
      end
      assert_raises(HpSettlement::UnsettledRead) { @player.hp }
    end
  end

  test 'a committed transaction leaves its subjects settled' do
    HpSettlement.track do
      ActiveRecord::Base.transaction { @player.settle! }
      assert_equal 50, @player.hp
    end
  end

  test 'a battle turn tick only settles a subject whose clock is paused' do
    HpSettlement.track do
      @player.tick_conditions_for_turn! # Not in battle: does nothing, so it settles nothing
      assert_raises(HpSettlement::UnsettledRead) { @player.hp }
    end

    @player.pause_conditions!
    HpSettlement.track do
      @player.tick_conditions_for_turn!
      assert_equal 50, @player.hp
    end
  end

  test 'settle_all settles many monster spawns without a query per monster spawn, and skips those that cannot change' do
    poisoned = MonsterSpawn.create!
    poisoned.apply_condition!('poison', source: @player)
    quiet = Array.new(5) { MonsterSpawn.create! }
    few = MonsterSpawn.where(id: [poisoned.id] + quiet.first(1).map(&:id)).to_a
    many = MonsterSpawn.where(id: [poisoned.id] + quiet.map(&:id)).to_a

    HpSettlement.track do
      queries_for_few = count_queries { HpSettlement.settle_all(few) }
      queries_for_many = count_queries { HpSettlement.settle_all(many) }
      assert_equal queries_for_few.size, queries_for_many.size, 'four more quiet monster spawns add no queries'
      assert_equal 1, queries_for_many.count { |sql| sql.include?('FOR UPDATE') && sql.include?('realm_locations') },
                   'only the monster spawn with a condition is evaluated (and locked)'
      many.each(&:hp) # None raise: all are settled
    end
  end

  def count_queries(&block)
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == 'SCHEMA' }
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &block)
    queries
  end
end
