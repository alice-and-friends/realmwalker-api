# frozen_string_literal: true

module ActionRegistry
  ACTIONS = [
    {
      id: 'flee',
      type: 'flee',
      label: 'Flee',
      scope: :universal,
    },
    {
      id: 'basic_attack',
      type: 'attack',
      label: 'Basic Attack',
      damage_types: ['bludgeoning'],
      scope: :universal,
    },
    {
      id: 'slash',
      type: 'attack',
      label: 'Slash Attack',
      damage_types: ['slashing'],
    },
    {
      id: 'use_healing_potion',
      type: 'use_item',
      label: 'Use Healing Potion',
      item_id: 'healing_potion',
    },
  ].freeze

  def self.actions
    ACTIONS
  end

  def self.validate!
    seen_ids = Set.new

    actions.each do |action|
      id = action[:id]
      raise 'Missing :id in action' unless id
      raise "Duplicate action id: #{id}" unless seen_ids.add?(id)

      raise "Missing or invalid label for action `#{id}`" unless action[:label].is_a?(String)
      raise "Invalid type for action `#{id}`" unless ActionTypes.valid?(action[:type])

      next unless action[:type] == 'attack'

      raise "Missing damage_types for attack `#{id}`" if action[:damage_types].blank?

      action[:damage_types].each do |type|
        raise "Invalid damage type `#{type}` in action `#{id}`" unless DamageTypes.valid?(type)
      end
    end
  end

  def self.find(action_id)
    action = actions.find { |a| a[:id] == action_id.to_s }
    raise ArgumentError, "[ActionRegistry] Unknown action ID: #{action_id.inspect}" if action.nil?

    action
  end

  def self.exists?(action_id)
    true if find(action_id)
  rescue ArgumentError
    false
  end

  def self.resolve_all(action_ids)
    action_ids.uniq.filter_map do |id|
      find(id)
    rescue ArgumentError => e
      Rails.logger.warn e.message
      nil
    end
  end

  def self.universal
    actions.select { |a| a[:scope] == :universal }
  end
end
