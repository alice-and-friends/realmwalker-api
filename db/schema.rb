# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 715) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pgcrypto"
  enable_extension "postgis"

  create_table "actions", force: :cascade do |t|
    t.bigint "battle_id"
    t.integer "sequence"
    t.jsonb "input_data", default: {}
    t.jsonb "result_data", default: {}
    t.datetime "executed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "actor_type", null: false
    t.uuid "actor_id", null: false
    t.string "target_type"
    t.uuid "target_id"
    t.string "action_type_key", null: false
    t.index ["action_type_key"], name: "index_actions_on_action_type_key"
    t.index ["actor_type", "actor_id"], name: "index_actions_on_actor"
    t.index ["battle_id"], name: "index_actions_on_battle_id"
    t.index ["target_type", "target_id"], name: "index_actions_on_target"
  end

  create_table "battle_rounds", force: :cascade do |t|
    t.bigint "battle_id", null: false
    t.integer "turn", null: false
    t.jsonb "events", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["battle_id", "turn"], name: "index_battle_rounds_on_battle_id_and_turn", unique: true
  end

  create_table "battles", force: :cascade do |t|
    t.uuid "player_id", null: false
    t.string "opponent_type", null: false
    t.uuid "opponent_id", null: false
    t.string "winner_type"
    t.uuid "winner_id"
    t.string "status", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "end_reason"
    t.datetime "ended_at"
    t.jsonb "rewards"
    t.index ["opponent_type", "opponent_id"], name: "index_battles_on_opponent"
    t.index ["player_id", "opponent_id", "status"], name: "index_battles_on_player_id_and_opponent_id_and_status"
    t.index ["player_id"], name: "index_battles_on_player_id"
    t.index ["status", "updated_at"], name: "index_battles_on_status_and_updated_at"
    t.index ["status"], name: "index_battles_on_status"
    t.index ["winner_id", "opponent_id", "status"], name: "index_battles_on_winner_id_and_opponent_id_and_status"
    t.index ["winner_type", "winner_id"], name: "index_battles_on_winner"
  end

  create_table "condition_ticks", force: :cascade do |t|
    t.string "subject_type", null: false
    t.uuid "subject_id", null: false
    t.bigint "condition_id"
    t.string "condition_key", null: false
    t.string "source_type"
    t.uuid "source_id"
    t.datetime "due_at", null: false
    t.integer "hp_before"
    t.integer "hp_delta"
    t.integer "hp_after"
    t.integer "overkill", default: 0, null: false
    t.integer "overheal", default: 0, null: false
    t.datetime "created_at", null: false
    t.string "trigger", default: "time", null: false
    t.string "event", default: "tick", null: false
    t.string "effect_type", null: false
    t.jsonb "result", default: {}, null: false
    t.index ["condition_id"], name: "index_condition_ticks_on_condition_id"
    t.index ["source_type", "source_id"], name: "index_condition_ticks_on_source"
    t.index ["subject_type", "subject_id", "due_at"], name: "index_condition_ticks_on_subject_and_due_at"
    t.index ["subject_type", "subject_id"], name: "index_condition_ticks_on_subject"
  end

  create_table "conditions", force: :cascade do |t|
    t.string "subject_type", null: false
    t.uuid "subject_id", null: false
    t.string "key", null: false
    t.string "source_type"
    t.uuid "source_id"
    t.bigint "source_action_id"
    t.string "timing", default: "time", null: false
    t.integer "tick_interval_seconds", null: false
    t.integer "stacks", default: 1, null: false
    t.datetime "applied_at", null: false
    t.datetime "last_ticked_at"
    t.datetime "next_tick_at", null: false
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "paused_at"
    t.bigint "battle_id"
    t.index ["battle_id"], name: "index_conditions_on_battle_id"
    t.index ["source_action_id"], name: "index_conditions_on_source_action_id"
    t.index ["source_type", "source_id"], name: "index_conditions_on_source"
    t.index ["subject_type", "subject_id", "key", "source_type", "source_id", "battle_id"], name: "index_conditions_on_subject_key_source_and_battle", unique: true, where: "(battle_id IS NOT NULL)"
    t.index ["subject_type", "subject_id", "key", "source_type", "source_id"], name: "index_conditions_on_subject_key_and_source", unique: true, where: "(battle_id IS NULL)"
    t.index ["subject_type", "subject_id", "next_tick_at"], name: "index_conditions_on_subject_and_next_tick_at"
    t.index ["subject_type", "subject_id"], name: "index_conditions_on_subject"
  end

  create_table "events", force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.datetime "start_at"
    t.datetime "finish_at"
    t.boolean "announce", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "inventories", force: :cascade do |t|
    t.uuid "user_id"
    t.uuid "realm_location_id"
    t.integer "gold", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["realm_location_id"], name: "index_inventories_on_realm_location_id", unique: true
    t.index ["user_id"], name: "index_inventories_on_user_id", unique: true
  end

  create_table "inventory_items", force: :cascade do |t|
    t.bigint "inventory_id", null: false
    t.bigint "item_id", null: false
    t.bigint "writing_id"
    t.boolean "is_equipped", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "quantity", default: 1, null: false
    t.index ["inventory_id"], name: "index_inventory_items_on_inventory_id"
    t.index ["item_id"], name: "index_inventory_items_on_item_id"
    t.index ["writing_id"], name: "index_inventory_items_on_writing_id"
    t.check_constraint "quantity > 0", name: "inventory_items_quantity_positive"
  end

  create_table "inventory_transactions", force: :cascade do |t|
    t.string "description", null: false
    t.jsonb "create_items", default: []
    t.jsonb "transfer_items", default: []
    t.jsonb "destroy_items", default: []
    t.jsonb "add_gold", default: []
    t.jsonb "transfer_gold", default: []
    t.jsonb "subtract_gold", default: []
    t.string "status", default: "staged", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "items", id: :serial, force: :cascade do |t|
    t.string "name", null: false
    t.string "type", null: false
    t.string "icon", null: false
    t.boolean "stackable", default: false, null: false
    t.string "rarity"
    t.integer "dropped_by_monsters", default: [], array: true
    t.integer "drop_max_amount", default: 1, null: false
    t.string "weapon_ability"
    t.boolean "two_handed", default: false, null: false
    t.integer "attack", limit: 2, default: 0
    t.integer "defense", limit: 2, default: 0
    t.string "classification_bonus"
    t.integer "classification_attack_bonus", limit: 2, default: 0
    t.integer "classification_defense_bonus", limit: 2, default: 0
    t.float "xp_bonus", default: 0.0
    t.float "loot_bonus", default: 0.0
    t.boolean "consumable", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "immunities", default: [], null: false, array: true
    t.string "resistances", default: [], null: false, array: true
    t.index ["name"], name: "index_items_on_name", unique: true
  end

  create_table "monster_items", force: :cascade do |t|
    t.bigint "monster_id", null: false
    t.bigint "item_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["item_id"], name: "index_monster_items_on_item_id"
    t.index ["monster_id", "item_id"], name: "index_monster_items_on_monster_id_and_item_id", unique: true
    t.index ["monster_id"], name: "index_monster_items_on_monster_id"
  end

  create_table "monster_spawn_searches", force: :cascade do |t|
    t.uuid "user_id", null: false
    t.uuid "realm_location_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["realm_location_id"], name: "index_monster_spawn_searches_on_realm_location_id"
    t.index ["user_id", "realm_location_id"], name: "index_monster_spawn_searches_on_user_id_and_realm_location_id", unique: true
    t.index ["user_id"], name: "index_monster_spawn_searches_on_user_id"
  end

  create_table "monsters", force: :cascade do |t|
    t.string "name", null: false
    t.string "description", null: false
    t.integer "level", null: false
    t.string "classification", null: false
    t.boolean "auto_spawn", default: true, null: false
    t.boolean "drops_gold", default: true, null: false
    t.string "spawn_time"
    t.text "tags", default: [], array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "hp", null: false
    t.integer "defense", null: false
    t.integer "min_damage", null: false
    t.integer "max_damage", null: false
    t.string "abilities", default: [], null: false, array: true
    t.string "immunities", default: [], null: false, array: true
    t.string "resistances", default: [], null: false, array: true
    t.index ["name"], name: "index_monsters_on_name", unique: true
  end

  create_table "npcs_trade_offer_lists", id: false, force: :cascade do |t|
    t.uuid "npc_id"
    t.bigint "trade_offer_list_id"
    t.index ["npc_id"], name: "index_npcs_trade_offer_lists_on_npc_id"
    t.index ["trade_offer_list_id"], name: "index_npcs_trade_offer_lists_on_trade_offer_list_id"
  end

  create_table "portraits", force: :cascade do |t|
    t.string "name"
    t.string "species", default: [], array: true
    t.string "genders", default: [], array: true
    t.string "groups", default: [], array: true
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "real_world_locations", force: :cascade do |t|
    t.string "type", null: false
    t.string "ext_id"
    t.geography "coordinates", limit: {srid: 4326, type: "st_point", geographic: true}
    t.string "region", null: false
    t.float "latitude", null: false
    t.float "longitude", null: false
    t.string "timezone"
    t.jsonb "tags"
    t.string "source_file"
    t.integer "relevance_grade", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["coordinates"], name: "index_real_world_locations_on_coordinates", using: :gist
    t.index ["ext_id"], name: "index_real_world_locations_on_ext_id", unique: true
    t.index ["latitude", "longitude"], name: "index_real_world_locations_on_latitude_and_longitude", unique: true
    t.index ["region"], name: "index_real_world_locations_on_region"
    t.index ["type"], name: "index_real_world_locations_on_type"
  end

  create_table "realm_locations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "type"
    t.string "sub_type"
    t.bigint "real_world_location_id", null: false
    t.geography "coordinates", limit: {srid: 4326, type: "st_point", geographic: true}
    t.string "timezone"
    t.string "region", null: false
    t.string "name"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "owner_id"
    t.string "species"
    t.string "gender", limit: 1
    t.string "role"
    t.bigint "portrait_id"
    t.bigint "monster_id"
    t.string "status"
    t.integer "level"
    t.integer "hp"
    t.integer "max_hp"
    t.datetime "defeated_at"
    t.string "expiry_job_id"
    t.datetime "expires_at"
    t.string "runestone_id"
    t.bigint "writing_id"
    t.datetime "captured_at"
    t.datetime "conditions_paused_at"
    t.datetime "hp_regen_settled_at"
    t.float "hp_regen_progress", default: 0.0, null: false
    t.index ["coordinates"], name: "index_realm_locations_on_coordinates", using: :gist
    t.index ["monster_id"], name: "index_realm_locations_on_monster_id"
    t.index ["owner_id"], name: "index_realm_locations_on_owner_id", unique: true
    t.index ["portrait_id"], name: "index_realm_locations_on_portrait_id"
    t.index ["real_world_location_id"], name: "index_realm_locations_on_real_world_location_id", unique: true
    t.index ["region"], name: "index_realm_locations_on_region"
    t.index ["role"], name: "index_realm_locations_on_role"
    t.index ["status"], name: "index_realm_locations_on_status"
    t.index ["type"], name: "index_realm_locations_on_type"
    t.index ["writing_id"], name: "index_realm_locations_on_writing_id"
  end

  create_table "spooks", force: :cascade do |t|
    t.uuid "npc_id", null: false
    t.uuid "monster_spawn_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["monster_spawn_id"], name: "index_spooks_on_monster_spawn_id"
    t.index ["npc_id"], name: "index_spooks_on_npc_id"
  end

  create_table "trade_offer_lists", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
  end

  create_table "trade_offers", force: :cascade do |t|
    t.bigint "item_id"
    t.integer "buy_offer"
    t.integer "sell_offer"
    t.bigint "trade_offer_list_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["item_id"], name: "index_trade_offers_on_item_id"
    t.index ["trade_offer_list_id"], name: "index_trade_offers_on_trade_offer_list_id"
  end

  create_table "users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "email", null: false
    t.string "auth0_user_id", null: false
    t.json "auth0_user_data"
    t.json "preferences"
    t.text "access_token"
    t.datetime "access_token_expires_at", precision: nil
    t.string "display_name"
    t.bigint "portrait_id"
    t.integer "xp", default: 0
    t.integer "level", default: 1
    t.integer "hp", null: false
    t.integer "max_hp", null: false
    t.text "ability_score_improvements", default: [], array: true
    t.text "achievements", default: [], array: true
    t.text "discovered_runestones", default: [], array: true
    t.datetime "reward_claimed_at", precision: nil
    t.integer "reward_streak", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "conditions_paused_at"
    t.datetime "hp_regen_settled_at"
    t.float "hp_regen_progress", default: 0.0, null: false
    t.index ["auth0_user_id"], name: "index_users_on_auth0_user_id", unique: true
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["portrait_id"], name: "index_users_on_portrait_id"
  end

  create_table "writings", force: :cascade do |t|
    t.string "title", default: "", null: false
    t.string "author_name", default: "", null: false
    t.text "body", default: "", null: false
    t.uuid "author_id"
    t.boolean "core_content", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["author_id"], name: "index_writings_on_author_id"
  end

  add_foreign_key "battle_rounds", "battles"
  add_foreign_key "battles", "users", column: "player_id"
  add_foreign_key "conditions", "battles"
  add_foreign_key "inventory_items", "inventories"
  add_foreign_key "inventory_items", "items"
  add_foreign_key "inventory_items", "writings"
  add_foreign_key "monster_items", "items"
  add_foreign_key "monster_items", "monsters"
  add_foreign_key "monster_spawn_searches", "realm_locations"
  add_foreign_key "monster_spawn_searches", "users"
  add_foreign_key "npcs_trade_offer_lists", "realm_locations", column: "npc_id"
  add_foreign_key "realm_locations", "portraits"
  add_foreign_key "realm_locations", "users", column: "owner_id"
  add_foreign_key "realm_locations", "writings"
  add_foreign_key "spooks", "realm_locations", column: "monster_spawn_id"
  add_foreign_key "spooks", "realm_locations", column: "npc_id"
  add_foreign_key "trade_offers", "items"
  add_foreign_key "users", "portraits"
  add_foreign_key "writings", "users", column: "author_id"
end
