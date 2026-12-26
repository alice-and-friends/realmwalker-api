# frozen_string_literal: true

# Turns what happened in a battle round into text from the player's perspective. The idea comes from
# Action#to_log_message on the old `turnbased` branch; this one reads ActionResolver outcomes and ConditionTicks.
class BattleNarrator
  def initialize(player, opponent)
    @player = player
    @opponent = opponent
  end

  # outcome: ActionResolver#outcome
  def action(actor, action_type, outcome)
    sentences = outcome['effects'].reject { |result| result['skipped'] }
                                  .filter_map { |result| effect_sentence(actor, action_type, result) }
    sentences << miss(actor) if outcome['effects'].any? { |result| result['skipped'] == 'miss' }
    sentences = ["#{capitalized(actor)} #{player?(actor) ? 'use' : 'uses'} #{action_type.name}."] if sentences.empty?
    sentences.join(' ')
  end

  # tick: a ConditionTick
  def tick(tick)
    recipient = tick.result['recipient_id'] == @player.id ? @player : @opponent
    owner = condition_noun_with_owner(tick)
    verb = tick.hp_delta.to_i.negative? ? 'hurts' : 'heals'
    "#{owner} #{verb} #{object(recipient)} for #{tick.hp_delta.to_i.abs}."
  end

  def expired(subject, condition)
    "The #{noun(condition.key)} on #{object(subject)} wears off."
  end

  def cannot_act(actor)
    "#{capitalized(actor)} can't act this turn."
  end

  def flee
    'You flee.'
  end

  def timed_out
    'The battle ends, because nobody has made a move for a day.'
  end

  def won
    "You defeat #{object(@opponent)}."
  end

  def already_defeated
    "#{capitalized(@opponent)} has already been defeated."
  end

  def lost
    "#{capitalized(@opponent)} defeats you."
  end

  def dead
    'You are dead.'
  end

  private

  def effect_sentence(actor, action_type, result)
    recipient = result['recipient_id'] == @player.id ? @player : @opponent
    case result['effect']
    when 'damage' then damage_sentence(actor, recipient, action_type, result)
    when 'heal' then "#{capitalized(recipient)} #{player?(recipient) ? 'recover' : 'recovers'} #{result['hp_delta']} HP."
    when 'consume_item' then "#{capitalized(actor)} #{player?(actor) ? 'use' : 'uses'} a #{result['item_name']}."
    when 'apply_condition'
      "#{capitalized(recipient)} #{player?(recipient) ? 'are' : 'is'} affected by #{noun(result['condition'])}."
    when 'remove_condition' then "#{capitalized(recipient)} #{player?(recipient) ? 'are' : 'is'} free of #{noun(result['condition'])}."
    end
  end

  def damage_sentence(actor, recipient, action_type, result)
    amount = result['hp_delta'].abs
    with = " with #{action_type.name}" unless action_type.key == BattleRoundResolver::DUNGEON_ACTION
    return "#{capitalized(actor)} #{player?(actor) ? 'lose' : 'loses'} #{amount} HP to #{action_type.name}." if actor == recipient

    critical = 'Critical hit! ' if result['critical']
    "#{critical}#{capitalized(actor)} #{player?(actor) ? 'strike' : 'strikes'} #{object(recipient)} for #{amount}#{with}."
  end

  def miss(actor)
    player?(actor) ? 'You miss.' : "#{capitalized(actor)} misses you."
  end

  # "Your poison", "The cave troll's poison", or just "Poison" when nobody (or nobody we still know) caused it
  def condition_noun_with_owner(tick)
    condition = noun(tick.condition_key)
    return "Your #{condition}" if tick.source_id == @player.id
    return "#{capitalized(@opponent)}'s #{condition}" if tick.source_id == @opponent.id

    source = tick.source
    return condition.upcase_first if source.nil?

    "#{(source.is_a?(User) ? source.name : "the #{source.name.downcase}").upcase_first}'s #{condition}"
  end

  def noun(condition_key)
    condition_key.humanize.downcase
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
