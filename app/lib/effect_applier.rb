# frozen_string_literal: true

# The EffectApplier takes the result_data from a resolved action and applies its effects to the game state.
class EffectApplier
  def initialize(result)
    @result = result
  end

  def apply!
    apply_hp_deltas
    apply_condition_deltas
    apply_items_consumed
    apply_flee_flag
  end

  private

  def apply_hp_deltas
    @result[:hp_deltas].map! do |delta|
      target = delta[:target_type].constantize.find(delta[:target_id])
      applied = target.apply_hp_delta!(delta[:delta])
      target.save!
      delta.merge(applied)
    end
  end

  def apply_condition_deltas
    @result[:condition_deltas].each do |change|
      target = change[:target_type].constantize.find(change[:target_id])
      target.conditions ||= []
      case change[:operation]
      when 'add'
        target.conditions << change[:condition] unless target.conditions.include?(change[:condition])
      when 'remove'
        target.conditions.delete(change[:condition])
      end
      target.save!
    end
  end

  def apply_items_consumed
    @result[:items_consumed].each do |entry|
      actor = entry[:actor_type].constantize.find(entry[:actor_id])
      actor.inventory.delete(entry[:item_id])
      actor.save!
    end
  end

  def apply_flee_flag
    return unless @result[:fled]

    # Assuming a `flee!` method exists or similar logic is implemented
    actor = @result[:hp_deltas].first&.dig(:target_type)&.constantize&.find(@result[:hp_deltas].first[:target_id])
    actor.flee! if actor.respond_to?(:flee!)
  end
end
