# frozen_string_literal: true

# Tells what happened in a battle (BattleFacts) to one viewer: "you" are whoever reads it, and everyone else has a name.
# The wording is Alice's (2026-12-30), from Action#to_log_message on the old `turnbased` branch, which borrows from Tibia.
# The same lines are in the client's Storybook: Components / Battle Log.
# Every line is a TypedText: its numbers and conditions know their damage type, and the overkill is muted.
class BattleNarrator
  # viewer: a participant, or anyone who watches
  def initialize(viewer)
    @viewer_id = viewer.id
  end

  # The facts of one event as one line, nil if there is nothing in it for this viewer
  def tell(facts)
    sentences = facts.filter_map { |fact| sentence(fact) }
    TypedText.join(sentences) if sentences.any?
  end

  private

  def sentence(fact)
    who, by, condition = fact.values_at('who', 'by', 'condition')
    case fact['kind']
    when 'damage' then damage(fact)
    when 'heal' then heal(fact)
    when 'miss' then line("#{possessive(by).upcase_first} attack missed.")
    when 'immune' then line("#{subject(who)} #{are(who)} immune to ", [fact['damage_type'], fact['damage_type']], '.')
    when 'condition' then line("#{subject(who)} #{are(who)} ", *affected_by(condition), '.')
    when 'condition_removed' then line("#{subject(who)} #{are(who)} free of ", noun(condition), '.')
    when 'condition_expired' then line('The ', noun(condition), " on #{name(who)} wears off.")
    when 'use' then line("#{subject(by)} #{verb(by, 'use')} #{fact['move']}.")
    when 'cannot_act' then line("#{subject(who)} can't act this turn.")
    when 'flee' then line("#{subject(who)} #{verb(who, 'flee')}.")
    when 'timed_out' then line("The battle ends, because nobody has made a move for #{fact['minutes']} minutes.")
    when 'defeat' then line("#{subject(by)} #{verb(by, 'defeat')} #{name(who)}.")
    when 'already_defeated' then line("#{subject(who)} #{you?(who) ? 'have' : 'has'} already been defeated.")
    when 'dead' then (line('You are dead.') if you?(who)) # The others know from the line before
    else raise ArgumentError, "unknown fact: #{fact.inspect}"
    end
  end

  def damage(fact)
    who = fact['who']
    critical = 'Critical hit! ' if fact['critical']
    line("#{critical}#{subject(who)} #{verb(who, 'lose')} ", [fact['amount'].to_s, fact['damage_type']], " #{hitpoints(fact)} due to ",
         *cause(fact), '.', *too_much(fact, 'overkill'),)
  end

  def heal(fact)
    who = fact['who']
    cause = [' due to ', *condition_with_owner(fact)] if fact['condition']
    line("#{subject(who)} #{are(who)} healed for ", [fact['amount'].to_s, DamageTypes::HEALING], " #{hitpoints(fact)}",
         *cause, '.', *too_much(fact, 'overheal'),)
  end

  def cause(fact)
    who, by = fact.values_at('who', 'by')
    return condition_with_owner(fact) if fact['condition']
    return ["#{own(by)} own attack"] if by['id'] == who['id']

    [you?(by) ? 'your attack' : "an attack by #{name(by)}"]
  end

  # "your poison", "the cave troll's poison", or just "poison" when nobody we still know caused it
  def condition_with_owner(fact)
    by = fact['by']
    [("#{possessive(by)} " if by), noun(fact['condition'])].compact
  end

  def too_much(fact, kind)
    [' ', { text: "(#{fact[kind]} #{kind})", muted: true }] if fact[kind]
  end

  def hitpoints(fact)
    'hitpoint'.pluralize(fact['amount'])
  end

  # 'poisoned', or 'affected by regeneration'
  def affected_by(condition)
    condition['adjective'] ? [[condition['adjective'], condition['damage_type']]] : ['affected by ', noun(condition)]
  end

  # With the type of the damage it does
  def noun(condition)
    condition.values_at('name', 'damage_type')
  end

  def line(*pieces)
    TypedText.new(*pieces)
  end

  # --- Who

  def you?(who)
    who['id'] == @viewer_id
  end

  # In the middle of a sentence: "you", "Jane", "the snake", or "a snake" if there are more of them
  def name(who)
    return 'you' if you?(who)
    return who['name'] unless who['monster']

    kind = who['name'].downcase
    return "the #{kind}" unless who['several']

    "#{kind.start_with?(/[aeiou]/) ? 'an' : 'a'} #{kind}"
  end

  # At the start of one
  def subject(who)
    name(who).upcase_first
  end

  def possessive(who)
    you?(who) ? 'your' : "#{name(who)}'s"
  end

  def own(who)
    return 'your' if you?(who)

    who['monster'] ? 'its' : 'their'
  end

  def verb(who, verb)
    you?(who) ? verb : "#{verb}s"
  end

  def are(who)
    you?(who) ? 'are' : 'is'
  end
end
