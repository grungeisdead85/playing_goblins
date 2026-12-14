--@ module = true
-- internal/playing_goblins/trade.lua
-- ==========================================
-- PLAYING GOBLINS: PRISONER TRADING AND DYNAMIC PRICING
-- ==========================================
-- Started automatically by playing-goblins.lua whenever this mod is active
-- in the loaded world (zero user setup):
--   1. Dynamic creature pricing (on_world_loaded / apply_petvalues): raises
--      caste.misc.petvalue for EQUIPS / CAN_LEARN creatures before Prepare
--      Carefully so embark pet costs and Trade Depot cage prices reflect
--      capability and size rather than vanilla's arbitrary petvalue=1.
--   2. Native caravan prisoner trade (start / stop in Fortress Mode):
--      populates BABYSNATCHER civs' entity.resources.animals.pet_races /
--      pet_castes with sapient captive races while a BABYSNATCHER fort is
--      loaded (and strips them on world load / map unload so Prepare
--      Carefully never shows sapients). DF's own caravan spawner builds,
--      cages, loads, and values the captives natively with zero scripted
--      unit creation, and the Emissary trade-agreement screen lets players
--      request specific captive races. Once bought or seized, the poll
--      converts them from temporary tame trade stock into unbroken red
--      caged prisoners ready for the dungeon and Enslave.
--
-- ==========================================
-- MEASURED 53.17 MECHANICS (read from Dwarf Fortress.exe 53.17, 2026-12)
-- ==========================================
--
-- 1. SYMMETRIC DIPLOMACY & CARAVAN SCHEDULING (NO ENGINE OVERRIDE NEEDED)
--    * Embark Neighbors panel (0x14108f990): reads status array at
--      param_1+0x248: 0 = "war", 1/2 = "hostile", 3 = "no trade", 4 = normal.
--    * Embark Neighbors calculator (0x14108e5a0):
--        - Active war (diplomacy.state.relation == 1 or 5) -> "war".
--        - Compatibility check: historical_entity.flags[26] must match, and
--          either same race or both have creature_raw_flags[89]
--          (HAS_ANY_INTELLIGENT_SPEAKS).
--        - Symmetric XOR on entity_raw_flags[7] (BABYSNATCHER, +0x3A0 byte+0
--          mask 0x80) and entity_raw_flags[8] (ITEM_THIEF, +0x3A0 byte+1
--          mask 0x01) unless relation is 3 or 4.
--    * Fortress Mode seasonal tick (0x140e517f0, cur_season_tick == 0):
--        - Walks neighbor civs (he.flags & 0x10 == 0, neighbor or player_civ).
--        - Runs the exact same symmetric BABYSNATCHER / ITEM_THIEF XOR plus
--          entity_raw_flags[2] (LAYER_LINKED).
--        - Hostile civs route to 0x140e77690 (sieges/ambushes via
--          0x140118470 -> 0x140111b00; BABYSNATCHER bit 7 only chooses the
--          "vile force of darkness" banner).
--        - Peaceful matching civs check entity_raw.active_season[cur_season]
--          (+0x37A6) and route to 0x140e75100 to queue Caravan timed_events
--          (global timed_events @ 0x1426BE068). GOBLIN_PLAYABLE and EVIL
--          have all four active seasons; AACO's PLAINS_BARBAROUS has
--          Summer/Winter.
--
-- 2. NATIVE CARAVAN CAGED-ANIMAL PIPELINE (ZERO SCRIPTED UNIT SPAWNING)
--    * Caravan spawner (0x140e5ac00, plotinfo.caravans @ 0x1423B3738):
--        - No BABYSNATCHER lockout. Checks climate-valid pack_animal_races
--          or wagon_puller_races + wagon_races, spawns merchants/carriers,
--          calls 0x140e6c350 to load goods, then sweeps new world.items.all
--          entries to tally caravan.import_value and flag trade goods.
--    * Pet pool filter (0x140e6c000 -> 0x14096e9f0):
--        - Walks entity.resources.animals.pet_races (+0xB38) and
--          pet_castes (+0xBE0).
--        - Checks ONLY map temperature range (caste +0x468 / +0x46A) and,
--          if creature_raw_flags[70] (SMALL_RACE) is set, rejects castes
--          with IMMOLATE (28), GNAWER (45), or VERMIN_MICRO (103).
--        - Never requires PET or PET_EXOTIC, so sapient (race, caste) pairs
--          placed in pet_races / pet_castes are spawned natively by DF.
--    * Goods loader -> caged animal (0x140e6c350 -> 0x140e70b50 case 0x18):
--        - Cage item: flags.foreign = true, flags.trader = true,
--          ENTITY_ITEMOWNER = caravan.entity, moved into carrier inventory.
--        - Caged unit (non-histfig via 0x141392270; breaking.lua promotes
--          via u:create_nemesis(0, 1, false) when enslaved):
--            civ_id = caravan.entity, profession = STANDARD (0x66),
--            flags1 |= forest | tame | incoming,
--            flags2 |= locked_in_for_trading,
--            training_level = Domesticated (7),
--            RevertWildTimer (0x32) = 100800 (0x189C0),
--            unit.id pushed into caravan.animals (+0x20D8).
--
-- 3. CAGED-UNIT TRADE VALUE FORMULA
--    * Item/cage value (0x140c7dd10): sums cage item value, recurses on
--      CONTAINS_ITEM (type 10), and adds 0x1413bd9f0(unit, caravan) for
--      CONTAINS_UNIT (type 9).
--    * Caged unit value (0x1413bd9f0):
--        - Base = caste.misc.petvalue (+0x4AC).
--        - Multiplies by 2 if unit.profession == 0x62 (TRAINED_HUNTER) or
--          0x63 (TRAINED_WAR). [Phase 2 hook: broken slaves traded in cages
--          double in value natively inside DF.]
--        - Divides by caste.misc.petvalue_divisor (+0x500) if > 1.
--        - Scales by caravan.sell_prices.price[Pets][idx] (price / 128 when
--          > 128) where idx is the (race, caste) index in pet_races without
--          a bounds check, so any existing sell_prices[Pets] vector must
--          stay >= #pet_races (padded with 128 = 1.0x).
--    * Embark pet cost (Prepare Carefully) reads ~half of caste.misc.petvalue
--      (creature_playing_goblins_pets.txt). Running apply_petvalues() on
--      SC_WORLD_LOADED keeps embark pet prices in sync with Trade Depot
--      prices. Formula uses immutable traits only and never lowers a higher
--      raw value, so reloads never drift.
--
-- 4. SELL-SIDE DEPOT HAUL, MIGRANT & DEPARTURE GUARDS (DF 53.17, 2026-12-09)
--    * BringItemToDepot uncage (0x140dc3f80 @ 0x140dc4159 -> 0x141391030):
--        - On pickup (job_type == 0x0f, job.flags.fetching), DF walks every
--          CONTAINS_UNIT ref on the cage and calls 0x14138ee10(race, caste),
--          which checks caste_raw_flags.PET (54) and PET_EXOTIC (55).
--        - Any occupant failing that check is immediately uncaged via
--          0x14137f3d0 (JailReleased) and placed at the hauler's tile.
--        - sync_bring_to_depot_guard() flips PET_EXOTIC = true ONLY during
--          the 1-3 ticks a hauler is within 2 tiles fetching a sapient cage,
--          persists active flips in state.temp_pet_exotic (so saving on the
--          pickup tick restores cleanly on reload), and clears them on the
--          tick after pickup.
--    * Migrant wave pets (0x140e5eb00 @ 0x140e60581):
--        - Migrants pull free uncaged pets from player_civ's pet_races /
--          pet_castes. sync_migrant_pet_guard() strips captive entries from
--          player_civ while a Migrants timed_event is within 5 season-ticks
--          (leaving caravan sell_prices intact) and restores them once clear.
--    * Caravan departure with sold sapients (0x140aa20b0 @ 0x140aa2f52):
--        - When a leaving carrier belongs to a BABYSNATCHER civ, DF takes
--          its kidnapper branch instead of its trade-export branch: logs a
--          bogus abduction event, announces "A kidnapper has made off with",
--          strips SLAVE (4) / PRISONER (6) entity links, hits fort family
--          members with LoveSeparated (6), and skips caravan export wealth.
--        - sync_departure_guard() temporarily clears BABYSNATCHER on the
--          carrier's entity_raw while within 3 tiles of a map edge carrying
--          a sold_captives cage (never across season rollover, persisted in
--          state.temp_clear_bs). DF then runs its clean trade-export branch
--          (crediting 1x / 2x value, setting cleanup_1 alive off-map), and
--          finalize_sold_captive() writes clean SLAVE / FORMER_SLAVE entity
--          links and a Settled CHANGE_HF_STATE event at a buyer-civ site
--          without touching family links (Ancestry-safe).
--    * Pre-broken / combat-trained caravan stock (Phase 2):
--        - In goblin forts, arriving BABYSNATCHER caravan captives roll a
--          chance to be SemiWild pre-broken slaves (1x) or TRAINED_WAR /
--          TRAINED_HUNTER slaves (native 2x via 0x1413bd9f0). When bought or
--          seized, they stay caged and are registered via
--          slavery.adopt_bought_slave() with clean homeland/seller/fort
--          history links.
--    * Directly built bought cages:
--        - DF leaves cage.flags.foreign = true on bought cages and spawns
--          caravan caged units at pos = (-30000,-30000,-30000). Both are
--          harmless for breaking: 0x140a24f50 reads the cage's position via
--          0x14137fd40 rather than unit.pos.
--    * Reload guard (playing-goblins.lua):
--        - Running the CLI command re-executes top-level module code;
--          on_world_loaded() only calls strip_captive_pets() when no fort
--          map is loaded so Prepare Carefully stays clean without wiping
--          active fort pools.
--
-- 5. STRUCT OFFSETS (DF 53.17)
--    * historical_entity: entity_raw=+0x8, flags=+0x9C, entity_links=+0xB8,
--      pet_races=+0xB38, pet_castes=+0xBE0, relations=+0xFB0
--    * entity_raw: flags=+0x3A0, active_season=+0x37A6,
--      progress_trigger=+0x37AA, values=+0x37E4
--    * caravan_state: trade_state=+0x8, entity=+0xC, flags=+0x20C0,
--      import_value=+0x20C4, animals=+0x20D8, sell_prices=+0x20F0,
--      buy_prices=+0x20F8, goods=+0x2100
-- ==========================================

local repeatUtil = require('repeat-util')
local utils      = require('utils')

local SITE_KEY        = 'playing_goblins_trade'
local REPEAT_KEY      = 'playing_goblins_trade'
local REPEAT_FAST_KEY = 'playing_goblins_trade_fast'
local POLL_TICKS      = 10

local CONFIG = {
    -- Dynamic petvalue:
    --   base  = (EQUIPS and CAN_LEARN) and 400 or 250; +100 if CAN_SPEAK
    --   value = round_to_25(base + 1.5 * sqrt(adult_body_size) + large_bonus)
    --   large_bonus (EQUIPS + CAN_LEARN over 8000): min(600, 300 * ln(size / 8000))
    -- Measured benchmarks (adult_body_size is raw BODY_SIZE / 10 in memory):
    --   MANERA 375, KOBOLD 475, ANT_MAN 575, DWARF/ELF/GOBLIN/HUMAN 625,
    --   TROLL 975 (War 1950), BLIND_CAVE_OGRE 2250 (War 4500)
    --   (vs HORSE 200, COW 300, ELEPHANT 500, JABBERER 1500).
    price_both_eq_learn   = 400,
    price_one_eq_learn    = 250,
    price_can_speak       = 100,
    price_size_coeff      = 1.5,
    price_large_threshold = 8000,
    price_large_log_coeff = 300,
    price_large_bonus_cap = 600,
    price_round_step      = 25,

    -- Humanoid-scale cap for caravan captive pools (excludes trolls/ogres).
    max_captive_size      = 15000,

    -- Arriving BABYSNATCHER caravan captive stock mix in goblin forts
    -- (remainder stay raw unbroken captives):
    stock_chance_war       = 0.10, -- TRAINED_WAR (SemiWild, native 2x price)
    stock_chance_hunter    = 0.05, -- TRAINED_HUNTER (SemiWild, native 2x price)
    stock_chance_slave     = 0.20, -- pre-broken STANDARD slave (SemiWild, 1x price)
    stock_chance_war_beast = 0.20, -- TRAINED_WAR on arriving caravan minions (Troll/Ogre/Manera)
}

-- Heavy weapons unlocked in Fortress Mode for goblin forts (omitted from
-- entity_playing_goblins.txt so embark never issues unwieldable picks/axes).
local GOBLIN_HEAVY_WEAPONS = {
    'ITEM_WEAPON_PIKE', 'ITEM_WEAPON_HALBERD', 'ITEM_WEAPON_SWORD_2H',
    'ITEM_WEAPON_MAUL', 'ITEM_WEAPON_AXE_GREAT',
}
local GOBLIN_HEAVY_DIGGERS = { 'ITEM_WEAPON_PICK_GREAT' }
local EMBARK_HAZARD_WEAPONS = { ITEM_WEAPON_HALBERD = true, ITEM_WEAPON_AXE_GREAT = true }
local EMBARK_HAZARD_DIGGERS = { ITEM_WEAPON_PICK_GREAT = true }

-- ==========================================
-- STATE
-- ==========================================
local function default_state()
    return {
        -- [tostring(unit_id)] = {
        --   unit_id, cage_id, orig_civ_id, caravan_ent_id, stock_kind
        -- }
        tracked_captives = {},
        -- [tostring(unit_id)] = { unit_id, cage_id, caravan_ent_id }
        -- Incoming caravan work beasts (minion_races: Troll, Blind Cave Ogre, Manera).
        tracked_minions  = {},
        -- [tostring(unit_id)] = {
        --   unit_id, cage_id, buyer_civ_id, was_slave, orig_civ_id
        -- }
        sold_captives    = {},
        -- [tostring(unit_id)] = true so bought/re-sold caravan units are
        -- never re-registered as incoming stock by the same caravan.
        seen_incoming    = {},
        -- ["race:caste"] = { race, caste } while PET_EXOTIC is temporarily
        -- flipped during a BringItemToDepot fetch (persisted across saves).
        temp_pet_exotic  = {},
        -- [code] = true while BABYSNATCHER is temporarily cleared on a
        -- leaving caravan's entity_raw near the map edge (persisted).
        temp_clear_bs    = {},
        stats            = { seen = 0, bought = 0, sold = 0 },
    }
end

state = state or default_state()
running = running or false
babysnatcher_fort = babysnatcher_fort or false
last_priced_races = last_priced_races or 0
last_populated_civs = last_populated_civs or 0
migrant_paused_civ = migrant_paused_civ or false
temp_entity_races = temp_entity_races or {}

local function save()
    if dfhack.isMapLoaded() and dfhack.world.isFortressMode() then
        dfhack.persistent.saveSiteData(SITE_KEY, state)
    end
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
    state.tracked_captives = state.tracked_captives or {}
    state.tracked_minions  = state.tracked_minions or {}
    state.sold_captives    = state.sold_captives or {}
    state.seen_incoming    = state.seen_incoming or {}
    state.temp_pet_exotic  = state.temp_pet_exotic or {}
    state.temp_clear_bs    = state.temp_clear_bs or {}
    state.stats            = state.stats or { seen = 0, bought = 0, sold = 0 }
end

local function has_caste_flag(caste, name)
    local idx = df.caste_raw_flags[name]
    if idx == nil or not caste then return false end
    return caste.flags[idx] == true
end

local function has_entity_flag(er, name)
    local idx = df.entity_raw_flags[name]
    if idx == nil or not er then return false end
    return er.flags[idx] == true
end

local function is_babysnatcher_raw(er)
    if not er then return false end
    if state.temp_clear_bs and state.temp_clear_bs[er.code] then return true end
    return has_entity_flag(er, 'BABYSNATCHER')
end

local function read_babysnatcher_fort()
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    return civ ~= nil and civ.entity_raw ~= nil
        and has_entity_flag(civ.entity_raw, 'BABYSNATCHER')
end

-- True for sapient captive castes that do NOT belong in vanilla pet_races
-- (real embark/caravan pets always carry PET or PET_EXOTIC in their raws).
-- Stateless so strip_captive_pets() works cleanly across save/reload/retire.
local function is_raw_pet_caste(caste, race_id, caste_idx)
    if has_caste_flag(caste, 'PET') then return true end
    if has_caste_flag(caste, 'PET_EXOTIC') then
        if race_id ~= nil and caste_idx ~= nil
            and state.temp_pet_exotic
            and state.temp_pet_exotic[race_id .. ':' .. caste_idx] then
            return false
        end
        return true
    end
    return false
end

local function is_captive_caste(caste, race_id, caste_idx)
    if not caste then return false end
    if is_raw_pet_caste(caste, race_id, caste_idx) then
        return false
    end
    if not (has_caste_flag(caste, 'EQUIPS') and has_caste_flag(caste, 'CAN_LEARN')) then
        return false
    end
    if has_caste_flag(caste, 'MEGABEAST') or has_caste_flag(caste, 'SEMIMEGABEAST')
        or has_caste_flag(caste, 'FEATURE_BEAST') or has_caste_flag(caste, 'TITAN')
        or has_caste_flag(caste, 'DEMON') or has_caste_flag(caste, 'UNIQUE_DEMON') then
        return false
    end
    if has_caste_flag(caste, 'AQUATIC') and not has_caste_flag(caste, 'AMPHIBIOUS') then
        return false
    end
    local adult_size = (#caste.body_size > 0) and (caste.body_size[#caste.body_size - 1] or 0) or 0
    return adult_size > 0 and adult_size <= CONFIG.max_captive_size
end

local function is_captive_pair(race_id, caste_idx)
    local cr = df.global.world.raws.creatures.all[race_id]
    if not cr or caste_idx < 0 or caste_idx >= #cr.caste then return false end
    return is_captive_caste(cr.caste[caste_idx], race_id, caste_idx)
end

-- True when (race_id, caste_idx) is one of ent's non-raw-pet minion_races
-- (e.g. TROLL, BLIND_CAVE_OGRE, MANERA from USE_EVIL_ANIMALS).
local function is_entity_minion_pair(ent, race_id, caste_idx)
    if not ent or not ent.resources or not ent.resources.animals then return false end
    local cr = df.global.world.raws.creatures.all[race_id]
    local caste = cr and cr.caste[caste_idx]
    if not caste or is_raw_pet_caste(caste, race_id, caste_idx) then return false end
    local a = ent.resources.animals
    if not a.minion_races or #a.minion_races ~= #a.minion_castes then return false end
    for i = 0, #a.minion_races - 1 do
        if a.minion_races[i] == race_id and a.minion_castes[i] == caste_idx then
            return true
        end
    end
    return false
end

-- ==========================================
-- 1. DYNAMIC PETVALUE PRICING (SC_WORLD_LOADED + start)
-- ==========================================
local function compute_caste_petvalue(caste)
    local eq = has_caste_flag(caste, 'EQUIPS')
    local ln = has_caste_flag(caste, 'CAN_LEARN')
    if not (eq or ln) then return nil end

    local base = (eq and ln) and CONFIG.price_both_eq_learn or CONFIG.price_one_eq_learn
    if has_caste_flag(caste, 'CAN_SPEAK') then
        base = base + CONFIG.price_can_speak
    end

    local adult_size = 0
    if #caste.body_size > 0 then
        adult_size = caste.body_size[#caste.body_size - 1] or 0
    end

    local raw_val = base + CONFIG.price_size_coeff * math.sqrt(math.max(0, adult_size))
    if eq and ln and adult_size > CONFIG.price_large_threshold then
        local bonus = CONFIG.price_large_log_coeff
            * math.log(adult_size / CONFIG.price_large_threshold)
        raw_val = raw_val + math.min(CONFIG.price_large_bonus_cap, bonus)
    end
    local step = CONFIG.price_round_step
    return math.floor((raw_val + (step / 2)) / step) * step
end

-- ==========================================
-- 1B. HEAVY WEAPON UNLOCK FOR GOBLIN FORTS (EMBARK-SAFE)
-- ==========================================
local function weapon_subtype_by_id(id_str)
    for idx, wd in ipairs(df.global.world.raws.itemdefs.weapons) do
        if wd.id == id_str then return idx end
    end
    return nil
end

local function append_unique_i16(vec, val)
    if not vec or val == nil then return false end
    for i = 0, #vec - 1 do
        if vec[i] == val then return false end
    end
    vec:insert('#', val)
    return true
end

local function unlock_goblin_heavy_weapons()
    if not dfhack.isMapLoaded() then return end
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local cr = civ and df.global.world.raws.creatures.all[civ.race]
    if not (cr and cr.creature_id == 'GOBLIN') then return end
    local grp = df.historical_entity.find(df.global.plotinfo.group_id)
    for _, ent in ipairs({ civ, grp }) do
        if ent and ent.resources then
            for _, wid in ipairs(GOBLIN_HEAVY_WEAPONS) do
                append_unique_i16(ent.resources.weapon_type, weapon_subtype_by_id(wid))
            end
            for _, did in ipairs(GOBLIN_HEAVY_DIGGERS) do
                append_unique_i16(ent.resources.digger_type, weapon_subtype_by_id(did))
            end
        end
    end
end

-- ==========================================
-- 1C. FILL THE FORT CIV'S GEAR FROM THE RAWS
-- ==========================================
-- World generation can leave item types out of a civ even though its entity
-- raws list them as COMMON. pg-gear-probe (2026-12-12) found the fort civ
-- missing gambeson, scale mail coat, shirt, cloak, helm, cap, closed coif,
-- shoes, low boots, socks and mail leggings, all present in GOBLIN_PLAYABLE's
-- raws. A type missing from entity.resources shows as "(foreign)" in the
-- uniform screen and cannot be made. This copies every type the raws list
-- into the fort's civ and site government, the same way 1B adds heavy weapons.
-- Only adds, never removes, and only for GOBLIN_PLAYABLE forts.
-- resources field = entity_raw.equipment field (both hold itemdef subtype indices)
local GEAR_FIELDS = {
    weapon_type   = 'weapon_id',
    ammo_type     = 'ammo_id',
    armor_type    = 'armor_id',
    helm_type     = 'helm_id',
    gloves_type   = 'gloves_id',
    shoes_type    = 'shoes_id',
    pants_type    = 'pants_id',
    shield_type   = 'shield_id',
    trapcomp_type = 'trapcomp_id',
    toy_type      = 'toy_id',
    tool_type     = 'tool_id',
    siegeammo_type = 'siegeammo_id',
}

local function fill_goblin_gear_from_raws()
    if not dfhack.isMapLoaded() then return end
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local er = civ and civ.entity_raw
    if not (er and er.code == 'GOBLIN_PLAYABLE') then return end
    local grp = df.historical_entity.find(df.global.plotinfo.group_id)
    for _, ent in ipairs({ civ, grp }) do
        if ent and ent.resources then
            for res_field, raw_field in pairs(GEAR_FIELDS) do
                -- pcall: a field missing from this DF build skips that category only
                pcall(function()
                    local ids = er.equipment[raw_field]
                    for i = 0, #ids - 1 do
                        append_unique_i16(ent.resources[res_field], ids[i])
                    end
                end)
            end
        end
    end
end

-- Strips embark-hazardous heavy tools (Great Pick, Great Axe, Halberd) from
-- GOBLIN_PLAYABLE civs outside Fortress Mode so a later embark never hands
-- goblins unwieldable starting picks or woodcutting axes.
local function strip_embark_hazard_weapons()
    if not dfhack.isWorldLoaded() then return end
    local wds = df.global.world.raws.itemdefs.weapons
    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization
            and ent.entity_raw and ent.entity_raw.code == 'GOBLIN_PLAYABLE'
            and ent.resources then
            local wt = ent.resources.weapon_type
            for i = #wt - 1, 0, -1 do
                local wd = wds[wt[i]]
                if wd and EMBARK_HAZARD_WEAPONS[wd.id] then wt:erase(i) end
            end
            local dt = ent.resources.digger_type
            for i = #dt - 1, 0, -1 do
                local wd = wds[dt[i]]
                if wd and EMBARK_HAZARD_DIGGERS[wd.id] then dt:erase(i) end
            end
        end
    end
end

-- Exposes EQUIPS + CAN_LEARN work-beast minion races (across all BABYSNATCHER
-- civs in the world) plus any caged, tame, or enslaved race in the fort in DF's
-- Forge / Work Order "Specify size" armor menu (gated on OCCURS_AS_ENTITY_RACE).
-- Restored on map unload so worldgen and non-goblin embarks stay untouched.
-- Races already checked this session, hit or miss. Without this, every tame
-- livestock race (no EQUIPS + CAN_LEARN, so the flag never sets) re-walked all
-- its castes on every poll. Cleared with the flags in restore_work_beast_armor_sizing().
local sizing_checked = {}

local function enable_armor_sizing_race(race_id)
    if sizing_checked[race_id] then return end
    sizing_checked[race_id] = true
    local fl_idx = df.creature_raw_flags.OCCURS_AS_ENTITY_RACE
    if fl_idx == nil then return end
    local cr = df.global.world.raws.creatures.all[race_id]
    if not cr or cr.flags[fl_idx] then return end
    local can_equip = false
    for idx = 0, #cr.caste - 1 do
        local c = cr.caste[idx]
        if has_caste_flag(c, 'EQUIPS') and has_caste_flag(c, 'CAN_LEARN') then
            can_equip = true
            break
        end
    end
    if can_equip then
        cr.flags[fl_idx] = true
        temp_entity_races[race_id] = true
    end
end

local function unlock_work_beast_armor_sizing()
    if not dfhack.isMapLoaded() then return end
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local cr_civ = civ and df.global.world.raws.creatures.all[civ.race]
    if not (cr_civ and cr_civ.creature_id == 'GOBLIN') then return end

    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization
            and ent.entity_raw and is_babysnatcher_raw(ent.entity_raw) then
            local a = ent.resources and ent.resources.animals
            if a and a.minion_races then
                for i = 0, #a.minion_races - 1 do
                    enable_armor_sizing_race(a.minion_races[i])
                end
            end
        end
    end
    for _, u in ipairs(df.global.world.units.active) do
        if not dfhack.units.isDead(u)
            and (u.flags1.caged or (u.civ_id == civ.id and u.flags1.tame)) then
            enable_armor_sizing_race(u.race)
        end
    end
end

local function restore_work_beast_armor_sizing()
    local fl_idx = df.creature_raw_flags.OCCURS_AS_ENTITY_RACE
    sizing_checked = {}
    if fl_idx == nil or not dfhack.isWorldLoaded() then
        temp_entity_races = {}
        return
    end
    for race_id in pairs(temp_entity_races) do
        local cr = df.global.world.raws.creatures.all[race_id]
        if cr then cr.flags[fl_idx] = false end
        temp_entity_races[race_id] = nil
    end
end

function apply_petvalues()
    if not dfhack.isWorldLoaded() then return 0, 0 end
    local races, castes = 0, 0
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        local touched = false
        for _, caste in ipairs(cr.caste) do
            local target = compute_caste_petvalue(caste)
            if target and target > caste.misc.petvalue then
                caste.misc.petvalue = target
                castes = castes + 1
                touched = true
            end
        end
        if touched then races = races + 1 end
    end
    if races > 0 then last_priced_races = races end
    return races, castes
end

-- ==========================================
-- 2. NATIVE CARAVAN CAPTIVE POOL (pet_races / pet_castes)
-- ==========================================
-- Keeps any active caravan's sell_prices.price[Pets] and priority[Pets]
-- length-synced with entity.resources.animals.pet_races so 0x1413bd9f0
-- never reads out of bounds when pricing a newly appended captive index.
local function sync_caravan_sell_prices(ent_id, target_len)
    if not dfhack.isMapLoaded() then return end
    local pets_cat = df.entity_sell_category.Pets
    if pets_cat == nil then return end
    for _, car in ipairs(df.global.plotinfo.caravans) do
        if car.entity == ent_id and car.sell_prices then
            pcall(function()
                local pv = car.sell_prices.price[pets_cat]
                if pv then
                    while #pv < target_len do pv:insert('#', 128) end
                    while #pv > target_len do pv:erase(#pv - 1) end
                end
                local iv = car.sell_prices.items and car.sell_prices.items.priority[pets_cat]
                if iv then
                    while #iv < target_len do iv:insert('#', 0) end
                    while #iv > target_len do iv:erase(#iv - 1) end
                end
            end)
        end
    end
end

local function strip_entity_captive_pets(ent, keep_sell_prices)
    if not ent then return 0 end
    local a = ent.resources and ent.resources.animals
    if not a or #a.pet_races == 0 or #a.pet_races ~= #a.pet_castes then return 0 end
    local removed = 0
    for i = #a.pet_races - 1, 0, -1 do
        local r, c = a.pet_races[i], a.pet_castes[i]
        if is_captive_pair(r, c) or is_entity_minion_pair(ent, r, c) then
            a.pet_races:erase(i)
            a.pet_castes:erase(i)
            removed = removed + 1
        end
    end
    if removed > 0 and not keep_sell_prices then
        sync_caravan_sell_prices(ent.id, #a.pet_races)
    end
    return removed
end

-- Removes all injected captive (race, caste) pairs from every civilization's
-- pet_races / pet_castes. Runs on SC_WORLD_LOADED (before Prepare Carefully)
-- and SC_MAP_UNLOADED (on retire/abandon/quit).
function strip_captive_pets()
    if not dfhack.isWorldLoaded() then return 0 end
    local removed = 0
    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization then
            removed = removed + strip_entity_captive_pets(ent, false)
        end
    end
    last_populated_civs = 0
    migrant_paused_civ = false
    return removed
end

-- Collects living civilization races grouped into:
--   surface_non_bs : non-BABYSNATCHER, non-ITEM_THIEF surface civs (DWARF/ELF/HUMAN/etc.)
--   surface_thief  : ITEM_THIEF surface civs (KOBOLD/etc.)
--   surface_bs     : BABYSNATCHER civs (GOBLIN/barbarous humans/etc.)
--   cavern         : LAYER_LINKED subterranean animal peoples
local function collect_world_captive_races()
    local surface_non_bs, seen_nbs = {}, {}
    local surface_thief,  seen_th  = {}, {}
    local surface_bs,     seen_bs  = {}, {}
    local cavern,         seen_cav = {}, {}

    local function has_any_valid_caste(race_id)
        local cr = df.global.world.raws.creatures.all[race_id]
        if not cr then return false end
        for idx = 0, #cr.caste - 1 do
            if is_captive_caste(cr.caste[idx], race_id, idx) then return true end
        end
        return false
    end

    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization
            and ent.race >= 0 and ent.entity_raw
            and has_any_valid_caste(ent.race) then
            local r = ent.race
            local er = ent.entity_raw
            if has_entity_flag(er, 'LAYER_LINKED') then
                if not seen_cav[r] then
                    seen_cav[r] = true
                    cavern[#cavern + 1] = r
                end
            elseif is_babysnatcher_raw(er) then
                if not seen_bs[r] then
                    seen_bs[r] = true
                    surface_bs[#surface_bs + 1] = { race = r, ent_id = ent.id }
                else
                    -- Mark that multiple BABYSNATCHER civs of this race exist (rivals).
                    for _, e in ipairs(surface_bs) do
                        if e.race == r then e.has_rival = true; break end
                    end
                end
            elseif has_entity_flag(er, 'ITEM_THIEF') then
                if not seen_th[r] then
                    seen_th[r] = true
                    surface_thief[#surface_thief + 1] = r
                end
            else
                if not seen_nbs[r] then
                    seen_nbs[r] = true
                    surface_non_bs[#surface_non_bs + 1] = r
                end
            end
        end
    end

    table.sort(cavern)
    return surface_non_bs, surface_thief, surface_bs, cavern
end

-- Appends eligible sapient captive races to every BABYSNATCHER civilization's
-- pet_races / pet_castes for Fortress Mode caravan generation.
-- Non-BABYSNATCHER surface races make up the bulk of the pool, with rival
-- BABYSNATCHER races, thief races, and one deterministic cavern sapient race
-- per civ mixed in (no duplicate rows in the Emissary trade-agreement list).
local function populate_entity_captive_pets(ent, surface_non_bs, surface_thief, surface_bs, cavern)
    if not ent or not ent.entity_raw or not is_babysnatcher_raw(ent.entity_raw) then
        return false
    end
    local a = ent.resources and ent.resources.animals
    if not a or #a.pet_races ~= #a.pet_castes then return false end

    local existing = {}
    for i = 0, #a.pet_races - 1 do
        existing[a.pet_races[i] .. ':' .. a.pet_castes[i]] = true
    end

    local added_race = {}
    local function add_race_castes(race_id)
        if added_race[race_id] then return end
        added_race[race_id] = true
        local cr = df.global.world.raws.creatures.all[race_id]
        if not cr then return end
        for idx = 0, #cr.caste - 1 do
            if is_captive_caste(cr.caste[idx], race_id, idx) then
                local k = race_id .. ':' .. idx
                if not existing[k] then
                    a.pet_races:insert('#', race_id)
                    a.pet_castes:insert('#', idx)
                    existing[k] = true
                end
            end
        end
    end

    for _, r in ipairs(surface_non_bs) do add_race_castes(r) end
    for _, r in ipairs(surface_thief)  do add_race_castes(r) end
    for _, entry in ipairs(surface_bs) do
        if entry.has_rival or entry.ent_id ~= ent.id then
            add_race_castes(entry.race)
        end
    end
    if #cavern > 0 then
        add_race_castes(cavern[(ent.id % #cavern) + 1])
    end

    -- Also expose the civ's own work beasts (minion_races: Troll, Blind Cave
    -- Ogre, Manera, and modded USE_EVIL_ANIMALS minions) to DF's caravan
    -- goods loader and Emissary trade-agreement list.
    if a.minion_races and #a.minion_races == #a.minion_castes then
        for i = 0, #a.minion_races - 1 do
            local r, c = a.minion_races[i], a.minion_castes[i]
            local cr = df.global.world.raws.creatures.all[r]
            local caste = cr and cr.caste[c]
            local k = r .. ':' .. c
            if caste and not is_raw_pet_caste(caste, r, c) and not existing[k] then
                a.pet_races:insert('#', r)
                a.pet_castes:insert('#', c)
                existing[k] = true
            end
        end
    end

    sync_caravan_sell_prices(ent.id, #a.pet_races)
    return true
end

local function populate_captive_pets()
    if not dfhack.isWorldLoaded() or not dfhack.isMapLoaded() then return 0 end
    local surface_non_bs, surface_thief, surface_bs, cavern = collect_world_captive_races()
    local civ_count = 0

    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization then
            if populate_entity_captive_pets(ent, surface_non_bs, surface_thief, surface_bs, cavern) then
                civ_count = civ_count + 1
            end
        end
    end

    last_populated_civs = civ_count
    migrant_paused_civ = false
    return civ_count
end

-- ==========================================
-- 2B. PER-TICK GUARDS (SELL HAUL, MIGRANT PETS & CARAVAN DEPARTURE)
-- ==========================================
local function restore_temp_pet_exotic()
    state.temp_pet_exotic = state.temp_pet_exotic or {}
    local pe_idx = df.caste_raw_flags.PET_EXOTIC
    if pe_idx == nil or not dfhack.isWorldLoaded() then
        state.temp_pet_exotic = {}
        return false
    end
    local changed = false
    for k, entry in pairs(state.temp_pet_exotic) do
        local cr = df.global.world.raws.creatures.all[entry.race]
        local caste = cr and cr.caste[entry.caste]
        if caste then
            caste.flags[pe_idx] = false
        end
        state.temp_pet_exotic[k] = nil
        changed = true
    end
    return changed
end

local function find_entity_raw_by_code(code)
    if not code then return nil end
    for _, er in ipairs(df.global.world.raws.entities.all) do
        if er.code == code then return er end
    end
    return nil
end

local function restore_temp_clear_bs()
    state.temp_clear_bs = state.temp_clear_bs or {}
    local bs_idx = df.entity_raw_flags.BABYSNATCHER
    if bs_idx == nil or not dfhack.isWorldLoaded() then
        state.temp_clear_bs = {}
        return false
    end
    local changed = false
    for code in pairs(state.temp_clear_bs) do
        local er = find_entity_raw_by_code(code)
        if er then er.flags[bs_idx] = true end
        state.temp_clear_bs[code] = nil
        changed = true
    end
    return changed
end

-- BringItemToDepot (0x0f) calls 0x141391030 on pickup (job.flags.fetching),
-- which uncages any unit failing 0x14138ee10 (PET / PET_EXOTIC). Flip
-- PET_EXOTIC on only while a hauler is within 2 tiles fetching a sapient
-- captive/slave cage, persist in state.temp_pet_exotic, and clear on the
-- tick after pickup.
local function sync_bring_to_depot_guard()
    local pe_idx = df.caste_raw_flags.PET_EXOTIC
    if pe_idx == nil then return end

    local want = nil
    local link = df.global.world.jobs.list.next
    while link do
        local job = link.item
        if job and job.job_type == df.job_type.BringItemToDepot and job.flags.fetching then
            local worker = dfhack.job.getWorker(job)
            if worker then
                for _, ji in ipairs(job.items) do
                    local cage = ji.item
                    if cage and cage:getType() == df.item_type.CAGE then
                        local cx, cy, cz = dfhack.items.getPosition(cage)
                        if cx and math.abs(worker.pos.x - cx) <= 2
                            and math.abs(worker.pos.y - cy) <= 2
                            and math.abs(worker.pos.z - cz) <= 1 then
                            for _, ref in ipairs(cage.general_refs) do
                                if ref:getType() == df.general_ref_type.CONTAINS_UNIT then
                                    local u = df.unit.find(ref.unit_id)
                                    if u and not dfhack.units.isDead(u)
                                        and not u.flags1.merchant and not u.flags1.diplomat then
                                        local cr = df.global.world.raws.creatures.all[u.race]
                                        local caste = cr and cr.caste[u.caste]
                                        if caste and has_caste_flag(caste, 'CAN_LEARN')
                                            and not is_raw_pet_caste(caste, u.race, u.caste) then
                                            want = want or {}
                                            want[u.race .. ':' .. u.caste] = {
                                                race  = u.race,
                                                caste = u.caste,
                                            }
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        link = link.next
    end

    local changed = false
    for k, entry in pairs(state.temp_pet_exotic) do
        if not want or not want[k] then
            local cr = df.global.world.raws.creatures.all[entry.race]
            local caste = cr and cr.caste[entry.caste]
            if caste then caste.flags[pe_idx] = false end
            state.temp_pet_exotic[k] = nil
            changed = true
        end
    end

    if want then
        for k, entry in pairs(want) do
            if not state.temp_pet_exotic[k] then
                local cr = df.global.world.raws.creatures.all[entry.race]
                local caste = cr and cr.caste[entry.caste]
                if caste then
                    caste.flags[pe_idx] = true
                    state.temp_pet_exotic[k] = entry
                    changed = true
                end
            end
        end
    end

    if changed then save() end
end

-- Caravan departure (0x140aa20b0) routes BABYSNATCHER carriers holding ANY
-- occupied cage (sold slaves/captives or unsold caravan animals) into DF's
-- kidnapper branch (HIST_FIGURE_ABDUCTED, "A kidnapper has made off with",
-- SLAVE/PRISONER/MEMBER strip, LoveSeparated trauma on fort family, no
-- export wealth). Temporarily clear BABYSNATCHER on a departing carrier's
-- entity_raw while within 6 tiles of a map edge holding an occupied trader
-- cage (never across season rollover, never for real invaders/snatchers).
local function sync_departure_guard()
    local bs_idx = df.entity_raw_flags.BABYSNATCHER
    if bs_idx == nil then return end

    local want = nil
    local cur_t = df.global.cur_season_tick
    if #df.global.plotinfo.caravans > 0 and cur_t > 0 and cur_t < 100795 then
        local leaving_civs = {}
        for _, car in ipairs(df.global.plotinfo.caravans) do
            if car.trade_state >= 3 then leaving_civs[car.entity] = true end
        end
        local mx, my = dfhack.maps.getTileSize()
        if mx and my and mx > 0 and my > 0 then
            for _, cage in ipairs(df.global.world.items.other.CAGE) do
                if cage.flags.trader and cage.flags.in_inventory then
                    local has_unit = false
                    for _, ref in ipairs(cage.general_refs) do
                        if df.general_ref_contains_unitst:is_instance(ref) then
                            has_unit = true
                            break
                        end
                    end
                    if has_unit then
                        local holder = dfhack.items.getHolderUnit(cage)
                        if holder and not dfhack.units.isDead(holder) and holder.civ_id >= 0
                            and not holder.flags1.incoming
                            and (holder.flags1.forest or leaving_civs[holder.civ_id]) then
                            local hx, hy = holder.pos.x, holder.pos.y
                            if hx >= 0 and (hx <= 6 or hx >= mx - 7 or hy <= 6 or hy >= my - 7) then
                                local ent = df.historical_entity.find(holder.civ_id)
                                local er = ent and ent.entity_raw
                                if er and (er.flags[bs_idx] or state.temp_clear_bs[er.code]) then
                                    want = want or {}
                                    want[er.code] = er
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local changed = false
    for code in pairs(state.temp_clear_bs) do
        if not want or not want[code] then
            local er = find_entity_raw_by_code(code)
            if er then er.flags[bs_idx] = true end
            state.temp_clear_bs[code] = nil
            changed = true
        end
    end

    if want then
        for code, er in pairs(want) do
            if not state.temp_clear_bs[code] then
                er.flags[bs_idx] = false
                state.temp_clear_bs[code] = true
                changed = true
            end
        end
    end

    if changed then save() end
end

-- Migrant waves (0x140e5eb00) pull free uncaged pets from player_civ's
-- pet_races / pet_castes. Temporarily strip captives from player_civ while
-- a Migrants timed_event is imminent, keeping sell_prices intact, and
-- restore them deterministically once the event clears.
local function sync_migrant_pet_guard()
    local cur_s = df.global.cur_season
    local cur_t = df.global.cur_season_tick
    local imminent = false
    for _, ev in ipairs(df.global.timed_events) do
        if ev.type == df.timed_event_type.Migrants
            and ev.season == cur_s
            and ev.season_ticks <= cur_t + 5 then
            imminent = true
            break
        end
    end

    if imminent and not migrant_paused_civ then
        local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
        if civ then
            strip_entity_captive_pets(civ, true)
            migrant_paused_civ = true
        end
    elseif not imminent and migrant_paused_civ then
        local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
        if civ then
            local surface_non_bs, surface_thief, surface_bs, cavern = collect_world_captive_races()
            populate_entity_captive_pets(civ, surface_non_bs, surface_thief, surface_bs, cavern)
        end
        migrant_paused_civ = false
    end
end

local function fast_tick()
    if not babysnatcher_fort or not dfhack.isMapLoaded() then return end
    sync_bring_to_depot_guard()
    sync_departure_guard()
    sync_migrant_pet_guard()
end

-- ==========================================
-- 3. POST-PURCHASE HANDOFF (CARAVAN CAPTIVE -> UNBROKEN FORT PRISONER)
-- ==========================================
local function is_babysnatcher_entity(ent_id)
    local ent = df.historical_entity.find(ent_id)
    if not ent or not ent.entity_raw then return false, nil end
    local er = ent.entity_raw
    if state.temp_clear_bs and state.temp_clear_bs[er.code] then
        return true, ent
    end
    return has_entity_flag(er, 'BABYSNATCHER'), ent
end

-- Module envs resolved once, then reused. reqscript() measured 1.1 ms per call
-- in a full load order (pg-cost, 2026-12-14), and poll() made two every run,
-- about half its cost. Only a successful load is kept, so a failed one retries.
local slavery_env, links_env = nil, nil

local function get_slavery_mod()
    if not slavery_env then
        local ok, sl = pcall(reqscript, 'internal/playing_goblins/slavery')
        if ok and sl then slavery_env = sl end
    end
    return slavery_env
end

local function get_links_mod()
    if not links_env then
        local ok, lk = pcall(reqscript, 'internal/playing_goblins/slavery/links')
        if ok and lk then links_env = lk end
    end
    return links_env
end

-- Picks one of ent_id's world sites (other than this fortress) to record
-- where a sold slave or captive was taken.
local function pick_buyer_site_id(ent_id)
    local ent = df.historical_entity.find(ent_id)
    if not ent or not ent.site_links then return -1 end
    local cur_site = df.global.plotinfo.site_id
    for _, sl in ipairs(ent.site_links) do
        if sl.target >= 0 and sl.target ~= cur_site then
            return sl.target
        end
    end
    return -1
end

-- Rolls whether an arriving BABYSNATCHER caravan captive is raw unbroken
-- stock or a pre-broken / combat-trained SemiWild slave (goblin forts only).
local function roll_caravan_stock_kind(u)
    local sl = get_slavery_mod()
    if not (sl and sl.is_goblin_fort and sl.is_goblin_fort()) then
        return 'captive'
    end
    if u.profession == df.profession.BABY or u.profession == df.profession.CHILD then
        return 'captive'
    end
    local r = math.random()
    if r < CONFIG.stock_chance_war then
        u.profession = df.profession.TRAINED_WAR
        u.profession2 = df.profession.TRAINED_WAR
        u.training_level = df.animal_training_level.SemiWild
        u.custom_profession = 'War Slave'
        return 'war'
    elseif r < CONFIG.stock_chance_war + CONFIG.stock_chance_hunter then
        u.profession = df.profession.TRAINED_HUNTER
        u.profession2 = df.profession.TRAINED_HUNTER
        u.training_level = df.animal_training_level.SemiWild
        u.custom_profession = 'Hunting Slave'
        return 'hunter'
    elseif r < CONFIG.stock_chance_war + CONFIG.stock_chance_hunter + CONFIG.stock_chance_slave then
        u.training_level = df.animal_training_level.SemiWild
        u.custom_profession = 'Slave'
        return 'slave'
    end
    return 'captive'
end

local function find_cage_buyer_entity(cage)
    if not cage then return -1 end
    for _, ref in ipairs(cage.general_refs) do
        if df.general_ref_entity_itemownerst:is_instance(ref) and ref.entity_id >= 0 then
            return ref.entity_id
        end
    end
    local holder = dfhack.items.getHolderUnit(cage)
    if holder and holder.civ_id >= 0 then return holder.civ_id end
    return -1
end

-- Writes clean Legends / Ancestry history when a sold slave or captive exits
-- the map with a caravan (family links untouched; no bogus abduction).
local function finalize_sold_captive(u, entry)
    local our_civ = df.global.plotinfo.civ_id
    local buyer_civ = entry.buyer_civ_id or -1
    local sl = get_slavery_mod()
    local lk = get_links_mod()

    if entry.was_slave and sl and sl.on_slave_sold_departed then
        sl.on_slave_sold_departed(u)
    end

    local hf = (u and u.hist_figure_id >= 0) and df.historical_figure.find(u.hist_figure_id) or nil
    if hf and lk then
        if entry.was_slave and buyer_civ ~= our_civ then
            lk.end_slave_link(hf, our_civ)
        end
        if buyer_civ >= 0 and is_babysnatcher_entity(buyer_civ) then
            lk.add_slave_link(hf, buyer_civ)
        end
        local dest_site = pick_buyer_site_id(buyer_civ)
        if dest_site >= 0 then
            lk.record_sold_departure(hf, dest_site)
        end
    end
end

local function caravan_present(ent_id)
    for _, car in ipairs(df.global.plotinfo.caravans) do
        if car.entity == ent_id then return true end
    end
    return false
end

local function pick_foreign_civ_for_race(race_id, exclude_ent_id)
    local our_civ = df.global.plotinfo.civ_id
    local neighbors, others = {}, {}
    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization
            and ent.race == race_id
            and ent.id ~= our_civ and ent.id ~= exclude_ent_id
            and ent.entity_raw and not has_entity_flag(ent.entity_raw, 'LAYER_LINKED') then
            if ent.flags.neighbor then
                neighbors[#neighbors + 1] = ent.id
            else
                others[#others + 1] = ent.id
            end
        end
    end
    local pool = (#neighbors > 0) and neighbors or others
    if #pool == 0 then return -1 end
    return pool[math.random(#pool)]
end

local function remove_misc_trait(unit, trait_id)
    local traits = unit.status and unit.status.misc_traits
    if not traits then return end
    for i = #traits - 1, 0, -1 do
        if traits[i].id == trait_id then
            local mt = traits[i]
            traits:erase(i)
            pcall(function() mt:delete() end)
        end
    end
end

local function flush_rel_map(u)
    if not u then return end
    local esc = df.global.world.enemy_status_cache
    local us  = u.enemy and u.enemy.enemy_status_slot
    if not esc or us == nil or us < 0 then return end
    local rm = esc.rel_map
    local n  = math.min(#rm - 1, #esc.slot_used - 1)
    for i = 0, n do
        if esc.slot_used[i] or i == us then
            rm[i][us].ur = -1
            rm[us][i].ur = -1
        end
    end
end

local function convert_to_unbroken_prisoner(unit, entry)
    local our_civ = df.global.plotinfo.civ_id
    unit.flags1.tame                  = false
    unit.flags1.forest                = false
    unit.flags1.incoming              = false
    unit.flags1.merchant              = false
    unit.flags2.locked_in_for_trading = false
    unit.training_level               = df.animal_training_level.WildUntamed
    unit.civ_id                       = (entry.orig_civ_id and entry.orig_civ_id >= 0)
        and entry.orig_civ_id or -1
    if unit.civ_id ~= our_civ then
        unit.flags1.marauder = true
    end
    remove_misc_trait(unit, df.misc_trait_type.RevertWildTimer)
    flush_rel_map(unit)
end

local function handle_bought_captive(u, cage, entry)
    if cage then
        cage.flags.trader  = false
        cage.flags.foreign = false
        if u and (u.pos.x < 0 or u.pos.y < 0 or u.pos.z < 0) then
            local cx, cy, cz = dfhack.items.getPosition(cage)
            if cx then
                u.pos.x, u.pos.y, u.pos.z = cx, cy, cz
                if u.idle_area then
                    u.idle_area.x, u.idle_area.y, u.idle_area.z = cx, cy, cz
                end
            end
        end
    end
    local sl = get_slavery_mod()
    if entry.stock_kind and entry.stock_kind ~= 'captive'
        and sl and sl.adopt_bought_slave and sl.is_goblin_fort and sl.is_goblin_fort() then
        sl.adopt_bought_slave(u, entry)
    else
        convert_to_unbroken_prisoner(u, entry)
    end
end

local function poll()
    if not babysnatcher_fort or not dfhack.isMapLoaded() then return end

    local changed = false
    local sl = get_slavery_mod()
    local lk = get_links_mod()
    local our_civ_id = df.global.plotinfo.civ_id
    local active_units = {}
    for _, au in ipairs(df.global.world.units.active) do
        active_units[au.id] = true
        -- Cheap flag reads first; isDead (a C call) only for caged or our tame units
        if (au.flags1.caged or (au.civ_id == our_civ_id and au.flags1.tame))
            and not dfhack.units.isDead(au) then
            enable_armor_sizing_race(au.race)
        end
    end

    local our_civ_ent = df.historical_entity.find(df.global.plotinfo.civ_id)

    -- 1. Register any DF-spawned sapient captives or work beasts carried by BABYSNATCHER caravans.
    for _, car in ipairs(df.global.plotinfo.caravans) do
        local is_bs, car_ent = is_babysnatcher_entity(car.entity)
        if is_bs then
            for _, uid in ipairs(car.animals) do
                local key = tostring(uid)
                if not state.tracked_captives[key]
                    and not state.tracked_minions[key]
                    and not state.sold_captives[key]
                    and not state.seen_incoming[key] then
                    local u = df.unit.find(uid)
                    if u and not dfhack.units.isDead(u) and u.flags1.caged
                        and u.flags2.locked_in_for_trading then
                        local cage = dfhack.units.getContainer(u)
                        if cage and cage:getType() == df.item_type.CAGE and cage.flags.trader then
                            if is_captive_pair(u.race, u.caste) then
                                local kind = roll_caravan_stock_kind(u)
                                state.tracked_captives[key] = {
                                    unit_id        = u.id,
                                    cage_id        = cage.id,
                                    orig_civ_id    = pick_foreign_civ_for_race(u.race, car.entity),
                                    caravan_ent_id = car.entity,
                                    stock_kind     = kind,
                                }
                                state.seen_incoming[key] = true
                                state.stats.seen = (state.stats.seen or 0) + 1
                                changed = true
                            elseif is_entity_minion_pair(car_ent, u.race, u.caste) then
                                local cr = df.global.world.raws.creatures.all[u.race]
                                local caste = cr and cr.caste[u.caste]
                                if caste and has_caste_flag(caste, 'TRAINABLE_WAR')
                                    and u.profession == df.profession.STANDARD
                                    and math.random() < CONFIG.stock_chance_war_beast then
                                    u.profession = df.profession.TRAINED_WAR
                                    u.profession2 = df.profession.TRAINED_WAR
                                end
                                state.tracked_minions[key] = {
                                    unit_id        = u.id,
                                    cage_id        = cage.id,
                                    caravan_ent_id = car.entity,
                                }
                                state.seen_incoming[key] = true
                                changed = true
                            end
                        end
                    end
                end
            end
        end
    end

    -- 2. Detect purchase, seizure, or abandoned cages on incoming caravan stock.
    for key, entry in pairs(state.tracked_captives) do
        local u    = df.unit.find(entry.unit_id)
        local cage = df.item.find(entry.cage_id)

        if not u or not active_units[u.id] or dfhack.units.isDead(u) or u.flags1.inactive
            or u.flags2.cleanup_1 or u.flags2.cleanup_2 or not u.flags1.caged then
            state.tracked_captives[key] = nil
            changed = true
        elseif not cage or not cage.flags.trader or not u.flags2.locked_in_for_trading then
            handle_bought_captive(u, cage, entry)
            state.tracked_captives[key] = nil
            state.stats.bought = (state.stats.bought or 0) + 1
            changed = true
        elseif not cage.flags.in_inventory and not caravan_present(entry.caravan_ent_id) then
            handle_bought_captive(u, cage, entry)
            state.tracked_captives[key] = nil
            state.stats.bought = (state.stats.bought or 0) + 1
            changed = true
        end
    end

    -- 2b. Finalize bought/seized caravan work beasts (Trolls, Blind Cave Ogres, Maneras):
    -- keep Domesticated tame fort ownership and repair (-30000,-30000,-30000) pos.
    for key, entry in pairs(state.tracked_minions) do
        local u    = df.unit.find(entry.unit_id)
        local cage = df.item.find(entry.cage_id)

        if not u or not active_units[u.id] or dfhack.units.isDead(u) or u.flags1.inactive
            or u.flags2.cleanup_1 or u.flags2.cleanup_2 or not u.flags1.caged then
            state.tracked_minions[key] = nil
            changed = true
        elseif not cage or not cage.flags.trader or not u.flags2.locked_in_for_trading
            or (not cage.flags.in_inventory and not caravan_present(entry.caravan_ent_id)) then
            if cage then
                cage.flags.trader  = false
                cage.flags.foreign = false
                if u.pos.x < 0 or u.pos.y < 0 or u.pos.z < 0 then
                    local cx, cy, cz = dfhack.items.getPosition(cage)
                    if cx then
                        u.pos.x, u.pos.y, u.pos.z = cx, cy, cz
                        if u.idle_area then
                            u.idle_area.x, u.idle_area.y, u.idle_area.z = cx, cy, cz
                        end
                    end
                end
            end
            u.civ_id = df.global.plotinfo.civ_id
            u.flags1.tame = true
            u.flags1.forest = false
            u.flags1.incoming = false
            u.flags1.merchant = false
            u.flags2.locked_in_for_trading = false
            u.training_level = df.animal_training_level.Domesticated
            remove_misc_trait(u, df.misc_trait_type.RevertWildTimer)
            flush_rel_map(u)
            state.tracked_minions[key] = nil
            changed = true
        end
    end

    -- 3. Detect fort prisoners or slaves sold to a caravan (cage flipped to trader).
    for _, cage in ipairs(df.global.world.items.other.CAGE) do
        if cage.flags.trader then
            local buyer_civ = find_cage_buyer_entity(cage)
            for _, ref in ipairs(cage.general_refs) do
                if df.general_ref_contains_unitst:is_instance(ref) then
                    local uid = ref.unit_id
                    local key = tostring(uid)
                    if not state.tracked_captives[key]
                        and not state.tracked_minions[key]
                        and not state.sold_captives[key] then
                        local u = df.unit.find(uid)
                        if u and active_units[u.id] and not dfhack.units.isDead(u) and not u.flags1.inactive
                            and not u.flags1.incoming
                            and not u.flags2.cleanup_1 and not u.flags2.cleanup_2
                            and u.flags1.caged then
                            local cr = df.global.world.raws.creatures.all[u.race]
                            local caste = cr and cr.caste[u.caste]
                            local is_beast = (sl ~= nil and sl.is_work_beast and sl.is_work_beast(u))
                                or is_entity_minion_pair(our_civ_ent, u.race, u.caste)
                            -- Exclude PET/PET_EXOTIC creatures and work beasts (Trolls,
                            -- Blind Cave Ogres, Maneras); DF exports them cleanly on its own.
                            if caste and has_caste_flag(caste, 'CAN_LEARN')
                                and not is_raw_pet_caste(caste, u.race, u.caste)
                                and not is_beast then
                                local was_slave = (sl ~= nil and sl.is_slave and sl.is_slave(u)) and true or false
                                if sl and sl.on_captive_sold_pending then
                                    sl.on_captive_sold_pending(u)
                                end
                                -- Promote while active on-map so Legends / Ancestry
                                -- keeps a clean histfig once the caravan leaves.
                                if lk and lk.promote_to_histfig then
                                    lk.promote_to_histfig(u)
                                end
                                u.flags2.locked_in_for_trading = true
                                state.sold_captives[key] = {
                                    unit_id      = u.id,
                                    cage_id      = cage.id,
                                    buyer_civ_id = buyer_civ,
                                    was_slave    = was_slave,
                                    orig_civ_id  = u.civ_id,
                                }
                                changed = true
                            end
                        end
                    end
                end
            end
        end
    end

    -- 4. Track sold captives/slaves until map-edge departure (or buyback/seizure).
    for key, entry in pairs(state.sold_captives) do
        local u    = df.unit.find(entry.unit_id)
        local cage = df.item.find(entry.cage_id)

        if not u or dfhack.units.isDead(u) then
            state.sold_captives[key] = nil
            changed = true
        elseif not active_units[u.id] or u.flags1.inactive
            or u.flags2.cleanup_1 or u.flags2.cleanup_2 then
            finalize_sold_captive(u, entry)
            state.sold_captives[key] = nil
            state.stats.sold = (state.stats.sold or 0) + 1
            changed = true
        elseif not cage or not cage.flags.trader or not u.flags2.locked_in_for_trading
            or (not cage.flags.in_inventory and entry.buyer_civ_id >= 0
                and not caravan_present(entry.buyer_civ_id)) then
            -- Reclaimed (bought or seized back) before departure: zero bogus history.
            if cage then
                cage.flags.trader  = false
                cage.flags.foreign = false
            end
            if entry.was_slave and sl and sl.on_slave_reclaimed_from_trader then
                sl.on_slave_reclaimed_from_trader(u)
            else
                convert_to_unbroken_prisoner(u, entry)
            end
            state.sold_captives[key] = nil
            changed = true
        end
    end

    -- 5. Prune seen_incoming once the unit has left or died.
    for key in pairs(state.seen_incoming) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) or u.flags1.inactive then
            state.seen_incoming[key] = nil
            changed = true
        end
    end

    if changed then save() end
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
-- Runs on SC_WORLD_LOADED (before embark / Prepare Carefully).
function on_world_loaded()
    restore_temp_pet_exotic()
    restore_temp_clear_bs()
    apply_petvalues()
    if not dfhack.isMapLoaded() then
        strip_captive_pets()
        strip_embark_hazard_weapons()
        restore_work_beast_armor_sizing()
    end
end

function start()
    if running then return end
    load()
    local restored = restore_temp_pet_exotic()
    if restore_temp_clear_bs() then restored = true end
    if restored then save() end
    apply_petvalues()
    unlock_goblin_heavy_weapons()
    fill_goblin_gear_from_raws()
    unlock_work_beast_armor_sizing()
    babysnatcher_fort = read_babysnatcher_fort()
    if babysnatcher_fort then
        populate_captive_pets()
        repeatUtil.scheduleEvery(REPEAT_KEY, POLL_TICKS, 'ticks', function()
            local ok, err = pcall(poll)
            if not ok then
                dfhack.printerr('playing_goblins trade: ' .. tostring(err))
            end
        end)
        repeatUtil.scheduleEvery(REPEAT_FAST_KEY, 1, 'ticks', function()
            local ok, err = pcall(fast_tick)
            if not ok then
                dfhack.printerr('playing_goblins trade fast: ' .. tostring(err))
            end
        end)
    else
        strip_captive_pets()
    end
    running = true
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    repeatUtil.cancel(REPEAT_FAST_KEY)
    restore_temp_pet_exotic()
    restore_temp_clear_bs()
    strip_captive_pets()
    strip_embark_hazard_weapons()
    restore_work_beast_armor_sizing()
    running = false
end

function is_running()
    return running
end

function status()
    local tracked, sold_p = 0, 0
    for _ in pairs(state.tracked_captives) do tracked = tracked + 1 end
    for _ in pairs(state.sold_captives) do sold_p = sold_p + 1 end
    return ('%s; repriced %d races; captive pools %d civs; tracked %d, selling %d (seen %d, bought %d, sold %d)'):format(
        babysnatcher_fort and 'active' or 'pricing only (non-babysnatcher fort)',
        last_priced_races, last_populated_civs, tracked, sold_p,
        state.stats.seen or 0, state.stats.bought or 0, state.stats.sold or 0)
end