# frozen_string_literal: true

class ActionResolutionContext
  attr_reader :actor, :target, :action_type, :inventory_item, :battle, :action, :dry_run, :verbose, :rng, :clock

  def initialize(actor:, action_type:, target:, inventory_item:, battle:, dry_run:, verbose:, rng: Random.new, clock: -> { Time.current })
    @actor          = actor
    @action_type    = action_type
    @target         = target
    @inventory_item = inventory_item
    @battle         = battle
    # @action         = action
    @dry_run        = dry_run
    @verbose        = verbose
    @rng            = rng
    @clock          = clock
    @logs                   = []
    @queued_effects         = [] # optional: for effects that spawn effects
    @effect_resolutions = []
  end

  # ----- emitters (effects call these, each effect can output a varying number of deltas, though usually one per effect) -----

  def emit_hp_delta(recipient, intended_delta)
    initial_hp      = recipient.hp.to_i
    max_cap         = recipient.max_hp
    min_cap         = 0

    uncapped_final  = initial_hp + intended_delta
    capped_final    = [[uncapped_final, min_cap].max, max_cap].min
    applied_delta   = capped_final - initial_hp

    overheal        = intended_delta > 0 ? (intended_delta - applied_delta) : 0
    overkill        = intended_delta < 0 ? (applied_delta - intended_delta) : 0

    @effect_resolutions << {
      type: 'hp_delta',
      target_type: recipient.class.name,
      target_id: recipient.id,
      requested_delta: intended_delta,
      applied_delta: applied_delta,
      initial_hp: initial_hp,
      final_hp: capped_final,
      max_hp: max_cap,
      min_hp: min_cap,
      overheal: overheal,
      overkill: overkill,
    }
  end

  def emit_condition_delta(recipient, condition, operation)
    @effect_resolutions << {
      type: 'condition_delta',
      target_type: recipient.class.name,
      target_id: recipient.id,
      condition: condition,
      operation: operation,
    }
  end

  def emit_inventory_transaction(transaction)
    @effect_resolutions << { type: 'inventory_transaction', transaction: transaction }
  end

  def log(msg)
    @logs << msg
    @effect_resolutions << { type: 'log', message: msg }
  end

  # Optional: to support chained effects (e.g., on-crit add bleed)
  def queue_effect(cfg)
    @queued_effects << cfg
  end

  def queued_effects
    @queued_effects.dup
  end

  # events preserves execution order across all effect outputs
  def outcome_hash
    {
      effect_resolutions: @effect_resolutions,
      logs: @logs,
    }
  end
end
