# frozen_string_literal: true

require 'test_helper'
require 'support/fixed_combat_numbers'
require 'support/fixed_condition_numbers'
require 'support/fixed_rolls'

# A dungeon that expires while someone fights it becomes a battle site if they win (docs/battles.md).
# Pinned numbers (FixedConditionNumbers): poison 3 damage per stack, every 60 seconds. An unarmed strike does 5.
class ExpiredDuringBattleTest < ActionDispatch::IntegrationTest
  include FixedCombatNumbers
  include FixedConditionNumbers

  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @player = User.first # The API user in tests
    equip_shortsword(@player)
    @other_player = generate_test_user
    @dungeon = Dungeon.create!(level: 1)
    [@player, @other_player, @dungeon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
  end

  teardown { Timecop.return }

  def play(battle, key = 'basic_attack', *rolls)
    battle.take_turn!(action_type_key: key, turn: battle.next_turn, rng: FixedRolls.new(*rolls))
    battle.reload
  end

  def win(battle)
    @dungeon.update_columns(hp: 5)
    assert_equal 'won', play(battle, 'basic_attack', 'hit').end_reason
  end

  def run_expiry_job
    capture_io { DungeonExpirationWorker.new.tap { |job| job.jid = @dungeon.reload.expiry_job_id }.perform(@dungeon.id) }
    assert @dungeon.reload.expired?
  end

  def destroy_expired
    capture_io { DungeonDestroyWorker.new.perform }
  end

  # On an empty spot 100 metres from the dungeon
  def boss_appears
    boss_location = RealWorldLocation.available.for_dungeon.first!
    { @dungeon.real_world_location => 0, boss_location => 0.0009 }.each do |location, north|
      location.update_columns(coordinates: RealWorldLocation.point_factory.point(-30, 40 + north))
    end
    monster = Monster.first!.tap { |boss| boss.update_columns(level: 90) }
    assert Dungeon.create!(monster: monster, real_world_location: boss_location).boss?
    assert @dungeon.reload.expired?
  end

  def assert_site(since:)
    assert_equal ['defeated', since, nil, nil], @dungeon.reload.attributes.values_at('status', 'defeated_at', 'expires_at', 'expiry_job_id')
  end

  def assert_becomes_a_site_for_two_days(battle)
    assert_difference(-> { @player.reload.xp }, @dungeon.monster.xp) { win(battle) }
    won_at = Time.current
    assert_site(since: won_at)

    get "/api/v1/dungeons/#{@dungeon.id}", headers: generate_headers
    assert_response :ok
    assert_equal ['defeated', true, nil, [{ 'name' => @player.name }]],
                 response.parsed_body.values_at('status', 'searchable', 'expiresAt', 'defeatedBy')

    Timecop.freeze(won_at + 2.days - 1.minute)
    destroy_expired
    capture_io { DungeonExpirationScheduler.new.perform }
    assert_site(since: won_at)
    Timecop.freeze(won_at + 2.days + 1.minute)
    capture_io { DungeonExpirationScheduler.new.perform }
    run_expiry_job
    assert_equal won_at + 2.days + 11.minutes, @dungeon.expires_at
  end

  test 'planned before the battle' do
    @dungeon.schedule_expiration!
    battle = Battle.start!(@player, @dungeon)
    Timecop.freeze(@t0 + 10.minutes)
    run_expiry_job
    Timecop.freeze(@t0 + 12.minutes)
    assert_becomes_a_site_for_two_days(battle)
  end

  test 'planned during the battle' do
    battle = Battle.start!(@player, @dungeon)
    @dungeon.update_columns(created_at: 3.days.ago)
    capture_io { DungeonExpirationScheduler.new.perform }
    Timecop.freeze(@t0 + 10.minutes)
    run_expiry_job
    assert_becomes_a_site_for_two_days(battle)
  end

  test 'driven away by a boss' do
    battle = Battle.start!(@player, @dungeon)
    boss_appears
    assert_nil @dungeon.expiry_job_id
    Timecop.freeze(@t0 + 2.minutes)
    assert_becomes_a_site_for_two_days(battle)
  end

  test 'a site that a boss removed does not come back when another player wins' do
    battle = Battle.start!(@player, @dungeon)
    other_battle = Battle.start!(@other_player, @dungeon)
    win(battle)
    assert_site(since: @t0)
    boss_appears

    Timecop.freeze(@t0 + 2.minutes)
    assert_equal 'won', play(other_battle).end_reason
    assert_equal ['expired', @t0], [@dungeon.reload.status, @dungeon.defeated_at]
  end

  test 'two players still fighting it both win, and it is defeated once' do
    battles = [@player, @other_player].map { |player| Battle.start!(player, @dungeon) }
    @dungeon.expired!
    win(battles.first)
    Timecop.freeze(@t0 + 2.minutes)
    assert_equal 'won', play(battles.last).end_reason
    assert_site(since: @t0)
    assert_equal [@player, @other_player].sort_by(&:id), @dungeon.defeated_by.sort_by(&:id)
  end

  test 'it stays expired after losing, fleeing or a timeout' do
    lost, fled, timed_out = Array.new(3) do
      dungeon = Dungeon.create!(level: 1)
      player = generate_test_user
      [player, dungeon].each { |entity| entity.update_columns(hp: 100, max_hp: 100) }
      Battle.start!(player, dungeon).tap { dungeon.expired! }
    end
    lost.player.update_columns(hp: 5)
    assert_equal 'lost', play(lost, 'basic_attack', 'miss', 'hit').end_reason
    assert_equal 'fled', play(fled, 'flee').end_reason
    Timecop.freeze(@t0 + 61.minutes)
    assert_equal 'timed_out', BattleEscape.time_out!(timed_out).end_reason
    assert_equal [['expired', @t0]] * 3, ([lost, fled, timed_out].map { |battle| Dungeon.find(battle.opponent_id).values_at(:status, :expires_at) })
  end

  test 'poison that finishes it off outside a battle does not bring it back' do
    @dungeon.apply_condition!('poison', source: @player)
    @dungeon.expired!
    @dungeon.update_columns(hp: 3)
    Timecop.freeze(@t0 + 1.minute)
    assert_equal 0, @dungeon.reload.settle!.value
    assert_equal ['expired', nil], [@dungeon.reload.status, @dungeon.defeated_at]
  end

  test 'it is not deleted while someone fights it, and is once they leave' do
    battle = Battle.start!(@player, @dungeon)
    @dungeon.expired!
    unused = Dungeon.create!.tap(&:expired!)
    Timecop.freeze(@t0 + 25.hours)
    destroy_expired
    assert_equal [true, false], [@dungeon, unused].map { |dungeon| Dungeon.exists?(dungeon.id) }
    assert battle.reload.battle_ongoing?

    play(battle, 'flee')
    destroy_expired
    assert_not Dungeon.exists?(@dungeon.id)
  end
end
