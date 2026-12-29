# frozen_string_literal: true

require 'test_helper'

class AliasesTest < ActiveSupport::TestCase
  test 'an item knows which monsters drop it' do
    item = MonsterItem.first!.item

    assert_includes item.monsters, MonsterItem.first!.monster
    assert_equal item.monsters, item.dropped_by
    assert_equal item.monsters, item.lootable_from
  end

  test 'the turns of a battle are its actions' do
    battle = Battle.new

    assert_equal battle.actions, battle.turns
  end

  test 'every model loads' do
    assert_nothing_raised { Rails.application.eager_load! }
  end
end
