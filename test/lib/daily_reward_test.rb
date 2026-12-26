# frozen_string_literal: true

require 'test_helper'

class DailyRewardTest < ActiveSupport::TestCase
  setup do

  end
  teardown do
    Timecop.return
  end

  test 'should claim reward successfully' do
    user = users(:jane_doe)
    reward = DailyReward.new(user)

    reward_time = Time.utc(2026, 1, 1, 20, 0, 1)
    Timecop.freeze(reward_time) do
      reward.claim!
      assert_equal 1, user.reward_streak
      assert_equal Time.zone.now, user.reward_claimed_at
    end

    # Claim again the next day
    reward_time += 1.day
    Timecop.freeze(reward_time) do
      reward.claim!
      assert_equal 2, user.reward_streak
      assert_equal Time.zone.now, user.reward_claimed_at
    end
  end

  # A new reward comes every day at 20:00 UTC
  test 'cannot claim reward twice in the same period' do
    user = users(:jane_doe)
    reward = DailyReward.new(user)
    reward_time = Time.utc(2026, 1, 1, 20, 0, 1)

    # First claim right after the reward becomes available
    Timecop.freeze(reward_time) do
      reward.claim!
    end

    # Attempt second claim just minutes after the first claim, and right before the next reward
    [reward_time + 10.minutes, Time.utc(2026, 1, 2, 19, 59, 59)].each do |time|
      Timecop.freeze(time) do
        assert reward.already_claimed?
        assert_raises(RuntimeError) { reward.claim! }
      end
    end
  end

  test 'a claim right before the next reward does not stop the next one' do
    user = users(:jane_doe)
    reward = DailyReward.new(user)

    Timecop.freeze(Time.utc(2026, 1, 1, 19, 55)) { reward.claim! }
    Timecop.freeze(Time.utc(2026, 1, 1, 20, 5)) do
      assert reward.claimable?
      reward.claim!
      assert_equal 2, user.reward_streak
    end
  end

  test 'should reset reward streak' do
    user = users(:jane_doe)
    reward = DailyReward.new(user)

    reward_time = Time.utc(2026, 1, 1, 20, 0, 1)
    Timecop.freeze(reward_time) do
      reward.claim!
      assert_equal 1, user.reward_streak
    end

    # Claim again two days later, streak is expected to reset
    reward_time += 2.days + 1.second
    Timecop.freeze(reward_time) do
      reward.claim!
      assert_equal 1, user.reward_streak
    end
  end
end
