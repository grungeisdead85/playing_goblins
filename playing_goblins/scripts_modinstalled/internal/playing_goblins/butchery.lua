--@ module = true
-- internal/playing_goblins/butchery.lua
-- ==========================================
-- PLAYING GOBLINS: BUTCHERY
-- ==========================================
-- Goblins butcher and eat any creature: enemies and strangers, their own
-- dead livestock, and their own dead citizens and pets. Three switches, set
-- on DF's Standing Orders screen by the overlay in playing-goblins.lua,
-- decide which. All default to on (2026-11-28: "if you don't like goblins,
-- switch it or play leaf-eaters").
--
-- ANY RACE GETS THE LIVESTOCK SWITCH. In a fort of any other race, with
-- this mod loaded, only "livestock" acts: DF refusing perfectly good llama
-- corpses is a vanilla annoyance. Outsiders and our own dead (the
-- sapient switches) act only in a goblin fort, decided by the fort civ's
-- race (is_goblin_fort below). Pets fall under own_dead, so a dwarven fort
-- never butchers its pets.
--
-- DF DOES THE BUTCHERY. This file only posts the job and gets out of the
-- way. Everything below rests on DF's own code, read from the 53.17 STEAM
-- exe (playing_goblins/NOTES.md has the addresses):
--
--   THE WORK STEP. A ButcherAnimal job (job type 104) runs DF's butcherable
--   test on its corpse with the owner check ON and the sapience check OFF.
--   So at work time DF refuses only: a NOT_BUTCHERABLE caste, a corpse that
--   is no longer "unbutchered", and a unit that counts as OURS. A unit is
--   ours if it is tame, or if its civ_id is the fort's civ (and it is not
--   an invader, visitor, merchant or the like). Sapients are NOT refused.
--
--   WHY DF NEVER QUEUES THESE ITSELF. DF's own butcher job searches with
--   the job_item "butcherable" bit, which runs the same test with the
--   sapience check ON. So it never picks a sapient, our dead or our tame
--   animals. We post the job ourselves instead.
--
--   THE UNIT, NOT THE ITEM. The "ours" refusal reads the dead UNIT. For our
--   own dead the job clears unit.flags1.tame and sets unit.civ_id = -1 at
--   posting. Both go back only if the job fails with the corpse whole; after
--   a completed butchery the unit stays released, or DF sends the parts to
--   his tomb (see on_completed). The corpse
--   item's dead_dwarf flag is never touched: the coffin will only take a
--   corpse that carries it (measured 2026-11-27), so a body whose butchery
--   fails still goes to its tomb.
--
--   THE PRODUCTS. Everything DF makes from a corpse that carried dead_dwarf
--   carries it too (measured: 10 meat, 1 fat glob, 4 corpse pieces), and
--   DF then hauls those parts to the dead goblin's coffin as his remains.
--   On completion we clear the flag on what that job made. Measured: with
--   the flag gone the meat went to food stockpiles, the fat was rendered
--   to tallow and the organs were cooked.
--
--   SLAUGHTER. A marked living unit is slaughtered by DF's own
--   SlaughterAnimal job, no switch involved: DF slaughtered a caged goblin
--   citizen marked with flags2.slaughter (seen in play 2026-11-28). Its
--   parts come out flagged dead_dwarf like a butchered corpse's, and stay
--   uneaten. So every slaughter job on a butcher shop is tracked too: the
--   poll notes the unit and item_next_id when it first sees the job, and
--   once the job is gone AND the unit is dead, the products are unflagged,
--   whatever the switches say
--   (marking a unit is the decision). If anything was unflagged and the
--   unit counted as ours, it is released as for our own dead, so DF does
--   not send the parts to a tomb. A vanilla livestock slaughter makes no
--   flagged parts, so nothing of it is touched.
--   WHY THE POLL AND NOT THE COMPLETION EVENT: DFHack counts a job as
--   completed only if it last saw completion_timer at 0, or the worker's
--   job action timer about to expire (EventManager.cpp,
--   manageJobCompletedEvent). A slaughter job ends the moment the animal
--   reaches the shop, with neither, so DFHack takes it for a cancellation
--   and onJobCompleted never fires (seen in play 2026-11-28: the butchered
--   goblin's parts were freed, the slaughtered captive's were not).
--   The overlays in playing-goblins.lua set the mark on caged sapients,
--   from the unit's sheet or the cage's.
--
-- THE JOB SHAPE (measured 2026-11-27, Making Fuel's recipe, R25):
--   One filter, sealed to the chosen corpse (its type, subtype and exact
--   material) on DF's own vector and flags minus "butcherable". The corpse
--   is attached as Reagent if it already lies in the shop, Hauled if it
--   must be carried, and only then is the filter's quantity set to 0. A
--   hauled item does not count toward quantity, so without the zero DF
--   goes looking for a second item, and grabs anything (a beak dog, an
--   animal trap).
--
-- COST. One poll every POLL_TICKS game ticks, DF's own auto-butcher
-- cadence (it checks its standing order every 100 ticks). The poll does
-- nothing unless a switch is on and a butcher shop is free; only then does
-- it walk the CORPSE item vector, which holds whole corpses only. Job
-- completion is DFHack's event, one call per butchery. Nothing runs while
-- the game is paused.
--
-- PERSISTENCE. Switches and the jobs in flight (with each unit's original
-- tame flag and civ) are kept in DFHack's site data, so a save taken with
-- a job open restores the unit on the next load if the job is gone.
-- ==========================================

local eventful   = require('plugins.eventful')
local repeatUtil = require('repeat-util')
local utils      = require('utils')

local SITE_KEY   = 'playing_goblins_butchery'
local REPEAT_KEY = 'playing_goblins_butchery'
local EVENT_KEY  = 'playing_goblins_butchery'

-- DF's own auto-butcher cadence: it checks its standing order when
-- cur_year_tick % 100 == 20 (exe, 0x14057f621).
local POLL_TICKS = 100

-- A job that vanished is held this many polls before it counts as failed.
-- Completion is DFHack's event and lands in the same tick the job ends, so
-- one extra poll is ample; two is the margin.
local GONE_GRACE = 2

-- DF caps a workshop at ten jobs (dfhack.job.assignToWorkshop refuses the
-- eleventh), so a full shop is skipped rather than failed.
local SHOP_JOB_CAP = 10

-- ---- CORPSES THAT FAILED ----
-- A corpse whose job ended without completing is left alone this long
-- before it is tried again. SEEN 2026-11-29: corpses under water were
-- posted every poll and every job failed with "could not find path",
-- because canWalkBetween (a walkability group lookup) counted the tile
-- as reachable. Whatever the reason a job fails (water, a door, a
-- burrow), the corpse now waits a month instead of being re-posted
-- every 100 ticks. A year is 403200 ticks, a month 33600.
local RETRY_TICKS = 33600
local TICKS_PER_YEAR = 403200

-- Deep liquid. A corpse on a tile with this much water (flow_size, 0 to
-- 7) or any magma is skipped before posting. NOT MEASURED: the depth DF
-- refuses to path into; 4 is a guess. The retry wait above is the
-- backstop if the guess is wrong either way.
local DEEP = 4

-- ---- JOBS THAT STALL ----
-- A posted job still on its shop after this long is removed and its
-- corpse sent to the retry wait. SEEN 2026-11-29: a job for an
-- unreachable corpse did not end; it stayed on the shop, workers took
-- it, failed "could not find path" and took it again, over and over. A
-- job that never ends is never "gone", so the retry wait above never
-- began, and the shop (one butcher job at a time) never got to the good
-- corpse next to it. Two days is far longer than a real butchery takes:
-- a day is 1200 ticks, and walking even 100 tiles takes a fraction of
-- one.
local JOB_TIMEOUT = 2400

local function now_ticks()
    return df.global.cur_year * TICKS_PER_YEAR + df.global.cur_year_tick
end

-- The three switches, in the order the overlay shows them.
SWITCHES = { 'outsiders', 'livestock', 'own_dead' }

-- ==========================================
-- STATE
-- ==========================================
-- jobs: [tostring(job id)] = {
--   corpse, race, shop,   what the job is for
--   unit,                 the dead unit's id, or -1
--   restore,              {tame=, civ=} if we changed the unit, else nil
--   first_item,           item_next_id at posting: products have ids >= it
--   gone,                 polls the job has been missing
-- }
-- Keys are strings because site data is saved as JSON.
local function default_state()
    return {
        outsiders = true,    -- enemies, visitors and wild creatures
        livestock = true,    -- our tame animals, never pets
        own_dead  = true,    -- our citizens and pets
        jobs = {},
        slaughter = {},      -- [job id] = {unit, race, shop, first_item, gone}
        retry = {},          -- [corpse id] = tick (now_ticks) it may be tried again
        -- Running totals for the status line: the job notes above vanish
        -- once handled, so these are what show the engine did its work.
        freed = { butchered = 0, slaughtered = 0 },
    }
end

state = state or default_state()
running = running or false

local function save()
    dfhack.persistent.saveSiteData(SITE_KEY, state)
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
    state.jobs = state.jobs or {}
    state.slaughter = state.slaughter or {}
    state.retry = state.retry or {}
    state.freed = state.freed or { butchered = 0, slaughtered = 0 }
end

function get_switch(name)
    return state[name] and true or false
end

-- ---- GOBLIN FORT OR NOT ----
-- The fort civ's race, read once per start (a fort's civ never changes).
goblin_fort = goblin_fort or false

local function read_goblin_fort()
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local cr = civ and df.global.world.raws.creatures.all[civ.race]
    return cr ~= nil and cr.creature_id == 'GOBLIN'
end

function is_goblin_fort()
    return goblin_fort
end

-- Does this switch act in this fort? Livestock everywhere, the rest only
-- for goblins.
local function acts(name)
    return state[name] and (name == 'livestock' or goblin_fort)
end

function set_switch(name, on)
    state[name] = on and true or false
    save()
end

-- ==========================================
-- WHO THE BODY WAS
-- ==========================================
-- Sorts a dead unit into the switch that governs it, and says whether
-- DF's work step would count it as ours (and so needs the unit changed).
-- Pets first: a pet is tame too, and pets belong with our own dead.
-- No unit at all (rare) is treated as an outsider.
local function classify(unit)
    if not unit then return 'outsiders', false end
    local pet = false
    pcall(function() pet = dfhack.units.isPet(unit) end)
    if pet then return 'own_dead', true end
    if unit.flags1.tame then return 'livestock', true end
    if unit.civ_id ~= -1 and unit.civ_id == df.global.plotinfo.civ_id then
        return 'own_dead', true
    end
    return 'outsiders', false
end

-- ==========================================
-- CAPTIVES AND THE SLAUGHTER MARK (used by the overlays)
-- ==========================================
-- A captive here is a living sapient (CAN_LEARN, the same caste flag DF's
-- butcherable test reads) that is caged. Only sapients: DF's own menus
-- already handle animals, and sapients are what was tested.
-- CAGES ONLY. Chains were tried (2026-11-28) and dropped: the chained unit
-- walked off its chain, lost flags1.chained while the chain still pointed
-- at it, and was never slaughtered. A cage holds its unit; a chain does
-- not, and slaughter needs the unit to stay put until fetched.
function is_captive(u)
    if not u or dfhack.units.isDead(u) then return false end
    if not u.flags1.caged or u.flags2.locked_in_for_trading then return false end
    return dfhack.units.casteFlagSet(u.race, u.caste, df.caste_raw_flags.CAN_LEARN)
end

-- unit.flags2.slaughter (original name BUTCHERABLE) is DF's slaughter mark
-- (df-structures; it worked in play 2026-11-28).
function get_mark(u)
    return u.flags2.slaughter and true or false
end

function set_mark(u, on)
    u.flags2.slaughter = on and true or false
end

-- The captives inside one cage ITEM. A cage holds its units through
-- general_ref_contains_unitst refs (the same refs Dwarven Slavery removes
-- to free a captive).
function captives_in(cage)
    local out = {}
    for _, ref in ipairs(cage.general_refs) do
        if df.general_ref_contains_unitst:is_instance(ref) then
            local u = df.unit.find(ref.unit_id)
            if is_captive(u) then out[#out + 1] = u end
        end
    end
    return out
end

-- The cage item behind a built cage: the cage is the building's
-- construction item, kept in contained_items.
function cage_item_of(b)
    for _, ci in ipairs(b.contained_items) do
        if ci.item:getType() == df.item_type.CAGE then return ci.item end
    end
end

-- ==========================================
-- WHICH CORPSES QUALIFY
-- ==========================================
local function holder_is_butcher(it)
    local b = dfhack.items.getHolderBuilding(it)
    return b and b:getType() == df.building_type.Workshop
        and b.type == df.workshop_type.Butchers
end

-- A whole corpse that DF's work step will accept, that nothing else has
-- claimed, and that the player has not kept back. A corpse inside any
-- building but a butcher's shop is in a coffin (or similar) and is left
-- alone. Forbidden corpses are the player's to release.
local function corpse_ok(it)
    local f = it.flags
    if f.forbid or f.in_job or f.rotten or f.removed or f.garbage_collect
        or f.trader or f.hostile or f.in_inventory or f.construction
        or f.hidden or f.on_fire then
        return false
    end
    if f.in_building and not holder_is_butcher(it) then return false end
    if not it.corpse_flags.unbutchered then return false end
    -- SKELETONS are skipped. SEEN 2026-11-29: the corpses that kept
    -- failing were skeletons (a sturgeon's among them), lying in water;
    -- a skeleton still reads as unbutchered and unrotten, but has nothing
    -- left to butcher but bones. No corpse flag marks a skeleton (the
    -- corpse_flags in df-structures have none), so DF's own description
    -- is read: it names one "skeleton" or "mangled skeleton". English
    -- text, which is all DF has.
    local ok, desc = pcall(dfhack.items.getDescription, it, 0)
    if ok and desc and desc:find('skeleton', 1, true) then return false end
    if dfhack.units.casteFlagSet(it.race, it.caste,
            df.caste_raw_flags.NOT_BUTCHERABLE) then
        return false
    end
    return true
end

-- ==========================================
-- SHOPS
-- ==========================================
-- A finished shop with room for a job and no butcher job of its own. One
-- butcher job per shop, the way DF does it: its auto-butcher skips a shop
-- that already has one (exe, 0x14057f62e).
local function shop_free(b)
    if b:getBuildStage() < b:getMaxBuildStage() then return false end
    if #b.jobs >= SHOP_JOB_CAP then return false end
    for _, j in ipairs(b.jobs) do
        if j.job_type == df.job_type.ButcherAnimal then return false end
    end
    return true
end

local function shop_pos(b)
    return xyz2pos(b.centerx, b.centery, b.z)
end

-- The nearest qualifying corpse this shop can reach, or nil.
-- canWalkBetween is a walkability group lookup: cheap, but it cannot see
-- burrows or doors, so a bad pick still ends in a clean DF cancellation.
local function pick_corpse(shop, taken)
    local sp = shop_pos(shop)
    local best, best_d, best_unit, best_release
    local now = now_ticks()
    for _, it in ipairs(df.global.world.items.other.CORPSE) do
        local wait = state.retry[tostring(it.id)]
        if not taken[it.id] and not (wait and wait > now) and corpse_ok(it) then
            local unit = df.unit.find(it.unit_id)
            local switch, release = classify(unit)
            if acts(switch) then
                local x, y, z = dfhack.items.getPosition(it)
                local deep = false
                if x then
                    local des = dfhack.maps.getTileFlags(x, y, z)
                    deep = des ~= nil and (des.flow_size >= DEEP
                        or (des.flow_size > 0 and des.liquid_type == df.tile_liquid.Magma))
                end
                if x and not deep then
                    local ip = xyz2pos(x, y, z)
                    if dfhack.maps.canWalkBetween(ip, sp) then
                        local d = (x - sp.x)^2 + (y - sp.y)^2 + ((z - sp.z) * 3)^2
                        if not best_d or d < best_d then
                            best, best_d, best_unit, best_release = it, d, unit, release
                        end
                    end
                end
            end
        end
    end
    return best, best_unit, best_release
end

-- ==========================================
-- POSTING THE JOB
-- ==========================================
local function post(it, shop, unit, release)
    local job = dfhack.job.createLinked()
    job.job_type = df.job_type.ButcherAnimal
    job.pos = shop_pos(shop)

    -- The filter: DF's own vector and flags, without "butcherable" (it is
    -- the test that refuses sapients), sealed to this corpse. Wildcards are
    -- set by hand: 0 is a real value for some of these fields.
    local f = df.job_item:new()
    for _, field in ipairs({ 'reagent_index', 'reaction_id', 'has_tool_use' }) do
        pcall(function() f[field] = -1 end)
    end
    f.vector_id = df.job_item_vector_id.ANY_BUTCHERABLE
    f.flags1.nearby = true
    f.flags1.unrotten = true
    local mi = dfhack.matinfo.decode(it)
    f.item_type = it:getType()
    f.item_subtype = it:getSubtype()
    f.mat_type = mi and mi.type or -1
    f.mat_index = mi and mi.index or -1
    f.quantity = 1
    job.job_items.elements:insert('#', f)

    -- Reagent if it already lies in this shop, Hauled if it must be carried.
    local role = df.job_role_type.Hauled
    local holder = dfhack.items.getHolderBuilding(it)
    if holder and holder.id == shop.id then role = df.job_role_type.Reagent end
    dfhack.job.attachJobItem(job, it, role, 0, -1)
    -- Only now: with the corpse attached, nothing is left to seek.
    job.job_items.elements[0].quantity = 0

    if not dfhack.job.assignToWorkshop(job, shop) then
        dfhack.job.removeJob(job)
        return false
    end

    local rec = {
        corpse = it.id, race = it.race, shop = shop.id,
        unit = unit and unit.id or -1,
        first_item = df.global.item_next_id,
        gone = 0,
        posted = now_ticks(),   -- for JOB_TIMEOUT
    }
    -- Our own dead: make the unit stop counting as ours, and remember what
    -- it was so either ending can put it back.
    if release and unit then
        rec.restore = { tame = unit.flags1.tame, civ = unit.civ_id }
        unit.flags1.tame = false
        unit.civ_id = -1
    end
    state.jobs[tostring(job.id)] = rec
    return true
end

local function restore(rec)
    if not rec.restore then return end
    local u = df.unit.find(rec.unit)
    if u then
        u.flags1.tame = rec.restore.tame
        u.civ_id = rec.restore.civ
    end
end

-- ==========================================
-- COMPLETION: THE PRODUCTS BECOME FOOD
-- ==========================================
-- Is this item made of the butchered creature? Products are creature
-- materials (meat, fat, bone, skin), and matinfo names the creature.
local function of_race(it, race)
    local ok, mi = pcall(dfhack.matinfo.decode, it)
    if not ok or not mi or mi.mode ~= 'creature' or not mi.creature then
        return false
    end
    local cr = df.global.world.raws.creatures.all[race]
    return cr ~= nil and mi.creature.creature_id == cr.creature_id
end

-- Returns true if it cleared the flag, so callers can count.
local function unflag(it, rec, done)
    if done[it.id] then return false end
    done[it.id] = true
    if it.flags.dead_dwarf and it.id >= rec.first_item
        and it:getType() ~= df.item_type.CORPSE and of_race(it, rec.race) then
        it.flags.dead_dwarf = false
        return true
    end
    return false
end

-- DF leaves butchered parts INSIDE the shop as a rule (RM_Hide_Wing_
-- Lessons), so the shop's contained items come first; the ground on the
-- shop's tiles is checked too. Only items made after the job was posted,
-- of the butchered creature, are touched: an older flagged part lying in
-- the shop stays as it is. Returns how many items it cleared.
local function unflag_products(shop, rec)
    local done, n = {}, 0
    for _, ci in ipairs(shop.contained_items) do
        if unflag(ci.item, rec, done) then n = n + 1 end
    end
    local seen_blocks = {}
    for x = shop.x1, shop.x2 do
        for y = shop.y1, shop.y2 do
            local block = dfhack.maps.getTileBlock(x, y, shop.z)
            -- Keyed by the block's map position: DFHack is not promised to
            -- hand back the same Lua object for the same block twice.
            local bkey = block and ('%d,%d,%d'):format(
                block.map_pos.x, block.map_pos.y, block.map_pos.z)
            if block and not seen_blocks[bkey] then
                seen_blocks[bkey] = true
                for _, id in ipairs(block.items) do
                    local it = df.item.find(id)
                    if it then
                        local ix, iy, iz = dfhack.items.getPosition(it)
                        if iz == shop.z and ix and ix >= shop.x1 and ix <= shop.x2
                            and iy >= shop.y1 and iy <= shop.y2 then
                            if unflag(it, rec, done) then n = n + 1 end
                        end
                    end
                end
            end
        end
    end
    return n
end

-- ---- SLAUGHTER JOBS ----
-- The unit a SlaughterAnimal job is for: DF gives the job no item filters,
-- only a UNIT_SLAUGHTEREE ref (RM_Core_Services, 2026-10-08).
local function slaughteree_of(job)
    for _, ref in ipairs(job.general_refs) do
        if df.general_ref_unit_slaughtereest:is_instance(ref) then
            return df.unit.find(ref.unit_id)
        end
    end
end

-- Products of a finished slaughter become food. Called by the poll with
-- its note (job is nil then), and by on_completed in case DFHack ever does
-- report a slaughter as completed. With no note, rec is built from the job
-- itself, with first_item 0, so every flagged part of that creature in the
-- shop is cleared.
local function slaughter_done(job, rec)
    if not rec then
        local u = slaughteree_of(job)
        local shop = dfhack.buildings.findAtTile(job.pos)
        if not u or not shop then return end
        rec = { unit = u.id, race = u.race, shop = shop.id, first_item = 0,
            was_ours = (u.civ_id == df.global.plotinfo.civ_id) }
    end
    local shop = df.building.find(rec.shop)
    if not shop then return end
    if goblin_fort then
        local su = df.unit.find(rec.unit)
        if su and dfhack.units.casteFlagSet(su.race, su.caste, df.caste_raw_flags.CAN_LEARN) then
            local ok, sl = pcall(reqscript, 'internal/playing_goblins/slavery')
            if ok and sl and sl.on_slaughter then
                pcall(sl.on_slaughter, su, shop, rec.was_ours)
            end
        end
    end
    local n = unflag_products(shop, rec)
    if n == 0 then return end
    state.freed.slaughtered = (state.freed.slaughtered or 0) + 1
    -- Same reason as on_completed below: a unit DF still counts as ours
    -- would have its unflagged parts sent to a tomb, forever.
    local u = df.unit.find(rec.unit)
    local _, release = classify(u)
    if u and release then
        u.flags1.tame = false
        u.civ_id = -1
    end
end

-- DFHack's completion event, at frequency 0, reports only jobs that truly
-- finished, not ones the player cancelled (Lua API, eventful).
local function on_completed(job)
    local key = tostring(job.id)
    if job.job_type == df.job_type.SlaughterAnimal then
        slaughter_done(job, state.slaughter[key])
        state.slaughter[key] = nil
        save()
        return
    end
    local rec = state.jobs[key]
    if not rec then return end
    state.jobs[key] = nil
    local shop = df.building.find(rec.shop)
    if shop and unflag_products(shop, rec) > 0 then
        state.freed.butchered = (state.freed.butchered or 0) + 1
    end
    -- NO restore here. The body is butchered: put the unit back to our
    -- civ and DF counts him as ours again and sends his remains (the parts
    -- we just unflagged) to his tomb, where the coffin refuses them,
    -- forever (seen in play 2026-11-28). The unit stays released; only a
    -- job that fails with the corpse still whole gets restore() (poll).
    save()
end

-- ==========================================
-- THE POLL
-- ==========================================
local function poll()
    if not dfhack.isMapLoaded() then return end
    local shops = df.global.world.buildings.other.WORKSHOP_BUTCHER
    local changed = false

    -- ---- JOBS THAT ENDED WITHOUT COMPLETING ----
    -- Every job we post sits on a butcher shop, so the shops' job lists are
    -- the whole set of live ones.
    -- Slaughter jobs are noted here the first time they are seen.
    local live = {}   -- job id -> the job, for every job on a butcher shop
    for _, b in ipairs(shops) do
        for _, j in ipairs(b.jobs) do
            live[j.id] = j
            local key = tostring(j.id)
            if j.job_type == df.job_type.SlaughterAnimal and not state.slaughter[key] then
                local u = slaughteree_of(j)
                if u then
                    state.slaughter[key] = { unit = u.id, race = u.race, shop = b.id,
                        first_item = df.global.item_next_id,
                        was_ours = (u.civ_id == df.global.plotinfo.civ_id) }
                    changed = true
                end
            end
        end
    end
    -- A noted slaughter job that is gone; if its unit is dead, it was
    -- slaughtered (see the header for why the completion event misses
    -- these), so its parts become food now. A live unit means the job was
    -- cancelled, and the note goes after the grace polls.
    for key, rec in pairs(state.slaughter) do
        if live[tonumber(key)] then
            rec.gone = 0
        else
            local u = df.unit.find(rec.unit)
            if u and dfhack.units.isDead(u) then
                slaughter_done(nil, rec)
                state.slaughter[key] = nil
            else
                rec.gone = (rec.gone or 0) + 1
                if rec.gone >= GONE_GRACE then state.slaughter[key] = nil end
            end
            changed = true
        end
    end
    local now_t = now_ticks()
    for key, rec in pairs(state.jobs) do
        local job = live[tonumber(key)]
        if job then
            rec.gone = 0
            -- a record from before JOB_TIMEOUT existed starts its clock now
            rec.posted = rec.posted or now_t
            if now_t - rec.posted > JOB_TIMEOUT then
                -- stalled: take the job off the shop and rest the corpse
                pcall(dfhack.job.removeJob, job)
                restore(rec)
                state.retry[tostring(rec.corpse)] = now_t + RETRY_TICKS
                state.jobs[key] = nil
                changed = true
            end
        else
            rec.gone = (rec.gone or 0) + 1
            if rec.gone >= GONE_GRACE then
                restore(rec)
                -- failed: let this corpse rest before trying it again
                state.retry[tostring(rec.corpse)] = now_ticks() + RETRY_TICKS
                state.jobs[key] = nil
            end
            changed = true
        end
    end
    -- Waits that have run out are dropped, so the table stays small.
    local now = now_ticks()
    for id, until_tick in pairs(state.retry) do
        if until_tick <= now then
            state.retry[id] = nil
            changed = true
        end
    end

    -- ---- NEW JOBS ----
    if acts('outsiders') or acts('livestock') or acts('own_dead') then
        local taken = {}
        for _, b in ipairs(shops) do
            if shop_free(b) then
                local it, unit, release = pick_corpse(b, taken)
                if it then
                    taken[it.id] = true
                    if post(it, b, unit, release) then changed = true end
                end
            end
        end
    end

    if changed then save() end
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
function start()
    if running then return end
    load()
    goblin_fort = read_goblin_fort()
    eventful.onJobCompleted[EVENT_KEY] = function(j) pcall(on_completed, j) end
    eventful.enableEvent(eventful.eventType.JOB_COMPLETED, 0)
    repeatUtil.scheduleEvery(REPEAT_KEY, POLL_TICKS, 'ticks', function()
        local ok, err = pcall(poll)
        if not ok then dfhack.printerr('playing_goblins butchery: ' .. tostring(err)) end
    end)
    running = true
end

-- Units changed for a job still in flight are NOT put back here: the job
-- and its record are both saved, and the next load either sees the job
-- live or restores the unit once it is gone.
function stop()
    repeatUtil.cancel(REPEAT_KEY)
    eventful.onJobCompleted[EVENT_KEY] = nil
    running = false
end

function is_running()
    return running
end

-- A one-line summary for the playing-goblins command.
function status()
    local n, s = 0, 0
    for _ in pairs(state.jobs) do n = n + 1 end
    for _ in pairs(state.slaughter) do s = s + 1 end
    -- "in flight" counts only jobs not yet handled; "freed" counts bodies
    -- whose parts were made food, in this fort, ever.
    return ('%s fort; outsiders %s, livestock %s, own dead %s; in flight: %d butcher, %d slaughter; freed so far: %d butchered, %d slaughtered'):format(
        goblin_fort and 'goblin' or 'non-goblin (livestock only)',
        get_switch('outsiders') and 'on' or 'off',
        get_switch('livestock') and 'on' or 'off',
        get_switch('own_dead') and 'on' or 'off', n, s,
        state.freed.butchered or 0, state.freed.slaughtered or 0)
end