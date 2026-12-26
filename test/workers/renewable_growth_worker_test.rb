# frozen_string_literal: true

require 'test_helper'
require 'minitest/mock'

class RenewableGrowthWorkerTest < ActiveSupport::TestCase
  # Stands in for the jobs in Redis
  class FakeJob
    attr_reader :klass, :jid, :score

    def initialize(set, jid, klass: 'RenewableGrowthWorker', score: 100.0)
      @set = set
      @jid = jid
      @klass = klass
      @score = score
    end

    def delete
      @set.delete(self)
    end
  end

  setup { @set = [] }

  def add(jid, **values)
    @set << FakeJob.new(@set, jid, **values)
  end

  # meanwhile: what another process does between the check and the scheduling
  def with_jobs(meanwhile: -> {}, &block)
    perform_at = lambda do |_time|
      meanwhile.call
      add('new')
    end
    Sidekiq::ScheduledSet.stub(:new, -> { @set.dup }) do
      Renewable.stub(:find_each, ->(&_grow) {}) { RenewableGrowthWorker.stub(:perform_at, perform_at, &block) }
    end
  end

  test 'a run schedules the next one' do
    add('other', klass: 'LycanthropeExpirationWorker')
    with_jobs { RenewableGrowthWorker.new.perform }
    assert_equal %w[other new], @set.map(&:jid)
  end

  test 'a run schedules nothing when the next one is there, so a duplicate dies out' do
    add('next')
    with_jobs { RenewableGrowthWorker.new.perform }
    assert_equal %w[next], @set.map(&:jid)
  end

  test 'two at the same moment leave one, the same for both' do
    with_jobs(meanwhile: -> { add('another') }) { RenewableGrowthWorker.schedule_next }
    assert_equal %w[another], @set.map(&:jid)

    @set.clear
    with_jobs(meanwhile: -> { add('zzz') }) { RenewableGrowthWorker.schedule_next }
    assert_equal %w[new], @set.map(&:jid)
  end

  test 'the time of the next run' do
    Sidekiq::ScheduledSet.stub(:new, []) do
      travel_to Time.utc(2026, 12, 26, 19, 53, 20) do
        RenewableGrowthWorker.schedule_next
        assert_equal [Time.utc(2026, 12, 26, 20, 0).to_f], RenewableGrowthWorker.jobs.pluck('at')
      end
    end
  end
end
