--@ module = true
-- internal/playing_goblins/slavery/feelings.lua
-- ==========================================
-- SLAVERY: THOUGHTS, EMOTIONS AND STRESS
-- ==========================================
-- Slave stress weighted by training level, the mod's thoughts for breaking,
-- snatching, enslaving and freeing, slave feelings each poll, and goblin
-- cruelty. Part of slavery.lua (overview and file list there).
--
-- EVENT-DRIVEN PSYCHOLOGY (measured 2026-12-01/12-02):
--   No background misery timer. Real negative DF thoughts (where
--   emotion_type.attrs[t].divider > 0) are amplified by training_level
--   (1.25x for fort-born Domesticated up to 2.40x for SemiWild), paired
--   with varied vanilla unit_thought_type reactions for breaking rounds,
--   re-training, adoption, gelding, war/hunting training, slave snatching,
--   slaughter witnessing, and passing goblin cruelty (plus neutralizing
--   waterfall bliss for goblins).
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery  = reqscript('internal/playing_goblins/slavery')
local cages    = reqscript('internal/playing_goblins/slavery/cages')
local duty     = reqscript('internal/playing_goblins/slavery/duty')
local uniforms = reqscript('internal/playing_goblins/slavery/uniforms')

-- Tunables, and runtime caches that reset() clears when the mod stops.
local FEAR_RADIUS       = 14
local CRUEL_FLOOR       = -35000
local caged_gloat_cd    = {}
local torment_cd        = {}
local victim_torment_cd = {}
local slave_emo_cursor  = {}
local own_injected_emos = {}

-- Called by slavery.stop().
function reset()
    caged_gloat_cd = {}
    torment_cd = {}
    victim_torment_cd = {}
    slave_emo_cursor = {}
    own_injected_emos = {}
end

local function is_goblin_unit(u)
    if not u then return false end
    local cr = df.global.world.raws.creatures.all[u.race]
    return cr ~= nil and cr.creature_id == 'GOBLIN'
end

local function is_elf_unit(u)
    if not u then return false end
    local cr = df.global.world.raws.creatures.all[u.race]
    return cr ~= nil and cr.creature_id == 'ELF'
end

function is_gelded(u)
    local ok, v = pcall(function() return u.flags3.gelded end)
    return ok and v == true
end

-- Stress multiplier by training_level: even fort-born Domesticated slaves feel
-- captivity harder than free citizens (1.25x), scaling up to SemiWild (2.40x).
local function slave_stress_mult(u)
    local dom = df.animal_training_level.Domesticated
    local tl = (u and u.training_level) or dom
    if tl < 0 or tl > dom then tl = 0 end
    local gap = dom - tl
    return 1.25 + gap * 0.165, gap
end

function scale_slave_stress(u, base, base_cap)
    local mult, gap = slave_stress_mult(u)
    local stress = math.floor(base * mult + 0.5)
    local cap = base_cap and (base_cap + gap * 5000) or nil
    return stress, cap
end

local function emotion_divider(etype)
    if etype == nil or etype < 0 then return 0 end
    local ok, div = pcall(function() return df.emotion_type.attrs[etype].divider end)
    return (ok and type(div) == 'number') and div or 0
end

function clear_slave_runtime_mood(uid)
    slave_emo_cursor[uid] = nil
    own_injected_emos[uid] = nil
    victim_torment_cd[uid] = nil
    uniforms.forget(uid)
    duty.forget(uid)
end

function add_emotion(u, emo_name, thought_name, stress_delta, stress_limit, sev, subthought)
    if not u or dfhack.units.isDead(u) then return false end
    local soul = u.status and u.status.current_soul
    local p = soul and soul.personality
    if not p then return false end
    local et = df.emotion_type[emo_name]
    local tt = df.unit_thought_type[thought_name]
    if et == nil or tt == nil then return false end
    local yr, yt = df.global.cur_year, df.global.cur_year_tick
    pcall(function()
        p.emotions:insert('#', {
            new = true,
            type = et,
            strength = 0,
            relative_strength = 0,
            thought = tt,
            subthought = subthought ~= nil and subthought or -1,
            severity = sev or 0,
            year = yr,
            year_tick = yt,
        })
        if slavery.is_slave(u) then
            local q = own_injected_emos[u.id]
            if not q then q = {}; own_injected_emos[u.id] = q end
            q[#q + 1] = { abs = yr * slavery.TICKS_PER_YEAR + yt, et = et, tt = tt }
        end
        if stress_delta and stress_delta ~= 0 then
            if stress_delta > 0 then
                if not stress_limit or p.stress < stress_limit then
                    local next_s = p.stress + stress_delta
                    if stress_limit and next_s > stress_limit then next_s = stress_limit end
                    p.stress = next_s
                end
            else
                if not stress_limit or p.stress > stress_limit then
                    local next_s = p.stress + stress_delta
                    if stress_limit and next_s < stress_limit then next_s = stress_limit end
                    p.stress = next_s
                end
            end
        end
    end)
    return true
end

local function consume_own_emotion(uid, abs_t, et, tt)
    local q = own_injected_emos[uid]
    if not q or #q == 0 then return false end
    for i = 1, #q do
        local item = q[i]
        if item.abs == abs_t and item.et == et and item.tt == tt then
            table.remove(q, i)
            return true
        end
    end
    return false
end

-- Amplifies genuine negative DF thoughts (bad sleep, rain, wounds, hauling
-- corpses, tattered clothes, etc.) weighted by training_level. Skips thoughts
-- we injected ourselves so nothing is double-counted.
local function amplify_real_negative_thoughts(u)
    local soul = u.status and u.status.current_soul
    local p = soul and soul.personality
    if not p then return end
    local emos = p.emotions
    local n = #emos
    local cur = slave_emo_cursor[u.id]

    if n == 0 then
        if not cur then
            slave_emo_cursor[u.id] = { abs = slavery.now_ticks(), count_at_abs = 0 }
            own_injected_emos[u.id] = nil
        end
        return
    end

    local last = emos[n - 1]
    local newest_abs = last.year * slavery.TICKS_PER_YEAR + last.year_tick
    local newest_count = 0
    for i = n - 1, 0, -1 do
        local e = emos[i]
        if e.year * slavery.TICKS_PER_YEAR + e.year_tick == newest_abs then
            newest_count = newest_count + 1
        else
            break
        end
    end

    -- Silent initialization on first sight (load or fresh enslavement).
    if not cur then
        slave_emo_cursor[u.id] = { abs = newest_abs, count_at_abs = newest_count }
        own_injected_emos[u.id] = nil
        return
    end

    if newest_abs < cur.abs or (newest_abs == cur.abs and newest_count <= cur.count_at_abs) then
        return
    end

    local mult, gap = slave_stress_mult(u)
    local extra_factor = mult - 1.0
    local extra_total = 0
    local same_tick_seen = 0

    for i = n - 1, 0, -1 do
        local e = emos[i]
        local e_abs = e.year * slavery.TICKS_PER_YEAR + e.year_tick
        if e_abs < cur.abs then break end
        local is_new = (e_abs > cur.abs)
        if not is_new then
            same_tick_seen = same_tick_seen + 1
            if same_tick_seen > (newest_count - cur.count_at_abs) then break end
            is_new = true
        end
        if is_new and not consume_own_emotion(u.id, e_abs, e.type, e.thought) then
            local div = emotion_divider(e.type)
            if div > 0 then
                local base = (div <= 1 and 900) or (div <= 2 and 550) or (div <= 4 and 320) or 160
                extra_total = extra_total + math.floor(base * extra_factor + 0.5)
            end
        end
    end

    slave_emo_cursor[u.id] = { abs = newest_abs, count_at_abs = newest_count }
    local q = own_injected_emos[u.id]
    if q then
        for i = #q, 1, -1 do
            if q[i].abs < newest_abs then table.remove(q, i) end
        end
    end

    local cap = 35000 + gap * 7000
    if extra_total > 0 and p.stress < cap then
        p.stress = math.min(cap, p.stress + extra_total)
    end
end

local function nearby_witnesses(x, y, z, radius, exclude_id)
    local out = {}
    if not x then return out end
    local our_civ = df.global.plotinfo.civ_id
    for _, w in ipairs(df.global.world.units.active) do
        if w.id ~= exclude_id and w.civ_id == our_civ
            and not dfhack.units.isDead(w) and not w.flags1.caged
            and not slavery.is_unconscious(w) and w.profession ~= df.profession.BABY
            and slavery.is_living_sapient(w) then
            local wx, wy, wz = dfhack.units.getPosition(w)
            if wx and math.abs(wz - z) <= 1
                and math.max(math.abs(wx - x), math.abs(wy - y)) <= radius then
                out[#out + 1] = w
            end
        end
    end
    return out
end

function find_nearby_trainer(u)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil end
    local our_civ = df.global.plotinfo.civ_id
    local best, best_score = nil, nil
    for _, c in ipairs(df.global.world.units.active) do
        if c.id ~= u.id and c.civ_id == our_civ and not dfhack.units.isDead(c)
            and not c.flags1.caged and not slavery.is_slave(c)
            and not slavery.is_unconscious(c) and c.profession ~= df.profession.BABY then
            local cx, cy, cz = dfhack.units.getPosition(c)
            if cx and math.abs(cz - uz) <= 1 then
                local d = math.max(math.abs(cx - ux), math.abs(cy - uy))
                if d <= 6 then
                    local is_tr = c.status.labors[df.unit_labor.ANIMALTRAIN] and 0 or 10
                    local gob_pen = is_goblin_unit(c) and 0 or 2
                    local score = is_tr + gob_pen + d
                    if not best_score or score < best_score then
                        best, best_score = c, score
                    end
                end
            end
        end
    end
    return best
end

function feel_own_goblin_snatched(u)
    if not u or not is_goblin_unit(u) then return end
    add_emotion(u, 'FEAR', 'Jailed', 2500, 18000, 1)
    local x, y, z = dfhack.units.getPosition(u)
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if not slavery.is_slave(w) and is_goblin_unit(w) then
            add_emotion(w, 'UNEASINESS', 'NearCaged', 400, 6000, 0, u.race)
        end
    end
end

function feel_slave_snatched_victim(snatcher, victim)
    if not snatcher or not victim or not slavery.is_slave(snatcher) then return end
    if not slavery.is_living_sapient(victim) then return end
    local srec = slavery.state.slaves[tostring(snatcher.id)]
    local same_kind = (snatcher.race == victim.race)
        or (srec and srec.orig_civ and srec.orig_civ >= 0 and srec.orig_civ == victim.civ_id)
    -- Abducted renders "after abducting somebody" (verified 2026-12-02): fits the snatcher.
    if same_kind then
        local st, cap = scale_slave_stress(snatcher, 2200, 24000)
        add_emotion(snatcher, 'HORROR', 'Abducted', st, cap, 2)
    else
        local st, cap = scale_slave_stress(snatcher, 1300, 20000)
        add_emotion(snatcher, 'MISERY', 'Abducted', st, cap, 1)
    end
end

function feel_enslaved(u, orig_civ)
    local our_civ = df.global.plotinfo.civ_id
    local st1, cap1 = scale_slave_stress(u, 2400, 20000)
    add_emotion(u, 'MISERY', 'Jailed', st1, cap1, 1)
    local is_gob = is_goblin_unit(u)
    local is_elf = is_elf_unit(u)
    local own_goblin = is_gob and orig_civ == our_civ
    local x, y, z = dfhack.units.getPosition(u)
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if slavery.is_slave(w) then
            if not is_goblin_unit(w) then
                local ws, wcap = scale_slave_stress(w, 1200, 18000)
                add_emotion(w, 'FEAR', 'NearCaged', ws, wcap, 1, u.race)
            elseif own_goblin then
                local ws, wcap = scale_slave_stress(w, 450, 16000)
                add_emotion(w, 'UNEASINESS', 'NearCaged', ws, wcap, 0, u.race)
            end
        elseif is_goblin_unit(w) then
            if own_goblin then
                add_emotion(w, 'UNEASINESS', 'NearCaged', 500, 6000, 0, u.race)
            elseif not is_gob then
                add_emotion(w, is_elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'NearCagedHated',
                    is_elf and -2800 or -1800, CRUEL_FLOOR, is_elf and 2 or 1, u.race)
            end
        end
    end
end

function feel_freed(u)
    add_emotion(u, 'RELIEF', 'JailReleased', -6000, nil, 1)
end

local function gloat_over_slave_misery(u, radius, base_relief, elf_relief, emo, elf_emo, sev, thought_name)
    if is_goblin_unit(u) then return end
    local is_elf = is_elf_unit(u)
    local relief = is_elf and elf_relief or base_relief
    local em = is_elf and elf_emo or emo
    local th = thought_name or 'NearCagedHated'
    local sub = (th == 'NearCagedHated') and u.race or -1
    local x, y, z = dfhack.units.getPosition(u)
    local seen = {}
    for _, w in ipairs(nearby_witnesses(x, y, z, radius, u.id)) do
        if not slavery.is_slave(w) and is_goblin_unit(w) then
            add_emotion(w, em, th, -relief, CRUEL_FLOOR, sev or 1, sub)
            seen[w.id] = true
        end
    end
    local owner_id = u.relationship_ids and u.relationship_ids.PetOwner or -1
    if owner_id >= 0 and not seen[owner_id] then
        local o = df.unit.find(owner_id)
        if o and not dfhack.units.isDead(o) and not o.flags1.caged
            and not slavery.is_slave(o) and is_goblin_unit(o) then
            add_emotion(o, em, th, -relief, CRUEL_FLOOR, sev or 1, sub)
        end
    end
end

function update_slave_feelings(u, rec)
    if u.profession == df.profession.BABY then return false end
    local changed = false

    -- 1. Amplify real DF negative thoughts weighted by training_level.
    amplify_real_negative_thoughts(u)

    -- 2. Re-breaking / training maintenance session completed on an uncaged first-gen slave.
    local cur_rwt = cages.get_revert_timer(u)
    if cur_rwt ~= nil then
        if rec.last_revert_timer == nil then
            rec.last_revert_timer = cur_rwt
            changed = true
        elseif cur_rwt > rec.last_revert_timer + 1000 then
            rec.last_revert_timer = cur_rwt
            local st1, cap1 = scale_slave_stress(u, 1300, 22000)
            local sev = (u.training_level <= df.animal_training_level.Trained) and 1 or 0
            local pick = math.random(1, 3)
            local emo = (pick == 1) and 'RESENTMENT' or ((pick == 2) and 'FEAR' or 'ANGER')
            local th  = (pick == 2) and 'Trauma' or 'GotBeaten'
            add_emotion(u, emo, th, st1, cap1, sev)
            local trainer = find_nearby_trainer(u)
            if trainer and not slavery.is_slave(trainer) and is_goblin_unit(trainer)
                and not is_goblin_unit(u) then
                local elf = is_elf_unit(u)
                local owns = u.relationship_ids and u.relationship_ids.PetOwner == trainer.id
                local gth = (owns and math.random(1, 2) == 1) and 'InteractPet' or 'GaveBeating'
                add_emotion(trainer, elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', gth,
                    elf and -1800 or -1200, CRUEL_FLOOR, elf and 1 or 0)
            end
            changed = true
        elseif cur_rwt < rec.last_revert_timer then
            rec.last_revert_timer = cur_rwt
        end
    end

    -- 3. Gelding check (initialize silently for pre-existing saves).
    local geld = is_gelded(u)
    if rec.gelded == nil then
        rec.gelded = geld
        changed = true
    elseif geld and not rec.gelded then
        rec.gelded = true
        local st1, cap1 = scale_slave_stress(u, 2400, 26000)
        local st2, cap2 = scale_slave_stress(u, 1600, 26000)
        add_emotion(u, 'ANGER', 'Trauma', st1, cap1, 2)
        add_emotion(u, 'MISERY', 'Trauma', st2, cap2, 1)
        gloat_over_slave_misery(u, FEAR_RADIUS, 1600, 2600, 'AMUSEMENT', 'GRIM_SATISFACTION', 1)
        changed = true
    end

    -- 4. War / Hunting training check.
    if rec.trained_prof == nil then
        rec.trained_prof = u.profession
        changed = true
    elseif u.profession ~= rec.trained_prof then
        rec.trained_prof = u.profession
        if u.profession == df.profession.TRAINED_WAR
            or u.profession == df.profession.TRAINED_HUNTER then
            local st1, cap1 = scale_slave_stress(u, 1800, 22000)
            add_emotion(u, 'FEAR', 'Trauma', st1, cap1, 1)
            gloat_over_slave_misery(u, FEAR_RADIUS, 1100, 1800, 'GRIM_SATISFACTION', 'AMUSEMENT', 1, 'GaveBeating')
        end
        changed = true
    end

    return changed
end

-- Replaces waterfall mist bliss for goblins with cruelty near caged non-goblins
-- and active intimidation/torment of passing non-goblin slaves.
function poll_goblin_cruelty()
    local wf_thought  = df.unit_thought_type.Waterfall
    local indifferent = df.emotion_type.ANYTHING
    local empathy     = df.emotion_type.EMPATHY
    local amusement   = df.emotion_type.AMUSEMENT
    local now = slavery.now_ticks()
    local caged, loose_slaves = {}, {}
    for _, u in ipairs(df.global.world.units.active) do
        if not is_goblin_unit(u) and slavery.is_living_sapient(u) then
            local x, y, z = dfhack.units.getPosition(u)
            if x then
                if u.flags1.caged then
                    caged[#caged + 1] = { x = x, y = y, z = z, race = u.race, elf = is_elf_unit(u) }
                elseif slavery.is_slave(u) and not slavery.is_unconscious(u)
                    and u.profession ~= df.profession.BABY
                    and now >= (victim_torment_cd[u.id] or 0) then
                    loose_slaves[#loose_slaves + 1] = { u = u, x = x, y = y, z = z, elf = is_elf_unit(u) }
                end
            end
        end
    end

    local our_civ = df.global.plotinfo.civ_id
    for _, c in ipairs(df.global.world.units.active) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and not c.flags1.caged
            and not slavery.is_slave(c) and is_goblin_unit(c)
            and c.profession ~= df.profession.BABY then
            local soul = c.status and c.status.current_soul
            local p = soul and soul.personality
            if p then
                for i = #p.emotions - 1, math.max(0, #p.emotions - 12), -1 do
                    local e = p.emotions[i]
                    if e then
                        if wf_thought ~= nil and indifferent ~= nil
                            and e.thought == wf_thought and e.type ~= indifferent then
                            e.type = indifferent
                            e.severity = 0
                            p.stress = p.stress + 600
                        elseif empathy ~= nil and amusement ~= nil and e.type == empathy then
                            -- Goblins find others' complaints and problems amusing, not sympathetic.
                            e.type = amusement
                        end
                    end
                end
            end
            if not slavery.is_unconscious(c) then
                local cx, cy, cz = dfhack.units.getPosition(c)
                if cx then
                    if #caged > 0 and now >= (caged_gloat_cd[c.id] or 0) then
                        local best_cg = nil
                        for _, cg in ipairs(caged) do
                            if cg.z == cz and math.max(math.abs(cg.x - cx), math.abs(cg.y - cy)) <= 6 then
                                if not best_cg or (cg.elf and not best_cg.elf) then
                                    best_cg = cg
                                    if cg.elf then break end
                                end
                            end
                        end
                        if best_cg then
                            local em = best_cg.elf and 'GRIM_SATISFACTION'
                                or ((math.random(1, 2) == 1) and 'GRIM_SATISFACTION' or 'AMUSEMENT')
                            add_emotion(c, em, 'NearCagedHated',
                                best_cg.elf and -1600 or -1000, CRUEL_FLOOR, best_cg.elf and 1 or 0, best_cg.race)
                            caged_gloat_cd[c.id] = now + math.random(3600, 6000)
                        end
                    end
                    if #loose_slaves > 0 and now >= (torment_cd[c.id] or 0) then
                        local target = nil
                        for _, sl in ipairs(loose_slaves) do
                            if sl.z == cz and now >= (victim_torment_cd[sl.u.id] or 0)
                                and math.max(math.abs(sl.x - cx), math.abs(sl.y - cy)) <= 3 then
                                if not target or (sl.elf and not target.elf) then
                                    target = sl
                                    if sl.elf then break end
                                end
                            end
                        end
                        if target then
                            local cruelty = 65
                            if p then
                                local ok, v = pcall(function() return p.traits.CRUELTY end)
                                if ok and type(v) == 'number' then cruelty = v end
                            end
                            local chance = math.min(0.55, (cruelty / 280) + (target.elf and 0.10 or 0))
                            if math.random() < chance then
                                local su = target.u
                                local st, cap = scale_slave_stress(su, 450, 20000)
                                local sev = (su.training_level <= df.animal_training_level.Trained) and 1 or 0
                                -- Strictly screenshot-verified vanilla thoughts (2026-12-02).
                                -- Only emit InteractPet if this goblin actually owns the slave as a pet.
                                local owns = su.relationship_ids and su.relationship_ids.PetOwner == c.id
                                local roll = math.random(1, 3)
                                local semo, sth, gth
                                if roll == 1 then
                                    semo, sth, gth = 'ANGER', 'Argument', 'Argument'
                                elseif roll == 2 then
                                    semo, sth, gth = 'RESENTMENT', 'Attacked', owns and 'InteractPet' or 'GaveBeating'
                                else
                                    semo, sth, gth = 'FEAR', 'GotBeaten', 'GaveBeating'
                                end
                                add_emotion(su, semo, sth, st, cap, sev)
                                local gemo = target.elf and 'GRIM_SATISFACTION' or 'AMUSEMENT'
                                add_emotion(c, gemo, gth,
                                    target.elf and -1400 or -900, CRUEL_FLOOR, target.elf and 1 or 0)
                                torment_cd[c.id] = now + math.random(4800, 8400)
                                victim_torment_cd[su.id] = now + math.random(8400, 16800)
                            else
                                torment_cd[c.id] = now + math.random(600, 1200)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- Called by butchery.lua when a living sapient is slaughtered at a butcher shop.
function on_slaughter(u, shop, was_ours)
    if not slavery.goblin_fort or not u or not shop then return end
    local is_gob = is_goblin_unit(u)
    local is_elf = is_elf_unit(u)
    local own_goblin = is_gob and (was_ours or u.civ_id == df.global.plotinfo.civ_id)
    local x, y, z = shop.centerx, shop.centery, shop.z
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if slavery.is_slave(w) then
            if not is_goblin_unit(w) then
                local ws, wcap = scale_slave_stress(w, 2000, 22000)
                add_emotion(w, 'HORROR', 'Trauma', ws, wcap, 2)
            elseif own_goblin then
                local ws, wcap = scale_slave_stress(w, 750, 18000)
                add_emotion(w, 'UNEASINESS', 'Trauma', ws, wcap, 1)
            end
        elseif is_goblin_unit(w) then
            if own_goblin then
                -- Self-preservation ("could be me next"), not moral outrage over cannibalism.
                add_emotion(w, 'UNEASINESS', 'Trauma', 600, 8000, 0)
            elseif not is_gob then
                add_emotion(w, is_elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'NearCagedHated',
                    is_elf and -2500 or -1500, CRUEL_FLOOR, is_elf and 2 or 1, u.race)
            end
        end
    end
end

function feel_breaking_round(u, trainer)
    local st, cap = scale_slave_stress(u, 1400, 24000)
    local roll = math.random(1, 3)
    local emo = (roll == 1) and 'FEAR' or ((roll == 2) and 'RESENTMENT' or 'MISERY')
    local th  = (roll == 3) and 'Trauma' or 'GotBeaten'
    add_emotion(u, emo, th, st, cap, 1)
    if trainer and not slavery.is_slave(trainer) and is_goblin_unit(trainer)
        and not is_goblin_unit(u) then
        local elf = is_elf_unit(u)
        add_emotion(trainer, elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'GaveBeating',
            elf and -1800 or -1200, CRUEL_FLOOR, elf and 1 or 0)
    end
end
