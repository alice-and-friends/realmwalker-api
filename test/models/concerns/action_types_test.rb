# frozen_string_literal: true

require 'test_helper'

# What must hold for the game's own moves, whichever they are. What moves do is tested with TestActionTypes.
class ActionTypesTest < ActiveSupport::TestCase
  include RealActionTypes

  test 'the definitions are valid' do
    assert ActionTypes.validate_all!
  end

  test 'the moves that the code looks up are there' do
    %w[basic_attack unarmed_strike flee skip].each { |key| assert ActionTypes.valid?(key), key }
  end

  test 'descriptions fit on a button in the battle screen' do
    too_long = ActionTypes.all.select { |action_type| action_type.description.text.length > 25 }
    assert_empty too_long.map(&:key)
  end

  test 'the numbers and conditions in a description have the damage type of the effect they are about' do
    ActionTypes.all.each do |action_type|
      typed = action_type.description.parts.select { |part| part[:damage_type] }.map { |part| [part[:text].delete_suffix(' HP'), part[:damage_type]] }
      expected = action_type.effects.reject { |effect| effect['type'] == 'consume_item' || effect['amount'] == 'formula' }.map do |effect|
        next [effect['condition'], ConditionTypes.find(effect['condition']).damage_type] if effect['condition']

        [effect['amount'].to_s, effect['damage_type'] || 'healing']
      end
      assert_equal expected, typed, action_type.key
    end
  end
end
