# frozen_string_literal: true

require 'test_helper'

# No model uses attr_readonly at the moment. Without this default of Rails 7.1, one that does would ignore the change
# instead of raising.
class ReadonlyAttributesTest < ActiveSupport::TestCase
  class ReadonlyPortrait < ApplicationRecord
    self.table_name = 'portraits'
    attr_readonly :name
  end

  test 'changing a read-only attribute of a saved record raises' do
    portrait = ReadonlyPortrait.first!

    assert_raises(ActiveRecord::ReadonlyAttributeError) { portrait.name = 'Someone else' }
  end
end
