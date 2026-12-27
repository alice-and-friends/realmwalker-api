# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class MonsterTest < ActiveSupport::TestCase
  test 'there are monsters in the test database' do
    assert_operator Monster.count, :>, 0
  end

  # --- Abilities: { key of a monster move => percent of its turns }

  def monster(abilities)
    Monster.first!.tap { |monster| monster.abilities = abilities }
  end

  def moves(monster, turns: 1000)
    rng = Random.new(1)
    Array.new(turns) { monster.choose_move(rng).key }.tally
  end

  test 'a monster without abilities always uses its basic attack, and rolls nothing for that' do
    rng = Random.new(1)
    assert_equal 'basic_attack', monster({}).choose_move(rng).key
    assert_equal Random.new(1).rand, rng.rand
  end

  test 'a monster uses an ability in about its percentage of the turns' do
    used = moves(monster('bite' => 30))
    assert_equal %w[basic_attack bite], used.keys.sort
    assert_in_delta 300, used['bite'], 50
  end

  test 'an ability of 100% is used every turn' do
    assert_equal({ 'bite' => 1000 }, moves(monster('bite' => 100)))
  end

  test 'the first ability takes the lowest numbers, and the basic attack what is left' do
    snake = monster('bite' => 30)
    keys = [0, 29, 30, 99].map do |number|
      rng = Object.new
      rng.define_singleton_method(:rand) { |_max| number }
      snake.choose_move(rng).key
    end
    assert_equal %w[bite bite basic_attack basic_attack], keys
  end

  test 'an ability that is no longer in the code is skipped instead of breaking the battle' do
    assert_equal({ 'basic_attack' => 1000 }, moves(monster('gone' => 100)))
  end

  test 'refuses abilities that add up to more than all its turns' do
    ActionTypes.stub(:monster_keys, %w[bite howl]) do
      assert_predicate monster('bite' => 60, 'howl' => 40), :valid?
      too_much = monster('bite' => 60, 'howl' => 41)
      assert_not too_much.valid?
      assert_equal ['Abilities add up to 101%, more than all its turns'], too_much.errors.full_messages
    end
  end

  test 'refuses abilities that are not for monsters, and impossible percentages' do
    assert_predicate monster({}), :valid?
    assert_predicate monster('bite' => 100), :valid?
    impossible = [{ 'unknown' => 10 }, { 'venom_strike' => 10 }, { 'flee' => 10 },
                  { 'bite' => 0 }, { 'bite' => 101 }, { 'bite' => 'often' }, nil]
    impossible.each do |abilities|
      invalid = monster(abilities)
      assert_not invalid.valid?, abilities.inspect
      assert_predicate invalid.errors[:abilities], :any?
    end
  end
end
