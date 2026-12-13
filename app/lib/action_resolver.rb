# frozen_string_literal: true

class ActionResolverError < StandardError; end

# Resolves and applies one action. See docs/effects.md.
#
#   resolver = ActionResolver.new(actor: me, action_type: 'venom_strike', target: dragon)
#   resolver.resolve!   # validates, rolls once, runs the effects in order; writes nothing
#   resolver.apply!     # writes HP, items and conditions, and saves the Action, in one transaction
#
# One hit roll per action (miss / hit / crit), and only if some effect needs a hit. Effects on the target of a
# hostile action need a hit by default; effects on yourself always happen. Crits double direct damage only.
class ActionResolver
  attr_reader :action_type, :actor, :target, :action, :ctx, :outcome

  # roll: force 'miss', 'hit' or 'crit' (tests, simulations). rng_seed: makes the roll reproducible.
  def initialize(actor:, action_type:, target: nil, inventory_item: nil, battle: nil, roll: nil, rng_seed: nil, now: Time.current)
    @actor = actor
    @action_type = action_type.is_a?(ActionTypes::Definition) ? action_type : ActionTypes.find(action_type)
    @target = target || (%w[self self_or_ally].include?(@action_type.targets) ? actor : nil)
    @inventory_item = inventory_item
    @battle = battle
    @forced_roll = roll&.to_s
    @rng_seed = rng_seed || Random.new_seed % (2**31)
    @now = now
  end

  def resolve!
    validate!

    @ctx = EffectContext.new(
      roles: { 'self' => @actor, 'target' => @target },
      trigger: 'on_use',
      now: @now,
      roll: @action_type.rolls? ? (@forced_roll || roll_for_hit) : nil,
      hostile: @action_type.hostile?,
      inventory_item: @inventory_item,
    )
    Effects.run(@action_type.effects, @ctx)

    @outcome = {
      'action_type' => @action_type.key,
      'roll' => @ctx.roll,
      'rng_seed' => @rng_seed,
      'effects' => @ctx.results,
    }
    @action = Action.new(
      actor: @actor,
      target: @target,
      battle: @battle,
      action_type_key: @action_type.key,
      input_data: { 'inventory_item_id' => @inventory_item&.id },
      result_data: @outcome,
      executed_at: @now,
    )
    @outcome
  end

  def apply!
    raise ActionResolverError, 'Call resolve! before apply!' if @ctx.nil?

    ActiveRecord::Base.transaction do
      @action.save! # First, so conditions it applies can point back to it
      @ctx.apply!(source_action: @action)
    end
    @action
  end

  def execute!
    resolve!
    apply!
  end

  private

  def roll_for_hit
    chances = @action_type.hit_chances
    r = Random.new(@rng_seed).rand
    return 'miss' if r < chances['miss']
    return 'crit' if r >= 1 - chances['crit']

    'hit'
  end

  def validate!
    raise ActionResolverError, "Invalid roll #{@forced_roll.inspect}" if @forced_roll && !Effects::ROLLS.include?(@forced_roll)
    raise ActionResolverError, 'You are down and cannot act.' if @actor.hp.to_i <= 0 && !@actor.hp.nil?
    raise ActionResolverError, 'A condition prevents you from acting.' if @actor.respond_to?(:can_act?) && !@actor.can_act?(now: @now)

    validate_target!
    validate_item!
    validate_battle_turn!
  end

  def validate_target!
    case @action_type.targets
    when 'enemy'
      raise ActionResolverError, 'This action needs a target.' if @target.nil?
      raise ActionResolverError, 'You cannot target yourself with this action.' if same_entity?(@target, @actor)
      raise ActionResolverError, 'Target has no hitpoints.' unless @target.respond_to?(:hp)
      raise ActionResolverError, 'Target not reachable.' if @battle.present? && !@battle.participant_ids.include?(@target.id)
    when 'self'
      raise ActionResolverError, 'This action can only target yourself.' unless same_entity?(@target, @actor)
    when 'self_or_ally'
      raise ActionResolverError, 'Allies are not supported yet.' unless same_entity?(@target, @actor)
    when 'none'
      raise ActionResolverError, 'This action takes no target.' if @target.present? && !same_entity?(@target, @actor)
    end
  end

  def validate_item!
    return unless @action_type.requires_item?
    raise ActionResolverError, "#{@action_type.name} needs a #{@action_type.item_name}." if @inventory_item.nil?
    raise ActionResolverError, 'Item is not in your inventory.' unless @inventory_item.inventory_id == @actor.inventory&.id
    return if @inventory_item.item&.name == @action_type.item_name

    raise ActionResolverError, "Wrong item: #{@action_type.name} needs a #{@action_type.item_name}."
  end

  def validate_battle_turn!
    return if @battle.blank?
    return if @battle.next_actor == @actor

    raise ActionResolverError, "Not your turn in battle ##{@battle.id}"
  end

  def same_entity?(a, b)
    a.present? && b.present? && a.class.base_class == b.class.base_class && a.id == b.id
  end
end
