# frozen_string_literal: true

# One side of a battle, a player or a monster spawn. Only for BattleSerializer, which passes the battle.
class BattleParticipantSerializer < ActiveModel::Serializer
  attributes :id, :name, :level, :hp, :max_hp, :conditions
  attribute :icon, if: :monster_spawn?

  # The columns as they are: BattlesController has settled both sides
  def hp
    object[:hp]
  end

  def max_hp
    object[:max_hp]
  end

  def conditions
    object.conditions_report_in(instance_options.fetch(:battle))
  end

  def monster_spawn?
    object.is_a?(MonsterSpawn)
  end
end
