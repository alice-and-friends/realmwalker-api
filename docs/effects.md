# Effects engine: actions and conditions

Status: **approved and built** (2026-12-13) on `wip/turnbased-combat`, migrations 704 and 705. Alice's answers to the design questions are in "Decisions" at the end. All moves and numbers in `ActionTypes` and `ConditionTypes` are placeholders.

Alice decided on 2026-12-13 to rebuild conditions on the Effects system. A condition type holds a list of effects, each with a trigger. The tick log records which effect fired and what it did. Before conditions build on effects, two things need settling: how an action's effects are applied (ordering, misses, crits) and targeting. This plan covers both, plus moving action definitions into code.

## 1. One engine, two hosts

An **effect** is a small, typed rule such as `{ type: 'damage', on: 'target', amount: 10, damage_type: 'necrotic' }`. Two things host effects:

- **Action types** run their effects once, when the action is used.
- **Condition types** attach effects to **triggers**:
  - `on_apply`: once, when the condition is applied.
  - `on_tick`: every tick, by time, or once per turn in battle. Example: poison damage.
  - `while_active`: never "runs". Other code queries it, for example "−2 defence" or "can't act".
  - `on_expire`: once, when the condition runs out or is removed.

Both run through the same resolver, so a poison tick and a dagger hit produce the same kind of result. That gives the log and the narrator one format. The `damage_type` of an effect also decides the color of its numbers and words (`TypedText`, see [battles.md](battles.md)).

## 2. Apply semantics (proposal)

1. **Resolve, then apply.** Resolving is pure. Effects compute results into the context and change nothing. Applying writes every result in one transaction: HP, conditions and items. This fixes today's `ConsumeItemEffect`, which consumes the item during resolution, even in `dry_run`.
2. **Order.** Effects run in the order listed. Each effect sees the state left by the previous one (in memory), so "hurt yourself, then curse the target" behaves predictably. Once a target reaches 0 HP, later effects on that target are skipped. Once **either side** of an action or a battle turn reaches 0 HP, no later effect runs at all (`skipped: 'down'`; Alice, 2026-12-25, see [battles.md](battles.md)). Conditions ticking by real time have no sides, so there only effects on whoever is down are skipped.
3. **One hit roll per action.** The result is miss, hit or crit. Each effect says whether it needs a hit (`requires_hit`):
   - Effects on the **target** of a hostile action default to needing a hit, so a miss cancels them (Venom Strike: no damage and no poison).
   - Effects on **self** default to always happening. Blood Maledict's self-cost and drinking a potion happen even on a miss.
   - An action only rolls if at least one of its effects needs a hit.
4. **Crits double direct damage only** (placeholder ×2), before defense is subtracted ([battles.md](battles.md), Damage and defense). They never strengthen or lengthen the conditions an action applies.
5. **Condition effects don't roll.** Ticks, `on_apply` and `on_expire` always happen and always do their exact amount. Strength is modulated by **stacks**: every amount is multiplied by the condition's stacks.
6. **Determinism.** One seeded RNG per action, stored with the action, so fights can be replayed in tests. It draws the hit roll first (also when that is forced), then the damage of each effect with a range.
7. **Damage amounts.** `amount` is a whole number, or `'formula'` (actions only): a random number in the actor's own range against this target. A player's range uses their weapon, unless the effect has its own `attack` and `ability` (`STR` or `DEX`), always both. Validated at boot.

## 3. Targeting (proposal)

Replace the five `target_method`s with **roles**:

- The **action** declares who it can target: `enemy`, `self`, `self_or_ally`, or `none`. `ally` is reserved for group fights later.
- Each **effect** says which role it hits: `on: 'self'` (the actor) or `on: 'target'` (the chosen target).
- In **condition** effects, `self` is whoever has the condition, and there's one extra role, `source` (the caster). That allows a "life drain" condition that heals whoever applied it.
- `everyone` is dropped for now. Battles are 1v1, so Fireball becomes "the target" until group fights exist.

## 4. Action types move into code

Proposal: define action types in Ruby (`ActionTypes::DEFINITIONS`, like `ConditionTypes`) instead of in the `action_types` table.

- **Good:** definitions are versioned and reviewable in diffs. Every effect is validated at boot and in tests. No seeds are needed, and the read-only attribute hack goes away. That also removes the two Rails 7.1 TODOs in `action_type.rb`. (A Rails upgrade stays parked as separate future work.)
- **Cost:** changing a move means a code change, which is fine with no production environment. `actions.action_type_id` becomes `actions.action_type_key`, and the `action_types` table is dropped.

## 5. Conditions on effects (built, migration 705)

- **`ConditionTypes`:** each definition has `effects` grouped by trigger, a tick interval, a duration and a **stacking rule**. Poison: `on_tick: [{ type: 'damage', on: 'self', amount: 3, damage_type: 'poison' }]`.
- **Stacking is per condition type** (Alice: "Frightened" doubled makes no sense):
  - `stack`: the same source adds stacks, up to `max_stacks` (poison: 5). Effects scale with stacks. A move can set a lower `max_stacks` on its `apply_condition` (Bite: 1). At that maximum it only restarts the duration, and stacks from elsewhere stay.
  - `refresh`: the same source keeps one stack. Other sources get their own instance.
  - `unique`: one instance per subject, whatever the source (regeneration).
  - Reapplying always restarts the duration but keeps the next tick where it was, so spamming a condition can't postpone its ticks. In battle the new duration counts from when the clock paused.
- **`while_active`** effects are queried: `subject.condition_modifier(:defense)` (sums every instance × stacks, across sources) and `subject.can_act?` (false while a `prevent_action` effect is active). `ActionResolver` refuses actions from someone who can't act.
- **`prevent_regeneration`** (`while_active` only, no params): no basic HP regeneration while the condition is active (`subject.regeneration_blocked?`). It doesn't stop heals or the bonus `regeneration` condition. Used by the placeholder **`bleeding`** (2 `bleeding` damage per stack every 4 s for 20 s, stacks to 3). See "Basic HP regeneration" in [conditions.md](conditions.md).
- **In battle**, duration ÷ tick interval is the number of turns. A type with 60 s / 60 s lasts one turn.
- **`conditions` rows:** `hp_per_tick` is gone. The clock columns and source stay. No `potency` column, because crits don't affect conditions.
- **`condition_ticks` is a log of effect results:** `event` (tick, apply, expire, remove), `trigger` (time or turn), `effect_type`, `result` (the same result hash actions produce), and `hp_before/hp_delta/hp_after` for HP effects. Effects that did nothing (healing at full HP, damage at 0 HP) aren't logged.
- `on_expire` runs when a condition runs out and when it is removed (e.g. by Cleanse).

## 5b. Executing an action (built, after the Codex review on 2026-12-13)

- **`ActionResolver#execute!`** runs in one transaction:
  1. Locks the actor and the target (if different) with `SELECT … FOR UPDATE`, always in the same order (class name, then id), so two actions between the same two participants can't deadlock. It works on freshly loaded copies, so reload the caller's objects to see the outcome.
  2. Settles both participants' due condition ticks, so HP and conditions are current. Someone who reaches 0 HP from a tick, or whose stun has just run out, is judged on that.
  3. Validates, saves the Action, then runs the effects **live in listed order**. A condition applied by one effect is in place, with its `on_apply` effects, before the next effect runs. Items are used up at that point too. HP goes through the ledger and is written at the end, and whenever a condition change needs it written first.
  4. Stores the outcome in `result_data`. `ActionsController#create` uses `execute!`.
- **`resolve!` is a pure preview.** It writes nothing, not even due condition ticks (validation uses the read-only `conditions_prevent_action?`). It therefore doesn't include ticks that are due, or the `on_apply` effects of conditions it would apply. The old `apply!`, which wrote HP, then items, then conditions, is gone.
- **`HpLedger`** writes relative, clamped SQL updates (`hp = hp + delta`). Participants are locked, so their reads are current. The relative update remains for entities that aren't locked, such as the source of a condition that heals its caster.
- **Neither heals nor regeneration revive someone at 0 HP** (Alice, 2026-12-13). Reviving needs its own effect. `HealEffect` still accepts an optional `revives: true` for that future effect; nothing uses it now. A regeneration tick at 0 HP does nothing, isn't logged, and its clock is fast-forwarded; it heals again once HP is above 0.
- `apply_condition!` refuses `stacks` that isn't an integer of at least 1.

### Codex review findings (2026-12-13) and outcome

| Finding | Outcome |
|---|---|
| `HpLedger` could start from stale HP: nothing locked the actor or target while an action applied | Fixed: `execute!` locks both participants in a fixed order and re-reads HP after settling conditions |
| `resolve!` wrote condition ticks (validation called `can_act?`, which settles) | Fixed: validation is read-only; `execute!` settles explicitly |
| `apply!` grouped writes by kind (HP, then items, then conditions), not in listed order | Fixed: effects apply live, in order |
| `apply_condition!` accepted 0 or negative stacks | Fixed: raises `ArgumentError` before locking |
| Heals (and regeneration) revived someone at 0 HP | Plain heals skip downed targets. Regeneration no longer revives either (Alice, 2026-12-13) |
| Possible extra tick after resuming a paused condition | Covered by tests; no extra tick happens |

## 6. Steps (all approved and built 2026-12-13)

1. **Effects core:** pure resolve + apply, roles, one hit roll per action with `requires_hit`, crit scaling. Fix the broken `action_resolver_test`.
2. **Action types in code:** `ActionTypes::DEFINITIONS`, a migration to `action_type_key`, drop `action_types`, update the resolver and `ActionsController`.
3. **Conditions on effects:**
   - `ConditionTypes` with triggered effects. The evaluator runs `on_tick` through the engine, plus `on_apply` and `on_expire`.
   - Query helpers for `while_active`, such as `modifier_total(subject, :defense)` and `can_act?(subject)`.
   - New effects `apply_condition` and `remove_condition`, and the tick-log change.
   - Port the existing condition tests.
4. **Testing:** run the tests on wonderland, and try it in the Rails console. Nothing is visible in Chrome until an endpoint exposes it. Each step's report will say so.

## Decisions (Alice, 2026-12-13)

1. **Hit roll:** one roll per action. How the roll affects each effect varies per effect (`requires_hit`).
2. **On a miss:** self-effects and costs always happen (blood-hunter style self-curse).
3. **Crits:** double only the direct damage, never applied conditions.
4. **Condition effects:** never miss or crit, always the exact amount. Strength comes from stacks.
5. **Stacking:** depends on the condition type, declared per type.
6. **Action types in code:** yes. The `action_type.rb` Rails TODOs are gone with it. A Rails upgrade stays parked as future work.
7. **Reviving:** neither heals nor regeneration bring someone back from 0 HP. Reviving needs its own effect.

## Still open

- Crit multiplier and hit/miss chances (placeholders: ×2, 10 % miss, 10 % crit).
- Modifiers from different casters currently add up (two "−2 defence" = −4). The strongest-only alternative is a one-line change.
- Whether `on_apply` should run per added stack (built) or once per application.
- Nothing reads `condition_modifier` yet: damage and defense (2026-12-26) come from level, gear and monster only.
