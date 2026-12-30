# Conditions and HP: implementation plan

Status (2026-12-13): **steps 1, 2, the effects part of step 5 and basic HP regeneration are built** on `wip/turnbased-combat`, approved by Alice. Conditions now run on the effects engine (see [effects.md](effects.md), migration 705). There are no controllers, routes or serializers for conditions yet, because Alice wants to try it in the Rails console first. The other steps need her OK.

Alice proposed this as the first piece of work: build a really good condition system and HP, and postpone battles. Design background is in [combat.md](combat.md), under "Design input from Alice" and "Conditions".

**What was built, and the defaults chosen for open decisions** (simple and reversible, flagged for Alice):
- `Condition`, `ConditionTick`, `ConditionTypes` (in code, with effects by trigger: `poison` 3 damage per stack every 4 s for 40 s, stacks to 5; `regeneration` +1 HP every 60 s, permanent, now only *bonus* regeneration; `bleeding` 2 damage (type `bleeding`) per stack every 4 s for 20 s, stacks to 3, blocks basic regeneration; **placeholder numbers**; `stunned` and `sundered` were removed from the game for now, Alice 2026-12-25), the `HasConditions` concern on `User` and `MonsterSpawn`, and `ConditionEvaluator`. Migrations 702, 703, 705.
- API: `apply_condition!(key, source:, source_action:, stacks:, **overrides)`, `remove_condition!(key, source: :any)`, `evaluate_conditions!`, `condition_modifier(stat)`, `can_act?`, `pause_conditions!`, `resume_conditions!`, `tick_conditions_for_turn!`, `regeneration_blocked?`, `affected_by?(key)`, `conditions`, `condition_ticks`.
- **No time parameter** (Alice, 2026-12-20: there is no need to change time outside testing). Every public method uses the current time, and `ActionResolver` takes one timestamp per action. Tests move the clock with Timecop. Only the internals take a time: `ConditionEvaluator`, `EffectContext`, `apply_condition_at!` / `remove_condition_at!` (so an action applies its conditions at the action's timestamp), and the read-only queries `conditions_active_at(time)` / `conditions_prevent_action?(time)`.
- **Locking** (2026-12-20): an evaluation or action locks every row it may write up front, in one global order (class, then id): the subjects plus the sources of their conditions whose type has effects on 'source' (`ConditionLocks`). Without this, two players draining each other could deadlock. Known limit: the set is read before locking. At the top level a change in between rolls back and retries; inside another transaction (e.g. an action, which pre-locks its participants' sources) a source added in that window is locked last, out of order. Postgres then detects any resulting deadlock and aborts one side with `ActiveRecord::Deadlocked` rather than hanging. Reaching it needs a condition type with 'source' effects (none exist yet) applied with a new source at the same moment.
- **Condition triggers only change HP.** `apply_condition`, `remove_condition` and `consume_item` are allowed on `on_use` only; condition types are validated at boot, and the evaluator raises if such an effect reaches a condition trigger anyway instead of dropping it.
- **Stacking is decided per condition type** (Alice): `stack`, `refresh` or `unique`. See effects.md.
- **0 HP** is reported (`Result#reached_zero`, plus overkill on the tick). A player who reaches it outside battle dies ([death.md](death.md)).
- **Basic regeneration is part of HP, not a condition** (see below). The `regeneration` condition is only bonus regeneration, and nothing applies it yet.
- The association is called `conditions`. It had another name until migration 707 dropped the old, unused `conditions` `text[]` columns, which hid it (Alice, 2026-12-22).

**Reference frame for placeholder numbers (Alice, 2026-12-24): think of the MMO Tibia.** Tick rates, durations and amounts should feel like Tibia's. Poison (every 4 s for 40 s) and basic regeneration (1 HP per 6 s at 100 max HP) follow this since 2026-12-24, bleeding (every 4 s for 20 s, still 5 ticks) since 2026-12-25. The bonus `regeneration` condition, which nothing applies yet, still ticks every 60 s. Balancing comes later.

Tests of the mechanics pin their own numbers (`test/support/fixed_condition_numbers.rb`), so balancing doesn't break them. The real poison and regeneration numbers are tested in `test/services/condition_baseline_test.rb`.

## Basic HP regeneration (Alice, 2026-12-13, built on `wip/hp-regen`)

Alice decided that basic regeneration is **part of HP, not a condition**. This replaces the earlier plan of a permanent `regeneration` condition on every user, granted on creation and back-filled by a migration. The `regeneration` condition stays, as **bonus** regeneration (e.g. a potion), on top of basic regeneration.

- **Rate (placeholder):** players regenerate `6 × max_hp` per hour (full HP in 10 minutes, `Regenerates::PLAYER_MINUTES_TO_FULL_HP`). Monster spawns don't regenerate (`regeneration_per_hour` 0; open decision).
- **Lazy, like conditions:** `ConditionEvaluator#evaluate_without_lock!` accrues it whenever conditions are evaluated (also when no condition is due), **interleaved in time order** with condition ticks: up to each tick's time before the tick, then up to `now`. Whole points go through the `HpLedger`, so they combine with poison ticks; the fraction carries over.
- **Columns (migration 706):** `hp_regen_settled_at` (when it was last settled) and `hp_regen_progress` (fraction of a point) on `users` and `realm_locations`. With no `hp_regen_settled_at` yet, the first evaluation starts the clock and back-fills nothing. So 706 doesn't back-fill: existing players' regeneration starts at their first evaluation after it runs.
- **Rules:** none while the clock is paused (in battle; `resume_conditions!` restarts it from the resume time, so there's no catch-up); none at 0 HP (it never revives), and a partial point is reset at 0 HP so it can't pay out early after a heal (decided by Alice, 2026-12-18); none while a condition with a `while_active` `prevent_regeneration` effect is active (e.g. `bleeding`, time-accurate to its `applied_at`/`expires_at`); capped at `max_hp`, and nothing is banked at full HP (progress resets).
- **Not logged** as `condition_ticks`. `Result#regenerated` reports the HP gained in an evaluation. `Result#changed?` counts that, but not bookkeeping alone (the clock moving, a fraction of a point).
- **One time-ordered queue** (after the Codex review, 2026-12-14): due ticks and expiries are handled in time order, with regeneration accrued up to each event first. Ties at the same time: ticks before expiries (a condition's last tick before its `on_expire`), then condition id. Before this, `on_expire` effects ran after all ticks of the evaluation.
- Battle turns (`tick_conditions_for_turn!`) give no basic regeneration.
- `regeneration_blocked?` answers whether something blocks it. Tests: `test/services/regeneration_test.rb`.

**Trying it in the console** (real time, no time travel). At 100 max HP a player regenerates 600 HP/h, one point every 6 seconds:

```ruby
u = User.first
u.evaluate_conditions!   # the first call starts the regeneration clock (and settles any due condition ticks)
# wait 10 seconds or so
u.evaluate_conditions!
u.attributes.slice("hp", "hp_regen_progress", "hp_regen_settled_at")   # one more HP every 6 seconds
```

Regeneration only shows up when something settles: a plain `u.hp` is the stored value. In the console `u.hp` returns what was stored and prints a warning if a settle would change it (see "In the Rails console" below); `u.settle!` returns a fresh `HpReading`. Nothing happens at max HP (progress stays 0.0) or at 0 HP.

## In battle: the clock pauses, one turn = one tick (Alice, 2026-12-13, built)

This replaces the earlier leaning that conditions tick by real time during battle.

- When a player enters battle, their condition clock **pauses**. Each battle turn applies **one tick** of every paused condition (poison −5, regeneration +1, ...), logged with `trigger: 'turn'`. A condition with N ticks lasts N turns in battle.
- When the battle ends, the clock **resumes**. Ticks used up by turns stay used up: each turn takes one interval off the end (`expires_at`). The time left until the next tick is kept as it was at the pause, so a condition with 4 s ticks hurts again at most 4 s after the battle. Everything ahead is pushed back by the time spent paused.
- Conditions applied during battle start paused.
- **AFK exploit:** a poisoned player could otherwise hide in a battle. So the battle gets a **turn timer**: a skipped turn still counts as a tick, and after a few skipped turns the player is dropped from the battle. The timer is battle work. The condition model already supports it: the battle calls `tick_conditions_for_turn!` for a skipped turn too, and `resume_conditions!` when it drops the player.
- Built (migration `703_add_condition_pausing`): `pause_conditions!`, `resume_conditions!`, `tick_conditions_for_turn!`, `conditions_paused?`, a `conditions_paused_at` column on `users` and `realm_locations`, `paused_at` on `conditions`, and `trigger` on `condition_ticks`. Tests are in `test/services/condition_pausing_test.rb`.
- **For the battle work:**
  - Every way a battle ends must go through `Battle#end!` (or `abandon!`), which resumes the player's conditions: won, died, fled, abandoned, or dropped by the turn timer. The existing abandon code on `main` and `turnbased` (`User#abandon_ongoing_battles!` and `#abandon_stale_battles!`, using `Battle.stale` = ongoing and not updated for 1 hour) uses `update_all`, which skips this. When it's ported it has to call `abandon!` on each battle. It also only runs when the player starts a new battle, so a cron job may be needed.
  - **Decided (Alice, 2026-12-24, "approach C"): a monster spawn's clock does not pause.** What a player puts on a monster spawn during a battle ticks on the turns of **that player's battle** only, so it doesn't tick faster when more players fight the same monster spawn. Conditions the monster spawn has from outside battles keep running on real time. The next section describes how conditions go in and out of battle.
  - **Open:** turn timer length and the number of skipped turns before a player is dropped (tuning parameters).

## Carrying conditions in and out of battle (Alice, 2026-12-24, built on `wip/battle-start`, migration 708)

- **In:** a player poisoned before the battle is still poisoned in it. `Battle.start!(player, opponent)` settles both sides and pauses the player's clock (and a player opponent's, in PvP).
- **Out:** decided per condition type, and by who has it. Each type in `ConditionTypes` can set `battle_end: { player:, monster_spawn: }`, each `'keep'` or `'remove'`:

  | | Player | Monster spawn |
  |---|---|---|
  | Default (types that omit it) | keep | remove |
  | Exception, e.g. a stun (Alice's example) | remove | remove |

  The stun was the example that made this a rule per type. `stunned` (and `sundered`) are out of the game for now (Alice, 2026-12-25), so every current type uses the default. The support stays: `battle_end`, `prevent_action` and `modifier` effects are tested with test-only types (`test/support/test_condition_types.rb`).

  So a player poisoned by a monster spawn keeps the poison, also after fleeing or winning. A monster spawn loses the poison a player gave it, which prevents wearing it down over several short battles.
- **Only conditions applied in that battle are affected.** `apply_condition!(..., battle:)` stores `conditions.battle_id` while the battle is ongoing, and actions taken in a battle pass it on. Conditions from before the battle stay; the player's resume.
- **On a monster spawn**, a condition applied in a battle starts paused, so real time doesn't tick it. It is a separate instance from the same player's condition from before the battle, because the two run on different clocks (the unique index allows one of each). It ticks on that battle's turns ([battles.md](battles.md)).
- **On a player**, reapplying a condition from before the battle strengthens or refreshes that same instance, which still counts as from before. Exception: if the type is removed from players at the end (a stun), renewing it in battle makes it part of that battle, so it goes when the battle ends.
- **`Battle#end!(reason:, winner: nil)`** applies the rules, resumes the players' clocks and stores `end_reason` (`won`, `lost`, `fled`, `abandoned`; `timed_out`; `died` is unused for now) and `ended_at`. `abandon!` is `end!(reason: 'abandoned')`. Removed conditions are deleted without running `on_expire`; their ticks stay in the log. Kept ones run on real time from that moment.
- **`Battle.start!` refuses** a side at 0 HP, a defeated monster spawn, and a player (on either side) who is already in an ongoing battle.
- Destroying a battle, or a monster spawn with ongoing battles, abandons those battles first, so no player stays paused. A monster spawn's battle records are kept.
- **Working assumption, not Alice's decision:** modifiers and blockers a player puts on a monster spawn (a weakened defence, a stun; no current type has one) only count in that player's battle. Built in one place, `HasConditions#conditions_counting_in(battle)`, so it's easy to change. `condition_modifier` and `can_act?` take the `battle`.
- Tests: `test/models/battle_test.rb`.

## What's already decided

- HP belongs to players (`users`) and monster spawns (`realm_locations`) and carries over between fights. Both tables already have `hp` and `max_hp`.
- Basic HP regeneration is part of HP, not a condition (Alice, 2026-12-13). The `regeneration` condition is bonus regeneration.
- Conditions are time-based and evaluated lazily from timestamps outside battle. In battle the clock pauses and each turn is one tick (see above).
- Each condition instance has a source (the caster), so ticks can be attributed.
- Every tick produces a log entry, which a battle log can show later.
- The model must leave room for per-turn effects such as stun later. They aren't built now.
- Outside battle, this is infrastructure only. No specific out-of-battle conditions are being designed.

## Data model

**`conditions`**: one row per active condition instance.

| Column | Notes |
|---|---|
| `subject_type`, `subject_id` (uuid) | Who has the condition: `User` or `MonsterSpawn` |
| `key` | Condition type, e.g. `poison`, `regeneration` |
| `source_type`, `source_id` (uuid, nullable) | Who caused it. Null for innate conditions such as regeneration |
| `source_action_id` (nullable) | The action that applied it, when there is one |
| `tick_interval_seconds` | Time between ticks |
| `stacks` | Defaults to 1. Every effect amount is multiplied by it. Capped by the type's `max_stacks`; a single `apply_condition!` that asks for more than that logs a warning |
| `applied_at`, `last_ticked_at`, `expires_at` (nullable) | A null `expires_at` means permanent |
| `battle_id` (nullable) | The battle it was applied in, while that battle is ongoing |
| `next_tick_at` | Indexed. Lets a single query find whatever is due |
| `timing` | `time` now. `turn` is reserved for stun-style effects later |

**`condition_ticks`**: the tick log, append only. All ticks of one settling are written with one INSERT (`ConditionTick.log!`, Alice 2026-12-25), however many were overdue.

One row per effect result: `condition_id`, subject, source, `key`, `due_at` (when the tick was due, not when it was noticed), `event` (tick, apply, expire, remove), `trigger` (time or turn), `effect_type`, `result` (the effect result hash), `hp_before`, `hp_delta` (what was actually applied after capping), `hp_after`, `overkill`/`overheal`. Battles can later show ticks on their participants from this table, or copy them into their own log.

**Condition types**: a registry in code (`ConditionTypes`): name, tick interval, duration, stacking rule, max stacks, whether it's harmful, and effects by trigger.

The unused `conditions` `text[]` columns on `users` and `realm_locations` were dropped in migration 707.

## Evaluation

`ConditionEvaluator.evaluate!(subject, now: Time.current)`:

1. Lock the subject row.
2. Find its instances with `next_tick_at <= now`. If there are none, stop. This is the common, cheap case.
3. Apply due ticks **in time order across all instances**, so Alice's and Bob's poison interleave correctly with regeneration. Clamp HP between 0 and `max_hp`. Write a `condition_ticks` row for each tick that changed something. Regeneration ticks at full HP aren't logged, so the log isn't spammed. Regeneration doesn't revive: at 0 HP its ticks do nothing and aren't logged (Alice, 2026-12-13).
4. Advance `last_ticked_at` and `next_tick_at`. Delete or close instances past `expires_at`.
5. If HP reaches 0, apply the death rule. That rule is still a decision for Alice.

Evaluating twice for the same `now` must change nothing (idempotent). A player who comes back after days away can have thousands of due ticks. While no cap or death is reached, ticks are summed in bulk, and only the moments when capping matters are stepped through. There's a hard limit as a safety net.

## Where HP is settled (Alice, 2026-12-22: "reviewers' direction", built on `wip/settled-hp`)

HP stays a stored column. It is only up to date after the subject is **settled**: `settle!` (or `evaluate_conditions!`, which does the same work and returns the evaluation details) writes regeneration and due condition ticks. Settling happens at known points:

- **The current user, on every API request except the pages below:** `ApiController` settles `@current_user` in a `before_action` right after `authorize`.
- **Pages that skip it** (Alice, 2026-12-25), because settling takes the player's lock and writes at least once: the journal, experience table, viewing the daily reward, `GET /home`, `/realm_locations` and `/actions`, and viewing one renewable, runestone, ley line, NPC, base, monster spawn or battle (a battle settles both sides itself). A controller lists them with `skip_settling_for` (`SettlingSkippable`). It only works for GET, so a write always settles and a dead player can't slip through. Not skipped: `/users/me` and the inventory (a death takes items). A condition that kills the player while they only open these pages is noticed on their next request that settles; the client can ask `/users/me` when `nextChangeInSeconds` runs out. `test/controllers/api/v1/skip_settling_test.rb` lists every GET route, so a new one is a deliberate choice.
- **A monster spawn, when the API loads it:** `MonsterSpawnsController#find_monster_spawn` (show, search). `HpSettlement.settle_all(subjects)` finds with one query which subjects have conditions, only marks those that can't change (no conditions and no regeneration, which is every monster spawn without a condition), and settles the rest one by one, each under its own lock; for when a list starts showing HP. The map lists (`GET /home`, `/realm_locations`) don't show HP, so they don't settle.
- **Inside action and battle locks:** `ActionResolver#execute!` settles both participants after locking them; pause, resume and turn ticks settle too.
- **No background job for now.** One can be added later if something must happen with nobody looking.

**The guard (`HpSettlement`).** Every API request is a tracked scope (an `around_action`), and jobs can use `HpSettlement.track { ... }`. Inside a scope the registry records which rows were settled, as `[base class, id]`, so any object of a settled row counts, locked copies included. Reading `hp` on a row that wasn't settled in that scope raises `HpSettlement::UnsettledRead` in development and test; in production it logs an error with `Rails.logger.error` (which `SentryLogger` forwards to Sentry) and returns the stored value. Outside a tracked scope there is no guard for scripts, the runner and migrations, and the Rails console prints a warning instead (next section). New records aren't guarded.

- Code on the settle path reads the raw column, `self[:hp]` / `entity[:hp]`: the evaluator and ledger, validations (`read_attribute_for_validation`), and `User`'s `after_initialize` default. `test/lib/hp_reads_test.rb` lists every public `.hp` read in `app/`, so a new one is a deliberate choice.
- Writes still go only through `HpLedger` and the condition locks (`ConditionLocks`).
- **`HpReading`** (`value`, `max_hp`, `as_of`, frozen) is what `settle!` returns. Code that needs HP several times keeps the reading in a local variable instead of reading the model again; settle again for a newer one.
- **Rollbacks:** a subject counts as settled inside the transaction that settles it. If that rolls back (e.g. a refused action), it no longer counts, unless it was already settled before.
- **Battle turns:** a turn tick only counts as settling while the clock is paused; outside battle it does nothing.
- **Changing `max_hp`** changes the regeneration rate, so saving a new `max_hp` settles the time until then at the old rate first (`HasConditions#settle_before_max_hp_change`). HP set in the same save is kept. `update_columns` and `update_all` skip this.
- **Unknown condition types:** if a type is renamed or removed in code while a row still uses it, the row is skipped, kept in the table and reported once per process with `Rails.logger.error`, which reaches Sentry through `SentryLogger`. It never ticks or expires. Migrate such rows, or remove them with `remove_condition!('old_key')`. If the key comes back, ticks missed in between are applied, up to the expiry.
- **Broken rows** (2026-12-26): values that validations refuse can still be in the table, e.g. after a maximum was lowered or an edit in SQL. Settling runs on almost every request, so it works around them and reports each once per process (`StoredProblems`). No damage is dropped if it can be worked out:
  - More stacks than the maximum all count until the condition wears off. Reapplying neither adds nor removes any.
  - A source of an unknown class (`source_type`) counts as gone (`ReadableSource`): the condition ticks, but nothing happens to the source.
  - Impossible numbers (a tick interval or stacks below 1, an infinite time) can't be worked out, and could go on forever: skipped and kept like an unknown type (`Condition#usable?`). Applying the same condition again replaces such a row.
- Known limits:
  - `settle!` and the other methods that lock a subject refresh the object they are called on: its HP, and its `conditions` and `condition_ticks`, which are queried again on the next read. Other objects of the same row are not refreshed.
  - The registry is per row, so an object loaded *before* its row was settled elsewhere in the same request still holds its older value (reload it).
  - Only the `hp` reader is guarded. `self[:hp]`, `attributes`, `pluck` and SQL return the stored value unchecked.
  - An action preview (`ActionResolver#resolve!`) uses stored HP and doesn't settle, so it can differ from `execute!`.
  - Sidekiq workers aren't wrapped in a tracked scope yet; none of them read HP.

### In the Rails console: a warning (Alice, 2026-12-22, `HpConsoleWarning`)

Reading `hp` on a User or Monster spawn still returns the stored number, and prints one line to stderr when `settle!` would change something right now:

```
⚠ hp may be stale (would be 44 after settle!; 2 ticks due). Call settle! on it to update.
```

- **When:** regeneration would add at least one whole HP, or a running condition has a tick or expiry due that does something. Also when the object was loaded before the row was settled elsewhere. The check is a dry run of the evaluator on a fresh copy (`ConditionEvaluator.preview`): the same rules as `settle!` (paused in battle, 0 HP, max HP, blocked), no writes, no locks. Ticks that change nothing (bonus regeneration at full HP) don't warn.
- **Not repeated** for the same row and stored value within 5 seconds, so loops stay readable. A change that becomes due in those seconds is reported on the first read after them. An `hp` you assigned but haven't saved doesn't warn.
- **Console only:** `config/application.rb` sets `config.x.warn_about_stale_hp` in a `console` block. Requests and tracked jobs raise as before, also from the console (`app.get`). Scripts, `rails runner` and migrations print nothing.

**Setting HP by hand.** After `u.settle!; u.hp = 90; u.save`, the stored 90 is accurate until regeneration has added a whole point. At 100 max HP that takes at most 6 seconds (less if a fraction was already carried over), and from then on `u.reload.hp` returns 90 with a warning that it would be 91.

Saving `hp` does **not** move the regeneration clock (`hp_regen_settled_at`): only settling does. So without a settle first, the next settle also adds the regeneration from before the save: 60 saved after 2 unsettled minutes becomes 80. The warning shows this right away, because it reports what `settle!` will really do. Call `u.settle!` before setting HP by hand. Changing the save path to move the clock was left alone, because it would change more than the console.

## Applying and removing conditions

- **Built:** effects `apply_condition` and `remove_condition`, used by the placeholder moves Venom Strike and Cleanse (Sunder Armor was removed with `sundered`). `ActionResolver` applies outcomes, with or without a battle; through the API, attacks need a battle ([battles.md](battles.md)).
- ~~Regeneration as a permanent condition granted to every user, plus a backfill~~ Replaced: basic regeneration is built into HP (see above). Whether monster spawns regenerate is still a decision.

## API

- **Built (Alice, 2026-12-24, `wip/hp-api`):** `GET /users/me` and `PATCH /users/me` include an `hp` object (`Regenerates#hp_report`, through `UserSerializer`; `SafeUserSerializer` has no HP):

  | Field (camelCase in JSON) | Meaning |
  |---|---|
  | `current`, `max` | HP as settled in this request |
  | `regenPerHour` | The rate in effect **right now**. 0 in battle, at 0 HP, at max HP and while a condition blocks regeneration, otherwise `regeneration_per_hour` |
  | `progress` | Fraction (0 to 1) towards the next point |
  | `nextChangeInSeconds` | Seconds until a running condition next ticks (with an effect) or expires, rounded up. `null` if none will |
  | `diesInSeconds` | Seconds until the running conditions take HP to 0 if nothing else happens, regeneration included, rounded up. `null` if they won't within an hour (`DEATH_FORECAST_LIMIT`), in battle and at 0 HP. A forecast: ask again after anything that changes HP or conditions. `ConditionEvaluator.preview` works it out without writing |

  The client predicts basic regeneration from `regenPerHour` and `progress`, never condition ticks, and asks again after `nextChangeInSeconds`. Seconds are relative so that client clock skew doesn't matter. Building the object writes nothing; the request has already settled the user.
- **Built (Alice, 2026-12-24, `wip/condition-display`):** the same responses include `conditions`, the user's active conditions (`HasConditions#conditions_report`), one entry per type, oldest first:

  | Field (camelCase in JSON) | Meaning |
  |---|---|
  | `key`, `name`, `harmful` | From the condition type |
  | `damageType` | The type of the damage it does (`Definition#damage_type`, taken from its effects), `healing` for one that heals, `null` if it does neither. The client colors the condition with it |
  | `stacks` | Added up over all sources, so it can be more than the type's `max_stacks` |
  | `expiresInSeconds` | The longest time left of any source, rounded up. `null` if it never expires or its clock is paused (in battle) |
  | `nextTickInSeconds` | The soonest tick of any source, rounded up. `null` if none is left or in battle |
  | `damagePerTick` | HP that tick takes, only from the sources that tick then. In battle: from all sources together in one turn. 0 if it does no damage. If a monster spawn has the same type from this battle and from outside it, this and `nextTickInSeconds` leave out the one from outside |
  | `blocksRegeneration` | Whether it stops basic regeneration |

  A stored condition whose type no longer exists is left out. Sources and tick details aren't included; add them when a screen needs them.
- `GET /users/me/condition_ticks?since=<id>` returns the tick log for the current user. It's also useful for debugging.
- `MonsterSpawnSerializer` adds `hp`, `max_hp` and `conditions`, with the same shape.
- Every endpoint evaluates first, so the numbers returned are always current.

## Tests

- **Evaluator unit tests, using `travel_to`:**
  - a single poison ticks at the right times and expires
  - regeneration caps at `max_hp`
  - two sources' poison interleave and are attributed correctly
  - evaluating twice at the same time is idempotent
  - a long absence catches up correctly
  - death at 0 HP follows whichever rule is chosen
- **Effect tests:** for `add_condition` and `remove_condition`, including stack and refresh behaviour.
- **Request tests:** `/users/me` and the tick log return conditions and `next_tick_at`.
- **Manual checks:** API calls with a test poison action, then Chrome with a phone viewport, if a client step is approved.

## Steps

Each step is one small branch off `wip/turnbased-combat` (or off the previous step), and each needs Alice's OK.

1. **Built.** **Tables and models:** `conditions`, `condition_ticks`, the condition type registry, and model validations.
2. **Built.** **Evaluator:** `ConditionEvaluator` with its unit tests. Nothing calls it yet.
3. **Regeneration and hooks:** basic regeneration is built (into HP, see above). Still to do: evaluation hooked into the current user's requests and monster spawn reads.
4. **API:** conditions and HP on `/users/me` and monster spawns, plus the tick log endpoint.
5. **Effects:** `add_condition` and `remove_condition`, and applying outcomes for out-of-battle actions. Seed a test poison and an antidote.
6. **Optional, client:** HP and conditions on the character sheet. Alice wanted the HP design settled before HP goes on the character sheet.
7. **Built.** **Cleanup:** the old `conditions` `text[]` columns are dropped (migration 707).

Battles then build on this: a move evaluates both participants first, and the battle log merges in their ticks.

## Decisions needed from Alice

1. ~~Reapplying your own condition~~ Decided: per condition type (stack, refresh or unique).
2. ~~Can conditions kill outside battle?~~ Decided (Alice, 2026-12-25): yes, with full death penalties. The lost items are deleted ([death.md](death.md)).
3. **Max HP:** keep a flat 100 for now, or derive it from Vitality and level?
4. **Regeneration:** ~~condition or part of HP~~ part of HP (decided). Still open: the rate (placeholder: full HP in 10 minutes) and whether monster spawns regenerate. Built default: no basic regeneration in battle.
5. ~~Condition definitions~~ Decided: in code, like action types.
6. **Test numbers:** placeholder poison and antidote values for development.
