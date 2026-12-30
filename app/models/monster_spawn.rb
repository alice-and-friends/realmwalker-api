# frozen_string_literal: true

class MonsterSpawn < RealmLocation
  include Hitpoints
  include HasConditions
  include Regenerates # Monster spawns don't regenerate for now (open decision, docs/conditions.md)
  include LocationStatus

  ACTIVE_DURATION = 2.days # How long monster spawns stay active
  DEFEATED_DURATION = 2.days # How long defeated monster spawns appear on map
  EXPIRED_DURATION = 1.day # How long expired monster spawns are kept in the database
  EXPIRATION_TIMER_LENGTH = 10.minutes # How much notice players get before monster spawns are expired

  class AlreadySearched < StandardError; end

  # Enrolled in the open transaction like a saved record (as HpSettlement does). An after_commit callback isn't enough:
  # Rails runs it on only one of the objects that saved the same row, which may not be the one that cancelled the job.
  class ExpiryJobDeletion
    def initialize(job_id)
      @job_id = job_id
    end

    def committed!(**)
      Sidekiq::ScheduledSet.new.find_job(@job_id)&.delete
    end

    def trigger_transactional_callbacks?
      true
    end

    def before_committed!(*); end

    def rolledback!(**); end
  end

  belongs_to :monster
  has_many :spooks, dependent: :delete_all
  has_many :spooked_npcs, class_name: 'Npc', through: :spooks
  has_many :monster_spawn_searches, dependent: :delete_all
  has_many :searching_users, through: :monster_spawn_searches, source: :user

  validates :level, presence: true, numericality: { greater_than: 0 }
  validates :status, presence: true, inclusion: [
    statuses[:active],
    statuses[:defeated],
    statuses[:expired],
  ]
  validate :must_have_defeated_at
  # Only when it changes, so other updates to rows from before this rule still work
  validate :must_not_be_active_without_hp, if: -> { will_save_change_to_hp? || will_save_change_to_status? }

  before_validation :randomize_real_world_location!, on: :create
  before_validation :set_region_and_coordinates!, on: :create
  before_validation :set_timezone!, on: :create
  before_validation :randomize_level_and_monster!, on: :create
  after_create { Inventory.create!(realm_location: self) } # TODO: Consider performance implications. Not every Monster spawn needs an inventory right away?

  after_create do |d|
    Rails.logger.debug {
      "📌 Spawned a new monster spawn ##{d.id}, level #{d.level}, #{d.status}. There are now #{MonsterSpawn.count} monster spawns, #{MonsterSpawn.active.count} active."
    }

    expire_nearby_monster_spawns! if boss?
    spook_nearby_shopkeepers!
  end
  after_destroy do |d|
    Rails.logger.debug "❌ Destroyed a monster spawn. There are now #{MonsterSpawn.count} monster spawns, #{MonsterSpawn.active.count} active."
  end

  # This function sets targets for how many active monster spawns there should be (in each region)
  # TODO: Consider raising the minimum slightly during night, to support undead spawn?
  # TODO: Consider moving to separate class MonsterSpawnSpawner
  def self.min_active_monster_spawns(region = '')
    return 10 if Rails.env.test?

    # Calculate preferred lowest number of monster spawns
    query = RealWorldLocation.for_monster_spawn
    query = query.where(region: region) if region.present?
    count = query.count
    target = count / 100

    # Event modifiers
    target *= 1.2 if Event.full_moon.active?

    [10, target.round].max
  end

  def boss?
    level >= 90
  end

  # NPCs that are near an active monster spawn may become "spooked"
  def spook_distance
    boss? ? 1100 : 225 # meters
  end

  def name
    attributes['name'] || monster.name
  end

  delegate :desc, to: :monster

  # Its damage and defense in a fight are always its monster's current ones, unlike its HP, which it got when it was created.
  # The opponent and the move's own attack make no difference; they do for a player (PlayerCombat).
  def damage_range_against(_opponent, **)
    monster.damage_range
  end

  def damage_protection
    DamageProtection.new(monster.immunities, monster.resistances)
  end

  def defense_against(_opponent)
    monster.defense
  end

  # The client's icon file name for the monster, /assets/icon/monster/<icon>.svg: its slug() of the monster's name.
  # (The monster spawn and monster JSON have no icon; the client derives it.) nil without a monster.
  def icon
    monster&.name&.gsub(/([a-z])([A-Z])/, '\1-\2')&.gsub(/[\s_]+/, '-')&.downcase
  end

  def search_defeated_monster_spawn(user)
    raise "Can't search active monster spawn" if active?

    # Generally we don't expect users to search Expired monster spawns, however this might happen on occasion,
    # if they interact with a monster spawn at the same moment that it expires, so we allow for that.

    loot_generator = LootGenerator.new
    loot_generator.set_monster_spawn self
    loot_generator.set_player user
    loot_generator.reduced_mode! # Will generate less loot in this mode, because the looting is not related to winning a battle
    loot_generator.generate_loot
  end

  def defeated_by
    return [] unless defeated?

    user_ids = Battle
               .battle_completed
               .where(opponent_id: id) # This monster spawn is the opponent
               .pluck(:winner_id).uniq
    User.where(id: user_ids)
  end

  def defeated!
    return if defeated? && defeated_at

    MonsterSpawn.transaction do
      cancel_expiration!
      self.status = MonsterSpawn.statuses[:defeated]
      self.defeated_at ||= Time.current # defeated_at should always be the FIRST time a monster spawn was defeated
      save!
      remove_spooks!
    end
  end

  # An active monster spawn at 0 HP is defeated (HpLedger, Battle#end!). An expired one is off the map already and stays
  # expired, unless a battle is won (defeated_by_win!). The caller holds this monster spawn's lock.
  def defeated_if_down!
    defeated! if active? && self[:hp].to_i.zero?
  end

  # For a won battle (Battle#end!). A monster spawn that expired during it comes back as a battle site (Alice, 2026-12-26), but
  # not one that was a site before. The caller holds this monster spawn's lock.
  def defeated_by_win!
    defeated_if_down!
    defeated! if expired? && defeated_at.nil?
  end

  CHANGED_BY_DEFEAT = %i[status defeated_at expiry_job_id expires_at].freeze

  # Settling can defeat a monster spawn, so the caller's object must not keep showing it as active. Its own unsaved changes
  # are kept.
  def sync_from_locked!(locked)
    super
    outdated = CHANGED_BY_DEFEAT.reject { |attribute| will_save_change_to_attribute?(attribute) }
    outdated.each { |attribute| self[attribute] = locked[attribute] }
    clear_attribute_changes(outdated)
  end

  def spook_nearby_shopkeepers!
    return unless active? # No one should be spooked by an inactive monster spawn

    # Shopkeeper scope excludes castles etc
    nearby_shopkeepers = Npc.shopkeepers.joins(:real_world_location).where(
      'ST_DWithin(real_world_locations.coordinates::geography, :coordinates, :distance)',
      coordinates: coordinates,
      distance: spook_distance,
    )

    nearby_shopkeepers.each do |npc|
      npc.monster_spawns << self
    end

    Rails.logger.debug { "😱 Spooked #{nearby_shopkeepers.size} shopkeepers" }
  end

  def schedule_expiration!
    raise 'Already scheduled' if expiry_job_id

    job_id = MonsterSpawnExpirationWorker.perform_in(MonsterSpawn::EXPIRATION_TIMER_LENGTH, id)
    update!(expiry_job_id: job_id, expires_at: MonsterSpawn::EXPIRATION_TIMER_LENGTH.from_now)
  end

  def cancel_expiration!
    return unless expiry_job_id || expires_at # A boss expires monster spawns without a job

    MonsterSpawn.transaction do
      # Redis can't be rolled back, so the job is only deleted once this has been committed
      self.class.connection.add_transaction_record(ExpiryJobDeletion.new(expiry_job_id)) if expiry_job_id
      update!(expiry_job_id: nil, expires_at: nil)
    end
  end

  # When a battle site leaves the map: MonsterSpawnExpirationScheduler plans that DEFEATED_DURATION after the defeat, and
  # MonsterSpawnExpirationWorker does it once the timer has run out. The scheduler can be 2 minutes later than this.
  def gone_at
    return unless defeated?

    expires_at || (defeated_at + DEFEATED_DURATION + EXPIRATION_TIMER_LENGTH)
  end

  # For the expiry job. False, and nothing happens, if this job isn't the planned one (any more). A defeat cancels it, but
  # can't delete a job that has already started. The status doesn't tell: a defeated monster spawn expires too, later.
  def self.expire_as_scheduled!(id, job_id)
    transaction do
      monster_spawn = lock.find(id) # Waits for a defeat that is being saved
      next false unless job_id.present? && monster_spawn.expiry_job_id == job_id

      monster_spawn.expired!
      true
    end
  end

  def expired!
    # Not planned if a boss drives it away. Without a date MonsterSpawnDestroyWorker would never delete it.
    update!(status: MonsterSpawn.statuses[:expired], expires_at: expires_at || Time.current)
    remove_spooks!
  end

  # Handle the search process for a given user. Locked, so requests at the same time can't search it twice or both get
  # what is in its inventory.
  def handle_search_by(user)
    with_lock do
      self.class.connection.clear_query_cache # What was read before waiting for the lock can be outdated
      raise StandardError, 'Monster spawn is active' if active?
      raise AlreadySearched, 'Monster spawn already searched by user' if MonsterSpawnSearch.exists?(user: user, monster_spawn: self)

      loot_container = search_defeated_monster_spawn(user)
      loot_container.grant_to(user, "User #{user.id} searched battlefield #{id}") unless loot_container.empty?
      MonsterSpawnSearch.create!(user: user, monster_spawn: self)

      loot_container
    end
  end

  private

  def must_have_defeated_at
    errors.add(:defeated_at, 'can\'t be blank') if defeated? && defeated_at.nil?
  end

  def must_not_be_active_without_hp
    errors.add(:status, "can't be active at 0 HP") if active? && self[:hp]&.zero?
  end

  def remove_spooks!
    return if active?

    destroyed = spooks.destroy_all
    Rails.logger.debug { "❌ Removed #{destroyed.count} spooks" }
  end

  def expire_nearby_monster_spawns!
    MonsterSpawn.joins(:real_world_location)
           .where(
             'ST_DWithin(real_world_locations.coordinates::geography, :coordinates, :radius)',
             coordinates: coordinates,
             radius: 500,
           )
           .where.not(id: id)
           .find_each(&:expired!)
  end

  def randomize_real_world_location!
    return if real_world_location_id.present?

    self.real_world_location = RealWorldLocation.available.for_monster_spawn.first
  end

  def randomize_level_and_monster!
    commit = lambda do |monster|
      self.monster = monster
      self.level = monster.level
      self.name = monster.name
      self.hp = self.max_hp = monster.hp
      self
    end

    if monster.present?
      return commit.call monster
    end

    # Event
    # NB: level parameter will be ignored if event block executes
    full_moon_event = Event.find_by(name: 'Full moon')
    if full_moon_event&.active? && rand(0..3).zero? # 1/4 chance to spawn a Werecreature
      werewolf = Monster.find_by(name: 'Werewolf')
      return commit.call werewolf
    end

    if level.present?
      monster_pool = Monster.pool_for_timezone(timezone).select { |o| o[:level] == level }
      raise "No monsters found for level #{level}" if monster_pool.empty?
    else
      monster_pool = Monster.weighted_pool_for_timezone(timezone)
      raise 'No monsters found' if monster_pool.empty?
    end

    commit.call Monster.find(monster_pool.sample[:id])
  end
end
