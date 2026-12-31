# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'
require 'support/fixed_rolls'

# rubocop:disable Rails/SkipsModelValidations
# rake battlesim: a whole fight with the real battle code that leaves nothing behind
class BattleSimulatorTest < ActiveSupport::TestCase
  setup do
    @user = generate_test_user(5)
    @user.update_columns(display_name: 'Picked')
    @snake = Monster.find_by!(level: 5)
    @snake.update_columns(abilities: []) # Whatever the sheet says: these fights are about basic attacks
  end

  def fighter(**changes)
    BattleSimulator::Fighter.from_user(@user).tap { |fighter| changes.each { |key, value| fighter[key] = value } }
  end

  def simulate(player: fighter, monster: @snake, seed: 1)
    BattleSimulator.new(player: player, monster: monster, rng: Random.new(seed)).play
  end

  # Everything in the database that isn't Rails' or PostGIS' own
  def database
    connection = ActiveRecord::Base.connection
    (connection.tables - %w[spatial_ref_sys schema_migrations ar_internal_metadata]).index_with do |table|
      rows = "COALESCE(string_agg(t::text, '|' ORDER BY t::text), '')"
      connection.select_value("SELECT md5(#{rows}) FROM #{connection.quote_table_name(table)} t")
    end
  end

  def assert_leaves_nothing
    before = database
    yield
    assert_equal before, database
    assert_empty Sidekiq::Job.jobs
  end

  def run_console(*answers)
    input = StringIO.new(answers.map { |answer| "#{answer}\n" }.join)
    output = StringIO.new
    BattleSimulator::Console.new(input: input, output: output, pause: 0, rng: Random.new(1)).run
    output.string
  end

  test 'a fight is played to its end, and nothing of it is left' do
    result = nil
    assert_leaves_nothing { result = simulate }
    assert_includes %i[player opponent], result.winner
    assert_equal 'Attack', result.move
    assert_equal (1..result.turns.size).to_a, result.turns.map(&:number)
    last = result.turns.last
    assert_equal 0, result.winner == :player ? last.opponent_hp : last.player_hp
    assert_operator last.player_hp, :<=, result.player[:max_hp], 'without the HP of a level that the win gave'
    assert_equal ['Picked', 5, 200], result.player.values_at(:name, :level, :max_hp)
    assert_equal [@snake.name, 5, @snake.hp], result.opponent.values_at(:name, :level, :max_hp)
  end

  test 'nothing is left either when the player dies, or the monster is a boss next to other monster spawns' do
    boss = Monster.where('level >= 90').first!
    assert_leaves_nothing do
      result = simulate(monster: boss)
      assert_equal [:opponent, 0], [result.winner, result.turns.last.player_hp]
      assert_equal 'You are dead.', result.turns.last.lines.last.text
    end
  end

  test 'nothing is left when it fails halfway' do
    assert_leaves_nothing do
      BattleRoundResolver.stub(:new, ->(*) { raise Interrupt }) { assert_raises(Interrupt) { simulate } }
    end
  end

  test 'the copy has the gear, level and ability scores of the player' do
    @user.improve_ability!('STR')
    result = simulate
    attack = ActionTypes.find('basic_attack')
    monster_spawn = MonsterSpawn.new(monster: @snake)
    assert_equal attack.damage_range(actor: @user, target: monster_spawn), result.player[:damage]
    assert_equal @user.defense_against(monster_spawn), result.player[:defense]
  end

  test 'someone without gear uses the Unarmed Strike' do
    result = simulate(player: fighter(items: []))
    assert_equal ['Unarmed Strike', 0], [result.move, result.player[:defense]]
    assert_not_nil result.winner
  end

  test 'the same seed gives the same fight' do
    assert_equal simulate(seed: 3).turns, simulate(seed: 3).turns
  end

  # --- Which move made each line

  def first_turn(*rolls, player: fighter(name: 'Alice'))
    BattleSimulator.new(player: player, monster: @snake, rng: FixedRolls.new(*rolls), max_turns: 1).play.turns.first
  end

  test 'says which move each side used, with the weapon and ability behind it' do
    @snake.update_columns(name: 'Snake')
    lines = first_turn('hit', 'miss').lines
    assert_equal ['Alice used Attack (Shortsword, strength)', 'The Snake used Attack'], lines.map(&:move)
    assert_match(/\AThe snake loses \d+ hitpoints due to your attack\.\z/, lines.first.text)
    assert_equal "The snake's attack missed.", lines.last.text
  end

  test 'names the ability of the weapon, and the bare fists without one' do
    bow = Item.where(type: Item::WEAPON_TYPES, weapon_ability: 'DEX').first!
    { [bow] => "Alice used Attack (#{bow.name}, dexterity)",
      [] => 'Alice used Unarmed Strike (bare fists, strength)', }.each do |items, move|
      assert_equal move, first_turn('miss', 'miss', player: fighter(name: 'Alice', items: items)).lines.first.move
    end
  end

  test 'takes the move from what was played, without a weapon if its damage is fixed, and none for a condition' do
    @snake.update_columns(name: 'Snake', hp: 100, defense: 0)
    played = ->(actor) { ActionTypes.find(actor.is_a?(User) ? 'test_venom' : 'basic_attack') }
    lines = ActionTypes.stub(:basic_attack_of, played) { first_turn('hit', 'miss').lines }
    assert_equal ['Alice used Test Venom', 'The Snake used Attack', nil], lines.map(&:move)
    assert_match(/\AThe snake loses \d+ hitpoints due to your poison\./, lines.last.text)
  end

  test 'says when defense absorbed a hit, and not when it is a normal miss' do
    @snake.update_columns(name: 'Snake', defense: 10_000)
    assert_equal "Your attack missed. (the Snake's defense of 10000 absorbed it)", first_turn('hit', 'miss').lines.first.text
    assert_equal 'Your attack missed.', first_turn('miss', 'miss').lines.first.text

    @snake.update_columns(defense: 0, min_damage: 1, max_damage: 1)
    defense = fighter.items.sum(&:defense)
    assert_operator defense, :>=, 1
    assert_equal "The snake's attack missed. (Alice's defense of #{defense} absorbed it)", first_turn('miss', 'hit').lines.last.text
  end

  test 'a fight that nobody can win stops' do
    @snake.update_columns(defense: 10_000, min_damage: 1, max_damage: 1)
    result = BattleSimulator.new(player: fighter, monster: @snake, max_turns: 4).play
    assert_equal [nil, 4], [result.winner, result.turns.size]
  end

  test 'not in production' do
    Rails.env.stub(:production?, true) do
      assert_raises(RuntimeError) { simulate }
      assert_match(/not available in production/, run_console)
    end
  end

  # --- The questions

  test 'pick a player and a monster, and watch the fight' do
    output = nil
    number = User.order(updated_at: :desc).pluck(:id).index(@user.id) + 1
    assert_leaves_nothing { output = run_console(number, @snake.name, 'n') }
    assert_match(/✅ Picked, level 5, with .*Shortsword/, output)
    assert_match(/⚔️  Picked vs #{@snake.name}/, output)
    assert_match(%r{Turn 1\n➡️  Picked used Attack \(Shortsword, strength\)\n   The snake loses .+\n(.+\n)*   Picked ❤️  \d+/200}, output)
    assert_match(/🏆 .* wins in \d+ turns?/, output)
    assert_match(/Until next time/, output)
  end

  test 'a made-up player, with every default' do
    output = run_console('', '', '', '', '', 'n')
    assert_match(/Test Player, level 1, with Shortsword/, output)
    assert_match(/🏆/, output)
  end

  test 'a made-up player without a weapon, and the ability scores within what the level gives' do
    output = run_console(0, 10, 'none', 9, 10, 9, @snake.name, 'n')
    assert_match(/STR \(8-10\) \[10\]/, output)
    assert_match(/DEX \(8-9\) \[8\].*Please type a number from 8 to 9/, output)
    assert_match(/uses Unarmed Strike every turn/, output)
  end

  test 'wrong input is asked again, and quitting works everywhere' do
    output = run_console(999, 'x', 0, 101, -1, 1, 'nosuchweapon%', 'none', "it's; nothing_", 'q')
    assert_equal 2, output.scan('Please type a number from 0').size
    assert_equal 2, output.scan('Please type a number from 1 to 100').size
    assert_match(/No weapon found.*No monster found.*Until next time/m, output)
    assert_match(/Until next time/, run_console) # Ctrl-D
  end
end
# rubocop:enable Rails/SkipsModelValidations
