# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'support/fixed_condition_numbers'

class ConditionTest < ActiveSupport::TestCase
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    @player = generate_test_user
    @player.update_columns(hp: 100, max_hp: 100)
    @dragon = MonsterSpawn.create!
  end

  teardown do
    Timecop.return
  end

  def logged_warnings(&block)
    warnings = []
    Rails.logger.stub(:warn, ->(message = nil, &_block) { warnings << message }, &block)
    warnings
  end

  test 'condition types are defined and their effects are valid' do
    assert ConditionTypes.valid?('poison')
    assert ConditionTypes.valid?('regeneration')
    assert_raises(ConditionTypes::UnknownConditionType) { ConditionTypes.find('not_a_condition') }
    assert ConditionTypes.validate_all!
  end

  test 'invalid condition definitions are rejected' do
    definition = ConditionTypes.find('poison').dup
    definition.effects = { 'on_tick' => [{ 'type' => 'apply_condition', 'condition' => 'poison' }] }
    assert_raises(Effects::DefinitionError) { definition.validate! }

    definition.effects = { 'on_tick' => [{ 'type' => 'damage', 'on' => 'self', 'amount' => 3, 'damage_type' => 'posion' }] }
    error = assert_raises(Effects::DefinitionError) { definition.validate! }
    assert_match(/invalid damage_type "posion"/, error.message)

    definition.effects = { 'on_tick' => [{ 'type' => 'damage', 'on' => 'target', 'amount' => 3, 'damage_type' => 'poison' }] }
    assert_raises(Effects::DefinitionError, "conditions have no 'target' role") { definition.validate! }

    definition = ConditionTypes.find('test_stun').dup
    definition.max_stacks = 3
    assert_raises(Effects::DefinitionError, 'only stack conditions can have stacks') { definition.validate! }
  end

  test 'unknown condition keys are invalid' do
    condition = Condition.new(subject: @player, key: 'not_a_condition', tick_interval_seconds: 60, applied_at: @t0, next_tick_at: @t0)
    assert_not condition.valid?
    assert_includes condition.errors[:key], 'is not included in the list'
  end

  test 'apply_condition! uses the definition and sets expiry' do
    Timecop.freeze(@t0)
    poison = @player.apply_condition!('poison', source: @dragon)

    assert_equal 1, poison.stacks
    assert_equal @t0 + 60.seconds, poison.next_tick_at
    assert_equal @t0 + 10.minutes, poison.expires_at
    assert_equal @dragon, poison.source
    assert_equal 'Poisoned', poison.name
  end

  test 'regeneration is permanent and has no source' do
    Timecop.freeze(@t0)
    regeneration = @player.apply_condition!('regeneration')

    assert regeneration.permanent?
    assert_nil regeneration.source
  end

  test 'overrides replace the definition values' do
    Timecop.freeze(@t0)
    poison = @player.apply_condition!('poison', source: @dragon, tick_interval_seconds: 30, duration_seconds: 120)

    assert_equal 30, poison.tick_interval_seconds
    assert_equal @t0 + 120.seconds, poison.expires_at
  end

  test 'settle! refreshes conditions and condition_ticks that were already loaded' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon, tick_interval_seconds: 5, duration_seconds: 15)
    assert_equal ['poison'], @player.conditions.map(&:key)
    assert_empty @player.condition_ticks.to_a

    Timecop.freeze(@t0 + 1.minute)
    @player.settle!

    assert_empty @player.conditions.to_a, 'the expired poison is gone without a reload'
    assert_equal 3, @player.condition_ticks.to_a.size
  end

  test 'applying and removing a condition refresh conditions that were already loaded' do
    Timecop.freeze(@t0)
    assert_empty @player.conditions.to_a

    @player.apply_condition!('poison', source: @dragon)
    assert_equal ['poison'], @player.conditions.map(&:key)

    @player.remove_condition!('poison')
    assert_empty @player.conditions.to_a
  end

  test 'pausing, a battle turn and resuming refresh conditions that were already loaded' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    assert_not @player.conditions.to_a.first.paused?

    @player.pause_conditions!
    assert @player.conditions.to_a.first.paused?

    @player.tick_conditions_for_turn!
    assert_equal @t0 + 9.minutes, @player.conditions.to_a.first.expires_at

    @player.resume_conditions!
    assert_not @player.conditions.to_a.first.paused?
  end

  test 'reapplying a stacking condition from the same source adds a stack and restarts the duration' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 5.minutes)
    stacked = @player.apply_condition!('poison', source: @dragon)

    assert_equal 1, @player.conditions.where(key: 'poison').count
    assert_equal 2, stacked.stacks
    assert_equal @t0 + 15.minutes, stacked.expires_at
    assert_equal 85, @player.reload.hp, 'the five ticks before reapplying are applied first'

    Timecop.freeze(@t0 + 6.minutes)
    @player.evaluate_conditions!
    assert_equal(-6, @player.condition_ticks.chronological.last.hp_delta, 'two stacks do double damage')
    # Basic regeneration (12.5 HP/h) has accrued 5 minutes below max HP by now: +1
    assert_equal 80, @player.reload.hp
  end

  test 'the one who applies it can set a lower maximum, which never takes stacks away' do
    Timecop.freeze(@t0)
    2.times { @player.apply_condition!('poison', source: @dragon, max_stacks: 1) }
    assert_equal [1], @player.conditions.pluck(:stacks)

    @player.apply_condition!('poison', source: @dragon, stacks: 2)
    Timecop.freeze(@t0 + 2.seconds)
    poison = @player.apply_condition!('poison', source: @dragon, max_stacks: 1)
    assert_equal 3, poison.stacks
    assert_equal Time.current + ConditionTypes.find('poison').duration_seconds.seconds, poison.expires_at, 'but it lasts longer'

    @player.apply_condition!('poison', source: MonsterSpawn.create!, max_stacks: 1)
    assert_equal [1, 3], @player.conditions.pluck(:stacks).sort, 'each source has its own'
  end

  test 'stacks are capped at max_stacks' do
    Timecop.freeze(@t0)
    poison = @player.apply_condition!('poison', source: @dragon, stacks: 4)
    poison = @player.apply_condition!('poison', source: @dragon, stacks: 4)

    assert_equal ConditionTypes.find('poison').max_stacks, poison.stacks
  end

  test 'asking for more stacks than the maximum in one call logs a warning' do
    poison = nil
    warnings = logged_warnings { poison = @player.apply_condition!('poison', source: @dragon, stacks: 10) }
    assert_equal 5, poison.stacks
    assert_equal ['⚠️ apply_condition!: 10 stacks of poison requested, but the maximum is 5. Added 5, it now has 5.'], warnings

    @player.remove_condition!('poison')
    @player.apply_condition!('poison', source: @dragon, stacks: 3)
    warnings = logged_warnings { @player.apply_condition!('poison', source: @dragon, stacks: 6) }
    assert_equal ['⚠️ apply_condition!: 6 stacks of poison requested, but the maximum is 5. Added 2, it now has 5.'], warnings
  end

  test 'reaching the maximum in normal play logs nothing' do
    warnings = logged_warnings do
      @player.apply_condition!('poison', source: @dragon, stacks: 5)
      @player.apply_condition!('poison', source: @dragon, stacks: 5)
      @player.apply_condition!('poison', source: @dragon)
    end
    assert_empty warnings
  end

  test 'unknown options are rejected, including a time' do
    assert_raises(ArgumentError) { @player.apply_condition!('poison', source: @dragon, now: @t0) }
    assert_raises(ArgumentError) { @player.apply_condition!('poison', source: @dragon, tick_interval: 5) }
    assert_not @player.affected_by?('poison')
  end

  test 'stacks below 1 are rejected and create nothing' do
    Timecop.freeze(@t0)
    [0, -1].each do |stacks|
      assert_raises(ArgumentError) { @player.apply_condition!('poison', source: @dragon, stacks: stacks) }
    end
    assert_raises(ArgumentError) { @player.apply_condition!('poison', source: @dragon, stacks: 1.5) }

    assert_not @player.affected_by?('poison')
    assert_equal 0, @player.condition_ticks.count
  end

  test 'reapplying does not postpone the next tick' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 50.seconds)
    poison = @player.apply_condition!('poison', source: @dragon)

    assert_equal @t0 + 60.seconds, poison.next_tick_at
  end

  test 'unique conditions keep one instance whatever the source' do
    other_monster_spawn = MonsterSpawn.create!
    Timecop.freeze(@t0)
    @player.apply_condition!('test_stun', source: @dragon)
    Timecop.freeze(@t0 + 30.seconds)
    stunned = @player.apply_condition!('test_stun', source: other_monster_spawn)

    assert_equal 1, @player.conditions.where(key: 'test_stun').count
    assert_equal 1, stunned.stacks
    assert_equal @dragon.id, stunned.source_id, 'the first source is kept'
    assert_equal @t0 + 90.seconds, stunned.expires_at
  end

  test 'different sources get separate instances' do
    other_monster_spawn = MonsterSpawn.create!
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    @player.apply_condition!('poison', source: other_monster_spawn)

    assert_equal 2, @player.conditions.where(key: 'poison').count
  end

  test 'remove_condition! settles due ticks, then removes' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 2.minutes)
    removed = @player.remove_condition!('poison')

    assert_equal 1, removed
    assert_not @player.affected_by?('poison')
    assert_equal 94, @player.reload.hp
  end

  test 'remove_condition! can target one source' do
    other_monster_spawn = MonsterSpawn.create!
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    @player.apply_condition!('poison', source: other_monster_spawn)

    @player.remove_condition!('poison', source: @dragon)
    assert_equal [other_monster_spawn.id], @player.conditions.pluck(:source_id)
  end

  test 'in-memory hp is synced after evaluation' do
    Timecop.freeze(@t0)
    @player.apply_condition!('poison', source: @dragon)
    Timecop.freeze(@t0 + 60.seconds)
    @player.evaluate_conditions!

    assert_equal 97, @player.hp
    assert_not @player.hp_changed?
  end

  test 'while_active modifiers add up across stacks and sources' do
    other_monster_spawn = MonsterSpawn.create!
    Timecop.freeze(@t0)
    @player.apply_condition!('test_sunder', source: @dragon, stacks: 2)
    @player.apply_condition!('test_sunder', source: other_monster_spawn)

    Timecop.freeze(@t0 + 1.minute)
    assert_equal(-6, @player.condition_modifier(:defense))
    assert_equal 0, @player.condition_modifier(:attack)
    Timecop.freeze(@t0 + 6.minutes)
    assert_equal 0, @player.condition_modifier(:defense), 'expired'
  end

  test 'a stun prevents acting until it expires' do
    Timecop.freeze(@t0)
    assert @player.can_act?
    @player.apply_condition!('test_stun', source: @dragon)

    Timecop.freeze(@t0 + 30.seconds)
    assert_not @player.can_act?
    Timecop.freeze(@t0 + 61.seconds)
    assert @player.can_act?
  end
end
