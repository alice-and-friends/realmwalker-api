# frozen_string_literal: true

require 'test_helper'

class MonsterSpawnSearchTest < ActiveSupport::TestCase
  setup do
    @user = generate_test_user
    @monster_spawn = MonsterSpawn.create!(level: 1)
    @monster_spawn.defeated!
  end

  test 'destroying a user also destroys associated monster spawn searches' do
    MonsterSpawnSearch.create!(user: @user, monster_spawn: @monster_spawn)

    assert_difference 'MonsterSpawnSearch.count', -1 do
      @user.destroy
    end
  end

  test 'destroying a monster spawn also destroys associated monster spawn searches' do
    MonsterSpawnSearch.create!(user: @user, monster_spawn: @monster_spawn)

    assert_difference 'MonsterSpawnSearch.count', -1 do
      @monster_spawn.destroy
    end
  end

  test 'should not allow duplicate monster spawn searches for the same user' do
    MonsterSpawnSearch.create!(user: @user, monster_spawn: @monster_spawn)

    duplicate_search = MonsterSpawnSearch.new(user: @user, monster_spawn: @monster_spawn)
    assert_not duplicate_search.valid?
  end
end
