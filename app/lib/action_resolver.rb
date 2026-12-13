# frozen_string_literal: true

class ActionResolverError < StandardError; end

# ActionResolver orchestrates:
# 1) high-level validation (turn order, target required),
# 2) effect instantiation from effect_schemas (using Effects::Factory),
# 3) runtime validation + resolution,
# 4) collecting a normalized outcome.
class ActionResolver
  def initialize(actor:, action_type:, target: nil, inventory_item: nil, battle: nil)
    @actor          = actor
    @action_type    = action_type
    @target         = target
    @inventory_item = inventory_item
    @battle         = battle

    # Unsaved action to be persisted after successful resolution
    @action = Action.new(
      actor: @actor,
      action_type: @action_type,
      target: @target,
      # inventory_item: @inventory_item, # TODO: How to save to database (for audit trail)? Should be future compatible so to allow multiple items
      battle: @battle,
    )
  end

  def self.mock
    new(actor: User.first, action_type: ActionType.find_by(key: 'health_potion'))
  end

  # Expose the in-memory Action instance to callers
  attr_reader :action

  # High-level, pre-resolution checks
  def pre_resolve_validation
    raise ActionResolverError, 'Action requires a target' if @action_type.requires_target? && @target.blank?

    # turn/flow checks (if any)
    raise ActionResolverError, "Not allowed to act in Battle##{@battle.id}" if @battle.present? && @battle.next_actor != @actor

    # NEW: access check
    # Ensure policy is loaded (depending on your autoload paths)
    require_dependency 'policies/action_access_policy'

    # decision = Policies::ActionAccessPolicy.check(
    #   actor: @actor,
    #   action_type: @action_type,
    #   target: @target,
    #   battle: @battle,
    #   inputs: @inputs,
    # )

    # unless decision.allowed
    #   msg = decision.reason.presence || "Actor does not have access to action type #{@action_type.key}"
    #   raise ActionResolverError, msg
    # end

    # raise ActionResolverError, 'Action not allowed' unless ActionHelper.actor(@actor).can_take_action?(@action)
    #
    # if @battle.present? && @battle.next_actor != @actor
    #   raise ActionResolverError, "Not allowed to act in Battle##{@battle.id}"
    # end
  end

  # Resolve returns the outcome hash and sets @action.result_data and @action.executed_at.
  # Does NOT persist or mutate models; call `action.save!` and `apply_outcome!` afterwards.
  def resolve!(dry_run: false, verbose: false, rng_seed: nil)
    pre_resolve_validation!

    rng = rng_seed ? Random.new(rng_seed) : Random.new

    # Single context that will be passed to each effect resolve. This the action's runtime state.
    ctx = ActionResolutionContext.new(
      actor: @actor,
      action_type: @action_type,
      target: @target,
      inventory_item: @inventory_item,
      battle: @battle,
      dry_run: dry_run,
      verbose: verbose,
      rng: rng,
    )

    # Instantiate effects according to the action type schema and resolve one at a time
    @action_type.effect_schemas.each do |schema|
      effect = Effects::Factory.build(schema, ctx: ctx)
      effect.validate!
      effect.resolve! # resolution: effects emit deltas/resolutions to the context (ctx)
    end

    outcome = ctx.outcome_hash
    @action.result_data = outcome
    @action.executed_at = Time.current

    outcome
  end

  # Apply the resolved outcome to domain models. Intended to be called AFTER action is persisted.
  # def apply_outcome!(outcome = @action.result_data)
  #   target_class = hp[:target_type].constantize
  #
  #   # HP changes
  #   Array(outcome[:hp_deltas]).each do |hp|
  #     rec = target_class.find(hp[:target_id])
  #     new_hp = rec.hp.to_i + hp[:delta].to_i
  #     new_hp = [[new_hp, 0].max, rec.max_hp].min if rec.respond_to?(:max_hp)
  #     rec.update!(hp: new_hp)
  #   end
  #
  #   # Conditions
  #   Array(outcome[:condition_deltas]).each do |cd|
  #     rec = target_class.find(cd[:target_id])
  #     case cd[:operation]
  #     when 'add'    then rec.conditions << cd[:condition]
  #     when 'remove' then rec.conditions.delete(cd[:condition])
  #     else
  #       raise
  #     end
  #     rec.save!
  #   end
  #
  #   # Items (stub — implement according to your inventory model)
  #   transaction = InventoryTransaction.new
  #   Array(outcome[:items_consumed]).each do |iid|
  #     transaction.order_destroy_item iid
  #   end
  #   transaction.save_and_apply!
  #
  #   true
  # end

  private

  def pre_resolve_validation!
    validate_action_shape!
    validate_actor_can_use_action_type!
    validate_battle_turn_order!
    validate_targeting_requirements!
    validate_item_accessibility!
  end

  def validate_action_shape!
    if @action_type.requires_target? && @target.blank?
      raise ActionResolverError, 'Target is required for this action.'
    end
    if @action_type.requires_item? && @inventory_item.blank?
      raise ActionResolverError, 'Inventory item is required for this action.'
    end
    return if @action.valid?

    raise ActionResolverError, "Action invalid: #{@action.errors.full_messages.join(', ')}"
  end

  def validate_actor_can_use_action_type!
    allowed = ActionHelper.actor(@actor).can_use_action_type?(@action_type, in_battle: @battle.present?)
    raise ActionResolverError, "Actor cannot use #{@action_type.name}" unless allowed
  end

  def validate_battle_turn_order!
    return if @battle.blank?
    return if @battle.next_actor == @actor

    raise ActionResolverError, "Not your turn in battle ##{@battle.id}"
  end

  def validate_targeting_requirements!
    return if @target.nil?
    return if @target.eql? @actor
    return if @battle.present? && @battle.participant_ids.include?(@target.id)

    raise ActionResolverError, 'Target not reachable.'
  end

  def validate_item_accessibility!
    # TODO: Consider moving this to ConsumeItemEffect. Accessibility could potentially differ based on the action type. (not implemented)
    return if @inventory_item.nil?
    return if @inventory_item.inventory_id == @actor.inventory.id

    raise ActionResolverError, 'Item is not in actor inventory.'
  end
end
