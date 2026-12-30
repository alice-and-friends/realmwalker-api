# frozen_string_literal: true

require 'test_helper'

# The public `hp` reader is guarded (HpSettlement). Internal code that reads HP on the settle path (the
# evaluator, the ledger, validations, defaults) must use the raw column, self[:hp] or entity[:hp], or it would
# trip the guard on the very subjects it is settling. This lists every public `.hp` read in app/ so a new one
# is a deliberate choice.
class HpReadsTest < ActiveSupport::TestCase
  ALLOWED = {
    'app/models/monster_spawn.rb' => 'monster.hp: a Monster, whose HP is a fixed number to give a new monster spawn',
    'app/services/battle_simulator.rb' => '@monster.hp: also a Monster',
  }.freeze

  test 'public hp reads in app/ are only the reviewed ones' do
    reads = Dir[Rails.root.join('app/**/*.rb')].each_with_object({}) do |path, found|
      File.readlines(path).each_with_index do |line, index|
        code = line.sub(/#.*/, '')
        next unless code.match?(/\.hp\b(?!\s*=[^=])/)

        relative = Pathname.new(path).relative_path_from(Rails.root).to_s
        (found[relative] ||= []) << "#{index + 1}: #{line.strip}"
      end
    end

    assert_empty reads.keys - ALLOWED.keys, "New public hp reads; use self[:hp] on the settle path, or settle first:\n" \
                                            "#{reads.except(*ALLOWED.keys).values.flatten.join("\n")}"
  end
end
