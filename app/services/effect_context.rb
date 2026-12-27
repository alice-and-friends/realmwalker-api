# frozen_string_literal: true

# Runtime state for one run of effects: who plays which role, the hit roll (actions only), the condition's
# stacks (conditions only), and the results so far. Results are plain JSON-able hashes, the same shape for
# actions and condition ticks.
#
# Two modes:
# - preview (live: false, the default): effects only report results; nothing is written until apply!.
#   HP changes are tracked in the ledger, condition changes and item use are queued. A preview doesn't include
#   the on_apply effects of conditions it would apply.
# - live (ActionResolver#execute!, inside its transaction): condition changes and item use happen as each effect
#   resolves, so effects apply in the order listed. HP still goes through the ledger; the caller flushes it at
#   the end (ledger.apply!).
class EffectContext
  attr_reader :trigger, :roll, :rng, :stacks, :inventory_item, :now, :results, :ledger

  # source_action: the saved Action (live mode), recorded on conditions it applies
  # battle: the battle the action belongs to, if any; conditions it applies belong to that battle
  # rng: for damage in a range (actions only)
  # sides: both sides of the battle a condition ticks in (see #sides)
  def initialize(roles:, trigger:, now: Time.current, roll: nil, rng: nil, hostile: false, stacks: 1, inventory_item: nil,
                 ledger: HpLedger.new, live: false, source_action: nil, battle: nil, sides: nil)
    @roles = roles.stringify_keys
    @trigger = trigger
    @now = now
    @roll = roll
    @rng = rng
    @hostile = hostile
    @stacks = stacks
    @inventory_item = inventory_item
    @ledger = ledger
    @live = live
    @source_action = source_action
    @battle = battle
    @sides = sides
    @results = []
    @items_to_consume = []
    @condition_operations = []
  end

  def entity(role)
    @roles[role.to_s]
  end

  def rolled?
    !roll.nil?
  end

  def hostile?
    @hostile
  end

  def live?
    @live
  end

  def hp_of(entity)
    ledger.hp_of(entity)
  end

  # Who fights whom, for the rule in Effects.run. An action's own participants, or what a battle passes for a condition.
  def sides
    @sides || (trigger == 'on_use' ? @roles.values.compact.uniq : [])
  end

  def sides_down
    sides.select { |side| hp_of(side) <= 0 }
  end

  def battle?
    @battle.present? || @sides.present?
  end

  # ----- called by effects -----

  def change_hp(effect, recipient, intended, extra = {})
    record(effect, recipient, ledger.change(recipient, intended).merge(extra))
  end

  def consume_item(effect, inventory_item)
    if live?
      destroy_item!(inventory_item)
    else
      @items_to_consume << inventory_item
    end
    record(effect, effect.recipient, 'inventory_item_id' => inventory_item.id, 'item_name' => inventory_item.item&.name)
  end

  def queue_condition(effect, recipient, operation, key, stacks: 1, max_stacks: nil)
    op = { recipient: recipient, operation: operation, key: key, stacks: stacks, max_stacks: max_stacks }
    if live?
      # Write pending HP first, so the condition code (which locks and re-reads the row) sees it. Its on_apply or
      # on_expire effects may change HP of any role, so later effects re-read HP from the database.
      ledger.apply!
      run_condition_operation!(op, @source_action)
      ledger.reset!
      @roles.values.compact.uniq.each { |entity| HpLedger.refresh_hp!(entity) }
    else
      @condition_operations << op
    end
    record(effect, recipient, 'condition' => key, 'operation' => operation.to_s, 'stacks' => stacks)
  end

  # True if effects queued condition or item changes that only apply! (or live mode) would write
  def pending_writes_beyond_hp?
    @condition_operations.any? || @items_to_consume.any?
  end

  def skip(effect, reason, extra = {})
    record(effect, effect.recipient, { 'skipped' => reason }.merge(extra))
  end

  # The target's defense took all the damage: that is a miss (Alice, 2026-12-26), also for the effects after it
  def absorbed!(effect, extra)
    @roll = 'miss'
    skip(effect, 'miss', extra.merge('absorbed' => true))
  end

  # ----- writing -----

  # Preview mode: writes HP, then item use, then condition changes. Callers wrap this in a transaction.
  # Unlike live mode this groups writes by kind, so it is for tests and tools, not for executing actions.
  def apply!(source_action: @source_action)
    ledger.apply!
    @items_to_consume.each { |inventory_item| destroy_item!(inventory_item) }
    @condition_operations.each { |op| run_condition_operation!(op, source_action) }
  end

  private

  def destroy_item!(inventory_item)
    transaction = InventoryTransaction.new(description: "Consumed by effect (#{inventory_item.item&.name})")
    transaction.order_destroy_item(inventory_item)
    transaction.save_and_apply!
  end

  def run_condition_operation!(change, source_action)
    if change[:operation] == :apply
      change[:recipient].apply_condition_at!(
        now, change[:key], source: entity('self'), source_action: source_action,
                          stacks: change[:stacks], max_stacks: change[:max_stacks], battle: @battle
      )
    else
      change[:recipient].remove_condition_at!(now, change[:key])
    end
  end

  def record(effect, recipient, attributes)
    @results << {
      'effect' => effect.type_key,
      'role' => effect.role,
      'recipient_type' => recipient&.class&.name,
      'recipient_id' => recipient&.id,
    }.merge(attributes)
  end
end
