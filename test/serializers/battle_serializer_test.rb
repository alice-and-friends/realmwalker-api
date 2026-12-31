# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_rolls'

# What the JSON says is tested through the API, in battles_controller_test.rb
class BattleSerializerTest < ActiveSupport::TestCase
  setup do
    Timecop.freeze(Time.zone.parse('2026-01-01 12:00:00'))
    @player = generate_test_user
    @monster_spawn = MonsterSpawn.create!
    @battle = Battle.start!(@player, @monster_spawn)
    @monster_spawn.apply_condition!('poison', source: @player, battle: @battle)
    @battle.take_turn!(action_type_key: 'basic_attack', turn: 1, rng: FixedRolls.new('miss', 'miss'))
  end

  teardown do
    Timecop.return
  end

  def shown(battle = Battle.find(@battle.id))
    BattleSerializer.new(battle).as_json
  end

  def assert_plain(value, path = 'battle')
    case value
    when Hash then value.each { |key, inner| assert_plain(inner, "#{path}.#{key}") }
    when Array then value.each_with_index { |inner, index| assert_plain(inner, "#{path}[#{index}]") }
    else assert_includes [String, Integer, Float, TrueClass, FalseClass, NilClass, ActiveSupport::TimeWithZone], value.class, path
    end
  end

  # BattlesController calls as_json under the lock and renders the result after it
  test 'as_json reads everything at once and leaves nothing for later' do
    json = shown
    assert_not_empty json[:opponent][:conditions]
    assert_not_empty json[:available_actions]
    assert_not_empty json[:log]
    assert_plain json
  end

  test 'only a monster spawn has an icon' do
    assert_equal @monster_spawn.icon, shown[:opponent][:icon]
    assert_not shown[:player].key?(:icon)
  end

  test 'the opponent is nil when the monster spawn is gone' do
    @battle.update_columns(opponent_id: SecureRandom.uuid)
    json = shown
    assert json.key?(:opponent)
    assert_nil json[:opponent]
  end
end
