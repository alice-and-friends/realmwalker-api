# Conditions and HP: implementation plan

Status (2026-12-13): **steps 1, 2 and the effects part of step 5 are built** on `wip/turnbased-combat`, approved by Alice. Conditions now run on the effects engine (see [effects.md](effects.md), migration 705). There are no controllers, routes or serializers for conditions yet, because Alice wants to try it in the Rails console first. The other steps need her OK.

Alice proposed this as the first piece of work: build a really good condition system and HP, and postpone battles. Design background is in [combat.md](combat.md), under "Design input from Alice" and "Conditions".

**What was built, and the defaults chosen for open decisions** (simple and reversible, flagged for Alice):
- `Condition`, `ConditionTick`, `ConditionTypes` (in code, with effects by trigger: `poison` 3 damage per stack every 60 s for 10 min, stacks to 5; `regeneration` +1 HP every 60 s, permanent; `sundered` −2 defence per stack; `stunned` can't act; **placeholder numbers**), the `HasConditions` concern on `User` and `Dungeon`, and `ConditionEvaluator`. Migrations 702, 703, 705.
- API: `apply_condition!(key, source:, source_action:, stacks:, now:, **overrides)`, `remove_condition!(key, source: :any)`, `evaluate_conditions!(now:)`, `condition_modifier(stat)`, `can_act?`, `affected_by?(key)`, `condition_instances`, `condition_ticks`.
- **Stacking is decided per condition type** (Alice): `stack`, `refresh` or `unique`. See effects.md.
- **0 HP is only reported** (`Result#reached_zero`, plus overkill on the tick). Nothing dies.
- Regeneration is **not** given to anyone automatically yet. That's step 3.
- The association is called `condition_instances` because the old `conditions` `text[]` column still exists (step 7).

## In battle: the clock pauses, one turn = one tick (Alice, 2026-12-13, built)

This replaces the earlier leaning that conditions tick by real time during battle.

- When a player enters battle, their condition clock **pauses**. Each battle turn applies **one tick** of every paused condition (poison −5, regeneration +1, ...), logged with `trigger: 'turn'`. A condition with N ticks lasts N turns in battle.
- When the battle ends, the clock **resumes**. Ticks used up by turns stay used up, and the time left until the next tick is kept (everything ahead is pushed back by the time spent paused).
- Conditions applied during battle start paused.
- **AFK exploit:** a poisoned player could otherwise hide in a battle. So the battle gets a **turn timer**: a skipped turn still counts as a tick, and after a few skipped turns the player is dropped from the battle. The timer is battle work. The condition model already supports it: the battle calls `tick_conditions_for_turn!` for a skipped turn too, and `resume_conditions!` when it drops the player.
- Built (migration `703_add_condition_pausing`): `pause_conditions!`, `resume_conditions!`, `tick_conditions_for_turn!`, `conditions_paused?`, a `conditions_paused_at` column on `users` and `realm_locations`, `paused_at` on `conditions`, and `trigger` on `condition_ticks`. Tests are in `test/services/condition_pausing_test.rb`.
- **For the battle work:**
  - Every way a battle ends must call `resume_conditions!`: won, died, fled, abandoned, or dropped by the turn timer. The existing abandon code on `main` and `turnbased` (`User#abandon_ongoing_battles!` and `#abandon_stale_battles!`, using `Battle.stale` = ongoing and not updated for 1 hour) uses `update_all`, which skips this. It has to resume the player's conditions when it's ported. It also only runs when the player starts a new battle, so a cron job may be needed.
  - **Open:** does a dungeon's clock pause too? With several players fighting it, "one tick per monster turn" would make poison on a shared monster tick once per turn in every battle, so faster with more players (the earlier shared-monster concern). The alternative is to keep dungeons on real time.
  - **Open:** turn timer length and the number of skipped turns before a player is dropped (tuning parameters).

## What's already decided

- HP belongs to players (`users`) and dungeons (`realm_locations`) and carries over between fights. Both tables already have `hp`, `max_hp` and a `conditions` `text[]` column, which nothing uses.
- HP regeneration is a permanent condition (direction, not final).
- Conditions are time-based and evaluated lazily from timestamps outside battle. In battle the clock pauses and each turn is one tick (see above).
- Each condition instance has a source (the caster), so ticks can be attributed.
- Every tick produces a log entry, which a battle log can show later.
- The model must leave room for per-turn effects such as stun later. They aren't built now.
- Outside battle, this is infrastructure only. No specific out-of-battle conditions are being designed.

## Data model

**`conditions`**: one row per active condition instance.

| Column | Notes |
|---|---|
| `subject_type`, `subject_id` (uuid) | Who has the condition: `User` or `Dungeon` |
| `key` | Condition type, e.g. `poison`, `regeneration` |
| `source_type`, `source_id` (uuid, nullable) | Who caused it. Null for innate conditions such as regeneration |
| `source_action_id` (nullable) | The action that applied it, when there is one |
| `tick_interval_seconds` | Time between ticks |
| `stacks` | Defaults to 1. Every effect amount is multiplied by it. Capped by the type's `max_stacks` |
| `applied_at`, `last_ticked_at`, `expires_at` (nullable) | A null `expires_at` means permanent |
| `next_tick_at` | Indexed. Lets a single query find whatever is due |
| `timing` | `time` now. `turn` is reserved for stun-style effects later |

**`condition_ticks`**: the tick log, append only.

One row per effect result: `condition_id`, subject, source, `key`, `due_at` (when the tick was due, not when it was noticed), `event` (tick, apply, expire, remove), `trigger` (time or turn), `effect_type`, `result` (the effect result hash), `hp_before`, `hp_delta` (what was actually applied after capping), `hp_after`, `overkill`/`overheal`. Battles can later show ticks on their participants from this table, or copy them into their own log.

**Condition types**: a registry in code (`ConditionTypes`): name, tick interval, duration, stacking rule, max stacks, whether it's harmful, and effects by trigger.

The unused `conditions` `text[]` columns on `users` and `realm_locations` would be dropped once the new table is in use.

## Evaluation

`ConditionEvaluator.evaluate!(subject, now: Time.current)`:

1. Lock the subject row.
2. Find its instances with `next_tick_at <= now`. If there are none, stop. This is the common, cheap case.
3. Apply due ticks **in time order across all instances**, so Alice's and Bob's poison interleave correctly with regeneration. Clamp HP between 0 and `max_hp`. Write a `condition_ticks` row for each tick that changed something. Regeneration ticks at full HP aren't logged, so the log isn't spammed. Regeneration doesn't revive: at 0 HP its ticks do nothing and aren't logged (Alice, 2026-12-13).
4. Advance `last_ticked_at` and `next_tick_at`. Delete or close instances past `expires_at`.
5. If HP reaches 0, apply the death rule. That rule is still a decision for Alice.

Evaluating twice for the same `now` must change nothing (idempotent). A player who comes back after days away can have thousands of due ticks. While no cap or death is reached, ticks are summed in bulk, and only the moments when capping matters are stepped through. There's a hard limit as a safety net.

**When it runs (entry points):**

- **Current user, on every API request:** after `authorize` in `ApiController`. This is one indexed query when nothing is due.
- **Dungeons, when read:** in `GET /dungeons/:id`, and for map markers in `GET /home`, only for dungeons that have due conditions.
- **Battle moves, later:** inside the battle lock, at the start of each move.
- **No background job for now.** One can be added later if something must happen with nobody looking.

## Applying and removing conditions

- **Built:** effects `apply_condition` and `remove_condition`, used by the placeholder moves Venom Strike, Sunder Armor and Cleanse. `POST /actions` now applies outcomes, with or without a battle.
- Regeneration: every user gets a permanent `regeneration` instance on creation, and a migration backfills existing users. Whether dungeons get one is a decision.

## API

- `GET /users/me` adds `hp`, `max_hp` and `conditions: [{ id, key, name, source: { type, id, name }, stacks, hp_per_tick, tick_interval_seconds, next_tick_at, expires_at }]`. The client can show a "next tick in 0:42" countdown from `next_tick_at`.
- `GET /users/me/condition_ticks?since=<id>` returns the tick log for the current user. It's also useful for debugging.
- `DungeonSerializer` adds `hp`, `max_hp` and `conditions`, with the same shape.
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
3. **Regeneration and hooks:** the regeneration condition for users (plus backfill), and evaluation hooked into the current user's requests and dungeon reads.
4. **API:** conditions and HP on `/users/me` and dungeons, plus the tick log endpoint.
5. **Effects:** `add_condition` and `remove_condition`, and applying outcomes for out-of-battle actions. Seed a test poison and an antidote.
6. **Optional, client:** HP and conditions on the character sheet. Alice wanted the HP design settled before HP goes on the character sheet.
7. **Cleanup:** drop the old `conditions` `text[]` columns.

Battles then build on this: a move evaluates both participants first, and the battle log merges in their ticks.

## Decisions needed from Alice

1. ~~Reapplying your own condition~~ Decided: per condition type (stack, refresh or unique).
2. **Can conditions kill outside battle?** If poison takes a player to 0 HP on the map, do they die? `handle_death` without a dungeon destroys unequipped items. Alternatively, HP could stop at 1 outside battle. *Built default: HP stops at 0 and it's reported. Nothing dies.*
3. **Max HP:** keep a flat 100 for now, or derive it from Vitality and level?
4. **Regeneration:** its rate (for example "full HP in 8 hours"), whether dungeons regenerate, and whether it keeps running during battle. If time-based applies everywhere, it does.
5. ~~Condition definitions~~ Decided: in code, like action types.
6. **Test numbers:** placeholder poison and antidote values for development.
