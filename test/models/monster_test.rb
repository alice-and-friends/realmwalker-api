# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_rolls'

class MonsterTest < ActiveSupport::TestCase
  test 'there are monsters in the test database' do
    assert_operator Monster.count, :>, 0
  end

  # --- Abilities: keys of moves for monsters. The basic attack and each ability are equally likely.

  def monster(*abilities)
    Monster.first!.tap { |monster| monster.abilities = abilities }
  end

  def moves(monster, turns: 1000)
    rng = Random.new(1)
    Array.new(turns) { monster.choose_move(rng).key }.tally
  end

  test 'a monster without abilities always uses its basic attack, and rolls nothing for that' do
    rng = Random.new(1)
    assert_equal 'basic_attack', monster.choose_move(rng).key
    assert_equal Random.new(1).rand, rng.rand
  end

  test 'a monster with one ability uses it in about half of its turns' do
    used = moves(monster('bite_poison'))
    assert_equal %w[basic_attack bite_poison], used.keys.sort
    assert_in_delta 500, used['bite_poison'], 50
  end

  test 'fixed rolls give it its basic attack, and keep the rolls for the hits' do
    rolls = FixedRolls.new('hit')

    assert_equal 'basic_attack', monster('bite_poison').choose_move(rolls).key
    assert_equal FixedRolls::SEEDS['hit'], rolls.rand(2**31)
  end

  test 'an ability that is no longer in the code is skipped instead of breaking the battle' do
    assert_equal({ 'basic_attack' => 1000 }, moves(monster('gone')))
  end

  test 'its attacks are the basic attack and its abilities, without those that are no longer in the code' do
    assert_equal %w[basic_attack], monster.attacks.map(&:key)
    assert_equal %w[basic_attack bite_poison], monster('gone', 'bite_poison').attacks.map(&:key)
  end

  test 'refuses abilities that are not for monsters, or are there twice' do
    assert_predicate monster, :valid?
    assert_predicate monster('bite_poison'), :valid?
    [%w[unknown], %w[venom_strike], %w[flee], %w[bite_poison bite_poison]].each do |abilities|
      invalid = monster(*abilities)
      assert_not invalid.valid?, abilities.inspect
      assert_predicate invalid.errors[:abilities], :any?
    end
  end
end
