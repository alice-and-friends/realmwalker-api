# frozen_string_literal: true

# An RNG for Battle#take_turn! whose seeds make ActionResolver roll the given results, in order (player, monster spawn, ...)
class FixedRolls
  SEEDS = {
    'miss' => (0..).find { |seed| Random.new(seed).rand < 0.1 },
    'hit' => (0..).find { |seed| Random.new(seed).rand.between?(0.2, 0.8) },
    'crit' => (0..).find { |seed| Random.new(seed).rand >= 0.9 },
  }.freeze

  def initialize(*rolls)
    @rolls = rolls
  end

  # A monster with an ability first rolls for its move, with a small maximum. It gets its basic attack, or a random
  # monster spawn with such a monster would use up a roll that is meant for a hit.
  def rand(max)
    return 0 if max < 100

    SEEDS.fetch(@rolls.shift || raise('no more rolls expected'))
  end
end
