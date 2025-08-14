# frozen_string_literal: true

class ActionResolverError < StandardError; end

class ActionResolver
  # ActionResolver processes each Effect defined on an ActionType,
  # dispatching to the corresponding resolve_<type>_effect method.
  # def initialize(action)
  #   @action = action
  #   @action_type = action.action_type
  #   @actor       = action.actor
  #   @target      = action.target
  #   @input_data  = action.input_data
  # end

  def initialize(actor:, action_type_key:, target: nil, inventory_item: nil, battle: nil)
    @actor          = actor
    @action_type    = ActionType.find_by!(key: action_type_key)
    @target         = target
    @inventory_item = inventory_item
    @battle         = battle

    @action = Action.new(
      actor: @actor,
      action_type: @action_type,
      target: @target,
      battle: @battle,
    )

    # Wrap raw effect hashes into Effect objects for processing
    @effects = @action_type.effects.map { |effect_config| Effect.new(effect_config) }

    # @result = {
    #   effects: [],
    #   success: true,
    #   hp_deltas: [],
    #   condition_deltas: [],
    #   items_consumed: [],
    #   fled_battle: false,
    # }

  end

  def pre_resolve_validation
    raise ActionResolverError, 'Action requires a target' if @action_type.requires_target? && @target.blank?
    raise ActionResolverError, 'Initialized Action failed validation:' + @action.errors.inspect unless @action.valid?
    raise ActionResolverError, 'Action not allowed' unless ActionHelper.actor(@actor).can_take_action?(@action)

    if @battle.present?
      raise ActionResolverError, "Not allowed to act in Battle##{@battle.id}" unless @battle.next_actor == @actor
    end
  end

  def post_resolve_validation
    raise ActionResolverError, 'Mismatch in number of effects' unless @action_type.effects.length == @action_effects.length
  end

  EffectResolution = Struct.new(:name, :address, keyword_init: true) do
    def greeting
      "Hello #{name}!"
    end
  end

  def resolve(dry_run: false, verbose: false)
    pre_resolve_validation

    @working = true
    @dry_run = dry_run
    @verbose = verbose
    @action_effects = @action_type.effects # Copy the prescribed effects from the action type.




    # @action_type.effects provides a "recipe" for how the action should be performed, as a sequence of effects.
    @effects.each do |effect|
      effect_resolution = EffectResolution
      handler = "resolve_#{effect['type']}_effect"
      puts handler if @verbose
      if respond_to?(handler, true)
        send(handler, effect)
      else
        raise ActionResolverError, "Unhandled effect type: #{effect['type']}"
      end
    end

    post_resolve_validation
    @action_effects
  end

  private

  def resolve_recipient(tag)
    case tag
    when 'actor' then @actor
    when 'target' then @target
    else raise "Unknown recipient tag: #{tag}"
    end
  end

  def resolve_heal_effect(effect)
    raise 'A target is required' if effect['target'].blank?
    
    puts effect.inspect
    recipient = resolve_recipient(effect['target'])
    amount = rand(40..60) # stub formula
    recipient.hp += amount
    effect['amount'] = amount
    effect['resolved'] = true
  end

  def resolve_damage_effect(effect)
    recipient = resolve_recipient(effect['target'])
    amount = rand(10..20) # stub formula
    result[:hp_deltas] << {
      target_type: recipient.class.name,
      target_id: recipient.id,
      delta: -amount,
    }
  end

  # def resolve_life_drain_effect(effect)
  #   healing_recipient = resolve_recipient(effect['actor'])
  #   damage_recipient = resolve_recipient(effect['target'])
  #   amount = rand(10..20) # stub formula
  #   result[:hp_deltas] << {
  #     target_type: healing_recipient.class.name,
  #     target_id: healing_recipient.id,
  #     delta: amount,
  #   }
  #   result[:hp_deltas] << {
  #     target_type: damage_recipient.class.name,
  #     target_id: damage_recipient.id,
  #     delta: -amount,
  #   }
  # end
  #
  # def resolve_add_condition_effect(effect)
  #   recipient = resolve_recipient(effect['target'])
  #   result[:condition_deltas] << {
  #     target_type: recipient.class.name,
  #     target_id: recipient.id,
  #     condition: effect['condition'],
  #     operation: 'add',
  #   }
  # end
  #
  # def resolve_remove_condition_effect(effect)
  #   recipient = resolve_recipient(effect['target'])
  #   result[:condition_deltas] << {
  #     target_type: recipient.class.name,
  #     target_id: recipient.id,
  #     condition: effect['condition'],
  #     operation: 'remove',
  #   }
  # end

  def resolve_consume_item_effect(effect)
    required_item_id = effect['item_id']
    effect['skipped'] = true
  end

  # def resolve_flee_effect(effect)
  #   result[:fled] = true
  # end
end
