# frozen_string_literal: true

# A list of moves from ActionTypes, for an item (what it lets a player do) and a monster (everything it can do). The
# column holds their keys. Adding or changing a move is done in ActionTypes, saying who has it in the sheets.
module HasActionTypes
  extend ActiveSupport::Concern

  included do
    validate :must_have_possible_action_types
  end

  # The definitions, in the order of the list. One that has left the code since the last import is left out.
  def action_types
    action_type_keys.select { |key| ActionTypes.valid?(key) }.map { |key| ActionTypes.find(key) }
  end

  private

  def must_have_possible_action_types
    allowed = ActionTypes.all.select { |action_type| possible_action_type?(action_type) }.map(&:key)
    (action_type_keys - allowed).each { |key| errors.add(:action_types, "has '#{key}', but must be one of #{allowed.join(', ')}") }
    action_type_keys.tally.each { |key, times| errors.add(:action_types, "has #{key} more than once") if times > 1 }
  end
end
