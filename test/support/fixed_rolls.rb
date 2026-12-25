# frozen_string_literal: true

# An RNG for Battle#take_turn! whose seeds make ActionResolver roll the given results, in order (player, dungeon, ...)
class FixedRolls
  SEEDS = {
    'miss' => (0..).find { |seed| Random.new(seed).rand < 0.1 },
    'hit' => (0..).find { |seed| Random.new(seed).rand.between?(0.2, 0.8) },
    'crit' => (0..).find { |seed| Random.new(seed).rand >= 0.9 },
  }.freeze

  def initialize(*rolls)
    @rolls = rolls
  end

  def rand(_max)
    SEEDS.fetch(@rolls.shift || raise('no more rolls expected'))
  end
end
