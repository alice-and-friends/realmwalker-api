# frozen_string_literal: true

class MonsterSpawnSearch < ApplicationRecord
  belongs_to :user
  belongs_to :monster_spawn
  alias_attribute :monster_spawn_id, :realm_location_id

  validates :user_id, uniqueness: { scope: :realm_location_id, message: 'has already searched this monster spawn' }
end

