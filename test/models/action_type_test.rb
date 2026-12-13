# frozen_string_literal: true

require 'test_helper'

class ActionTypeTest < ActiveSupport::TestCase
  setup do
    @action_type_template = {
      key: 'attack_test',
      name: 'Attack Test',
      effect_schemas: [
        { 'type' => 'damage', 'damage_type' => 'bludgeoning', 'target_method' => Effects::TargetMethods::SPECIFY, 'target' => 'target' },
      ],
    }
  end
  test 'there are action types in the test database' do
    assert ActionType.count.positive?
  end
  test 'not allowed to overwrite action type effects' do
    action_type = ActionType.first
    assert_not_nil action_type.effect_schemas
    assert_raises(Exception) { action_type.effect_schemas = [] }
    assert_raises(Exception) { action_type.effect_schemas << {} }
  end
  test 'create action type' do
    new_action_type = ActionType.new(@action_type_template)
    assert new_action_type.save!
  end
  test 'rejects action type with invalid effect' do
    invalid_action_type = ActionType.new(
      key: 'attack_test',
      name: 'Attack Test',
      effect_schemas: [
        { 'type' => 'damage' }, # Missing damage type
      ],
    )
    assert_raise(Exception) { invalid_action_type.save! }
    assert_not invalid_action_type.persisted?
  end
end
