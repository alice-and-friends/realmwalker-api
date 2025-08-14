# frozen_string_literal: true

class ActionHandler
  def initialize(actor:, action_type_key:, target: nil)
    @actor            = actor
    @action_type      = ActionType.find_by!(key: action_type_key)
    @target           = find_target_or_self(target)
    @action = Action.new(
      actor:       @actor,
      target:      @target,
      action_type: @action_type,
    )
    @effects = @action_type.effect_data.map { |e| ActionEffect.new(**e.symbolize_keys) }
  end

  def effects
    @effects.map(&:to_h)
  end

  def resolve
    raise StandardError 'No effects to resolve' if @effects.empty?

    # @effects.each do |effect|
    #   effect.validate!
    #
    #   # So far so good!
    #   effect.resolve!
    #
    #   puts effect.to_h
    # end

    @action_type.effect_data.each do |effect_datum|
      # if actor alive
      resolve_effect(effect_datum)
      # else
      # skip_effect(effect_datum)
    end

    true
  end

  private

  def resolve_effect(effect_datum)
    puts effect_datum.inspect
    # recipient = resolve_recipient(effect_datum[:target])
    effect = ActionEffect.new(**effect_datum.symbolize_keys)
    effect.resolve_as_part_of(@action)
    puts @actor.inspect
  end

  def resolve_recipient(tag)
    case tag
    when 'actor' then @actor
    when 'target' then @target
    else raise "Unknown recipient tag: #{tag}"
    end
  end

  # merge_outcome! takes the per-effect outcome (what one effect produced) and folds it into the overall action outcome that the resolver is building up.
  def merge_outcome!(partial)
    # partial.each { |k, v| @outcome[k] += v if @outcome.key?(k) }
  end

  # Executes the full flow and returns the persisted Action
  # def perform!
  #
  #   # 1) Validate intent
  #   action.validate_intent!
  #
  #   # 2) Compute raw effects
  #   action.compute_raw_result!
  #
  #   # 3) Apply & persist in one transaction
  #   ActiveRecord::Base.transaction do
  #     applied = action.apply_outcomes!
  #     action.result_data = {
  #       raw:     action.instance_variable_get(:@raw_result).to_h,
  #       applied: applied
  #     }
  #     action.executed_at = Time.current
  #     action.save!
  #   end
  #
  #   action
  # rescue => e
  #   raise Error, e.message
  # end
  #
  # private

  def find_target_or_self(target_params)
    return @actor unless target_params

    target_params['type'].constantize.find(target_params['id'])
  end
end
