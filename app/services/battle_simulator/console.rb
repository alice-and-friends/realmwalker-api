# frozen_string_literal: true

# The questions and the fight log of `rake battlesim`. All questions come first: the fight itself takes a moment in the
# database, and is only shown when that is over, so nothing is locked while someone reads or types.
class BattleSimulator::Console
  class Quit < StandardError; end

  LIST_SIZE = 20
  LONGEST_FIGHT_SHOWN_SLOWLY = 30 # turns
  STARTING_ARMOR = (User::STARTING_EQUIPMENT - ['Shortsword']).freeze

  BANNER = <<~TEXT
    ╔═══════════════════════════════════════════════════════════╗
    ║             ⚔️  Realmwalker Battle Simulator  ⚔️            ║
    ║                                                           ║
    ║   Real battle rules, temporary copies. Nothing is saved.  ║
    ║   Enter takes the [default]. q or Ctrl-C quits.           ║
    ╚═══════════════════════════════════════════════════════════╝
  TEXT

  # pause: seconds between turns
  def initialize(input: $stdin, output: $stdout, pause: 0.4, rng: Random.new)
    @input = input
    @output = output
    @pause = pause
    @rng = rng
  end

  def run
    return say('ABORT: the Battle Simulator is not available in production.') if Rails.env.production?

    say BANNER
    loop do
      fighter = choose_player
      monster = choose_monster
      show BattleSimulator.new(player: fighter, monster: monster, rng: @rng).play
      break unless ask("\nAnother fight? (y/n)", default: 'n').match?(/\Ay/i)
    end
    goodbye
  rescue Quit, Interrupt
    goodbye
  end

  private

  # --- Questions

  def choose_player
    users = User.order(updated_at: :desc).limit(LIST_SIZE).to_a
    say "\nSelect a player:"
    say ' 0. Someone made up'
    users.each.with_index(1) { |user, number| say "#{number.to_s.rjust(2)}. #{user.name} (level #{user.level})" }
    number = ask_number('Player', 0..users.size, default: 0)
    fighter = number.zero? ? make_up_player : BattleSimulator::Fighter.from_user(users[number - 1])
    say "✅ #{fighter.name}, level #{fighter.level}, with #{fighter.items.map(&:name).to_sentence.presence || 'no gear'}. Starts at full HP."
    fighter
  end

  def make_up_player
    level = ask_number('Level', 1..100, default: 1)
    weapon = choose_weapon
    armor = Item.where(name: STARTING_ARMOR).order(:name).to_a
    BattleSimulator::Fighter.new(
      name: 'Test Player', level: level, improvements: choose_improvements(level, weapon), items: [weapon, *armor].compact,
    )
  end

  def choose_weapon
    loop do
      answer = ask("Weapon: (part of) its name, or 'none'", default: 'Shortsword')
      return if answer.casecmp?('none')

      weapon = choose_from(search(Item.where(type: Item::WEAPON_TYPES), answer).order(:attack, :name), 'weapon') do |item|
        "#{item.name} (attack #{item.attack}, #{item.weapon_ability})"
      end
      return weapon if weapon
    end
  end

  # A player gets one improvement per 5 levels. By default they all go to what the weapon uses.
  def choose_improvements(level, weapon)
    left = level / 5
    favorite = weapon&.weapon_ability || 'STR'
    Effects::DamageEffect::WEAPON_ABILITIES.sort_by { |ability| ability == favorite ? 0 : 1 }.flat_map do |ability|
      most = [left, AbilityScores::MAX_IMPROVEMENTS_PER_TYPE].min
      next [] if most.zero?

      base = AbilityScores::ABILITY_SCORE_BASE
      score = ask_number(ability, base..(base + most), default: ability == favorite ? base + most : base)
      left -= score - base
      [ability] * (score - base)
    end
  end

  def choose_monster
    loop do
      answer = ask("\nMonster: (part of) its name, or its level", default: '1')
      monsters = answer.match?(/\A\d+\z/) ? Monster.where(level: answer.to_i.clamp(0, 1000)) : search(Monster, answer)
      monster = choose_from(monsters.order(:level, :name), 'monster') do |found|
        "#{found.name} (level #{found.level}, #{found.hp} HP, defense #{found.defense}, damage #{found.min_damage}-#{found.max_damage})"
      end
      next if monster.nil?

      say "🆚 #{monster.name}, level #{monster.level}"
      return monster
    end
  end

  def search(scope, text)
    exactly = scope.where('LOWER(name) = LOWER(?)', text)
    exactly.exists? ? exactly : scope.where('name ILIKE ?', "%#{scope.sanitize_sql_like(text)}%")
  end

  # nil: search again
  def choose_from(scope, kind)
    found = scope.limit(LIST_SIZE + 1).to_a
    say "❌ No #{kind} found." if found.empty?
    return found.first if found.size <= 1

    found.first(LIST_SIZE).each.with_index(1) { |record, number| say "#{number.to_s.rjust(2)}. #{yield(record)}" }
    say '    ... and more. Search for something longer to find those.' if found.size > LIST_SIZE
    number = ask_number('Which one? (0 to search again)', 0..[found.size, LIST_SIZE].min, default: 1)
    found[number - 1] unless number.zero?
  end

  def ask_number(question, range, default:)
    loop do
      answer = ask("#{question} (#{range.min}-#{range.max})", default: default.to_s)
      return answer.to_i if answer.match?(/\A\d{1,9}\z/) && range.cover?(answer.to_i)

      say "❌ Please type a number from #{range.min} to #{range.max}."
    end
  end

  def ask(question, default:)
    @output.print "#{question} [#{default}] > "
    answer = @input.gets
    raise Quit if answer.nil? # Ctrl-D

    # Broken input, e.g. half an emoji, can't be searched for
    answer = answer.scrub('').delete("\0").strip
    raise Quit if answer.casecmp?('q')

    answer.presence || default
  end

  # --- The fight

  def show(result)
    say "\n⚔️  #{result.player[:name]} vs #{result.opponent[:name]}"
    [result.player, result.opponent].each do |side|
      say "#{side[:name]} - Level #{side[:level]} - ❤️  #{side[:max_hp]} - 🛡  #{side[:defense]} - 🗡  #{side[:damage].minmax.uniq.join('-')}"
    end
    say "#{result.player[:name]} uses #{result.move} every turn. Damage is before the other's defense."
    result.turns.each { |turn| show_turn(turn, result) }
    show_summary(result)
  end

  def show_turn(turn, result)
    sleep @pause if @pause.positive? && turn.number <= LONGEST_FIGHT_SHOWN_SLOWLY
    say "\nTurn #{turn.number}"
    turn.lines.each { |line| say "➡️  #{[line.move, line.text].compact.join("\n   ")}" }
    say "   #{result.player[:name]} ❤️  #{turn.player_hp}/#{result.player[:max_hp]}   " \
        "#{result.opponent[:name]} ❤️  #{turn.opponent_hp}/#{result.opponent[:max_hp]}"
  end

  def show_summary(result)
    turns = "#{result.turns.size} #{'turn'.pluralize(result.turns.size)}"
    winner = { player: result.player, opponent: result.opponent }[result.winner]
    return say("\n🤷 Nobody won in #{turns}: they hardly get through each other's defense.") if winner.nil?

    hp_left = result.winner == :player ? result.turns.last.player_hp : result.turns.last.opponent_hp
    say "\n🏆 #{winner[:name]} wins in #{turns}, with #{hp_left} of #{winner[:max_hp]} HP left."
  end

  def goodbye
    say "\n👋 Thanks for using the Battle Simulator. Until next time!"
  end

  def say(text)
    @output.puts text
  end
end
