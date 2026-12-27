# frozen_string_literal: true

desc 'Battle simulator: pick a player and a monster, and watch the whole fight. Saves nothing'
task battlesim: :environment do
  BattleSimulator::Console.new.run
end
