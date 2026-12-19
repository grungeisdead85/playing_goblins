--@ module = true
-- internal/playing_goblins/slavery.lua
-- ==========================================
-- PLAYING GOBLINS: SLAVERY AND SNATCHING
-- ==========================================
-- Goblin-fort slavery built on DF's native troll-laborer state, native
-- built-cage hauling (CageLargeCreature via cage.assigned_units), native
-- animal training (plotinfo.training.training_assignments), and native
-- uniform pickup (u.uniform.uniforms.CLOTHING + uniform_pickup).
--
-- THE FILES: this one plus internal/playing_goblins/slavery/*.lua. Each
-- file's header holds the measured DF mechanics for its part.
--   slavery.lua    saved state, Standing Orders switches, shared helpers,
--                  the public API, the poll, start and stop
--   links.lua      historical figures, entity links and positions; why a
--                  juvenile slave has no SLAVE link (sprites)
--   growth.lua     growing up: one redraw per stage, in or out of a cage
--   cages.lua      cages, dungeon zones, training assignments, chains,
--                  weapons, kill orders and breaking off combat
--   feelings.lua   thoughts, emotions, slave stress and goblin cruelty
--   breaking.lua   breaking in, enslaving and freeing; slave upkeep
--                  (titles, runtime flags, reversion, births, load)
--   snatching.lua  snatch marks, hauling to the dungeon, auto-capture
--   contest.lua    the grab and escape contests of a snatch
--   adoption.lua   goblins adopting slaves
--   duty.lua       war and hunting slave duty
--   uniforms.lua   slave gear and uniforms
--   training.lua   war and hunting slave combat training (demos, sparring,
--                  solo drills, archery practice)
--
-- HOW THE FILES TALK:
--   Each file is a DFHack module loaded with reqscript(). A function or
--   value another file needs is a module function there (no 'local') and
--   is called with that file's name in front: cages.find_free_cage(u).
--   Everything else stays local to its file. The saved state lives in this
--   file: slavery.state and slavery.save().
--   The files load each other in a circle: this file loads them all and
--   they load this one. DFHack allows that (dfhack.lua registers a
--   script's environment before running it), but a file that is still
--   loading is not finished, so the files call each other only from inside
--   functions, never while loading.
--   playing-goblins.lua and butchery.lua call only this file; its PUBLIC
--   API section forwards to the file that does the work.
--   Lua allows 200 locals per file, and each file has its own 200.
--
-- MEASURED 53.17 MECHANICS: THE SLAVE STATE
--   civ_id = fort_civ, population_id = -1, no site-government (group_id)
--   membership, flags1.tame = true, enemy.caste_flags.CAN_SPEAK = false,
--   PET = true, TRAINABLE_WAR/TRAINABLE_HUNTING = true (both per-unit
--   and caste raw), custom_profession = 'Slave' / 'War Slave' / 'Hunting
--   Slave'. DF lists them under Livestock with native slaughter, gelding,
--   adoption, and war/hunting buttons, keeps them on Labor, blocks squads
--   and nobles, and sends wounded slaves to the hospital.
--   enemy.caste_flags is unsaved in DF (same as diet.lua's CARNIVORE),
--   so start() reapplies it at load (breaking.reapply_slaves) without
--   clobbering training_level.
-- ==========================================

local repeatUtil = require('repeat-util')
local utils      = require('utils')

-- The other slavery files (list in the header). They load this file in
-- turn: see HOW THE FILES TALK.
local links     = reqscript('internal/playing_goblins/slavery/links')
local growth    = reqscript('internal/playing_goblins/slavery/growth')
local cages     = reqscript('internal/playing_goblins/slavery/cages')
local feelings  = reqscript('internal/playing_goblins/slavery/feelings')
local breaking  = reqscript('internal/playing_goblins/slavery/breaking')
local snatching = reqscript('internal/playing_goblins/slavery/snatching')
local contest   = reqscript('internal/playing_goblins/slavery/contest')
local adoption  = reqscript('internal/playing_goblins/slavery/adoption')
local duty      = reqscript('internal/playing_goblins/slavery/duty')
local uniforms  = reqscript('internal/playing_goblins/slavery/uniforms')
local training  = reqscript('internal/playing_goblins/slavery/training')

local SITE_KEY          = 'playing_goblins_slavery'
local REPEAT_KEY        = 'playing_goblins_slavery'

-- Maintenance poll; combat capture shifts to every 1 tick while hostiles are present.
POLL_TICKS = 20

-- Slow cycle. Work that is not timing-critical (titles, uniforms, pet unlocks,
-- the dead-fort guard, barracks training, goblin cruelty) runs once every
-- SLOW_EVERY polls (100 ticks at POLL_TICKS 20) instead of every poll. Each
-- piece has its own phase, so the cycle's cost is spread across polls rather
-- than landing on one. Captures, snatching, breaking, baby holds, slave
-- reversions and work beast combat duty stay on every poll.
-- Measured 2026-12-14 (pg-cost): eight full units.active sweeps per poll,
-- 2.6 ms per poll with no slaves on 122 units.
SLOW_EVERY = 5
local SLOW_PHASE = { beasts = 0, units_1b = 1, dead_fort = 2, training = 3, cruelty = 4 }
local poll_count = 0
-- Fort work beast unit ids, rebuilt by the slow beast sweep; other polls run
-- combat duty on these without walking every unit.
local beast_ids = {}

-- ==========================================
-- STATE
-- ==========================================
local function default_state()
    return {
        -- Off for a new fort (design 2026-12-05): goblins snatch the downed
        -- only once the player turns it on in Standing Orders.
        capture_downed = false,
        capture_downed_beasts = false,
        -- [tostring(unit_id)] = { hf=, orig_civ=, orig_pop=, orig_prof=, name= }
        slaves = {},
        -- [tostring(unit_id)] = { hf=, orig_civ=, orig_pop=, orig_prof=, orig_prof_enum=, name= }
        breaking = {},
        -- [tostring(unit_id)] = {
        --   mode = 'snatching'|'own_snatch'|'hauling',
        --   explicit = bool, cage_id = int, aggro_civ = int,
        --   orig_civ = int, alerted = bool,
        -- }
        snatch_marks = {},
        -- [tostring(cage_id)] = { dungeon_zone_id, ... } temporarily detached during haul
        detached_cages = {},
        -- [tostring(unit_id)] = { from = old cage id, zone = borrowed zone id },
        -- or { chain = chain id } off a chain: a prisoner on its way into the
        -- dungeon (cages.lua MOVING A PRISONER)
        moves = {},
        -- [tostring(unit_id)] = true when HAUL_ANIMALS is temporarily paused during a snatch
        suppressed_haul = {},
        -- [tostring(unit_id)] = true when HAUL_ANIMALS is temporarily enabled for a snatcher
        boosted_haul = {},
        -- Last known name of the Snatchers Work Detail (fallback if flag bit is ever cleared)
        snatch_wd_name = 'Snatchers',
        -- [tostring(unit_id)] = true for units titled 'Snatcher' by this mod
        snatcher_titled = {},
        -- [tostring(unit_id)] = { labor_idx, ... } paused only while handler fights/hunts/marches
        deployed_labors = {},
        -- [tostring(unit_id)] = true so freed fort-born slaves are never auto-re-enslaved
        freed_ids = {},
        -- Configurable combat uniforms (-1 = default auto-gear, -2 = unarmed/none, >=0 = entity_uniform.id)
        war_uniform_id = -1,
        hunter_uniform_id = -1,
        -- Work slaves' uniform (-1 = DF's own clothing, >=0 = entity_uniform.id; uniforms.lua)
        work_uniform_id = -1,
        -- Work beasts' uniforms (EQUIPS + CAN_LEARN fort beasts like Trolls and Blind Cave Ogres)
        beast_war_uniform_id = -1,
        beast_work_uniform_id = -1,
        slave_uniforms = {},
        -- [tostring(unit_id)] = true: freed babies kept caged until grown (cages.lua header)
        caged_freed = {},
        -- [tostring(unit_id)] = true: Release clicked, unit still in the cage
        -- (breaking.release: out on the next game tick; a baby once it is a child)
        releasing = {},
        -- [tostring(baby unit id)] = its mother's unit id: a baby we hold,
        -- its Mother id parked here so she cannot take it back (BABY HOLD)
        baby_holds = {},
        -- [tostring(unit_id)] = { kind=, act_id=, ev_id=, own=, slot=, started= }
        -- active combat training sessions for war/hunting slaves (training.lua)
        training = {},
        -- [tostring(unit_id)] = { labor_idx, ... } non-HUNT labors paused during training
        training_labors = {},
        stats = { enslaved = 0, freed = 0, snatched = 0 },
    }
end

state = state or default_state()
running = running or false
goblin_fort = goblin_fort or false

function save()
    if dfhack.isMapLoaded() and dfhack.world.isFortressMode() then
        dfhack.persistent.saveSiteData(SITE_KEY, state)
    end
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
    state.slaves = state.slaves or {}
    state.breaking = state.breaking or {}
    state.snatch_marks = state.snatch_marks or {}
    state.detached_cages = state.detached_cages or {}
    state.moves = state.moves or {}
    state.suppressed_haul = state.suppressed_haul or {}
    state.boosted_haul = state.boosted_haul or {}
    state.snatch_wd_name = state.snatch_wd_name or 'Snatchers'
    state.snatcher_titled = state.snatcher_titled or {}
    state.deployed_labors = state.deployed_labors or {}
    state.freed_ids = state.freed_ids or {}
    if state.war_uniform_id == nil then state.war_uniform_id = -1 end
    if state.hunter_uniform_id == nil then state.hunter_uniform_id = -1 end
    if state.work_uniform_id == nil then state.work_uniform_id = -1 end
    if state.beast_war_uniform_id == nil then state.beast_war_uniform_id = -1 end
    if state.beast_work_uniform_id == nil then state.beast_work_uniform_id = -1 end
    state.slave_uniforms = state.slave_uniforms or {}
    state.caged_freed = state.caged_freed or {}
    state.releasing = state.releasing or {}
    state.baby_holds = state.baby_holds or {}
    state.training = state.training or {}
    state.training_labors = state.training_labors or {}
    state.stats = state.stats or { enslaved = 0, freed = 0, snatched = 0 }
end

local function read_goblin_fort()
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local cr = civ and df.global.world.raws.creatures.all[civ.race]
    return cr ~= nil and cr.creature_id == 'GOBLIN'
end

function is_goblin_fort()
    return goblin_fort
end

function get_capture_downed()
    return state.capture_downed and true or false
end

function set_capture_downed(on)
    state.capture_downed = on and true or false
    save()
end

function get_capture_downed_beasts()
    return state.capture_downed_beasts and true or false
end

function set_capture_downed_beasts(on)
    state.capture_downed_beasts = on and true or false
    save()
end

-- Snatcher roster lives in DF's native Labor -> Work Details ("Snatchers").

-- ==========================================
-- HELPERS
-- ==========================================
function unit_name(u)
    return dfhack.units.getReadableName(u)
end

function announce(text, color)
    dfhack.gui.showAnnouncement(text, color or COLOR_YELLOW)
    print(dfhack.df2console('playing_goblins: ' .. text))
end

local logged_errors = {}

function log_error(context, err)
    local text = tostring(err)
    local key = context .. ':' .. (text:match('^[^\r\n]+') or text)
    if logged_errors[key] then return end
    logged_errors[key] = true
    local stamp = dfhack.isMapLoaded()
        and ('%d:%06d'):format(df.global.cur_year, df.global.cur_year_tick)
        or 'no-map'
    local entry = ('[%s] playing_goblins slavery (%s): %s'):format(stamp, context, text)
    dfhack.printerr(entry)
    local ok, root = pcall(dfhack.getDFPath)
    local path = (ok and root and root ~= '') and (root .. '/pg_errors.log') or 'pg_errors.log'
    local f = io.open(path, 'a')
    if f then
        f:write(entry .. '\n')
        f:close()
    end
end

-- Measured 2026-12-02: CAT=500, CRUNDLE=1000, DOG=3000, WOLF=4000, GOBLIN=6000,
-- BEAR_GRIZZLY=20000, TROLL=25000, HORSE=50000, CROCODILE_CAVE=60000.
AUTO_BEAST_MIN_SIZE = 3000

-- Flag name -> enum index, looked up once per name (false if unknown).
-- caste_flag runs hundreds of times a poll (pg-cost, 2026-12-14).
local CASTE_FLAG_IDX = {}

function caste_flag(u, name)
    local fl = CASTE_FLAG_IDX[name]
    if fl == nil then
        fl = df.caste_raw_flags[name] or false
        CASTE_FLAG_IDX[name] = fl
    end
    if not fl or not u then return false end
    return dfhack.units.casteFlagSet(u.race, u.caste, fl)
end

function is_living_creature(u)
    if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u) then
        return false
    end
    if dfhack.units.isUndead(u) or dfhack.units.isGhost(u) then
        return false
    end
    return true
end

-- CAN_LEARN first: most units (animals) fail there with one C call, before
-- is_living_creature's four. Both are pure checks, so the order changes nothing.
function is_living_sapient(u)
    return u ~= nil and caste_flag(u, 'CAN_LEARN') and is_living_creature(u)
end

function is_boss_caste(u)
    return caste_flag(u, 'MEGABEAST') or caste_flag(u, 'SEMIMEGABEAST')
        or caste_flag(u, 'FEATURE_BEAST') or caste_flag(u, 'TITAN')
        or caste_flag(u, 'UNIQUE_DEMON')
end

function is_predator_or_large_beast(u)
    if is_boss_caste(u) then return true end
    if caste_flag(u, 'LARGE_PREDATOR') or caste_flag(u, 'AMBUSHPREDATOR')
        or caste_flag(u, 'WEBBER') or caste_flag(u, 'THICKWEB') then
        return true
    end
    return (u.body and u.body.size_info and u.body.size_info.size_cur or 0) >= 15000
end

function is_hostile(u)
    if not u then return false end
    local f1 = u.flags1
    if f1.marauder or f1.active_invader or f1.invades or f1.hidden_ambusher then
        return true
    end
    if u.flags4 and u.flags4.agitated_wilderness_creature then
        return true
    end
    if u.invasion_id >= 0 and u.civ_id ~= df.global.plotinfo.civ_id then
        return true
    end
    if not is_fort_member(u) then
        local opp_id = u.opponent and u.opponent.unit_id or -1
        if opp_id >= 0 then
            local opp = df.unit.find(opp_id)
            if opp and is_fort_member(opp) then return true end
        end
    end
    return false
end

function is_unconscious(u)
    return u ~= nil and (u.counters.unconscious or 0) > 0
end

-- ---- DF'S OWN INCAPACITATION (read from the 53.17 exe, 2026-12-04) ----
-- DF treats a unit as unable to act when it is unconscious (counters.
-- unconscious > 0), webbed (counters.webbed 10+) or paralyzed (counters2.
-- paralysis 100+). The same three tests, at the same thresholds, wherever
-- it matters:
--   - DF's job code tests exactly these three (0x14133d490, 0x14133d710),
--     and its job cancel reasons include Unconscious, Webbed, Paralyzed;
--   - the unit sheet says "Unconscious", "Webbed", "Paralyzed" (short of the
--     thresholds: "Partially webbed", "Partially paralyzed", "Sluggish");
--   - its grip-struggle roll is 0 (0x141383c50; contest.lua);
--   - its stand test fails (0x141344920), as it does for babies and for any
--     unit whose working legs (one more on a crutch) are not more than half
--     its legs.
-- Sleep is unconsciousness to DF: a unit asleep in bed on its Sleep or Rest
-- job has its unconscious counter held at 2 (0x14136d4ee). Combat capture
-- and the snatch contest use the looser thresholds tested in play (any web,
-- paralysis 75+; is_downed, contest.is_helpless_for_snatch), which take in
-- all of DF's. This test decides quiet snatches (is_vulnerable).
function is_incapacitated(u)
    if not u then return false end
    return (u.counters.unconscious or 0) > 0
        or (u.counters.webbed or 0) >= 10
        or (u.counters2.paralysis or 0) >= 100
end

-- Asleep: on DF's Sleep job and gone to sleep. DF's own sign is the
-- unconscious counter (above); lying on the job's own tile is a fallback
-- in case a sleeper ever shows 0. A unit still walking to bed is awake.
function is_asleep(u)
    local j = u and u.job.current_job
    if not j or j.job_type ~= df.job_type.Sleep then return false end
    if (u.counters.unconscious or 0) > 0 then return true end
    local x, y, z = dfhack.units.getPosition(u)
    return x ~= nil and x == j.pos.x and y == j.pos.y and z == j.pos.z
end

-- Mirrors DF's wound-pain sum (FUN_14136d0f0) before DF zeroes u.counters.pain
-- whenever u.counters.unconscious > 0.
local function latent_wound_pain(u)
    if not u or caste_flag(u, 'NOPAIN') then return 0 end
    local p = u.counters.pain or 0
    if p > 0 or (u.counters.unconscious or 0) <= 0 then return p end
    local total = 0
    local wounds = u.body and u.body.wounds
    if wounds then
        for _, w in ipairs(wounds) do
            if (w.pain or 0) > 0 then total = total + w.pain end
            if w.parts then
                for _, part in ipairs(w.parts) do
                    if (part.pain or 0) > 0 then total = total + part.pain end
                end
            end
            if total >= 200 then return 200 end
        end
    end
    return total
end

-- Mirrors DF's stand check (FUN_141344920): working stance limbs must exceed
-- half of max (<= 1/2 for bipeds, <= 2/4 for quadrupeds). Requiring on_ground
-- avoids false positives on crutched units that are still standing.
local function cannot_stand(u)
    local smax = u and u.status2 and u.status2.limbs_stand_max or 0
    if smax <= 0 then return false end
    return (u.status2.limbs_stand_count or 0) <= math.floor(smax / 2)
        and u.flags1.on_ground == true
end

local function severe_blood_loss(u)
    local b = u and u.body
    local bmax = b and b.blood_max or 0
    return bmax > 0 and (b.blood_count or bmax) * 100 < bmax * 60
end

-- Incapacitated enough to spare and haul in combat (covers war spiders too).
-- An intact knockout still requires 250+ ticks so brief healthy exhaustion
-- faints don't send snatchers for targets that pop back up before arrival.
-- A shorter knockout (unc > 0, not asleep) counts only when the creature is
-- already physically wrecked: unable to stand (FUN_141344920), pain-shocked
-- (>= 100 latent wound pain, which DF masks out while unconscious), or past
-- 40% blood loss. Awake predators, bosses, and large beasts (>= 15000 size_cur)
-- stay in combat so soldiers don't walk away while they are still biting.
function is_downed(u)
    if not u then return false end
    if u.profession == df.profession.BABY then return true end
    local unc = u.counters.unconscious or 0
    local web = u.counters.webbed or 0
    local par = u.counters2.paralysis or 0
    if unc >= 250 or par >= 75 or web > 0 then return true end

    local crippled = cannot_stand(u)
    local pain = latent_wound_pain(u)

    if unc > 0 and not is_asleep(u) then
        if crippled or pain >= 100 or severe_blood_loss(u) then
            return true
        end
    end

    if not caste_flag(u, 'CAN_LEARN') and is_predator_or_large_beast(u) then
        return false
    end
    if caste_flag(u, 'CAN_LEARN') and pain >= 100 then return true end
    if crippled then return true end
    return false
end

-- Downed, incapacitated, asleep, or dizzy/nauseous (quiet-snatch eligible).
function is_vulnerable(u)
    if is_downed(u) or is_incapacitated(u) or is_asleep(u) then return true end
    if (u.counters.dizziness or 0) > 0 or (u.counters.nausea or 0) > 0 then
        return true
    end
    return false
end

function is_slave(u)
    return u ~= nil and state.slaves[tostring(u.id)] ~= nil
end

function is_breaking(u)
    return u ~= nil and state.breaking[tostring(u.id)] ~= nil
end

-- Fort-owned tame intelligent work beast (Troll, Blind Cave Ogre, Manera,
-- or any modded CAN_LEARN evil/cave minion) — distinct from state.slaves.
function is_work_beast(u)
    if not goblin_fort or not u then return false end
    -- Cheap field reads first: most units fail on civ or tame here, before the
    -- tostring() lookups in is_slave/is_breaking and the C calls below.
    -- Every check is a pure test, so the order gives the same answer.
    if u.civ_id ~= df.global.plotinfo.civ_id then return false end
    if not u.flags1.tame or u.flags1.incoming or u.flags1.merchant or u.flags1.diplomat
        or u.flags2.visitor or u.flags2.visitor_uninvited
        or u.flags2.locked_in_for_trading then
        return false
    end
    if is_slave(u) or is_breaking(u) then return false end
    if dfhack.units.isDead(u) or not dfhack.units.isActive(u) then return false end
    if not caste_flag(u, 'CAN_LEARN') then return false end
    return not dfhack.units.isCitizen(u, true)
end

-- One of the fort's own: a citizen (an insane one too), a DF resident, a
-- tame creature or one of our slaves, with no visitor flag. Our own civ's
-- merchants, guards and emissaries carry our civ id too, so the civ alone
-- cannot tell them apart; their merchant, diplomat or visitor flag does
-- (pg-visitors, 2026-12-04: every unit of a caravan of our civ and every
-- fort unit sorted correctly). Snatching takes a fort member quietly
-- ('own_snatch') and everyone else as an outsider (snatching.set_snatch).
function is_fort_member(u)
    if not u or u.civ_id ~= df.global.plotinfo.civ_id then return false end
    if u.flags1.merchant or u.flags1.diplomat
        or u.flags2.visitor or u.flags2.visitor_uninvited then
        return false
    end
    return dfhack.units.isCitizen(u, true) or u.flags2.resident
        or u.flags1.tame or is_slave(u)
end

-- On its way into the dungeon (cages.move_to_dungeon).
function is_moving(u)
    return u ~= nil and state.moves[tostring(u.id)] ~= nil
end

-- On its way off a chain into a dungeon cage (cages.move_to_dungeon).
function is_moving_off_chain(u)
    local mv = u and state.moves[tostring(u.id)]
    return mv ~= nil and mv.chain ~= nil
end

-- ==========================================
-- BABY HOLD
-- ==========================================
-- A free mother goes for her infant every tick: any living, non-ghost unit
-- whose Mother id is hers and that she is not carrying gets her Seek Infant
-- job, caged or not (Dwarf Fortress.exe 53.17, 0x1409FF910), and that job
-- takes the baby out of a built cage (pg-baby, 2026-12-05: four snatches,
-- four babies taken back). So a baby we hold has its Mother id parked in
-- state.baby_holds and set to -1: she stops looking for it, and puts it
-- down if she is carrying it (the same function, 0x1409FF4D0). The id goes
-- back once the baby is no longer held (poll() section 1e).
-- A baby needs no food or drink only while its own mother carries it
-- (0x14133CD20 drink, 0x140E4DEE0 food). A held baby is fed in its cage
-- like any prisoner: DF posts GiveWater and GiveFood for a baby too
-- (0x1413D14D5), for its Feed Patients/Prisoners workers.
function hold_baby(b, mother_id)
    local key = tostring(b.id)
    if state.baby_holds[key] then return end
    mother_id = mother_id or b.relationship_ids.Mother
    if not mother_id or mother_id < 0 then return end
    state.baby_holds[key] = mother_id
    b.relationship_ids.Mother = -1
    -- A Seek Infant job she already has for this baby goes too.
    local m = df.unit.find(mother_id)
    local j = m and m.job.current_job
    if j and j.job_type == df.job_type.SeekInfant then
        for _, r in ipairs(j.general_refs) do
            if df.general_ref_unit_infantst:is_instance(r) and r.unit_id == b.id then
                pcall(dfhack.job.removeJob, j)
                break
            end
        end
    end
end

-- Let go and waiting to come out of the cage: Release clicked and the game
-- not yet run (state.releasing; a baby until it is a child), or a freed baby
-- waiting to be a child (state.caged_freed).
function is_releasing(u)
    if not u then return false end
    local key = tostring(u.id)
    return state.releasing[key] ~= nil or state.caged_freed[key] ~= nil
end

function get_breaking_progress(u)
    local brec = u and state.breaking[tostring(u.id)]
    if not brec then return nil end
    return brec.rounds_done or 0, brec.rounds_needed or 1
end

-- True only when u is actually on the active map list. DF's trade-export
-- departure erases sold units from world.units.active while leaving
-- flags1.inactive == false, so UI action checks must verify membership.
local function is_on_active_map(u)
    if not u or u.flags2.cleanup_1 or u.flags2.cleanup_2 then return false end
    local uid = u.id
    for _, au in ipairs(df.global.world.units.active) do
        if au.id == uid then return true end
    end
    return false
end

-- Living caged sapient (own goblins and outsiders alike). Not a chained
-- one (tested 2026-12-04): nobody comes to break in a chained prisoner,
-- there is no way to move one from a chain to a cage, and DF lets a chained
-- unit walk off past the chain's reach to do jobs. Chains stay out until
-- they work both ways.
function can_enslave(u)
    if not goblin_fort or not is_living_sapient(u) or not is_on_active_map(u)
        or is_slave(u) or is_breaking(u) or is_work_beast(u) then
        return false
    end
    return u.flags1.caged == true and not u.flags2.locked_in_for_trading
end

-- A living sapient prisoner on a chain, not a slave. It can be moved off
-- the chain into a dungeon cage, where Enslave, slaughter and Release work
-- (cages.lua CHAINS and MOVING A PRISONER).
function can_move_off_chain(u)
    return goblin_fort and is_living_sapient(u) and is_on_active_map(u)
        and not is_slave(u) and not is_work_beast(u) and u.flags1.chained == true
end

-- Any living uncaged, unchained creature, our own included: citizens, slaves,
-- and (2026-12-19) our tame livestock and work beasts. DF only cages a tame
-- animal that comes from a pen or another cage, so the snatch is the way to
-- cage one anywhere. The fort's own go by the quiet 'own_snatch' path
-- (snatching.set_snatch): cage assigned, DF hauls, nothing pacified, so a
-- beast keeps its civ, taming and training.
function can_snatch(u)
    if not goblin_fort or not is_living_creature(u) or not is_on_active_map(u) then
        return false
    end
    if u.flags1.caged or u.flags1.chained then
        return false
    end
    -- On its way into a dungeon cage already: no snatch on top of the move.
    if is_moving(u) then return false end
    return true
end

function get_snatch(u)
    return u ~= nil and state.snatch_marks[tostring(u.id)] ~= nil
end

function get_snatch_mode(u)
    local rec = u and state.snatch_marks[tostring(u.id)]
    return rec and rec.mode or nil
end

function is_being_hauled(u)
    return u ~= nil and u.relationship_ids ~= nil and u.relationship_ids.Dragger >= 0
end

-- ---- TIME AND SKILLS (shared helpers) ----
-- Absolute game time in ticks, for the cooldowns and timers in every file.
TICKS_PER_YEAR = 403200

function now_ticks()
    return df.global.cur_year * TICKS_PER_YEAR + df.global.cur_year_tick
end

-- A unit's effective rating in a skill, by job_skill name (0 if unknown).
function unit_skill(u, name)
    local sk = df.job_skill[name]
    if sk == nil then
        log_error('unit_skill', 'unknown job_skill ' .. tostring(name))
        return 0
    end
    return dfhack.units.getEffectiveSkill(u, sk) or 0
end

-- ==========================================
-- PUBLIC API: CALLED BY playing-goblins.lua AND butchery.lua
-- ==========================================
-- The is_* / can_* / get_* queries above and the Standing Orders switches
-- live in this file. These forward to the file that does the work, so the
-- callers only ever need this file.
function enslave(u) return breaking.enslave(u) end
function cancel_breaking(u) return breaking.cancel_breaking(u) end
function free(u) return breaking.free(u) end
function release(u) return breaking.release(u) end
function cancel_release(u) return breaking.cancel_release(u) end
function adopt_bought_slave(u, entry) return breaking.adopt_bought_slave(u, entry) end
function on_captive_sold_pending(u) return breaking.on_captive_sold_pending(u) end
function on_slave_reclaimed_from_trader(u) return breaking.on_slave_reclaimed_from_trader(u) end
function on_slave_sold_departed(u) return breaking.on_slave_sold_departed(u) end
function set_snatch(u, on) return snatching.set_snatch(u, on) end
function take_raid_captive(u, orig_civ, from_site)
    return snatching.take_raid_captive(u, orig_civ, from_site)
end
function enslave_block_reason(u) return cages.enslave_block_reason(u) end
function move_to_dungeon(u) return cages.move_to_dungeon(u) end
function snatch_block_reason(u) return cages.snatch_block_reason(u) end
function on_slaughter(u, shop, was_ours) return feelings.on_slaughter(u, shop, was_ours) end
function list_uniform_options() return uniforms.list_uniform_options() end
function get_role_uniform(role) return uniforms.get_role_uniform(role) end
function set_role_uniform(role, unif_id) return uniforms.set_role_uniform(role, unif_id) end
function get_slave_uniform_override(u) return uniforms.get_slave_uniform_override(u) end
function set_slave_uniform_override(u, unif_id)
    return uniforms.set_slave_uniform_override(u, unif_id)
end

-- ==========================================
-- POLL: EVERY POLL_TICKS TICKS WHILE A GOBLIN FORT IS LOADED
-- ==========================================
-- Walks the slaves, the captives being broken in, the snatch marks and the
-- dungeon cages, and calls each file's upkeep. Saves once at the end if
-- anything changed.
local function poll()
    if not goblin_fort or not dfhack.isMapLoaded() then return end

    local changed = false
    local reserved = {}

    local our_civ = df.global.plotinfo.civ_id

    local now = now_ticks()
    local claimed_gear = nil

    -- This poll's place in the slow cycle (0 .. SLOW_EVERY - 1).
    poll_count = poll_count + 1
    local phase = poll_count % SLOW_EVERY

    -- Units still in world.units.active. Only section 1 reads it, and only
    -- for slaves, so the sweep is skipped when there are none.
    local active_units = {}
    if next(state.slaves) ~= nil then
        for _, au in ipairs(df.global.world.units.active) do
            active_units[au.id] = true
        end
    end

    -- 1. Prune dead slaves, catch wild reversions, sync titles, feelings, and combat gear.
    for key, rec in pairs(state.slaves) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) then
            cages.remove_training_assignment(uid)
            feelings.clear_slave_runtime_mood(uid)
            state.deployed_labors[key] = nil
            state.suppressed_haul[key] = nil
            state.boosted_haul[key] = nil
            state.training[key] = nil
            state.training_labors[key] = nil
            state.slaves[key] = nil
            changed = true
        elseif active_units[uid] and dfhack.units.isActive(u) then
            if cages.is_held_by_trader(u) then
                -- Sold to a caravan and still on-map: trade.lua handles
                -- buyback/seizure or clean history handoff on departure.
            elseif not u.flags1.tame or u.civ_id ~= our_civ
                or not cages.is_trained_level(u.training_level) then
                breaking.on_slave_reverted(u, rec, key)
                changed = true
            else
                if rec.caged_baby and u.profession ~= df.profession.BABY then
                    if u.flags1.caged then cages.release_from_cage(u) end
                    if u.flags1.chained then cages.release_from_chain(u) end
                    cages.unassign_from_cages(u.id)
                    rec.caged_baby = false
                    announce(unit_name(u) .. ' has grown and been released from the cage.', COLOR_YELLOW)
                    changed = true
                end
                if rec.was_juvenile and u.profession ~= df.profession.BABY
                    and u.profession ~= df.profession.CHILD then
                    rec.was_juvenile = false
                    u.profession = df.profession.STANDARD
                    u.profession2 = df.profession.STANDARD
                    -- Grown: the figure gets its SLAVE link now (links.lua header).
                    local grown_hf = df.historical_figure.find(u.hist_figure_id)
                    if grown_hf then links.add_slave_link(grown_hf, our_civ) end
                    breaking.apply_slave_runtime_flags(u)
                    if not cages.has_labors(u) then
                        dfhack.units.setAutomaticProfessions(u)
                    end
                    u.status.labors[df.unit_labor.ANIMALTRAIN] = false
                    changed = true
                end
                if growth.redraw(u, rec) then changed = true end
                breaking.sync_slave_title(u)
                cages.hold_revert_timer_in_bed(u, rec)
                if feelings.update_slave_feelings(u, rec) then changed = true end
                if duty.enforce_combat_slave_duty(u) then changed = true end
                claimed_gear = uniforms.equip_combat_slave(u, now, claimed_gear)
            end
        end
    end

    -- 1-beast. Title casing, combat duty, and EQUIPS-gated uniforms for fort
    -- work beasts (Trolls, Blind Cave Ogres, Maneras, and modded CAN_LEARN beasts).
    -- Slow phase: the full sweep below (titles, duty, uniforms) also rebuilds
    -- beast_ids. Every other poll: combat duty only, on the cached ids, so
    -- duty keeps its 20-tick timing. A new beast is picked up within one cycle.
    local beast_phase = (phase == SLOW_PHASE.beasts)
    if not beast_phase then
        for _, id in ipairs(beast_ids) do
            local u = df.unit.find(id)
            if u and is_work_beast(u) and not u.flags1.caged and not u.flags1.chained then
                if duty.enforce_combat_slave_duty(u) then changed = true end
            end
        end
    else
        beast_ids = {}
    end
    -- Empty table off-phase, so the sweep's body below runs only on the slow phase.
    local beast_sweep = beast_phase and df.global.world.units.active or {}
    for _, u in ipairs(beast_sweep) do
        if is_work_beast(u) then
            beast_ids[#beast_ids + 1] = u.id
            local cr = df.global.world.raws.creatures.all[u.race]
            local cs = cr and cr.caste[u.caste]
            local rname = (cs and cs.caste_name and cs.caste_name[0] ~= '' and cs.caste_name[0])
                or (cr and cr.name and cr.name[0]) or ''
            if rname ~= '' then
                local nice = (rname:gsub("(%a)([%w']*)", function(a, b)
                    return a:upper() .. b:lower()
                end))
                local war_t, hunt_t = 'War ' .. nice, 'Hunting ' .. nice
                local cur = u.custom_profession or ''
                if cur == '' or cur == war_t or cur == hunt_t then
                    local want = (u.profession == df.profession.TRAINED_WAR and war_t)
                        or (u.profession == df.profession.TRAINED_HUNTER and hunt_t) or ''
                    if cur ~= want then u.custom_profession = want end
                end
            end
            if not u.flags1.caged and not u.flags1.chained then
                if duty.enforce_combat_slave_duty(u) then changed = true end
                if caste_flag(u, 'EQUIPS') then
                    claimed_gear = uniforms.equip_combat_slave(u, now, claimed_gear)
                end
            end
        end
    end
    for key in pairs(state.deployed_labors) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            state.deployed_labors[key] = nil
            changed = true
        end
    end
    for key in pairs(state.slave_uniforms) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            state.slave_uniforms[key] = nil
            changed = true
        end
    end

    -- 1a. DF's own adoption with slaves as the candidates (adoption.lua header).
    adoption.run()

    -- 1b. Register fort-born Domesticated offspring of slave mothers, mark caged outsiders,
    -- and unlock caged/tamed PET_EXOTIC beasts so DF lists them in Creatures -> Other/Pets.
    -- Slow phase: born slaves, the caged outsiders' marauder flag (section 2
    -- also sets it when a snatch lands) and PET_EXOTIC unlocks change rarely.
    local units_1b = (phase == SLOW_PHASE.units_1b) and df.global.world.units.active or {}
    local sm_ready = (phase == SLOW_PHASE.units_1b) and cages.has_slave_master()
    for _, u in ipairs(units_1b) do
        if is_living_sapient(u) and not is_slave(u) then
            local key_u = tostring(u.id)
            local juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)
            if u.civ_id == our_civ and not u.flags1.caged
                and not is_breaking(u) and not state.freed_ids[key_u]
                and (juvenile or u.flags1.tame)
                and u.relationship_ids and u.relationship_ids.Mother >= 0
                and state.slaves[tostring(u.relationship_ids.Mother)] ~= nil then
                breaking.register_born_slave(u)
                changed = true
            elseif u.flags1.caged and not u.flags1.tame and u.civ_id ~= our_civ
                and not u.flags1.marauder then
                local brec = state.breaking[key_u]
                if not (brec and brec.orig_civ == our_civ) then
                    u.flags1.marauder = true
                    cages.flush_rel_map(u)
                end
            end
        elseif sm_ready and is_living_creature(u) and not caste_flag(u, 'CAN_LEARN')
            and caste_flag(u, 'PET_EXOTIC') and not u.enemy.caste_flags.PET
            and not u.flags2.locked_in_for_trading then
            if (u.flags1.caged and not u.flags1.tame and u.civ_id == -1)
                or (u.flags1.tame and u.civ_id == our_civ) then
                u.enemy.caste_flags.PET = true
            end
        end
    end

    -- 1c. Track captives currently being broken in via multi-round native TrainAnimal.
    for key, brec in pairs(state.breaking) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u) or is_slave(u) then
            cages.remove_training_assignment(uid)
            state.breaking[key] = nil
            changed = true
        elseif not u.flags1.caged and not u.flags1.chained then
            -- Released manually before training finished: abort break-in.
            breaking.cancel_breaking(u)
            changed = true
        elseif u.flags1.tame and cages.is_trained_level(u.training_level) then
            local trainer = feelings.find_nearby_trainer(u)
            local sk = trainer and unit_skill(trainer, 'ANIMALTRAIN') or 0
            local gain = (sk >= 10 and 3) or (sk >= 5 and 2) or 1
            local need = brec.rounds_needed or 1
            local done = math.min(need, (brec.rounds_done or 0) + gain)
            brec.rounds_done = done
            brec.rounds_needed = need
            feelings.feel_breaking_round(u, trainer)
            if done >= need then
                breaking.finish_enslave(u, brec)
            else
                -- Keep caged as untamed red Caged Prisoner during 1-2 week cooldown.
                cages.remove_training_assignment(uid)
                cages.clear_revert_timer(u)
                local cool_civ = (brec.orig_civ and brec.orig_civ >= 0 and brec.orig_civ ~= our_civ)
                    and brec.orig_civ or -1
                u.civ_id = cool_civ
                u.flags1.tame = false
                u.training_level = df.animal_training_level.WildUntamed
                u.flags2.resident = false
                if u.flags1.caged and brec.orig_civ ~= our_civ then
                    u.flags1.marauder = true
                end
                u.enemy.caste_flags.CAN_SPEAK = dfhack.units.casteFlagSet(
                    u.race, u.caste, df.caste_raw_flags.CAN_SPEAK)
                u.enemy.caste_flags.PET = false
                cages.flush_rel_map(u)
                brec.next_round_tick = now + math.random(8400, 16800)
                announce(('%s endured breaking (%d/%d).'):format(
                    unit_name(u), done, need), COLOR_YELLOW)
            end
            changed = true
        else
            -- A captive can grow up while waiting between rounds.
            if growth.redraw(u, brec) then changed = true end
            u.flags2.resident = false
            u.enemy.caste_flags.PET = false
            local want_civ = (brec.orig_civ and brec.orig_civ >= 0 and brec.orig_civ ~= our_civ)
                and brec.orig_civ or -1
            if u.civ_id ~= want_civ then
                u.civ_id = want_civ
                if u.flags1.caged and brec.orig_civ ~= our_civ then
                    u.flags1.marauder = true
                end
                cages.flush_rel_map(u)
            end
            if now >= (brec.next_round_tick or 0) then
                cages.ensure_training_assignment(uid)
            else
                cages.remove_training_assignment(uid)
            end
        end
    end

    -- 1d. Anyone else in a cage who grows up gets one redraw (growth.lua header).
    growth.scan_cages()
    -- Freed or released babies kept caged (breaking.free(), breaking.release())
    -- come out once they are children; an entry also drops if the unit is
    -- gone or no longer caged.
    for key in pairs(state.caged_freed) do
        local cu = df.unit.find(tonumber(key))
        if not cu or dfhack.units.isDead(cu) or not cu.flags1.caged then
            state.caged_freed[key] = nil
            changed = true
        elseif cu.profession ~= df.profession.BABY then
            cages.release_from_cage(cu)
            cages.unassign_from_cages(cu.id)
            state.caged_freed[key] = nil
            changed = true
        end
    end

    -- 1e. Baby holds (BABY HOLD): every caged baby is held, and so is one on
    -- its way to a cage (its snatch mark; snatching.lua BABY WATCH). Any
    -- other gets its Mother id back. A baby caged by any road is covered,
    -- saves from before the hold included.
    for _, b in ipairs(df.global.world.units.active) do
        if b.flags1.caged and b.profession == df.profession.BABY
            and b.relationship_ids.Mother >= 0 and not dfhack.units.isDead(b) then
            hold_baby(b)
            changed = true
        end
    end
    for key, mid in pairs(state.baby_holds) do
        local b = df.unit.find(tonumber(key))
        if not b or dfhack.units.isDead(b) then
            state.baby_holds[key] = nil
            changed = true
        elseif not state.snatch_marks[key]
            and not (b.flags1.caged and b.profession == df.profession.BABY) then
            if b.relationship_ids.Mother < 0 then b.relationship_ids.Mother = mid end
            state.baby_holds[key] = nil
            changed = true
        end
    end
    snatching.start_baby_watch()

    -- 2. Maintain active snatch marks and fire aggro on first outsider grab.
    for key, rec in pairs(state.snatch_marks) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u)
            or (is_slave(u) and rec.mode ~= 'own_snatch') then
            if u and not is_slave(u) then snatching.unpacify_captive(u, rec) end
            cages.unassign_from_cages(uid)
            state.snatch_marks[key] = nil
            changed = true
        elseif u.flags1.caged or u.flags1.chained then
            if rec.mode == 'snatching' and not rec.alerted then
                snatching.on_outsider_snatched(u, rec)
            elseif rec.mode == 'own_snatch' then
                if is_slave(u) then
                    local st, cap = feelings.scale_slave_stress(u, 2000, 22000)
                    feelings.add_emotion(u, 'FEAR', 'Jailed', st, cap, 1)
                else
                    feelings.feel_own_goblin_snatched(u)
                end
            end
            snatching.unpacify_captive(u, rec)
            -- Nothing keeps following a unit we caged: a merchant's pack horse
            -- left following its caged owner ran in circles beside the cage
            -- (2026-12-04). Combat captures already cut them loose
            -- (snatching.subdue_and_assign).
            cages.detach_followers(u)
            if u.flags1.caged then
                if is_living_sapient(u) then
                    if u.civ_id ~= our_civ and not u.flags1.tame then
                        u.flags1.marauder = true
                        cages.flush_rel_map(u)
                    end
                else
                    -- Convert snatched foreign mounts/beasts into trainable wild captives.
                    if u.civ_id ~= our_civ then
                        u.civ_id = -1
                        u.flags1.tame = false
                        u.flags1.forest = false
                        u.flags2.locked_in_for_trading = false
                        u.training_level = df.animal_training_level.WildUntamed
                        cages.flush_rel_map(u)
                    end
                    if cages.has_slave_master() and caste_flag(u, 'PET_EXOTIC') then
                        u.enemy.caste_flags.PET = true
                    end
                end
            end
            -- A mother we cage leaves her baby outside (snatching.take_loose_babies).
            if u.flags1.caged and is_living_sapient(u) then
                snatching.take_loose_babies(u)
            end
            snatching.award_snatch_caged_xp(u, rec)
            state.stats.snatched = (state.stats.snatched or 0) + 1
            state.snatch_marks[key] = nil
            changed = true
        elseif rec.mode == 'snatching' then
            if not rec.alerted and snatching.snatch_contact(u, rec) then
                snatching.on_outsider_snatched(u, rec)
                changed = true
            end
            local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
            -- Only a grab by one of ours counts. A merchant holds its pack
            -- animal's drag link (pg-cagewatch, 2026-12-04: horse U7522
            -- dragger U7521, its merchant), which set off a contest and the
            -- alarm before a snatcher was anywhere near. A merchant of our
            -- own civ carries our civ id, so the test is fort membership.
            if drg >= 0 then
                local holder = df.unit.find(drg)
                if not holder or not is_fort_member(holder) then drg = -1 end
            end
            local broke_free, break_msg = false, nil
            if drg >= 0 then
                local snatcher = df.unit.find(drg)
                if rec.snatcher_id ~= drg then
                    rec.snatcher_id = drg
                    changed = true
                end
                if snatcher and not rec.slave_snatcher_felt and is_slave(snatcher) then
                    rec.slave_snatcher_felt = true
                    feelings.feel_slave_snatched_victim(snatcher, u)
                    changed = true
                end
                if not rec.grab_checked then
                    rec.grab_checked = true
                    rec.grab_xp_given = true
                    if contest.is_helpless_for_snatch(u) then
                        cages.strip_weapons(u)
                        rec.next_struggle = now_ticks() + contest.STRUGGLE_INTERVAL
                        if snatcher then snatching.award_snatch_grab_xp(snatcher, 'helpless') end
                    elseif snatcher and not contest.snatch_grab_succeeds(snatcher, u) then
                        broke_free = true
                        break_msg = unit_name(u) .. ' fought off ' .. unit_name(snatcher) .. '!'
                        snatching.award_snatch_grab_xp(snatcher, 'failed')
                    else
                        rec.next_struggle = now_ticks() + contest.STRUGGLE_INTERVAL
                        if snatcher then snatching.award_snatch_grab_xp(snatcher, 'contested') end
                    end
                    changed = true
                elseif snatcher and not contest.is_helpless_for_snatch(u)
                    and (rec.struggles or 0) < 3
                    and now_ticks() >= (rec.next_struggle or 0) then
                    rec.next_struggle = now_ticks() + contest.STRUGGLE_INTERVAL
                    rec.struggles = (rec.struggles or 0) + 1
                    changed = true
                    if contest.snatch_escape_succeeds(snatcher, u) then
                        broke_free = true
                        break_msg = unit_name(u) .. ' broke free from ' .. unit_name(snatcher) .. '!'
                    end
                end
            elseif rec.alerted and rec.loud and not contest.is_helpless_for_snatch(u) and not snatching.has_active_snatcher(u, rec) then
                broke_free = true
                break_msg = unit_name(u) .. ' broke free and turned hostile!'
            end
            if broke_free then
                if not rec.alerted then snatching.on_outsider_snatched(u, rec) end
                snatching.provoke_hostile(u)
                cages.unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                if (state.capture_downed or state.capture_downed_beasts)
                    and snatching.start_combat_watch then
                    snatching.start_combat_watch()
                end
                announce(break_msg, COLOR_LIGHTRED)
                changed = true
            else
                if not cages.assigned_cage_of(uid) then
                    local cage = cages.find_free_cage(u, reserved)
                    if cage then
                        cages.assign_to_cage(cage, uid)
                        reserved[cage.id] = true
                        rec.cage_id = cage.id
                        changed = true
                    end
                end
                snatching.prioritize_snatch_job(uid, rec)
            end
        elseif rec.mode == 'hauling' or rec.mode == 'own_snatch' then
            local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
            local unc = (u.counters and u.counters.unconscious) or 0
            local broke_free, break_msg = false, nil
            if drg >= 0 then
                local snatcher = df.unit.find(drg)
                if snatcher and is_fort_member(snatcher) then
                    if rec.snatcher_id ~= drg then
                        rec.snatcher_id = drg
                        changed = true
                    end
                    if not rec.grab_xp_given then
                        rec.grab_xp_given = true
                        snatching.award_snatch_grab_xp(snatcher, 'helpless')
                        changed = true
                    end
                    if not rec.slave_snatcher_felt and is_slave(snatcher) then
                        rec.slave_snatcher_felt = true
                        feelings.feel_slave_snatched_victim(snatcher, u)
                        changed = true
                    end
                end
            end
            if rec.mode == 'hauling' and rec.pacified and not rec.explicit then
                if drg < 0 and unc <= 0 and not is_downed(u)
                    and not contest.is_helpless_for_snatch(u) and not u.flags1.on_ground then
                    broke_free = true
                    break_msg = unit_name(u) .. ' recovered and broke free!'
                elseif drg >= 0 then
                    if not rec.next_struggle then
                        rec.next_struggle = now_ticks() + contest.STRUGGLE_INTERVAL
                        changed = true
                    elseif not contest.is_helpless_for_snatch(u)
                        and (rec.struggles or 0) < 2
                        and now_ticks() >= rec.next_struggle then
                        rec.next_struggle = now_ticks() + contest.STRUGGLE_INTERVAL
                        rec.struggles = (rec.struggles or 0) + 1
                        changed = true
                        local snatcher = df.unit.find(drg)
                        if snatcher and contest.snatch_escape_succeeds(snatcher, u) then
                            broke_free = true
                            break_msg = unit_name(u) .. ' broke free from ' .. unit_name(snatcher) .. '!'
                        end
                    end
                end
            end
            if broke_free then
                snatching.unpacify_captive(u, rec)
                snatching.provoke_hostile(u)
                snatching.restore_kill_orders(uid, rec.kill_squads)
                cages.unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                if (state.capture_downed or state.capture_downed_beasts)
                    and snatching.start_combat_watch then
                    snatching.start_combat_watch()
                end
                announce(break_msg, COLOR_LIGHTRED)
                changed = true
            else
                if rec.pacified then
                    cages.clear_kill_orders(uid)
                    if snatching.start_combat_watch then snatching.start_combat_watch() end
                end
                if not cages.assigned_cage_of(uid) then
                    local cage = cages.find_free_cage(u, reserved)
                    if cage then
                        cages.assign_to_cage(cage, uid)
                        reserved[cage.id] = true
                        rec.cage_id = cage.id
                        changed = true
                    elseif not rec.explicit then
                        snatching.unpacify_captive(u, rec)
                        state.snatch_marks[key] = nil
                        changed = true
                    end
                end
                snatching.prioritize_snatch_job(uid, rec)
            end
        end
    end

    -- 2b. Dead-fort guard: release pacified captives if no free citizens remain.
    -- Slow phase: a fort running out of free citizens is not a timing matter.
    -- Off-phase, any_free_citizen starts true so nothing is released.
    local dead_fort_phase = (phase == SLOW_PHASE.dead_fort)
    local any_free_citizen = not dead_fort_phase
    local units_2b = dead_fort_phase and df.global.world.units.active or {}
    for _, c in ipairs(units_2b) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and not c.flags1.caged
            and not c.flags1.tame and not is_slave(c)
            and not state.snatch_marks[tostring(c.id)]
            and is_living_sapient(c) then
            any_free_citizen = true
            break
        end
    end
    if not any_free_citizen then
        for key, rec in pairs(state.snatch_marks) do
            if rec.pacified then
                local uid = tonumber(key)
                snatching.unpacify_captive(df.unit.find(uid), rec)
                cages.unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                changed = true
            end
        end
    end

    -- 3. Catch downed hostiles and arm 1-tick combat watch while any are active.
    if state.capture_downed or state.capture_downed_beasts then
        local any_hostile, captured = snatching.check_downed_hostiles(reserved)
        if captured then changed = true end
        if any_hostile and snatching.start_combat_watch then snatching.start_combat_watch() end
    end

    -- 1d. Cancel any stale basic TrainAnimal job when War/Hunting training is toggled on.
    duty.sync_combat_train_jobs()

    -- 1e-train. War/hunting slave barracks demonstrations, sparring, drills, archery.
    -- Slow phase: joining barracks events; live sessions keep their own 1-tick watch.
    if phase == SLOW_PHASE.training and training.poll() then changed = true end

    -- 3a. Keep the Snatchers Work Detail present, sync HAUL_ANIMALS gating, and reconcile titles.
    if snatching.ensure_snatch_work_detail() then changed = true end
    if snatching.sync_snatch_haul_suppression() then changed = true end
    if snatching.sync_snatcher_titles() then changed = true end

    -- 3b. Goblin waterfall-of-cruelty thoughts, mist neutralization, and slave torment.
    -- Slow phase: cruelty cooldowns are 600 to 6000 ticks, so 100-tick checks
    -- lose nothing there. A Waterfall or EMPATHY record can now count once in
    -- DF's 100-tick stress tally before it is flipped.
    if phase == SLOW_PHASE.cruelty then feelings.poll_goblin_cruelty() end

    -- 4. Releases still marked (breaking.release): a baby once it is a child,
    --    and any mark left in a save (the click's tick timer does not survive
    --    a reload). An entry drops if the unit is gone or already out.
    for key in pairs(state.releasing) do
        local ru = df.unit.find(tonumber(key))
        if not ru or dfhack.units.isDead(ru) or not ru.flags1.caged then
            state.releasing[key] = nil
            changed = true
        elseif ru.profession ~= df.profession.BABY then
            breaking.finish_release(ru)
            changed = true
        end
    end

    -- Moves into the dungeon that have arrived, stalled or let the unit go.
    if cages.sweep_moves() then changed = true end

    -- Re-attach any dungeon cages once their haul finishes, cancels, or vanishes.
    for cid_str in pairs(state.detached_cages) do
        local cid = tonumber(cid_str)
        local cage = cid and df.building.find(cid)
        if not cage or not df.building_cagest:is_instance(cage)
            or cages.cage_occupied(cage) or #cage.assigned_units == 0 then
            cages.reattach_dungeon_zones(cid)
            changed = true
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
    if goblin_fort then
        breaking.reapply_slaves()
        if snatching.ensure_snatch_work_detail() then save() end
        training.start_watch()
        repeatUtil.scheduleEvery(REPEAT_KEY, POLL_TICKS, 'ticks', function()
            local ok, err = xpcall(poll, debug.traceback)
            if not ok then log_error('poll', err) end
        end)
    end
    running = true
end

function stop()
    snatching.stop_combat_watch()
    snatching.stop_baby_watch()
    training.stop_watch()
    repeatUtil.cancel(REPEAT_KEY)
    if dfhack.isMapLoaded() then
        local c1 = snatching.restore_suppressed_haul()
        local c2 = duty.restore_all_deployed_labors()
        local c3 = training.restore_all_training_labors()
        if c1 or c2 or c3 then save() end
    end
    -- Each file clears its own runtime caches.
    feelings.reset()
    uniforms.reset()
    duty.reset()
    growth.reset()
    training.reset()
    logged_errors = {}
    running = false
end

function is_running()
    return running
end

function status()
    if not goblin_fort then return 'non-goblin fort (inactive)' end
    local n, b, m = 0, 0, 0
    for _ in pairs(state.slaves) do n = n + 1 end
    for _ in pairs(state.breaking) do b = b + 1 end
    for _ in pairs(state.snatch_marks) do m = m + 1 end
    return ('slave master %s, dungeon %s, training zone %s; slaves %d, breaking %d, snatch marks %d, snatch incapacitated sapients %s / beasts %s, snatchers %s; totals: %d enslaved, %d freed, %d snatched'):format(
        cages.has_slave_master() and 'yes' or 'no',
        cages.has_dungeon_zone() and 'yes' or 'no',
        cages.has_animal_training_zone() and 'yes' or 'no',
        n, b, m,
        get_capture_downed() and 'on' or 'off',
        get_capture_downed_beasts() and 'on' or 'off',
        snatching.snatchers_status(),
        state.stats.enslaved or 0, state.stats.freed or 0, state.stats.snatched or 0)
end
