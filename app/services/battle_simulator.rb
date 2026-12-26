# frozen_string_literal: true

# Plays a whole fight with the real battle code (Battle#take_turn!) and leaves nothing behind. The player uses their
# basic attack every turn. `rake battlesim` is the interactive version (BattleSimulator::Console).
#
#   player = BattleSimulator::Fighter.from_user(user)
#   BattleSimulator.new(player: player, monster: Monster.find_by!(name: 'Snake')).play # => Result
#
# The fight is between copies, made in a transaction that is always rolled back: a new player with the same level,
# ability scores and equipped gear, and a new dungeon in the middle of the Pacific. The real rows are only read.
#
# A rollback doesn't take back jobs (Redis), so nothing here may enqueue one. That is why the copies are inserted
# without callbacks: a new dungeon would also drive away and spook what is near it.
class BattleSimulator
  MAX_TURNS = 500 # If neither side gets through the other's defense, it would never end

  Turn = Struct.new(:number, :lines, :player_hp, :opponent_hp, keyword_init: true)
  # player and opponent: { name:, level:, max_hp:, defense:, damage: (a range, before defense) } at the start. winner: nil if undecided
  Result = Struct.new(:player, :opponent, :move, :turns, :winner, keyword_init: true)

  # What a copy of a player needs. improvements: ability keys, such as %w[STR STR DEX]. items: the equipped Items
  Fighter = Struct.new(:name, :level, :improvements, :items, keyword_init: true) do
    def self.from_user(user)
      items = InventoryItem.where(inventory: Inventory.where(user: user), is_equipped: true).includes(:item).map(&:item)
      new(name: user.name, level: user.level, improvements: user.ability_score_improvements.dup, items: items)
    end
  end

  # rng: makes the hits and the damage reproducible
  def initialize(player:, monster:, rng: Random.new, max_turns: MAX_TURNS)
    @fighter = player
    @monster = monster
    @rng = rng
    @max_turns = max_turns
  end

  def play
    raise 'The battle simulator is not available in production.' if Rails.env.production?

    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      result = fight(create_player, create_dungeon)
      raise ActiveRecord::Rollback
    end
    result
  end

  private

  def fight(player, dungeon)
    move = ActionTypes.basic_attack_of(player)
    result = Result.new(player: describe(player, dungeon), opponent: describe(dungeon, player), move: move.name, turns: [])
    battle = Battle.start!(player, dungeon)
    while battle.battle_ongoing? && result.turns.size < @max_turns
      number = result.turns.size + 1
      round = battle.take_turn!(action_type_key: move.key, turn: number, rng: @rng)
      result.turns << describe_turn(round)
      battle.reload
    end
    result.winner = { 'won' => :player, 'lost' => :opponent }[battle.end_reason]
    result
  end

  def describe(fighter, other)
    {
      name: fighter.name,
      level: fighter.level,
      max_hp: fighter.max_hp,
      defense: fighter.defense_against(other),
      damage: ActionTypes.basic_attack_of(fighter).damage_range(actor: fighter, target: other),
    }
  end

  def describe_turn(round)
    events = round.events.map(&:deep_symbolize_keys)
    # When the monster is down, not after it: a win can give a level, and HP with it
    last = events.find { |event| event[:opponent][:hp].zero? } || events.last
    Turn.new(number: round.turn, lines: events.pluck(:text), player_hp: last[:player][:hp], opponent_hp: last[:opponent][:hp])
  end

  def create_player
    unique = SecureRandom.uuid
    max_hp = User.max_hp_for_level(@fighter.level)
    id = insert(
      User,
      email: "#{unique}@battlesim.invalid", auth0_user_id: "battlesim|#{unique}", display_name: @fighter.name,
      auth0_user_data: Auth0UserData.new(sub: "battlesim|#{unique}", given_name: 'Battle', family_name: 'Simulator'),
      level: @fighter.level, xp: User.total_xp_needed_for_level(@fighter.level), hp: max_hp, max_hp: max_hp,
      ability_score_improvements: @fighter.improvements,
    )
    player = User.find(id)
    inventory = Inventory.create!(user: player)
    # In two steps, because an item that gets a new inventory is unequipped
    @fighter.items.each { |item| InventoryItem.create!(inventory: inventory, item: item).update!(is_equipped: true) }
    player
  end

  def create_dungeon
    latitude = rand(-50.0..-40.0)
    longitude = rand(-130.0..-110.0)
    place = {
      coordinates: RealWorldLocation.point_factory.point(longitude, latitude),
      region: RegionValidator::REALMWALKER_REGIONS.first,
      timezone: 'Etc/UTC',
    }
    # user_owned: other types are checked against every place in the region when the dungeon is saved
    location_id = insert(RealWorldLocation, **place, type: 'user_owned', latitude: latitude, longitude: longitude)
    id = insert(
      Dungeon,
      **place,
      type: Dungeon.sti_name, real_world_location_id: location_id, monster_id: @monster.id, name: @monster.name,
      level: @monster.level, hp: @monster.hp, max_hp: @monster.hp, status: 'active',
    )
    Dungeon.find(id)
  end

  # Without validations and callbacks, unlike create!
  def insert(model, **attributes)
    model.insert!(attributes, returning: :id, record_timestamps: true).first.fetch('id')
  end
end
