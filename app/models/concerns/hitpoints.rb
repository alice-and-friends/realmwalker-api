# frozen_string_literal: true

module Hitpoints
  extend ActiveSupport::Concern

  included do
    validates :max_hp, presence: true, numericality: { greater_than: 0 }
    validates :hp, presence: true, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: :max_hp }
  end
end
