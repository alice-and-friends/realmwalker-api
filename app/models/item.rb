# frozen_string_literal: true

class Item < ApplicationRecord
  include Protects

  self.inheritance_column = nil
  self.primary_key = 'id'

  # The item types in two levels: category, then type (Alice, 2026-12-31). An item stores only the key of its type.
  # A key never changes, a name can.
  CATEGORIES = {
    'body_equipment' => ['Body Equipment', {
      'helmet' => 'Helmets', 'armor' => 'Armors', 'shield' => 'Shields', 'legs' => 'Legs', 'boots' => 'Boots',
      'amulet' => 'Amulets and Necklaces', 'ring' => 'Rings',
    }],
    'weapons' => ['Weapons', {
      'melee_weapon' => 'Melee Weapons', 'ranged_weapon' => 'Ranged Weapons',
    }],
    'household_items' => ['Household Items', {
      'decoration' => 'Decorations', 'toy' => 'Toys', 'clothing_accessory' => 'Clothing Accessories',
    }],
    'plants_and_animal_products' => ['Plants, Animal Products', {
      'creature_product' => 'Creature Products', 'liquid' => 'Liquids', 'plants_and_herbs' => 'Plants and Herbs',
    }],
    'consumables' => ['Consumables', {
      'food' => 'Food', 'potion' => 'Potions', 'spell_scroll' => 'Spell Scrolls', 'rune' => 'Runes',
    }],
    'tools_and_other_equipment' => ['Tools and other Equipment', {
      'key' => 'Keys', 'tool' => 'Tools', 'container' => 'Containers', 'kitchen_tool' => 'Kitchen Tools',
      'musical_instrument' => 'Musical Instruments', 'book' => 'Books', 'documents' => 'Documents and Papers',
    }],
    'other_items' => ['Other Items', {
      'valuable' => 'Valuables', 'magical_item' => 'Magical Items', 'metal' => 'Metals', 'quest_item' => 'Quest Items',
      'rubbish' => 'Rubbish',
    }],
  }.freeze
  ITEM_TYPES = CATEGORIES.values.flat_map { |_name, types| types.keys }.freeze
  WEAPON_TYPES = CATEGORIES['weapons'].last.keys.freeze
  EQUIPMENT_TYPES = (CATEGORIES['body_equipment'].last.keys + WEAPON_TYPES).freeze # What can be worn
  RARITIES = %w[always very_common common uncommon rare epic legendary].freeze

  has_many :trade_offers, dependent: :delete_all
  has_many :inventory_items, dependent: :delete_all
  has_many :monster_items, dependent: :delete_all
  has_many :monsters, through: :monster_items, source: :monster
  alias_method :dropped_by, :monsters
  alias_method :lootable_from, :monsters

  validates :type, presence: true, inclusion: { in: ITEM_TYPES, message: "is '%{value}', which is not an item type" }
  validates :rarity, presence: true, inclusion: { in: RARITIES }, if: :lootable? || :equipment?
  validate :must_be_weapon_if_two_handed
  validate :must_be_a_weapon_move, if: -> { basic_attack_changed? || type_changed? }
  validates :id, :name, presence: true, uniqueness: true
  validate :must_be_meaningful_bonus
  validate :must_have_stats_for_equipment
  validate :must_have_appropriate_rarity
  validate :must_be_stackable
  validate :must_be_equipment_to_protect

  scope :always, -> { where(rarity: 'always') }
  scope :very_common, -> { where(rarity: 'very_common') }
  scope :common, -> { where(rarity: 'common') }
  scope :uncommon, -> { where(rarity: 'uncommon') }
  scope :rare, -> { where(rarity: 'rare') }
  scope :epic, -> { where(rarity: 'epic') }
  scope :legendary, -> { where(rarity: 'legendary') }
  scope :stackable, -> { where(stackable: 'true') }

  # Tell ActiveRecord this is not an auto-incrementing id column
  def self.sequence_name
    nil
  end

  # "3 Small Emeralds", "2 Pieces of Cloth", "2 pairs of Leather Boots", or for a single one "an Opal", "a pair of Leather Boots".
  # Takes a name, because a death keeps the names of what was lost and not the items.
  def self.quantity_text(name, quantity)
    thing, rest = name.split(/(?= (?:of|in) )/, 2) # The thing itself gets the plural: "Ghosts in a Jar"
    plural = thing.pluralize
    pair = plural == thing && thing.singularize != thing # The name is a plural already: "Boots", "Greaves"

    if quantity == 1
      return "a pair of #{name}" if pair

      return "#{name.match?(/\A[aeiou]/i) ? 'an' : 'a'} #{name}"
    end

    "#{quantity} #{'pairs of ' if pair}#{plural}#{rest}"
  end

  def sell_offers
    TradeOffer.where('trade_offers.sell_offer IS NOT NULL AND trade_offers.item_id IN (?)', id)
  end

  def buy_offers
    TradeOffer.where('trade_offers.buy_offer IS NOT NULL AND trade_offers.item_id IN (?)', id)
  end

  def sold_by_npc?(npc)
    id.in? npc.sell_offers.pluck(:item_id)
  end

  def bought_by_npc?(npc)
    id.in? npc.buy_offers.pluck(:item_id)
  end

  def lootable?
    dropped_by.any?
  end

  # TODO: Refactor N+1 Query
  # Suggestion: Materialized view item_price_index
  def value
    highest_buy_offer = buy_offers.order(buy_offer: :desc).select(:buy_offer).pluck(:buy_offer).first
    lowest_sell_offer = sell_offers.order(sell_offer: :asc).select(:sell_offer).pluck(:sell_offer).first

    return lowest_sell_offer if lowest_sell_offer && equipable?

    return highest_buy_offer if highest_buy_offer

    lowest_sell_offer
  end

  def equipable?
    type.in? EQUIPMENT_TYPES
  end

  def weapon?
    type.in? WEAPON_TYPES
  end

  # A melee and a ranged weapon can't be worn together, so they share a slot
  def types_in_same_slot
    weapon? ? WEAPON_TYPES : [type]
  end

  def bonuses
    bonuses = []
    bonuses << "+#{classification_attack_bonus} attack against #{classification_bonus.pluralize}" if classification_attack_bonus&.positive?
    bonuses << "+#{classification_defense_bonus} defense against #{classification_bonus.pluralize}" if classification_defense_bonus&.positive?
    bonuses << "+#{(100 * xp_bonus).to_i}% xp" if xp_bonus&.positive?
    bonuses << "+#{(100 * loot_bonus).to_i}% loot" if loot_bonus&.positive?
    bonuses + immunities.map { |type| "immune to #{type}" } + resistances.map { |type| "resistant to #{type}" }
  end

  private

  def must_be_weapon_if_two_handed
    errors.add(:two_handed, 'Only weapons can be two handed') if two_handed && !weapon?
  end

  def must_be_a_weapon_move
    return if basic_attack.nil?
    return errors.add(:basic_attack, 'is only for weapons') unless weapon?

    moves = ActionTypes.all.select { |move| move.weapon == 'required' }.map(&:key)
    errors.add(:basic_attack, "must be one of #{moves.join(', ')}") unless basic_attack.in?(moves)
  end

  def must_be_meaningful_bonus
    if classification_bonus && classification_attack_bonus.to_i.zero? && classification_defense_bonus.to_i.zero?
      errors.add(:base, 'Has a classification bonus without any added attack or defense')
    end
  end

  def must_have_stats_for_equipment
    return unless equipable?

    # TODO: check other equipment

    return unless weapon?

    errors.add(:attack, 'Must be positive on weapon') unless attack.to_i.positive?
    errors.add(:weapon_ability, 'Must be present on weapon') if weapon_ability.nil?
  end

  def must_have_appropriate_rarity
    return if equipable? # All rarities allowed for equipment

    if type.in? %w[valuable tool key plants_and_herbs]
      errors.add(:rarity, "#{name}: Rarity level '#{rarity}' not suitable for #{type}.") if rarity.in? %w[epic legendary]
      return
    end

    if rarity.in? %w[rare epic legendary]
      errors.add(:rarity, "#{name}: Rarity level '#{rarity}' is only suitable for equipment.")
    end
  end

  def must_be_equipment_to_protect
    return if equipable?

    %i[immunities resistances].each { |attribute| errors.add(attribute, 'are only for equipment') if self[attribute].any? }
  end

  def must_be_stackable
    return unless drop_max_amount > 1

    errors.add(:stackable, 'Must be stackable if drop_max_amount exceeds one') unless stackable
  end
end
