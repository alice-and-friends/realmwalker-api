# Death and respawning

Built on `wip/death-respawn`, 2026-12-25, no migration. Code: `app/models/concerns/mortal.rb`.

Inspired by Tibia (Alice): you die, you pay for it, you acknowledge it in a dialog, and you come back with full HP.

## Rules

- **Dead means 0 HP outside battle.** Nothing regenerates or heals at 0 HP, so a dead player stays dead until they respawn. During a battle, a player at 0 HP is dead once the battle ends, which happens in the same round.
- **Dying in battle** applies `User#handle_death(monster_spawn)`: xp loss, lost items go to the monster spawn (which gets an inventory if it has none; if they can't be moved, the death is rolled back, so what is listed as lost is really gone), the amulets of life and loss work as before. This happens in `Battle#end!`, whatever the reason the battle ended. Whoever reaches 0 HP first loses, so you never die in a battle you win ([battles.md](battles.md)).
- **Dying outside battle** (e.g. poison on the map) costs the same (Alice, 2026-12-25). There is no monster spawn to hold the lost items, so they are **deleted**. To change that: `Mortal::PENALTIES_OUTSIDE_BATTLE`.
- **Respawning** gives full HP, restarts regeneration and clears harmful conditions (Alice, 2026-12-25). To change that: `Mortal::RESPAWN_CLEARS_HARMFUL_CONDITIONS`.
- **Respawn first** (Alice, 2026-12-25): a dead player can look around, but can't change anything in the game until they respawn. See below.

## Once per death

`HpLedger#apply!` writes every HP change, so that is where a death outside battle is noticed: HP went from above 0 to 0, under the player's lock. Someone already at 0 can't die again, and a rolled back change takes the penalty back with it. Setting HP by hand (`update_columns`) kills nobody: the player counts as dead, without penalties. (If they had died before and were brought back by hand instead of respawning, `/users/me` shows that older death.)

In battle, a played turn is stored (`battle_rounds`), so sending the losing turn again changes nothing.

Each death is a row in `actions` with the key `death` (`Action::DEATH`): the player as actor, the monster spawn as target, and what it cost in `result_data`. It is not in `ActionTypes`, so nobody can choose it. Respawning adds `respawned_at`.

## What a dead player can't do

Every API request that isn't a read (GET) answers 409 `{ error: "player_dead", death }` while the player is dead (`death` as in `GET /users/me`, so the client can open the death dialog directly). This is on by default in `ApiController` (`LivingPlayerRequired`), right after settling the player and before the endpoint looks up or changes anything. A controller opts an action out with `allow_while_dead`. Open while dead:

| Request | Why |
|---|---|
| `POST /users/me/respawn` | The way back |
| `PATCH /users/me`, `PATCH /users/me/preferences` | Display name and settings, not gameplay |
| `POST /battles/:id/actions`, `POST /battles/:id/abandon` | Dying ends the battle, so they change nothing. Sending the losing move again must still return the stored result, with the death |

The player is settled first, in the same request. So if you flee poisoned at 1 HP and the poison kills you on the loot screen, "collect" applies the death with its penalties and is refused, even if the client doesn't know about the death yet (Alice, 2026-12-25).

A player at 0 HP in an ongoing battle isn't dead yet, so the battle can always be finished.

**Adding a write endpoint:** it is locked while dead unless you opt it out. Either way, add it to the lists in `test/controllers/api/v1/dead_player_lockdown_test.rb`, which fails for any write route it doesn't know.

GET requests stay open, also the few that write bookkeeping (e.g. `GET /home` spawns monster spawns around the player).

## API

| Request | Answer |
|---|---|
| `GET /users/me` | `dead` (true or false) and `death` (what it cost, null while alive or if HP was set to 0 by hand) |
| `POST /users/me/respawn` | The user, as in `GET /users/me`. Changes nothing for someone alive. 409 `{ error: "in_battle" }` during a battle |
| Battle JSON (`docs/battles.md`) | `battle.death`: what the player's death in that battle cost, null if they survived |

`death`: `{ xpLost, levelBefore, levelAfter, itemsLost: [{ name, quantity, text }], amuletUsed, diedAt }`. `text` is what to show, such as `"3 Small Emeralds"` `"an Opal"` or `"2 pairs of Leather Boots"` (`Item.quantity_text`). `amuletUsed` is `"Amulet of Life"`, `"Amulet of Loss"` or null.

Tests: `test/controllers/api/v1/dead_player_lockdown_test.rb`, `test/models/mortal_test.rb`, `test/models/battle_round_test.rb`, and the battles and users controller tests.
