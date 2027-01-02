# AGENTS.md

Orientation for AI assistants (and humans) working in `realmwalker-api`, the backend of RealmWalker, a location-based fantasy game. Real-world movement controls where the player is. The game world uses real latitude and longitude, but its content has no relation to real geography. For how the repos fit together, read `~/code/realmwalker/AGENTS.md` (a local file, not in git).

More detail:
- [docs/architecture.md](docs/architecture.md): how the system fits together.
- [docs/combat.md](docs/combat.md): state of the turn-based combat rewrite, its gaps, and the suggested approach.
- [docs/seeding.md](docs/seeding.md): how game content gets from Google Sheets into the database.

## Working agreement

- How Alice likes to work is in `~/code/realmwalker/AGENTS.md`, under Working with Alice. Read it before you change anything.
- **Test every change in Chrome before handing it back (Alice, 2026-12-13).** As a general rule, try each change yourself in Chrome with a phone viewport on the "wonderland" Mac (client at https://localhost:8100, API at https://localhost:3001) before reporting it done. Use API calls and automated tests for logic as well. Where a change has nothing to see in the app yet (for example backend-only work with no endpoint), say so and say how it was tested instead.
- **No production environment (Alice, 2026-12-13).** RealmWalker is an at-home project, so breaking API and schema changes are low risk. Don't add backwards-compatibility shims or careful data migrations. Changing a migration that Alice hasn't run yet, or resetting the dev database, is fine once she agrees. Game content is the exception (Alice, 2026-12-26): importing it must work on a database with players in it.
- Don't commit `.DS_Store`, `myenv/` (Python virtualenv), `.idea/`, `dump.rdb`, `*.pem` or `config/master.key`.
- This repo is public. Passwords and keys go in `.env`, which git ignores, and a new variable also goes in
  `.env.example` with no secret in it. Never write one in a tracked file.
- `.env` was tracked until 2027-01-02. Checking out a commit from before then overwrites your `.env` without asking,
  and going back removes it, so copy it somewhere safe first.

## Rules for all repos

- One focused branch per piece of work, branched from `main`.
- Write tests before the change, in every repo with code. See them fail for the right reason, then implement until they pass.
- All code gets an adversarial Codex review before it goes to Alice. If Codex is out of quota or wrote the code, an independent Claude Sonnet agent reviews it.
- The full test suite passes before any merge, with no exceptions for known failures. Never force-push.
- Bug fixes, tests and docs: merge and push without asking, once tests and review pass.
- Features: Alice tries the built feature on 8100 first. Her yes then covers the merge, push, server restart and cleaning up that feature's merged branches. An OK for a plan isn't approval to merge.
- Dev servers may be restarted, and 8100 switched to a branch, without asking. Tell Alice when 8100 changes: the page reloads, and her uncommitted edits don't show while it runs a branch.
- You may delete your own leftovers: branches merged into `main` and pushed, their clean worktrees, and test databases you created. Ask before deleting anything else.
- Write findings, decisions and future work in the repo's docs.
- Confirm which computer and browser you're on before acting on Alice's machine.
- Never put LAN IPs in docs or commits.

## Stack

- Ruby 3.4.13 (with RVM: `rvm use` reads `.ruby-version`), Rails 8.1 (API only), Puma 7
- PostgreSQL with PostGIS (`activerecord-postgis-adapter`, `rgeo`) and pgcrypto for UUIDs
- Redis, Sidekiq and sidekiq-cron for background and scheduled jobs (`config/schedule.yml`). Keep `connection_pool` below 3 as long as Sidekiq is 7: version 3 crashes its scheduler, and only the timed jobs stop
- Auth0 for authentication (JWT bearer token, cached on `User.access_token`)
- `active_model_serializers` for JSON, `olive_branch` for camelCase/snake_case conversion
- Sentry for error reporting, `rack-attack` for throttling
- Python 3 and osmium for turning OpenStreetMap extracts into location CSVs

## Commands

| Task | Command |
|---|---|
| Create the database | `rake db:create db:migrate` |
| Seed global data (monsters, items, portraits, ...) | `rake db:seed globals=yes` |
| Update monsters, items and trade offers from the CSVs | `rake content:preview`, then `rake content:apply` ([docs/seeding.md](docs/seeding.md)) |
| Update `config/contract.json` for the content workbench | `rake content:contract`, after changing action types, shops, enums and the like |
| Seed geography | `rake db:seed geographies=Sweden,Norway` (or `all`, which is slow) |
| Run the server | `rails s`. In development this listens on http://localhost:3000 and https://localhost:3001 (see Local development) |
| Background jobs | `redis-server`, then `sidekiq`. The web UI is at `/sidekiq` when `SIDEKIQ_WEB_USER` and `SIDEKIQ_WEB_PASSWORD` are set |
| Battle simulator | `rake battlesim`: pick a player and a monster and watch the fight. Saves nothing |
| Tests | `rails test`. Single file: `rails test test/lib/action_resolver_test.rb` |
| Merge a finished branch | `~/code/realmwalker/.agent-tools/merge-feature <branch>`, for both repos. See Merging |
| Lint | `rubocop`. Custom cops are in `lib/rubocop/cops` |
| Geography utilities | `rake geography:list`, `rake geography:stats`, `rake geography:chart` |
| Reset dev environment | `rake dev:reset` |

Tests load the seeds and fixtures, but shouldn't depend on content that Alice may change. Use the starting items every new player gets, Shortsword and Leather Armor (Alice, 2026-12-26), or items that the code itself looks up by name. Every test has moves of its own (`test/support/test_action_types.rb`) instead of the game's, and no monster has an ability unless the test gives it one, so that Alice can change the game's moves freely (Alice, 2026-12-31). Tests about the game's own moves or its real sheets include `RealActionTypes`. Tests about the rules of battle rather than its numbers include `FixedCombatNumbers` (every basic attack does 5, no defense). `DatabaseCleaner` uses deletion and keeps `spatial_ref_sys`. In tests, `ApiController#authorize` uses `User.first` as the current user.

## Merging

Use `~/code/realmwalker/.agent-tools/merge-feature <branch>` for every merge into `main`, for both repos at once. Don't do the steps by hand: the script exists to save tokens (Alice, 2026-12-27). It prints a few lines, so there is no need to read its logs unless it says "Stopped". Give the command a timeout of 10 minutes.

- It doesn't replace the Codex review, or Alice's approval of a feature after trying it. Get those first.
- `~/code/realmwalker/.agent-tools/merge-feature --check <branch>` only checks and tests. Run it when handing a feature to Alice, and the merge after the approval takes seconds, because commits that passed are remembered.
- The branch must have the same name in both repos, contain the latest `main` and have everything committed.
- The script tests the exact commits, pushes and merges them (fast-forward only), restarts the servers on `main`, and removes the branch and its worktree. It keeps a worktree that a program is using, and a server that shows another branch.
- After "Stopped", fix the cause and run the same command again. It carries on where it was.
- It doesn't run migrations, install packages or import content. It prints those under "Left to do".
- Logs, server output and the commits that passed are in `~/code/realmwalker/.agent-tools/review/merge-feature/`.
- The script is a local file, not in git and not covered by this repo's tests. After changing it, run its own: `ruby ~/code/realmwalker/.agent-tools/merge_feature_test.rb`.

## Local development

Learned while debugging the client connection on 2026-12-13.

- In development, Puma listens on two ports: **http://localhost:3000** (`port ENV.fetch('PORT', 3000)`) and **https://localhost:3001** (`ssl_bind` in `config/puma.rb`, only when `Rails.env.development?`). The client (`realmwalker`, served at https://localhost:8100) calls `https://localhost:3001/api`.
- The 3001 certificate is a local mkcert pair in this repo's root: `localhost+4.pem` and `localhost+4-key.pem` (gitignored). To regenerate, run this in `~/code/realmwalker/api`: `mkcert localhost 127.0.0.1 ::1 <your-LAN-IP> <another-LAN-IP>`, then restart `rails s`. Five names make mkcert write exactly the `+4` file names. Replace the placeholders with your LAN IPs, but keep the count at five or update `config/puma.rb`.
- mkcert certificates expire after about 2 years and 3 months. When this one expired (2026-06-26), Chrome rejected :3001 with "Privacy error" and the client silently got no data. Check it with `openssl x509 -in localhost+4.pem -noout -dates`. The current cert is valid until 2029-03-13.
- The client has its own cert pair (`localhost+3*.pem` in its repo). Run each mkcert command in the right repo. See `~/code/realmwalker/client/AGENTS.md`.
- Quick health check: `GET http://localhost:3000/api/v1/users/me` without a token returns 401. That means the server is up.

## Trying the API (Swagger UI)

In development, https://localhost:3001/docs lists every endpoint and can call them. Press Authorize and fill in a
Bearer token (copy it from a request the app makes). The browser remembers it until you log it out there. The
location starts as the one `?debug` uses, and can be changed. The calls are real and change the dev database.
The description is made from the routes (`app/services/openapi_description.rb`), so it has no request fields or
response shapes. Swagger UI itself loads from jsDelivr.

## Conventions (from README and rubocop config)

- **Latitude first** in Ruby code. PostGIS SQL is longitude first: `POINT(longitude latitude)`.
- **No abbreviations** in names (`latitude`, not `lat`).
- **Custom validator names start with `must`**, e.g. `validate :must_be_awesome`.
- "Geography" means a raw OSM dataset before import. "Region" means the category of imported location data.
- **API answers beyond a small hash should use a serializer** in `app/serializers/`, or have a code comment on why they don't
  (Alice, 2026-12-31). It's a should, not a must. As a guide, that is JSON about a record or game object with more than five
  fields, with other objects nested in it, or that more than one endpoint returns. A small hash in the controller is fine for
  the rest, such as errors, `{ battle_id }` and the outer hash around serializers. If a serializer is used in an unusual way,
  a comment should say why, as in `BattleSerializer`. The moves in a battle's answer (`ActionHelper#battle_action`) don't
  follow this yet.
- Use `InventoryTransaction` for item and gold changes. `User#gains_or_loses_gold` is deprecated.

## Gotchas

- `lib/seeds/geographies/_convert_to_csv.py` **runs `git add` and `git commit` itself** after converting a `.osm.pbf` file. Don't run it casually.
- `lib/seeds/geographies/` holds very large files: CSVs up to about 86 MB and `.osm.pbf` files up to 1.3 GB. Don't read or stage it wholesale.
- Users and `realm_locations` (monster spawns, NPCs and other map objects) use UUID primary keys. Most other tables use bigint. Polymorphic references to users or monster spawns must therefore be `type: :uuid`. The `actions` table got this wrong until migration 701 (branch `fix/actions-uuid-references`).
- The `Geolocation` request header is `"<latitude> <longitude>"`. The `?debug` parameter forces a fixed location in Oslo.
- Turn-based combat is in `main` since 2026-12-26 (merged from `wip/turnbased-combat`), so start new combat work from `main`. Keep `turnbased` (the old battle narrator) and `turnbased-take2`. `development`, `staging` and `production` also exist, but are old.

## Future work

- **Overhaul the auth flow** (Alice, 2026-12-13). Things noticed in `Api::V1::ApiController#authorize`, all unchanged:
  - If Auth0 token validation fails, it renders `status: :err.status`, which calls `.status` on the symbol `:err`. That raises, so an invalid token probably gives a 500 instead of a 401.
  - Each new access token triggers a call to Auth0's userinfo endpoint (rate limited, and handled with a 429). The user is then found or created **by email** and the token cached on `User.access_token`.
  - In tests, `authorize` returns `User.first` and skips auth entirely, so the auth path has no test coverage.
  - Client-side notes are in `~/code/realmwalker/client/AGENTS.md` under Future work.

## Naming
- A single monster on the map is a `MonsterSpawn`. Older commits and notes call it a "dungeon" (renamed 2026-12-30), and
  Alice may later use "Dungeon" for a group of MonsterSpawns. Old migrations keep the old word.

## Item stacks
`inventory_items.quantity` holds how many of a stackable item (`items.stackable`) a row is. Only players and bases stack
(`Inventory#holds_stacks?`); renewables and monster spawns keep their rows. Add items with `Inventory#receive` or
`Inventory#take_in`, and use them up with `InventoryItem#take!`, never `create!`/`destroy!`, or stacks don't form or
vanish whole. Count with `sum(:quantity)`, not `count`.
