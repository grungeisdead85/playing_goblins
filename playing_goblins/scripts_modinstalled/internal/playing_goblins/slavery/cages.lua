--@ module = true
-- internal/playing_goblins/slavery/cages.lua
-- ==========================================
-- SLAVERY: CAGES, CHAINS AND COMBAT BREAK-OFF
-- ==========================================
-- Cages and dungeon zones, animal training assignments and the reversion
-- timer, release from cages and chains, taking weapons, kill orders,
-- dragging, activities and conflicts, and breaking off combat. Part of
-- slavery.lua (overview and file list there). Dungeon cages are detached
-- from their zone while a haul runs (snatching.lua header).
--
-- CAGES AND RELEASE (read from Dwarf Fortress.exe 53.17):
--   DF releases a caged unit itself. A built cage posts ReleasePet or
--   ReleaseLargeCreature for every occupant missing from its
--   assigned_units (cage vmethod 31, 0x1405806C0). The worker's job step
--   uncages the unit (0x14137F3D0: CONTAINED_IN_ITEM / CONTAINS_UNIT
--   refs, a JailReleased thought, the caged and trade flags, its path,
--   the reaction cache) and sets it down on the worker's own tile
--   (0x141392330). release_via_job() (the cage panel's Release) leaves it
--   to that job: off the cage's assignment, with the cage detached from
--   its dungeon zones as for a haul until the unit is out.
--   release_from_cage() puts the unit on the cage's tile
--   instead and skips DF's steps. Adults walk off fine, but an orphan
--   baby released that way (U7358, 2026-12-02) vanished from the map and
--   every list while staying alive. The cause is not pinned down, so a
--   snatched baby is kept caged until it grows (breaking.finish_enslave),
--   and so is a caged baby that is freed (breaking.free(),
--   state.caged_freed): a baby waits in the cage rather than risk
--   vanishing.
--   The red "Prisoner" on DF's cage sheet is DF's own label for a caged
--   unit of a foreign civ, not a PRISONER link (PG_Disassembly section 13).
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery = reqscript('internal/playing_goblins/slavery')

local function cage_item_of(b)
    for _, ci in ipairs(b.contained_items) do
        if df.item_cagest:is_instance(ci.item) then return ci.item end
    end
end

function cage_occupied(b)
    local it = cage_item_of(b)
    if not it then return true end
    for _, r in ipairs(it.general_refs) do
        if df.general_ref_contains_unitst:is_instance(r) then return true end
    end
    return false
end

function assigned_cage_of(unit_id)
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        for _, uid in ipairs(b.assigned_units) do
            if uid == unit_id then return b end
        end
    end
end

local function is_dungeon_zone(b)
    return df.building_civzonest:is_instance(b) and b.type == df.civzone_type.Dungeon
end

function is_in_dungeon(cage)
    if slavery.state.detached_cages[tostring(cage.id)] then return true end
    for _, r in ipairs(cage.relations) do
        if is_dungeon_zone(r) then return true end
    end
    return false
end

local function detach_dungeon_zones(cage)
    local key = tostring(cage.id)
    local zids = slavery.state.detached_cages[key] or {}
    local seen = {}
    for _, zid in ipairs(zids) do seen[zid] = true end
    for i = #cage.relations - 1, 0, -1 do
        local r = cage.relations[i]
        if is_dungeon_zone(r) then
            local zid = r.id
            cage.relations:erase(i)
            for j = #r.contained_buildings - 1, 0, -1 do
                if r.contained_buildings[j].id == cage.id then
                    r.contained_buildings:erase(j)
                end
            end
            if not seen[zid] then
                zids[#zids + 1] = zid
                seen[zid] = true
            end
        end
    end
    if #zids > 0 then
        slavery.state.detached_cages[key] = zids
    end
end

function reattach_dungeon_zones(cage_id)
    local key = tostring(cage_id)
    local zids = slavery.state.detached_cages[key]
    if not zids then return false end
    local cage = df.building.find(cage_id)
    if cage and df.building_cagest:is_instance(cage) then
        for _, zid in ipairs(zids) do
            local z = df.building.find(zid)
            if z and is_dungeon_zone(z) then
                local has_rel = false
                for _, r in ipairs(cage.relations) do
                    if r.id == zid then has_rel = true; break end
                end
                if not has_rel then cage.relations:insert('#', z) end
                local has_cb = false
                for _, b in ipairs(z.contained_buildings) do
                    if b.id == cage.id then has_cb = true; break end
                end
                if not has_cb then z.contained_buildings:insert('#', cage) end
            end
        end
    end
    slavery.state.detached_cages[key] = nil
    return true
end

function assign_to_cage(cage, unit_id)
    detach_dungeon_zones(cage)
    for _, uid in ipairs(cage.assigned_units) do
        if uid == unit_id then return end
    end
    cage.assigned_units:insert('#', unit_id)
end

function unassign_from_cages(unit_id)
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        local removed = false
        for i = #b.assigned_units - 1, 0, -1 do
            if b.assigned_units[i] == unit_id then
                b.assigned_units:erase(i)
                removed = true
            end
        end
        if removed then
            for i = #b.jobs - 1, 0, -1 do
                local j = b.jobs[i]
                if j and j.job_type == df.job_type.CageLargeCreature then
                    for _, r in ipairs(j.general_refs) do
                        if df.general_ref_unit_cageest:is_instance(r) and r.unit_id == unit_id then
                            pcall(dfhack.job.removeJob, j)
                            break
                        end
                    end
                end
            end
            if #b.assigned_units == 0 and slavery.state.detached_cages[tostring(b.id)] then
                reattach_dungeon_zones(b.id)
            end
        end
    end
end

function has_slave_master()
    local grp = df.historical_entity.find(df.global.plotinfo.group_id)
    if not grp then return false end
    local dm_pos_id = nil
    for _, p in ipairs(grp.positions.own) do
        if p.code == 'DUNGEON_MASTER' then
            dm_pos_id = p.id
            break
        end
    end
    if not dm_pos_id then return false end
    for _, asgn in ipairs(grp.positions.assignments) do
        if asgn.position_id == dm_pos_id and asgn.histfig >= 0 then
            for _, u in ipairs(dfhack.units.getCitizens(true)) do
                if u.hist_figure_id == asgn.histfig
                    and not dfhack.units.isDead(u)
                    and not u.flags1.caged
                    and not slavery.is_slave(u) then
                    return true
                end
            end
        end
    end
    return false
end

function has_dungeon_zone()
    for _, b in ipairs(df.global.world.buildings.all) do
        if is_dungeon_zone(b) then return true end
    end
    return false
end

local function is_training_zone(b)
    return df.building_civzonest:is_instance(b) and b.type == df.civzone_type.AnimalTraining
end

function has_animal_training_zone()
    for _, b in ipairs(df.global.world.buildings.all) do
        if is_training_zone(b) then return true end
    end
    return false
end

function is_trained_level(tl)
    return tl ~= nil
        and tl >= df.animal_training_level.SemiWild
        and tl <= df.animal_training_level.Domesticated
end

function get_revert_timer(u)
    if not u or not u.status or not u.status.misc_traits then return nil end
    local rwt = df.misc_trait_type.RevertWildTimer
    for _, mt in ipairs(u.status.misc_traits) do
        if mt.id == rwt then return mt.value end
    end
    return nil
end

function clear_revert_timer(u)
    if not u or not u.status or not u.status.misc_traits then return end
    local rwt = df.misc_trait_type.RevertWildTimer
    for i = #u.status.misc_traits - 1, 0, -1 do
        local mt = u.status.misc_traits[i]
        if mt.id == rwt then
            u.status.misc_traits:erase(i)
            pcall(function() mt:delete() end)
        end
    end
end

-- ---- HOSPITAL: HOLD THE REVERSION TIMER WHILE LAID UP ----
-- Trainers cannot reach a slave laid up in bed (DF pauses training while
-- should_not_move, measured 2026-12-01), so RevertWildTimer can run out on
-- the hospital bed (Tura, breaking.lua header). While she is laid up, keep at least
-- 3 days (3600 ticks) on the timer so a trainer can come once she is up.
-- rec.last_revert_timer follows the raise so update_slave_feelings() does
-- not read it as a training session.
-- Laid up = any of:
--   unconscious (counters.unconscious);
--   health.flags.should_not_move (DF's SHOULD_NOT_MOVE patient flag);
--   flags1.on_ground (DF's GROUNDED: lying down, conscious or not);
--   on DF's Rest job (REST: an injured unit lying in bed to heal).
-- RecoverWounded is not checked: that job (BEDCARRY) belongs to whoever
-- carries the patient. Units without the timer (Domesticated) are skipped.
local REVERT_FLOOR_IN_BED = 3600

function hold_revert_timer_in_bed(u, rec)
    if not u.status or not u.status.misc_traits then return end
    local j = u.job.current_job
    local laid_up = slavery.is_unconscious(u)
        or (u.health ~= nil and u.health.flags.should_not_move)
        or u.flags1.on_ground
        or (j ~= nil and j.job_type == df.job_type.Rest)
    if not laid_up then return end
    local rwt = df.misc_trait_type.RevertWildTimer
    for _, mt in ipairs(u.status.misc_traits) do
        if mt.id == rwt then
            if mt.value < REVERT_FLOOR_IN_BED then
                mt.value = REVERT_FLOOR_IN_BED
                if rec then rec.last_revert_timer = REVERT_FLOOR_IN_BED end
            end
            return
        end
    end
end

function ensure_training_assignment(unit_id)
    local tr = df.global.plotinfo.training.training_assignments
    local idx = #tr
    for i = 0, #tr - 1 do
        local aid = tr[i].animal_id
        if aid == unit_id then
            return false
        elseif aid > unit_id then
            idx = i
            break
        end
    end
    local ta = df.training_assignment:new()
    ta.animal_id = unit_id
    ta.trainer_id = -1
    ta.flags.any_trainer = true
    tr:insert(idx, ta)
    return true
end

function remove_training_assignment(unit_id)
    local tr = df.global.plotinfo.training.training_assignments
    local removed = false
    for i = #tr - 1, 0, -1 do
        if tr[i].animal_id == unit_id then
            local ta = tr[i]
            tr:erase(i)
            pcall(function() ta:delete() end)
            removed = true
        end
    end
    return removed
end

-- Nearest reachable empty built cage placed inside a Dungeon zone.
-- Second return value distinguishes 'unreachable' (submerged/unpathable) from 'no_cage'.
function find_free_cage(u, reserved)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil, 'unreachable' end
    local des = dfhack.maps.getTileFlags(ux, uy, uz)
    if des and (des.flow_size >= 4
        or (des.flow_size > 0 and des.liquid_type == df.tile_liquid.Magma)) then
        return nil, 'unreachable'
    end
    local upos = xyz2pos(ux, uy, uz)
    local best, best_d, any_empty = nil, nil, false
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        if (not reserved or not reserved[b.id])
            and b:getBuildStage() >= b:getMaxBuildStage()
            and #b.assigned_units == 0
            and not cage_occupied(b)
            and is_in_dungeon(b) then
            any_empty = true
            local cpos = xyz2pos(b.centerx, b.centery, b.z)
            if dfhack.maps.canWalkBetween(upos, cpos) then
                local d = (b.centerx - ux)^2 + (b.centery - uy)^2 + ((b.z - uz) * 3)^2
                if not best or d < best_d then
                    best, best_d = b, d
                end
            end
        end
    end
    if best then return best, nil end
    return nil, any_empty and 'unreachable' or 'no_cage'
end

-- Nil when u can be enslaved; otherwise reason code.
function enslave_block_reason(u)
    if not slavery.can_enslave(u) then return 'cannot_enslave' end
    if not has_slave_master() then return 'no_slave_master' end
    if not has_dungeon_zone() then return 'no_dungeon' end
    if not (u.flags1.tame and is_trained_level(u.training_level))
        and u.profession ~= df.profession.BABY
        and not has_animal_training_zone() then
        return 'no_training_zone'
    end
    return nil
end

-- Nil when u can be toggled for snatching; otherwise reason code.
function snatch_block_reason(u)
    if not u then return 'no_cage' end
    if slavery.get_snatch(u) then return nil end
    if not has_slave_master() then return 'no_slave_master' end
    if not has_dungeon_zone() then return 'no_dungeon' end
    if slavery.is_hostile(u) then return 'hostile' end
    if not assigned_cage_of(u.id) then
        local cage, fail = find_free_cage(u)
        if not cage then return fail or 'no_cage' end
    end
    return nil
end

function release_from_cage(u)
    local cage = dfhack.units.getContainer(u)
    local x, y, z
    if cage then
        x, y, z = dfhack.items.getPosition(cage)
        for i = #cage.general_refs - 1, 0, -1 do
            local r = cage.general_refs[i]
            if df.general_ref_contains_unitst:is_instance(r) and r.unit_id == u.id then
                cage.general_refs:erase(i)
                r:delete()
            end
        end
        pcall(function()
            local b = dfhack.items.getHolderBuilding(cage)
            if b and df.building_cagest:is_instance(b) then
                for i = #b.assigned_units - 1, 0, -1 do
                    if b.assigned_units[i] == u.id then b.assigned_units:erase(i) end
                end
            end
        end)
    end
    for i = #u.general_refs - 1, 0, -1 do
        local r = u.general_refs[i]
        if df.general_ref_contained_in_itemst:is_instance(r) then
            u.general_refs:erase(i)
            r:delete()
        end
    end
    u.flags1.caged = false
    if not x then x, y, z = dfhack.units.getPosition(u) end
    if x then dfhack.units.teleport(u, xyz2pos(x, y, z)) end
end

-- Release the way DF does it (header: CAGES AND RELEASE): off the cage's
-- assignment, so the built cage posts its own Release job and a worker sets
-- the unit down on the worker's tile. The cage is detached from its dungeon
-- zones first, as for a haul (snatching.lua header), and state.releasing
-- keeps it detached until the unit is out (poll() section 4, slavery.lua).
-- Unassign comes first: unassign_from_cages() re-attaches a detached cage
-- left with no assignment. Only a built cage posts the job.
function release_via_job(u)
    local item = dfhack.units.getContainer(u)
    local b = item and dfhack.items.getHolderBuilding(item)
    if not (b and df.building_cagest:is_instance(b)) then
        return false, 'Not in a built cage.'
    end
    unassign_from_cages(u.id)
    detach_dungeon_zones(b)
    slavery.state.releasing[tostring(u.id)] = b.id
    return true
end

function release_from_chain(u)
    for _, b in ipairs(df.global.world.buildings.other.CHAIN) do
        if b.chained == u then b.chained = nil end
        if b.assigned == u then b.assigned = nil end
    end
    u.flags1.chained = false
end

function strip_weapons(u)
    local x, y, z = dfhack.units.getPosition(u)
    if not x then return 0 end
    local pos = xyz2pos(x, y, z)
    local drop = {}
    for _, inv in ipairs(u.inventory) do
        local t = inv.item:getType()
        if inv.mode == df.inv_item_role_type.Weapon
            or t == df.item_type.WEAPON
            or t == df.item_type.SHIELD then
            drop[#drop + 1] = inv.item
        end
    end
    local n = 0
    for _, it in ipairs(drop) do
        if dfhack.items.moveToGround(it, pos) then n = n + 1 end
    end
    return n
end

local function erase_kill_order_list(orders, unit_id)
    for _, ord in ipairs(orders) do
        if df.squad_order_kill_listst:is_instance(ord) then
            for i = #ord.units - 1, 0, -1 do
                if ord.units[i] == unit_id then ord.units:erase(i) end
            end
        end
    end
end

function clear_kill_orders(unit_id)
    for _, sq in ipairs(df.global.world.squads.all) do
        erase_kill_order_list(sq.orders, unit_id)
        for _, pos in ipairs(sq.positions) do
            erase_kill_order_list(pos.orders, unit_id)
        end
    end
end

function flush_rel_map(u)
    if not u then return end
    local esc = df.global.world.enemy_status_cache
    local us = u.enemy.enemy_status_slot
    if not esc or us == nil or us < 0 then return end
    local rm = esc.rel_map
    local n = math.min(#rm - 1, #esc.slot_used - 1)
    for i = 0, n do
        if esc.slot_used[i] or i == us then
            rm[i][us].ur = -1
            rm[us][i].ur = -1
        end
    end
end

function unlink_dragger(u, drop_draggee)
    if not u or not u.relationship_ids then return end
    local did = u.relationship_ids.Dragger
    if did and did >= 0 then
        local d = df.unit.find(did)
        if d and d.relationship_ids and d.relationship_ids.Draggee == u.id then
            d.relationship_ids.Draggee = -1
            d.flags4.carrying_somebody = false
            flush_rel_map(d)
        end
        u.relationship_ids.Dragger = -1
    end
    if drop_draggee then
        local gid = u.relationship_ids.Draggee
        if gid and gid >= 0 then
            local g = df.unit.find(gid)
            if g and g.relationship_ids and g.relationship_ids.Dragger == u.id then
                g.relationship_ids.Dragger = -1
                flush_rel_map(g)
            end
            u.relationship_ids.Draggee = -1
            u.flags4.carrying_somebody = false
        end
    end
end

local function strip_unit_from_activity(aid, uid, hfid)
    local a = df.activity_entry.find(aid)
    if not a then return false end
    local hit = false
    for _, ev in ipairs(a.events) do
        if df.activity_event_conflictst:is_instance(ev) then
            for _, side in ipairs(ev.sides) do
                for i = #side.unit_ids - 1, 0, -1 do
                    if side.unit_ids[i] == uid then
                        side.unit_ids:erase(i)
                        hit = true
                    end
                end
                if hfid and hfid >= 0 then
                    for i = #side.histfig_ids - 1, 0, -1 do
                        if side.histfig_ids[i] == hfid then
                            side.histfig_ids:erase(i)
                            hit = true
                        end
                    end
                end
            end
        end
    end
    return hit
end

function remove_from_conflicts(u, extra_unit)
    if not u then return false end
    local uid, hfid = u.id, u.hist_figure_id
    local seen, removed = {}, false
    for i = #u.activities - 1, 0, -1 do
        local aid = u.activities[i]
        seen[aid] = true
        if strip_unit_from_activity(aid, uid, hfid) then
            u.activities:erase(i)
            removed = true
        end
    end
    if extra_unit and extra_unit.activities then
        for _, aid in ipairs(extra_unit.activities) do
            if not seen[aid] then
                seen[aid] = true
                if strip_unit_from_activity(aid, uid, hfid) then
                    removed = true
                end
            end
        end
    end
    u.enemy.combat_side_id = 0
    return removed
end

function disengage_attacker(a, u)
    if not a or not u then return end
    local uid = u.id
    if a.opponent and a.opponent.unit_id == uid then
        a.opponent.unit_id = -1
    end
    if a.relationship_ids and a.relationship_ids.LastAttacker == uid then
        a.relationship_ids.LastAttacker = -1
    end
    local aw = a.enemy and a.enemy.attack_awareness
    if aw and aw.unit_id then
        for i = 0, #aw.unit_id - 1 do
            if aw.unit_id[i] == uid then
                aw.unit_id[i] = -1
                aw.unit_mvid[i] = -1
            end
        end
    end
    for _, act in ipairs(a.actions) do
        if act.type == df.unit_action_type.Attack
            and act.data.attack.target_unit_id == uid then
            act.type = df.unit_action_type.None
            act.data.attack.target_unit_id = -1
        end
    end
    remove_from_conflicts(u, a)
    flush_rel_map(a)
end

function disengage_combat(u)
    if not u then return end
    local uid = u.id
    if u.opponent then u.opponent.unit_id = -1 end
    if u.relationship_ids then u.relationship_ids.LastAttacker = -1 end
    local aw = u.enemy and u.enemy.attack_awareness
    if aw and aw.unit_id then
        for i = 0, #aw.unit_id - 1 do
            aw.unit_id[i] = -1
            aw.unit_mvid[i] = -1
        end
    end
    for _, act in ipairs(u.actions) do
        if act.type == df.unit_action_type.Attack then
            act.type = df.unit_action_type.None
            act.data.attack.target_unit_id = -1
        end
    end
    remove_from_conflicts(u)
    for _, a in ipairs(df.global.world.units.active) do
        if a.id ~= uid and not dfhack.units.isDead(a) then
            local hit = (a.opponent and a.opponent.unit_id == uid)
                or (a.relationship_ids and a.relationship_ids.LastAttacker == uid)
            if not hit then
                local aaw = a.enemy and a.enemy.attack_awareness
                if aaw and aaw.unit_id then
                    for i = 0, #aaw.unit_id - 1 do
                        if aaw.unit_id[i] == uid then hit = true; break end
                    end
                end
                if not hit then
                    for _, act in ipairs(a.actions) do
                        if act.type == df.unit_action_type.Attack
                            and act.data.attack.target_unit_id == uid then
                            hit = true; break
                        end
                    end
                end
            end
            if hit then disengage_attacker(a, u) end
        end
    end
    flush_rel_map(u)
end

function clear_hostile_and_visitor_flags(u)
    u.flags1.marauder = false
    u.flags1.active_invader = false
    u.flags1.invader_origin = false
    u.flags1.invades = false
    u.flags1.hidden_ambusher = false
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags1.forest = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false
    u.flags2.resident = false
    u.invasion_id = -1
    flush_rel_map(u)
end

function detach_followers(u)
    for _, other in ipairs(df.global.world.units.active) do
        if other.following == u then other.following = nil end
    end
end

function has_labors(u)
    for _, enabled in ipairs(u.status.labors) do
        if enabled then return true end
    end
    return false
end
