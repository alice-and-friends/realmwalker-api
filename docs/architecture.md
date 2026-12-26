# Architecture

`realmwalker-api` is a JSON API consumed by the Angular + Ionic client. The player's phone sends its position, and the server decides what exists around them and resolves what they do there.

## Request flow

1. `Api::V1::ApiController#authorize` reads the `Authorization: Bearer <token>` header. If the token matches a cached `User.access_token`, that user is used. Otherwise the server validates the token with Auth0, fetches the profile, and finds or creates the `User` by email.
2. Location-aware endpoints call `geolocate`, which reads the `Geolocation: "<latitude> <longitude>"` header into `@current_user_geolocation`, an RGeo point.
3. Controllers live in `app/controllers/api/v1/` and render through serializers in `app/serializers/`.

`GET /api/v1/home` is the main loop endpoint. It calls `ActivePlayerArea.activate`, which tops up dungeons near the player and enqueues `AreaActivationWorker` to place shop and castle NPCs nearby. It then returns everything within `RealmLocation::PLAYER_VISION_RADIUS` (10 km), plus active and upcoming events. Returned locations are marked "seen" asynchronously.

## World model

| Layer | Model | Notes |
|---|---|---|
| Real-world points | `RealWorldLocation` | Imported OSM points of interest, each with `type` (unassigned, shop, castle, ley_line, runestone, renewable, ...), `region`, `timezone` and `relevance_grade` |
| Game objects on the map | `RealmLocation` (STI base, UUID keys) | Each sits on one `RealWorldLocation` |
| | `Dungeon` | A monster encounter. Has `hp`, `max_hp`, `conditions`, `level` and `status` (active, defeated, expired), plus its own `Inventory` that holds loot and gear dropped by dead players |
| | `Npc` | Shopkeepers and castles with `TradeOfferList`s. Can be "spooked" (closed) by nearby dungeons (`Spook`) |
| | `LeyLine`, `Runestone`, `Renewable`, `Base` | Capturable, collectible, regrowing and player-built locations |
| Player | `User` | `hp`, `max_hp`, `conditions`, xp and level, ability scores (`AbilityScores` concern), `Inventory`, equipment, achievements, discovered runestones |
| Content | `Monster`, `Item`, `MonsterItem`, `TradeOffer`, `Writing`, `Portrait`, `Event` | Seeded from `lib/seeds/*.csv` and `db/seeds.rb`, see [seeding.md](seeding.md) |
| Economy | `Inventory`, `InventoryItem`, `InventoryTransaction`, `LootContainer`, `LootGenerator` | Use `InventoryTransaction` for every item or gold change |

## Background jobs (Sidekiq)

Scheduled in `config/schedule.yml`:
- `DungeonCreateWorker` (every 2 minutes) keeps each region at `Dungeon.min_active_dungeons`.
- `DungeonExpirationScheduler` (every 2 minutes) schedules expiry for old, defeated or wrong-time-of-day dungeons. `DungeonExpirationWorker` then expires each one 10 minutes later, unless that was cancelled in the meantime (a defeat does that): it only acts if the dungeon's `expiry_job_id` is its own.
- A battle site (a defeated dungeon) has `goneAt` in its JSON: when it leaves the map, 2 days and 10 minutes after the defeat (`Dungeon#gone_at`). Because the scheduler runs every 2 minutes, it can be up to 2 minutes later; once the job is planned, `goneAt` is its exact time.
- `POST /dungeons/:id/search` answers `{ dungeon, loot }`, with `loot` as in a won battle ([battles.md](battles.md)). It locks the dungeon, so requests at the same moment can't give the finds twice.
- `DungeonDestroyWorker` (hourly) deletes long-expired dungeons, except those in an ongoing battle.
- `EventsScheduler` (daily) schedules the full-moon event, which spawns werecreatures.

Ad hoc jobs: `AreaActivationWorker`, `LocationRelevanceWorker`, `RenewableGrowthWorker` (reschedules itself, and only one is ever scheduled), `LycanthropeExpirationWorker`.

Queues: `environment-fast`, `environment-normal`, `default`, `slow`.

## Geodata pipeline

`lib/seeds/geographies/_convert_to_csv.py <file.osm.pbf>` runs osmium with a tag filter (amenity, historic, leisure, tourism and so on). It drops points within 25 m of each other, writes `<Name>.csv` (`ext_id, coordinates, tags`), and **commits the CSV to git automatically**. `rake db:seed geographies=...` imports the CSVs as `RealWorldLocation`s.

## Real-time

Action Cable is configured (async in development, Redis in production), but no channels exist beyond the generated `ApplicationCable` stubs. Everything is request and response today.

## Combat

See [combat.md](combat.md).
