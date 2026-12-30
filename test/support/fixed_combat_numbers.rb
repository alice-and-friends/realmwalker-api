# frozen_string_literal: true

# For tests about the rules of a battle rather than its numbers: every basic attack does 5 damage (10 on a critical hit)
# and nobody has any defense, whatever the level, gear and monster. The real numbers have their own tests
# (combat_numbers_test.rb). Include it in a test class.
module FixedCombatNumbers
  BASIC_DAMAGE = (5..5).freeze

  module Pinned
    def damage_range_against(*, **)
      FixedCombatNumbers.active ? BASIC_DAMAGE : super
    end

    def defense_against(*)
      FixedCombatNumbers.active ? 0 : super
    end
  end

  class << self
    attr_accessor :active
  end

  [User, MonsterSpawn].each { |fighter| fighter.prepend(Pinned) }

  def before_setup
    FixedCombatNumbers.active = true
    super
  end

  def after_teardown
    super
  ensure
    FixedCombatNumbers.active = false
  end
end
