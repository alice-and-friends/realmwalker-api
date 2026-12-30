# frozen_string_literal: true

require 'test_helper'

class RenewableTest < ActiveSupport::TestCase
  test 'there are renewables in the test database' do
    assert_operator Renewable.count, :>, 0
  end
  test 'renewable has inventory' do
    renewable = generate_test_renewable
    assert_not_nil renewable.inventory
  end
  test 'renewable grows' do
    renewable = generate_test_renewable
    assert_equal 0, renewable.inventory_items.count
    2.times { renewable.grow! }
    assert_equal 2, renewable.inventory_items.count
  end
  test 'should return max items' do
    assert_instance_of Integer, generate_test_renewable.max_items
  end
  test 'renewable does not exceed max items' do
    renewable = generate_test_renewable
    assert_equal 0, renewable.inventory.inventory_items.count
    (1 + renewable.max_items).times { renewable.grow! }
    assert_equal renewable.max_items, renewable.inventory_items.count
  end

  teardown { Timecop.return }

  # The full moon item is picked half of the time. roll: what every rand answers, 0 (picked) or 1 (not picked)
  def during_full_moon(roll:, type: 'flower_forest')
    Timecop.freeze(Time.utc(2027, 1, 14))
    renewable = generate_test_renewable
    renewable.update_columns(sub_type: type) # A new one gets a random type
    renewable.stub(:rand, ->(range = 0..1) { roll.clamp(range.min, range.max) }) { yield renewable }
  end

  test 'grows the full moon item half of the time during a full moon' do
    during_full_moon(roll: 0) do |renewable|
      assert_equal ['Nightshade Blossom'], renewable.grow!
    end
  end

  test 'mines never grow the full moon item' do
    during_full_moon(roll: 0, type: 'mine') do |renewable|
      grown = renewable.grow!
      assert_equal 1, grown.size
      assert_includes Renewable::RENEWABLE_ITEMS['mine'], grown.first
    end
  end

  test 'grows its usual items the other half of the time during a full moon' do
    during_full_moon(roll: 1) do |renewable|
      grown = renewable.grow!
      assert_equal 1, grown.size
      assert_includes Renewable::RENEWABLE_ITEMS[renewable.renewable_type], grown.first
    end
  end

  test 'grows one item more than usual during a full moon' do
    usual = Renewable::MAX_ITEMS
    during_full_moon(roll: 0) do |renewable|
      renewable.fill!
      assert_equal usual + 1, renewable.inventory_items.count
    end
  end

  test 'does not grow the full moon item when there is no full moon' do
    Timecop.freeze(Time.utc(2027, 1, 20))
    renewable = generate_test_renewable
    renewable.update_columns(sub_type: 'flower_forest')
    renewable.stub(:rand, ->(range = 0..1) { range.min }) { renewable.fill! }
    assert_not_includes renewable.inventory_items.map { |inventory_item| inventory_item.item.name }, 'Nightshade Blossom'
  end
end
