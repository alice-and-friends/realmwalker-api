# frozen_string_literal: true

# What happened in a battle, as plain facts: who lost how much to whom, and what else. They are stored with the round
# (BattleRound), so that BattleNarrator can tell them to anyone later, without asking the database or working out the
# turn again. Every method returns a list of facts for one event, each a hash like
#
#   { 'kind' => 'damage', 'who' => SNAKE, 'by' => JANE, 'amount' => 12, 'damage_type' => 'piercing', 'overkill' => 3 }
#
# - who and by: { 'id', 'name', 'monster' => true for monsters, 'several' => true if there are more of its kind }
# - amount: the whole blow or healing, including the overkill or overheal
# - condition: { 'name', 'adjective', 'damage_type' }, on damage and healing the one that did it
# - what is nil, false or no overkill is left out
class BattleFacts
  # participants: everyone in the battle, users and monster spawns
  def initialize(*participants)
    @participants = participants
  end

  # What a player's turn starts with, before anything has come of it: the move they chose. The client shows it as soon as
  # they do (ActionHelper), so it can't depend on how the turn goes.
  def announcement(player, action_type)
    case action_type.key
    when 'skip' then cannot_act(player)
    when 'flee' then flee(player)
    else fact('use', by: who(player), move: action_type.name)
    end
  end

  # What came of a move. Empty if nothing did.
  # outcome: ActionResolver#outcome
  def action(actor, outcome)
    results = outcome['effects']
    facts = results.flat_map { |result| effect(actor, result) }
    facts.uniq! { |fact| fact['kind'] == 'immune' ? fact : fact.object_id } # Immune to both the damage and the condition
    facts += fact('miss', by: who(actor)) if results.any? { |result| result['skipped'] == 'miss' }
    facts
  end

  # tick: a ConditionTick
  def tick(tick)
    hp_change(tick.result, by: who(source_of(tick)), condition: condition(tick.condition_key))
  end

  def expired(subject, condition)
    fact('condition_expired', who: who(subject), condition: condition(condition.key))
  end

  def cannot_act(actor)
    fact('cannot_act', who: who(actor))
  end

  def flee(actor)
    fact('flee', who: who(actor))
  end

  def timed_out
    fact('timed_out', minutes: Battle::TIMEOUT.in_minutes.to_i)
  end

  def defeat(loser, by:)
    fact('defeat', who: who(loser), by: who(by))
  end

  def already_defeated(opponent)
    fact('already_defeated', who: who(opponent))
  end

  def dead(player)
    fact('dead', who: who(player))
  end

  private

  def fact(kind, **details)
    [{ kind: kind, **details.compact_blank }.deep_stringify_keys]
  end

  def effect(actor, result)
    recipient = who(recipient_of(result))
    return fact('immune', who: recipient, damage_type: result['damage_type']) if result['skipped'] == 'immune'
    return [] if result['skipped']

    case result['effect']
    when 'damage', 'heal' then hp_change(result, by: who(actor))
    when 'apply_condition' then fact('condition', who: recipient, condition: condition(result['condition']))
    when 'remove_condition' then fact('condition_removed', who: recipient, condition: condition(result['condition']))
    else [] # Using up an item: what it does says enough
    end
  end

  def hp_change(result, by:, condition: nil)
    change = result['hp_delta'].to_i.abs
    fact(
      result['damage_type'] ? 'damage' : 'heal', # Only damage has a type
      who: who(recipient_of(result)), by: by, condition: condition, critical: result['critical'],
      amount: change + result['overkill'].to_i + result['overheal'].to_i,
      damage_type: result['damage_type'], overkill: result['overkill'].to_i.nonzero?, overheal: result['overheal'].to_i.nonzero?,
    )
  end

  def participant(id)
    @participants.find { |participant| participant.id == id }
  end

  # A condition can also do something to someone outside this battle
  def recipient_of(result)
    participant(result['recipient_id']) || result['recipient_type'].constantize.find(result['recipient_id'])
  end

  # Someone in this battle or not, or nil if nobody (or nobody we still know) caused it
  def source_of(tick)
    participant(tick.source_id) || tick.source
  end

  def who(someone)
    return if someone.nil?

    { id: someone.id, name: someone.name, monster: monster?(someone) || nil, several: several?(someone) || nil }.compact
  end

  def monster?(someone)
    someone.is_a?(MonsterSpawn)
  end

  # "a snake" rather than "the snake". Counts from the start of the battle, so it stays the same when one is down.
  def several?(someone)
    monster?(someone) && @participants.any? { |other| other != someone && monster?(other) && other.name == someone.name }
  end

  def condition(key)
    type = ConditionTypes.find(key)
    { name: key.humanize.downcase, adjective: type.adjective, damage_type: type.damage_type }.compact
  end
end
