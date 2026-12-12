--@ module = true
-- internal/playing_goblins/slavery/duty.lua
-- ==========================================
-- SLAVERY: WAR AND HUNTING SLAVE DUTY
-- ==========================================
-- War and hunting slaves follow their handler: civilian labors are paused
-- while the handler fights, hunts or marches, and stale training jobs are
-- cancelled. Their gear is in uniforms.lua. Part of slavery.lua (overview
-- and file list there).
--
-- WAR / HUNTING SLAVE DUTY (measured 2026-12-02):
--   Clearing civilian labors on combat slaves keeps them following their
--   assigned handler (u.following) while still running PickupEquipment,
--   Eat, Drink, Sleep, and Rest natively (verified 2026-12-02).
--   enforce_combat_slave_duty() pauses non-HUNT civilian labors (with a
--   1-day stand-down hold) while the handler is in combat, hunting, or
--   on a squad order, or while a trainer is leading the slave, safely
--   preserving construction sites and workshop orders.
--   sync_combat_train_jobs() cancels any stale in-flight TrainAnimal job
--   on the tick train_war/train_hunting is toggled so it can't finish
--   first and clear the player's selection.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery   = reqscript('internal/playing_goblins/slavery')
local feelings  = reqscript('internal/playing_goblins/slavery/feelings')
local snatching = reqscript('internal/playing_goblins/slavery/snatching')
local training  = reqscript('internal/playing_goblins/slavery/training')

-- Runtime caches, keyed by unit id: reset() clears them all when the mod
-- stops, forget() one unit's when it becomes a slave or stops being one.
local combat_train_want = {}
local combat_duty_cd    = {}
local deploy_hold_until = {}

-- Called by slavery.stop().
function reset()
    combat_train_want = {}
    combat_duty_cd = {}
    deploy_hold_until = {}
end

-- Called by feelings.clear_slave_runtime_mood().
function forget(uid)
    combat_train_want[uid] = nil
    combat_duty_cd[uid] = nil
    deploy_hold_until[uid] = nil
end

local COMBAT_SLAVE_KEEP_JOBS = {}
for _, name in ipairs({
    'PickupEquipment', 'Eat', 'Drink', 'DrinkItem', 'DrinkBlood', 'Sleep',
    'Rest', 'RecoverWounded', 'CleanSelf', 'SeekInfant',
    'TrainAnimal', 'TrainWarAnimal', 'TrainHuntingAnimal',
}) do
    if df.job_type[name] ~= nil then
        COMBAT_SLAVE_KEEP_JOBS[df.job_type[name]] = true
    end
end

restore_deployed_labors_for = function(u, key)
    local saved = slavery.state.deployed_labors[key]
    if not saved then return false end
    if u and not dfhack.units.isDead(u) then
        local block_haul = snatching.HAUL_ANIMAL and (next(slavery.state.snatch_marks) ~= nil)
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
    slavery.state.deployed_labors[key] = nil
    return true
end

function restore_all_deployed_labors()
    if not slavery.state.deployed_labors then return false end
    local changed = false
    for key in pairs(slavery.state.deployed_labors) do
        local u = df.unit.find(tonumber(key))
        if restore_deployed_labors_for(u, key) then changed = true end
    end
    return changed
end

local function is_training_order(ord)
    if not ord then return false end
    if df.squad_order_trainst and df.squad_order_trainst:is_instance(ord) then
        return true
    end
    local ok, ot = pcall(function() return ord:getType() end)
    return ok and ot == df.squad_order_type.TRAIN
end

function is_handler_deployed(fol)
    if not fol or dfhack.units.isDead(fol) or fol.flags1.caged then return false end
    if (fol.opponent and fol.opponent.unit_id or -1) >= 0 then return true end
    local fj = fol.job.current_job
    if fj and fj.job_type == df.job_type.Hunt then return true end
    local sq_id = fol.military and fol.military.squad_id or -1
    if sq_id >= 0 then
        local sq = df.squad.find(sq_id)
        if sq then
            local has_combat_order = false
            pcall(function()
                for _, ord in ipairs(sq.orders) do
                    if not is_training_order(ord) then has_combat_order = true; return end
                end
            end)
            if has_combat_order then return true end
            local pos_idx = fol.military.squad_position
            if pos_idx >= 0 and pos_idx < #sq.positions then
                pcall(function()
                    for _, ord in ipairs(sq.positions[pos_idx].orders) do
                        if not is_training_order(ord) then has_combat_order = true; return end
                    end
                end)
                if has_combat_order then return true end
            end
        end
    end
    return false
end

local DEPLOY_HOLD_TICKS = 1200

local function is_train_job_type(jt)
    return jt == df.job_type.TrainAnimal
        or jt == df.job_type.TrainWarAnimal
        or jt == df.job_type.TrainHuntingAnimal
end

local function unit_leading_training(fol)
    if not fol or dfhack.units.isDead(fol) then return false end
    local fj = fol.job.current_job
    return fj ~= nil and is_train_job_type(fj.job_type)
end

local function cancel_basic_train_job_for(uid)
    local lk = df.global.world.jobs.list.next
    while lk do
        local j = lk.item
        lk = lk.next
        if j and j.job_type == df.job_type.TrainAnimal then
            for _, r in ipairs(j.general_refs) do
                if r:getType() ~= df.general_ref_type.UNIT_WORKER then
                    local ok, vid = pcall(function() return r.unit_id end)
                    if ok and vid == uid then
                        pcall(dfhack.job.removeJob, j)
                        return true
                    end
                end
            end
        end
    end
    return false
end

function effective_combat_handler(u)
    local fol = u.following
    if fol and not dfhack.units.isDead(fol) and not unit_leading_training(fol) then
        return fol
    end
    local pid = u.relationship_ids and u.relationship_ids.PetOwner or -1
    if pid >= 0 then
        local owner = df.unit.find(pid)
        if owner and not dfhack.units.isDead(owner) and not owner.flags1.caged then
            return owner
        end
    end
    return nil
end

local function is_protected_building_job(j)
    if not j then return false end
    local jt = j.job_type
    return jt == df.job_type.ConstructBuilding
        or jt == df.job_type.DestroyBuilding
        or jt == df.job_type.PullLever
        or jt == df.job_type.CageLargeCreature
end

local function is_hauling_item(u)
    local r_haul = df.inv_item_role_type.Hauled
    for _, inv in ipairs(u.inventory) do
        if inv.mode == r_haul then return true end
    end
    return false
end

-- Safely detaches a slave from a non-essential job without destroying
-- construction sites or deleting queued workshop orders. Returns true when
-- the slave is clear to have civilian labors paused (or start training).
function release_slave_job(u, j, keep_hunt)
    if not j then return true end
    if COMBAT_SLAVE_KEEP_JOBS[j.job_type] then return true end
    if keep_hunt and j.job_type == df.job_type.Hunt then return true end
    if is_protected_building_job(j) then return false end
    local ok_h, holder = pcall(dfhack.job.getHolder, j)
    if ok_h and holder ~= nil then
        if is_hauling_item(u) then return false end
        local ok_r, detached = pcall(dfhack.job.removeWorker, j, 0)
        return ok_r and detached == true
    end
    pcall(dfhack.job.removeJob, j)
    return true
end

function enforce_combat_slave_duty(u)
    local key = tostring(u.id)
    if slavery.is_slave(u) and u.status.labors[df.unit_labor.ANIMALTRAIN] then
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    local is_combat = (u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER)
    local now = slavery.now_ticks()
    local handler, self_fighting, active_now, deployed = nil, false, false, false

    if is_combat and not slavery.state.snatch_marks[key] then
        handler = effective_combat_handler(u)
        local opp_id = (u.opponent and u.opponent.unit_id) or -1
        self_fighting = opp_id >= 0 and not training.is_sparring_with(u, opp_id)
        active_now = self_fighting or is_handler_deployed(handler)
        if active_now then
            deploy_hold_until[u.id] = now + DEPLOY_HOLD_TICKS
        end
        deployed = active_now or (now < (deploy_hold_until[u.id] or 0))
        if deployed and training.is_training(u) then
            training.leave_training(u)
        end
    else
        deploy_hold_until[u.id] = nil
    end

    -- If a basic TrainAnimal pass hijacked u.following while the handler
    -- deployed, drop that maintenance pass and reattach to the handler.
    if deployed and handler and u.following ~= handler and unit_leading_training(u.following) then
        local fj = u.following.job.current_job
        if fj and fj.job_type == df.job_type.TrainAnimal then
            cancel_basic_train_job_for(u.id)
            u.following = handler
        end
    end

    local being_trained = unit_leading_training(u.following)
    if being_trained and training.is_training(u) then
        training.leave_training(u)
    end
    local hunt_labor = df.unit_labor.HUNT
    local changed = false

    if deployed or being_trained then
        local fol_hunt = handler and handler.job.current_job
            and handler.job.current_job.job_type == df.job_type.Hunt
        local keep_hunt = deployed and fol_hunt and (u.status.labors[hunt_labor] and true or false)
        if release_slave_job(u, u.job.current_job, keep_hunt) then
            local boosted = slavery.state.boosted_haul and slavery.state.boosted_haul[key]
            if boosted then slavery.state.boosted_haul[key] = nil end
            if not slavery.state.deployed_labors[key] then
                local saved = {}
                for i = 0, #u.status.labors - 1 do
                    if i ~= hunt_labor and u.status.labors[i] then
                        if not (boosted and i == snatching.HAUL_ANIMAL) then
                            saved[#saved + 1] = i
                        end
                        u.status.labors[i] = false
                    end
                end
                slavery.state.deployed_labors[key] = saved
                changed = true
            else
                for i = 0, #u.status.labors - 1 do
                    if i ~= hunt_labor and u.status.labors[i] then
                        u.status.labors[i] = false
                    end
                end
            end
        end
        if deployed and active_now and slavery.is_slave(u) and now >= (combat_duty_cd[u.id] or 0) then
            local fol_opp = handler and (handler.opponent and handler.opponent.unit_id or -1) >= 0
            local fol_hunt = handler and handler.job.current_job
                and handler.job.current_job.job_type == df.job_type.Hunt
            if self_fighting or fol_opp then
                local st, cap = feelings.scale_slave_stress(u, 1500, 24000)
                feelings.add_emotion(u, 'FEAR', 'Attacked', st, cap, 1)
                combat_duty_cd[u.id] = now + 3600
            elseif fol_hunt then
                local st, cap = feelings.scale_slave_stress(u, 1100, 22000)
                feelings.add_emotion(u, 'RESENTMENT', 'Trauma', st, cap, 0)
                combat_duty_cd[u.id] = now + 3600
            end
        end
    else
        deploy_hold_until[u.id] = nil
        if restore_deployed_labors_for(u, key) then changed = true end
    end
    return changed
end

local function has_combat_train_flag(flags)
    local hit = false
    pcall(function()
        for k, v in pairs(flags) do
            if v == true then
                local ks = tostring(k)
                if ks == 'train_war' or ks:find('hunt', 1, true) then
                    hit = true
                    return
                end
            end
        end
    end)
    return hit
end

function sync_combat_train_jobs()
    local want = {}
    local tr = df.global.plotinfo.training.training_assignments
    for _, a in ipairs(tr) do
        if (slavery.state.slaves[tostring(a.animal_id)]
            or slavery.is_work_beast(df.unit.find(a.animal_id)))
            and has_combat_train_flag(a.flags) then
            want[a.animal_id] = true
        end
    end
    local newly_flagged = nil
    for uid in pairs(want) do
        if not combat_train_want[uid] then
            newly_flagged = newly_flagged or {}
            newly_flagged[uid] = true
        end
    end
    combat_train_want = want
    if not newly_flagged then return end
    local lk = df.global.world.jobs.list.next
    while lk do
        local j = lk.item
        lk = lk.next
        if j and j.job_type == df.job_type.TrainAnimal then
            local target_uid = nil
            for _, r in ipairs(j.general_refs) do
                if r:getType() ~= df.general_ref_type.UNIT_WORKER then
                    local ok, vid = pcall(function() return r.unit_id end)
                    if ok and vid and newly_flagged[vid] then
                        target_uid = vid
                        break
                    end
                end
            end
            if target_uid then
                pcall(dfhack.job.removeJob, j)
            end
        end
    end
end
