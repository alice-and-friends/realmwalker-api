# frozen_string_literal: true

class User < ApplicationRecord
  include Hitpoints
  include HasConditions
  include Regenerates
  include Mortal
  include AbilityScores
  include LevelHealth
  include PlayerCombat

  LEVEL_XP_INCREMENT = 100
  MAX_XP = 1_000_000
  ACHIEVEMENTS = %w[].freeze
  STARTING_EQUIPMENT = ['Shortsword', 'Leather Armor', 'Brass Helmet'].freeze # Changing this may result in failing tests

  has_one :inventory, dependent: :destroy
  has_one :base, inverse_of: :owner, foreign_key: 'owner_id', dependent: :destroy
  has_many :writings, foreign_key: :author_id, inverse_of: :author, dependent: :nullify
  has_many :monster_spawn_searches, dependent: :delete_all
  has_many :searched_monster_spawns, through: :monster_spawn_searches, source: :monster_spawn
  has_many :battles_as_player, class_name: 'Battle', foreign_key: :player_id, inverse_of: :player, dependent: nil
  belongs_to :portrait, optional: true

  serialize :auth0_user_data, coder: Auth0UserData
  serialize :preferences, type: Hash, coder: YamlInJson

  validates :auth0_user_id, presence: true, uniqueness: true
  validates :email, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :level, presence: true, numericality: { greater_than: 0 }
  validate :must_have_valid_auth0_user_data
  validate :must_be_valid_achievements
  validate :must_have_valid_access_token
  validate :must_be_valid_runestone_ids

  # Create inventory and grant starting equipment to new players
  after_initialize :set_default_preferences
  after_initialize :set_default_character_stats
  before_validation :sanitize_username, if: :will_save_change_to_display_name?
  after_create { self.inventory = Inventory.create!(user: self) }
  after_create :give_starting_equipment
  before_destroy { RealmLocation.where(owner_id: id).destroy_all }

  delegate :gold, to: :inventory
  delegate :inventory_items, to: :inventory
  alias_attribute :asis, :ability_score_improvements # Terminal shortcut only, do not reference in code

  def self.total_xp_needed_for_level(level)
    ((10 * (level - 1))**2) + ((level - 1) * LEVEL_XP_INCREMENT)
  end

  def self.find_by_access_token(access_token)
    return nil if access_token.nil?

    user = User.find_by(access_token: access_token)
    return nil unless user

    user.access_token_expires_at > Time.current ? user : nil
  end

  def battles
    raise 'Relation not implemented due to complexity - Prefer querying on Battle class instead.'
  end

  # PLACEHOLDER rate: full HP in Regenerates::PLAYER_MINUTES_TO_FULL_HP minutes
  def regeneration_per_hour
    max_hp.to_f * 60 / PLAYER_MINUTES_TO_FULL_HP
  end

  def name
    display_name || auth0_user_data.given_name || 'User'
  end

  def player_tag
    "#{name}##{id}"
  end

  def inventory_count_by_item_id(item_id)
    inventory_items.where(item_id: item_id).sum(:quantity)
  end

  def equipped_items
    @equipped_items ||= inventory_items.joins(:item).where(is_equipped: true).load
  end

  def consumable_items
    @consumable_items ||= inventory_items.joins(:item).where(items: { consumable: true }).load
  end

  def gain_item(item)
    Rails.logger.warn '⚠️ User.gain_item is deprecated! Use InventoryTransaction instead.'

    inventory.receive(item)
  end

  def lose_item(item)
    Rails.logger.warn '⚠️ User.lose_item is deprecated! Use InventoryTransaction instead.'

    # A spare goes before a copy the player is wearing
    inventory_items.where(item: item).order(:is_equipped, :id).first.take!
  end

  # Equips an item, or advises the player that some items will be unequipped if the requested item is equipped
  #
  # @param [InventoryItem] inventory_item The InventoryItem to equip
  # @param [Boolean] force If true, will not warn that other items will become unequipped to make room
  # @return [Boolean] Whether the item was equipped
  # @return [InventoryItem[]] Which items need to be unequipped, or if force=true which items were unequipped by this function
  def equip_item(inventory_item, force = false)
    max_items_of_type = inventory_item.item.type == 'ring' ? 2 : 1

    # Sometimes, equipping one item will require that the player de-equips another. This is done automatically if (force=true)
    items_to_unequip = []

    # Find if any items in the same slot are currently equipped
    equipped_items_of_this_type = equipped_items.where('items.type': inventory_item.item.types_in_same_slot)

    # Special logic for equipping two-handed weapons and shields
    # NB: You probably shouldn't change the order of these checks
    if inventory_item.item.two_handed == true
      items_to_unequip += equipped_items.where('type IN (?)', Item::WEAPON_TYPES + ['shield'])
    elsif equipped_items_of_this_type.count >= max_items_of_type
      if max_items_of_type > 1
        items_to_unequip << equipped_items_of_this_type.first
      else
        items_to_unequip += equipped_items_of_this_type
      end
    elsif inventory_item.item.type == 'shield'
      items_to_unequip += equipped_items.where('items.two_handed': true)
    end

    if items_to_unequip.empty?
      inventory_item.update!(is_equipped: true)
      return true, []
    else
      if force
        items_to_unequip.each do |unequip_this|
          unequip_item(unequip_this)
        end
        inventory_item.update!(is_equipped: true)
        return true, items_to_unequip
      else
        return false, items_to_unequip
      end
    end
  end

  def unequip_item(inventory_item)
    inventory_item.update!(is_equipped: false)
  end

  def weapon
    equipped_items.find_by(items: { type: Item::WEAPON_TYPES })
  end

  def amulet_of_loss
    equipped_items.find_by(items: { name: 'Amulet of Loss' })
  end

  def amulet_of_life
    equipped_items.find_by(items: { name: 'Amulet of Life' })
  end

  def equipped?(item_name)
    equipped_items.find_by(items: { name: item_name }).present?
  end

  def attack(classification = nil)
    modifier = equipped_items.sum('items.attack')
    if classification
      modifier += equipped_items.where(items: { classification_bonus: classification }).sum('items.classification_attack_bonus')
    end
    modifier
  end

  def defense(classification = nil)
    modifier = equipped_items.sum('items.defense')
    if classification
      modifier += equipped_items.where(items: { classification_bonus: classification }).sum('items.classification_defense_bonus')
    end
    modifier
  end

  def set_level
    # Check if current level is accurate
    current_level_xp_req = User.total_xp_needed_for_level(level)
    next_level_xp_req = User.total_xp_needed_for_level(level + 1)
    return if (xp >= current_level_xp_req) && (xp < next_level_xp_req)

    # Calculate new level
    n = 1
    n += 1 while User.total_xp_needed_for_level(n) <= xp
    self.level = n - 1
  end

  def xp_level_report
    next_level_at = User.total_xp_needed_for_level(level + 1)
    levels_xp_diff = User.total_xp_needed_for_level(level + 1) - User.total_xp_needed_for_level(level)
    level_xp_surplus = xp - User.total_xp_needed_for_level(level)
    {
      xp: xp,
      level: level,
      next_level_at: next_level_at,
      to_next_level: next_level_at - xp,
      next_level_progress: (level_xp_surplus.to_f / levels_xp_diff * 100.0).floor,
    }
  end

  def xp_multiplier
    1.0 + equipped_items.sum('items.xp_bonus')
  end

  def loot_bonus
    equipped_items.sum('items.loot_bonus')
  end

  def gains_or_loses_gold(amount)
    Rails.logger.warn '⚠️ User.gains_or_loses_gold is deprecated! Use InventoryTransaction instead.'

    prev_gold = inventory.gold.freeze

    inventory.gold += amount
    inventory.gold = 0 if inventory.gold.negative? # Can't have less than 0 gold
    inventory.save!
    {
      prev_gold: prev_gold,
      current_gold: inventory.gold,
      gold_diff: inventory.gold - prev_gold,
    }
  end

  # Settles the player first, unless the caller has (HasConditions#without_settling), so xp and HP are current
  def gains_or_loses_xp(amount)
    transaction do
      settle! if persisted? && !settled_by_caller?
      without_settling { change_xp(amount) }
    end
  end

  def death_xp_penalty
    -(
      (0.02 * self.xp) + (100 * (level - 1))
    )
  end

  # All or nothing: what it returns as lost is really gone from the player.
  def handle_death(monster_spawn = nil)
    transaction { apply_death(monster_spawn && MonsterSpawn.lock.find_by(id: monster_spawn.id)) }
  end

  def give_starting_equipment
    # STARTING_EQUIPMENT += ['Angelic Axe', 'Amulet of Loss', 'Amulet of Life', 'Amulet of Abundance', 'Ring of Treasure Hunter', 'Relic Sword', 'Shield of Destiny'] if Rails.env.development?

    transaction = InventoryTransaction.create!(
      description: "Give starting equipment to user#{id}",
    )
    transaction.order_add_gold(10, inventory)

    # Items
    STARTING_EQUIPMENT.each do |item_name|
      item = Item.find_by(name: item_name)
      throw "No such item as #{item_name}" if item.nil?
      transaction.order_create_item(item, inventory)
    end
    success = transaction.save_and_apply!

    if success
      # Equip the new items
      inventory_items.reload.each do |inventory_item|
        equip_item(inventory_item, true)
      end
    end

    success
  end

  def construct_base_at(point)
    raise('User already owns a structure') if base.present?

    # Create a real life location that we can attach a base to
    nearest_real_world_location = RealWorldLocation.nearest(point.latitude, point.longitude)
    base_real_world_location = RealWorldLocation.new(
      type: RealWorldLocation.types[:user_owned],
      coordinates: point,
      region: nearest_real_world_location.region,
      relevance_grade: RealWorldLocation.relevance_grades[:user_generated],
    )
    raise('Failed to validate real world location') unless base_real_world_location.valid?

    # Create a base on the real world location
    base = Base.new(
      owner: self,
      real_world_location: base_real_world_location,
    )
    raise('Failed to validate base') unless base.valid?

    # Save both or neither
    transaction do
      base_real_world_location.save!
      base.save!
    end

    base
  end

  # @return [Boolean] whether this runestone counts as a new discovery
  def discover_runestone(runestone_id)
    unless RunestonesHelper.valid_runestone_id? runestone_id
      error_msg = "User attempted to discover runestone id '#{runestone_id}', which is not valid."
      Rails.logger.error(error_msg)
      throw(:invalid, error_msg) if Rails.env.test? # TODO: why are we doing this? It would make more sense if test env behaved same as other env
      return false
    end

    return false if runestone_id.in? discovered_runestones # The runestone has already been previously discovered

    discovered_runestones << runestone_id # Add to the user's list of discovered runestones
    return true if save

    reload # Save failed, so make sure we reset any changes to avoid confusing the controller
    false # Since we failed the save, it doesn't count as a new discovery
  end

  def discovered_runestone?(runestone_id)
    throw("'#{runestone_id}' is not a valid runestone id") unless RunestonesHelper.valid_runestone_id? runestone_id

    discovered_runestones.include? runestone_id
  end

  # Only for testing purposes, f.ex. inventory layout changes. Alice runs it from the rails console, so it has no callers in the code
  def give_assorted_loot
    return unless Rails.env.development?

    [
      'Spear',
      'Gearwheel Chain',
      'Wedding Ring',
      'Golden Armor',
      'Amulet of Life',
      'Broken Amulet',
      'Sunfire Cloak',
      'Opal',
      'Nose Ring',
      'Giant Sword',
      'Giant Sword',
      'Ghost in a Jar',
      'Giant Topaz',
      'Small Emerald',
      'Small Emerald',
      'Small Emerald',
      'Moonlight Crystal',
      'Moonlight Crystal',
      'Piece of Cloth',
      'Vial of Ink',
      'Opal',
      'Crusader Helmet',
      'Small Diamond',
      'Modified Crossbow',
      'Small Diamond',
      'Great Shield',
    ].each do |query|
      item = Item.find_by(name: query)
      gain_item item unless item.nil?
    end
  end

  # Check if the user has searched a specific monster spawn
  def searched_monster_spawn?(monster_spawn)
    raise ArgumentError, 'Expected a MonsterSpawn object' unless monster_spawn.is_a?(MonsterSpawn)

    monster_spawn_searches.exists?(monster_spawn: monster_spawn)
  end

  protected

  def must_have_valid_auth0_user_data
    errors.add(:auth0_user_data, 'is missing property sub') if auth0_user_data.sub.nil?
    errors.add(:auth0_user_data, 'is missing property given_name') if auth0_user_data.given_name.nil?
    errors.add(:auth0_user_data, 'is missing property family_name') if auth0_user_data.family_name.nil?
    # errors.add(:auth0_user_data, 'is missing property email') if auth0_user_data.email.nil?
  end

  def must_have_valid_access_token
    errors.add(:base, 'access token without expiration date is not allowed') if access_token.present? && access_token_expires_at.nil?
  end

  private

  def change_xp(amount)
    prev_xp = xp.freeze
    prev_level = level.freeze

    (amount *= xp_multiplier).to_i if amount.positive?

    self.xp += amount
    self.xp = 0 if self.xp.negative? # xp can never be less than 0
    self.xp = User::MAX_XP if self.xp > User::MAX_XP # don't exceed xp limit, this enforces max level = 100
    set_level
    trim_ability_score_improvements
    save!
    {
      prev_xp: prev_xp,
      current_xp: self.xp,
      xp_diff: self.xp - prev_xp,
      xp_changed: self.xp != prev_xp,
      prev_level: prev_level,
      current_level: level,
      level_diff: level - prev_level,
      level_changed: level != prev_level,
    }
  end

  # monster_spawn: freshly loaded and locked, before anything is written to the player (the order of ConditionLocks), so two
  # players who die there at once don't both create an inventory for it
  def apply_death(monster_spawn)
    inventory_changes = {
      inventory_lost: false,
      equipment_lost: false,
      amulet_of_loss_consumed: false,
      amulet_of_life_consumed: false,
      items_lost: [], # Names, one per item
    }

    if amulet_of_life.present?
      xp_level_change = gains_or_loses_xp(0)
      amulet_of_life.destroy!
      inventory_changes[:amulet_of_life_consumed] = true
    else
      xp_level_change = gains_or_loses_xp(death_xp_penalty)

      if amulet_of_loss.present?
        amulet_of_loss.destroy!
        inventory_changes[:amulet_of_loss_consumed] = true
      else
        inventory_changes[:items_lost] += inventory_items.where(is_equipped: false).includes(:item).flat_map { |row| [row.name] * row.quantity }
        if monster_spawn
          # Move inventory contents to the monster spawn's inventory. It gets one when it is created, but searching it or a
          # win in the old battle removes that. update! because the items are reported as lost: never keep them silently.
          monster_spawn_inventory = monster_spawn.inventory || monster_spawn.create_inventory!
          inventory_items.where(is_equipped: false).each { |item| item.update!(inventory: monster_spawn_inventory) }
        else
          inventory_items.where(is_equipped: false).destroy_all
        end
        inventory_changes[:inventory_lost] = true

        # 10% chance of equipment loss
        if equipped_items.empty? == false && rand(1..10) == 1
          lost_equipment = equipped_items.sample
          inventory_changes[:items_lost] << lost_equipment.name
          if monster_spawn
            # Move a random equipment piece to the monster spawn's inventory
            lost_equipment.update!(inventory: monster_spawn_inventory, is_equipped: false)
          else
            lost_equipment.destroy! # TODO: Should use InventoryTransaction
          end
          inventory_changes[:equipment_lost] = true
        end
      end
    end

    [xp_level_change, inventory_changes]
  end

  def set_default_preferences
    self.preferences ||= {}
    self.preferences['sound'] ||= true if self.preferences['sound'].nil?
    self.preferences['music'] ||= false if self.preferences['music'].nil?
    self.preferences['item_frames'] ||= 'None'
    self.preferences['monster_spawn_levels'] ||= Rails.env.development? if self.preferences['monster_spawn_levels'].nil?
    self.preferences['developer'] ||= Rails.env.development? if self.preferences['developer'].nil?
  end

  def set_default_character_stats
    self.hp = self.max_hp = User.max_hp_for_level(level.to_i) if self[:hp].nil? # Raw column: runs on every load (HpSettlement)
  end

  def sanitize_username
    return if display_name.nil?

    self.display_name = NaturalLanguageHelper.sanitize(display_name)
  end

  def must_be_valid_achievements
    # Should have only valid types
    achievements.each do |a|
      errors.add(:tags, "contains an invalid achievement '#{a}'") unless a.in? ACHIEVEMENTS
    end
  end

  def must_be_valid_runestone_ids
    return if discovered_runestones.blank?

    discovered_runestones.each do |id|
      errors.add(:discovered_runestones, "'#{id}' is not a valid runestone ID") and break unless RunestonesHelper.exists?(id)
    end
  end
end
