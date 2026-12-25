# Death and respawning

Built on `wip/death-respawn`, 2026-12-25, no migration. Code: `app/models/concerns/mortal.rb`.

Inspired by Tibia (Alice): you die, you pay for it, you acknowledge it in a dialog, and you come back with full HP.

## Rules

- **Dead means 0 HP outside battle.** Nothing regenerates or heals at 0 HP, so a dead player stays dead until they respawn. During a battle, a player at 0 HP is dead once the battle ends, which happens in the same round.
- **Dying in battle** applies `User#handle_death(dungeon)`: xp loss, lost items go to the dungeon, the amulets of life and loss work as before. This happens in `Battle#end!`, whatever the reason the battle ended. Whoever reaches 0 HP first loses, so you never die in a battle you win ([battles.md](battles.md)).
- **Dying outside battle** (e.g. poison on the map) costs the same (Alice, 2026-12-25). There is no dungeon to hold the lost items, so they are **deleted**. To change that: `Mortal::PENALTIES_OUTSIDE_BATTLE`.
- **Respawning** gives full HP, restarts regeneration and clears harmful conditions (Alice, 2026-12-25). To change that: `Mortal::RESPAWN_CLEARS_HARMFUL_CONDITIONS`.
- **Not decided:** a dead player can still trade, search and collect. They can't start a battle or use actions.

## Once per death

`HpLedger#apply!` writes every HP change, so that is where a death outside battle is noticed: HP went from above 0 to 0, under the player's lock. Someone already at 0 can't die again, and a rolled back change takes the penalty back with it. Setting HP by hand (`update_columns`) kills nobody: the player counts as dead, without penalties. (If they had died before and were brought back by hand instead of respawning, `/users/me` shows that older death.)

In battle, a played turn is stored (`battle_rounds`), so sending the losing turn again changes nothing.

Each death is a row in `actions` with the key `death` (`Action::DEATH`): the player as actor, the dungeon as target, and what it cost in `result_data`. It is not in `ActionTypes`, so nobody can choose it. Respawning adds `respawned_at`.

## API

| Request | Answer |
|---|---|
| `GET /users/me` | `dead` (true or false) and `death` (what it cost, null while alive or if HP was set to 0 by hand) |
| `POST /users/me/respawn` | The user, as in `GET /users/me`. Changes nothing for someone alive. 409 `{ error: "in_battle" }` during a battle |
| Battle JSON (`docs/battles.md`) | `battle.death`: what the player's death in that battle cost, null if they survived |

`death`: `{ xpLost, levelBefore, levelAfter, itemsLost: [{ name, quantity }], amuletUsed, diedAt }`. `amuletUsed` is `"Amulet of Life"`, `"Amulet of Loss"` or null.

Tests: `test/models/mortal_test.rb`, `test/models/battle_round_test.rb`, and the battles and users controller tests.
