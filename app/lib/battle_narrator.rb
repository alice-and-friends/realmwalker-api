# frozen_string_literal: true

# Turns what happened in a battle round into text from the player's perspective. The idea comes from
# Action#to_log_message on the old `turnbased` branch; this one reads ActionResolver outcomes and ConditionTicks.
# Every line is a TypedText: its numbers and conditions know their damage type.
class BattleNarrator
  def initialize(player, opponent)
    @player = player
    @opponent = opponent
  end

  # outcome: ActionResolver#outcome
  def action(actor, action_type, outcome)
    sentences = outcome['effects'].filter_map do |result|
      next immune(result) if result['skipped'] == 'immune'

      effect_sentence(actor, action_type, result) unless result['skipped']
    end
    sentences.uniq!(&:text) # Immune to both the damage and the condition
    sentences << miss(actor) if outcome['effects'].any? { |result| result['skipped'] == 'miss' }
    sentences << line("#{capitalized(actor)} #{player?(actor) ? 'use' : 'uses'} #{action_type.name}.") if sentences.empty?
    TypedText.join(sentences)
  end

  # tick: a ConditionTick
  def tick(tick)
    recipient = tick.result['recipient_id'] == @player.id ? @player : @opponent
    verb = tick.hp_delta.to_i.negative? ? 'hurts' : 'heals'
    line(*condition_with_owner(tick), " #{verb} #{object(recipient)} for ", amount(tick.result), '.')
  end

  def expired(subject, condition)
    line('The ', noun(condition.key), " on #{object(subject)} wears off.")
  end

  def cannot_act(actor)
    line("#{capitalized(actor)} can't act this turn.")
  end

  def flee
    line('You flee.')
  end

  def timed_out
    line('The battle ends, because nobody has made a move for a day.')
  end

  def won
    line("You defeat #{object(@opponent)}.")
  end

  def already_defeated
    line("#{capitalized(@opponent)} has already been defeated.")
  end

  def lost
    line("#{capitalized(@opponent)} defeats you.")
  end

  def dead
    line('You are dead.')
  end

  private

  def line(*pieces)
    TypedText.new(*pieces)
  end

  def effect_sentence(actor, action_type, result)
    recipient = result['recipient_id'] == @player.id ? @player : @opponent
    case result['effect']
    when 'damage' then damage_sentence(actor, recipient, action_type, result)
    when 'heal' then line("#{capitalized(recipient)} #{player?(recipient) ? 'recover' : 'recovers'} ", amount(result, ' HP'), '.')
    when 'consume_item' then line("#{capitalized(actor)} #{player?(actor) ? 'use' : 'uses'} a #{result['item_name']}.")
    when 'apply_condition'
      line("#{capitalized(recipient)} #{player?(recipient) ? 'are' : 'is'} ", *affected_by(result['condition']), '.')
    when 'remove_condition'
      line("#{capitalized(recipient)} #{player?(recipient) ? 'are' : 'is'} free of ", noun(result['condition']), '.')
    end
  end

  def damage_sentence(actor, recipient, action_type, result)
    if actor == recipient
      return line("#{capitalized(actor)} #{player?(actor) ? 'lose' : 'loses'} ", amount(result, ' HP'), " to #{action_type.name}.")
    end

    with = " with #{action_type.name}" unless action_type.basic?
    critical = 'Critical hit! ' if result['critical']
    line("#{critical}#{capitalized(actor)} #{player?(actor) ? 'strike' : 'strikes'} #{object(recipient)} for ", amount(result), "#{with}.")
  end

  def immune(result)
    recipient = result['recipient_id'] == @player.id ? @player : @opponent
    line("#{capitalized(recipient)} #{player?(recipient) ? 'are' : 'is'} immune to ", [result['damage_type'], result['damage_type']], '.')
  end

  def miss(actor)
    line(player?(actor) ? 'You miss.' : "#{capitalized(actor)} misses you.")
  end

  # The HP an effect result changed, with the type of its damage
  def amount(result, unit = '')
    ["#{result['hp_delta'].to_i.abs}#{unit}", result['damage_type'] || DamageTypes::HEALING] # Only damage has a type
  end

  # "Your poison", "The cave troll's poison", or just "Poison" when nobody (or nobody we still know) caused it
  def condition_with_owner(tick)
    condition = noun(tick.condition_key)
    return ['Your ', condition] if tick.source_id == @player.id
    return ["#{capitalized(@opponent)}'s ", condition] if tick.source_id == @opponent.id

    source = tick.source
    return [[condition.first.upcase_first, condition.last]] if source.nil?

    ["#{(source.is_a?(User) ? source.name : "the #{source.name.downcase}").upcase_first}'s ", condition]
  end

  # 'poisoned', or 'affected by regeneration'
  def affected_by(condition_key)
    condition = ConditionTypes.find(condition_key)
    condition.adjective ? [[condition.adjective, condition.damage_type]] : ['affected by ', noun(condition_key)]
  end

  # With the type of the damage it does
  def noun(condition_key)
    [condition_key.humanize.downcase, ConditionTypes.find(condition_key).damage_type]
  end

  def player?(participant)
    participant == @player
  end

  def object(participant)
    player?(participant) ? 'you' : "the #{participant.name.downcase}"
  end

  def capitalized(participant)
    object(participant).upcase_first
  end
end
