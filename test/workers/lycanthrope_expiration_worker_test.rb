# frozen_string_literal: true

require 'test_helper'

class LycanthropeExpirationWorkerTest < ActiveSupport::TestCase
  setup do
    @t0 = Time.zone.parse('2026-01-01 12:00:00')
    Timecop.freeze(@t0)
    @werewolf = Monster.find_by(name: 'Werewolf') || Monster.last.tap { |monster| monster.update_columns(name: 'Werewolf') }
    MonsterSpawn.where(monster: @werewolf).destroy_all
    # In the order in which they are found
    @first, @second, @third = Array.new(3) { MonsterSpawn.create!(monster: @werewolf) }.sort_by(&:id)
    @other = MonsterSpawn.create!(monster: Monster.where.not(id: @werewolf.id).first!)
  end

  teardown { Timecop.return }

  def run_job
    capture_io { LycanthropeExpirationWorker.new.perform }
  end

  def expiry_of(*monster_spawns)
    monster_spawns.map { |monster_spawn| monster_spawn.reload.expires_at }
  end

  test 'one that already has an expiry job keeps it, and the others are scheduled' do
    @first.schedule_expiration!
    job_id = @first.expiry_job_id
    @second.defeated!
    Timecop.freeze(@t0 + 5.minutes)
    run_job
    assert_equal [@t0 + 10.minutes, @t0 + 15.minutes, @t0 + 15.minutes, nil], expiry_of(@first, @second, @third, @other)
    assert_equal job_id, @first.expiry_job_id
    assert @second.expiry_job_id && @third.expiry_job_id
  end

  test 'one that has already expired is not kept any longer' do
    @first.expired!
    Timecop.freeze(@t0 + 5.minutes)
    run_job
    assert_equal [@t0, @t0 + 15.minutes, @t0 + 15.minutes], expiry_of(@first, @second, @third)
    assert_nil @first.expiry_job_id
  end

  test 'one that fails does not stop the others, and a retry only takes what is left' do
    @first.update_columns(level: 0) # Invalid
    error = assert_raises(RuntimeError) { run_job }
    assert_match(/\A1 werewolf monster spawns .*#{@first.id}/, error.message)
    assert_equal [nil, @t0 + 10.minutes, @t0 + 10.minutes], expiry_of(@first, @second, @third)

    @first.update_columns(level: 1)
    Timecop.freeze(@t0 + 1.minute)
    run_job
    assert_equal [@t0 + 11.minutes, @t0 + 10.minutes, @t0 + 10.minutes], expiry_of(@first, @second, @third)
  end
end
