# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'minitest/mock'

# A temporary condition type with an on_tick heal on the source, because no real condition has one yet
module DrainCondition
  DRAIN = ConditionTypes::Definition.new(
    key: 'test_drain', name: 'Test Drain', harmful: true, stacking: 'refresh', max_stacks: 1,
    tick_interval_seconds: 60, duration_seconds: 600,
    effects: {
      'on_tick' => [
        { 'type' => 'damage', 'on' => 'self', 'amount' => 2, 'damage_type' => 'poison' }.freeze,
        { 'type' => 'heal', 'on' => 'source', 'amount' => 2 }.freeze,
      ].freeze,
    }.freeze,
  ).freeze

  def with_drain(&block)
    find = ConditionTypes.method(:find)
    ConditionTypes.stub(:find, ->(key) { key.to_s == 'test_drain' ? DRAIN : find.call(key) }) do
      ConditionTypes.stub(:keys, ConditionTypes::DEFINITIONS.keys + ['test_drain'], &block)
    end
  end
end

# A condition's 'source' effects (e.g. a life drain) write the source's HP while the subject is evaluated.
# Every row an evaluation or action can write must be locked up front, in one global order (class, then id),
# or two evaluations that drain each other can deadlock: A locks A then writes B, while B locks B then writes A.
class ConditionLockOrderTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers
  include DrainCondition

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @alice, @bob = [generate_test_user, generate_test_user].sort_by { |user| user.id.to_s }
    [@alice, @bob].each { |user| user.update_columns(hp: 50, max_hp: 100) } # rubocop:disable Rails/SkipsModelValidations
  end

  teardown do
    Timecop.return
  end

  # The users rows each SQL statement locks (FOR UPDATE) or writes (UPDATE), in order, as [:lock or :write, id]
  def user_row_access(ids, &block)
    events = []
    callback = lambda do |*, payload|
      sql = payload[:sql]
      next unless sql.include?('"users"')

      kind = if sql.include?('FOR UPDATE') then :lock
             elsif sql.start_with?('UPDATE') then :write
             end
      next unless kind

      binds = Array(payload[:type_casted_binds]).flatten.map(&:to_s)
      ids.each { |id| events << [kind, id] if binds.include?(id) || sql.include?(id) }
    end
    ActiveSupport::Notifications.subscribed(callback, 'sql.active_record', &block)
    events
  end

  def assert_locked_in_order_before_writes(events, ids)
    locks = events.select { |kind, _| kind == :lock }.map(&:last).uniq
    assert_equal ids.sort, locks.sort, 'every row that may be written is locked'
    assert_equal locks.sort, locks, 'rows are locked in one global order'
    first_write = events.index { |kind, _| kind == :write }
    last_lock = events.rindex { |kind, _| kind == :lock }
    assert first_write.nil? || last_lock < first_write, "all locks come before the first write: #{events.inspect}"
  end

  test 'evaluating a subject locks the source its conditions write to, in global order, before writing' do
    with_drain do
      Timecop.freeze(@t0)
      @bob.apply_condition!('test_drain', source: @alice) # Bob (the later id) is drained by Alice

      Timecop.freeze(@t0 + 1.minute)
      events = user_row_access([@alice.id, @bob.id]) { @bob.evaluate_conditions! }

      assert_locked_in_order_before_writes(events, [@alice.id, @bob.id])
      assert_equal 52, @alice.reload.hp
      assert_equal 48, @bob.reload.hp
    end
  end

  test 'an action locks the sources of its participants conditions too' do
    with_drain do
      carol = generate_test_user
      Timecop.freeze(@t0)
      @alice.apply_condition!('test_drain', source: carol)

      Timecop.freeze(@t0 + 1.minute)
      ids = [@alice.id, @bob.id, carol.id]
      events = user_row_access(ids) do
        ActionResolver.new(actor: @alice, action_type: 'basic_attack', target: @bob, roll: 'miss').execute!
      end

      locks = events.select { |kind, _| kind == :lock }.map(&:last).uniq
      assert_includes locks, carol.id, "the drain's source is locked: #{events.inspect}"
      first_round = locks.first(3)
      assert_equal first_round.sort, first_round, 'participants and sources are locked together, in global order'
    end
  end
end

# The same on two real database connections, so Postgres would detect a deadlock. Transactional tests share one
# connection between threads, so they are off here and the test removes its own rows.
class ConditionDeadlockTest < ActiveSupport::TestCase
  include FixedCombatNumbers
  include FixedConditionNumbers
  include DrainCondition
  self.use_transactional_tests = false

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @users = [generate_test_user, generate_test_user]
    @users.each { |user| user.update_columns(hp: 50, max_hp: 100) } # rubocop:disable Rails/SkipsModelValidations
  end

  teardown do
    Timecop.return
    User.where(id: @users.map(&:id)).destroy_all
  end

  test 'two subjects draining each other can be evaluated at the same time without deadlocking' do
    alice, bob = @users
    with_drain do
      Timecop.freeze(@t0)
      alice.apply_condition!('test_drain', source: bob)
      bob.apply_condition!('test_drain', source: alice)
      Timecop.freeze(@t0 + 1.minute)

      # Each thread holds its first row lock for a moment. If they locked in opposite orders, both would then wait
      # for the row the other holds.
      first_lock = lambda do |*, payload|
        next unless payload[:sql].include?('FOR UPDATE') && payload[:sql].include?('"users"') && !Thread.current[:locked]

        Thread.current[:locked] = true
        sleep 0.3
      end

      errors = Queue.new
      backends = Queue.new
      start = Queue.new
      ActiveSupport::Notifications.subscribed(first_lock, 'sql.active_record') do
        threads = @users.map do |user|
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do |connection|
              backends << connection.select_value('SELECT pg_backend_pid()')
              start.pop
              User.find(user.id).evaluate_conditions! # The clock is frozen for every thread
            end
          rescue StandardError => e
            errors << e
          end
        end
        2.times { start << true }
        threads.each(&:join)
      end

      assert_equal 2, Array.new(backends.size) { backends.pop }.uniq.size, 'two database connections'
      assert errors.empty?, "no deadlock: #{Array.new(errors.size) { errors.pop.message }}"
      # One tick each way: each loses 2 and gains 2
      assert_equal [50, 50], @users.map { |user| user.reload.hp }
    end
  end
end
