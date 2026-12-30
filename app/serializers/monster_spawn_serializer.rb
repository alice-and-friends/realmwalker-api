# frozen_string_literal: true

class MonsterSpawnSerializer < RealmLocationSerializer
  attributes :hp, :defeated_by, :monster
  attribute :gone_at, if: :defeated?
  attribute :searchable, if: :user
  attribute :already_searched, if: :user

  def defeated?
    object.defeated?
  end

  def defeated_by
    ActiveModelSerializers::SerializableResource.new(object.defeated_by, each_serializer: SafeUserSerializer) if object.defeated?
  end

  def monster
    ActiveModelSerializers::SerializableResource.new(object.monster, each_serializer: MonsterSerializer)
  end

  def searchable
    object.defeated? && !already_searched
  end

  def already_searched
    user.searched_monster_spawn? object
  end

  def user
    instance_options[:user]
  end
end
