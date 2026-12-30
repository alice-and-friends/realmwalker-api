# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_rolls'
require 'minitest/mock'

# Requests about one battle that arrive at the same time, on real database connections and with the query cache that
# every request has. Transactional tests share one connection between threads, so they are off here and the test
# removes its own rows.
class Api::V1::BattlesParallelTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers
  self.use_transactional_tests = false

  setup do
    @user = User.first # The API user in tests
    @gold_before = @user.inventory.gold
    equip_shortsword(@user)
    @items_before = @user.inventory_items.ids
    @user_before = @user.attributes.slice('hp', 'max_hp', 'hp_regen_settled_at', 'hp_regen_progress', 'xp', 'level')
    @monster_spawn = MonsterSpawn.create!(level: 1) # The XP of the strongest monsters is over the maximum a player can have
    @drops_before = @monster_spawn.monster.lootable_items.to_a
    [@user, @monster_spawn].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
    @battle = Battle.start!(@user, @monster_spawn)
  end

  teardown do
    Condition.where(subject: [@user, @monster_spawn]).delete_all
    @battle.reload.destroy!
    @monster_spawn.monster.lootable_items = @drops_before # Or later tests find other drops than in the sheets
    MonsterSpawn.find_by(id: @monster_spawn.id)&.destroy!
    @user.inventory.reload.update_columns(gold: @gold_before)
    @user.inventory_items.delete_all
    @user.reload.update_columns(@user_before.merge('conditions_paused_at' => nil))
  end

  def gained_items
    InventoryItem.where(inventory: @user.inventory).where.not(id: @items_before)
  end

  def strike(session, turn: 1)
    session.post "/api/v1/battles/#{@battle.id}/actions", params: { actionIntent: { actionTypeKey: 'basic_attack' }, turn: turn },
                                                          headers: generate_headers, as: :json
    session.response.parsed_body
  end

  def show(session)
    session.get "/api/v1/battles/#{@battle.id}", headers: generate_headers
    session.response.parsed_body
  end

  # Holds a row's lock until every request waits for a lock, so each has already read what it reads before that. Then
  # runs `change` and lets them go on. Returns the answers.
  def at_once(*requests, hold: @monster_spawn, change: nil)
    threads = nil
    hold.class.transaction do
      hold.class.lock.find(hold.id)
      threads = requests.map do |request|
        Thread.new { ActiveRecord::Base.connection_pool.with_connection { request.call(open_session) } }
      end
      wait_for_blocked(requests.size)
      change&.call
    end
    threads.map(&:value)
  end

  # Only in this database: pg_locks has those of every database on the server. A lock on a row says not which one it's
  # in, but its connection also has locks on tables. (Not pg_stat_activity: it doesn't change within a transaction.)
  def wait_for_blocked(count)
    100.times do
      waiting = ActiveRecord::Base.uncached do
        ActiveRecord::Base.connection.select_value(<<~SQL.squish)
          SELECT count(DISTINCT pid) FROM pg_locks WHERE NOT granted AND pid IN (
            SELECT pid FROM pg_locks WHERE database = (SELECT oid FROM pg_database WHERE datname = current_database())
          )
        SQL
      end
      return if waiting == count

      sleep 0.05
    end
    flunk "expected #{count} requests to wait for a lock"
  end

  def shown(answer)
    answer['battle'].slice('status', 'turn', 'endReason', 'winner', 'rewards', 'log').merge(
      'hp' => answer['battle'].values_at('player', 'opponent').pluck('hp'),
    )
  end

  # Every roll hits, in every thread
  def with_hits(&block)
    original = BattleRoundResolver.method(:new)
    BattleRoundResolver.stub(:new, ->(*args, **options) { original.call(*args, **options, rng: FixedRolls.new('hit', 'hit')) }, &block)
  end

  test 'an expiry job that starts while the monster spawn is being defeated leaves it defeated' do
    @monster_spawn.schedule_expiration!
    job_id = @monster_spawn.expiry_job_id
    job = ->(_session) { MonsterSpawnExpirationWorker.new.tap { |worker| worker.jid = job_id }.perform(@monster_spawn.id) }
    at_once(job, change: -> { MonsterSpawn.find(@monster_spawn.id).defeated! })
    assert_equal ['defeated', nil], MonsterSpawn.find(@monster_spawn.id).then { |monster_spawn| [monster_spawn.status, monster_spawn.expiry_job_id] }
  end

  test 'the same turn sent twice at once gets the same answer twice' do
    answers = with_hits { at_once(method(:strike), method(:strike)) }

    assert_equal 1, @battle.rounds.count
    assert_equal answers.first['events'], answers.second['events']
    assert_equal shown(answers.first), shown(answers.second)
    assert_equal([[95, 95], [95, 95]], answers.map { |answer| shown(answer)['hp'] })
  end

  test 'also when it ends the battle' do
    @monster_spawn.update_columns(hp: 1)
    @monster_spawn.monster.lootable_items = [Item.always.first!]
    answers = with_hits { at_once(method(:strike), method(:strike)) }

    full_hp = User.max_hp_for_level(@user.reload.level) # The win can give levels, and the HP that comes with them
    assert_equal([[full_hp, 0], [full_hp, 0]], answers.map { |answer| shown(answer)['hp'] })
    assert_equal shown(answers.first), shown(answers.second)
    assert_equal(%w[won won], answers.map { |answer| answer['battle']['endReason'] })
    assert_equal @monster_spawn.monster.xp, @user.reload.xp - @user_before['xp']
    loot = answers.first['battle']['rewards']['loot']
    assert_equal [loot['gold'], [Item.always.first!.id]], [@user.inventory.reload.gold - @gold_before, gained_items.pluck(:item_id)]
    assert_equal gained_items.pluck(:item_id), loot['items'].pluck('id')
  end

  test 'a battle site searched twice at once gives its finds once' do
    @battle.abandon!
    @monster_spawn.reload.defeated!
    lost = Item.find_by!(name: 'Amulet of Loss')
    InventoryItem.create!(item: lost, inventory: @monster_spawn.inventory)
    @monster_spawn.monster.lootable_items = []
    search = lambda do |session|
      session.post "/api/v1/monster_spawns/#{@monster_spawn.id}/search", headers: generate_headers
      session.response.status
    end
    assert_equal [200, 403], at_once(search, search).sort
    assert_equal [lost.id], gained_items.pluck(:item_id)
  end

  test 'a turn that was overtaken by another request shows the state after it' do
    play_turn = -> { with_hits { @battle.take_turn!(action_type_key: 'basic_attack', turn: 1) } }
    answer = at_once(->(session) { strike(session, turn: 7) }, change: play_turn).first
    assert_equal 'stale_turn', answer['error']
    assert_equal [2, [95, 95]], shown(answer).values_at('turn', 'hp')
  end

  # The poison makes the monster spawn's settling wait for the round, after the player and the battle were read
  test 'showing the battle while a round is played shows it before or after the round, not half' do
    @monster_spawn.apply_condition!('poison', source: @user)
    play_turn = -> { with_hits { @battle.take_turn!(action_type_key: 'basic_attack', turn: 1) } }
    answer = at_once(method(:show), change: play_turn).first
    assert_equal [2, [95, 95]], shown(answer).values_at('turn', 'hp')
    assert_equal 1, answer['battle']['log'].size
  end

  test 'a monster spawn that is deleted while its battle is shown is left out' do
    answer = at_once(method(:show), change: -> { MonsterSpawn.find(@monster_spawn.id).destroy! }).first
    assert_equal ['abandoned', nil], answer['battle'].values_at('status', 'opponent')
  end

  # Here because it needs a real transaction to roll back
  test 'leaving a battle tries again after a deadlock' do
    calls = 0
    original = BattleRoundResolver.method(:new)
    deadlock_first = ->(*args, **options) { (calls += 1) == 1 ? raise(ActiveRecord::Deadlocked, 'deadlock') : original.call(*args, **options) }
    battle = Battle.find_by!(opponent_id: @monster_spawn.id)
    BattleRoundResolver.stub(:new, deadlock_first) { assert_equal 'fled', BattleEscape.flee!(battle).end_reason }
    assert_equal 2, calls

    always = ->(*, **) { raise ActiveRecord::Deadlocked, 'deadlock' }
    battle = Battle.start!(User.find(battle.player_id), MonsterSpawn.find(@monster_spawn.id))
    BattleRoundResolver.stub(:new, always) { assert_raises(ActiveRecord::Deadlocked) { BattleEscape.flee!(battle) } }
    assert battle.reload.battle_ongoing?
    battle.destroy!
  end
end
