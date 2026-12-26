# frozen_string_literal: true

require 'test_helper'

class ItemTest < ActiveSupport::TestCase
  test 'can create item' do
    assert Item.create!(
      id: 1_000_000,
      name: 'Test item',
      type: 'miscellaneous',
      icon: 'test',
    )
  end
  test 'requires explicit id, does not auto increment' do
    assert_raises ActiveRecord::RecordInvalid do
      Item.create!(
        name: 'Test item',
        type: 'miscellaneous',
        icon: 'test',
      )
    end
  end
end
