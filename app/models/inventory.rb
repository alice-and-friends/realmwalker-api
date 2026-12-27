# frozen_string_literal: true

class Inventory < ApplicationRecord
  belongs_to :user, optional: true
  belongs_to :realm_location, optional: true
  has_many :inventory_items, dependent: :delete_all

  validates :user_id, :realm_location_id, uniqueness: true, allow_nil: true
  validates :gold, numericality: { greater_than_or_equal_to: 0 }
  validate :must_belong_to_something

  def owner
    # NB: Might return nil if the RealmLocation isn't owned by anyone
    realm_location.present? ? realm_location.owner : user
  end

  def as_loot_container
    container = LootContainer.new
    container.add_gold(gold)
    inventory_items.each do |inventory_item|
      inventory_item.quantity.times { container.add_item inventory_item.item }
    end
    container
  end

  def add(item)
    Rails.logger.warn '⚠️ Inventory.add is deprecated! Use InventoryTransaction instead.'

    raise 'not an item' unless item.instance_of? Item

    receive(item)
  end

  # Players and bases keep what stacks in one row. What grows or lies in the world stays one row each.
  def holds_stacks?
    user_id.present? || realm_location.is_a?(Base)
  end

  # One new thing. Returns the row it is in.
  def receive(item)
    transaction do
      stack = stack_of(item)
      next inventory_items.create!(item: item) unless stack

      grow!(stack, 1)
    end
  end

  # A row from elsewhere, whole. Returns the row it ends up in.
  def take_in(inventory_item)
    transaction do
      stack = stack_of(inventory_item.item, except: inventory_item) if inventory_item.writing_id.nil?
      if stack
        grow!(stack, inventory_item.quantity)
        inventory_item.destroy!
        stack
      else
        inventory_item.update!(inventory: self)
        inventory_item
      end
    end
  end

  private

  def grow!(stack, amount)
    stack.update!(quantity: stack.quantity + amount)
    inventory_items.reset # A loaded list would still have the old quantity
    stack
  end

  # The row more of this item would join, locked until the transaction ends
  def stack_of(item, except: nil)
    return unless item.stackable && holds_stacks?

    Inventory.lock.find(id) # So two at once don't both start a stack
    inventory_items.lock.where(item: item, is_equipped: false, writing_id: nil).where.not(id: except&.id).order(:id).first
  end

  def must_belong_to_something
    errors.add('Inventory must belong to either a user or a realm location') if user_id.nil? && realm_location_id.nil?
  end
end
