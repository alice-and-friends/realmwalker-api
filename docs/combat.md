# Combat

Status as of 2026-12-26 (in `main`, merged from `wip/turnbased-combat` that day). Turn-based combat works from start to finish, and the client plays it. How it works now is in:

- [battles.md](battles.md): rounds, endings, rewards, leaving a battle, and the API
- [conditions.md](conditions.md) and [effects.md](effects.md): conditions, HP and what a move can do
- [death.md](death.md): what dying costs, and respawning

This file is the background: earlier attempts, and design input with its dates. Where it describes "today", it means that date.

## Branch history

Combat has been attempted three times. Each branch builds on the one before.

| Branch | Date | What it has |
|---|---|---|
| `main` before the merge (up to commit `3eac112`) | 2025-03-29 | `BattlesController` with **create-or-resume** (`POST /battles`, which abandons stale or other ongoing battles, then finds or creates one for the player and opponent) and `GET /battles/:id` (`BattleSerializer` with `your_turn`, `next_step` and `available_actions`). Also has the `LockedTransaction` concern (row lock with a 2 s lock timeout), a `BattleTurn` model and `PlayerActionRegistry`. `BattleTurnsController#update` is an empty stub. |
| `turnbased` (pushed) | 2025-07-27 | Same create and show endpoints, a code-defined `ActionRegistry`, `Battle#handle_new_action!` storing turns in a JSON `turn_log`, `Action#resolve!` and `apply!`, a `battlesim` rake task, and controller tests. `BattlesController#submit_action` exists, but **its route is commented out** and the method refers to an undefined `action`, so it can't work as written. |
| `turnbased-take2` (local) and `wip/turnbased-combat` | 2025-08 to 2026-12 | **`wip/turnbased-combat` is what `main` has now**; it started from `turnbased-take2`. A rewrite towards data-driven `ActionType`s and the `ActionResolver` with effects. It **removed** `BattlesController`, `BattleTurnsController`, the battle serializers, `LockedTransaction`, `battlesim.rake` and the old action tests, and later got a new `BattlesController`. Merged into `main` on 2026-12-26, with this branch's version kept in every conflict. |

`turnbased` stays for `Action#to_log_message`, the old battle narrator. The battle log is written in its style since 2026-12-30 (see [battles.md](battles.md)).

## Design input from Alice (2026-12-13)

Captured as Alice describes her vision.

- Combat is "a little bit inspired by Pokémon mechanics". Which mechanics she means is still to be pinned down.
- **HP belongs to each participant.** The player has HP, and so does the opponent. A **monster spawn** is one monster instance (Alice's name for it): a `MonsterSpawn` row is one spawned instance of a `Monster` template, and it carries its own HP. This matches the current schema, where `hp`/`max_hp` are on `users` and on monster spawns (`realm_locations`). It goes against step 1 of the suggested approach below, which would copy HP into a per-battle combatant row.
- **HP carries over.** You enter a battle with the HP you had before it, and you leave with the HP the battle ended at. There is no reset at the start or end of a fight.
- **HP slowly regenerates over time outside battle** (Alice: "we can also say", so tentative). Open: the rate, whether it also applies to monster spawns, and whether anything speeds it up (potions, resting at your base). Built since, see [conditions.md](conditions.md).
- **Monster spawn HP is shared.** Asked whether players who fight the same monster spawn wear down the same HP, Alice said: "Yes, that would seem to be a consequence of the current design." So it's accepted as following from "HP belongs to the participant" and "a monster spawn is one monster instance on the map", rather than chosen as a feature on its own. What it implies:
  - **Concurrent battles.** Several players can fight one monster spawn at the same time, each in their own `Battle`. Every HP change to the monster spawn must lock the monster spawn row, not just the battle, so two hits can't overwrite each other.
  - **HP can change between your turns.** Another player's hit can lower the monster spawn's HP, or kill it, while you're choosing a move. The battle has to handle "your opponent died in someone else's fight" (end it, and decide what you get).
  - **Kill credit and loot need rules.** Only the killing blow? Everyone who did damage? Shares by damage dealt? Without a rule, one player can weaken a monster and another can finish it ("kill stealing"). That design call is Alice's.
  - **Gear from dead players.** Lost gear goes into the monster spawn's inventory, which is also shared, so whoever kills or searches it can take that gear.
  - **How the code handles kill credit and loot today** (checked 2026-12-13): the first player whose single roll wins gets everything.
    - Old odds battle (`BattleHelper#battle`, live on every branch): there is no shared fight. The first winning roll marks the monster spawn `defeated!`, so `must_not_be_defeated` blocks everyone else from battling it. That winner gets the monster's full xp. If a second roll against monster defense also passes, they get loot, and the loot includes **everything in the monster spawn's inventory**, including dead players' gear.
    - After that, any player can search the defeated monster spawn once (`handle_search_by`, reduced loot). Loot generation also takes whatever is still in the monster spawn's inventory, so the first searcher gets dead players' gear if the winner didn't.
    - `main` and `turnbased` battles and `wip/turnbased-combat` grant no xp or loot at all. Nothing ends a turn-based fight with rewards yet.
  - **Decided (Alice, 2026-12-13): battles stay 1v1, rewards are per battle.** A battle remains between two participants (one player and one monster spawn). Several players can battle the same monster spawn at the same time, each in their own battle, sharing its HP and each at their own tempo (turn model C). When the monster spawn is defeated, **every player whose battle against it is still ongoing gets their own loot box**, if they are **still alive** at that moment and **contributed meaningfully** to the fight. This replaces the "defeated elsewhere, no reward" idea below and the one-shared-battle option.
    - **Decided (Alice, 2026-12-13): "meaningful contribution" means a minimum share of damage dealt and a minimum share of damage received.** Both can be computed from the player's own battle: damage dealt is the HP the player's actions removed from the monster spawn, and damage received is the HP the monster spawn's replies removed from the player.
      - **Tuning parameters, to be tuned later (Alice, 2026-12-13):** whether both are required or either is enough, the threshold values, and what each is a share **of**. Build them as config values, not hard-coded rules. For example, damage dealt as a share of the monster's max HP, or of all damage dealt by every player; damage received as a share of the player's max HP, or of all damage the monster dealt.
      - **Tension to weigh (Claude):** a damage-received threshold rewards taking hits, which fits "real risk". But it could penalise good defence: players with strong armour, healing or misses might take too little damage to qualify, and players might lower their defence on purpose. A share of the monster's total output, rather than a fixed amount, softens this.
    - **Open: what a loot box contains** compared with today's kill loot (full `LootGenerator`, with the player's loot bonus) and the battlefield search (reduced). Is it the same for every eligible player, or scaled by contribution? Is there still a bonus for the killing blow?
    - **Open: XP.** Today the killer gets the monster's full xp. Does every eligible player now get it, a share, or only the killer?
    - **Open: dead players' gear** in the monster spawn's inventory. Today the first loot roll takes all of it. With several loot boxes: does it go to the killer, is it split, or does it stay for battlefield searches?
    - **How it works on the server:** the move that takes the monster spawn to 0 HP, inside the monster spawn lock, ends **every** ongoing battle against that monster spawn. Each one is ended as won (`completed`, player as winner) and its loot box is granted if the player is alive and contributed enough, otherwise it ends with no reward and an end reason that says why. Other players see the result on their next poll or move. A move in a battle that has already ended returns `409` with the final battle state, including their loot box.
  - **Battlefields (Alice, 2026-12-13).** A defeated monster spawn turns into a **battlefield** that stays on the map for about 48 hours. Players can search the area where the battle was fought for a chance of finding items. The code already does this (checked 2026-12-13):
    - `MonsterSpawn::DEFEATED_DURATION = 2.days`. `MonsterSpawnExpirationScheduler` runs every 2 minutes and schedules expiry for monster spawns defeated more than 2 days ago, with a further 10-minute notice (`EXPIRATION_TIMER_LENGTH`). So a battlefield lasts 48 hours plus up to about 12 minutes.
    - `POST /monster_spawns/:id/search` → `MonsterSpawn#handle_search_by`: each player can search each battlefield **once** (`MonsterSpawnSearch` record). Not while the monster spawn is active.
    - Search loot uses `LootGenerator#reduced_mode!`: one loot set (no bonus roll from the player's loot bonus, no dragon bonus), item drop chances divided by 10, a 75% instead of 90% chance of gold, and the gold amount divided by 10.
    - **Dead players' gear goes to the first searcher.** Every loot roll, search included, also takes the whole monster spawn inventory and then destroys it. So whoever searches first (or the killer, if the killing roll gave loot) gets all the gear that dead players lost there. That may or may not be intended, and it's Alice's call.
    - **How this softens kill credit:** players who helped but didn't land the killing blow, and anyone who arrives later, still get something by searching. So "only the killer gets the full reward" is less harsh than it sounds. The open question narrows to whether fighting should earn more than a search, for example xp for damage dealt.
  - **Required edge case: the monster spawn dies in someone else's fight** (Alice asked, 2026-12-13). Player A and player B are both fighting monster spawn D, and A lands the killing blow.
    - Alice: the new combat system has no UI yet, so "what B sees" means **what the API returns to B**.
    - **What the API returns to B today** (`wip/turnbased-combat`): nothing tells B the fight is over. There is no `GET /battles/:id` on this branch, and B finds out nothing until their next `POST /actions`. That call passes every check: `ActionResolver` checks turn order, target reachability and items, but not whether the battle is still `ongoing` or whether the target has HP left. The damage is computed against a 0 HP monster spawn (capped at 0), and the response is `{ success: true }`. On `turnbased`, `POST /battles` also doesn't check whether the monster spawn is alive or defeated, and nothing ends other battles when a monster spawn dies. B's battle would stay `ongoing` until the 1-hour stale cleanup abandons it.
    - **Suggested handling (Claude's proposal, not agreed):**
      1. When a hit takes a monster spawn to 0 HP, end **every** ongoing battle against that monster spawn in the same transaction, while the monster spawn row is locked. A's battle becomes `completed` with A as winner. Every other battle becomes `completed` with no winner and an `end_reason` of `opponent_defeated_elsewhere`. One `end_reason` column also covers `won`, `died`, `fled` and `timed_out`, so it's better than adding a new status for each case.
      2. **B's next request gets the ended battle.** `POST /actions` (or `submit_action`) on an ended battle returns `409 Conflict` with an error code such as `battle_ended` and the battle's final state in the body, for example `{ battle: { status: 'completed', end_reason: 'opponent_defeated_elsewhere', winner: null, player: { hp, ... }, opponent: { hp: 0, ... } } }`. A battle fetch (`GET /battles/:id`, once ported) returns the same state with `200`. The client and tests never have to guess what happened. Add an "action after the battle ended" check to `ActionResolver#pre_resolve_validation!` (battle must be `ongoing`, target must have HP above 0) as a safety net in case step 1 ever misses a battle.
      3. B keeps the HP they had at that moment (HP carries over).
      4. `POST /battles` refuses to start a battle against a defeated or 0 HP monster spawn.
      5. Later, polling while the battle page is open, or the Action Cable channel, lets B find out within seconds instead of on their next tap.
    - **Superseded:** Alice decided that B gets their own loot box if still alive and they contributed meaningfully (see the decision above). B's battle ends as won, not as "defeated elsewhere, no winner". The `409` handling and the `end_reason` column still apply.
  - **Open:** whether monster spawns regenerate HP, and how fast. This decides whether a weakened monster stays weak for the next player.

### Conditions (Alice, 2026-12-13)

- **Decided: players can gain and lose conditions outside battle.** Conditions belong to the player (and to monster spawns), not to a battle. A poison picked up in a fight can still be there afterwards, and conditions can come from map events, items or places, not only from combat. This fits the existing `conditions` columns on `users` and monster spawns.
- **Scope for now (Alice, 2026-12-13):** no specific out-of-battle conditions are being designed yet. The goal is only that the condition infrastructure (storage, timestamps, lazy evaluation) supports them, so they can be added later without a redesign. Design work on specific conditions is about battle conditions.
- **Direction, not final: HP regeneration as a condition.** Alice wondered whether HP regeneration could be a permanent "regeneration" condition. Then regen and damage over time (poison, bleeding) are one mechanism: a condition that changes HP at some rate. Buffs that speed up healing, or curses that stop it, are just more conditions.
- **Implementation note (Claude):** outside battle, don't tick conditions with a background job for every player. Store each condition with when it started, its rate and when it expires, and compute the effect lazily whenever the player is read or acts (for example "poison: −2 HP per 10 minutes since 11:00, expires 13:00"). Inside battle, conditions tick on turns. This needs the `conditions` column to change from `text[]` to structured data (JSONB with name, stacks, source, applied_at, expires_at and rate), or a `conditions` table.
- **Superseded later the same day (see the next bullet and docs/conditions.md): in battle the condition clock pauses and each turn counts as one tick, with a turn timer against hiding in battles.** Earlier leaning, kept for the reasoning: **poison ticks by time, outside the battle context.** Damage over time is real-time based, not per turn. If that holds:
  - **One condition model everywhere.** In battle and out, a condition changes HP by time. It's evaluated lazily: whenever an entity is read or acts, apply the ticks that have passed since it was last evaluated, then store the new "last evaluated" time. In battle this happens inside the monster spawn lock at the start of each move.
  - **It answers the shared-monster question.** A poisoned monster takes the same damage per minute however many players are fighting it.
  - **Trade-off: thinking time costs HP.** A poisoned player who thinks slowly, or whose phone rings mid-fight, takes more poison damage. That adds pressure and "real risk", but it pulls against calm turn-based play on a phone.
  - **Kill credit when poison kills.** A monster can reach 0 HP between moves with nobody acting. With lazy evaluation it's noticed on the next read (a move, a poll or the map), and the fight then ends as usual. Whether the player who applied the poison counts as having dealt that damage (it counts towards their "meaningful contribution") needs a rule. Storing the source on the condition makes either answer possible.
  - **Map reads must evaluate too**, or a monster killed by poison stays on the map as alive until someone touches it.
  - **Refinement (Alice, 2026-12-13): the clock lives outside the battle, and the battle receives a message for every tick.** In battle, players must see that they're poisoned and understand when the next tick happens. Suggested shape (Claude and the coordinator, not agreed):
    - Ticks are applied lazily (on any move, battle fetch or poll), each **stamped with the time it was due**, not the time it was noticed, so the log order stays correct.
    - Each applied tick is written to the log of **every ongoing battle the entity is in**. A poison tick on a shared monster appears in every fighting player's log. It gets the next `sequence` number, so polling with `?since=N` picks it up like any move. Options for storage: an `Action` row with a system action type such as `condition_tick` (the `actor` is the affected entity, and the condition's source goes in `result_data`), or a separate `battle_events` table. The `actions` route is simpler: one log, one sequence.
    - The battle state exposes each condition with `name`, `stacks`, `next_tick_at` and `expires_at`, so the client can show "Poisoned, next tick in 0:42" as a countdown. When the countdown hits zero, the next poll applies the tick and returns it.
    - Only if something must happen with nobody looking (a monster dying of poison on the map) would a scheduled job be needed. Lazy evaluation on map reads probably covers it.
  - **Worked example (Alice, 2026-12-13).** Alice and Bob are each in their own battle against the same dragon, and each has poisoned it. Alice's battle log reads:
    1. Alice casts poison on the dragon.
    2. The dragon breathes fire. Alice takes 18 damage.
    3. The dragon takes 5 poison damage (Alice's poison).
    4. The dragon takes 5 poison damage (Bob's poison).

    Alice can see the dragon took 10 poison damage, and that 5 of it was hers. What this implies:
    - **Conditions are instances with a source.** Poison isn't one anonymous stack on the dragon. Each caster's poison is its own condition instance with its own `source`, clock and expiry. The client's current `{ name, stacks }` shape doesn't fit and needs a list of instances (or instances grouped by name for display). Whether some other conditions still stack anonymously is open.
    - **Each tick is attributed to its caster.** A tick records who caused it, so poison damage counts towards that player's damage dealt (their "meaningful contribution"), even if it lands between their moves.
    - **Your log shows every tick on your opponent, including other players' ticks, labelled by source.** Bob's poison shows up in Alice's log as "Bob's poison".
  - **Open:**
    - Recasting your own poison: does it stack (a second instance, or stronger) or refresh the duration?
    - Should Alice's log also show Bob's direct hits on the dragon, or only condition ticks? Today, other players' hits would only show up as the dragon's HP dropping between her moves.
  - **Existing battle-log text code (found 2026-12-13).** Alice remembered a script that turns battle actions into readable text. It's `Action#to_log_message(spectator:)`:
    - **Working** on the `turnbased` branch (`app/models/action.rb`, around line 122), with three tests in `test/models/action_test.rb` (perspective for actor, target and spectator; overkill). The `battlesim` rake task prints each turn with it.
    - **Commented out** in `app/models/action.rb` on `turnbased-take2` and `wip/turnbased-combat`, together with the old `HpDelta` and `ConditionDelta` structs it reads.
    - **How it works:** for each applied HP delta it writes one line from the viewer's perspective: "You lose 7 hitpoints due to an attack by Jane." / "John loses 7 hitpoints due to your attack." / "John loses 7 hitpoints due to an attack by Jane." for a third party. It adds "(3 overkill)" and ends with "You are dead." when the viewer died. It handles self-damage ("due to your own attack"). It ignores condition deltas, hit type and the action's name.
    - **Confirmed (Alice, 2026-12-13):** this is the script she meant. Plan: reuse it as the battle-log **narrator**, extended to read resolver results and to narrate condition ticks with their source. Building it waits on Alice's OK.
    - Alice first thought it was called a "narrator". Nothing by that name exists in `~/code` (checked 2026-12-13): not in any branch, commit or stash of `realmwalker-api`, `realmwalker` or `realmwalker-api-par`, nor in `realmwalker-marketing`. The only matches are place names in geography CSVs. If a narrator exists, it lives outside `~/code`, or under another name.
    - **To reuse it** with the new resolver, it would read `result_data[:effect_resolutions]` instead of `hp_deltas`, add lines for condition ticks with their source ("The dragon takes 5 poison damage from Bob's poison"), and use the action type's name. The spectator idea is exactly what the shared-monster spawn log needs: the same event reads differently for Alice, Bob and anyone else.
  - **Some conditions are naturally per turn**, such as stun ("skip your next turn"). The model may need both kinds: time-based (poison, bleeding, regeneration) and turn-based (stun, "next attack does double damage").
- **Decided (Alice, 2026-12-13): the condition clock pauses in battle, and one battle turn = one tick.** The clock resumes when the battle ends, keeping ticks already used. To stop poisoned players hiding in a battle, there's a turn timer: a skipped turn still counts as a tick, and after a few skipped turns the player is dropped from the battle. The condition side is built (docs/conditions.md). The turn timer and dropping players are battle work. Existing abandon code to reuse: `User#abandon_ongoing_battles!` and `#abandon_stale_battles!` with `Battle.stale` on `main` and `turnbased`. It must also resume conditions. Open: whether monster spawns pause too.
- **Open:**
  - The tick rate for poison and similar conditions (placeholder numbers for now).
  - How battle turns and real time relate for a condition picked up in battle that lasts beyond it (for example "3 turns" vs "10 minutes").
  - Whether stacks add strength, duration or both.

### Option considered: one shared battle per monster spawn (not chosen; turn model C was kept)

**Not chosen (Alice, 2026-12-13): battles stay between two participants.** Kept here for the reasoning and for turn model C, which was chosen. Alice raised this on 2026-12-13: revisit the battle state machine, allow more than two participants, and maybe use WebSockets instead of REST. Claude wrote it up as an option.

**The idea.** A monster spawn has at most one ongoing battle at a time. The first player to attack creates it, and later players **join** it instead of starting their own. HP stays on the `User` and `MonsterSpawn` rows, as Alice decided. The battle just records who is in the fight and whose turn it is.

- **Data:** `Battle` belongs to the monster spawn (or, for PvP, to the challenger). A new `battle_participants` table holds battle, entity (polymorphic, UUID), side, joined/left timestamps, status (active, fled, dead, timed out) and turn position. `actions` keeps recording every move with a `sequence`. That gives damage per participant, which can drive kill credit and loot shares.
- **What it fixes:** the "defeated elsewhere" edge case disappears, because there is only one fight per monster spawn. Kill credit follows from who is in the battle when the monster dies. Group fights and raids become the normal case rather than an add-on, and PvP is the same model with two player sides.

**Turn order with many participants.** There are three ways to do this, and the choice matters a lot for phone play:

| | How it works | Good | Bad |
|---|---|---|---|
| **A. Strict queue** | Everyone acts in initiative order, one at a time (player 1, player 2, ..., monster). | Simple to reason about; closest to the 1v1 loop. | One player who puts their phone away **blocks everyone**. Needs a turn timer (for example 30 s, then auto-skip), and waiting for strangers is dull. |
| **B. Rounds with a deadline** | Each round, every player picks a move within a time window. When everyone has submitted, or the deadline passes, the round resolves in a fixed order and the monster acts. | Nobody waits on one slow player for long. Feels like Pokémon double battles. Missing a round just means "you did nothing". | Needs a round timer (Sidekiq scheduled job or `resolve on next request after deadline`). Resolution order within a round needs rules. Harder to test. |
| **C. Own tempo against a shared monster** | Each player has their own turn loop against the monster: you act, the monster answers you. Everyone damages the same HP, all inside one battle record. | No waiting on others at all. Works with plain REST and no timers. Closest to what exists today, and the "defeated elsewhere" case becomes "the battle ended". | It's less of a group fight: players don't coordinate turns, and the monster gets one response per player's action, so it acts more often with more players (it could be balanced by targeting or a cooldown). |

**Decided (Alice, 2026-12-13): turn model C, own tempo.** Each player trades turns with the shared monster at their own pace. No build steps are approved yet. What C implies:

- **Monster turns.** Each player's move is answered by one monster turn aimed at **that player**. Both are resolved server-side in the same request, so one `POST` returns "your move + the monster's reply". No timers or scheduled jobs are needed. If your move takes the monster to 0 HP, there's no reply and you land the killing blow.
- **The monster acts more often with more players.** With three players it replies three times as often, but each player still sees one reply per move. Meanwhile it takes damage three times as fast, so groups kill faster and nobody is punished for joining. Nothing needs balancing at first.
- **Open (design): conditions on a shared monster.** If player A poisons the monster, when does the poison tick? On every monster turn, which makes it stronger the more players there are? Only on turns answering A? Or by time? This needs a rule before conditions are built.
- **Locking.** Every move locks the **monster spawn row** (plus the acting player's row) for the whole "player move + monster reply + apply HP + save actions" step, always in the same order (monster spawn first, then user) to avoid deadlocks. Moves against the same monster spawn then run one after another, which is fine at turn-based speed. Transactions must stay short, with no outside calls (Auth0, Sentry) inside the lock. The existing `LockedTransaction` (2 s lock timeout) fits; a timeout returns `409` and the client retries.
- **Turn state is per player.** "Whose turn is it?" is asked per player against the monster, not across the whole battle. `next_actor` alternation works for one player plus one monster; in a shared battle it moves onto each participant row (for example `awaiting: player|monster`, though with the monster replying in the same request it's always the player's turn while the battle is ongoing).
- **Shared or separate battle records** now matters less for gameplay and becomes a data-model choice. One battle per monster spawn with a participants table (the middle path) gives one `sequence` for polling and makes "monster died" end the fight for everyone at once. Separate 1v1 battles also work with C, but need the "defeated elsewhere" ending.
- **Polling fits.** `GET /battles/:id?since=N` shows other players' hits and the monster's replies to them, and your own moves come back directly in your `POST` response.

**Dropping out on phones.** Players will lock their phone, lose signal or walk away mid-fight. Any model needs: a per-participant inactivity timeout (status `timed_out`, counts as fleeing); a rule for whether an inactive player can still be hit by the monster (if they can, timing out is a real risk; if not, it's a free escape); and a way to rejoin with your HP intact. Option C copes best, then B. A copes worst.

**Transport: WebSockets (Action Cable) and REST.**

- **Push state over Action Cable.** One channel per battle broadcasts every resolved action with its `sequence`. Redis already backs Action Cable in production. This is what makes multi-player fights feel live: you see other players' hits as they land.
- **Submit actions over REST** (`POST /battles/:id/actions`), at least at first. It's simpler: normal auth, HTTP status codes (409 for "battle ended", 422 for invalid moves), and easy to test with API calls and Rails controller tests, which is how this project tests logic. Submitting over the socket (`perform`) saves a little latency but makes errors and tests harder.
- **REST stays the source of truth.** Mobile WebSockets drop whenever the app is backgrounded (iOS suspends it quickly). On reconnect, the client fetches `GET /battles/:id` or "actions since sequence N" and carries on. The cable is a speed-up, never the only way to learn the state.
- **Cost:** Auth0 token auth on the cable connection; an Action Cable client (`@rails/actioncable`) in the Angular app; cable tests (Rails has `ActionCable::TestCase`); and running Redis locally for development.

**Latency constraint (Alice, 2026-12-13).** Combat is turn-based, so a delay of several hundred milliseconds between updates is perfectly acceptable.

That makes **plain REST polling a real alternative to WebSockets**, even for multi-participant battles:

- **How:** while a battle is open, the client polls `GET /battles/:id?since=<last sequence>` about once a second. The server returns only new actions (or `304 Not Modified` / an empty list when nothing changed). With a 1 s interval the average delay is about 500 ms, which is within Alice's limit.
- **Good:** no new infrastructure (no cable connection auth, no client socket library, no reconnect logic). It also behaves well on phones: when the app comes back from the background, the next poll catches up from the last `sequence`. It's easy to test with plain API calls, and the battle page already has a reload button that does a manual version of this.
- **Costs:** more requests (one per second per player in a battle). Each one has to be cheap, so it should be a single indexed query on `actions.battle_id, sequence` and must not hit Auth0 (tokens are already cached on `User.access_token`). `rack-attack` limits must allow it. There's some battery and data use while a fight is open, and polling should stop when the battle page is closed or the battle has ended.
- **Upgrade path:** because both approaches use the same `sequence` catch-up, Action Cable can be added later as a pure speed-up without changing the API. **Suggestion: start with polling and treat WebSockets as optional.**

**Trade-offs against the 1v1 REST approach**

| | 1v1 battles over REST (current direction) | Shared battle per monster spawn + cable |
|---|---|---|
| Effort to a playable PvE fight | Smallest. Mostly porting existing code. | Larger: new participants table, join/leave, turn model, timeouts, cable channel and client. |
| Shared monster spawn HP | Works, but needs monster spawn-row locking across battles and the "defeated elsewhere" ending. | Natural: one fight, one lock. |
| Group fights, raids, PvP | Bolted on later, and the 1v1 assumptions (`player`/`opponent`, `next_actor` alternation) have to be undone. | Built in. |
| Phone play | You never wait for anyone. Others' damage shows up as "HP dropped between your turns". | Depends on the turn model: C is like 1v1, B needs short deadlines, A suffers from AFK players. |
| Testing | Plain request/response, deterministic. | Timers and broadcasts add moving parts. Still testable, but more set-up. |

**A middle path.** Build the data model for many participants now (a `battle_participants` table, and turn order from a list instead of `next_actor` alternation), but ship 1v1 PvE over REST first, with turn model C. Joining, the cable channel and possibly round deadlines (B) can come later without another rewrite. This keeps the first playable fight small while not closing the door on group fights.

### The design her unfinished work implies (confirmed by Alice, 2026-12-13)

Claude inferred this from both repos on 2026-12-13: `wip/turnbased-combat`, the older `turnbased` branch, `db/seeds.rb`, `lib/seeds/*.csv`, and the client's battle page and models (uncommitted WIP, read only). **Alice confirmed that it matches what she has in mind**, both the parts the code shows and the guesses below.

**Caveat: the specific moves are placeholders.** `basic_attack`, `blood_maledict`, `vampiric_bite`, `fireball`, `health_potion`, `cure_poison`, their numbers (flat 10 damage and healing, 5–10 and 10–20 rolls) and the condition names are test data showing what the system should be able to express, not designed content.

**What the code clearly shows**

- **Strict one-for-one turns.** Each side takes one action, then the other side acts (`Battle#next_actor`). The player always goes first. There's no speed or initiative stat.
- **Moves are data, built from effects.** An `ActionType` is a list of effects (damage, heal, consume item), so one move can do several things:
  - `blood_maledict` hurts you to hurt the target (like a recoil move).
  - The commented-out `vampiric_bite` damages, heals the user and makes the target bleed (a drain move).
  - `fireball` hits everyone.
- **Your move list comes from what you carry.** In the `turnbased` branch, and in the commented-out `ActionHelper#gather_action_ids`, the available actions are the universal ones (basic attack, flee) plus the actions granted by equipped items and consumables. `items.csv` already has an `actions` column, though it's empty. Monsters only get `basic_attack` for now, with a TODO for "dynamic actions for monsters".
- **Using an item costs your turn.** Potions are moves (`health_potion` = consume item + heal).
- **Fleeing is a move** (`flee`, in both branches). How it resolves was never written.
- **Damage types on every attack.** There are 14 types (`DamageTypes`): most of the D&D set, `bleeding`, `electric`, `healing` and `life-drain`. `force` is gone, and `electric` replaced `lightning` and `thunder` (2026-12-26). Nothing used the three. The client shows them next to each action, and there are icons for them.
- **Monster classifications act as matchups.** There are 14 creature classes (beast, undead, fiend, ...). Gear can carry `classification_attack_bonus` and `classification_defense_bonus` against one class (34 items do). So the matchup currently comes from **gear against monster class**, not from move type against monster type. There are no resistances or weaknesses to damage types yet.
- **Conditions have stacks.** The client shows `name (stacks)` chips for both sides. Named conditions in seeds: `bleeding` and `poisoned`, and an antidote-style `cure_poison` item move removes poison.
- **Hit, miss and crit.** `turnbased` has a `HitTypes` concern. The commented-out odds were 80% hit, 10% crit and 10% miss, with crits doing about double damage (10–20 instead of 5–10). The new resolver takes an RNG seed.
- **HP lives on the character, not the fight.** Players and monster spawns both have `hp`/`max_hp` columns. `turnbased` wrote battle damage straight to the `User` row, and nothing resets it afterwards.
- **Stats feed damage.** The ability scores are VIT, STR, DEX, PER and LUC (+1 per 5 levels). Weapons scale with STR or DEX (`weapon_ability`), and the damage formula uses that score with equipment attack (built 2026-12-26, [battles.md](battles.md)).
- **PvP and PvE use the same rules.** The opponent can be a `User` or a `MonsterSpawn`, and both sides are handled the same way. Targeting rules (`specify`, `self_unless_specified`) leave room for allies.
- **Death costs gear.** `handle_death` costs XP and your unequipped items, plus a 10% chance of one equipped item. Lost items go to the monster's monster spawn (searchable battle site). Amulets of life and loss protect you.

**Guesses (not shown by the code, but Alice says they match)**

- The Pokémon part is probably the **turn structure** (pick one move, then the enemy responds), **move sets with side effects**, **status conditions** and **healing items in battle**. It is less likely to be creature collecting or switching. The one hint the other way is the FigJam idea of Prisms capturing monsters to defend territory.
- **HP probably carries over between fights** and recovers outside combat (potions, base, time), like healing between battles in Pokémon. Built since, see [conditions.md](conditions.md).
- **VIT probably sets max HP.** Since 2026-12-26 it is 100 + 20 per level, and VIT does nothing yet.
- **Gear is the character build.** Equipment decides both your moves and your matchups, so loadout choice before a fight ("Change equipment" sits next to "Battle!") is meant to be a key decision.
- **Damage types will eventually meet resistances or weaknesses** (on monster classes or individual monsters). Otherwise there'd be little reason to show them on every action.
- **Monsters will get their own move lists**, probably by class or individual monster.

**Pokémon mechanics with no trace in the code:** speed or priority, limited uses per move (PP), a type-effectiveness chart, switching combatants, and experience shared across a team.

## Design goals

- Turn-based. Each turn the player makes a real decision, and conditions can apply to participants.
- 1v1 for now. PvE first, with PvP supported in the protocol (no PvP UI yet). Group fights are planned.
- From the design docs: real risk, decisions that are tested, and pride in progress. Dying costs you your gear, and the monster picks it up.

## The old one-roll fight (removed 2026-12-26)

`POST /monster_spawns/:id/battle` rolled once to pick the winner, and `GET /monster_spawns/:id/analyze` returned the odds. Both used `BattleHelper` and failed on monsters above level 10. What was worth keeping:

- `User#handle_death` applies the xp penalty, handles the amulets of life and loss, moves unequipped items into the monster spawn's inventory, and has a 10% chance of moving one equipped item there too. Turn-based deaths use it ([death.md](death.md)).
- `User#attack`, `User#defense` and `Monster#defense` add up the stats of gear and monsters. Battles use them since 2026-12-26.
- `BattleHelper2#player_damage_formula` is the draft of the damage formula, based on level, equipment and the weapon's ability score. Battles use a port of it, `PlayerCombat`.

## Not built yet

- **Moves from gear and level.** Everyone has the same placeholder moves. Only the basic attack depends on level, gear and abilities; the damage of the others is fixed.
- **Monster move lists.** The system is there ([battles.md](battles.md), Monsters' abilities), with Bite as the only ability so far.
- **PvP and group fights.** The API refuses battles against players.
- **Showing a battle to others than its player.** The log can already be told from anyone's side, see [battles.md](battles.md).
