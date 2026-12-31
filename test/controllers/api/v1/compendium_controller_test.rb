# frozen_string_literal: true

require 'test_helper'

class Api::V1::CompendiumControllerTest < ActionDispatch::IntegrationTest
  test 'get list of monsters' do
    get '/api/v1/compendium/monsters', headers: generate_headers
    assert_equal 200, status
    assert_not response.parsed_body.empty?
  end

  test 'a monster has the numbers it fights with, its attacks and everything else a developer wants to know' do
    monster = Monster.first!
    monster.update!(hp: 50, defense: 1, min_damage: 4, max_damage: 12, action_type_keys: %w[basic_attack test_bite], immunities: %w[poison],
                    resistances: %w[fire cold], spawn_time: 'night', auto_spawn: false, drops_gold: true,)
    get '/api/v1/compendium/monsters', headers: generate_headers
    shown = response.parsed_body.find { |candidate| candidate['id'] == monster.id }
    assert_equal [50, 1, 4, 12], shown.values_at('hp', 'defense', 'minDamage', 'maxDamage')
    assert_equal [%w[poison], %w[fire cold]], shown.values_at('immunities', 'resistances')
    assert_equal ['night', false, true], shown.values_at('spawnTime', 'autoSpawn', 'dropsGold')
    assert_equal [%w[basic_attack Attack], ['test_bite', 'Test Bite']], (shown['attacks'].map { |attack| attack.values_at('key', 'name') })
    assert_equal({
                   'text' => 'Deals 4-12 damage and poison',
                   'parts' => [
                     { 'text' => 'Deals ' }, { 'text' => '4-12', 'damageType' => 'piercing' }, { 'text' => ' damage and ' },
                     { 'text' => 'poison', 'damageType' => 'poison' },
                   ],
                 }, shown['attacks'].last['description'],)
  end

  test 'get list of items' do
    get '/api/v1/compendium/items', headers: generate_headers
    assert_equal 200, status
    assert_not response.parsed_body.empty?
  end
end
