--@ module = true
-- internal/playing_goblins/slavery/training.lua
-- ==========================================
-- SLAVERY: COMBAT TRAINING (DEMONSTRATIONS, SPARRING, DRILLS & ARCHERY)
-- ==========================================
-- Lets War Slaves (TRAINED_WAR) and Hunting Slaves (TRAINED_HUNTER) train
-- combat skills natively in barracks and archery ranges — both alongside
-- their training goblin handler and autonomously on a part-time schedule
-- when idle. Part of slavery.lua (overview and file list there).
--
-- MEASURED 53.17 MECHANICS (read from Dwarf Fortress.exe 53.17, 2026-12-07):
--
--   WHY SQUAD TRAINING MISSES SLAVES
--     Military training enrolls squad members through 0x140082480, which
--     skips units with squad_position == -1 (+0x1F4) and stores active
--     events on squad.positions[pos] (read by 0x1413E55F0), never on
--     u.activities. The parent barracks dispatcher (combat_trainingst,
--     0x14009FCA0) calls attendee classifier 0x1413E57A0, which returns
--     immediately when squad_id == -1 (+0x1F0).
--
--   THE TWO NON-SQUAD ACTIVITY HOOKS IN UNIT AI (0x140228290)
--     DF's main unit AI decision loop dispatches two non-squad activity
--     vectors at priority 0x4b (75) — the same priority as squad duty,
--     and BEFORE checking for new civilian jobs — with zero checks on
--     flags1.tame, squad_id, civ_id, or CAN_SPEAK:
--       1. u.social_activities (+0x2D0, getter 0x1413E97E0): walks an
--          activity_entry's events backwards, matches u.id inside
--          ev.participants.units, checks vtable[12] (0x140077660:
--          not ev.flags.dismissed), and returns that child event.
--          Leaves u.uniform.cur_uniform at 0 (CLOTHING), so gear is
--          never swapped or stripped.
--          HAZARD: if the child event becomes dismissed while act.id
--          remains in u.social_activities, 0x1413E97E0 falls through to
--          act.events[0] (training_sessionst). The 1-tick watch below
--          clears u.social_activities the tick ev.flags.dismissed flips.
--       2. u.individual_drills (+0x2B8, getter 0x1413E9930): returns the
--          last event of an activity_entry. Also sets the unit AI's
--          weapon-draw flag (bVar31 = 1 in 0x140228290), so DF natively
--          draws Strapped weapons into hand (inv.mode == Weapon, 1),
--          which DF's equipped-weapon finder 0x141356C40 requires for
--          solo drills and archery practice.
--
--   CHILD EVENTS (ALL SQUAD-FREE & TAME-SAFE)
--     - activity_event_skill_demonstrationst (process 0x140082A50):
--         Only the organizer's squad_id is checked. Students path to the
--         barracks and receive full native skill XP (0x141354400),
--         physical/rust training (0x1413EE000), discipline XP (0x56),
--         and the demonstration thought (0xc0) as long as they are in
--         ev.participants and not unconscious/webbed/paralyzed.
--     - activity_event_sparringst (process 0x14008C570, match step
--         0x1413E6D90): checks only exhaustion (< 4000) and standing/
--         grasping limbs; auto-pairs waiting participants from
--         participants.free_histfigs/free_units into 2- or 3-unit groups.
--         NON-LETHALITY VERIFIED: right before every sparring attack
--         (0x14065D560(..., 0x80, ...)), 0x1413E6D90 sets flags2 |= 2
--         (+0x114) on both combatants and clears it immediately after,
--         so armed slaves spar safely with their real weapons.
--     - activity_event_individual_skill_drillst (process 0x14008B3A0,
--         vtable[12] 0x1400898A0): checks barracks, exhaustion (< 3000),
--         and held weapon (0x141356C40, falling back to unarmed/dodging).
--         Confirmed live 2026-12-07 on War Slave Osnun (U4817): walked to
--         barracks fully armed and gained SWORD, DISCIPLINE, MELEE_COMBAT,
--         WRESTLING, GRASP_STRIKE, and DODGING XP natively.
--         GUARD: vtable[12] (0x1400898A0) aborts with reason 5 if
--         act.type == 1 (IndividualSkillDrill; TrainingSession is 0) AND
--         flags3.verify_personal_training (bit 11) is set. Using act.type =
--         TrainingSession (0) and keeping bit 11 clear avoids the abort.
--     - activity_event_ranged_practicest (process 0x14008BFE0, vtable[12]
--         0x14008BC90, vtable[13] 0x1400784A0, ammo finder 0x14008B9E0):
--         tame-safe and squad-free. vtable[12] requires an ArcheryRange
--         zone, fire_from inside it, a held ranged weapon (0x141356C40),
--         and matching quiver ammo via 0x14008B9E0 (when squad == NULL,
--         reads quiver AMMO whose item ID is binary-searched in
--         u.uniform.uniforms.TRAINING_RANGED and whose ammo_class matches
--         weapon.subtype.ranged_ammo); returns 0x13 if either is missing.
--         vtable[13] decrements ev.countdown (+0xB8) while > 0 and returns
--         1 (skipping 0x140A23C90), returning 0 once countdown reaches 0.
--
--   PREEMPTION IN UNIT AI (0x140228290, measured 2026-12-08)
--     - Active jobs (u.job.current_job) run at priority 0x55 (85) and
--       return before DF checks u.social_activities / u.individual_drills
--       (priority 0x4b / 75). Handler-led training detaches non-needs
--       labor jobs via duty.release_slave_job() so working slaves attend.
--     - DF's fort job assigner only skips squad members on active Train
--       orders; non-squad slaves with u.job.current_job == nil and enabled
--       civilian labors get pulled off sparring/drills onto hauling/farming
--       jobs (measured 2026-12-08: FertilizeField at 101:201935 cancelled
--       Act#3182/#3183; StoreItemInBag at 101:206535 cancelled Act#3200).
--       Non-HUNT labors are paused in state.training_labors during active
--       sessions and restored on exit/stop (leaving HUNT on prevents
--       0x1413E9A20 from stripping bow/quiver/bolts).
--     - Live archery confirmed 2026-12-08 on War Slave Queca (U5205):
--       walked 530 ticks to ArcheryRange B#99 with cur_uniform=3 locked
--       and fired 11+ consecutive bolts (25->14) with zero gear drops.
--     - Stale caravan/diplomat meeting requests in plotinfo.meeting_requests
--       cancel activities; cleared in breaking.lua and guarded here.
--
--   WHY SLAVES STRIPPED GEAR & THE UNIFORM LOCK (0x140A23C90, 0x1413E9A20)
--     Before running any u.individual_drills event, 0x140A23C90 reads the
--     event's requested uniform slot from vtable[21] (+0xA8):
--       1 (REGULAR)         combat_trainingst, skill_demonstrationst,
--                           individual_skill_drillst (0x140068B30)
--       2 (TRAINING)        sparringst (0x140068B70)
--       3 (TRAINING_RANGED) ranged_practicest (0x140068B50)
--     If cur_uniform != wanted, 0x140A23C90 writes cur_uniform = wanted,
--     sets pickup_flags.update = true (+0x280 bit 0), and calls
--     0x1413E9A20 — which immediately WIPES uniforms[cur_uniform] and,
--     finding squad_id == -1, queues every worn/carried item into
--     uniform_drop. Conversely, if pickup_flags.update == false and
--     cur_uniform already equals wanted, 0x1413E9A20 returns immediately.
--     Likewise on exit: letting DF flip cur_uniform back to 0 triggers
--     0x1413E9A20's cur_uniform == 0 path, which removes non-labor melee
--     weapons (type 0x18) from CLOTHING and drops them.
--     FIX: before inserting a slave-owned activity into u.individual_drills,
--     mirror CLOTHING + current inventory (+ quiver ammo for slot 3) into
--     the matching slot and set cur_uniform = slot, pickup_flags.update =
--     false. Retire the session in our 1-tick watch right before countdown
--     reaches 0 (or on dismissal/exhaustion/deployment) and restore
--     cur_uniform = 0 with pickup_flags.update = false in the same tick.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery    = reqscript('internal/playing_goblins/slavery')
local links      = reqscript('internal/playing_goblins/slavery/links')
local duty       = reqscript('internal/playing_goblins/slavery/duty')
local snatching  = reqscript('internal/playing_goblins/slavery/snatching')
local repeatUtil = require('repeat-util')

local TRAIN_WATCH_KEY = 'playing_goblins_slavery_training'
local watching = false

-- Per-slave training cooldowns (absolute game ticks, runtime only).
-- rejoin_cd throttles both handler-led and autonomous re-entry after any exit
-- so an aborted/abandoned event can never oscillate on every poll.
local auto_cd   = {}
local rejoin_cd = {}

-- Tunables (1 DF day = 1200 ticks).
local AUTO_CD_MIN          = 3600   -- 3 days between autonomous sessions
local AUTO_CD_MAX          = 6000   -- 5 days between autonomous sessions
local REJOIN_CD_TICKS      = 300    -- 1/4 day floor before re-entering any training
local DRILL_COUNTDOWN      = 800    -- ~0.67 day solo drill
local SPAR_COUNTDOWN       = 1400   -- decrements by 2/tick with 2 slaves (~700 ticks)
local ARCHERY_COUNTDOWN    = 1200   -- 0x1400784A0 ticks down during walk (~530t measured)
local MAX_SESSION_TICKS    = 1800   -- hard ceiling so archery/sparring never runs forever
local RETIRE_MARGIN        = 15     -- retire slave-owned events before DF hits 0
local START_EXHAUSTION_MAX = 2000   -- leave headroom under DF's 3000/4000 cutoffs
local DRILL_EXHAUSTION_CAP = 2900
local SPAR_EXHAUSTION_CAP  = 3850

local SLOT_BY_IDX = {
    [1] = 'REGULAR',
    [2] = 'TRAINING',
    [3] = 'TRAINING_RANGED',
}

-- Needs jobs that autonomous or handler-led training should not interrupt.
local BUSY_NEEDS_JOBS = {}
for _, name in ipairs({
    'Eat', 'GetProvisions', 'Drink', 'DrinkItem', 'DrinkBlood',
    'Sleep', 'Rest', 'RecoverWounded', 'CleanSelf', 'SeekInfant',
    'PickupEquipment', 'TrainAnimal', 'TrainWarAnimal', 'TrainHuntingAnimal',
    'ConstructBuilding', 'DestroyBuilding', 'PullLever', 'CageLargeCreature',
    'Hunt',
}) do
    if df.job_type[name] ~= nil then
        BUSY_NEEDS_JOBS[df.job_type[name]] = true
    end
end

-- Called by slavery.stop().
function reset()
    auto_cd = {}
    rejoin_cd = {}
end

-- Called by feelings.clear_slave_runtime_mood().
function forget(uid)
    auto_cd[uid] = nil
    rejoin_cd[uid] = nil
end

function is_training(u)
    return u ~= nil and slavery.state.training[tostring(u.id)] ~= nil
end

-- True when u is currently in a sparring event whose participants include other_uid.
-- Keeps duty.lua and tick_watch() from mistaking a sparring partner for real combat.
function is_sparring_with(u, other_uid)
    if not u or not other_uid or other_uid < 0 then return false end
    local rec = slavery.state.training[tostring(u.id)]
    if not rec or (rec.kind ~= 'slave_spar' and rec.kind ~= 'squad_spar') then
        return false
    end
    local act = df.activity_entry.find(rec.act_id)
    if not act then return false end
    for _, ev in ipairs(act.events) do
        if ev.event_id == rec.ev_id and not ev.flags.dismissed then
            local ok, part = pcall(function() return ev.participants end)
            if ok and part then
                for _, id in ipairs(part.units) do
                    if id == other_uid then return true end
                end
            end
            break
        end
    end
    return false
end

-- ==========================================
-- HELPERS: ELIGIBILITY, ZONES, GEAR, PARTICIPANTS
-- ==========================================
-- Covers both combat slaves and CAN_LEARN combat work beasts (War Trolls,
-- War Blind Cave Ogres, War Maneras, and modded intelligent war beasts).
local function is_combat_slave(u)
    if not u or not (slavery.is_slave(u) or slavery.is_work_beast(u)) then
        return false
    end
    return u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER
end

local function erase_activity_ref(refs, act)
    if not refs then return false end
    local removed = false
    for i = #refs - 1, 0, -1 do
        local r = refs[i]
        if r and r.type == df.specific_ref_type.ACTIVITY
            and (act == nil or r.data.activity == act) then
            refs:erase(i)
            pcall(df.delete, r)
            removed = true
        end
    end
    return removed
end

-- Slaves don't get audiences with the Warband Leader/Chieftain. Stressed slaves
-- generate u.status.complaints (MEET_WORKERS) and former diplomats can linger in
-- plotinfo.meeting_requests; both spawn plotinfo.activities entries that hijack
-- the slave (and noble) into "Attend Meeting". Mirrors DF's teardown (0x140e75780).
local function clear_stale_meeting(u)
    if not u then return end
    pcall(function()
        local comps = u.status and u.status.complaints
        local has_comp = comps and #comps > 0
        local has_meet = u.meeting and (u.meeting.state ~= 0
            or u.meeting.target_entity ~= -1 or u.meeting.target_role ~= -1)
        local has_ref = false
        for _, r in ipairs(u.specific_refs) do
            if r.type == df.specific_ref_type.ACTIVITY then has_ref = true; break end
        end
        local mr = df.global.plotinfo.meeting_requests
        local in_mr = false
        if mr then
            for i = #mr - 1, 0, -1 do
                if mr[i] == u.id then
                    mr:erase(i)
                    in_mr = true
                end
            end
        end
        if not (has_comp or has_meet or has_ref or in_mr) then return end

        -- 1. Drop queued worker complaints so DF won't reschedule MEET_WORKERS.
        if has_comp then
            for i = #comps - 1, 0, -1 do
                local c = comps[i]
                comps:erase(i)
                if c then pcall(df.delete, c) end
            end
        end

        -- 2. Tear down any active meeting in plotinfo.activities (0x140e75780).
        local acts = df.global.plotinfo.activities
        if acts then
            for i = #acts - 1, 0, -1 do
                local act = acts[i]
                if act and (act.unit_actor == u.id or act.unit_noble == u.id) then
                    local actor = act.unit_actor >= 0 and df.unit.find(act.unit_actor) or nil
                    local noble = act.unit_noble >= 0 and df.unit.find(act.unit_noble) or nil
                    if actor then erase_activity_ref(actor.specific_refs, act) end
                    if noble then erase_activity_ref(noble.specific_refs, act) end
                    if act.place >= 0 then
                        local bld = df.building.find(act.place)
                        if bld then pcall(erase_activity_ref, bld.specific_refs, act) end
                    end
                    acts:erase(i)
                    pcall(df.delete, act)
                end
            end
        end

        -- 3. Scrub any orphaned ACTIVITY ref on u, reset u.meeting, and halt
        --    an active walk-to-meeting if u has no real job.
        erase_activity_ref(u.specific_refs, nil)
        if u.meeting then
            u.meeting.state = 0
            u.meeting.target_entity = -1
            u.meeting.target_role = -1
        end
        if not u.job.current_job and u.path then
            u.path.goal = df.unit_path_goal.None
            u.path.dest.x = -30000
            u.path.dest.y = -30000
            u.path.dest.z = -30000
        end
    end)
end

-- 0x1413E9A20's hunter pass (cur_uniform == 0, HUNT on) counts any AMMO ID
-- already in CLOTHING or inside a carried quiver toward the 25-ammo quota
-- without checking ammo_class against the carried ranged weapon. Purge
-- mismatched ammo (e.g. arrows with a crossbow) so DF fetches matching bolts.
local function purge_mismatched_ammo(u)
    if not u or not u.uniform or u.uniform.cur_uniform ~= 0 then return end
    local want_classes = {}
    local none_sk = df.job_skill.NONE
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if it:getType() == df.item_type.WEAPON then
            local ok_r, sr = pcall(function() return it.subtype.skill_ranged end)
            if ok_r and type(sr) == 'number' and sr >= 0 and sr ~= none_sk then
                local ok_c, ac = pcall(function() return it.subtype.ranged_ammo end)
                if ok_c and type(ac) == 'string' and ac ~= '' then
                    want_classes[ac] = true
                end
            end
        end
    end
    if not next(want_classes) then return end

    local function is_wrong_ammo(it)
        if not it or it:getType() ~= df.item_type.AMMO then return false end
        local ok_c, ac = pcall(function() return it.subtype.ammo_class end)
        return ok_c and type(ac) == 'string' and ac ~= '' and not want_classes[ac]
    end

    local purged = false
    local ux, uy, uz = dfhack.units.getPosition(u)
    local pos = ux and xyz2pos(ux, uy, uz) or nil

    -- Drop mismatched ammo out of carried quivers so 0x1413E9A20 cannot re-add it.
    for _, inv in ipairs(u.inventory) do
        if inv.item:getType() == df.item_type.QUIVER then
            local drop = {}
            for _, ref in ipairs(inv.item.general_refs) do
                if df.general_ref_contains_itemst:is_instance(ref) then
                    local am = df.item.find(ref.item_id)
                    if is_wrong_ammo(am) then drop[#drop + 1] = am end
                end
            end
            for _, am in ipairs(drop) do
                if pos and dfhack.items.moveToGround(am, pos) then
                    purged = true
                end
            end
        end
    end

    local cloth = u.uniform.uniforms.CLOTHING
    for i = #cloth - 1, 0, -1 do
        if is_wrong_ammo(df.item.find(cloth[i])) then
            cloth:erase(i)
            purged = true
        end
    end
    local pick = u.uniform.uniform_pickup
    for i = #pick - 1, 0, -1 do
        if is_wrong_ammo(df.item.find(pick[i])) then
            pick:erase(i)
            purged = true
        end
    end
    if purged then
        u.uniform.pickup_flags.update = true
    end
end

-- Detaches a slave from non-needs fort labor so priority-0x55 jobs don't mask
-- priority-0x4b training activities in 0x140228290.
local function clear_labor_for_training(u)
    clear_stale_meeting(u)
    local j = u.job.current_job
    if not j then return true end
    if BUSY_NEEDS_JOBS[j.job_type] then return false end
    return duty.release_slave_job(u, j, false)
end

local function slave_can_train_now(u, for_autonomous)
    if not is_combat_slave(u) then return false end
    if dfhack.units.isDead(u) or not dfhack.units.isActive(u) then return false end
    if u.hist_figure_id < 0 or not u.status or not u.status.current_soul then return false end
    if u.flags1.caged or u.flags1.chained or u.flags1.on_ground then return false end
    if slavery.is_incapacitated(u) then return false end
    local key = tostring(u.id)
    if slavery.state.snatch_marks[key] or slavery.state.deployed_labors[key] then
        return false
    end
    if (u.opponent and u.opponent.unit_id or -1) >= 0 then return false end
    if u.health and u.health.flags
        and (u.health.flags.should_not_move or u.health.flags.needs_healthcare) then
        return false
    end
    local c2 = u.counters2
    if (c2.exhaustion or 0) >= START_EXHAUSTION_MAX then return false end
    if (c2.hunger_timer or 0) >= 40000 or (c2.thirst_timer or 0) >= 35000
        or (c2.sleepiness_timer or 0) >= 100000 then
        return false
    end
    local handler = duty.effective_combat_handler(u)
    if handler and duty.is_handler_deployed(handler) then return false end
    local j = u.job.current_job
    if j then
        -- Autonomous training waits until the slave is idle so fort labor isn't dropped.
        if for_autonomous then return false end
        if BUSY_NEEDS_JOBS[j.job_type] then return false end
    end
    return true
end

-- Matches 0x14008B9E0: weapon.subtype.ranged_ammo compared against
-- ammo.subtype.ammo_class for AMMO stored inside a carried QUIVER.
local function has_ranged_gear_and_ammo(u)
    local wep_class = nil
    local none_sk = df.job_skill.NONE
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if it:getType() == df.item_type.WEAPON then
            local ok_r, sr = pcall(function() return it.subtype.skill_ranged end)
            if ok_r and type(sr) == 'number' and sr >= 0 and sr ~= none_sk then
                local ok_c, ac = pcall(function() return it.subtype.ranged_ammo end)
                if ok_c and type(ac) == 'string' and ac ~= '' then
                    wep_class = ac
                    break
                end
            end
        end
    end
    if not wep_class then return false end
    for _, inv in ipairs(u.inventory) do
        if inv.item:getType() == df.item_type.QUIVER then
            for _, ref in ipairs(inv.item.general_refs) do
                if df.general_ref_contains_itemst:is_instance(ref) then
                    local am = df.item.find(ref.item_id)
                    if am and am:getType() == df.item_type.AMMO then
                        local ok_c, ac = pcall(function() return am.subtype.ammo_class end)
                        if ok_c and ac == wep_class then return true end
                    end
                end
            end
        end
    end
    return false
end

local function zone_is_active(b)
    if not b or not df.building_civzonest:is_instance(b) then return false end
    if b:getBuildStage() < b:getMaxBuildStage() then return false end
    local active = true
    pcall(function()
        if b.zone_flags and b.zone_flags.active ~= nil then
            active = b.zone_flags.active == true
        end
    end)
    return active
end

local function tile_in_zone(b, x, y)
    if x < b.x1 or x > b.x2 or y < b.y1 or y > b.y2 then return false end
    local ok, inside = pcall(function()
        local r = b.room
        if not r or not r.extents then return true end
        local rx, ry = x - r.x, y - r.y
        if rx < 0 or ry < 0 or rx >= r.width or ry >= r.height then return false end
        return r.extents[ry * r.width + rx] > 0
    end)
    return (not ok) or inside
end

local function find_nearest_zone(u, zone_type)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil end
    local upos = xyz2pos(ux, uy, uz)
    local best, best_d = nil, nil
    for _, b in ipairs(df.global.world.buildings.all) do
        if zone_is_active(b) and b.type == zone_type then
            local bpos = xyz2pos(b.centerx, b.centery, b.z)
            if dfhack.maps.canWalkBetween(upos, bpos) then
                local d = (b.centerx - ux)^2 + (b.centery - uy)^2 + ((b.z - uz) * 3)^2
                if not best_d or d < best_d then
                    best, best_d = b, d
                end
            end
        end
    end
    return best
end

-- Finds an open firing tile (fx, fy) in an ArcheryRange zone, matching
-- DF's lane scan in combat_trainingst (0x14009FCA0).
local function find_archery_fire_tile(u, range_zone)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil, nil end
    local upos = xyz2pos(ux, uy, uz)
    local ok_d, dx, dy = pcall(function()
        return range_zone.zone_settings.archery.dir_x, range_zone.zone_settings.archery.dir_y
    end)
    if not ok_d or not dx or not dy or (dx == 0 and dy == 0) then return nil, nil end

    -- Lanes already occupied by another active ranged_practicest in this zone.
    local busy_x, busy_y = {}, {}
    for _, act in ipairs(df.global.world.activities.all) do
        for _, ev in ipairs(act.events) do
            if df.activity_event_ranged_practicest:is_instance(ev)
                and not ev.flags.dismissed and ev.building_id == range_zone.id then
                if dx ~= 0 then busy_y[ev.fire_from.y] = true end
                if dy ~= 0 then busy_x[ev.fire_from.x] = true end
            end
        end
    end

    local function walk_lane(start_x, start_y)
        if dx ~= 0 and busy_y[start_y] then return nil, nil end
        if dy ~= 0 and busy_x[start_x] then return nil, nil end
        local fx, fy = nil, nil
        local tx, ty = start_x - dx, start_y - dy
        local steps = 0
        while steps < 40 and tile_in_zone(range_zone, tx, ty) do
            if dfhack.maps.canWalkBetween(upos, xyz2pos(tx, ty, range_zone.z)) then
                fx, fy = tx, ty
            end
            tx = tx - dx
            ty = ty - dy
            steps = steps + 1
        end
        return fx, fy
    end

    -- Prefer lanes lined up with an ArcheryTarget building inside the zone.
    local has_targets = false
    for _, cb in ipairs(range_zone.contained_buildings) do
        if cb:getType() == df.building_type.ArcheryTarget
            and cb:getBuildStage() >= cb:getMaxBuildStage() then
            has_targets = true
            local fx, fy = walk_lane(cb.centerx, cb.centery)
            if fx then return fx, fy end
        end
    end
    if has_targets then return nil, nil end

    -- Fallback when no target is built yet: walk from the target-side edge.
    if dx ~= 0 then
        local edge_x = (dx > 0) and range_zone.x2 or range_zone.x1
        for y = range_zone.y1, range_zone.y2 do
            local fx, fy = walk_lane(edge_x, y)
            if fx then return fx, fy end
        end
    else
        local edge_y = (dy > 0) and range_zone.y2 or range_zone.y1
        for x = range_zone.x1, range_zone.x2 do
            local fx, fy = walk_lane(x, edge_y)
            if fx then return fx, fy end
        end
    end
    return nil, nil
end

local function get_participants(ev)
    local ok, p = pcall(function() return ev.participants end)
    return ok and p or nil
end

local function has_participant_unit(ev, uid)
    local part = get_participants(ev)
    if not part then return false end
    for _, id in ipairs(part.units) do
        if id == uid then return true end
    end
    return false
end

local function insert_sorted_pair(hfs, uids, hfid, uid)
    for i = 0, #hfs - 1 do
        if hfs[i] == hfid then return end
    end
    local idx = #hfs
    for i = 0, #hfs - 1 do
        if hfs[i] > hfid then idx = i; break end
    end
    hfs:insert(idx, hfid)
    uids:insert(idx, uid)
end

local function erase_pair_by_uid(hfs, uids, uid)
    for i = #uids - 1, 0, -1 do
        if uids[i] == uid then
            uids:erase(i)
            if i < #hfs then hfs:erase(i) end
        end
    end
end

local function insert_participant(ev, u)
    local part = get_participants(ev)
    if not part or u.hist_figure_id < 0 then return false end
    insert_sorted_pair(part.histfigs, part.units, u.hist_figure_id, u.id)
    if part.free_histfigs and part.free_units then
        insert_sorted_pair(part.free_histfigs, part.free_units, u.hist_figure_id, u.id)
    end
    return true
end

local function remove_participant(ev, uid)
    local part = get_participants(ev)
    if not part then return end
    erase_pair_by_uid(part.histfigs, part.units, uid)
    if part.free_histfigs and part.free_units then
        erase_pair_by_uid(part.free_histfigs, part.free_units, uid)
    end
    -- If mid-sparring match, expire the match group so DF cleanly returns the partner.
    if df.activity_event_sparringst:is_instance(ev) then
        for _, grp in ipairs(ev.groups) do
            for _, gid in ipairs(grp.units) do
                if gid == uid then
                    grp.countdown = 0
                    break
                end
            end
        end
    end
end

local function add_id_to_vec(vec, id)
    for _, existing in ipairs(vec) do
        if existing == id then return end
    end
    vec:insert('#', id)
end

local function remove_id_from_vec(vec, id)
    for i = #vec - 1, 0, -1 do
        if vec[i] == id then vec:erase(i) end
    end
end

local function find_event(act_id, ev_id)
    local act = df.activity_entry.find(act_id)
    if not act then return nil, nil end
    for _, ev in ipairs(act.events) do
        if ev.event_id == ev_id then return act, ev end
    end
    return act, nil
end

-- ==========================================
-- UNIFORM LOCK / UNLOCK (header: 0x140A23C90 & 0x1413E9A20)
-- ==========================================
-- Mirrors CLOTHING + carried inventory (+ quiver ammo for slot 3) into the
-- event's requested uniform slot, sorted ascending (0x14008B9E0 and
-- 0x1413E9A20 binary-search uniforms[cur_uniform] via 0x1400BC210), and sets
-- cur_uniform before DF ticks, bypassing 0x1413E9A20's wipe-and-drop.
local function lock_training_uniform(u, slot_idx)
    local unif = u and u.uniform
    local slot_name = SLOT_BY_IDX[slot_idx]
    if not unif or not slot_name then return end
    local dst = unif.uniforms[slot_name]
    local have, ids = {}, {}
    local function add(id)
        if id and id >= 0 and not have[id] then
            have[id] = true
            ids[#ids + 1] = id
        end
    end
    for _, id in ipairs(unif.uniforms.CLOTHING) do add(id) end
    for _, inv in ipairs(u.inventory) do
        if inv.mode ~= df.inv_item_role_type.Hauled then
            add(inv.item.id)
            if slot_idx == 3 and inv.item:getType() == df.item_type.QUIVER then
                for _, ref in ipairs(inv.item.general_refs) do
                    if df.general_ref_contains_itemst:is_instance(ref) then
                        add(ref.item_id)
                    end
                end
            end
        end
    end
    table.sort(ids)
    dst:resize(0)
    for _, id in ipairs(ids) do dst:insert('#', id) end
    unif.cur_uniform = slot_idx
    unif.pickup_flags.update = false
    u.flags3.verify_personal_training = false
end

-- Returns cur_uniform to 0 (CLOTHING) without tripping 0x1413E9A20's weapon
-- strip, and restores any carried gear back into CLOTHING (kept sorted).
local function unlock_training_uniform(u)
    local unif = u and u.uniform
    if not unif then return end
    unif.cur_uniform = 0
    unif.pickup_flags.update = false
    unif.uniform_drop:resize(0)
    local cloth = unif.uniforms.CLOTHING
    local have, ids = {}, {}
    local function add(id)
        if id and id >= 0 and not have[id] then
            have[id] = true
            ids[#ids + 1] = id
        end
    end
    for _, id in ipairs(cloth) do add(id) end
    for _, inv in ipairs(u.inventory) do
        if inv.mode ~= df.inv_item_role_type.Hauled then
            add(inv.item.id)
        end
    end
    table.sort(ids)
    cloth:resize(0)
    for _, id in ipairs(ids) do cloth:insert('#', id) end
end

-- ==========================================
-- PAUSING CIVILIAN LABORS DURING TRAINING
-- ==========================================
-- Keeps DF's fort job assigner from stealing training slaves onto hauling or
-- farming jobs (header: 2026-12-08 FertilizeField / StoreItemInBag). HUNT is
-- left enabled so 0x1413E9A20 never strips a hunter's crossbow/quiver/bolts.
local function pause_training_labors(u)
    if not u then return end
    local key = tostring(u.id)
    local hunt_labor = df.unit_labor.HUNT
    local boosted = slavery.state.boosted_haul and slavery.state.boosted_haul[key]
    if boosted then slavery.state.boosted_haul[key] = nil end
    if not slavery.state.training_labors[key] then
        local saved = {}
        for i = 0, #u.status.labors - 1 do
            if i ~= hunt_labor and u.status.labors[i] then
                if not (boosted and i == snatching.HAUL_ANIMAL) then
                    saved[#saved + 1] = i
                end
                u.status.labors[i] = false
            end
        end
        slavery.state.training_labors[key] = saved
    else
        for i = 0, #u.status.labors - 1 do
            if i ~= hunt_labor and u.status.labors[i] then
                u.status.labors[i] = false
            end
        end
    end
end

local function restore_training_labors(u, key)
    local saved = slavery.state.training_labors[key]
    if not saved then return false end
    if u and not dfhack.units.isDead(u) then
        local block_haul = snatching.HAUL_ANIMAL
            and (next(slavery.state.snatch_marks) ~= nil)
            and snatching.is_excluded_snatcher(u)
        for _, idx in ipairs(saved) do
            if idx ~= df.unit_labor.ANIMALTRAIN and idx < #u.status.labors then
                if block_haul and idx == snatching.HAUL_ANIMAL then
                    slavery.state.suppressed_haul[key] = true
                else
                    u.status.labors[idx] = true
                end
            end
        end
    end
    slavery.state.training_labors[key] = nil
    return true
end

function restore_all_training_labors()
    if not slavery.state.training_labors then return false end
    local changed = false
    for key in pairs(slavery.state.training_labors) do
        local u = df.unit.find(tonumber(key))
        if restore_training_labors(u, key) then changed = true end
    end
    return changed
end

-- ==========================================
-- LEAVING & RETIRING TRAINING SESSIONS
-- ==========================================
local function set_next_auto_cd(uid)
    auto_cd[uid] = slavery.now_ticks() + math.random(AUTO_CD_MIN, AUTO_CD_MAX)
end

-- Cleanly removes u from any active training session (called by watch, poll,
-- duty.lua on combat deployment, breaking.free, breaking.on_slave_reverted,
-- and snatching.set_snatch).
function leave_training(u)
    if not u then return false end
    local key = tostring(u.id)
    local rec = slavery.state.training[key]
    if not rec then
        return restore_training_labors(u, key)
    end

    local act, ev = find_event(rec.act_id, rec.ev_id)
    if rec.own then
        remove_id_from_vec(u.individual_drills, rec.act_id)
        if ev then
            remove_participant(ev, u.id)
            -- Dismiss solo sessions, or slave sparring once fewer than 2 remain.
            local part = get_participants(ev)
            if rec.kind ~= 'slave_spar' or not part or #part.units < 2 then
                ev.flags.dismissed = true
            end
        end
        unlock_training_uniform(u)
    else
        remove_id_from_vec(u.social_activities, rec.act_id)
        if ev then remove_participant(ev, u.id) end
    end

    slavery.state.training[key] = nil
    restore_training_labors(u, key)
    rejoin_cd[u.id] = slavery.now_ticks() + REJOIN_CD_TICKS
    set_next_auto_cd(u.id)
    return true
end

-- Forward declaration: defined with squad-event helpers below.
local demo_organizer_active

-- ==========================================
-- 1-TICK WATCH: CLEAN RETIREMENT BEFORE COUNTDOWN 0 OR DISMISSAL
-- ==========================================
-- Runs ONLY while slavery.state.training is non-empty (0 cost when idle).
local function tick_watch()
    if not slavery.goblin_fort or not dfhack.isMapLoaded() then return false end
    local now = slavery.now_ticks()
    local any, changed = false, false

    for key, rec in pairs(slavery.state.training) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        local retire = false

        local opp_id = (u and u.opponent and u.opponent.unit_id) or -1
        if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u)
            or not is_combat_slave(u)
            or u.flags1.caged or u.flags1.chained or slavery.is_incapacitated(u)
            or slavery.state.snatch_marks[key]
            or (opp_id >= 0 and not is_sparring_with(u, opp_id)) then
            retire = true
        else
            local handler = duty.effective_combat_handler(u)
            if handler and duty.is_handler_deployed(handler) then
                retire = true
            end
        end

        if not retire then
            local act, ev = find_event(rec.act_id, rec.ev_id)
            if not act or not ev or ev.flags.dismissed or not has_participant_unit(ev, uid) then
                retire = true
            elseif rec.own then
                -- Keep verify_personal_training clear so 0x1400898A0 never aborts.
                u.flags3.verify_personal_training = false
                -- Re-assert uniform lock if DF tried to nudge pickup_flags.
                if rec.slot and u.uniform then
                    if u.uniform.cur_uniform ~= rec.slot then
                        lock_training_uniform(u, rec.slot)
                    elseif u.uniform.pickup_flags.update then
                        u.uniform.pickup_flags.update = false
                    end
                end
                local exh = (u.counters2 and u.counters2.exhaustion) or 0
                local age = now - (rec.started or now)
                if rec.kind == 'drill' then
                    if ev.countdown <= RETIRE_MARGIN or exh >= DRILL_EXHAUSTION_CAP
                        or age >= MAX_SESSION_TICKS then
                        retire = true
                    end
                elseif rec.kind == 'slave_spar' then
                    local part = get_participants(ev)
                    if ev.countdown <= RETIRE_MARGIN or exh >= SPAR_EXHAUSTION_CAP
                        or age >= MAX_SESSION_TICKS
                        or not part or #part.units < 2 then
                        retire = true
                    end
                elseif rec.kind == 'archery' then
                    -- 0x1400784A0 decrements countdown by 1/tick during the walk
                    -- and while shooting (0x14008BFE0 only bumps it to 100 once it
                    -- dips below 100 on firing, and can zero it transiently on tick
                    -- 1 while drawing a strapped weapon). Retire before 0 after a
                    -- short startup grace so cur_uniform always unlocks cleanly.
                    if (ev.countdown <= RETIRE_MARGIN and age > 10)
                        or age >= MAX_SESSION_TICKS or not has_ranged_gear_and_ammo(u) then
                        retire = true
                    end
                end
            else
                -- Enrolled in a goblin squad's demonstration or sparring event
                -- via u.social_activities.
                if rec.kind == 'squad_spar' then
                    local exh = (u.counters2 and u.counters2.exhaustion) or 0
                    if ev.countdown <= RETIRE_MARGIN or exh >= SPAR_EXHAUSTION_CAP then
                        retire = true
                    end
                elseif rec.kind == 'squad_demo' then
                    -- 0x140082A50 kicks students out whenever the organizer leaves
                    -- the demo without setting ev.flags.dismissed; step out cleanly.
                    if ev.train_rounds <= 0 or not demo_organizer_active(ev) then
                        retire = true
                    end
                end
            end
        end

        if retire then
            if u then
                leave_training(u)
            else
                slavery.state.training[key] = nil
                slavery.state.training_labors[key] = nil
            end
            changed = true
        else
            any = true
        end
    end

    if changed then slavery.save() end
    return any
end

function stop_watch()
    if watching then
        repeatUtil.cancel(TRAIN_WATCH_KEY)
        watching = false
    end
end

function start_watch()
    if watching or not slavery.goblin_fort then return end
    if next(slavery.state.training) == nil then return end
    watching = true
    repeatUtil.scheduleEvery(TRAIN_WATCH_KEY, 1, 'ticks', function()
        local ok, err = xpcall(function()
            if not tick_watch() then stop_watch() end
        end, debug.traceback)
        if not ok then
            slavery.log_error('training_watch', err)
            stop_watch()
        end
    end)
end

-- ==========================================
-- LAUNCHERS FOR EACH TRAINING MODE
-- ==========================================
-- Uses activity_entry_type.TrainingSession (0) rather than IndividualSkillDrill (1):
-- 0x1400898A0 (solo drill [12]) and 0x14008BC90 (archery [12]) only run their
-- squad-membership abort when act.type == 1 (IndividualSkillDrill).
local function make_activity()
    local act = df.activity_entry:new()
    act.id = df.global.activity_next_id
    df.global.activity_next_id = df.global.activity_next_id + 1
    act.type = df.activity_entry_type.TrainingSession
    return act
end

local function start_join_squad_event(u, act, ev, kind)
    if not clear_labor_for_training(u) then return false end
    if not insert_participant(ev, u) then return false end
    pause_training_labors(u)
    add_id_to_vec(u.social_activities, act.id)
    slavery.state.training[tostring(u.id)] = {
        kind = kind,
        act_id = act.id,
        ev_id = ev.event_id,
        own = false,
        started = slavery.now_ticks(),
    }
    start_watch()
    return true
end

local function start_solo_drill(u, barracks)
    if not barracks or not clear_labor_for_training(u) then return false end
    local act = make_activity()
    local ev = df.activity_event_individual_skill_drillst:new()
    ev.event_id = 0
    ev.activity_id = act.id
    ev.parent_event_id = -1
    ev.building_id = barracks.id
    ev.countdown = DRILL_COUNTDOWN
    insert_participant(ev, u)
    act.events:insert('#', ev)
    act.next_event_id = 1
    df.global.world.activities.all:insert('#', act)

    pause_training_labors(u)
    lock_training_uniform(u, 1) -- REGULAR (0x140068B30 returns 1)
    add_id_to_vec(u.individual_drills, act.id)
    slavery.state.training[tostring(u.id)] = {
        kind = 'drill',
        act_id = act.id,
        ev_id = 0,
        own = true,
        slot = 1,
        started = slavery.now_ticks(),
    }
    start_watch()
    return true
end

local function start_slave_sparring(u1, u2, barracks)
    if not barracks then return false end
    if not clear_labor_for_training(u1) then return false end
    if not clear_labor_for_training(u2) then return false end
    local act = make_activity()
    local ev = df.activity_event_sparringst:new()
    ev.event_id = 0
    ev.activity_id = act.id
    ev.parent_event_id = -1
    ev.building_id = barracks.id
    ev.countdown = SPAR_COUNTDOWN
    insert_participant(ev, u1)
    insert_participant(ev, u2)
    act.events:insert('#', ev)
    act.next_event_id = 1
    df.global.world.activities.all:insert('#', act)

    local now = slavery.now_ticks()
    for _, su in ipairs({ u1, u2 }) do
        pause_training_labors(su)
        lock_training_uniform(su, 2) -- TRAINING (0x140068B70 returns 2)
        add_id_to_vec(su.individual_drills, act.id)
        slavery.state.training[tostring(su.id)] = {
            kind = 'slave_spar',
            act_id = act.id,
            ev_id = 0,
            own = true,
            slot = 2,
            started = now,
        }
    end
    start_watch()
    return true
end

local function start_archery_practice(u, range_zone)
    if not range_zone or not has_ranged_gear_and_ammo(u) then return false end
    local fx, fy = find_archery_fire_tile(u, range_zone)
    if not fx or not clear_labor_for_training(u) then return false end
    local act = make_activity()
    local ev = df.activity_event_ranged_practicest:new()
    ev.event_id = 0
    ev.activity_id = act.id
    ev.parent_event_id = -1
    ev.building_id = range_zone.id
    ev.fire_from.x = fx
    ev.fire_from.y = fy
    ev.countdown = ARCHERY_COUNTDOWN
    insert_participant(ev, u)
    act.events:insert('#', ev)
    act.next_event_id = 1
    df.global.world.activities.all:insert('#', act)

    pause_training_labors(u)
    lock_training_uniform(u, 3) -- TRAINING_RANGED (0x140068B50 returns 3)
    add_id_to_vec(u.individual_drills, act.id)
    slavery.state.training[tostring(u.id)] = {
        kind = 'archery',
        act_id = act.id,
        ev_id = 0,
        own = true,
        slot = 3,
        started = slavery.now_ticks(),
    }
    start_watch()
    return true
end

-- ==========================================
-- FINDING HANDLER & SQUAD TRAINING EVENTS
-- ==========================================
-- Reads a squad goblin's active training event from squad.positions[pos]
-- (same lookup as 0x1413E55F0: levels 2 -> 1 -> 0).
local function handler_training_event(fol)
    if not fol or dfhack.units.isDead(fol) then return nil, nil end
    local sq_id = fol.military and fol.military.squad_id or -1
    local pos_idx = fol.military and fol.military.squad_position or -1
    if sq_id < 0 or pos_idx < 0 then return nil, nil end
    local sq = df.squad.find(sq_id)
    if not sq or pos_idx >= #sq.positions then return nil, nil end
    local sp = sq.positions[pos_idx]
    local ok, act, ev = pcall(function()
        for lvl = 2, 0, -1 do
            local aid = sp.activities[lvl]
            local eid = sp.events[lvl]
            if aid and aid >= 0 then
                local a, e = find_event(aid, eid)
                if a and e and not e.flags.dismissed then
                    return a, e
                end
            end
        end
        return nil, nil
    end)
    if ok then return act, ev end
    return nil, nil
end

-- Mirrors 0x140082A50's student check: a skill_demonstrationst stays valid
-- only while its organizer (ev.unit_id) is still running that exact event.
demo_organizer_active = function(ev)
    if not ev or ev.flags.dismissed or ev.train_rounds <= 0 then return false end
    local org = df.unit.find(ev.unit_id)
    if not org or dfhack.units.isDead(org) then return false end
    local oa, oe = handler_training_event(org)
    return oa ~= nil and oe ~= nil
        and oa.id == ev.activity_id and oe.event_id == ev.event_id
end

-- Finds an active, reachable goblin squad skill_demonstrationst or sparringst.
local function find_live_squad_event(u, want_kind)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil, nil end
    local upos = xyz2pos(ux, uy, uz)
    for _, act in ipairs(df.global.world.activities.all) do
        if act.type == df.activity_entry_type.TrainingSession and #act.events > 1 then
            for _, ev in ipairs(act.events) do
                local match = false
                if want_kind == 'demo'
                    and df.activity_event_skill_demonstrationst:is_instance(ev)
                    and demo_organizer_active(ev) then
                    match = true
                elseif want_kind == 'spar'
                    and df.activity_event_sparringst:is_instance(ev)
                    and not ev.flags.dismissed and ev.countdown > 120 then
                    match = true
                end
                if match then
                    local b = df.building.find(ev.building_id)
                    if b and dfhack.maps.canWalkBetween(upos, xyz2pos(b.centerx, b.centery, b.z)) then
                        return act, ev
                    end
                end
            end
        end
    end
    return nil, nil
end

-- ==========================================
-- POLL: CALLED BY slavery.lua EVERY POLL_TICKS
-- ==========================================
function poll()
    if not slavery.goblin_fort or not dfhack.isMapLoaded() then return false end
    local now = slavery.now_ticks()
    local changed = false

    -- 1. Ensure the 1-tick watch runs if any training session survived a load.
    if next(slavery.state.training) ~= nil and not watching then
        start_watch()
    end

    -- 2. Gather eligible combat slaves and CAN_LEARN combat work beasts.
    local handler_waiting = {}   -- { u=, barracks= }
    local auto_melee_pool = {}   -- { u=, barracks= }
    local trainees, seen_trainee = {}, {}
    for key in pairs(slavery.state.slaves) do
        local u = df.unit.find(tonumber(key))
        if u then
            trainees[#trainees + 1] = u
            seen_trainee[u.id] = true
        end
    end
    for _, u in ipairs(df.global.world.units.active) do
        if not seen_trainee[u.id] and slavery.is_work_beast(u) then
            trainees[#trainees + 1] = u
            seen_trainee[u.id] = true
        end
    end
    -- Restore orphaned training_labors for any unit no longer in training.
    for key in pairs(slavery.state.training_labors) do
        if not slavery.state.training[key] then
            local u = df.unit.find(tonumber(key))
            if restore_training_labors(u, key) then changed = true end
        end
    end

    for _, u in ipairs(trainees) do
        local key = tostring(u.id)
        if not dfhack.units.isDead(u) then
            clear_stale_meeting(u)
            if is_combat_slave(u) then
                purge_mismatched_ammo(u)
                -- Embarked/born work beasts start at hf = -1; promote once
                -- war/hunting trained so DF's barracks participant arrays accept them.
                if slavery.is_work_beast(u) and u.hist_figure_id < 0 then
                    links.promote_to_histfig(u)
                end
            end
        end
        if is_combat_slave(u) and not slavery.state.training[key]
            and now >= (rejoin_cd[u.id] or 0) then
            local handler = duty.effective_combat_handler(u)
            local h_act, h_ev = handler_training_event(handler)

            if h_act and h_ev then
                -- ---- HANDLER-LED TRAINING ----
                if slave_can_train_now(u, false) then
                    local b = df.building.find(h_ev.building_id)
                    local ux, uy, uz = dfhack.units.getPosition(u)
                    local reachable = ux and b
                        and dfhack.maps.canWalkBetween(
                            xyz2pos(ux, uy, uz), xyz2pos(b.centerx, b.centery, b.z))
                    if reachable then
                        -- Gear determines ranged vs melee (covers both Hunting
                        -- Slaves and ranged War Slaves carrying bow/quiver/ammo).
                        local is_ranged = has_ranged_gear_and_ammo(u)
                        if df.activity_event_skill_demonstrationst:is_instance(h_ev)
                            and demo_organizer_active(h_ev) then
                            if start_join_squad_event(u, h_act, h_ev, 'squad_demo') then
                                changed = true
                            end
                        elseif df.activity_event_sparringst:is_instance(h_ev)
                            and h_ev.countdown > 120 then
                            if is_ranged then
                                local rng = find_nearest_zone(u, df.civzone_type.ArcheryRange)
                                if rng and start_archery_practice(u, rng) then
                                    changed = true
                                end
                            elseif start_join_squad_event(u, h_act, h_ev, 'squad_spar') then
                                changed = true
                            end
                        elseif df.activity_event_ranged_practicest:is_instance(h_ev) then
                            if is_ranged and start_archery_practice(u, b) then
                                changed = true
                            else
                                local brk = find_nearest_zone(u, df.civzone_type.Barracks)
                                if brk then
                                    handler_waiting[#handler_waiting + 1] = { u = u, barracks = brk }
                                end
                            end
                        else
                            -- Handler is in combat_trainingst or individual_skill_drillst.
                            if is_ranged then
                                local rng = find_nearest_zone(u, df.civzone_type.ArcheryRange)
                                if rng and start_archery_practice(u, rng) then
                                    changed = true
                                end
                            end
                            if not slavery.state.training[key]
                                and zone_is_active(b) and b.type == df.civzone_type.Barracks then
                                handler_waiting[#handler_waiting + 1] = { u = u, barracks = b }
                            end
                        end
                    end
                end
            elseif now >= (auto_cd[u.id] or 0) and slave_can_train_now(u, true) then
                -- ---- AUTONOMOUS PART-TIME TRAINING ----
                local is_ranged = has_ranged_gear_and_ammo(u)

                -- Priority 1: join any live goblin skill demonstration.
                local d_act, d_ev = find_live_squad_event(u, 'demo')
                if d_act and d_ev and start_join_squad_event(u, d_act, d_ev, 'squad_demo') then
                    changed = true
                elseif not is_ranged then
                    -- Priority 2: join a live goblin sparring session.
                    local s_act, s_ev = find_live_squad_event(u, 'spar')
                    if s_act and s_ev and start_join_squad_event(u, s_act, s_ev, 'squad_spar') then
                        changed = true
                    else
                        local brk = find_nearest_zone(u, df.civzone_type.Barracks)
                        if brk then
                            auto_melee_pool[#auto_melee_pool + 1] = { u = u, barracks = brk }
                        else
                            set_next_auto_cd(u.id)
                        end
                    end
                else
                    -- Ranged combat slave: archery practice if a range exists, else solo drill.
                    local rng = find_nearest_zone(u, df.civzone_type.ArcheryRange)
                    if rng and start_archery_practice(u, rng) then
                        changed = true
                    else
                        local brk = find_nearest_zone(u, df.civzone_type.Barracks)
                        if brk and start_solo_drill(u, brk) then
                            changed = true
                        else
                            set_next_auto_cd(u.id)
                        end
                    end
                end
            end
        end
    end

    -- 3. Pair waiting combat slaves at the same barracks for slave-vs-slave
    --    sparring; anyone left unpaired runs a solo drill.
    local function dispatch_barracks_pool(pool)
        local by_barracks = {}
        for _, entry in ipairs(pool) do
            local bid = entry.barracks.id
            by_barracks[bid] = by_barracks[bid] or { barracks = entry.barracks, units = {} }
            by_barracks[bid].units[#by_barracks[bid].units + 1] = entry.u
        end
        for _, bucket in pairs(by_barracks) do
            local list = bucket.units
            local i = 1
            while i <= #list do
                if i + 1 <= #list then
                    if start_slave_sparring(list[i], list[i + 1], bucket.barracks) then
                        changed = true
                    end
                    i = i + 2
                else
                    if start_solo_drill(list[i], bucket.barracks) then
                        changed = true
                    end
                    i = i + 1
                end
            end
        end
    end

    if #handler_waiting > 0 then dispatch_barracks_pool(handler_waiting) end
    if #auto_melee_pool > 0 then dispatch_barracks_pool(auto_melee_pool) end

    return changed
end

function status_count()
    local n = 0
    for _ in pairs(slavery.state.training) do n = n + 1 end
    return n
end