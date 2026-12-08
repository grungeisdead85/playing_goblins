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
--   Requires a Slave Master, a Dungeon zone, and a reachable empty built
--   cage inside the dungeon (temporarily detached from Dungeon relations
--   during the haul so DF's CageLargeCreature job can run).
--   Manual snatching works on any living creature (except fort-owned tame
--   non-sapients). Auto combat-capture is split into two Standing Orders
--   switches: capture_downed (sapients, default ON) and
--   capture_downed_beasts (non-sapients >= size_cur 3000 / dog-sized,
--   default OFF; predators/bosses/large beasts >= 15000 require true
--   incapacitation: unconscious >= 250, paralysis >= 75, or webbed; the
--   thresholds tested in play, slavery.is_downed).
--   DF's animal-hauling labor enum is HAUL_ANIMALS (plural; singular
--   HAUL_ANIMAL is nil). Standing Orders switches (slaves_snatch,
--   beasts_snatch) pause HAUL_ANIMALS on excluded workers only while a
--   snatch is active and restore it once snatches clear.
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

function is_excluded_snatcher(w)
    if not w then return false end
    if not slavery.get_slaves_snatch() and slavery.is_slave(w) then return true end
    if not slavery.get_beasts_snatch() and not slavery.is_slave(w) and w.flags1.tame then return true end
    return false
end

function restore_suppressed_haul()
    if not HAUL_ANIMAL or not slavery.state.suppressed_haul then return false end
    local changed = false
    for uid_str in pairs(slavery.state.suppressed_haul) do
        local u = df.unit.find(tonumber(uid_str))
        if u and not dfhack.units.isDead(u) then
            u.status.labors[HAUL_ANIMAL] = true
        end
        slavery.state.suppressed_haul[uid_str] = nil
        changed = true
    end
    return changed
end

sync_snatch_haul_suppression = function()
    if not HAUL_ANIMAL or not slavery.goblin_fort then return false end
    local snatch_active = (next(slavery.state.snatch_marks) ~= nil)
    if not snatch_active or (slavery.get_slaves_snatch() and slavery.get_beasts_snatch()) then
        return restore_suppressed_haul()
    end
    local our_civ = df.global.plotinfo.civ_id
    local changed = false
    for _, u in ipairs(df.global.world.units.active) do
        if u.civ_id == our_civ and not dfhack.units.isDead(u) then
            local key = tostring(u.id)
            if is_excluded_snatcher(u) then
                if u.status.labors[HAUL_ANIMAL] then
                    u.status.labors[HAUL_ANIMAL] = false
                    slavery.state.suppressed_haul[key] = true
                    changed = true
                end
            elseif slavery.state.suppressed_haul[key] then
                u.status.labors[HAUL_ANIMAL] = true
                slavery.state.suppressed_haul[key] = nil
                changed = true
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
            if w and (w.id == unit_id or is_excluded_snatcher(w)) then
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

local function subdue_and_assign(u, cage, explicit)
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
    slavery.announce(slavery.unit_name(u) .. ' is incapacitated and marked for the dungeon.', COLOR_YELLOW)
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
    if reason == 'no_slave_master' then
        slavery.announce('Appoint a slave master to snatch prisoners.', COLOR_LIGHTRED)
        return false, 'Requires an appointed slave master.'
    elseif reason == 'no_dungeon' then
        slavery.announce('Designate a dungeon zone with built cages to snatch prisoners.', COLOR_LIGHTRED)
        return false, 'Requires a dungeon zone.'
    elseif reason == 'hostile' then
        return false, 'Target is hostile.'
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
                if won then
                    slavery.hold_baby(b)
                    if mother then
                        slavery.announce(('%s tore %s from %s.'):format(slavery.unit_name(snatcher),
                            slavery.unit_name(b), slavery.unit_name(mother)), COLOR_YELLOW)
                    end
                else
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
    -- Downed past doubt: a lasting knockout, any web, paralysis 75+ (the
    -- thresholds tested in play, slavery.is_downed), or a sapient in extreme pain.
    if (u.counters.unconscious or 0) >= 250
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
    if not cages.has_slave_master() or not cages.has_dungeon_zone() then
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
    if not cages.has_slave_master() or not cages.has_dungeon_zone() then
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
