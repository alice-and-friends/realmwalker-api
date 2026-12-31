# frozen_string_literal: true

# The moves that tests use instead of the game's, so that adding, changing or removing one in ActionTypes breaks no test.
# Every test has them: test_helper.rb puts them in ActionTypes after the seeds. A test about the game's own moves
# includes RealActionTypes.
#
# The sheets name the game's moves, so the monsters and weapons get moves of the tests too (put_in_content).
#
# The engine looks up the first two and the last two by key. They are copies, so their names, texts and numbers are the
# tests' own too. The others exist only here, one for each thing a move can do.
module TestActionTypes
  POTION_NAME = 'Test Potion' # An item with test_potion: give_test_potion in test_helper.rb
  MONSTER_KEYS = %w[basic_attack].freeze
  WEAPON_KEYS = %w[basic_attack test_venom test_sacrifice test_cleanse].freeze # So whoever has a weapon can use them

  def self.define(key, name, *description, effects:, **)
    ActionTypes::Definition.new(
      key: key, name: name, description: TypedText.new(*description),
      effects: effects.map { |effect| effect.deep_stringify_keys.freeze }.freeze, hit_chances: ActionTypes::DEFAULT_HIT_CHANCES, **,
    ).freeze
  end
  private_class_method :define

  ALL = [
    define('basic_attack', 'Attack', 'Deals damage', targets: 'enemy', weapon: 'required', effects: [
             { type: 'damage', on: 'target', amount: 'formula', damage_type: 'bludgeoning' },
           ],),
    define('unarmed_strike', 'Unarmed Strike', 'Deals damage', targets: 'enemy', weapon: 'forbidden', effects: [
             { type: 'damage', on: 'target', amount: 'formula', attack: 3, ability: 'STR', damage_type: 'bludgeoning' },
           ],),

    # A second attack with a weapon
    define('test_stab', 'Test Stab', 'Deals damage', targets: 'enemy', weapon: 'required', effects: [
             { type: 'damage', on: 'target', amount: 'formula', damage_type: 'piercing' },
           ],),

    # Fixed damage and a condition, both only on a hit
    define('test_venom', 'Test Venom', %w[4 piercing], ' damage and ', %w[poison poison], targets: 'enemy', effects: [
             { type: 'damage', on: 'target', amount: 4, damage_type: 'piercing' },
             { type: 'apply_condition', on: 'target', condition: 'poison' },
           ],),
    # Costs its user HP, also on a miss
    define('test_sacrifice', 'Test Sacrifice', 'Lose ', ['5 HP', 'necrotic'], ' to deal ', %w[12 necrotic], targets: 'enemy', effects: [
             { type: 'damage', on: 'self', amount: 5, damage_type: 'necrotic' },
             { type: 'damage', on: 'target', amount: 12, damage_type: 'necrotic' },
           ],),
    # Uses up an item, and has no hit roll
    define('test_potion', 'Test Potion', 'Heals ', ['25 HP', 'healing'], targets: 'self_or_ally', effects: [
             { type: 'consume_item' },
             { type: 'heal', on: 'target', amount: 25 },
           ],),
    # Only for its user, and has no hit roll
    define('test_cleanse', 'Test Cleanse', 'Removes ', %w[poison poison], targets: 'self', effects: [
             { type: 'remove_condition', condition: 'poison' },
           ],),
    # Only for monsters, with a condition that doesn't build up
    define('test_bite', 'Test Bite', 'Deals damage and ', %w[poison poison], targets: 'enemy', monster_only: true, effects: [
             { type: 'damage', on: 'target', amount: 'formula', damage_type: 'piercing' },
             { type: 'apply_condition', on: 'target', condition: 'poison', stacks: 1, max_stacks: 1 },
           ],),

    define('flee', 'Flee', 'Ends the battle', targets: 'none', battle_only: true, effects: []),
    define('skip', 'Continue', "You can't act this turn", targets: 'none', battle_only: true, effects: []),
  ].index_by(&:key).freeze

  REAL = ActionTypes::DEFINITIONS

  def self.put_in(definitions)
    ActionTypes.send(:remove_const, :DEFINITIONS)
    ActionTypes.const_set(:DEFINITIONS, definitions)
  end

  # rubocop:disable Rails/SkipsModelValidations
  # Once, after the seeds, and for good
  def self.put_in_content
    @seeded = [Monster, Item].index_with { |model| model.pluck(:id, :action_type_keys) }
    Monster.update_all(action_type_keys: MONSTER_KEYS)
    Item.update_all(action_type_keys: [])
    Item.where(type: Item::WEAPON_TYPES).update_all(action_type_keys: WEAPON_KEYS)
  end

  # What the sheets say, for a test in a transaction
  def self.restore_content
    @seeded.each do |model, rows|
      rows.group_by(&:last).each { |keys, same| model.where(id: same.map(&:first)).update_all(action_type_keys: keys) }
    end
  end
  # rubocop:enable Rails/SkipsModelValidations
end

# For tests about the game's own moves, or about its real sheets, which name them
module RealActionTypes
  def before_setup
    TestActionTypes.put_in(TestActionTypes::REAL)
    super
    TestActionTypes.restore_content
  end

  def after_teardown
    super
  ensure
    TestActionTypes.put_in(TestActionTypes::ALL)
  end
end
