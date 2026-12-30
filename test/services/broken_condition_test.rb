# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# Stored conditions that can't be right (docs/conditions.md). They must not break or hang settling, which runs on almost
# every request, and must not take the damage of the others with them. Unknown types: unknown_condition_test.rb.
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack each 60 s, 10 ticks, at most 5 stacks.
class BrokenConditionTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers
  include FixedConditionNumbers

  IMPOSSIBLE = [
    { tick_interval_seconds: 0 }, { tick_interval_seconds: -5 }, { stacks: 0 }, { stacks: -3 },
    { next_tick_at: '-infinity' }, { expires_at: 'infinity' }
  ].freeze

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = User.first # The API user in tests
    equip_shortsword(@player)
    @monster_spawn = MonsterSpawn.create!
    [@player, @monster_spawn].each { |entity| entity.update_columns(hp: 50, max_hp: 100, hp_regen_settled_at: @t0, hp_regen_progress: 0) }
    StoredProblems.reported.clear
  end

  teardown do
    Timecop.return
    StoredProblems.reported.clear
  end

  def break!(condition, values)
    Condition.where(id: condition.id).update_all(values)
    @player.reload
    condition.reload
  end

  def logged_errors(&block)
    errors = []
    Rails.logger.stub(:error, ->(message = nil, &_block) { errors << message }, &block)
    errors
  end

  def me
    Timeout.timeout(10) { get '/api/v1/users/me', headers: generate_headers }
    assert_response :ok
    response.parsed_body
  end

  def undone
    Condition.transaction(requires_new: true) do
      Timecop.freeze(@t0)
      yield
      raise ActiveRecord::Rollback
    end
    StoredProblems.reported.clear
    @player.reload
    @monster_spawn.reload
  end

  test 'impossible numbers are skipped, kept and reported once, and the others tick' do
    IMPOSSIBLE.each do |values|
      undone do
        broken = @player.apply_condition!('poison', source: @monster_spawn)
        @player.apply_condition!('poison')
        break!(broken, values)
        errors = logged_errors do
          Timecop.freeze(@t0 + 1.minute)
          shown = me
          assert_equal [47, 1], [shown['hp']['current'], shown['conditions'].sum { |condition| condition['stacks'] }], values
          Timecop.freeze(@t0 + 1.hour)
          assert_equal 20, me['hp']['current'] - regenerated_since_poison
        end
        assert_equal 1, errors.size
        assert_match(/Condition #{broken.id} of User #{@player.id} \(poison\) has impossible numbers/, errors.first)
        assert_equal [broken.id], @player.conditions.reload.ids
      end
    end
  end

  # 12.5 HP per hour, in whole points
  def regenerated_since_poison
    12
  end

  test 'the damage of a healthy condition next to a broken one still kills' do
    break!(@player.apply_condition!('poison', source: @monster_spawn), { tick_interval_seconds: -5 })
    @player.apply_condition!('poison')
    @player.update_columns(hp: 3)
    Timecop.freeze(@t0 + 1.minute)
    logged_errors { assert me['dead'] }
    assert_equal 1, Action.deaths_of(@player).count
  end

  test 'more stacks than the maximum all tick, until the condition wears off' do
    broken = break!(@player.apply_condition!('poison', source: @monster_spawn), { stacks: 7 })
    errors = logged_errors do
      Timecop.freeze(@t0 + 1.minute)
      shown = me
      assert_equal [29, 7, 21], [shown['hp']['current'], *shown['conditions'].first.values_at('stacks', 'damagePerTick')]
      @player.reload.apply_condition!('poison', source: @monster_spawn)
      assert_equal 7, broken.reload.stacks, 'reapplying neither adds nor removes any'
      Timecop.freeze(@t0 + 3.minutes)
      assert me['dead']
    end
    assert_equal 1, errors.size
    assert_match(/has 7 stacks, more than the maximum of 5/, errors.first)
    Timecop.freeze(@t0 + 1.hour)
    assert_empty me['conditions']
  end

  test 'a source of an unknown class counts as gone' do
    %w[Nonsense String].each do |type|
      undone do
        break!(@player.apply_condition!('poison', source: @monster_spawn), { source_type: type })
        errors = logged_errors do
          Timecop.freeze(@t0 + 1.minute)
          assert_equal 47, me['hp']['current']
          assert_nil ConditionTick.last.source
        end
        assert_equal 1, errors.grep(/unknown source type "#{type}"/).size
      end
    end
  end

  test 'a battle with any of these conditions can be played and ends normally' do
    (IMPOSSIBLE + [{ stacks: 7 }, { source_type: 'Nonsense' }]).each do |values|
      undone do
        battle = Battle.start!(@player, @monster_spawn)
        [@player, @monster_spawn].each do |subject|
          break!(subject.apply_condition!('poison', source: @monster_spawn, battle: battle), values)
        end
        errors = logged_errors do
          battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('miss', 'miss'))
          get "/api/v1/battles/#{battle.id}", headers: generate_headers
          assert_response :ok
          post "/api/v1/battles/#{battle.id}/abandon", headers: generate_headers
          assert_equal 'fled', response.parsed_body['battle']['endReason'], values
          Timecop.freeze(@t0 + 1.minute)
          me
        end
        assert_empty errors.grep(/Leaving battle/)
        damage = { 7 => 42 }.fetch(values[:stacks], values.key?(:source_type) ? 6 : 0)
        assert_equal 50 - damage, @player.reload[:hp], values
      end
    end
  end

  test 'a new condition replaces a broken one instead of adding to it' do
    broken = break!(@player.apply_condition!('poison', source: @monster_spawn), { tick_interval_seconds: -5 })
    logged_errors { @player.apply_condition!('poison', source: @monster_spawn, stacks: 2) }
    assert_not Condition.exists?(broken.id)
    Timecop.freeze(@t0 + 1.minute)
    assert_equal 44, me['hp']['current']
  end

  test 'after a battle, a healthy condition replaces the broken one from before it' do
    { @player => 44, nil => 50 }.each do |healthy_in_battle, expected|
      undone do
        old = @player.apply_condition!('poison', source: @monster_spawn)
        battle = Battle.start!(@player, @monster_spawn)
        copy = old.dup.tap { |condition| condition.update!(battle: battle, stacks: 2, paused_at: @t0) }
        break!(healthy_in_battle ? old : copy, { tick_interval_seconds: -5 })
        break!(old, { stacks: 1 })
        logged_errors { battle.abandon! }
        assert_equal [healthy_in_battle ? copy.id : old.id], @player.conditions.reload.ids
        Timecop.freeze(@t0 + 1.minute)
        assert_equal healthy_in_battle ? expected : 47, me['hp']['current']
      end
    end
  end

  test 'new values are still validated' do
    poison = @player.apply_condition!('poison')
    [{ stacks: 6 }, { stacks: 0 }, { tick_interval_seconds: 0 }].each { |values| assert_not poison.reload.update(values), values }
    assert_not @player.conditions.build(poison.attributes.except('id').merge('stacks' => 6)).valid?
  end
end
