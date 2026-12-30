# frozen_string_literal: true

# Applies every condition tick that is due for one subject (User or Monster spawn), lazily.
#
# Conditions are time-based, so instead of a background job ticking every player, we evaluate a subject
# whenever it is read or acts. Due ticks and expiries from all of its conditions form one queue, handled in
# time order. Ties at the same time: ticks before expiries (a condition's last tick, due at its expiry, runs
# before its on_expire), then by condition id. Each tick runs the condition type's on_tick effects through the
# effects engine (EffectContext + HpLedger, scaled by stacks, never rolling); each expiry runs on_expire, and
# expired conditions are removed. Every effect result that did something is logged as a ConditionTick.
# Evaluating twice for the same `now` changes nothing.
#
# Basic HP regeneration (Regenerates) is accrued here too, lazily and interleaved in time order with the
# queue: up to each event's time before the event, and at the end up to `now`. It isn't logged as a
# ConditionTick. Whole points go through the HpLedger; the fraction carries over in hp_regen_progress.
# See #accrue_regeneration_to.
#
# Conditions whose type no longer exists in ConditionTypes, or whose numbers are impossible, are skipped and left in the
# table (Condition#usable?).
#
# Reaching 0 HP is reported (Result#reached_zero). Outside battle a player dies of it, when HpLedger#apply! writes
# the HP (Mortal, docs/death.md).
class ConditionEvaluator
  MAX_TICKS_PER_EVALUATION = 10_000 # Safety net; fast-forwarding normally keeps this far lower
  REGEN_EPSILON = 1e-9 # Float sums of many short accruals can land just below a whole point

  # regenerated: HP gained from basic regeneration in this evaluation
  Result = Struct.new(:ticks, :expired, :hp_before, :hp_after, :reached_zero, :regenerated, keyword_init: true) do
    # True if anything a player could see changed: a logged tick, an expiry or HP gained from regeneration.
    # Bookkeeping alone (moving the regeneration clock, a fraction of a point of progress) doesn't count.
    def changed?
      ticks.any? || expired.any? || regenerated.to_i.positive?
    end
  end

  def self.evaluate!(subject, now: Time.current)
    new(subject, now: now).evaluate!
  end

  # One battle turn = one tick of every paused condition (see #tick_turn_without_lock!)
  def self.tick_turn!(subject, now: Time.current, battle: nil)
    new(subject, now: now).tick_turn!(battle: battle)
  end

  # sides: both sides of the battle, for effects on its turns (Effects.run stops once one is down)
  def initialize(subject, now: Time.current, sides: nil)
    @subject = subject
    @now = now
    @sides = sides
  end

  # Read-only: the Result an evaluation at `now` would give, without writing or locking anything. Works on a freshly
  # loaded copy, so the given object isn't changed. nil if the row is gone.
  def self.preview(subject, now: Time.current)
    copy = subject.class.base_class.find_by(id: subject.id)
    copy && new(copy, now: now).preview_without_lock
  end

  # Locks the subject row, then evaluates
  def evaluate!
    @subject.with_condition_lock do |locked_subject|
      self.class.new(locked_subject, now: @now).evaluate_without_lock!
    end
  end

  def tick_turn!(battle: nil)
    @subject.with_condition_lock do |locked_subject|
      self.class.new(locked_subject, now: @now).tick_turn_without_lock!(battle: battle)
    end
  end

  # For callers that already hold the subject's lock (e.g. HasConditions#apply_condition!)
  def evaluate_without_lock!
    remaining, expired = advance_to_now
    store_regeneration!
    finish!(remaining, expired).tap { HpSettlement.settled!(@subject) }
  end

  # The same computation, but nothing is saved: the subject, its conditions and the ticks only change in memory
  def preview_without_lock
    _remaining, expired = advance_to_now
    build_result(expired)
  end

  # While the subject is in battle its conditions are paused, and each battle turn applies exactly one tick
  # of every paused, time-based condition that has ticks left, in the order they were applied.
  # Ticks are logged with trigger 'turn' and due_at = now. A condition expires right after its last tick.
  # Running (unpaused) conditions are not touched, so calling this outside battle does nothing.
  # A monster spawn's own clock doesn't pause and several players can fight it, so there only the conditions applied in the
  # given battle tick (approach C, Alice 2026-12-24).
  def tick_turn_without_lock!(battle: nil)
    start!
    conditions = turn_conditions(battle)
    expired = conditions.select { |condition| use_turn!(condition) }
    # Pausing settled everything due by time. Without a pause this did nothing, so nothing was settled either.
    finish!(conditions - expired, expired).tap { HpSettlement.settled!(@subject) if @subject.conditions_paused? }
  end

  # The conditions a battle turn ticks (see #tick_turn_without_lock!), oldest first (#turn_order). A battle merges
  # both sides' lists and ticks them one by one with tick_condition_for_turn_without_lock!
  def turn_conditions(battle = nil)
    paused = @subject.conditions.paused
    paused = paused.where(battle_id: battle&.id) unless @subject.conditions_paused?
    paused.where(timing: 'time').to_a.select(&:usable?).sort_by { |condition| self.class.turn_order(condition) }
  end

  # In a battle turn, what was applied first ticks first (Alice, 2026-12-25). Reapplying keeps the original place.
  def self.turn_order(condition)
    [condition.applied_at, condition.id]
  end

  # One battle turn for one of the subject's turn_conditions, written straight away. Returns the Result.
  def tick_condition_for_turn_without_lock!(condition)
    start!
    expired = use_turn!(condition) ? [condition] : []
    finish!([condition] - expired, expired)
  end

  # Runs one non-tick trigger of a condition right away and writes it (used by HasConditions for on_apply,
  # and for on_expire when a condition is removed). Caller holds the lock. Returns the logged ConditionTicks.
  def run_event_without_lock!(condition, trigger, event:, stacks: condition.stacks)
    start!
    clock = condition.paused? ? 'turn' : 'time'
    run_trigger(condition, trigger, event: event, due_at: @now, clock: clock, stacks: stacks)
    @ledger.apply!
    ConditionTick.log!(@ticks)
    @ticks
  end

  private

  # Runs a condition's tick for this turn, and its expiry if that was the last one. Returns true if it expired.
  def use_turn!(condition)
    if condition.ticks_remaining?
      run_trigger(condition, 'on_tick', event: 'tick', due_at: @now, clock: 'turn')
      condition.use_tick_for_turn!(@now)
    end
    return false if condition.ticks_remaining?

    run_trigger(condition, 'on_expire', event: 'expire', due_at: @now, clock: 'turn')
    true
  end

  def start!
    @ledger = HpLedger.new
    @ticks = []
    @hp_before = @ledger.hp_of(@subject)
    @regenerated = 0
  end

  # Works out everything due up to now, in memory only: HP in the ledger, ticks in @ticks, the conditions' next tick
  # times and the regeneration clock. Returns the due conditions that remain and those that expired.
  def advance_to_now
    start!
    start_regeneration!
    conditions = @subject.conditions.due(@now).order(:id).to_a.select(&:usable?)
    expired = []
    tick_count = 0
    loop do
      pending_expiries = conditions.select { |condition| condition.expired?(@now) } - expired
      next_expiry = pending_expiries.min_by { |condition| [condition.expires_at, condition.id] }
      # Ticks due before the next expiry (or by now). A tick at the expiry time itself comes first (tie rule).
      horizon = next_expiry ? next_expiry.expires_at : @now
      due = conditions.select { |condition| condition.tick_due?(horizon) }
      break if due.empty? && next_expiry.nil?

      if due.any?
        # Nothing would change (e.g. bonus regeneration at full HP, poison at 0 HP): skip ahead to the horizon
        # instead of looping. Only HP-changing events can make a tick matter again, and none come before it.
        if due.all? { |condition| noop_tick?(condition) }
          due.each { |condition| condition.fast_forward!(horizon) }
          next
        end

        condition = due.min_by { |c| [c.next_tick_at, c.id] }
        accrue_regeneration_to(condition.next_tick_at)
        run_trigger(condition, 'on_tick', event: 'tick', due_at: condition.next_tick_at, clock: 'time')
        condition.advance_tick!

        tick_count += 1
        if tick_count > MAX_TICKS_PER_EVALUATION
          raise "ConditionEvaluator: more than #{MAX_TICKS_PER_EVALUATION} ticks for #{@subject.class.name} #{@subject.id}"
        end
      else
        accrue_regeneration_to(next_expiry.expires_at)
        run_trigger(next_expiry, 'on_expire', event: 'expire', due_at: next_expiry.expires_at, clock: 'time')
        expired << next_expiry
      end
    end

    accrue_regeneration_to(@now)
    [conditions - expired, expired]
  end

  # --- Basic HP regeneration (Regenerates). Only evaluate_without_lock! accrues it; battle turns don't.

  # The cursor is the time regeneration has been settled up to. Without one, start now: nothing is back-filled.
  def start_regeneration!
    settled_at = @subject.hp_regen_settled_at
    @regen_cursor = settled_at.nil? || settled_at > @now ? @now : settled_at
    @regen_progress = @subject.hp_regen_progress.to_f
    @regen_rate = @subject.regeneration_per_hour.to_f
    # Running conditions that block regeneration, as [from, to) windows (to = nil: until removed)
    blocking = @subject.conditions.running.to_a.select do |condition|
      condition.effects_for('while_active').any? { |e| e['type'] == 'prevent_regeneration' }
    end
    @regen_blocks = blocking.map { |condition| [condition.applied_at, condition.expires_at] }
  end

  # Accrues regeneration from the cursor up to `time`, skipping the parts of that interval that are blocked
  def accrue_regeneration_to(time)
    return if time <= @regen_cursor

    unless @subject.conditions_paused? || @regen_rate <= 0
      unblocked_intervals(@regen_cursor, time).each { |from, to| accrue_regeneration(to - from) }
    end
    @regen_cursor = time
  end

  def accrue_regeneration(seconds)
    hp = @ledger.hp_of(@subject)
    max = @ledger.max_hp_of(@subject)
    # Regeneration never revives (Alice, 2026-12-13).
    # Decided by Alice (2026-12-18): partial regen resets at 0 HP, so a fraction earned before going down
    # doesn't pay out early after a heal.
    return @regen_progress = 0.0 if hp <= 0
    return @regen_progress = 0.0 if hp >= max # Nothing is banked at full HP

    @regen_progress += @regen_rate * seconds / 3600.0
    whole = (@regen_progress + REGEN_EPSILON).floor
    return if whole < 1

    @regen_progress = [@regen_progress - whole, 0.0].max
    result = @ledger.change(@subject, whole)
    @regenerated += result['hp_delta']
    @regen_progress = 0.0 if result['hp_after'] >= max
  end

  # Splits [from, to) into the parts no blocking condition covers
  def unblocked_intervals(from, to)
    free = [[from, to]]
    @regen_blocks.each do |block_from, block_to|
      free = free.flat_map do |a, b|
        cut_from = [a, block_from].max
        cut_to = block_to.nil? ? b : [b, block_to].min
        next [[a, b]] if cut_from >= cut_to

        [[a, cut_from], [cut_to, b]].select { |x, y| y > x }
      end
    end
    free
  end

  # Stores where regeneration was settled, without leaving the subject dirty
  def store_regeneration!
    settled_at = [@subject.hp_regen_settled_at, @now].compact.max
    return if settled_at == @subject.hp_regen_settled_at && @regen_progress == @subject.hp_regen_progress

    @subject.update_columns(hp_regen_settled_at: settled_at, hp_regen_progress: @regen_progress) # rubocop:disable Rails/SkipsModelValidations
  end

  def finish!(remaining, expired)
    remaining.each { |condition| condition.save! if condition.changed? }
    Condition.where(id: expired.map(&:id)).delete_all if expired.any?
    @ledger.apply!
    ConditionTick.log!(@ticks)
    build_result(expired)
  end

  def build_result(expired)
    hp_after = @ledger.hp_of(@subject)
    Result.new(
      ticks: @ticks,
      expired: expired,
      hp_before: @hp_before,
      hp_after: hp_after,
      reached_zero: hp_after.zero? && @hp_before.positive?,
      regenerated: @regenerated,
    )
  end

  def run_trigger(condition, trigger, event:, due_at:, clock:, stacks: condition.stacks)
    effects = condition.effects_for(trigger)
    return if effects.empty?

    ctx = EffectContext.new(
      roles: roles_for(condition),
      trigger: trigger,
      now: due_at,
      stacks: stacks,
      ledger: @ledger,
      sides: (@sides if clock == 'turn'),
    )
    Effects.run(effects, ctx)
    # Condition triggers only settle HP. Their definitions are validated against this at boot; never drop silently.
    raise Effects::DefinitionError, "#{condition.key}: #{trigger} effects can't change conditions or items" if ctx.pending_writes_beyond_hp?

    ctx.results.each do |result|
      next if result.key?('skipped')
      next if result.key?('hp_delta') && result['hp_delta'].zero?

      @ticks << build_tick(condition, result, event: event, due_at: due_at, clock: clock)
    end
  end

  def roles_for(condition)
    { 'self' => @subject, 'source' => source_of(condition) }
  end

  # The source can be this subject itself (self-inflicted), so reuse the loaded object then
  def source_of(condition)
    @sources ||= {}
    return @subject if condition.source_id == @subject.id && condition.source_type == @subject.class.polymorphic_name

    @sources[[condition.source_type, condition.source_id]] ||= condition.source
  end

  # A tick changes nothing if every on_tick effect is a no-op: damage on someone at 0 HP or immune to it, healing at full HP,
  # healing someone at 0 HP (unless the heal revives, see HealEffect).
  def noop_tick?(condition)
    condition.effects_for('on_tick').all? do |effect|
      recipient = roles_for(condition)[effect.fetch('on', 'self')]
      next true if recipient.nil?

      case effect['type']
      when 'damage' then @ledger.hp_of(recipient) <= 0 || @ledger.protection_of(recipient).immune_to?(effect['damage_type'])
      when 'heal'
        hp = @ledger.hp_of(recipient)
        hp >= @ledger.max_hp_of(recipient) || (hp <= 0 && !effect['revives'])
      else false
      end
    end
  end

  def build_tick(condition, result, event:, due_at:, clock:)
    ConditionTick.new(
      subject: @subject,
      condition_id: condition.id,
      condition_key: condition.key,
      source_type: condition.source_type,
      source_id: condition.source_id,
      due_at: due_at,
      trigger: clock,
      event: event,
      effect_type: result['effect'],
      result: result,
      hp_before: result['hp_before'],
      hp_delta: result['hp_delta'],
      hp_after: result['hp_after'],
      overkill: result.fetch('overkill', 0),
      overheal: result.fetch('overheal', 0),
    )
  end
end
