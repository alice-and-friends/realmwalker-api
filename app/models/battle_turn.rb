# frozen_string_literal: true

class BattleTurn < Action
  attribute :sequence, :integer

  def description
    "#{actor_id} used #{action_id} (#{hit_type})."
  end

  def actor
    return unless actor_type && actor_id

    actor_type.constantize.find_by(id: actor_id)
  end

  def to_h
    super.merge(sequence: sequence)
  end

  def resolve_polymorphic_entity(id)
    # Try User first
    User.find_by(id: id) || Dungeon.find_by(id: id)
  end
end

