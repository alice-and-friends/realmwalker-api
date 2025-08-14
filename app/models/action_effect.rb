# frozen_string_literal: true

class ActionEffect
  include ActiveModel::Model
  include ActiveModel::Attributes

  # Immutable attributes
  attr_reader :type, :actor, :item_id, :target, :damage_type

  # Results
  attr_accessor :hp_before
  attr_accessor :hp_delta_initial
  attr_accessor :hp_delta_final
  attr_accessor :hp_after
  attr_accessor :overheal
  attr_accessor :overkill
  attr_accessor :reached_zero_hp
  attr_accessor :conditions_before
  attr_accessor :conditions_delta_initial
  attr_accessor :conditions_delta_final
  attr_accessor :conditions_after
  attr_accessor :inventory_items_consumed
  attr_accessor :inventory_transaction
  attr_accessor :fled_battle

  # Controls
  attr_accessor :resolved
  attr_accessor :skipped

  EFFECT_TYPES = %w[
    heal
    damage
    add_condition
    remove_condition
    consume_item
    flee_battle
  ].freeze

  validates :type, presence: true, inclusion: { in: EFFECT_TYPES }
  validate :must_have_damage_type
  # validate :must_be_valid_actor
  # validate :must_be_valid_target

  def initialize(type:, item_id: nil, target: nil, damage_type: nil, **mutable_attrs)
    @type = type
    @item_id = item_id
    @target = target
    @damage_type = damage_type
    super(mutable_attrs)
  end

  def resolve_as_part_of(action)
    hp_after = 1
    recipient = resolve_recipient_from_action(action)
    recipient.hp = hp_after
  end

  # def apply_to(recipient)
  #   puts recipient.name
  # end

  def to_h
    raise StandardError, "Invalid ActionEffect: #{errors.full_messages.join(', ')}" unless valid?

    instance_values
      .except('attributes', 'validation_context', 'errors')
      .symbolize_keys
      .compact
  end

  private

  def resolve_recipient_from_action(action, tag)
    case action
    when 'actor' then action.actor
    when 'target' then action.target
    else raise "Unknown recipient tag: #{tag}"
    end
  end

  def must_have_damage_type
    return unless type == 'damage'

    errors.add(:damage_type, "invalid damage type: #{damage_type.inspect}") unless DamageTypes.valid?(damage_type)
  end

  # def must_be_valid_actor
  #   errors.add(:actor, "invalid actor type: #{actor.class.name}") unless actor.class.in? [NilClass, User, Dungeon]
  # end
  #
  # def must_be_valid_target
  #   errors.add(:target, "invalid target type: #{target.class.name}") unless target.class.in? [NilClass, User, Dungeon]
  # end
end
