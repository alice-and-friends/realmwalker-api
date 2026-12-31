# frozen_string_literal: true

# Conditions (poison, bonus regeneration, ...) for anything with hitpoints. See docs/conditions.md.
module HasConditions
  extend ActiveSupport::Concern

  included do
    has_many :conditions, as: :subject, dependent: :delete_all
    has_many :condition_ticks, as: :subject, dependent: :delete_all

    before_validation :settle_before_max_hp_change, on: :update, if: :will_save_change_to_max_hp?
  end

  # Options apply_condition! accepts on top of its keywords (see there)
  CONDITION_OVERRIDES = %i[tick_interval_seconds duration_seconds].freeze

  # Applies a condition to this subject. Due ticks are settled first. What reapplying does depends on the
  # condition type's stacking rule (ConditionTypes): 'stack' adds stacks up to max_stacks, 'refresh' keeps one
  # stack per source, 'unique' keeps one instance whatever the source. Reapplying always restarts the duration,
  # counted from now (or from when the clock paused, in battle) but keeps the next tick where it was, so
  # reapplying quickly can't postpone ticks. Different sources get separate instances (except 'unique').
  # Runs the type's on_apply effects with the stacks just added. Returns the condition.
  # max_stacks: a lower maximum than the type's. It adds nothing above it, but takes no stacks away (Alice, 2026-12-27).
  # battle: the ongoing battle it is applied in. It decides what happens when that battle ends (ConditionTypes battle_end).
  # A monster spawn's clock keeps running in battle, so there a battle's conditions are separate instances that start paused.
  # overrides: tick_interval_seconds, duration_seconds (for tests and special cases; new instances only use the interval).
  # It uses the current time, like the other public methods that settle or change conditions (Alice, 2026-12-20).
  def apply_condition!(key, source: nil, source_action: nil, stacks: 1, max_stacks: nil, battle: nil, **overrides)
    apply_condition_at!(
      Time.current, key, source: source, source_action: source_action, stacks: stacks, max_stacks: max_stacks, battle: battle, **overrides
    )
  end

  # Internal: apply_condition! at a given time, for an operation that must use one timestamp throughout
  # (ActionResolver, through EffectContext). Everything else calls apply_condition!.
  def apply_condition_at!(now, key, source: nil, source_action: nil, stacks: 1, max_stacks: nil, battle: nil, **overrides)
    raise ArgumentError, "stacks must be an Integer >= 1, got #{stacks.inspect}" unless stacks.is_a?(Integer) && stacks >= 1

    must_be_known_overrides(overrides)

    definition = ConditionTypes.find(key)
    interval = overrides.fetch(:tick_interval_seconds, definition.tick_interval_seconds)
    duration = overrides.fetch(:duration_seconds, definition.duration_seconds)

    with_condition_lock do |locked|
      must_be_fighting_in(battle) if battle
      evaluator = ConditionEvaluator.new(locked, now: now, sides: ([locked, source].compact if battle))
      evaluator.evaluate_without_lock!

      scope = locked.conditions.where(key: definition.key)
      # A player in battle has one paused clock, so reapplying finds conditions from before the battle too (they stay
      # "from before", unless the type is removed at the end, see below). A monster spawn's real-time conditions and those
      # of each battle run on different clocks: keep them apart.
      scope = scope.where(battle_id: battle&.id) unless locked.conditions_paused?
      condition =
        if definition.stacking == 'unique'
          scope.order(:id).first
        else
          scope.find_by(source_type: source&.class&.polymorphic_name, source_id: source&.id)
        end

      # The new one would do nothing if it only added to one that is skipped, so it replaces it
      condition = nil if condition && !condition.usable? && condition.destroy!

      if condition.nil?
        added = definition.stacking == 'stack' ? [stacks, max_stacks, definition.max_stacks].compact.min : 1
        condition = scope.new(
          source: source,
          source_action: source_action,
          battle: battle,
          tick_interval_seconds: interval,
          stacks: added,
          applied_at: now,
          next_tick_at: now + interval.seconds,
          expires_at: duration && now + duration.seconds,
          paused_at: locked.conditions_paused? || battle ? now : nil, # Applied during battle: starts paused
        )
      else
        before = condition.stacks
        condition.stacks = condition.stacks_after_adding(stacks, max: max_stacks) if definition.stacking == 'stack'
        added = condition.stacks - before
        frame = condition.paused_at || now
        condition.expires_at = duration && frame + duration.seconds
        condition.source_action = source_action if source_action
        # A type removed at battle end (say a stun) must not be carried out just because the player had it when it started
        condition.battle = battle if battle && definition.battle_end_rule(locked) == 'remove'
      end
      condition.save!
      warn_about_capped_stacks(definition, stacks, added, condition.stacks)

      evaluator.run_event_without_lock!(condition, 'on_apply', event: 'apply', stacks: added) if added.positive?
      condition
    end
  end

  # One call that asks for more stacks than the type can ever have is probably a mistake (Alice, 2026-12-26). Reaching
  # the maximum with stacks that were already there is normal play. warn, because SentryLogger reports only errors.
  def warn_about_capped_stacks(definition, requested, added, total)
    return if requested <= definition.max_stacks

    Rails.logger.warn "⚠️ apply_condition!: #{requested} stacks of #{definition.key} requested, but the maximum is " \
                      "#{definition.max_stacks}. Added #{added}, it now has #{total}."
  end
  private :warn_about_capped_stacks

  # Removes conditions of a type (from any source, or from one source). Due ticks are settled first,
  # and each removed instance runs its on_expire effects. Returns the number of removed instances.
  def remove_condition!(key, source: :any)
    remove_condition_at!(Time.current, key, source: source)
  end

  # Internal: remove_condition! at a given time (see apply_condition_at!)
  def remove_condition_at!(now, key, source: :any)
    with_condition_lock do |locked|
      evaluator = ConditionEvaluator.new(locked, now: now)
      evaluator.evaluate_without_lock!

      scope = locked.conditions.where(key: key.to_s)
      scope = scope.where(source_type: source&.class&.polymorphic_name, source_id: source&.id) unless source == :any
      removed = scope.to_a
      removed.each { |condition| evaluator.run_event_without_lock!(condition, 'on_expire', event: 'remove') }
      Condition.where(id: removed.map(&:id)).delete_all
      removed.size
    end
  end

  # --- while_active effects: queried, never run. Both settle due ticks and expiries first.

  # Sum of every active 'modifier' effect for a stat (attack, defense, hit_chance), each times its stacks.
  # Instances from different sources add up (placeholder; docs/effects.md).
  # battle: see conditions_counting_in.
  def condition_modifier(stat, battle: nil)
    now = Time.current
    ConditionEvaluator.evaluate!(self, now: now)
    conditions_counting_in(battle, now).sum do |condition|
      amounts = condition.effects_for('while_active').select { |e| e['type'] == 'modifier' && e['stat'] == stat.to_s }
      amounts.sum { |e| e['amount'] } * condition.stacks
    end
  end

  # False while a condition with a 'prevent_action' effect is active (no game condition has one right now). Settles due ticks first.
  def can_act?(battle: nil)
    now = Time.current
    ConditionEvaluator.evaluate!(self, now: now)
    !conditions_prevent_action?(now, battle: battle)
  end

  # True while a condition with a 'prevent_regeneration' effect is active (e.g. bleeding): basic HP
  # regeneration (Regenerates) is stopped. Settles due ticks first.
  def regeneration_blocked?
    active_conditions.any? do |condition|
      condition.effects_for('while_active').any? { |e| e['type'] == 'prevent_regeneration' }
    end
  end

  # Settles due ticks and expiries, then returns the conditions still active
  def active_conditions
    now = Time.current
    ConditionEvaluator.evaluate!(self, now: now)
    conditions_active_at(now)
  end

  # Read-only: the conditions not expired by `now`, without settling anything (no ticks are written).
  # Takes a time so one operation can use one timestamp throughout (ActionResolver); it defaults to now.
  # Callers that need an exact answer settle first (can_act?, or ActionResolver#execute!).
  def conditions_active_at(now = Time.current)
    conditions.reload.reject { |condition| condition.expired?(now) }
  end

  # The active conditions for a client to show (GET /users/me), one entry per type, oldest first. Several sources of
  # the same type are added up: all their stacks, and the longest time left. Settle first: it describes the moment the
  # subject was last settled, and writes nothing. Those that do nothing (Condition#usable?) are left out.
  # - expires_in_seconds: rounded up, nil if it never expires or its clock is paused (in battle)
  # - next_tick_in_seconds: the soonest tick of any source, rounded up. nil if none is left or the clock is paused
  # - damage_per_tick: what that tick takes from the subject, only the sources that tick then. In battle, where every
  #   source ticks once per turn, what they take together in one turn. 0 if it does no damage.
  #   A monster spawn can have the same type from this battle and from outside it. Then both describe only this battle's.
  # - active: the conditions to report, by default all that are active (a battle passes those that count in it)
  def conditions_report(active = conditions_active_at(hp_regen_settled_at || Time.current))
    known = active.select(&:usable?).sort_by(&:id)
    now = Time.current
    protection = damage_protection if known.any?
    known.group_by(&:key).map do |key, instances|
      {
        key: key,
        name: instances.first.name,
        harmful: instances.first.harmful?,
        damage_type: instances.first.damage_type,
        stacks: instances.sum(&:stacks),
        expires_in_seconds: longest_seconds_left(instances, now),
        **next_tick_report(instances, now, protection),
        blocks_regeneration: instances.first.blocks_regeneration?,
      }
    end
  end

  # conditions_report for a battle: only the conditions that count in it, plus turns_left: the ticks left, one per battle
  # turn, nil if permanent. What a monster spawn has from outside this battle ticks by real time, so there it is only a
  # count of the ticks left.
  def conditions_report_in(battle)
    active = conditions_counting_in(battle)
    ticks_left = active.group_by(&:key).transform_values { |instances| instances.map(&:ticks_left) }
    conditions_report(active).map do |entry|
      ticks = ticks_left.fetch(entry[:key])
      entry.merge(turns_left: ticks.include?(nil) ? nil : ticks.max)
    end
  end

  # Read-only: the active conditions that count in a battle (nil: outside any battle). What a player put on a monster spawn
  # in a battle only counts in that battle, not for others who fight the same monster spawn. All of a player's conditions
  # count, because a player is in one battle at a time.
  # WORKING ASSUMPTION, not Alice's decision (docs/conditions.md). To let them count for everyone, drop the filter.
  def conditions_counting_in(battle, now = Time.current)
    active = conditions_active_at(now)
    return active if conditions_paused?

    active.select { |condition| condition.battle_id.nil? || condition.battle_id == battle&.id }
  end

  # Read-only variant of !can_act?
  def conditions_prevent_action?(now = Time.current, battle: nil)
    conditions_counting_in(battle, now).any? do |condition|
      condition.effects_for('while_active').any? { |e| e['type'] == 'prevent_action' }
    end
  end

  # Applies every condition tick and regeneration due by now and returns a ConditionEvaluator::Result.
  # It always uses the current time (Alice, 2026-12-20); tests move the clock with Timecop.
  def evaluate_conditions!
    ConditionEvaluator.evaluate!(self, now: Time.current)
  end

  # Settles this subject (regeneration and due condition ticks, written) and returns an HpReading.
  # The same work as evaluate_conditions!, for code that wants the HP rather than the evaluation details.
  def settle!
    now = Time.current
    result = ConditionEvaluator.evaluate!(self, now: now)
    HpReading.new(value: result.hp_after, max_hp: self[:max_hp], as_of: now)
  end

  # For a caller that holds this subject's lock and has settled it: saving a new level or max HP in the block won't settle
  # it again. That would be wrong in the middle of a death, a won battle or an evaluation, which has written part of its
  # result: a tick that comes due in between could kill the player a second time.
  def without_settling
    before = @settled_by_caller
    @settled_by_caller = true
    yield
  ensure
    @settled_by_caller = before
  end

  def settled_by_caller?
    @settled_by_caller == true
  end

  # Locks this subject's row in a transaction and yields a freshly loaded, locked copy. The rows of sources its
  # conditions can write to are locked too, all in one global order (ConditionLocks).
  # Rails' with_lock refuses records with unsaved changes, and User sets defaults in after_initialize,
  # so we lock a separate copy instead. Afterwards this object's hp, regeneration and pause state are synced
  # without marking it dirty, and its loaded conditions and condition_ticks are dropped, so the next read
  # queries them again instead of showing e.g. a condition that has just expired.
  SYNCED_AFTER_LOCK = %i[hp hp_regen_settled_at hp_regen_progress conditions_paused_at].freeze

  def with_condition_lock
    ConditionLocks.lock!([self]) do |locked_rows|
      locked = locked_rows.fetch(ConditionLocks.sort_key(self))
      result = yield locked
      sync_from_locked!(locked)
      result
    end
  end

  # Copies the state a locked copy ended up with (see with_condition_lock)
  def sync_from_locked!(locked)
    SYNCED_AFTER_LOCK.each { |attribute| self[attribute] = locked[attribute] }
    clear_attribute_changes(SYNCED_AFTER_LOCK)
    conditions.reset
    condition_ticks.reset
  end

  # --- Battle: the condition clock pauses while the subject is in battle, and each turn counts as one tick.
  # Battle.start! and Battle#end! pause and resume (only players: a monster spawn's clock keeps running).
  # A skipped turn (turn timer) should still call tick_conditions_for_turn!.

  def conditions_paused?
    conditions_paused_at.present?
  end

  # Settles everything due up to now, then stops the clock. Conditions applied while paused start paused.
  def pause_conditions!
    now = Time.current
    with_condition_lock { |locked| locked.pause_conditions_without_lock!(now) }
  end

  # For callers that already hold this subject's lock (Battle.start!)
  def pause_conditions_without_lock!(now)
    return if conditions_paused?

    ConditionEvaluator.new(self, now: now).evaluate_without_lock!
    conditions.running.update_all(paused_at: now) # rubocop:disable Rails/SkipsModelValidations
    update_columns(conditions_paused_at: now) # rubocop:disable Rails/SkipsModelValidations
  end

  # Restarts the clock: remaining time is pushed back by the time spent paused. Call this whenever a battle
  # ends, including when it is abandoned or the player is dropped for skipping turns.
  # Basic regeneration restarts from now: the time in battle gives none.
  def resume_conditions!
    now = Time.current
    with_condition_lock { |locked| locked.resume_conditions_without_lock!(now) }
  end

  # For callers that already hold this subject's lock (Battle#end!)
  def resume_conditions_without_lock!(now)
    return unless conditions_paused?

    update_columns(hp_regen_settled_at: now) # rubocop:disable Rails/SkipsModelValidations

    # Conditions that still belong to a battle run on its turns until Battle#end! releases them
    conditions.paused.where(battle_id: nil).each do |condition|
      condition.resume!(now)
      condition.save!
    end
    update_columns(conditions_paused_at: nil) # rubocop:disable Rails/SkipsModelValidations
    ConditionEvaluator.new(self, now: now).evaluate_without_lock!
  end

  # One battle turn: one tick of every paused condition, or on a monster spawn (whose own clock runs on) of those applied
  # in the given battle. Returns a ConditionEvaluator::Result.
  def tick_conditions_for_turn!(battle: nil)
    ConditionEvaluator.tick_turn!(self, now: Time.current, battle: battle)
  end

  def affected_by?(key)
    conditions.exists?(key: key.to_s)
  end

  private

  def longest_seconds_left(instances, now)
    return if instances.any? { |condition| condition.paused? || condition.permanent? }

    [(instances.map(&:expires_at).max - now).ceil, 0].max
  end

  def next_tick_report(instances, now, protection)
    ticking = instances.select { |condition| condition.ticks_remaining? && condition.effects_for('on_tick').any? }
    in_battle = ticking.select(&:paused?)
    next_tick_at = ticking.map(&:next_tick_at).min if in_battle.empty?
    next_ones = in_battle.presence || ticking.select { |condition| condition.next_tick_at == next_tick_at }
    {
      next_tick_in_seconds: next_tick_at && [(next_tick_at - now).ceil, 0].max,
      damage_per_tick: next_ones.sum { |condition| condition.damage_per_tick(protection) },
    }
  end

  # The regeneration rate and the HP cap depend on max_hp, so the time until now is settled with the old value
  # (the evaluator works on a freshly loaded copy) before a new one is saved. HP set in the same save is kept.
  # Writes that skip callbacks (update_columns, update_all) or validations skip this too.
  def settle_before_max_hp_change
    return if settled_by_caller?

    new_hp = self[:hp] if will_save_change_to_hp?
    settle!
    self.hp = new_hp unless new_hp.nil?
  end

  # Checked under this subject's lock, which Battle#end! also takes, so the battle can't end in between
  def must_be_fighting_in(battle)
    raise ArgumentError, "#{self.class.name} #{id} is not in battle ##{battle.id}" unless battle.participants.include?(self)
    raise ArgumentError, "battle ##{battle.id} is not ongoing" unless Battle.ongoing.exists?(id: battle.id)
  end

  # Catches typos, and a time passed in out of habit: these methods always use the current time
  def must_be_known_overrides(overrides)
    unknown = overrides.keys - CONDITION_OVERRIDES
    raise ArgumentError, "unknown options: #{unknown.join(', ')}" if unknown.any?
  end
end
