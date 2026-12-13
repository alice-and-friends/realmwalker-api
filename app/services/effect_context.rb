# frozen_string_literal: true

# Runtime state for one run of effects: who plays which role, the hit roll (actions only), the condition's
# stacks (conditions only), and the results so far. Effects report results here; nothing is written until
# apply!. Results are plain JSON-able hashes, the same shape for actions and condition ticks.
class EffectContext
  attr_reader :trigger, :roll, :stacks, :inventory_item, :now, :results, :ledger

  def initialize(roles:, trigger:, now: Time.current, roll: nil, hostile: false, stacks: 1, inventory_item: nil, ledger: HpLedger.new)
    @roles = roles.stringify_keys
    @trigger = trigger
    @now = now
    @roll = roll
    @hostile = hostile
    @stacks = stacks
    @inventory_item = inventory_item
    @ledger = ledger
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

  def hp_of(entity)
    ledger.hp_of(entity)
  end

  # ----- called by effects -----

  def change_hp(effect, recipient, intended, extra = {})
    record(effect, recipient, ledger.change(recipient, intended).merge(extra))
  end

  def consume_item(effect, inventory_item)
    @items_to_consume << inventory_item
    record(effect, effect.recipient, 'inventory_item_id' => inventory_item.id, 'item_name' => inventory_item.item&.name)
  end

  def queue_condition(effect, recipient, operation, key, stacks: 1)
    @condition_operations << { recipient: recipient, operation: operation, key: key, stacks: stacks }
    record(effect, recipient, 'condition' => key, 'operation' => operation.to_s, 'stacks' => stacks)
  end

  def skip(effect, reason)
    record(effect, effect.recipient, 'skipped' => reason)
  end

  # ----- writing -----

  # Writes HP, item use and condition changes. Callers wrap this in a transaction.
  # source_action: the saved Action, recorded on conditions it applies.
  def apply!(source_action: nil)
    ledger.apply!
    @items_to_consume.each do |inventory_item|
      transaction = InventoryTransaction.new(description: "Consumed by effect (#{inventory_item.item&.name})")
      transaction.order_destroy_item(inventory_item)
      transaction.save_and_apply!
    end
    @condition_operations.each do |op|
      if op[:operation] == :apply
        op[:recipient].apply_condition!(op[:key], source: entity('self'), source_action: source_action, stacks: op[:stacks], now: now)
      else
        op[:recipient].remove_condition!(op[:key], now: now)
      end
    end
  end

  private

  def record(effect, recipient, attributes)
    @results << {
      'effect' => effect.type_key,
      'role' => effect.role,
      'recipient_type' => recipient&.class&.name,
      'recipient_id' => recipient&.id,
    }.merge(attributes)
  end
end
