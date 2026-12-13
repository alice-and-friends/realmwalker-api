# Conditions and HP: implementation plan

Status (2026-12-13): **steps 1 and 2 are built** on `wip/turnbased-combat` (local, not pushed), approved by Alice: the tables, models, condition types, evaluator and tests. There are no controllers, routes or serializers yet, because Alice wants to try it in the Rails console first. The other steps need her OK.

Alice proposed this as the first piece of work: build a really good condition system and HP, and postpone battles. Design background is in [combat.md](combat.md), under "Design input from Alice" and "Conditions".

**What was built, and the defaults chosen for open decisions** (simple and reversible, flagged for Alice):
- `Condition`, `ConditionTick`, `ConditionTypes` (in code: `poison` −5 HP every 60 s for 10 min, `regeneration` +1 HP every 60 s, permanent; **placeholder numbers**), the `HasConditions` concern on `User` and `Dungeon`, and `ConditionEvaluator`. Migration `702_create_conditions`.
- API: `apply_condition!(key, source:, now:, **overrides)`, `remove_condition!(key, source: :any)`, `evaluate_conditions!(now:)`, `affected_by?(key)`, `condition_instances`, `condition_ticks`.
- **Reapplying from the same source refreshes** (new duration and values, stacks stay 1). Different sources get separate instances.
- **0 HP is only reported** (`Result#reached_zero`, plus overkill on the tick). Nothing dies.
- Regeneration is **not** given to anyone automatically yet. That's step 3.
- The association is called `condition_instances` because the old `conditions` `text[]` column still exists (step 7).

## What's already decided

- HP belongs to players (`users`) and dungeons (`realm_locations`) and carries over between fights. Both tables already have `hp`, `max_hp` and a `conditions` `text[]` column, which nothing uses.
- HP regeneration is a permanent condition (direction, not final).
- Conditions are time-based and evaluated lazily from timestamps, in and out of battle.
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
| `hp_per_tick` | Signed: negative for poison, positive for regeneration |
| `tick_interval_seconds` | Time between ticks |
| `stacks` | Defaults to 1. Its meaning depends on the stack-or-refresh decision |
| `applied_at`, `last_ticked_at`, `expires_at` (nullable) | A null `expires_at` means permanent |
| `next_tick_at` | Indexed. Lets a single query find whatever is due |
| `timing` | `time` now. `turn` is reserved for stun-style effects later |

**`condition_ticks`**: the tick log, append only.

`condition_id`, subject, source, `key`, `due_at` (when the tick was due, not when it was noticed), `hp_before`, `hp_delta` (what was actually applied after capping), `hp_after`, `overkill`/`overheal`. Battles can later show ticks on their participants from this table, or copy them into their own log.

**Condition types**: a small registry of definitions (key, name, default rate and interval, stacking rule, whether it's harmful). Open question: code or seeded data. See Decisions.

The unused `conditions` `text[]` columns on `users` and `realm_locations` would be dropped once the new table is in use.

## Evaluation

`ConditionEvaluator.evaluate!(subject, now: Time.current)`:

1. Lock the subject row.
2. Find its instances with `next_tick_at <= now`. If there are none, stop. This is the common, cheap case.
3. Apply due ticks **in time order across all instances**, so Alice's and Bob's poison interleave correctly with regeneration. Clamp HP between 0 and `max_hp`. Write a `condition_ticks` row for each tick that changed something. Regeneration ticks at full HP aren't logged, so the log isn't spammed.
4. Advance `last_ticked_at` and `next_tick_at`. Delete or close instances past `expires_at`.
5. If HP reaches 0, apply the death rule. That rule is still a decision for Alice.

Evaluating twice for the same `now` must change nothing (idempotent). A player who comes back after days away can have thousands of due ticks. While no cap or death is reached, ticks are summed in bulk, and only the moments when capping matters are stepped through. There's a hard limit as a safety net.

**When it runs (entry points):**

- **Current user, on every API request:** after `authorize` in `ApiController`. This is one indexed query when nothing is due.
- **Dungeons, when read:** in `GET /dungeons/:id`, and for map markers in `GET /home`, only for dungeons that have due conditions.
- **Battle moves, later:** inside the battle lock, at the start of each move.
- **No background job for now.** One can be added later if something must happen with nobody looking.

## Applying and removing conditions

- New resolver effects `add_condition` and `remove_condition`, validated through `effect_schemas` like the existing effects. The commented-out `vampiric_bite` and `cure_poison` already sketch this shape.
- Out-of-battle actions (`POST /actions` without `battle_id`) need `apply_outcome!` to work. That makes potions, antidotes and a test poison usable without battles.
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

1. **Reapplying your own condition:** does it stack (stronger, or a second instance) or refresh the duration? Different casters always get separate instances. *Built default: refresh.*
2. **Can conditions kill outside battle?** If poison takes a player to 0 HP on the map, do they die? `handle_death` without a dungeon destroys unequipped items. Alternatively, HP could stop at 1 outside battle. *Built default: HP stops at 0 and it's reported. Nothing dies.*
3. **Max HP:** keep a flat 100 for now, or derive it from Vitality and level?
4. **Regeneration:** its rate (for example "full HP in 8 hours"), whether dungeons regenerate, and whether it keeps running during battle. If time-based applies everywhere, it does.
5. **Condition definitions:** in code (simple, versioned) or seeded data like `ActionType` (editable without deploys)? *Built default: code.*
6. **Test numbers:** placeholder poison and antidote values for development.
