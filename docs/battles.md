# Battle rounds and the battle API

Built on `wip/battle-round`, 2026-12-25, migration 709.

The first playable version (Alice, 2026-12-25). Background and design decisions are in [combat.md](combat.md). Where the two differ, this file describes the code: battles can be started, moves change HP and conditions, the dungeon replies, conditions tick, and battles end, so most of "What's missing or broken" and the `submit_action` proposals there are out of date. `POST /actions` no longer takes a `battle_id`.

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
