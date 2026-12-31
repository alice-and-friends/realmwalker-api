# Battle rounds and the battle API

Built on `wip/battle-round`, 2026-12-25, migration 709.

The first playable version (Alice, 2026-12-25). Background and design decisions are in [combat.md](combat.md). Where the two differ, this file describes the code: battles can be started, moves change HP and conditions, the monster spawn replies, conditions tick, and battles end, so most of "What's missing or broken" and the `submit_action` proposals there are out of date. `POST /actions` no longer takes a `battle_id`.

**A round** is `battle.take_turn!(action_type_key:, turn:, inventory_item_id: nil)` (`BattleRoundResolver`), all under one lock (`ConditionLocks` order, then the battle row):

1. The player's move, through `ActionResolver#execute!`.
2. The monster spawn's reply: one of its monster's action types. See Who has which move and Damage and defense below.
3. One turn tick: every condition the player has, and the conditions **this battle** put on the monster spawn (approach C in [conditions.md](conditions.md)). They tick one at a time, both sides in one queue: **first applied, first to tick** (`applied_at`, then id; Alice, 2026-12-25). Reapplying a condition adds stacks but keeps its place, and all its stacks tick as one. A condition wears off right after its last tick. When the battle is decided, what is left in the queue doesn't tick or use up a turn.

The battle ends as soon as someone is at 0 HP, see the outcome rule below.

- **The outcome is evaluated between every effect** (Alice, 2026-12-25). The first side at 0 HP decides the battle there and then, and nothing after that runs: not the rest of the same move, the reply, the remaining ticks, or what a condition does when it wears off. So if Blood Maledict's cost kills you, it never hits; if your older poison finishes the monster, its poison on you doesn't tick. The rule is in one place, `Effects.run`, which every move, reply and tick goes through. An effect has one recipient, so both sides can't go down together. **A future effect that hits both sides at once would need its own answer to who wins.**
  - **Effect order is part of a move's design.** A hit that kills ends the fight before a heal listed after it. This differs from the old `turnbased` branch, where only the *actor's* death stopped the rest of a move (`Action#apply_hp_deltas!`), so a self-heal after a killing blow still landed. The commented-out Vampiric Bite (damage, then heal, then bleeding) relied on that order.
  - **Known gap:** when a move removes a condition (Cleanse), the condition's `on_expire` effects run without knowing the battle's sides, so they wouldn't stop between effects. No condition has `on_expire` effects today.
- **Endings.** 0 HP ends the battle as `won` (the monster spawn is down, or was defeated in the meantime) or `lost` (the player is down). (If both are at 0 HP anyway, because someone set it by hand, the player wins, but dies too.) A player at 0 HP dies with the usual penalties ([death.md](death.md)).
- **XP for a win: everyone who helped gets the full XP** (Alice, 2026-12-26), in `BattleRewards`, the only place with the rule. It is `Monster#xp` through `User#gains_or_loses_xp` (with the XP bonus of gear, up to the XP limit). A player gets it if their battle ends as `won` (so they were still in it when the monster spawn was defeated), they are alive, and they did damage to the monster spawn during that battle, with a move or a condition of theirs. That includes the ticks, during the battle, of poison they gave it before. A win without any damage gives 0 XP. Whoever fled before the defeat gets nothing; after it, any move wins, fleeing too. `Battle#end!` pays under the player's lock, once per battle, and stores it in `battles.rewards` (migration 710).
- **Loot for a win** (2026-12-26): whoever gets the XP also gets a full `LootGenerator` roll of their own, with their loot bonus. It is put in their inventory in the transaction that ends the battle, and stored in `rewards.loot`, so sending the turn again or reloading shows the same loot and gives nothing more. If it can't be given (`LootContainer::NotGranted`), the turn is rolled back and can be played again. A monster that carried nothing gives `empty: true`; without XP there is no `loot` at all. **What dead players lost in the monster spawn is not in it**: that goes to the first player who searches the battle site. Monsters above level 10 have no gold range, so they give none.
- **A monster spawn at 0 HP is `defeated`**, never `active`, whatever took it there: a move, a battle turn's tick, or a tick by time when it is settled. `HpLedger#apply!` does it in the transaction that writes the HP, through `MonsterSpawn#defeated!`. So it can be searched, and `Battle.start!` refuses it. Other players still in battle with it win on their next move. A validation refuses an active monster spawn at 0 HP, but `update_columns` and SQL skip it.
- **A monster spawn expires on time, also during a battle** (Alice, 2026-12-26): it leaves the map and nobody new can fight it, but whoever is fighting it plays on. If one of them wins, it becomes `defeated` and is a battle site for 2 days from then, with the usual search rules (`MonsterSpawn#defeated_by_win!`, only called by `Battle#end!`). This holds however it expired: planned before or during the battle, or driven away by a boss within 500 metres. So a site can appear near a new boss. Two exceptions: a monster spawn that had been defeated before stays gone, and so does one that goes down without a won battle, e.g. by poison. After losing, fleeing or a timeout it stays `expired`. `MonsterSpawnDestroyWorker` doesn't delete a monster spawn while someone fights it.
- **Flee** (Alice: "just end the battle in a way that observes condition transfer rules") always succeeds: the battle ends as `fled`, with no reply and no tick.
- **Unable to act** (a `prevent_action` condition): the player's only move is `skip`. The monster spawn still replies and the turn ticks. `skip` is refused otherwise. **Working assumption, not Alice's decision:** this prevents fleeing too. No game condition does this at the moment. When one comes back: a condition the monster spawn's reply applies already ticks at the end of that same round, so it needs two ticks to cost the player a turn.
- **Playing a turn is idempotent.** Each round is a `battle_rounds` row, unique per battle and turn number, with the events that were sent. Sending a played turn again returns those events, also for the move that ended the battle.
- **Every answer shows one moment.** `BattlesController#serialized_battle` reads the battle and both sides, and builds the JSON (`BattleSerializer`), under the lock a round takes, so requests that arrive at the same time never mix the state before and after a round. `ConditionLocks` also clears the request's query cache once it has its locks: what was read before waiting can be outdated.
- **A player's moves come from their items:** see Who has which move below. What the moves do is still a placeholder.
- **`POST /actions` is only for what players do to themselves outside battle**, like Health Potion and Cleanse. It refuses every action with an enemy as its target (`ActionTypes::Definition#hostile?`), against monster spawns and players alike (Alice, 2026-12-26): nothing would hit back, and a condition put on a monster spawn that way would tick by the clock and outlast every battle. The answer is 422 `{ success: false, error: "not_in_battle", message }`, and `GET /actions` leaves those actions out. It also refuses a player who is in battle, because it would skip the reply and the tick. `ActionResolver` itself still allows attacks without a battle, for tests and the console.
- **The battle log** says who lost what and why, to whoever reads it: see The battle log below.
- **Text in parts, for the colors** (Alice, 2026-12-26). The narrator and the move descriptions build a `TypedText`: pieces of text, of which some belong to a damage type. `text` is always the parts joined, so there is one source for both. Rounds played before this have no `parts`, and are shown without colors. The API only says which type a piece has. The colors are the client's.
- Only battles against monster spawns. PvP has no rounds, and the API refuses it.

## The battle log

In the style of `Action#to_log_message` on the old `turnbased` branch, which borrows from Tibia. The wording is Alice's (2026-12-30). The client's Storybook shows whole battles in it: Components / Battle Log.

- **Each event is stored as facts** (`BattleFacts`): who, by whom, how much, damage type, overkill, condition. Names are in them, so telling them later needs no database and never works out an earlier turn again, which made the old narrator heavy.
- **They are told when someone reads them** (`BattleRound#told_to(viewer)`, `BattleNarrator`): "The snake loses 12 hitpoints due to your attack." for the attacker, "You lose 12 hitpoints due to an attack by Jane." for the target, and "The snake loses 12 hitpoints due to an attack by Jane." for anyone else. So a change of wording also changes the log of battles already played. For now only the player who started a battle can see it.
- **Each turn starts with the player's move:** "You use Attack.", or "Jane uses Attack." for anyone else (Alice, 2026-12-30). It is an event like the others, stored with the round (`BattleFacts#announcement`), with the state from before anything came of the move. Fleeing has "You flee." there, which is also all that comes of it, so it has the state after leaving, and a player who can't act "You can't act this turn." A move that isn't played, because the monster is down already, has no such line. Monsters' moves don't have one either. Rounds from before this don't have it.
- **What came of it doesn't name the move.** Those lines say "your attack", whatever the move was. A potion shows as "You are healed for 25 hitpoints."
- **A miss** is "Your attack missed." or "The snake's attack missed.", and doesn't say who the target was.
- **The number is the whole blow or healing.** What was too much of it follows, muted (grey): "(3 overkill)", "(15 overheal)". The blow is what is left after defense and resistance.
- **"the snake"**, or "a snake" if there is another one of the same name in the battle, also when that one is down. Battles have one monster for now.
- **The end:** "You defeat the snake.", or "The snake defeats you." and then "You are dead.", which only the dead player reads.
- Rounds from before this have only the player's text, and are shown as they are.

## Who has which move

Items and monsters have a list of action types, `item.action_types` and `monster.action_types` (Alice, 2026-12-31; migration 717). `ActionTypes` says what a move does, and the `actions` column of the items and monsters sheets says who has it ([seeding.md](seeding.md)). The keys are stored in `action_type_keys`, and `HasActionTypes` gives the definitions.

**A player** (`User#action_types`) has, in this order on the battle screen:

1. the moves of the weapon they wear, or **Unarmed Strike** without a weapon,
2. those of other gear they wear, so a shield or a ring can add one,
3. those of the other items they carry, such as a Health Potion,
4. fleeing, which is part of every battle and of no list.

- A move that two items have is there once. A move that needs a weapon (`weapon: 'required'`), because its damage comes from it, is only possible with a weapon equipped, also when a ring has it.
- A move with the effect `consume_item` uses up the item that gives it. Any item can have such a move. The request says which one is used.
- Every weapon needs at least one.
- `ActionResolver` refuses a move that the player doesn't have (`Definition#problem_for`).

**A monster's** list is everything it can do, and nothing is added to it. It needs at least one. Each turn it picks one, all as likely (`Monster#choose_move`; Alice, 2026-12-27: no percentages in the sheet). Each turn is rolled on its own, so a move can come twice in a row or not at all. It can have every attack that uses up no item, also those that weapons have. Its damage is always the monster's own, except for moves with fixed numbers.

- A move with `monster_only: true` can't be on an item, so a request with one is refused.
- **Bite** (`bite_poison`; Alice picked the poison version, 2026-12-27): the monster's normal damage, as piercing, and one stack of poison. A miss, or a hit that defense absorbs, doesn't poison.
- **Bite never adds a second stack** (`max_stacks: 1`; Alice, 2026-12-27). If the poison from that monster is still there, another Bite only restarts its duration.
- **Poison outlasts the fight.** A new player with starting gear beats a biting Snake in about 5 turns as before, but loses about 27 HP in the fight instead of 18, and 21 more to poison afterwards. None of 120 simulated wins ended in death by poison (23 of 120 when the stacks added up). The Snake needs about 16 turns to kill them instead of 22.
- Other versions measured: double damage, bleeding, or poison only in the first turn, which is one stack at most.

## Damage and defense

The combat baseline (Alice, 2026-12-26), migration 711. The player's numbers are calculated in code, the monsters' come from the sheet ([seeding.md](seeding.md)).

| | Player | Monster |
|---|---|---|
| Max HP | 100 + 20 × level, in `users.max_hp` (`LevelHealth`) | `monsters.hp`. A monster spawn gets it when it is created and keeps it |
| Defense | All equipped gear, with its bonus against this kind of monster (`User#defense`) | `monsters.defense` |
| Damage of a basic attack | The formula below (`PlayerCombat`) | Any whole number from `min_damage` to `max_damage` |

**The formula** is Alice's, from `BattleHelper2` (kept for reference), in whole numbers:

- `half` = level / 2, rounded up
- `bonus` = ability score × attack × 2 / 10, rounded down
- the damage is any whole number from `bonus` to `bonus + 2 × half`, at least 1

`attack` and the ability come from the equipped weapon, unless the move has its own: `attack: 3, ability: 'STR'` in the effect's definition. Attack on other gear, and its bonus against this kind of monster, is always added. **Attack** (`basic_attack`) uses the weapon: 12-14 for a new player with a Shortsword. **Unarmed Strike** counts as a weak weapon with attack 3: 4-6 for a new player.

**A hit:** roll the damage, double it on a critical hit, then subtract the target's defense. If nothing is left, it is a **miss**: no damage, the log says "Your attack missed.", and what the move would do after a hit doesn't happen (no poison from Venom Strike). The action's result says `absorbed: true`, with `damage_before_defense` and `defense`. If a future move hits twice, a hit that is absorbed also makes the rest of that move miss.

- Defense applies to every damage effect on the target of a hostile move, also those with fixed numbers (Venom Strike, Blood Maledict), and between players.
- What a move costs its user (Blood Maledict) and everything conditions do ignore defense.
- The button shows the player's range against this opponent, before its defense.
- Everything random comes from the action's `rng_seed`: first the hit roll, then the damage.

**Immunity and resistance** (Alice, 2026-12-27; migration 713), as in 5e: monsters have them from the sheet ([seeding.md](seeding.md)), players from the items they wear. They are about a damage type, such as poison (`DamageTypes::RESISTIBLE`).

- **Immune:** no damage of that type, and no condition that does it. The log says "The snake is immune to poison." The rest of the move still works: a Bite does its piercing damage, and one that you are only immune to the piercing of still poisons.
- **Resistant:** half the damage, rounded down, after a critical hit and defense. Conditions do half damage per tick. Two items with the same resistance count once, and immunity beats resistance.
- What a move costs its user (Blood Maledict) is never reduced.
- A condition that was there before the gear that makes a player immune stays, but does no damage while they wear it.
- The damage type comes from the move: **Bash** (`bash`) is bludgeoning, **Slash** (`slash`) slashing and **Stab** (`stab`) piercing. The plain **Attack** (`basic_attack`), which every monster has for now, is bludgeoning.
- An item's `bonuses` say what it protects against, so the client shows it wherever it shows those.

**Levels and HP:** a new level raises HP by as much as the maximum. After losing a level, HP is capped at the new maximum. 0 HP stays 0. The events of a win show the HP from before a new level, because the client only gets the new maximum with `battle`, after the events.

**Try it:** `rake battlesim` plays a whole fight with this code: pick a player, or make one up, and a monster. Its log also says which move, weapon and ability is behind each strike, and when defense absorbed a hit, which the game's own log doesn't. It saves nothing (`BattleSimulator`): it fights with copies in a transaction that is always rolled back, and doesn't enqueue jobs.

**Leaving from outside the battle** (Alice, 2026-12-26): a broken battle must not keep a player stuck, and leaving must never be better than fleeing. `BattleEscape` does it for `POST /battles/:id/abandon` and for the timeout, under the locks a round takes:

1. The normal `flee`, with the rules above: HP as it is, no XP or loot, the monster spawn stays, conditions are carried over. At 0 HP it is `lost`, and if someone else has defeated the monster spawn it is `won`, as with any move. Unlike the move, a `prevent_action` condition doesn't stop it (no game condition does that at the moment).
2. If that raises, `Battle#end!` without a round (`abandoned`). Also when the monster spawn is gone.
3. If that raises too, the battle is only marked as ended (`abandoned`), and the rest is repaired piece by piece: conditions, clocks, a death at 0 HP. A condition that can't be saved stays paused, so it does nothing on the map. (Broken values don't get this far, see [conditions.md](conditions.md).)

Each failed step is undone (savepoint) and logged as an error with the battle, the user and the exception. A temporary database error (deadlock, timeout) rolls everything back instead.

**Timeout:** a battle without a played turn for 60 minutes (`Battle::TIMEOUT`, `Battle.stale`) ends the same way, with `timed_out` as the reason. The time counts from the start or the last played turn; looking at the battle doesn't extend it. `BattleTimeoutWorker` checks every 5 minutes, so it ends after 60 to 65 minutes. Until then a late move still counts, after that it gets a 409 `battle_ended`. Also, `POST /battles` checks the battle that is in the way. As after fleeing, the player's conditions then run by the clock again, also if they aren't playing.

**API** (JSON keys are camelCase; only the current user's own battles, otherwise 404):

| Request | Answer |
|---|---|
| `POST /battles` `{ battle: { opponentType: "MonsterSpawn", opponentId } }` | 201 `{ battleId }`, or 200 for the ongoing battle against the same monster spawn. 409 `{ error: "already_in_battle", battleId }`. 422 `{ error: "cannot_start", reason }`: `player_down`, `opponent_down`, `opponent_defeated` or `opponent_expired`. While dead: 409 `{ error: "player_dead", death }` ([death.md](death.md)) |
| `GET /battles/:id` | `{ battle }` |
| `POST /battles/:id/actions` `{ actionIntent: { actionTypeKey, inventoryItemId }, turn }` | `{ battle, events }`. 409 `{ error: "stale_turn" or "battle_ended", battle }`. 422 `{ error: "invalid_move", message }` |
| `POST /battles/:id/abandon` | Leaves the battle from outside it, see below: `{ battle }`, also if it had already ended. If the battle can't be serialized: `{ ended: true, battleId }`. Always 200, except for a temporary database error (try again) |

- `GET /users/me` (and the other answers with the same user) has `battle`: null, or the ongoing battle as `{ id, opponentType, opponentId, opponentName, opponentIcon }`, so the client can offer to continue or abandon it before loading it. `opponentType` is `monster_spawn` or `user` (`POST /battles` takes `MonsterSpawn`), `opponentId` is the monster spawn's id, the same as on the map, and `opponentIcon` is as in the battle below, null for a player. If the opponent can't be read, everything but `id` is null and the error is logged. A death in battle ends it, so a dead player normally has `battle: null` and `dead: true`. In PvP each player sees the other, but `GET /battles/:id` and `abandon` are only for the one who started it, for now.
- `battle` in the table: `id`, `status`, `endReason`, `endedAt` (null while ongoing), `turn` (the next one), `winner` (`player`, `opponent` or null), `death` (what it cost the player, or null, see [death.md](death.md)), `rewards` (`{ xpGained, levelBefore, levelAfter, loot }` with `loot` as `{ empty, gold, items }`, each item as `ItemSerializer` has it, or null if it isn't won, or was won before 2026-12-26), `player`, `opponent`, `availableActions`, `log` (`[{ turn, lines }]`, each line `{ text, parts }`, the same as in `events`).
- `player` and `opponent`: `id`, `name`, `level`, `hp`, `maxHp`, `conditions` (the same entries as in `GET /users/me`, see [conditions.md](conditions.md), plus `turnsLeft`: null if permanent), and for a monster spawn `icon`, the client's icon file name without `.svg`.
- `events`: `[{ text, parts, player: { hp, conditions }, opponent: { hp, conditions } }]`, each with the state right after it, also for each condition that ticks.
- `parts`: `[{ text, damageType }]`, in order. Joined they are exactly the text next to them. `damageType` (a `DamageTypes` key, such as `poison`, or `healing`) is only there on the words and numbers that get a color, and `muted: true` on what is less important, such as "(3 overkill)". Missing for rounds from before 2026-12-26.
- `availableActions`: each move has `description` and its `descriptionParts`, in the same shape, and `announcement` (`{ text, parts }`): the line the turn will start with if the player chooses it. The client shows it before the answer is there, so its wording is only here.

Tests: `test/models/battle_round_test.rb`, `test/controllers/api/v1/battles_controller_test.rb`.

## To do

- **A battle log for others than its player.** It can be told from anyone's side, but the API only shows a battle to the player who started it.
