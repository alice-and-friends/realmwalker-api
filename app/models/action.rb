# frozen_string_literal: true

# Every ACTION has an ACTOR and a TARGET, each referencing a player or dungeon object.
# They are usually separate objects, but they can sometimes be the same object.
# In an attack, the ACTOR attempts to deal damage to the TARGET.
# If the ACTOR heals itself, they are considered the both ACTOR and TARGET of the healing ACTION.
# A single ACTION can have multiple outcomes. These outcomes are described as DELTAS.
# Each DELTA also has a TARGET, which should not be confused with the ACTION TARGET.

class Action
  include ActiveModel::Model
  include ActiveModel::Attributes
  include ActiveModel::Validations::Callbacks

  HpDelta = Struct.new(:target_id, :target_name, :value, :overkill, :applied, keyword_init: true) do
    def self.from_h(hash)
      new(**hash.symbolize_keys)
    end
  end
  ConditionDelta = Struct.new(:target_id, :target_name, :condition, :value, :applied, keyword_init: true) do
    def self.from_h(hash)
      new(**hash.symbolize_keys)
    end
  end

  # Context
  attribute :battle_id, :string
  attribute :sequence, :string

  # Participants
  attribute :actor_id, :string
  attribute :target_id, :string

  # Intention
  attribute :action_type, :string # "attack", "flee", etc.
  attribute :action_id, :string # "slash", "use_healing_potion"
  attribute :inventory_item_id, :string

  # Results
  attribute :hit_type, :string # "miss", "hit", "crit"
  attribute :hp_deltas, default: -> { [] }
  attribute :condition_deltas, default: -> { [] }
  attribute :resolved_at, :datetime
  attribute :applied_at, :datetime

  # Outcomes
  attribute :actor_died, :boolean
  attribute :target_died, :boolean

  validates :action_type, :action_id, :actor_id, presence: true
  validates :hit_type, inclusion: { in: HitTypes::ALL }, allow_nil: true
  validate :hp_deltas_format
  validate :condition_deltas_format
  validate :valid_target

  before_validation -> { self.action_type = action[:type] }

  def self.from_h(hash)
    new(**hash).tap do |action|
      action.hp_deltas = (hash['hp_deltas'] || []).map { HpDelta.from_h(_1) }
      action.condition_deltas = (hash['condition_deltas'] || []).map { ConditionDelta.from_h(_1) }
    end
  end

  def battle
    @battle ||= Battle.find(battle_id)
  end

  def actor
    @actor ||= resolve_polymorphic_entity(actor_id)
  end

  def target
    @target ||= resolve_polymorphic_entity(target_id)
  end

  def action
    @action ||= ActionRegistry.find(action_id)
  end

  def inventory_item
    @inventory_item ||= actor.inventory_items.find(inventory_item_id)
  end

  # Resolving = Determining the results of the action, f.ex. calculating HP deltas
  def resolve!
    raise "Unable to resolve, action is not valid: #{errors.inspect}" unless valid?

    case action_type
    when 'flee'
      resolve_flee
    when 'attack'
      resolve_attack
    when 'use_item'
      resolve_use_item
    else
      raise "Unknown action type: #{action_type}"
    end

    self.resolved_at = Time.current
    self
  end

  # Applying = Implementing the outcome, i.e. writing to database
  def apply!
    raise "Unable to apply, action is not valid: #{errors.inspect}" unless valid?

    ActiveRecord::Base.transaction do
      raise "Unable to resolve, action is not valid: #{errors.inspect}" unless valid?
      raise 'Unable to apply, action is not resolved' if resolved_at.blank?

      apply_hp_deltas!
      # apply_condition_deltas!

      self.applied_at = Time.current
      self
    end
  end

  # PRESENTATION

  def to_log_message(spectator: nil)
    messages = []

    name_for = lambda do |id, name|
      spectator&.id == id ? 'you' : name
    end
    actor_name = name_for.call(actor_id, actor&.name)

    hp_deltas.each do |delta|
      # If an action has multiple deltas, and the actor died as a result the first delta, subsequent deltas may not have been applied,
      # ...and should therefore not appear in the log.
      next unless delta[:applied]

      target_name = name_for.call(delta.target_id, delta.target_name)
      msg =
        if spectator&.id == delta.target_id
          if actor_id == delta.target_id
            "You lose #{-delta.value} hitpoints due to your own attack."
          else
            "You lose #{-delta.value} hitpoints due to an attack by #{actor_name}."
          end
        elsif spectator&.id == actor_id
          "#{target_name} loses #{-delta.value} hitpoints due to your attack."
        else
          "#{target_name} loses #{-delta.value} hitpoints due to an attack by #{actor_name}."
        end

      msg += " (#{delta[:overkill]} overkill)" if delta[:overkill]

      messages << msg
    end

    messages << 'You are dead.' if (target_died && spectator&.id == target_id) || (actor_died && spectator&.id == actor_id)

    messages
  end

  private

  def resolve_flee
    # self.hit_type = 'miss'
    # self.hp_deltas = []
    # self.condition_deltas = []
  end

  def resolve_attack
    self.hit_type = roll_hit_type
    damage =
      if hit_type == 'crit'
        rand(10..20)
      elsif hit_type == 'hit'
        rand(5..10)
      else
        0
      end

    hp_deltas << HpDelta.new(target_id: target_id, target_name: target.name, value: -damage) if damage.positive? && target.id

    # self.condition_deltas = []
  end

  def resolve_use_item
    self.hp_deltas = [HpDelta.new(target_id: actor_id, target_name: target.name, value: 10)] # placeholder healing
  end

  def roll_hit_type
    'hit' if Rails.env.test? # Predictable actions make testing easier

    # r = rand
    # return 'crit' if r < 0.1
    # return 'hit'  if r < 0.9
    #
    # 'miss'
    'hit'
  end

  # APPLICATION
  # Note about separation of concerns:
  # Applying an action means that we update the affected target objects.
  # We do not update Battle from this class - Battle has it's own state management and is responsible for monitoring participants.

  def apply_hp_deltas!
    hp_deltas.each do |delta|
      break if actor_died

      delta_target = resolve_polymorphic_entity(delta[:target_id])
      raise 'Unable to apply hp delta to target' unless delta_target&.respond_to?(:hp=)

      # Apply change
      event = delta_target.handle_hp_change delta[:value] # Negative = damage, Positive = healing
      puts event.inspect

      # Handle death(s)
      if event[:target_died]
        delta[:overkill] = event[:hp_change][:overkill]

        # Update action death flags
        # NB: It's important to run both checks. If the action was to drink poison, then both actor and target should be flagged as dead.
        self.actor_died = delta[:target_id] == actor.id
        self.target_died = delta[:target_id] == target.id
      end

      delta[:applied] = true
      delta_target.save!
    end
  end

  def apply_condition_deltas!
    condition_deltas.each do |delta|
      break if actor_died

      delta_target = resolve_polymorphic_entity(delta[:target_id])
      next if delta_target.hp.zero? # Do not apply condition to dead target
      raise 'Unable to apply condition delta to target' unless delta_target.respond_to?(:apply_condition)

      delta_target.apply_condition(delta[:condition], delta[:value])
      delta[:applied] = true
    end
  end

  def resolve_polymorphic_entity(id)
    User.find_by(id: id) || Dungeon.find_by(id: id)
  end

  # Only VALIDATORS below this line

  def valid_target
    return if target == actor # Can always target self

    if action_type == 'attack' # TODO: Should have helper method such as action.requires_target?
      errors.add(:target, 'Cannot use attack action outside of battle') and return unless battle.present?
      errors.add(:target, "Target '#{target&.id.inspect}' is not a participant in this battle") unless battle.participants.include?(target)
    end
  end

  def hp_deltas_format
    unless hp_deltas.is_a?(Array) &&
      hp_deltas.all? { |delta| valid_hp_delta?(delta) }
      errors.add(:hp_deltas, 'must be an array of {target_id, value} hashes')
    end
  end

  def condition_deltas_format
    unless condition_deltas.is_a?(Array) &&
      condition_deltas.all? { |delta| valid_condition_delta?(delta) }
      errors.add(:condition_deltas, 'must be an array of {target_id, condition, value} hashes')
    end
  end

  def valid_hp_delta?(delta)
    delta.is_a?(HpDelta) &&
      delta[:target_id].is_a?(String) &&
      delta[:target_name].is_a?(String) &&
      delta[:value].is_a?(Numeric)
  end

  def valid_condition_delta?(delta)
    delta.is_a?(ConditionDelta) &&
      delta[:target_id].is_a?(String) &&
      delta[:target_name].is_a?(String) &&
      delta.condition.is_a?(Numeric) &&
      delta[:value].is_a?(Numeric)
  end
end
