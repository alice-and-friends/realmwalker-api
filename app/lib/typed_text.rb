# frozen_string_literal: true

# A line of text for the player that knows which words and numbers in it belong to a damage type (DamageTypes), so the
# client can color them. Each piece is a string, or [string, damage type]:
#
#   TypedText.new('Deals ', ['5', 'bludgeoning'], ' damage')
#   #text  => "Deals 5 damage"
#   #parts => [{ text: "Deals " }, { text: "5", damage_type: "bludgeoning" }, { text: " damage" }]
class TypedText
  attr_reader :parts

  # A piece can be a TypedText too
  def initialize(*pieces)
    @parts = pieces.flat_map do |piece|
      next piece.parts if piece.is_a?(TypedText)

      text, damage_type = piece
      { text: text, damage_type: damage_type }.compact
    end
  end

  # Sentences, with a space between them
  def self.join(texts)
    new(*texts.flat_map { |text| [' ', text] }.drop(1))
  end

  def text
    parts.pluck(:text).join
  end

  # Both, as the API sends them
  def to_h
    { text: text, parts: parts }
  end
end
