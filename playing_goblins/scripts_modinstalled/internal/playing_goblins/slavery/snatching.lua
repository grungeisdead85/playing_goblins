--@ module = true
-- internal/playing_goblins/slavery/snatching.lua
-- ==========================================
-- SLAVERY: SNATCHING AND AUTO-CAPTURE
-- ==========================================
-- Snatch marks, hauling a prisoner to a dungeon cage, the alarm when an
-- outsider is grabbed, the HAUL_ANIMALS pause, kill orders, and the 1-tick
-- combat watch that snatches downed hostiles. The grab and escape rolls are
-- in contest.lua; poll() section 2 (slavery.lua) runs them while a snatch or
-- haul is under way. Part of slavery.lua (overview and file list there).
--
-- SNATCHING AND BEAST CAPTURE (measured 2026-12-01/12-02):
--   Requires a Dungeon zone and a reachable empty built cage inside the
--   dungeon (temporarily detached from Dungeon relations during the haul so
--   DF's CageLargeCreature job can run). Enslaving still requires a Slave Master.
--   Manual snatching works on any living creature, the fort's own tame
--   animals and work beasts included (2026-12-19: DF only cages a tame animal
--   from a pen or another cage). Auto combat-capture is split into two Standing Orders
--   switches: capture_downed (sapients, default ON) and
--   capture_downed_beasts (non-sapients >= size_cur 3000 / dog-sized,
--   default OFF; predators/bosses/large beasts >= 15000 require true
--   incapacitation: unconscious >= 250, paralysis >= 75, or webbed; the
--   thresholds tested in play, slavery.is_downed).
--   SNATCHERS WORK DETAIL (read from Dwarf Fortress.exe 53.17, 2026-12-08):
--     DF's animal-hauling labor enum is HAUL_ANIMALS (plural; singular
--     HAUL_ANIMAL is nil). Snatch eligibility is controlled by a vanilla
--     Labor -> Work Details entry ("Snatchers", Hunter icon, no_modify=true,
--     all allowed_labors=false) stored in plotinfo.labor_info.work_details.
--     - FUN_140442370 (labor sync) is event-driven (UI/load/arrival, never
--       polled) and skips all-false allowed_labors without touching labors
--       or uniform pickup; FUN_1404381c0 skips tool mutual-exclusion and
--       natively flips Everybody <-> OnlySelected on first/last assignment.
--     - Identified by unused bit 30 of work_detail.flags (preserved by
--       0x1404381c0's & 0xfffffff3 mask) with state.snatch_wd_name fallback,
--       so player renaming/reordering never breaks it and accidental deletion
--       is healed on the next poll.
--     - While snatch_marks is empty, HAUL_ANIMALS stays untouched (normal
--       livestock hauling and Move to dungeon/cage). While a snatch is active,
--       sync_snatch_haul_suppression() temporarily pauses HAUL_ANIMALS on
--       excluded workers (state.suppressed_haul) and enables it on eligible
--       snatchers who have it off (state.boosted_haul), restoring both once
--       snatches clear.
--
-- OUR OWN CIV'S VISITORS (2026-12-05):
--   A snatch is quiet ('own_snatch') only for a fort member
--   (slavery.is_fort_member). Our own civ's merchants, guards and emissaries
--   are outsiders like any other: the grab contest, the alarm (which rouses
--   their party, never the fort), their merchant and visitor flags cleared
--   at the grab so DF's caging step does not drive them mad, and capture
--   when downed. Before this they went in 'own_snatch' and went mad in the
--   cage (pg-cagewatch, 2026-12-04: U7593 Raving, U7595 Berserk).
--
-- BABIES (2026-12-05):
--   A baby's mother fights the snatcher for it (contest.mother_contest),
--   settled every tick by the BABY WATCH below, since DF hands a grabbed
--   baby back and forth between snatcher and mother each tick. Once ours,
--   the baby is held (slavery.lua BABY HOLD) so its mother cannot fetch it
--   from the cage. A mother we cage drops her baby at the grab and cannot
--   fetch it from her cage, so the baby is taken to a dungeon cage of its
--   own (take_loose_babies).
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery = reqscript('internal/playing_goblins/slavery')
local cages    = reqscript('internal/playing_goblins/slavery/cages')
local contest  = reqscript('internal/playing_goblins/slavery/contest')
local training = reqscript('internal/playing_goblins/slavery/training')
local repeatUtil = require('repeat-util')

-- repeat-util key of the 1-tick combat watch (bottom of this file).
local COMBAT_REPEAT_KEY = 'playing_goblins_slavery_combat'

-- Awake same-civ witness radius for quiet snatches on incapacitated targets.
local WITNESS_RADIUS = 10

function provoke_hostile(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    cages.unlink_dragger(u, false)
    local fleeing_merchant = u.flags1.merchant
    u.following = nil
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false
    u.flags1.marauder = true
    if fleeing_merchant then
        u.flags1.forest = true
        u.flags1.active_invader = false
        u.flags1.invades = false
    else
        u.flags1.forest = false
        u.flags1.active_invader = true
        u.flags1.invades = true
    end
    cages.flush_rel_map(u)
end

local function same_civ_nearby(u, civ_id, radius, z_band)
    local out = {}
    if not civ_id or civ_id < 0 then return out end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return out end
    local upos = xyz2pos(ux, uy, uz)
    for _, other in ipairs(df.global.world.units.active) do
        -- A fort member is never a witness: our civ's visitors share our civ id.
        if other.id ~= u.id and other.civ_id == civ_id
            and slavery.is_living_sapient(other) and not slavery.is_slave(other)
            and not slavery.is_fort_member(other)
            and not other.flags1.caged and not other.flags1.chained
            and not slavery.is_vulnerable(other) then
            local ox, oy, oz = dfhack.units.getPosition(other)
            if ox and math.abs(oz - uz) <= z_band
                and math.max(math.abs(ox - ux), math.abs(oy - uy)) <= radius
                and dfhack.maps.canWalkBetween(upos, xyz2pos(ox, oy, oz)) then
                out[#out + 1] = other
            end
        end
    end
    return out
end

-- True once the CageLargeCreature snatcher physically reaches the target (or bags them).
function snatch_contact(u, rec)
    if u.flags1.caged then return true end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return false end
    local cage = (rec.cage_id and rec.cage_id >= 0) and df.building.find(rec.cage_id)
        or cages.assigned_cage_of(u.id)
    local our_civ = df.global.plotinfo.civ_id
    for _, w in ipairs(df.global.world.units.active) do
        if w.id ~= u.id and w.civ_id == our_civ and not dfhack.units.isDead(w) then
            local j = w.job.current_job
            if j and j.job_type == df.job_type.CageLargeCreature then
                local holder = nil
                pcall(function() holder = dfhack.job.getHolder(j) end)
                local same_cage = (not cage)
                    or (holder and holder.id == cage.id)
                    or (j.pos.x == cage.centerx and j.pos.y == cage.centery and j.pos.z == cage.z)
                if same_cage then
                    if u.following == w then return true end
                    local wx, wy, wz = dfhack.units.getPosition(w)
                    if wx and wz == uz
                        and math.max(math.abs(wx - ux), math.abs(wy - uy)) <= 2 then
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- In our hands already: dragged by one of ours (a snatch whose grab is won).
-- One of ours is a fort member: a merchant of our civ drags its pack animal.
local function held_by_us(u)
    local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
    if drg < 0 then return false end
    local h = df.unit.find(drg)
    return h ~= nil and slavery.is_fort_member(h)
end

-- Flips every other living awake outsider of civ_id on the map hostile, and
-- cancels any pending peaceful snatch cages on them so they must be won in combat.
-- Anyone one of ours is already dragging is left be: turning them hostile
-- cancelled their snatch and set them loose with no "broke free"
-- (2026-12-04: a merchant being hauled went free when his horse was grabbed).
-- For our own civ only its visitors are roused: a fort member never turns.
local function aggro_civ_on_map(civ_id, snatched_id)
    if not civ_id or civ_id < 0 then return 0 end
    local n = 0
    for _, other in ipairs(df.global.world.units.active) do
        if other.id ~= snatched_id and other.civ_id == civ_id
            and slavery.is_living_sapient(other) and not slavery.is_slave(other)
            and not slavery.is_fort_member(other)
            and not other.flags1.caged and not other.flags1.chained
            and not slavery.is_downed(other) and not held_by_us(other) then
            provoke_hostile(other)
            local okey = tostring(other.id)
            local orec = slavery.state.snatch_marks[okey]
            if orec and orec.mode == 'snatching' then
                cages.unassign_from_cages(other.id)
                slavery.state.snatch_marks[okey] = nil
            end
            n = n + 1
        end
    end
    if n > 0 and slavery.state.capture_downed and start_combat_watch then
        start_combat_watch()
    end
    return n
end

function has_active_snatcher(u, rec)
    -- A visitor of our civ may follow its own party: only a fort member counts.
    if u.following and slavery.is_fort_member(u.following)
        and not dfhack.units.isDead(u.following) then
        return true
    end
    local cage = (rec.cage_id and rec.cage_id >= 0) and df.building.find(rec.cage_id)
        or cages.assigned_cage_of(u.id)
    if not cage then return false end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return false end
    for _, j in ipairs(cage.jobs) do
        if j and j.job_type == df.job_type.CageLargeCreature then
            local w = dfhack.job.getWorker(j)
            if w and not dfhack.units.isDead(w) then
                local wx, wy, wz = dfhack.units.getPosition(w)
                if wx and wz == uz
                    and math.max(math.abs(wx - ux), math.abs(wy - uy)) <= 4 then
                    return true
                end
            end
        end
    end
    return false
end

function on_outsider_snatched(u, rec)
    rec.alerted = true
    local civ_id = rec.aggro_civ
    -- Drop merchant/visitor departure ties without making the grabbed victim hostile.
    -- This is also why a snatched outsider merchant does not go mad in the
    -- cage: DF's own caging step (0x14137f650) sends a caged merchant or
    -- diplomat insane (flags1 bits 6 and 11, read from the exe 2026-12-04),
    -- and these flags are gone by then. Our own civ's visitors come through
    -- here too (set_snatch); only fort members go in 'own_snatch', and a fort
    -- member is never a merchant or diplomat.
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false

    local witnesses = same_civ_nearby(u, civ_id, WITNESS_RADIUS, 0)
    if slavery.is_vulnerable(u) and #witnesses == 0 then
        slavery.announce('Quietly snatched ' .. slavery.unit_name(u) .. '.', COLOR_LIGHTCYAN)
        return
    end

    rec.loud = true
    local n = aggro_civ_on_map(civ_id, u.id)
    if n > 0 then
        slavery.announce(('%s was snatched - %d %s turned hostile!'):format(
            slavery.unit_name(u), n, n == 1 and 'companion has' or 'companions have'), COLOR_LIGHTRED)
    else
        slavery.announce('Snatched ' .. slavery.unit_name(u) .. '.', COLOR_YELLOW)
    end
end

HAUL_ANIMAL = df.unit_labor.HAUL_ANIMALS

-- Unused high bit in df.work_detail_flags (DF uses bits 0..3 only; 0x1404381c0
-- preserves bits 4..31). Keeps the detail tracked across renames & reorders.
local SNATCH_WD_BIT = 30
local SNATCH_WD_DEFAULT_NAME = 'Snatchers'

local function wd_has_unit(wd, uid)
    if not wd or not wd.assigned_units then return false end
    for _, id in ipairs(wd.assigned_units) do
        if id == uid then return true end
    end
    return false
end

function find_snatch_work_detail()
    local li = df.global.plotinfo and df.global.plotinfo.labor_info
    local wds = li and li.work_details
    if not wds then return nil end

    -- 1. Primary lookup: tagged flag bit (survives rename & reorder).
    for _, w in ipairs(wds) do
        if w.flags[SNATCH_WD_BIT] then
            if slavery.state.snatch_wd_name ~= w.name then
                slavery.state.snatch_wd_name = w.name
            end
            return w
        end
    end

    -- 2. Fallback: saved name or default 'Snatchers' (adopts pre-existing detail).
    local saved_name = slavery.state.snatch_wd_name or SNATCH_WD_DEFAULT_NAME
    for _, w in ipairs(wds) do
        if w.name == saved_name or w.name == SNATCH_WD_DEFAULT_NAME then
            w.flags[SNATCH_WD_BIT] = true
            slavery.state.snatch_wd_name = w.name
            return w
        end
    end
    return nil
end

-- Ensures the vanilla "Snatchers" Work Detail exists in goblin forts.
-- Returns true when a new detail was created or state metadata changed.
function ensure_snatch_work_detail()
    if not slavery.goblin_fort or not dfhack.isMapLoaded() then return false end
    local prev_name = slavery.state.snatch_wd_name
    local existing = find_snatch_work_detail()
    if existing then
        return slavery.state.snatch_wd_name ~= prev_name
    end
    local li = df.global.plotinfo and df.global.plotinfo.labor_info
    local wds = li and li.work_details
    if not wds then return false end
    local d = df.work_detail:new()
    d.name = SNATCH_WD_DEFAULT_NAME
    d.icon = df.work_detail_icon_type.HUNTERS
    d.flags.no_modify = true
    d.flags.cannot_be_everybody = false
    d.flags.mode = df.work_detail_mode.EverybodyDoesThis
    d.flags[SNATCH_WD_BIT] = true
    wds:insert('#', d)
    slavery.state.snatch_wd_name = d.name
    return true
end

function can_unit_snatch(u, wd)
    if not u or not slavery.is_fort_member(u) or not slavery.is_living_sapient(u) then
        return false
    end
    if u.profession == df.profession.BABY or u.profession == df.profession.CHILD then
        return false
    end
    wd = wd or find_snatch_work_detail()
    if not wd then return true end
    local mode = wd.flags.mode
    if mode == df.work_detail_mode.NobodyDoesThis then
        return false
    elseif mode == df.work_detail_mode.OnlySelectedDoesThis then
        return wd_has_unit(wd, u.id)
    end
    -- EverybodyDoesThis (or Default): mirrors 0x140442370 — everyone except
    -- units locked to assigned jobs (unless explicitly assigned here).
    if wd_has_unit(wd, u.id) then return true end
    return not u.flags4.only_do_assigned_jobs
end

function is_excluded_snatcher(w)
    if not w then return false end
    return not can_unit_snatch(w)
end

-- True if at least one living, available fort worker is allowed to snatch.
function has_eligible_snatcher(exclude_uid)
    local wd = find_snatch_work_detail()
    if wd and wd.flags.mode == df.work_detail_mode.NobodyDoesThis then
        return false
    end
    local our_civ = df.global.plotinfo.civ_id
    for _, c in ipairs(df.global.world.units.active) do
        if c.id ~= exclude_uid and c.civ_id == our_civ
            and not dfhack.units.isDead(c) and not c.flags1.caged and not c.flags1.chained
            and not slavery.is_incapacitated(c)
            and not slavery.state.snatch_marks[tostring(c.id)]
            and can_unit_snatch(c, wd) then
            return true
        end
    end
    return false
end

function snatchers_status()
    local wd = find_snatch_work_detail()
    if not wd then return 'none' end
    local mode = wd.flags.mode
    if mode == df.work_detail_mode.NobodyDoesThis then
        return 'nobody'
    elseif mode == df.work_detail_mode.OnlySelectedDoesThis then
        return ('%d selected'):format(#wd.assigned_units)
    end
    return 'everybody'
end

-- ==========================================
-- SNATCHER SKILL XP & PROFESSION (53.17: 0x141101600, 0x14138c220, 0x141354600)
-- ==========================================
-- Civilian skill IDs read by DF's profession picker (0x14138c220).
local CIV_PROF_SKILLS = {}
for _, rng in ipairs({
    { 0, 36 }, { 46, 48 }, { 54, 54 }, { 56, 56 }, { 58, 61 }, { 63, 68 },
    { 73, 75 }, { 107, 113 }, { 115, 115 }, { 131, 132 }, { 135, 136 },
}) do
    for id = rng[1], rng[2] do CIV_PROF_SKILLS[id] = true end
end

local RANGER_GROUP_OTHERS = {
    [df.job_skill.ANIMALTRAIN]    = true,
    [df.job_skill.ANIMALCARE]     = true,
    [df.job_skill.DISSECT_VERMIN] = true,
    [df.job_skill.TRAPPING]       = true,
}

-- Mirrors 0x141354600's civilian profession switch (never overwrites military,
-- BABY/CHILD, TRAINED_WAR/TRAINED_HUNTER, or THIEF).
local function is_civilian_promotable_prof(p)
    return (p >= 0 and p <= 73) or p == 102 or (p >= 111 and p <= 128) or p == 134
end

-- Faithfully mirrors DF's skill XP adder (0x141101600): CAN_LEARN gate,
-- caste skill_rates scaling, rust clearing, and (rating + 5) * 100 level-ups.
function add_skill_xp(u, skill_id, amount)
    if not u or skill_id == nil or skill_id < 0 or not amount or amount <= 0 then
        return false
    end
    if dfhack.units.isDead(u) or not slavery.caste_flag(u, 'CAN_LEARN') then
        return false
    end
    if u.mood == 8 then return false end
    local soul = u.status and u.status.current_soul
    if not soul or not soul.skills then return false end

    local rate = 100
    pcall(function()
        local caste = df.global.world.raws.creatures.all[u.race].caste[u.caste]
        local sr = caste and caste.misc and caste.misc.skill_rates
        if sr and skill_id < #sr and type(sr[skill_id]) == 'number' then
            rate = sr[skill_id]
        end
    end)
    if rate < 0 then return false end
    if rate ~= 100 then
        amount = math.floor(amount * rate / 100 + 0.5)
        if amount <= 0 then return false end
    end

    local skills = soul.skills
    local sk = nil
    local ins_idx = #skills
    for i = 0, #skills - 1 do
        local s = skills[i]
        if s.id == skill_id then
            sk = s
            break
        elseif s.id > skill_id then
            ins_idx = i
            break
        end
    end

    local leveled = false
    if not sk then
        sk = df.unit_skill:new()
        sk.id = skill_id
        sk.rating = 0
        sk.experience = amount
        local rating, exp = 0, amount
        while exp >= (rating + 5) * 100 do
            exp = exp - (rating + 5) * 100
            if rating < 3000 then
                rating = rating + 1
                leveled = true
            else
                break
            end
        end
        sk.rating = rating
        sk.experience = exp
        skills:insert(ins_idx, sk)
        return leveled
    end

    sk.unused_counter = 0
    if sk.rust_counter > 0 then sk.rust_counter = sk.rust_counter - 1 end
    if sk.demotion_counter > 0 then sk.demotion_counter = sk.demotion_counter - 1 end
    if sk.rusty > 0 then
        local cut = math.floor(amount / 2) + 1
        local dr = math.floor(cut / 10) + 1
        if sk.rusty < dr then
            cut = sk.rusty * 10 - 10
            dr = sk.rusty
        end
        sk.rusty = sk.rusty - dr
        amount = amount - cut
    end
    if amount <= 0 then return false end

    local rating = sk.rating
    local exp = sk.experience + amount
    while exp >= (rating + 5) * 100 do
        exp = exp - (rating + 5) * 100
        if rating < 3000 then
            rating = rating + 1
            leveled = true
        else
            break
        end
    end
    sk.rating = rating
    sk.experience = exp
    return leveled
end

local function snatcher_display_name(u)
    local vn = dfhack.units.getVisibleName(u)
    if vn and vn.has_name then
        local s = dfhack.translation.translateName(vn)
        if s and s ~= '' then return s end
    end
    return slavery.unit_name(u)
end

-- Promotes a fort member to Hunting-colored Snatcher when SNEAK is their
-- leading civilian skill (matching 0x14138c220 / 0x141354600). Never touches
-- slaves, military units, location occupations, or player-typed titles.
local function try_promote_snatcher(u)
    if not u or dfhack.units.isDead(u) or slavery.is_slave(u) then return false end
    if not slavery.is_fort_member(u) or not slavery.is_living_sapient(u) then return false end
    if not is_civilian_promotable_prof(u.profession) then return false end
    if u.occupations and #u.occupations > 0 then return false end
    local soul = u.status and u.status.current_soul
    if not soul or not soul.skills then return false end

    local best_id, best_r = -1, 0
    local max_other_ranger = 0
    for _, s in ipairs(soul.skills) do
        local id, r = s.id, s.rating
        if CIV_PROF_SKILLS[id] and r > best_r then
            best_id, best_r = id, r
        end
        if RANGER_GROUP_OTHERS[id] and r > max_other_ranger then
            max_other_ranger = r
        end
    end
    if best_id ~= df.job_skill.SNEAK or best_r < 1 then return false end

    local want_prof = (max_other_ranger > math.floor(best_r / 2))
        and df.profession.RANGER or df.profession.HUNTER
    local changed = false
    if u.profession ~= want_prof then
        u.profession = want_prof
        u.flags4.any_texture_must_be_refreshed = true
        u.flags4.portrait_must_be_refreshed = true
        if u.hist_figure_id >= 0 then
            local hf = df.historical_figure.find(u.hist_figure_id)
            if hf then pcall(function() hf.profession = want_prof end) end
        end
        changed = true
    end

    -- Keep active Hunters labeled Hunter unless explicitly assigned to Snatchers.
    local wd = find_snatch_work_detail()
    local explicit_snatcher = wd ~= nil and wd_has_unit(wd, u.id)
    local active_hunter = u.status.labors[df.unit_labor.HUNT] and not explicit_snatcher
    if not active_hunter and (u.custom_profession or '') == '' then
        u.custom_profession = 'Snatcher'
        slavery.state.snatcher_titled[tostring(u.id)] = true
        local msg = snatcher_display_name(u) .. ' has become a Snatcher.'
        local x, y, z = dfhack.units.getPosition(u)
        local pos = x and xyz2pos(x, y, z) or xyz2pos(-30000, -30000, -30000)
        local ok = pcall(dfhack.gui.showAutoAnnouncement,
            df.announcement_type.PROFESSION_CHANGES, pos, msg, COLOR_GREY, false)
        if ok then
            print(dfhack.df2console('playing_goblins: ' .. msg))
        else
            slavery.announce(msg, COLOR_GREEN)
        end
        changed = true
    end
    return changed
end

function award_snatch_grab_xp(snatcher, kind)
    if not snatcher or dfhack.units.isDead(snatcher) then return end
    local sneak_xp, wres_xp = 100, 30
    if kind == 'contested' then
        sneak_xp, wres_xp = 150, 100
    elseif kind == 'failed' then
        sneak_xp, wres_xp = 40, 50
    end
    add_skill_xp(snatcher, df.job_skill.SNEAK, sneak_xp)
    add_skill_xp(snatcher, df.job_skill.WRESTLING, wres_xp)
    if kind ~= 'failed' then try_promote_snatcher(snatcher) end
end

function award_snatch_struggle_xp(snatcher, victim, escaped)
    if snatcher and not dfhack.units.isDead(snatcher) then
        add_skill_xp(snatcher, df.job_skill.WRESTLING, 40)
        add_skill_xp(snatcher, df.job_skill.MELEE_COMBAT, 20)
        if not escaped then
            add_skill_xp(snatcher, df.job_skill.SNEAK, 25)
            try_promote_snatcher(snatcher)
        end
    end
    if victim and not dfhack.units.isDead(victim) then
        add_skill_xp(victim, df.job_skill.WRESTLING, 40)
        add_skill_xp(victim, df.job_skill.MELEE_COMBAT, 20)
    end
end

local function find_nearby_snatcher_at_cage(victim)
    local vx, vy, vz = dfhack.units.getPosition(victim)
    if not vx then return nil end
    local wd = find_snatch_work_detail()
    local best, best_d = nil, nil
    for _, c in ipairs(df.global.world.units.active) do
        if c.id ~= victim.id and not dfhack.units.isDead(c)
            and not c.flags1.caged and not c.flags1.chained
            and not slavery.is_incapacitated(c)
            and can_unit_snatch(c, wd) then
            local cx, cy, cz = dfhack.units.getPosition(c)
            if cx and cz == vz then
                local d = math.max(math.abs(cx - vx), math.abs(cy - vy))
                if d <= 3 and (not best_d or d < best_d) then
                    best, best_d = c, d
                end
            end
        end
    end
    return best
end

function award_snatch_caged_xp(victim, rec)
    local snatcher = (rec and rec.snatcher_id) and df.unit.find(rec.snatcher_id) or nil
    if not snatcher or dfhack.units.isDead(snatcher) then
        snatcher = find_nearby_snatcher_at_cage(victim)
    end
    if not snatcher then return end
    if rec and rec.grab_xp_given then
        add_skill_xp(snatcher, df.job_skill.SNEAK, 100)
    else
        add_skill_xp(snatcher, df.job_skill.SNEAK, 200)
        add_skill_xp(snatcher, df.job_skill.WRESTLING, 30)
    end
    try_promote_snatcher(snatcher)
end

-- Clears mod-applied 'Snatcher' titles if DF later promotes the unit to
-- another profession (e.g. military or higher craft skill) or if enslaved.
function sync_snatcher_titles()
    if not slavery.state.snatcher_titled then return false end
    local changed = false
    for key in pairs(slavery.state.snatcher_titled) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            slavery.state.snatcher_titled[key] = nil
            changed = true
        elseif (u.custom_profession or '') ~= 'Snatcher' or slavery.is_slave(u) then
            slavery.state.snatcher_titled[key] = nil
            changed = true
        elseif u.profession ~= df.profession.HUNTER and u.profession ~= df.profession.RANGER then
            u.custom_profession = ''
            slavery.state.snatcher_titled[key] = nil
            changed = true
        end
    end
    return changed
end

local function scrub_saved_haul(tbl, key)
    local saved = tbl and tbl[key]
    if not saved then return end
    for i = #saved, 1, -1 do
        if saved[i] == HAUL_ANIMAL then table.remove(saved, i) end
    end
end

function restore_suppressed_haul()
    if not HAUL_ANIMAL then return false end
    local changed = false
    if slavery.state.suppressed_haul then
        for uid_str in pairs(slavery.state.suppressed_haul) do
            local u = df.unit.find(tonumber(uid_str))
            if u and not dfhack.units.isDead(u) then
                u.status.labors[HAUL_ANIMAL] = true
            end
            slavery.state.suppressed_haul[uid_str] = nil
            changed = true
        end
    end
    if slavery.state.boosted_haul then
        for uid_str in pairs(slavery.state.boosted_haul) do
            local u = df.unit.find(tonumber(uid_str))
            if u and not dfhack.units.isDead(u) then
                u.status.labors[HAUL_ANIMAL] = false
            end
            scrub_saved_haul(slavery.state.deployed_labors, uid_str)
            scrub_saved_haul(slavery.state.training_labors, uid_str)
            slavery.state.boosted_haul[uid_str] = nil
            changed = true
        end
    end
    return changed
end

sync_snatch_haul_suppression = function()
    if not HAUL_ANIMAL or not slavery.goblin_fort then return false end
    if next(slavery.state.snatch_marks) == nil then
        return restore_suppressed_haul()
    end
    local wd = find_snatch_work_detail()
    if not wd then return restore_suppressed_haul() end

    local our_civ = df.global.plotinfo.civ_id
    local changed = false
    for _, u in ipairs(df.global.world.units.active) do
        if u.civ_id == our_civ and not dfhack.units.isDead(u)
            and slavery.is_fort_member(u) and slavery.is_living_sapient(u) then
            local key = tostring(u.id)
            if not can_unit_snatch(u, wd) then
                if slavery.state.boosted_haul[key] then
                    u.status.labors[HAUL_ANIMAL] = false
                    scrub_saved_haul(slavery.state.deployed_labors, key)
                    scrub_saved_haul(slavery.state.training_labors, key)
                    slavery.state.boosted_haul[key] = nil
                    changed = true
                elseif u.status.labors[HAUL_ANIMAL] then
                    u.status.labors[HAUL_ANIMAL] = false
                    slavery.state.suppressed_haul[key] = true
                    changed = true
                end
            else
                if slavery.state.suppressed_haul[key] then
                    u.status.labors[HAUL_ANIMAL] = true
                    slavery.state.suppressed_haul[key] = nil
                    changed = true
                elseif not u.status.labors[HAUL_ANIMAL]
                    and not u.flags1.caged and not u.flags1.chained
                    and not slavery.state.snatch_marks[key]
                    and not slavery.state.deployed_labors[key]
                    and not slavery.state.training_labors[key] then
                    u.status.labors[HAUL_ANIMAL] = true
                    slavery.state.boosted_haul[key] = true
                    changed = true
                end
            end
        end
    end
    for uid_str in pairs(slavery.state.suppressed_haul) do
        local u = df.unit.find(tonumber(uid_str))
        if not u or dfhack.units.isDead(u) then
            slavery.state.suppressed_haul[uid_str] = nil
            changed = true
        end
    end
    for uid_str in pairs(slavery.state.boosted_haul) do
        local u = df.unit.find(tonumber(uid_str))
        if not u or dfhack.units.isDead(u) then
            slavery.state.boosted_haul[uid_str] = nil
            changed = true
        end
    end
    return changed
end

function prioritize_snatch_job(unit_id, rec)
    local b = cages.assigned_cage_of(unit_id)
    if not b then return end
    local found = false
    for i = #b.jobs - 1, 0, -1 do
        local j = b.jobs[i]
        if j and j.job_type == df.job_type.CageLargeCreature then
            local w = dfhack.job.getWorker(j)
            -- A raid captor (raids.lua, CAPTORS) keeps the job he was given
            -- for his own captive even when he is not a Snatcher.
            if w and (w.id == unit_id
                or (is_excluded_snatcher(w) and not (rec and rec.captor_id == w.id))) then
                local target = df.unit.find(unit_id)
                if target and target.relationship_ids
                    and target.relationship_ids.Dragger == w.id then
                    cages.unlink_dragger(target, false)
                end
                pcall(dfhack.job.removeJob, j)
            else
                found = true
                j.flags.do_now = true
                j.recheck_cntdn = 0
            end
        end
    end
    if found then
        if rec then rec.no_job_polls = 0 end
    elseif rec then
        rec.no_job_polls = (rec.no_job_polls or 0) + 1
        if rec.no_job_polls >= 2 then
            rec.no_job_polls = 0
            cages.unassign_from_cages(unit_id)
            cages.assign_to_cage(b, unit_id)
        end
    end
end

function unpacify_captive(u, rec)
    if not u or not rec or not rec.pacified then return end
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    u.civ_id = (rec.orig_civ and rec.orig_civ >= 0) and rec.orig_civ or -1
    cages.flush_rel_map(u)
    rec.pacified = false
    rec.unpacify_tick = nil
end

local function get_kill_order_squads(uid)
    local out, seen = {}, {}
    for _, sq in ipairs(df.global.world.squads.all) do
        local hit = false
        for _, ord in ipairs(sq.orders) do
            if df.squad_order_kill_listst:is_instance(ord) then
                for _, id in ipairs(ord.units) do
                    if id == uid then hit = true; break end
                end
            end
            if hit then break end
        end
        if not hit then
            for _, pos in ipairs(sq.positions) do
                for _, ord in ipairs(pos.orders) do
                    if df.squad_order_kill_listst:is_instance(ord) then
                        for _, id in ipairs(ord.units) do
                            if id == uid then hit = true; break end
                        end
                    end
                    if hit then break end
                end
                if hit then break end
            end
        end
        if hit and not seen[sq.id] then
            seen[sq.id] = true
            out[#out + 1] = sq.id
        end
    end
    return out
end

function restore_kill_orders(uid, squad_ids)
    if not squad_ids or #squad_ids == 0 then return end
    for _, sid in ipairs(squad_ids) do
        local sq = df.squad.find(sid)
        if sq then
            for _, ord in ipairs(sq.orders) do
                if df.squad_order_kill_listst:is_instance(ord) then
                    local has = false
                    for _, id in ipairs(ord.units) do
                        if id == uid then has = true; break end
                    end
                    if not has then ord.units:insert('#', uid) end
                    break
                end
            end
        end
    end
end

-- message: the announcement; nil gives the downed-in-combat one. Raid
-- captives (take_raid_captive, below) pass their own.
local function subdue_and_assign(u, cage, explicit, message)
    local orig_civ = u.civ_id
    if orig_civ < 0 then
        local hf = df.historical_figure.find(u.hist_figure_id)
        if hf and hf.civ_id >= 0 then orig_civ = hf.civ_id end
    end
    local kill_squads = get_kill_order_squads(u.id)
    cages.strip_weapons(u)
    cages.clear_kill_orders(u.id)
    cages.clear_hostile_and_visitor_flags(u)
    cages.unlink_dragger(u, true)
    -- Civ-less untamed neutral for the haul: never touches fort Residents or
    -- hospital systems, stops war-civ re-aggro, and prevents caravan allies
    -- from attacking their own downed companion. unpacify_captive() restores
    -- orig_civ once caged or released.
    u.civ_id = -1
    u.flags1.tame = false
    cages.disengage_combat(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    -- Keep caravan guards/escorts fighting instead of walking off the map
    -- when pacifying their merchant drops u.civ_id to -1 (traced 2026-12-02).
    -- Must run BEFORE detach_followers(u) clears g.following.
    local oc = df.global.plotinfo.civ_id
    if orig_civ and orig_civ >= 0 and orig_civ ~= oc then
        local ux, uy, uz = dfhack.units.getPosition(u)
        for _, g in ipairs(df.global.world.units.active) do
            if g.id ~= u.id and g.civ_id == orig_civ
                and slavery.is_living_sapient(g) and not g.flags1.caged
                and not slavery.is_slave(g) and not slavery.state.snatch_marks[tostring(g.id)]
                and g.profession ~= df.profession.BABY
                and g.profession ~= df.profession.CHILD then
                local is_escort = (g.following and g.following.id == u.id)
                local near_guard = false
                if not is_escort and ux and not g.flags1.merchant then
                    local gx, gy, gz = dfhack.units.getPosition(g)
                    if gx and math.abs(gz - uz) <= 2
                        and math.max(math.abs(gx - ux), math.abs(gy - uy)) <= 25 then
                        local has_wep = contest.unit_armed_state(g)
                        if has_wep then near_guard = true end
                    end
                end
                if is_escort or near_guard then
                    g.flags1.forest = false
                    g.flags1.marauder = true
                    g.flags1.active_invader = true
                    g.flags1.invades = true
                    cages.flush_rel_map(g)
                end
            end
        end
    end
    cages.detach_followers(u)

    local rec = {
        mode = 'hauling',
        explicit = explicit and true or false,
        cage_id = cage.id,
        orig_civ = orig_civ,
        kill_squads = kill_squads,
        pacified = true,
        alerted = true,
    }
    slavery.state.snatch_marks[tostring(u.id)] = rec
    sync_snatch_haul_suppression()
    cages.assign_to_cage(cage, u.id)
    prioritize_snatch_job(u.id, rec)
    if start_combat_watch then start_combat_watch() end
    slavery.announce(message or (slavery.unit_name(u) .. ' is incapacitated and marked for the dungeon.'), COLOR_YELLOW)
end

function set_snatch(u, on)
    if not u then return false, 'No unit selected.' end
    local key = tostring(u.id)

    if not on then
        unpacify_captive(u, slavery.state.snatch_marks[key])
        cages.unlink_dragger(u, false)
        slavery.state.snatch_marks[key] = nil
        if not u.flags1.caged then cages.unassign_from_cages(u.id) end
        sync_snatch_haul_suppression()
        slavery.save()
        return true
    end

    if not slavery.can_snatch(u) then
        return false, 'Target cannot be snatched.'
    end

    local reason = cages.snatch_block_reason(u)
    if reason == 'no_dungeon' then
        slavery.announce('Designate a dungeon zone with built cages to snatch prisoners.', COLOR_LIGHTRED)
        return false, 'Requires a dungeon zone.'
    elseif reason == 'hostile' then
        return false, 'Target is hostile.'
    elseif reason == 'no_snatchers' then
        slavery.announce('Assign at least one worker to the Snatchers work detail first.', COLOR_LIGHTRED)
        return false, 'No eligible snatchers assigned.'
    end

    local our_civ = df.global.plotinfo.civ_id

    -- Non-hostile targets need a reachable empty built cage in a dungeon right now.
    local cage = cages.assigned_cage_of(u.id) or cages.find_free_cage(u)
    if not cage then
        slavery.announce('No reachable empty built cage in a dungeon (chains not used) for ' .. slavery.unit_name(u) .. '.', COLOR_LIGHTRED)
        return false, 'No reachable empty built cage in a dungeon (chains not used).'
    end

    -- The fort's own (citizens, residents, slaves, tame creatures): drag
    -- straight to the cage without aggroing the fort. Our civ's merchants and
    -- visitors are not the fort's own and go as outsiders, below.
    if slavery.is_fort_member(u) then
        training.leave_training(u)
        slavery.state.snatch_marks[key] = {
            mode = 'own_snatch',
            explicit = true,
            cage_id = cage.id,
            orig_civ = our_civ,
            alerted = true,
        }
        sync_snatch_haul_suppression()
        cages.assign_to_cage(cage, u.id)
        slavery.announce('Hauling ' .. slavery.unit_name(u) .. ' to the cages.', COLOR_YELLOW)
        slavery.save()
        start_baby_watch()
        return true
    end

    -- Outsider: dispatch snatcher first; comrades only aggro once contact is made.
    slavery.state.snatch_marks[key] = {
        mode = 'snatching',
        explicit = true,
        cage_id = cage.id,
        aggro_civ = u.civ_id,
        orig_civ = u.civ_id,
        alerted = false,
    }
    sync_snatch_haul_suppression()
    cages.assign_to_cage(cage, u.id)
    slavery.announce('Sending a snatcher for ' .. slavery.unit_name(u) .. '.', COLOR_YELLOW)
    slavery.save()
    start_baby_watch()
    return true
end

-- ==========================================
-- RAID CAPTIVES (raids.lua)
-- ==========================================
-- A prisoner the raiders dragged home walks in at the map edge already in
-- hand, so it skips the grab: the same state as a downed outsider
-- (subdue_and_assign above), pacified for the haul and assigned to the
-- nearest reachable empty dungeon cage, its own civ (orig_civ) kept for
-- breaking in. The haul's escape rolls (contest.lua) still apply.
-- False when no such cage is free; raids.lua tries again on a later poll.
function take_raid_captive(u, orig_civ, from_site)
    if not u then return false end
    local cage = cages.assigned_cage_of(u.id) or cages.find_free_cage(u)
    if not cage then return false end
    -- subdue_and_assign reads the captive's own civ from u.civ_id.
    if orig_civ and orig_civ >= 0 then u.civ_id = orig_civ end
    training.leave_training(u)
    subdue_and_assign(u, cage, true, ('%s was dragged back from %s and marked for the dungeon.'):format(
        slavery.unit_name(u), from_site or 'the raid'))
    slavery.save()
    start_baby_watch()
    return true
end

-- ==========================================
-- BABIES: THE MOTHER CONTEST AND LOOSE BABIES
-- ==========================================
-- DF hands a grabbed baby back and forth every tick: the snatcher's
-- CageLargeCreature job drags it, the mother's Seek Infant job takes it
-- back the next tick, and so on to the cage, where she takes it out
-- (pg-baby, 2026-12-05). The 20-tick poll can miss every grab of a short
-- haul, so while any marked baby is on the map this watch runs every tick
-- and settles the mother contest on the first tick one of ours holds it.
local BABY_REPEAT_KEY = 'playing_goblins_slavery_babies'
local baby_watching = false

-- One pass. True while a marked baby still waits for its contest, so the
-- watch keeps running; it stops once every one is settled or caged.
local function watch_babies()
    local any, changed = false, false
    for key, rec in pairs(slavery.state.snatch_marks) do
        local b = df.unit.find(tonumber(key))
        if b and b.profession == df.profession.BABY and not dfhack.units.isDead(b)
            and not rec.mother_checked and not b.flags1.caged then
            any = true
            local drg = b.relationship_ids.Dragger
            local snatcher = drg >= 0 and df.unit.find(drg) or nil
            if snatcher and slavery.is_fort_member(snatcher) then
                rec.mother_checked = true
                rec.grab_checked = true
                changed = true
                local mother, won = contest.mother_contest(snatcher, b)
                rec.snatcher_id = snatcher.id
                rec.grab_xp_given = true
                if won then
                    slavery.hold_baby(b)
                    award_snatch_grab_xp(snatcher, mother and 'contested' or 'helpless')
                    if mother then
                        slavery.announce(('%s tore %s from %s.'):format(slavery.unit_name(snatcher),
                            slavery.unit_name(b), slavery.unit_name(mother)), COLOR_YELLOW)
                    end
                else
                    award_snatch_grab_xp(snatcher, 'failed')
                    -- She keeps it: the snatch ends here, and an outsider's
                    -- party hears of it as for any outsider grab.
                    if rec.mode == 'snatching' and not rec.alerted then
                        on_outsider_snatched(b, rec)
                    end
                    cages.unlink_dragger(b, false)
                    unpacify_captive(b, rec)
                    cages.unassign_from_cages(b.id)
                    slavery.state.snatch_marks[key] = nil
                    slavery.announce(('%s fought off %s and kept %s!'):format(slavery.unit_name(mother),
                        slavery.unit_name(snatcher), slavery.unit_name(b)), COLOR_LIGHTRED)
                end
            end
        end
    end
    if changed then
        sync_snatch_haul_suppression()
        slavery.save()
    end
    return any
end

function stop_baby_watch()
    if baby_watching then
        repeatUtil.cancel(BABY_REPEAT_KEY)
        baby_watching = false
    end
end

-- Started by set_snatch, take_loose_babies and every poll; returns at once
-- when it already runs or no baby is marked.
function start_baby_watch()
    if baby_watching or not slavery.goblin_fort then return end
    if not watch_babies() then return end
    baby_watching = true
    repeatUtil.scheduleEvery(BABY_REPEAT_KEY, 1, 'ticks', function()
        local ok, err = xpcall(function()
            if not slavery.goblin_fort or not dfhack.isMapLoaded() or not watch_babies() then
                stop_baby_watch()
            end
        end, debug.traceback)
        if not ok then
            slavery.log_error('baby_watch', err)
            stop_baby_watch()
        end
    end)
end

-- A mother we cage leaves her baby behind: DF drops it at the grab, and a
-- caged mother cannot fetch it (pg-cagewatch, 2026-12-05: U7668 left
-- outside U7521's cage while her Seek Infant job sat waiting). A baby she
-- is not carrying needs food and drink like a prisoner (slavery.lua BABY
-- HOLD), and left loose it is nobody's: each one is marked for a dungeon
-- cage of its own, as a snatch, and held there until it grows. With no free
-- cage the mark waits for one (poll() section 2 assigns it), and the player
-- is told.
function take_loose_babies(mother)
    local n = 0
    for _, b in ipairs(df.global.world.units.active) do
        local key = tostring(b.id)
        if b.profession == df.profession.BABY and b.relationship_ids.Mother == mother.id
            and not dfhack.units.isDead(b) and not b.flags1.caged
            and not slavery.state.snatch_marks[key] then
            local cage = cages.find_free_cage(b)
            slavery.state.snatch_marks[key] = {
                mode = slavery.is_fort_member(b) and 'own_snatch' or 'snatching',
                explicit = true,
                cage_id = cage and cage.id or -1,
                aggro_civ = b.civ_id,
                orig_civ = b.civ_id,
                -- Her capture already raised any alarm.
                alerted = true,
            }
            if cage then
                cages.assign_to_cage(cage, b.id)
                slavery.announce(('%s is taken to the cages after %s.'):format(
                    slavery.unit_name(b), slavery.unit_name(mother)), COLOR_YELLOW)
            else
                slavery.announce(('No free dungeon cage for %s, left without %s.'):format(
                    slavery.unit_name(b), slavery.unit_name(mother)), COLOR_LIGHTRED)
            end
            n = n + 1
        end
    end
    if n > 0 then
        sync_snatch_haul_suppression()
        slavery.save()
        start_baby_watch()
    end
    return n
end

-- ==========================================
-- AUTO-CAPTURE: THE 1-TICK COMBAT WATCH
-- ==========================================
-- While hostiles are on the map, snatches downed ones every tick
-- (Standing Orders capture switches) and guards pacified hauls.
local combat_watching = false
local cached_hostiles = {}
local cage_fail_tick  = {}
local downed_streak   = {}

local function is_confirmed_downed(u)
    if not slavery.is_downed(u) then
        downed_streak[u.id] = nil
        return false
    end
    -- Downed past doubt: any knockout that passed slavery.is_downed() (250+
    -- ticks, or unconscious + crippled/pain-shocked/severe blood loss), any
    -- web, paralysis 75+, or a sapient in extreme pain.
    if ((u.counters.unconscious or 0) > 0 and not slavery.is_asleep(u))
        or (u.counters.webbed or 0) > 0
        or (u.counters2.paralysis or 0) >= 75
        or (slavery.caste_flag(u, 'CAN_LEARN') and not slavery.caste_flag(u, 'NOPAIN')
            and (u.counters.pain or 0) >= 100) then
        downed_streak[u.id] = nil
        return true
    end
    -- Require 2 consecutive ticks for crippled-only captures so the 1-tick lag
    -- when spider-venom paralysis wears off never triggers a false capture.
    local n = (downed_streak[u.id] or 0) + 1
    downed_streak[u.id] = n
    return n >= 2
end

local function auto_capture_eligible(u)
    if not slavery.is_living_creature(u) then return false end
    if slavery.caste_flag(u, 'CAN_LEARN') then
        return slavery.state.capture_downed and true or false
    end
    if not slavery.state.capture_downed_beasts then return false end
    local sz = (u.body and u.body.size_info and u.body.size_info.size_cur) or 0
    return sz >= slavery.AUTO_BEAST_MIN_SIZE
end

local function has_any_empty_cage()
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        if b:getBuildStage() >= b:getMaxBuildStage()
            and #b.assigned_units == 0
            and not cages.cage_occupied(b)
            and cages.is_in_dungeon(b) then
            return true
        end
    end
    return false
end

function stop_combat_watch()
    if combat_watching then
        repeatUtil.cancel(COMBAT_REPEAT_KEY)
        combat_watching = false
        cached_hostiles = {}
        cage_fail_tick = {}
        downed_streak = {}
    end
end

-- fort_units: the fort's own (slavery.is_fort_member), not every unit of our
-- civ: a hostile visitor of our civ is a target, never one of ours.
local function collect_active_combat_ids()
    local targets, fort_units = {}, {}
    for _, sq in ipairs(df.global.world.squads.all) do
        for _, ord in ipairs(sq.orders) do
            if df.squad_order_kill_listst:is_instance(ord) then
                for _, uid in ipairs(ord.units) do targets[uid] = true end
            end
        end
        for _, pos in ipairs(sq.positions) do
            for _, ord in ipairs(pos.orders) do
                if df.squad_order_kill_listst:is_instance(ord) then
                    for _, uid in ipairs(ord.units) do targets[uid] = true end
                end
            end
        end
    end
    for _, u in ipairs(df.global.world.units.active) do
        if slavery.is_fort_member(u) and not dfhack.units.isDead(u) then
            fort_units[u.id] = true
            local opp = u.opponent and u.opponent.unit_id or -1
            if opp >= 0 then targets[opp] = true end
        end
    end
    return targets, fort_units
end

-- Full scan (called every 20 ticks from poll): refreshes cached_hostiles.
function check_downed_hostiles(reserved)
    if not cages.has_dungeon_zone() or not has_eligible_snatcher() then
        cached_hostiles = {}
        return false, false
    end
    reserved = reserved or {}
    local combat_ids, fort_units = collect_active_combat_ids()
    local list, captured = {}, false
    local any_cage = has_any_empty_cage()
    for _, u in ipairs(df.global.world.units.active) do
        if not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained
            and not slavery.is_fort_member(u) and not slavery.is_slave(u)
            and not slavery.state.snatch_marks[tostring(u.id)]
            and auto_capture_eligible(u) then
            local opp = u.opponent and u.opponent.unit_id or -1
            if slavery.is_hostile(u) or combat_ids[u.id] or (opp >= 0 and fort_units[opp]) then
                list[#list + 1] = u.id
                if any_cage and is_confirmed_downed(u) and not cages.assigned_cage_of(u.id) then
                    local cage = cages.find_free_cage(u, reserved)
                    if cage then
                        reserved[cage.id] = true
                        downed_streak[u.id] = nil
                        subdue_and_assign(u, cage, false)
                        captured = true
                        any_cage = has_any_empty_cage()
                    end
                end
            end
        end
    end
    cached_hostiles = list
    return #list > 0, captured
end

-- Lightweight 1-tick check: only touches cached combat IDs, bails immediately
-- if no empty cage exists, and throttles pathing checks on unreachable units.
local function tick_cached_hostiles()
    if #cached_hostiles == 0 then return false, false end
    if not cages.has_dungeon_zone() or not has_eligible_snatcher() then
        cached_hostiles = {}
        return false, false
    end
    local any_cage = has_any_empty_cage()
    local now = df.global.cur_year_tick
    local alive, captured = {}, false
    for _, uid in ipairs(cached_hostiles) do
        local u = df.unit.find(uid)
        if u and not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained
            and not slavery.is_fort_member(u) and not slavery.is_slave(u)
            and not slavery.state.snatch_marks[tostring(uid)]
            and auto_capture_eligible(u) then
            if any_cage and is_confirmed_downed(u) and not cages.assigned_cage_of(uid) then
                local last_fail = cage_fail_tick[uid]
                if not last_fail or (now - last_fail) >= slavery.POLL_TICKS then
                    local cage = cages.find_free_cage(u)
                    if cage then
                        downed_streak[uid] = nil
                        subdue_and_assign(u, cage, false)
                        captured = true
                        cage_fail_tick[uid] = nil
                        any_cage = has_any_empty_cage()
                    else
                        cage_fail_tick[uid] = now
                        alive[#alive + 1] = uid
                    end
                else
                    alive[#alive + 1] = uid
                end
            else
                alive[#alive + 1] = uid
            end
        end
    end
    cached_hostiles = alive
    return #alive > 0, captured
end

local function guard_pacified_hauls()
    local watched, any, changed = {}, false, false
    for key, rec in pairs(slavery.state.snatch_marks) do
        if rec.pacified then
            local uid = tonumber(key)
            local u = df.unit.find(uid)
            if u and not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained then
                local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
                local unc = (u.counters and u.counters.unconscious) or 0
                if rec.mode == 'hauling' and not rec.explicit
                    and drg < 0 and unc <= 0 and not slavery.is_downed(u)
                    and not contest.is_helpless_for_snatch(u) and not u.flags1.on_ground then
                    unpacify_captive(u, rec)
                    provoke_hostile(u)
                    restore_kill_orders(uid, rec.kill_squads)
                    cages.unassign_from_cages(uid)
                    slavery.state.snatch_marks[key] = nil
                    cached_hostiles[#cached_hostiles + 1] = uid
                    slavery.announce(slavery.unit_name(u) .. ' recovered and broke free!', COLOR_LIGHTRED)
                    changed = true
                else
                    watched[uid] = u
                    any = true
                    cages.clear_kill_orders(uid)
                    u.civ_id = -1
                    u.flags1.tame = false
                    u.flags1.marauder = false
                    u.flags1.active_invader = false
                    u.flags1.invades = false
                    if u.flags4 then u.flags4.agitated_wilderness_creature = false end
                    u.invasion_id = -1
                    if #u.activities > 0 then cages.remove_from_conflicts(u) end
                    if u.opponent and u.opponent.unit_id >= 0 then u.opponent.unit_id = -1 end
                    if u.relationship_ids and u.relationship_ids.LastAttacker >= 0 then
                        u.relationship_ids.LastAttacker = -1
                    end
                end
            else
                if u then unpacify_captive(u, rec) else rec.pacified = false end
                changed = true
            end
        end
    end
    if any then
        for _, a in ipairs(df.global.world.units.active) do
            if not dfhack.units.isDead(a) then
                local tid = a.opponent and a.opponent.unit_id or -1
                local u = watched[tid]
                if not u and a.relationship_ids then
                    u = watched[a.relationship_ids.LastAttacker]
                end
                if not u then
                    for _, act in ipairs(a.actions) do
                        if act.type == df.unit_action_type.Attack then
                            local target = watched[act.data.attack.target_unit_id]
                            if target then u = target; break end
                        end
                    end
                end
                if u then
                    cages.disengage_attacker(a, u)
                    cages.flush_rel_map(u)
                end
            end
        end
    end
    if changed then slavery.save() end
    return any
end

start_combat_watch = function()
    if combat_watching or not slavery.goblin_fort then return end
    local has_pacified = guard_pacified_hauls()
    if #cached_hostiles == 0 and not has_pacified then
        local any_hostile, captured = check_downed_hostiles()
        if captured then slavery.save() end
        if not any_hostile then return end
    end
    combat_watching = true
    repeatUtil.scheduleEvery(COMBAT_REPEAT_KEY, 1, 'ticks', function()
        local ok, err = xpcall(function()
            if not slavery.goblin_fort or not dfhack.isMapLoaded() then
                stop_combat_watch()
                return
            end
            local any_hostile, captured = false, false
            if slavery.state.capture_downed or slavery.state.capture_downed_beasts then
                any_hostile, captured = tick_cached_hostiles()
                if captured then slavery.save() end
            end
            local pac = guard_pacified_hauls()
            if not any_hostile and not pac then stop_combat_watch() end
        end, debug.traceback)
        if not ok then
            slavery.log_error('combat_watch', err)
            stop_combat_watch()
        end
    end)
end
