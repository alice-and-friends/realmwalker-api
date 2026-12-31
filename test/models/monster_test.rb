# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_rolls'

class MonsterTest < ActiveSupport::TestCase
  test 'there are monsters in the test database' do
    assert_operator Monster.count, :>, 0
  end

  # --- Its action types are everything it can do. Each is as likely.

  def monster(*keys)
    Monster.first!.tap { |monster| monster.action_type_keys = keys }
  end

  def moves(monster, turns: 1000)
    rng = Random.new(1)
    Array.new(turns) { monster.choose_move(rng).key }.tally
  end

  test 'a monster with one action type always uses it, and rolls nothing for that' do
    rng = Random.new(1)
    assert_equal 'test_bite', monster('test_bite').choose_move(rng).key
    assert_equal Random.new(1).rand, rng.rand
  end

  test 'a monster with two uses each in about half of its turns' do
    used = moves(monster('basic_attack', 'test_bite'))
    assert_equal %w[basic_attack test_bite], used.keys.sort
    assert_in_delta 500, used['test_bite'], 50
  end

  test 'fixed rolls give it the first one, and keep the rolls for the hits' do
    rolls = FixedRolls.new('hit')

    assert_equal 'basic_attack', monster('basic_attack', 'test_bite').choose_move(rolls).key
    assert_equal FixedRolls::SEEDS['hit'], rolls.rand(2**31)
  end

  test 'one that is no longer in the code is left out instead of breaking the battle' do
    assert_equal %w[test_bite], monster('gone', 'test_bite').action_types.map(&:key)
    assert_equal({ 'test_bite' => 1000 }, moves(monster('gone', 'test_bite')))
    assert_nil monster('gone').choose_move(Random.new(1))
  end

  test 'can have every attack that needs no item, also those that weapons have' do
    assert_predicate monster('basic_attack', 'test_bite', 'test_stab', 'test_venom'), :valid?
  end

  test 'refuses action types that are not for monsters, are there twice, or none at all' do
    [%w[unknown], %w[test_potion], %w[test_cleanse], %w[flee], %w[test_bite test_bite], []].each do |keys|
      invalid = monster(*keys)
      assert_not invalid.valid?, keys.inspect
      assert_predicate invalid.errors[:action_types], :any?
    end
  end
end
