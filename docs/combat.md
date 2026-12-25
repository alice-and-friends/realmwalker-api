# Combat

Status as of 2026-12-13 (branch `wip/turnbased-combat`, commit `82b56a3`).

## Branch history

Combat has been attempted three times. Each branch builds on the one before.

| Branch | Date | What it has |
|---|---|---|
| `main` (pushed) | 2025-03-29 | `BattlesController` with **create-or-resume** (`POST /battles`, which abandons stale or other ongoing battles, then finds or creates one for the player and opponent) and `GET /battles/:id` (`BattleSerializer` with `your_turn`, `next_step` and `available_actions`). Also has the `LockedTransaction` concern (row lock with a 2 s lock timeout), a `BattleTurn` model and `PlayerActionRegistry`. `BattleTurnsController#update` is an empty stub. |
| `turnbased` (pushed) | 2025-07-27 | Same create and show endpoints, a code-defined `ActionRegistry`, `Battle#handle_new_action!` storing turns in a JSON `turn_log`, `Action#resolve!` and `apply!`, a `battlesim` rake task, and controller tests. `BattlesController#submit_action` exists, but **its route is commented out** and the method refers to an undefined `action`, so it can't work as written. |
| `turnbased-take2` and `wip/turnbased-combat` (local) | 2025-08 to 2026-04 | A rewrite towards data-driven `ActionType`s and the `ActionResolver` with effects. It **removed** `BattlesController`, `BattleTurnsController`, the battle serializers, `LockedTransaction`, `battlesim.rake` and the old action tests. |

The client's battle page calls `POST /battles`, `GET /battles/:id` and `POST /battles/:id/submit_action`. The first two work on `main` and `turnbased`. None of the branches has a working `submit_action`.

## Design goals

- Turn-based. Each turn the player makes a real decision, and conditions can apply to participants.
- 1v1 for now. PvE first, with PvP supported in the protocol (no PvP UI yet). Group fights are planned.
- From the design docs: real risk, decisions that are tested, and pride in progress. Dying costs you your gear, and the monster picks it up.

## Old system (still live on every branch)

`POST /api/v1/dungeons/:id/battle` calls `Dungeon#battle_as`, which calls `BattleHelper#battle`. It computes a win chance from level, equipment and monster defense, then rolls once to pick the winner. `GET .../analyze` returns the odds. A win marks the dungeon defeated and grants xp and loot. A loss may call `User#handle_death`.

`handle_death` is worth keeping. It applies the xp penalty, handles the amulets of life and loss, moves unequipped items into the dungeon's inventory, and has a 10% chance of moving one equipped item there too.

`BattleHelper2#player_damage_formula` is an unused damage formula based on level, equipment and the weapon's ability score. It's a candidate for the new damage effect.

None of this writes `Battle` rows, so `Dungeon#defeated_by` always returns an empty list.

## New system (in progress, `wip/turnbased-combat`)

### Data

- **`ActionType`** has a `key`, `name`, and `effect_schemas` (JSONB array, read-only after create). An action is data. Examples from `db/seeds.rb`:
  - `health_potion`: `consume_item`, then `heal` (target `self_unless_specified`)
  - `basic_attack`: `damage` (bludgeoning, `specify_other`)
  - `blood_maledict`: damage to self, then damage to the target
  - `fireball`: damage to `everyone` (not implemented, so it raises)
- **`Action`**: one row per turn, with actor, target (polymorphic), `battle`, `sequence`, `input_data`, `result_data` and `executed_at`.
- **`Battle`**: `player` (User) against `opponent` (polymorphic: User or Dungeon). Has `status` (ongoing, completed, abandoned) and a `winner` column. `next_actor` alternates between the two based on the last action. It validates "one ongoing battle per player".

### Resolution pipeline

`POST /api/v1/actions` with `action_intent: { action_type_key, target_type, target_id, inventory_item_id }`. Outside battle only.

1. `ActionResolver#pre_resolve_validation!` checks target and item requirements, `ActionHelper#can_use_action_type?` (currently always true), turn order, target reachability and item ownership.
2. For each schema, `Effects::Factory.build` creates the effect, then the resolver calls `validate!` and `resolve!`.
3. Effects write results to the `ActionResolutionContext`: `emit_hp_delta` (computes capped HP, overkill and overheal), `emit_condition_delta`, `emit_inventory_transaction` and `log`.
4. `outcome_hash` returns `{ effect_resolutions: [...], logs: [...] }` in execution order.

Effects: `HealEffect` and `DamageEffect` (both a flat 10 for now) and `ConsumeItemEffect`. Targeting rules are in `Effects::TargetMethods`: self, specify, specify_other, self_unless_specified and everyone.

## Battle rounds and the battle API (built on `wip/battle-round`, 2026-12-25, migration 709)

The first playable version (Alice, 2026-12-25). It replaces the older proposals in this file for `submit_action`, and items 1, 4 and 6 of the list below.

**A round** is `battle.take_turn!(action_type_key:, turn:, inventory_item_id: nil)` (`BattleRoundResolver`), all under one lock (`ConditionLocks` order, then the battle row):

1. The player's move, through `ActionResolver#execute!`.
2. The dungeon's reply. Every dungeon uses the unarmed strike for now (Alice): the existing `basic_attack`, whose name is "Unarmed Strike".
3. One turn tick: every condition the player has, and the conditions **this battle** put on the dungeon (approach C in [conditions.md](conditions.md)).

After each step the battle ends if someone is at 0 HP.

- **Endings are placeholders.** 0 HP ends the battle as `won` (the dungeon is down, or was defeated in the meantime) or `lost` (the player is down), without rewards, `handle_death` or gear loss. If both are at 0 HP after the same step, the player wins. The dungeon stays `active` on the map with 0 HP, and `Battle.start!` refuses it.
- **Known gap:** nothing revives a player, so someone who loses stays at 0 HP and can't start another battle. Set their HP by hand until death is designed.
- **Flee** (Alice: "just end the battle in a way that observes condition transfer rules") always succeeds: the battle ends as `fled`, with no reply and no tick.
- **Unable to act** (a `prevent_action` condition): the player's only move is `skip`. The dungeon still replies and the turn ticks. `skip` is refused otherwise. **Working assumption, not Alice's decision:** this prevents fleeing too. No game condition does this at the moment. When one comes back: a condition the dungeon's reply applies already ticks at the end of that same round, so it needs two ticks to cost the player a turn.
- **Playing a turn is idempotent.** Each round is a `battle_rounds` row, unique per battle and turn number, with the events that were sent. Sending a played turn again returns those events, also for the move that ended the battle.
- **Moves are placeholders:** no gear grants any yet, so everyone has every move in `ActionTypes` that needs no item, and `health_potion` while they carry one.
- **`POST /actions` refuses a player who is in battle**, because it would skip the reply and the tick.
- Text comes from `BattleNarrator`, from the player's perspective.
- Only battles against dungeons. PvP has no rounds, and the API refuses it.

**API** (JSON keys are camelCase; only the current user's own battles, otherwise 404):

| Request | Answer |
|---|---|
| `POST /battles` `{ battle: { opponentType: "Dungeon", opponentId } }` | 201 `{ battleId }`, or 200 for the ongoing battle against the same dungeon. 409 `{ error: "already_in_battle", battleId }`. 422 `{ error: "cannot_start", reason }`: `player_down`, `opponent_down`, `opponent_defeated` or `opponent_expired` |
| `GET /battles/:id` | `{ battle }` |
| `POST /battles/:id/actions` `{ actionIntent: { actionTypeKey, inventoryItemId }, turn }` | `{ battle, events }`. 409 `{ error: "stale_turn" or "battle_ended", battle }`. 422 `{ error: "invalid_move", message }` |
| `POST /battles/:id/abandon` | `{ battle }`, also if it had already ended |

- `battle`: `id`, `status`, `endReason`, `turn` (the next one), `winner` (`player`, `opponent` or null), `player`, `opponent`, `availableActions`, `log` (`[{ turn, lines }]`).
- `player` and `opponent`: `id`, `name`, `level`, `hp`, `maxHp`, `conditions` (the same entries as in `GET /users/me`, see [conditions.md](conditions.md), plus `turnsLeft`: null if permanent), and for a dungeon `icon`, the client's icon file name without `.svg`.
- `events`: `[{ text, player: { hp, conditions }, opponent: { hp, conditions } }]`, each with the state right after it. When several conditions tick, HP is exact per event, and conditions are those after all ticks of that side.

Tests: `test/models/battle_round_test.rb`, `test/controllers/api/v1/battles_controller_test.rb`.

## What's missing or broken

1. **No way to start a fight on this branch.** Nothing creates a `Battle`, because take2 removed `BattlesController`. It exists on `main` and `turnbased` and can be ported (see below).
2. **Outcomes are never applied.** `apply_outcome!` is commented out, so HP and conditions never change and the `Action` is never saved. The controller just returns `{ success: true }`.
3. **ID type mismatch.** `actions.actor_id` and `actions.target_id` are `bigint`, but `User` and `Dungeon` IDs are UUIDs. Saving an action against either would fail.
4. **No monster turn.** `next_actor` alternates, but nothing acts for a `Dungeon`, so PvE stalls after the player's first move.
5. **Conditions are a column only.** There are no add or remove effects, no duration or stacks, and nothing ticks at turn start or end.
6. **No end-of-fight flow.** Win, death (should reuse `handle_death`), flee, timeouts for stale battles (`Battle.stale` exists but nothing uses it) and loot are all missing.
7. **Side effects during resolution.** `ConsumeItemEffect` commits its inventory transaction inside `resolve!`, even in `dry_run`, while HP changes are only proposed. Pick one model: either resolve purely and then apply, or apply inside a transaction.
8. **`everyone` targeting raises `NotImplementedError`**, which breaks the seeded `fireball`.
9. **Smaller issues:**
   - `Battle#must_fight_one_battle_at_a_time` passes an ID to a polymorphic `where(opponent:)`.
   - `ActionsController` error messages say "Battle not found" for targets and items.
   - `find_target` calls `constantize` on a client-supplied type.
   - `Monster has_many :battles`, but `battles` has no `monster_id`.
   - `ActionResolver#pre_resolve_validation` (non-bang, unused) requires a missing `policies/action_access_policy`.
10. **Tests:**
    - `action_resolver_test` expects `outcome[:inventory_transactions]`, which no longer exists, and expects HP to change, which never happens.
    - `battle_test` is fully commented out.

## Instance model (current)

Each `Battle` is exactly two participants, so every player gets their own fight record. **But HP and conditions are stored on the shared `User` and `Dungeon` rows.** A dungeon is a single shared object on the map, so two players fighting the same monster would share its HP. Nothing prevents or coordinates that. The `Battle` model has no concept of sides or more than two combatants.

## Suggested approach (proposal, not agreed yet)

1. **Make per-battle state explicit.** Add a `battle_combatants` table with battle, entity (polymorphic, UUID), side, HP, max HP, conditions (JSONB with durations) and initiative/order.
   - Copy stats in when the fight starts. Write HP and outcomes back when it ends.
   - This makes the instance model a deliberate choice. Per-player monster copies are the simplest option. A shared world boss can still be built on the same table.
   - Groups become extra rows rather than a redesign.
2. **Turn loop on the server.**
   - Lock the battle row (`with_lock`).
   - Resolve the action, apply the results to the combatants and save the `Action` with a `sequence` number, all in one transaction.
   - Advance to the next combatant using an ordered list instead of `next_actor` alternation.
3. **Monster turns.** After the player's action, if the next combatant is AI-controlled, choose its action (start with a weighted list from `ActionType`) and resolve it in the same request. Return both turns' results.
4. **Conditions** as effects (`add_condition`, `remove_condition`) plus tick hooks at turn start and end (poison damage, stun skips the turn). Count durations in turns.
5. **End of fight.** When a side reaches 0 HP: set `winner` and `completed`. On a player win, give xp and loot. On a player loss, call `handle_death(dungeon)` so the monster keeps the gear. Fleeing is an action. A cron job abandons stale battles.
6. **Transport.** Keep REST for submitting actions (fine for PvE). For PvP, add a per-battle Action Cable channel that broadcasts each resolved action. Redis already backs Action Cable in production. Use the action `sequence` so clients can catch up after reconnecting.
7. **Determinism.** The resolver already accepts an `rng_seed`. Store the seed on the action so fights can be replayed and tested.

### Port, don't rewrite

The earlier branches already contain working pieces that take2 dropped. Bring them forward onto the take2 line rather than writing them again:
- `BattlesController#create` and `#show` (create-or-resume), with `User#abandon_ongoing_battles!` and `User#abandon_stale_battles!`
- `LockedTransaction`, for step 2 of the approach above
- `BattleSerializer`, with `your_turn` and `next_step`, which the client already understands
- The `battlesim` rake task and the `battles_controller_test`, adapted to the new resolver

Then add `POST /battles/:id/submit_action` as a thin wrapper around `ActionResolver`, which matches what the client already calls. Retire `/actions` as a battle entry point, or keep it for out-of-combat actions such as drinking a potion on the map.

Use the `actions` table instead of turnbased's JSON `turn_log`. It keeps the audit trail queryable and gives you the `sequence` for reconnects.

Suggested order:
1. Fix the ID types.
2. Port create and show battle, `LockedTransaction` and the serializer.
3. Add `submit_action` with apply-outcome.
4. Add `battle_combatants`.
5. Add the monster turn.
6. Add end of fight.
7. Add conditions.
8. Add Action Cable for PvP.
