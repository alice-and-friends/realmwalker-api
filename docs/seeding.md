# Seeding: getting game content into the database

Monsters, items and trade offers are edited in Google Sheets, exported as CSV files to `lib/seeds`, and imported by `GameContent::Import` (`app/services/game_content`). The import can update a database that has players in it, so there is no need to start from a blank one.

## Commands

| Command | What it does |
|---|---|
| `rake content:preview` | Shows every problem, and what would be created, changed and removed. Writes nothing |
| `rake content:apply` | Does it, or nothing at all if there is a single problem |
| `rake db:seed globals=yes` | Runs the same import, then seeds portraits |
| `rake content:contract` | Writes `config/contract.json`, see The contract with the content workbench |

The preview does the whole import in a transaction and rolls it back, so it shows exactly what `apply` would do. While it runs (a second or so) it holds locks like a real import.

The tests load the seeds through the same import, so a broken CSV file fails the test suite.

## Rules

- **Identity:** a row and a record belong together if they have the same `id`. Rows can be renamed and moved. Never reuse an id. A trade offer belongs to a shop and an item (`item_id`).
- **All or nothing:** one problem, and nothing is written. All problems are listed at once, with the row number in the sheet.
- **Draft** (items): `draft` = TRUE leaves the row out. An item that is already in the game can't go back to being a draft.
- **Retired** (items and monsters): add a `retired` column to the sheet when it's first needed, with TRUE for what leaves the game. The record stays.
  - A retired item is no longer dropped or traded. Players keep the ones they have. Whether they should is still open (Alice, 2026-12-26), so the import doesn't touch them.
  - A retired monster no longer spawns. Its current monster spawns stay until they expire.
- **A row that is gone** is a problem, because it could be a bad export. Retire it instead. Trade offers are the exception: players don't own them, so they are deleted.
- **Names used in code**, such as the starting equipment and what grows in mines, can't be renamed (`GameContent::NamesInCode`). Add a name there when new code looks something up by name.
- **Infinite money:** no shop may buy an item for more than another sells it for.

## The monsters' fight numbers

Alice, 2026-12-26. Each number has a column that the sheet calculates from the level (`..._on_curve`), and next to it one for the monster's own number:

| Columns | In the game | On the curve |
|---|---|---|
| `health_on_curve`, `health` | `monsters.hp` | 10 × level |
| `defense_on_curve`, `defense` | `monsters.defense` | (level + 1) / 5, rounded down |
| `damage_min_on_curve`, `damage_min` | `monsters.min_damage` | half the average, rounded |
| `damage_max_on_curve`, `damage_max` | `monsters.max_damage` | 1.5 × the average, rounded |

The average is 8 × (level / 5)^1.23, rounded, and at least 2. Halves are rounded up.

- **The monster's own number wins** when it is filled in, also with 0. Otherwise the game uses the one on the curve. So `health` can be empty in the sheet, while `monsters.hp` in the database always has a value: the one the game uses.
- All eight columns must be there, and the ones on the curve can't be empty, even next to a number of the monster's own. HP and damage are at least 1, and the minimum damage can't be higher than the maximum.
- The import doesn't check the calculation, so a formula can be changed in the sheet alone.
- **Monster spawns that already exist** use the new defense and damage at once. They keep the HP they were created with.
- The columns were added to `monsters.csv` in the repo first. They must be in the Google Sheet too before it is exported again.

## Action types

`actions` in the items and the monsters sheet says which moves an item or monster has, by their keys in `ActionTypes`, such as `basic_attack, bite_poison`: more than one is separated by commas (Alice, 2026-12-31). An unknown one is a problem. What the moves do, and who can use them when, is in [battles.md](battles.md).

- **Items:** a weapon needs at least one, and any other item can have some. Not possible are moves for monsters only (`bite_poison`) and those that everyone has (`unarmed_strike`, `flee`, `skip`).
- **Monsters:** the list is everything the monster can do, so each needs at least one. It picks one every turn, all as likely: with `basic_attack, bite_poison`, it bites in half of its turns. Not possible are moves that aren't attacks (`flee`, `skip`) and those that use up an item (`health_potion`).
- The column is optional: without it, everything keeps what it has in the database. A new weapon or monster is refused without it.
- It replaces `basic_attack` in the items sheet and `abilities` in the monsters sheet. Those are no longer read. The Google Sheet must have the new columns before it is exported again.

## Item types

`type` in the items sheet is one of the types in `Item::CATEGORIES`, by its key with capitals and spaces: `melee_weapon` is `Melee Weapon`, `plants_and_herbs` is `Plants and Herbs` (Alice, 2026-12-31). The category isn't in the sheet, because each type is in only one. The old types, such as `Weapon`, `Miscellaneous` and `Food and Drink`, are a problem.

- **Worn:** everything in the categories Body Equipment and Weapons (`Item::EQUIPMENT_TYPES`). A melee and a ranged weapon share a slot.
- **Not worn any more:** the Mechanist's Wrench and the Crowbar are tools in the sheet, so they can't be equipped, although they have an attack. Monsters don't drop tools either.
- **Rarity:** equipment can have any. Valuables, tools, keys, and plants and herbs are at most rare, and everything else at most uncommon.

## Immunities and resistances

`immunities` and `resistances`, in both the monsters and the items sheet, are lists of damage types separated by commas, such as `poison, fire`. Possible are all of `DamageTypes::RESISTIBLE`: bludgeoning, piercing, slashing, acid, bleeding, cold, electric, fire, necrotic, poison, psychic and radiant. Only equipment can have them. What they do is in [battles.md](battles.md). The columns are optional: without them, everything keeps what it has in the database.

## The contract with the content workbench

`config/contract.json` lists the words that content may use: action types, shops, classifications, item types, rarities and so on. The content workbench (`~/code/realmwalker/content-workbench`) fills its dropdowns from it, and flags a monster or item that uses a word that is gone. Its button "Update from the game" runs the task and copies the file (Alice, 2026-12-31).

- **After changing one of these lists in the code,** run `rake content:contract` and commit the file. `GameContentContractTest` fails until you do.
- `GameContent::Contract` collects the lists from where the code already has them. The sets and factions in the item sheet aren't in it: the game has no list of them (Alice, 2026-12-31).
- What an action type does is put in words from its effects. A new type of effect needs words in `GameContent::Contract#sentence`.
- `for_monsters` and `for_items` say who can have an action type. The import checks the same.
- `contract_version` is a fingerprint of the content, so it changes by itself.
- The task needs Redis, like everything that starts Rails here, but not the database.

## Notes in the preview

Notes don't stop an import. Besides outdated names, they point out items that players have no way to get: no spawning monster drops them, no shop sells them, and the code doesn't hand them out. An item that this import makes unobtainable gets its own note. Those that already were are listed together. Monsters only ever drop equipment, valuables and creature products (`LootGenerator::DROPPED_TYPES`), so other types need a shop or code. The Acorn is in the list on purpose, although the Squirrel is set to drop it (Alice, 2026-12-26).

## Not imported

- `drop_max_amount`: every item drops one at a time, because the client can't show stacks yet (Alice, 2026-12-26). 13 items have a higher number in the sheet.
- `tags`, `level_legacy`, `lootable`, `writable`, `faction`, `set`, `tier`, `level_req`, `value` and `monsters` are for working in the sheet. If the names in `monsters` don't match the ids in `dropped_by_monsters`, the import says so in a note.

## Next steps (agreed with Alice, 2026-12-26)

1. **Portraits:** `rake db:seed globals=yes` still adds a second set of portraits each time it runs.
2. **Getting the sheets into the repo:** by hand for now (File → Download → CSV). The sheets are only visible to Alice, so a download command would need a Google service account that she shares them with.
3. **Geography** needs its own import. Known problems:
   - About 33,000 of the 3.8 million places are in more than one file, and the last file imported decides their region.
   - Each import adds 10 monster spawns per region. That is probably unnecessary now that `MonsterSpawnCreateWorker` keeps every region at its minimum (Alice), but the tests use those monster spawns.
   - Places that are gone from a file are never removed. Those with something built on them should never be.
   - `SeedHelper#import` in `db/seeds.rb` was meant for bulk imports, but most models had to go one record at a time (`bulk: false`), because their validation depends on records saved before them (Alice, 2026-12-26). The main case: real world locations may not be within 40 m of each other. NPCs have a similar rule per shop type. Proposal: check such rules for the whole file at once, with places already in the database going first, and then insert what's left in bulk.
