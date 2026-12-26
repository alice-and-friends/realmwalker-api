# Battle rounds and the battle API

Built on `wip/battle-round`, 2026-12-25, migration 709.

The first playable version (Alice, 2026-12-25). Background and design decisions are in [combat.md](combat.md). Where the two differ, this file describes the code: battles can be started, moves change HP and conditions, the dungeon replies, conditions tick, and battles end, so most of "What's missing or broken" and the `submit_action` proposals there are out of date. `POST /actions` no longer takes a `battle_id`.

**A round** is `battle.take_turn!(action_type_key:, turn:, inventory_item_id: nil)` (`BattleRoundResolver`), all under one lock (`ConditionLocks` order, then the battle row):

1. The player's move, through `ActionResolver#execute!`.
2. The dungeon's reply. Every dungeon uses the unarmed strike for now (Alice): the existing `basic_attack`, whose name is "Unarmed Strike".
3. One turn tick: every condition the player has, and the conditions **this battle** put on the dungeon (approach C in [conditions.md](conditions.md)). They tick one at a time, both sides in one queue: **first applied, first to tick** (`applied_at`, then id; Alice, 2026-12-25). Reapplying a condition adds stacks but keeps its place, and all its stacks tick as one. A condition wears off right after its last tick. When the battle is decided, what is left in the queue doesn't tick or use up a turn.

The battle ends as soon as someone is at 0 HP, see the outcome rule below.

- **The outcome is evaluated between every effect** (Alice, 2026-12-25). The first side at 0 HP decides the battle there and then, and nothing after that runs: not the rest of the same move, the reply, the remaining ticks, or what a condition does when it wears off. So if Blood Maledict's cost kills you, it never hits; if your older poison finishes the monster, its poison on you doesn't tick. The rule is in one place, `Effects.run`, which every move, reply and tick goes through. An effect has one recipient, so both sides can't go down together. **A future effect that hits both sides at once would need its own answer to who wins.**
  - **Effect order is part of a move's design.** A hit that kills ends the fight before a heal listed after it. This differs from the old `turnbased` branch, where only the *actor's* death stopped the rest of a move (`Action#apply_hp_deltas!`), so a self-heal after a killing blow still landed. The commented-out Vampiric Bite (damage, then heal, then bleeding) relied on that order.
  - **Known gap:** when a move removes a condition (Cleanse), the condition's `on_expire` effects run without knowing the battle's sides, so they wouldn't stop between effects. No condition has `on_expire` effects today.
- **Endings.** 0 HP ends the battle as `won` (the dungeon is down, or was defeated in the meantime) or `lost` (the player is down). (If both are at 0 HP anyway, because someone set it by hand, the player wins, but dies too.) A player at 0 HP dies with the usual penalties ([death.md](death.md)).
- **XP for a win: everyone who helped gets the full XP** (Alice, 2026-12-26), in `BattleRewards`, the only place with the rule. It is `Monster#xp` through `User#gains_or_loses_xp` (with the XP bonus of gear, up to the XP limit), the same as in the old one-roll battle. A player gets it if their battle ends as `won` (so they were still in it when the dungeon was defeated), they are alive, and they did damage to the dungeon during that battle, with a move or a condition of theirs. That includes the ticks, during the battle, of poison they gave it before. A win without any damage gives 0 XP. Whoever fled before the defeat gets nothing; after it, any move wins, fleeing too. `Battle#end!` pays under the player's lock, once per battle, and stores it in `battles.rewards` (migration 710). **No loot yet.**
- **A dungeon at 0 HP is `defeated`**, never `active`, whatever took it there: a move, a battle turn's tick, or a tick by time when it is settled. `HpLedger#apply!` does it in the transaction that writes the HP, through `Dungeon#defeated!`, the same as a win in the old one-roll battle. So it can be searched, and `Battle.start!` and `POST /dungeons/:id/battle` refuse it. Other players still in battle with it win on their next move. A validation refuses an active dungeon at 0 HP, but `update_columns` and SQL skip it.
- **A dungeon expires on time, also during a battle** (Alice, 2026-12-26): it leaves the map and nobody new can fight it, but whoever is fighting it plays on. If one of them wins, it becomes `defeated` and is a battle site for 2 days from then, with the usual search rules (`Dungeon#defeated_by_win!`, only called by `Battle#end!`). This holds however it expired: planned before or during the battle, or driven away by a boss within 500 metres. So a site can appear near a new boss. Two exceptions: a dungeon that had been defeated before stays gone, and so does one that goes down without a won battle, e.g. by poison. After losing, fleeing or a timeout it stays `expired`. `DungeonDestroyWorker` doesn't delete a dungeon while someone fights it.
- **Flee** (Alice: "just end the battle in a way that observes condition transfer rules") always succeeds: the battle ends as `fled`, with no reply and no tick.
- **Unable to act** (a `prevent_action` condition): the player's only move is `skip`. The dungeon still replies and the turn ticks. `skip` is refused otherwise. **Working assumption, not Alice's decision:** this prevents fleeing too. No game condition does this at the moment. When one comes back: a condition the dungeon's reply applies already ticks at the end of that same round, so it needs two ticks to cost the player a turn.
- **Playing a turn is idempotent.** Each round is a `battle_rounds` row, unique per battle and turn number, with the events that were sent. Sending a played turn again returns those events, also for the move that ended the battle.
- **Every answer shows one moment.** `BattlesController#current_report` reads the battle and both sides under the lock a round takes, so requests that arrive at the same time never mix the state before and after a round. `ConditionLocks` also clears the request's query cache once it has its locks: what was read before waiting can be outdated.
- **Moves are placeholders:** no gear grants any yet, so everyone has every move in `ActionTypes` that needs no item, and `health_potion` while they carry one.
- **`POST /actions` is only for what players do to themselves outside battle**, like Health Potion and Cleanse. It refuses every action with an enemy as its target (`ActionTypes::Definition#hostile?`), against dungeons and players alike (Alice, 2026-12-26): nothing would hit back, and a condition put on a dungeon that way would tick by the clock and outlast every battle. The answer is 422 `{ success: false, error: "not_in_battle", message }`, and `GET /actions` leaves those actions out. It also refuses a player who is in battle, because it would skip the reply and the tick. `ActionResolver` itself still allows attacks without a battle, for tests and the console.
- Text comes from `BattleNarrator`, from the player's perspective.
- Only battles against dungeons. PvP has no rounds, and the API refuses it.

**Leaving from outside the battle** (Alice, 2026-12-26): a broken battle must not keep a player stuck, and leaving must never be better than fleeing. `BattleEscape` does it for `POST /battles/:id/abandon` and for the timeout, under the locks a round takes:

1. The normal `flee`, with the rules above: HP as it is, no XP or loot, the dungeon stays, conditions are carried over. At 0 HP it is `lost`, and if someone else has defeated the dungeon it is `won`, as with any move. Unlike the move, a `prevent_action` condition doesn't stop it (no game condition does that at the moment).
2. If that raises, `Battle#end!` without a round (`abandoned`). Also when the dungeon is gone.
3. If that raises too, the battle is only marked as ended (`abandoned`), and the rest is repaired piece by piece: conditions, clocks, a death at 0 HP. A condition that can't be saved stays paused, so it does nothing on the map. (Broken values don't get this far, see [conditions.md](conditions.md).)

Each failed step is undone (savepoint) and logged as an error with the battle, the user and the exception. A temporary database error (deadlock, timeout) rolls everything back instead.

**Timeout:** a battle without a played turn for 60 minutes (`Battle::TIMEOUT`, `Battle.stale`) ends the same way, with `timed_out` as the reason. The time counts from the start or the last played turn; looking at the battle doesn't extend it. `BattleTimeoutWorker` checks every 5 minutes, so it ends after 60 to 65 minutes. Until then a late move still counts, after that it gets a 409 `battle_ended`. Also, `POST /battles` checks the battle that is in the way. As after fleeing, the player's conditions then run by the clock again, also if they aren't playing.

**API** (JSON keys are camelCase; only the current user's own battles, otherwise 404):

| Request | Answer |
|---|---|
| `POST /battles` `{ battle: { opponentType: "Dungeon", opponentId } }` | 201 `{ battleId }`, or 200 for the ongoing battle against the same dungeon. 409 `{ error: "already_in_battle", battleId }`. 422 `{ error: "cannot_start", reason }`: `player_down`, `opponent_down`, `opponent_defeated` or `opponent_expired`. While dead: 409 `{ error: "player_dead", death }` ([death.md](death.md)) |
| `GET /battles/:id` | `{ battle }` |
| `POST /battles/:id/actions` `{ actionIntent: { actionTypeKey, inventoryItemId }, turn }` | `{ battle, events }`. 409 `{ error: "stale_turn" or "battle_ended", battle }`. 422 `{ error: "invalid_move", message }` |
| `POST /battles/:id/abandon` | Leaves the battle from outside it, see below: `{ battle }`, also if it had already ended. If the report can't be built: `{ ended: true, battleId }`. Always 200, except for a temporary database error (try again) |

- `GET /users/me` (and the other answers with the same user) has `battle`: null, or the ongoing battle as `{ id, opponentType, opponentId, opponentName, opponentIcon }`, so the client can offer to continue or abandon it before loading it. `opponentType` is `dungeon` or `user` (`POST /battles` takes `Dungeon`), `opponentId` is the dungeon's id, the same as on the map, and `opponentIcon` is as in the battle below, null for a player. If the opponent can't be read, everything but `id` is null and the error is logged. A death in battle ends it, so a dead player normally has `battle: null` and `dead: true`. In PvP each player sees the other, but `GET /battles/:id` and `abandon` are only for the one who started it, for now.
- `battle` in the table: `id`, `status`, `endReason`, `endedAt` (null while ongoing), `turn` (the next one), `winner` (`player`, `opponent` or null), `death` (what it cost the player, or null, see [death.md](death.md)), `rewards` (`{ xpGained, levelBefore, levelAfter }`, or null if it isn't won, or was won before 2026-12-26), `player`, `opponent`, `availableActions`, `log` (`[{ turn, lines }]`).
- `player` and `opponent`: `id`, `name`, `level`, `hp`, `maxHp`, `conditions` (the same entries as in `GET /users/me`, see [conditions.md](conditions.md), plus `turnsLeft`: null if permanent), and for a dungeon `icon`, the client's icon file name without `.svg`.
- `events`: `[{ text, player: { hp, conditions }, opponent: { hp, conditions } }]`, each with the state right after it, also for each condition that ticks.

Tests: `test/models/battle_round_test.rb`, `test/controllers/api/v1/battles_controller_test.rb`.

## To do

- **Overkill and overheal in battle events.** They are computed (`HpLedger#change`) and stored in `actions.result_data` and `condition_ticks`, but the round's events and texts leave them out.
- **Narrator in the style of the old one.** `Action#to_log_message` on the `turnbased` branch renders from any viewer's perspective ("John loses 7 hitpoints due to your attack. (3 overkill)"). `BattleNarrator` only knows the player's. Alice wants to keep it in some version, perhaps in the client (2026-12-25). For that, each event needs its facts next to `text` (who, whom, amount, damage type, overkill, condition), stored with the round so that earlier turns are never interpreted again.
  The old one is the spec for how the log should look and feel, but the code can be written from scratch (Alice, 2026-12-25). Its wording:
  - You are hit: "You lose 7 hitpoints due to an attack by Jane."
  - You hit: "John loses 7 hitpoints due to your attack."
  - You watch: "John loses 7 hitpoints due to an attack by Jane."
  - You hurt yourself: "You lose 7 hitpoints due to your own attack."
  - Overkill is added at the end: "(3 overkill)". If you die, the last line is "You are dead."
