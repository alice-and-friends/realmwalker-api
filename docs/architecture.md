# Architecture

`realmwalker-api` is a JSON API consumed by the Angular + Ionic client. The player's phone sends its position, and the server decides what exists around them and resolves what they do there.

## Request flow

1. `Api::V1::ApiController#authorize` reads the `Authorization: Bearer <token>` header. If the token matches a cached `User.access_token`, that user is used. Otherwise the server validates the token with Auth0, fetches the profile, and finds or creates the `User` by email.
2. Location-aware endpoints call `geolocate`, which reads the `Geolocation: "<latitude> <longitude>"` header into `@current_user_geolocation`, an RGeo point.
3. Controllers live in `app/controllers/api/v1/` and render through serializers in `app/serializers/`.

`GET /api/v1/home` is the main loop endpoint. It calls `ActivePlayerArea.activate`, which tops up monster spawns near the player and enqueues `AreaActivationWorker` to place shop and castle NPCs nearby. It then returns everything within `RealmLocation::PLAYER_VISION_RADIUS` (10 km), plus active and upcoming events. Returned locations are marked "seen" asynchronously.

## World model

| Layer | Model | Notes |
|---|---|---|
| Real-world points | `RealWorldLocation` | Imported OSM points of interest, each with `type` (unassigned, shop, castle, ley_line, runestone, renewable, ...), `region`, `timezone` and `relevance_grade` |
| Game objects on the map | `RealmLocation` (STI base, UUID keys) | Each sits on one `RealWorldLocation` |
| | `MonsterSpawn` | A monster encounter. Has `hp`, `max_hp`, `conditions`, `level` and `status` (active, defeated, expired), plus its own `Inventory` that holds loot and gear dropped by dead players |
| | `Npc` | Shopkeepers and castles with `TradeOfferList`s. Can be "spooked" (closed) by nearby monster spawns (`Spook`) |
| | `LeyLine`, `Runestone`, `Renewable`, `Base` | Capturable, collectible, regrowing and player-built locations |
| Player | `User` | `hp`, `max_hp`, `conditions`, xp and level, ability scores (`AbilityScores` concern), `Inventory`, equipment, achievements, discovered runestones |
| Content | `Monster`, `Item`, `MonsterItem`, `TradeOffer`, `Writing`, `Portrait` | Seeded from `lib/seeds/*.csv` and `db/seeds.rb`, see [seeding.md](seeding.md) |
| Economy | `Inventory`, `InventoryItem`, `InventoryTransaction`, `LootContainer`, `LootGenerator` | Use `InventoryTransaction` for every item or gold change |

## Background jobs (Sidekiq)

Scheduled in `config/schedule.yml`:
- `MonsterSpawnCreateWorker` (every 2 minutes) keeps each region at `MonsterSpawn.min_active_monster_spawns`.
- `MonsterSpawnExpirationScheduler` (every 2 minutes) schedules expiry for old, defeated or wrong-time-of-day monster spawns, and for the monsters of an event that is over. `MonsterSpawnExpirationWorker` then expires each one 10 minutes later, unless that was cancelled in the meantime (a defeat does that): it only acts if the monster spawn's `expiry_job_id` is its own.
- A battle site (a defeated monster spawn) has `goneAt` in its JSON: when it leaves the map, 2 days and 10 minutes after the defeat (`MonsterSpawn#gone_at`). Because the scheduler runs every 2 minutes, it can be up to 2 minutes later; once the job is planned, `goneAt` is its exact time.
- `POST /monster_spawns/:id/search` answers `{ monster_spawn, loot }`, with `loot` as in a won battle ([battles.md](battles.md)). It locks the monster spawn, so requests at the same moment can't give the finds twice.
- `MonsterSpawnDestroyWorker` (hourly) deletes long-expired monster spawns, except those in an ongoing battle.

Ad hoc jobs: `AreaActivationWorker`, `LocationRelevanceWorker`, `RenewableGrowthWorker` (reschedules itself, and only one is ever scheduled).

Queues: `environment-fast`, `environment-normal`, `default`, `slow`.

## Events

An event, such as the full moon or the night, is described in one place: `Event::DEFINITIONS` in `app/models/event.rb`, with its text, schedule and effects. How to add one is at the top of that file.
- Nothing is saved or scheduled. The clock decides whether an event is active, so it can't be missed while the server or Sidekiq is down.
- Each event says which clock it follows (Alice, 2026-12-30: expect both kinds). `:server` is UTC and the same moment for everyone, like the full moon (13th to 15th of every month). `:local` is the time zone of each place, like the night (21:00 to 08:00).
- The rest of the game asks what the active events change (`Event.effects`) and doesn't name them.
- To try one in development, start the API and Sidekiq with `FORCE_EVENTS=full_moon`.

## Geodata pipeline

`lib/seeds/geographies/_convert_to_csv.py <file.osm.pbf>` runs osmium with a tag filter (amenity, historic, leisure, tourism and so on). It drops points within 25 m of each other, writes `<Name>.csv` (`ext_id, coordinates, tags`), and **commits the CSV to git automatically**. `rake db:seed geographies=...` imports the CSVs as `RealWorldLocation`s.

## Real-time

Action Cable is configured (async in development, Redis in production), but no channels exist beyond the generated `ApplicationCable` stubs. Everything is request and response today.

## Combat

See [combat.md](combat.md).
