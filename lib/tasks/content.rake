# frozen_string_literal: true

namespace :content do
  desc 'Shows what content:apply would change, without writing anything'
  task preview: :environment do
    report = GameContent::Import.new.preview
    puts report
    exit 1 if report.problems?
  end

  desc 'Makes the monsters, items and trade offers match the CSV files in lib/seeds'
  task apply: :environment do
    report = GameContent::Import.new.apply
    puts report
    exit 1 if report.problems?
  end

  desc 'Writes the words content may use, such as action types and shops, to config/contract.json for the content workbench'
  task contract: :environment do
    GameContent::Contract::PATH.write(GameContent::Contract.new.to_json)
    puts 'Wrote config/contract.json'
  end
end
