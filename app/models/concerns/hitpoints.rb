# frozen_string_literal: true

module Hitpoints
  extend ActiveSupport::Concern

  included do
    validates :max_hp, presence: true, numericality: { greater_than: 0 }
    validates :hp, presence: true, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: :max_hp }
  end

  # Stored HP, guarded: inside a tracked request or job it must have been settled first (HpSettlement).
  # Code that must read the raw column (the evaluator, the ledger, validations, defaults) uses self[:hp].
  def hp
    HpSettlement.check_read!(self)
    super
  end

  # Validations check the stored value; they must not trip the guard (e.g. saving the user while authorizing)
  def read_attribute_for_validation(attribute)
    attribute.to_s == 'hp' ? self[:hp] : super
  end
end
