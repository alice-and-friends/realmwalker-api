# frozen_string_literal: true

desc 'Realmwalker Battle Simulator - Warning: The simulator will write to database!'
task battlesim: :environment do
  # Silence verbose logging
  original_logger_level = ActiveRecord::Base.logger.level
  ActiveRecord::Base.logger.level = Logger::WARN

  if Rails.env.production?
    puts 'ABORT: Battle Simulator is not available in Production.'
  end

  puts <<~BANNER
    ╔═══════════════════════════════════════════════════════════╗
    ║                          WELCOME                          ║
    ║             ⚔️  Realmwalker Battle Simulator  ⚔️            ║
    ║                                                           ║
    ║  WARNING: This will write to your database (#{Rails.env.rjust(11)})  ║
    ╚═══════════════════════════════════════════════════════════╝
  BANNER

  battle_sim

  puts "\n👋 Thanks for using the Battle Simulator. Until next time!"

  # Restore log level
  ActiveRecord::Base.logger.level = original_logger_level
end

def battle_sim
  # 1. Select player
  users = User.limit(10)
  puts "\nSelect a Player:"
  users.each_with_index do |user, i|
    puts "#{i + 1}. #{user.name} (#{user.id})"
  end
  print '> '
  player_index = prompt.chomp.to_i - 1
  player = users[player_index]
  puts "✅ Player selected: #{player.name}"

  # 2. Select opponent
  opponents = User.limit(5) + Dungeon.limit(10)
  puts "\nSelect an Opponent:"
  opponents.each_with_index do |opponent, i|
    puts "#{i + 1}. #{opponent.name} (#{opponent.class.name})"
  end
  print '> '
  opponent_index = prompt.chomp.to_i - 1
  opponent = opponents[opponent_index]
  puts "🆚 Opponent selected: #{opponent.name} (#{opponent.class.name})"

  # 3. Create Battle
  @battle = Battle.create!(player: player, opponent: opponent)
  puts "\n⚔️  Begin Battle #{@battle.id}: #{player.name} vs #{opponent.name}"

  # 4. Describe battle setup
  puts "\nPlayer:"
  puts "#{@battle.player.name} - Level #{@battle.player.level} - ❤️  #{@battle.player.hp}/#{@battle.player.max_hp}"
  puts "Abilities: #{ActionHelper.actor(@battle.player).available_attack_actions.pluck(:label).join(', ')}"
  puts "\nOpponent:"
  puts "#{@battle.opponent.name} - Level #{@battle.opponent.level} - ❤️  #{@battle.opponent.hp}/#{@battle.opponent.max_hp}"
  puts "Abilities: #{ActionHelper.actor(@battle.opponent).available_attack_actions.pluck(:label).join(', ')}"

  # 5. Simulate battle
  turn
  turn

end

def turn
  # 1. Identify participants
  actor = @battle.next_actor
  target = @battle.next_actor_inverse
  puts "\n➡️  It's #{actor.name}'s turn!"

  # 2. Perform attack action
  selected_action = ActionHelper.actor(actor).available_attack_actions.sample
  puts "➡️  #{actor.name} used #{selected_action[:label]}..."
  action = @battle.handle_new_action!(Action.new(
                                        actor_id: actor.id,
                                        action_id: selected_action[:id],
                                        target_id: target.id,
                                      ))

  # 3. Report outcome(s) of action
  action.to_log_message.each { |line| puts "➡️  #{line}" }

  # 4. Report current state of participants
  puts "#{@battle.player.name} ❤️  #{@battle.player.hp}/#{@battle.player.max_hp}"
  puts "#{@battle.opponent.name} ❤️  #{@battle.opponent.hp}/#{@battle.opponent.max_hp}"
  puts "Battle #{@battle.status}"
end

def prompt(*args)
  print(*args)
  $stdin.gets
end
