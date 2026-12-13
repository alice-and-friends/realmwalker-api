# frozen_string_literal: true

require 'test_helper'

class ConditionTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 100, max_hp: 100)
    @dragon = Dungeon.create!
  end

  test 'condition types are defined' do
    assert ConditionTypes.valid?('poison')
    assert ConditionTypes.valid?('regeneration')
    assert_raises(ArgumentError) { ConditionTypes.find('not_a_condition') }
  end

  test 'unknown condition keys are invalid' do
    condition = Condition.new(subject: @player, key: 'not_a_condition', tick_interval_seconds: 60, applied_at: @t0, next_tick_at: @t0)
    assert_not condition.valid?
    assert_includes condition.errors[:key], 'is not included in the list'
  end

  test 'apply_condition! uses the definition and sets expiry' do
    poison = @player.apply_condition!('poison', source: @dragon, now: @t0)

    assert_equal(-5, poison.hp_per_tick)
    assert_equal @t0 + 60.seconds, poison.next_tick_at
    assert_equal @t0 + 10.minutes, poison.expires_at
    assert_equal @dragon, poison.source
    assert_equal 'Poisoned', poison.name
  end

  test 'regeneration is permanent and has no source' do
    regeneration = @player.apply_condition!('regeneration', now: @t0)

    assert regeneration.permanent?
    assert_nil regeneration.source
  end

  test 'overrides replace the definition values' do
    poison = @player.apply_condition!('poison', source: @dragon, now: @t0, hp_per_tick: -1, duration_seconds: 120)

    assert_equal(-1, poison.hp_per_tick)
    assert_equal @t0 + 120.seconds, poison.expires_at
  end

  test 'reapplying from the same source refreshes instead of stacking' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    refreshed = @player.apply_condition!('poison', source: @dragon, now: @t0 + 5.minutes)

    assert_equal 1, @player.condition_instances.where(key: 'poison').count
    assert_equal 1, refreshed.stacks
    assert_equal @t0 + 15.minutes, refreshed.expires_at
    assert_equal 75, @player.reload.hp, 'the five ticks before the refresh are applied first'
  end

  test 'different sources get separate instances' do
    other_dungeon = Dungeon.create!
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    @player.apply_condition!('poison', source: other_dungeon, now: @t0)

    assert_equal 2, @player.condition_instances.where(key: 'poison').count
  end

  test 'remove_condition! settles due ticks, then removes' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    removed = @player.remove_condition!('poison', now: @t0 + 2.minutes)

    assert_equal 1, removed
    assert_not @player.affected_by?('poison')
    assert_equal 90, @player.reload.hp
  end

  test 'remove_condition! can target one source' do
    other_dungeon = Dungeon.create!
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    @player.apply_condition!('poison', source: other_dungeon, now: @t0)

    @player.remove_condition!('poison', source: @dragon, now: @t0)
    assert_equal [other_dungeon.id], @player.condition_instances.pluck(:source_id)
  end

  test 'in-memory hp is synced after evaluation' do
    @player.apply_condition!('poison', source: @dragon, now: @t0)
    @player.evaluate_conditions!(now: @t0 + 60.seconds)

    assert_equal 95, @player.hp
    assert_not @player.hp_changed?
  end
end
