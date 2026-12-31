# frozen_string_literal: true

# Plays a whole fight with the real battle code (Battle#take_turn!) and leaves nothing behind. The player uses the
# first attack of their weapon every turn. `rake battlesim` is the interactive version (BattleSimulator::Console).
#
#   player = BattleSimulator::Fighter.from_user(user)
#   BattleSimulator.new(player: player, monster: Monster.find_by!(name: 'Snake')).play # => Result
#
# The fight is between copies, made in a transaction that is always rolled back: a new player with the same level,
# ability scores and equipped gear, and a new monster spawn in the middle of the Pacific. The real rows are only read.
#
# A rollback doesn't take back jobs (Redis), so nothing here may enqueue one. That is why the copies are inserted
# without callbacks: a new monster spawn would also drive away and spook what is near it.
class BattleSimulator
  MAX_TURNS = 500 # If neither side gets through the other's defense, it would never end

  # One line of the battle log. move: who used what for it, nil if it isn't about a move, such as a condition's damage
  Line = Struct.new(:move, :text, keyword_init: true)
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
      result = fight(create_player, create_monster_spawn)
      raise ActiveRecord::Rollback
    end
    result
  end

  private

  def fight(player, monster_spawn)
    move = player.action_types.find(&:hostile?) or raise "#{player.name} has nothing to attack with."
    result = Result.new(
      player: describe(player, monster_spawn, damage_of(move, player, monster_spawn)),
      opponent: describe(monster_spawn, player, monster_spawn.damage_range_against(player)), move: move.name, turns: [],
    )
    @player = player
    @monster_spawn = monster_spawn
    @weapon = player.weapon&.item # Before the fight: dying can cost it
    battle = Battle.start!(player, monster_spawn)
    while battle.battle_ongoing? && result.turns.size < @max_turns
      number = result.turns.size + 1
      round = battle.take_turn!(action_type_key: move.key, turn: number, rng: @rng)
      result.turns << describe_turn(round, battle)
      battle.reload
    end
    result.winner = { 'won' => :player, 'lost' => :opponent }[battle.end_reason]
    result
  end

  def damage_of(move, player, monster_spawn)
    fixed = move.effects.sum { |effect| effect['type'] == 'damage' && effect['on'] == 'target' ? effect['amount'].to_i : 0 }
    move.damage_range(actor: player, target: monster_spawn) || (fixed..fixed)
  end

  def describe(fighter, other, damage)
    {
      name: fighter.name,
      level: fighter.level,
      max_hp: fighter.max_hp,
      defense: fighter.defense_against(other),
      damage: damage,
    }
  end

  def describe_turn(round, battle)
    events = round.told_to(@player).map(&:deep_symbolize_keys)
    # When the monster is down, not after it: a win can give a level, and HP with it
    last = events.find { |event| event[:opponent][:hp].zero? } || events.last
    Turn.new(number: round.turn, lines: describe_lines(events, battle), player_hp: last[:player][:hp], opponent_hp: last[:opponent][:hp])
  end

  # A round starts with the line that names the player's move, which Line#move says in more detail. Then comes one event for
  # each action, in the same order: attacks always say something, if only that they missed.
  def describe_lines(events, battle)
    actions = battle.actions.where('id > ?', @last_action_id || 0).where.not(action_type_key: Action::DEATH).order(:id).to_a
    @last_action_id = actions.last.id if actions.any?
    events.drop(1).pluck(:text).zip(actions).map do |text, action|
      Line.new(move: action && describe_move(action), text: [text, action && describe_absorbed(action)].compact.join(' '))
    end
  end

  def describe_move(action)
    action_type = action.action_type
    return if action_type.battle_only?

    by_player = action.actor_id == @player.id
    behind_it = by_player ? weapon_and_ability(action_type) : []
    "#{name_of(action.actor_id)} used #{action_type.name}#{" (#{behind_it.join(', ')})" if behind_it.any?}"
  end

  # What the formula takes a player's damage from. Nothing for a move with fixed damage.
  def weapon_and_ability(action_type)
    formula = action_type.formula_effect
    return [] if formula.nil?
    return [('bare fists' if action_type.weapon == 'forbidden'), ability_name(formula['ability'])].compact if formula['attack']

    [@weapon&.name, ability_name(@weapon&.weapon_ability)].compact
  end

  def ability_name(key)
    User.abilities.key(key)
  end

  # The game's own log only says that it was a miss
  def describe_absorbed(action)
    absorbed = action.result_data&.fetch('effects', nil)&.find { |effect| effect['absorbed'] }
    "(#{name_of(absorbed['recipient_id'])}'s defense of #{absorbed['defense']} absorbed it)".sub('(The ', '(the ') if absorbed
  end

  def name_of(id)
    id == @player.id ? @player.name : "The #{@monster_spawn.name}"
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

  def create_monster_spawn
    latitude = rand(-50.0..-40.0)
    longitude = rand(-130.0..-110.0)
    place = {
      coordinates: RealWorldLocation.point_factory.point(longitude, latitude),
      region: RegionValidator::REALMWALKER_REGIONS.first,
      timezone: 'Etc/UTC',
    }
    # user_owned: other types are checked against every place in the region when the monster spawn is saved
    location_id = insert(RealWorldLocation, **place, type: 'user_owned', latitude: latitude, longitude: longitude)
    id = insert(
      MonsterSpawn,
      **place,
      type: MonsterSpawn.sti_name, real_world_location_id: location_id, monster_id: @monster.id, name: @monster.name,
      level: @monster.level, hp: @monster.hp, max_hp: @monster.hp, status: 'active',
    )
    MonsterSpawn.find(id)
  end

  # Without validations and callbacks, unlike create!
  def insert(model, **attributes)
    model.insert!(attributes, returning: :id, record_timestamps: true).first.fetch('id')
  end
end
