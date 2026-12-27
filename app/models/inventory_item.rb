# frozen_string_literal: true

class InventoryItem < ApplicationRecord
  belongs_to :inventory
  belongs_to :item
  belongs_to :writing, optional: true

  validates :quantity, numericality: { only_integer: true, greater_than: 0 }

  before_save :unequip!, if: :will_save_change_to_inventory_id?
  after_destroy :destroy_writing

  scope :alphabetical, -> { joins(:item).order('items.name': :asc, id: :asc) }
  scope :ordered, -> { joins(:item).order(is_equipped: :desc, 'items.name': :asc, id: :asc) }

  delegate :owner, to: :inventory
  delegate :name, to: :item

  def equipped?
    is_equipped
  end

  # Uses up or gives away some of the stack. The row goes with the last one.
  def take!(amount = 1)
    with_lock do
      raise ArgumentError, "Can't take #{amount} of #{quantity}" unless amount.between?(1, quantity)

      amount == quantity ? destroy! : update!(quantity: quantity - amount)
    end
  end

  # Moves some of the stack into a new row. False unless both rows keep at least one.
  def split!(amount)
    with_lock do
      next false unless amount.between?(1, quantity - 1)

      inventory.inventory_items.create!(item: item, quantity: amount)
      update!(quantity: quantity - amount)
    end
  end

  # Puts another stack of the same item into this one. False if the two can't be one.
  def combine!(other)
    transaction do
      [self, other].sort_by(&:id).each(&:lock!)
      next false unless other.id != id && [item_id, inventory_id] == [other.item_id, other.inventory_id]
      next false unless item.stackable && [self, other].none? { |row| row.equipped? || row.writing_id }

      update!(quantity: quantity + other.quantity)
      other.destroy!
      true
    end
  end

  private

  def unequip!
    self.is_equipped = false
  end

  def destroy_writing
    return if writing.blank?

    begin
      writing.destroy!
    rescue ActiveRecord::RecordNotDestroyed
      # this is fine
    end
  end
end
