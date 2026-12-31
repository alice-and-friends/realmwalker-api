# frozen_string_literal: true

# Resolves and applies one action. See docs/effects.md.
#
#   resolver = ActionResolver.new(actor: me, action_type: 'venom_strike', target: dragon)
#   resolver.resolve!   # preview: validates, rolls once, runs the effects in order; writes nothing
#   resolver.execute!   # the real thing, in one transaction (returns the saved Action):
#                       #  1. locks the actor and target rows in a fixed order (no deadlocks between two actions)
#                       #  2. settles their due condition ticks, so HP and conditions are current
#                       #  3. validates, then applies each effect as it resolves, in listed order
#                       #     (a condition applied by effect 1 is in place, with its on_apply, before effect 2 runs)
#
# A preview doesn't settle conditions, so it can differ from execute! if ticks are due, and it doesn't include
# the on_apply effects of conditions the action would apply.
#
# One hit roll per action (miss / hit / crit), and only if some effect needs a hit. Effects on the target of a
# hostile action need a hit by default; effects on yourself always happen. Crits double direct damage only.
#
# The seed decides everything random, in this order: the hit roll (drawn even if the roll is forced or not needed, so the
# rest doesn't depend on that), then the damage of each effect that has a range.
class ActionResolver
  attr_reader :action_type, :actor, :target, :action, :ctx, :outcome

  # roll: force 'miss', 'hit' or 'crit' (tests, simulations). rng_seed: makes the action reproducible.
  def initialize(actor:, action_type:, target: nil, inventory_item: nil, battle: nil, roll: nil, rng_seed: nil)
    @actor = actor
    @action_type = action_type.is_a?(ActionTypes::Definition) ? action_type : ActionTypes.find(action_type)
    @target = target || (%w[self self_or_ally].include?(@action_type.targets) ? actor : nil)
    @inventory_item = inventory_item
    @battle = battle
    @forced_roll = roll&.to_s
    @rng_seed = rng_seed || Random.new_seed % (2**31)
    @now = Time.current # One timestamp for the whole action
  end

  # Preview: writes nothing
  def resolve!
    run_effects(live: false)
    @action = build_action(@outcome)
    @outcome
  end

  def execute!
    ActiveRecord::Base.transaction do
      lock_participants!
      @battle&.reload # It may have ended before we got the locks (Battle#end! takes them too)
      participants = [@actor, @target].compact.uniq
      participants.each do |entity|
        ConditionEvaluator.new(entity, now: @now).evaluate_without_lock! if entity.respond_to?(:conditions)
      end
      # One participant's conditions can change the other's HP (a 'source' effect), so re-read both
      participants.each { |entity| HpLedger.refresh_hp!(entity) }

      validate!
      @action = build_action({})
      @action.save! # First, so conditions it applies can point back to it
      run_effects(live: true, source_action: @action)
      @action.update!(result_data: @outcome)
    end
    @action
  end

  private

  def run_effects(live:, source_action: nil)
    validate! unless live # execute! validates after locking and settling

    rng = Random.new(@rng_seed)
    drawn = draw_hit_roll(rng)
    roll = @forced_roll || drawn if @action_type.rolls?
    @ctx = EffectContext.new(
      roles: { 'self' => @actor, 'target' => @target },
      trigger: 'on_use',
      now: @now,
      roll: roll,
      rng: rng,
      hostile: @action_type.hostile?,
      inventory_item: @inventory_item,
      live: live,
      source_action: source_action,
      battle: @battle,
    )
    Effects.run(@action_type.effects, @ctx)
    @ctx.ledger.apply! if live

    @outcome = {
      'action_type' => @action_type.key,
      'roll' => roll, # As rolled. Defense can still make it a miss: then an effect says 'absorbed'
      'rng_seed' => @rng_seed,
      'effects' => @ctx.results,
    }
  end

  def build_action(result_data)
    Action.new(
      actor: @actor,
      target: @target,
      battle: @battle,
      action_type_key: @action_type.key,
      input_data: { 'inventory_item_id' => @inventory_item&.id },
      result_data: result_data,
      executed_at: @now,
    )
  end

  # Replaces @actor and @target with freshly loaded, locked copies. Their rows, and the rows of sources their
  # conditions can write to, are locked in one global order (ConditionLocks) so actions and evaluations can't
  # deadlock. Fresh copies are used because
  # lock! refuses dirty records (User sets defaults in after_initialize). Afterwards the caller's objects still
  # hold their old values; reload them to see the outcome.
  def lock_participants!
    same = same_entity?(@actor, @target)
    participants = same || @target.nil? ? [@actor] : [@actor, @target]
    locked = ConditionLocks.lock_in_transaction!(participants)
    @actor = locked.fetch(ConditionLocks.sort_key(participants.first))
    @target = same ? @actor : (@target && locked.fetch(ConditionLocks.sort_key(participants.last)))
  end

  def draw_hit_roll(rng)
    chances = @action_type.hit_chances
    r = rng.rand
    return 'miss' if r < chances['miss']
    return 'crit' if r >= 1 - chances['crit']

    'hit'
  end

  def validate!
    raise ActionResolverError, "Invalid roll #{@forced_roll.inspect}" if @forced_roll && !Effects::ROLLS.include?(@forced_roll)
    # Raw column: execute! settles the actor first, and a preview (resolve!) must not settle or trip the guard
    raise ActionResolverError, 'You are down and cannot act.' if !@actor[:hp].nil? && @actor[:hp].to_i <= 0
    # Read-only check: a preview must not write ticks. execute! settles conditions before validating.
    if @actor.respond_to?(:conditions_prevent_action?) && @actor.conditions_prevent_action?(@now, battle: @battle)
      raise ActionResolverError, 'A condition prevents you from acting.'
    end

    validate_target!
    validate_item!
    validate_possible!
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

  # A move that uses up an item needs to know which one, because the player can have several with that move
  def validate_item!
    return unless @action_type.requires_item?
    raise ActionResolverError, "#{@action_type.name} needs an item." if @inventory_item.nil?
    raise ActionResolverError, 'Item is not in your inventory.' unless @inventory_item.inventory_id == @actor.inventory&.id

    item = @inventory_item.item
    unless item.action_type_keys.include?(@action_type.key)
      raise ActionResolverError, "#{item.name} doesn't let you use #{@action_type.name}."
    end
    raise ActionResolverError, "#{item.name} only works while you wear it." if item.equipable? && !@inventory_item.is_equipped
  end

  # A monster spawn's move always comes from its monster's list (Monster#choose_move)
  def validate_possible!
    return unless @actor.is_a?(User)

    problem = @action_type.problem_for(@actor)
    raise ActionResolverError, problem if problem
  end

  # In battle, a player acts through Battle#take_turn!, which also plays the opponent's reply and the turn tick
  def validate_battle_turn!
    if @battle.blank?
      raise ActionResolverError, "#{@action_type.name} is only possible in battle." if @action_type.battle_only?
      raise ActionResolverError, 'You are in a battle.' if @actor.is_a?(User) && Battle.ongoing_for(@actor).exists?

      return
    end
    return if @battle.next_actor == @actor

    raise ActionResolverError, "Not your turn in battle ##{@battle.id}"
  end

  def same_entity?(a, b)
    a.present? && b.present? && a.class.base_class == b.class.base_class && a.id == b.id
  end
end
