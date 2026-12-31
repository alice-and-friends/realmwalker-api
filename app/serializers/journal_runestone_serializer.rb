# frozen_string_literal: true

# A runestone as the journal lists it. RunestoneSerializer is the one on the map.
class JournalRunestoneSerializer < ActiveModel::Serializer
  attributes :id, :name, :text

  delegate :id, :name, :text, to: :object
end
