# frozen_string_literal: true

# For records with a polymorphic `source` that must stay readable: if the stored class doesn't exist (any more), the source
# counts as gone, like one whose row was deleted. Rails would raise a NameError, on every request that settles HP.
module ReadableSource
  extend ActiveSupport::Concern

  def source
    return super if source_type.nil? || source_type.safe_constantize.then { |type| type.is_a?(Class) && type < ActiveRecord::Base }

    StoredProblems.report("source type #{source_type}", "has the unknown source type #{source_type.inspect}: read as no source", self)
    nil
  end
end
