# frozen_string_literal: true

require 'test_helper'

class DamageTypesTest < ActiveSupport::TestCase
  test 'bleeding is physical damage (Alice, 2027-01-02)' do
    assert DamageTypes.physical?('bleeding')
    assert_equal %w[bleeding bludgeoning piercing slashing], DamageTypes::PHYSICAL.sort
    assert_not DamageTypes.physical?('poison')
  end

  test 'each type is in one group, and bleeding can still be resisted' do
    assert_equal DamageTypes::ALL.uniq, DamageTypes::ALL
    assert_includes DamageTypes::RESISTIBLE, 'bleeding'
  end
end
