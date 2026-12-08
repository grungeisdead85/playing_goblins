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
--   No background misery timer. A slave's stress from DF's own thoughts is
--   weighted by training_level (1.25x for fort-born Domesticated up to 2.40x
--   for SemiWild): weigh_slave_stress(), below. Paired
--   with varied vanilla unit_thought_type reactions for breaking rounds,
--   re-training, adoption, gelding, war/hunting training, slave snatching,
--   slaughter witnessing, and passing goblin cruelty (plus neutralizing
--   waterfall bliss for goblins).
--   Who feels what comes from each unit's own DF personality, never the whole
--   race, and every thought type is picked by DF's caption for it, so the
--   line on the panel says what happened (PERSONALITY, below; 2026-12-05).
--   Temper decides only how a goblin takes suffering; every goblin has the
--   same goblin upbringing, and every goblin draws relief from its slaves.
--
-- HOW DF ITSELF ADDS STRESS (measured 2026-12-04 with pg-misery.lua, 3 free
-- goblins and 5 slaves over 5400 ticks):
--   - DF keeps one emotion record per circumstance and refreshes it in
--     place when the thought repeats (same record, new time); a brand new
--     record appears only for a circumstance the unit has not had yet.
--   - Stress does not move when a thought happens. Every 100 ticks (each
--     unit on its own phase) DF adds about relative_strength / divider * 20
--     for each active record (SHAKEN rel 50 div 1: +1000; PANIC rel 100:
--     +2000; lack of a well rel 12 div 8: +20); positive emotions take stress
--     away (GRATITUDE rel 100 div -4: -500). Some records added nothing
--     (VENGEFULNESS, one witnessed death); why is not known.
--   - A record goes quiet (strength 0) about 600 ticks after its last
--     refresh. DF holds stress at 100000.
--   Our own thoughts (add_emotion) carry strength 0, so DF adds nothing for
--   them; their stress is added once, directly.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery  = reqscript('internal/playing_goblins/slavery')
local cages    = reqscript('internal/playing_goblins/slavery/cages')
local duty     = reqscript('internal/playing_goblins/slavery/duty')
local uniforms = reqscript('internal/playing_goblins/slavery/uniforms')
local training = reqscript('internal/playing_goblins/slavery/training')

-- Tunables, and runtime caches that reset() clears when the mod stops.
local FEAR_RADIUS       = 14
local CRUEL_FLOOR       = -35000
local SNACK             = 10000  -- hunger_timer a slipped bite takes off (DF counts it up between meals)
local caged_gloat_cd    = {}
local torment_cd        = {}   -- [goblin id] = next torment, or next bite for a soft goblin
local victim_torment_cd = {}
local fed_cd            = {}   -- [slave id] = when a soft goblin may feed it again
local served_cd         = {}   -- [goblin id] = when mastery may please it again
local stress_seen       = {}   -- [unit id] = slave stress after our last look

-- Called by slavery.stop().
function reset()
    caged_gloat_cd = {}
    torment_cd = {}
    victim_torment_cd = {}
    fed_cd = {}
    served_cd = {}
    stress_seen = {}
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

-- ---- PERSONALITY: WHO FEELS WHAT ----
-- Facets run 0-100 (DF's bands: 40-60 average, 61-75 high, 76-90 very
-- high). Goblin raws (vanilla's ranges, kept): CRUELTY 50-100 (median 75),
-- ALTRUISM 0-50 (median 25), HATE_PROPENSITY 25-100, HUMOR left to DF's
-- default 0-100.
-- Temper decides only how a goblin takes suffering. The culture is the same
-- for every goblin (entity_playing_goblins.txt): SLAVERY and TORTURE_FOR_FUN
-- ACCEPTABLE, eating sapients a PERSONAL_MATTER, and values POWER 50 (its
-- highest), HARD_WORK -15, NATURE -30, TRANQUILITY -15. So cages,
-- enslavement, gelding and butchery are normal life to all of them, and none
-- gets waterfall bliss (poll_goblin_cruelty).
--   Cruel (CRUELTY 61 up, most goblins): a slave's suffering is a pleasure,
--     grim satisfaction over elves or from the very cruel (76 up).
--   Shrugs (CRUELTY under 61): no thought at it.
--   Soft (CRUELTY under 61 and ALTRUISM 40 up, both in DF's average band):
--     an ordinary temper with a goblin upbringing. It keeps DF's own
--     empathy, never torments, slips loose slaves food, and is uneasy only
--     when it has to beat a slave itself (breaking, re-training), which goes
--     against its temper, not its culture. A touch: never past 6000 stress.
--   Shrugs and soft goblins draw their relief from mastery: resting while a
--   slave works nearby (POWER over HARD_WORK). So every goblin has relief
--   from its slaves, the cruel from their suffering, the rest from their
--   service.
-- Thought captions are DF's own (df-structures unit_thought_type), e.g.
-- NearCagedHated "after being near to a [animal] in a cage", GaveBeating
-- "after punishing somebody with a beating", WitnessDeath "after seeing
-- somebody die", DiscussProblems "discussing their problems with
-- [somebody]", Rest "after being able to rest and recuperate",
-- ReceivedFood "after receiving food", GaveFood "after giving somebody
-- food".
local GLOAT_CRUELTY = 61   -- a goblin this cruel enjoys it; below, it shrugs
local GRIM_CRUELTY  = 76   -- grim satisfaction over any victim, not only elves
local SOFT_ALTRUISM = 40   -- with cruelty under GLOAT_CRUELTY: a soft goblin
local FUNNY_HUMOR   = 61   -- a cruel goblin this humorous finds it funny
local SCORN_HATE    = 76   -- a goblin this hateful, and not cruel, feels scorn

-- One personality facet, 0-100 (50 for a unit with no soul to read).
local function facet(u, name)
    local ok, v = pcall(function() return u.status.current_soul.personality.traits[name] end)
    return (ok and type(v) == 'number') and v or 50
end

-- A soft goblin: as altruistic as an average person, and no crueller.
local function is_soft(g)
    return facet(g, 'ALTRUISM') >= SOFT_ALTRUISM and facet(g, 'CRUELTY') < GLOAT_CRUELTY
end

-- What a goblin feels at a non-goblin's suffering or fall, or a beating it
-- gave: nil when it is not cruel enough to enjoy it (then it has no thought
-- about it at all). An elf's suffering is grim satisfaction to any goblin who
-- enjoys it.
local function goblin_pleasure(g, elf)
    local cruel = facet(g, 'CRUELTY')
    if cruel < GLOAT_CRUELTY then return nil end
    if elf or cruel >= GRIM_CRUELTY then return 'GRIM_SATISFACTION' end
    if facet(g, 'HUMOR') >= FUNNY_HUMOR then return 'AMUSEMENT' end
    return 'SATISFACTION'
end

-- A free goblin who sees a non-goblin suffer: pleasure if it is cruel
-- enough, otherwise no thought (a soft goblin too: to a goblin raised on
-- slavery, cages, gelding and butchery are normal life). The thought must
-- be one whose caption is true of what it saw.
local function goblin_witness(g, elf, thought, sub, relief, sev)
    local emo = goblin_pleasure(g, elf)
    if emo then
        add_emotion(g, emo, thought, -relief, CRUEL_FLOOR, sev, sub)
    end
end

-- A free goblin who beat a non-goblin slave itself (breaking round,
-- re-training): pleasure if it is cruel enough, with thought naming what it
-- did (GaveBeating, or InteractPet for an owner). A soft goblin is uneased
-- "after punishing somebody with a beating", a touch (300, never past
-- 6000). Any other has no thought.
local function goblin_beat(g, elf, thought, relief, sev)
    local emo = goblin_pleasure(g, elf)
    if emo then
        add_emotion(g, emo, thought, -relief, CRUEL_FLOOR, sev)
    elseif is_soft(g) then
        add_emotion(g, 'UNEASINESS', 'GaveBeating', 300, 6000, 0)
    end
end

-- A slave's own reaction to what was done to it. Each choice is
-- { emotion, thought, facet } and fits the event; the pick leans on the
-- slave's own temper (ANGER_PROPENSITY, VENGEFUL, ANXIETY_PROPENSITY,
-- DEPRESSION_PROPENSITY) instead of a coin. Returns the chosen entry.
local function slave_reaction(u, choices)
    local total, w = 0, {}
    for i, c in ipairs(choices) do
        w[i] = facet(u, c[3]) + 10
        total = total + w[i]
    end
    local r = math.random() * total
    for i, c in ipairs(choices) do
        r = r - w[i]
        if r <= 0 then return c end
    end
    return choices[#choices]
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
    stress_seen[uid] = nil
    victim_torment_cd[uid] = nil
    fed_cd[uid] = nil
    uniforms.forget(uid)
    duty.forget(uid)
    training.forget(uid)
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
        local before = p.stress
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
        -- Stress we add ourselves is already weighted (scale_slave_stress):
        -- move the baseline with it so weigh_slave_stress() skips it.
        if stress_seen[u.id] then
            stress_seen[u.id] = stress_seen[u.id] + (p.stress - before)
        end
    end)
    return true
end

-- ---- SLAVE STRESS WEIGHTING ----
-- Whatever DF itself added to a slave's stress since the last poll is
-- weighted by training level: the slave gets (multiplier - 1) times DF's own
-- amount on top, so a tame slave feels each bad thought 1.25 times as hard as
-- a free goblin and a semi-wild one 2.40 times. DF's amount is read straight
-- from the stress value (header: DF adds it every 100 ticks from the active
-- records), so repeats, refreshes and DF's own per-record rules all count
-- exactly as DF counted them. Relief (stress going down) is left as DF made it.
-- Replaces the old amplifier, which added a fixed 160-900 per new-looking
-- record and fired on every refresh of the newest one (U7581, 2026-12-04:
-- +198 every 20 ticks against DF's +20 every 100 for the same lack of a well).
-- The weighting stops at the old amplifier's ceiling: 35000, plus 7000 for
-- each training step below Domesticated (84000 for a semi-wild slave). Design
-- (2026-12-01): slaves are miserable, not in constant tantrums. DF's own
-- stress still goes past the ceiling as DF makes it.
local function weigh_slave_stress(u)
    local soul = u.status and u.status.current_soul
    local p = soul and soul.personality
    if not p then return end
    local seen = stress_seen[u.id]
    stress_seen[u.id] = p.stress
    -- First look (load, or a new slave): only remember where stress stands.
    if seen == nil then return end
    local added = p.stress - seen
    if added <= 0 then return end
    local mult, gap = slave_stress_mult(u)
    local extra = math.floor(added * (mult - 1) + 0.5)
    if extra <= 0 then return end
    local cap = 35000 + gap * 7000
    if p.stress >= cap then return end
    p.stress = math.min(cap, p.stress + extra)
    stress_seen[u.id] = p.stress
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
                goblin_witness(w, is_elf, 'NearCagedHated', u.race,
                    is_elf and 2800 or 1800, is_elf and 2 or 1)
            end
        end
    end
end

function feel_freed(u)
    add_emotion(u, 'RELIEF', 'JailReleased', -6000, nil, 1)
end

-- Bystanders and the owner of a slave who was just gelded or trained for
-- war: the only caption that fits a bystander is NearCagedHated ("after
-- being near to a [animal] in a cage"), true only while the slave is
-- caged, so a loose slave gives them no thought. They used to get
-- GaveBeating ("after punishing somebody with a beating"), which they had
-- not done.
local function gloat_over_slave_misery(u, radius, base_relief, elf_relief, sev)
    if is_goblin_unit(u) or not u.flags1.caged then return end
    local is_elf = is_elf_unit(u)
    local relief = is_elf and elf_relief or base_relief
    local x, y, z = dfhack.units.getPosition(u)
    local seen = {}
    for _, w in ipairs(nearby_witnesses(x, y, z, radius, u.id)) do
        if not slavery.is_slave(w) and is_goblin_unit(w) then
            goblin_witness(w, is_elf, 'NearCagedHated', u.race, relief, sev or 1)
            seen[w.id] = true
        end
    end
    local owner_id = u.relationship_ids and u.relationship_ids.PetOwner or -1
    if owner_id >= 0 and not seen[owner_id] then
        local o = df.unit.find(owner_id)
        if o and not dfhack.units.isDead(o) and not o.flags1.caged
            and not slavery.is_slave(o) and is_goblin_unit(o) then
            goblin_witness(o, is_elf, 'NearCagedHated', u.race, relief, sev or 1)
        end
    end
end

function update_slave_feelings(u, rec)
    if u.profession == df.profession.BABY then return false end
    local changed = false

    -- 1. Weight DF's own stress by training_level (header, weigh_slave_stress).
    weigh_slave_stress(u)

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
            local r = slave_reaction(u, {
                { 'RESENTMENT', 'GotBeaten', 'VENGEFUL' },
                { 'FEAR',       'Trauma',    'ANXIETY_PROPENSITY' },
                { 'ANGER',      'GotBeaten', 'ANGER_PROPENSITY' },
            })
            add_emotion(u, r[1], r[2], st1, cap1, sev)
            local trainer = find_nearby_trainer(u)
            if trainer and not slavery.is_slave(trainer) and is_goblin_unit(trainer)
                and not is_goblin_unit(u) then
                local elf = is_elf_unit(u)
                local owns = u.relationship_ids and u.relationship_ids.PetOwner == trainer.id
                local gth = (owns and math.random(1, 2) == 1) and 'InteractPet' or 'GaveBeating'
                goblin_beat(trainer, elf, gth, elf and 1800 or 1200, elf and 1 or 0)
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
        gloat_over_slave_misery(u, FEAR_RADIUS, 1600, 2600, 1)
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
            gloat_over_slave_misery(u, FEAR_RADIUS, 1100, 1800, 1)
        end
        changed = true
    end

    return changed
end

-- ---- A SOFT GOBLIN'S BITE OF FOOD ----
-- A soft goblin slips a loose slave within reach some food. The slave's
-- hunger timer drops by SNACK, so the caption is true, and about the stress
-- a torment would add comes off (down to 0, no further); it feels gratitude
-- or relief by its own temper. The goblin feels a keeper's fondness for its
-- stock, not sympathy for an equal, with a little relief. The chance comes
-- from its ALTRUISM, as a torment's comes from CRUELTY, and torment_cd paces
-- it (a soft goblin never torments).
local function slip_food(c, loose_slaves, now, cx, cy, cz)
    local target = nil
    for _, sl in ipairs(loose_slaves) do
        if sl.z == cz and now >= (fed_cd[sl.u.id] or 0)
            and math.max(math.abs(sl.x - cx), math.abs(sl.y - cy)) <= 3 then
            target = sl
            break
        end
    end
    if not target then return end
    if math.random() < math.min(0.55, facet(c, 'ALTRUISM') / 280) then
        local su = target.u
        pcall(function()
            su.counters2.hunger_timer = math.max(0, su.counters2.hunger_timer - SNACK)
        end)
        local st = scale_slave_stress(su, 450)
        local r = slave_reaction(su, {
            { 'GRATITUDE', 'ReceivedFood', 'GRATITUDE' },
            { 'RELIEF',    'ReceivedFood', 'ANXIETY_PROPENSITY' },
        })
        add_emotion(su, r[1], r[2], -st, 0, 0)
        add_emotion(c, 'FONDNESS', 'GaveFood', -400, CRUEL_FLOOR, 0)
        torment_cd[c.id] = now + math.random(4800, 8400)
        fed_cd[su.id] = now + math.random(8400, 16800)
    else
        torment_cd[c.id] = now + math.random(600, 1200)
    end
end

-- ---- MASTERY ----
-- Job types that are a unit's own needs, not work. By type, since DF's job
-- classes put GiveFood and GiveWater (feeding prisoners, which is work) in
-- LifeSupport with Eat and Drink. Any other job a slave holds is work.
local OWN_NEEDS = {}
for _, name in ipairs({ 'Eat', 'GetProvisions', 'Drink', 'DrinkItem', 'FillWaterskin',
    'FillWaterskinItem', 'Sleep', 'SeekInfant', 'GoShopping', 'GoShoppingSpecific',
    'PickupEquipment', 'StoreOwnedItem', 'CleanSelf', 'Rest' }) do
    local jt = df.job_type[name]
    if jt then OWN_NEEDS[jt] = true end
end

local function is_working(u)
    local j = u.job.current_job
    return j ~= nil and not OWN_NEEDS[j.job_type]
end

-- A goblin who takes no pleasure in suffering (soft or shrugs) and has no
-- job of its own is pleased to rest while a slave works within 6 tiles:
-- SATISFACTION, "after being able to rest and recuperate" (PERSONALITY:
-- POWER over HARD_WORK). Paced like the caged gloat; with no slave at work
-- near it, it looks again in 600-1200 ticks.
local function feel_mastery(c, loose_slaves, now, cx, cy, cz)
    for _, sl in ipairs(loose_slaves) do
        if sl.z == cz and math.max(math.abs(sl.x - cx), math.abs(sl.y - cy)) <= 6
            and is_working(sl.u) then
            add_emotion(c, 'SATISFACTION', 'Rest', -1000, CRUEL_FLOOR, 0)
            served_cd[c.id] = now + math.random(3600, 6000)
            return
        end
    end
    served_cd[c.id] = now + math.random(600, 1200)
end

-- Goblins get no waterfall mist bliss (their culture: NATURE -30,
-- TRANQUILITY -15). Their relief comes from their slaves instead: a cruel
-- goblin gloats near caged non-goblins and torments passing non-goblin
-- slaves, a soft one slips them food, and one who takes no pleasure in
-- suffering rests while they work (PERSONALITY, above).
function poll_goblin_cruelty()
    local wf_thought  = df.unit_thought_type.Waterfall
    local indifferent = df.emotion_type.ANYTHING
    local empathy     = df.emotion_type.EMPATHY
    local now = slavery.now_ticks()
    local caged, loose_slaves = {}, {}
    for _, u in ipairs(df.global.world.units.active) do
        if not is_goblin_unit(u) and slavery.is_living_sapient(u) then
            local x, y, z = dfhack.units.getPosition(u)
            if x then
                if u.flags1.caged then
                    caged[#caged + 1] = { x = x, y = y, z = z, race = u.race, elf = is_elf_unit(u) }
                elseif slavery.is_slave(u) and not slavery.is_unconscious(u)
                    and u.profession ~= df.profession.BABY then
                    -- Every loose slave: a soft goblin's bite and mastery
                    -- want them all; the torment loop checks its own pacing.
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
            -- Temper, read once (a goblin with no soul to read is neither).
            local soft  = p ~= nil and is_soft(c)
            local cruel = p ~= nil and facet(c, 'CRUELTY') >= GLOAT_CRUELTY
            -- DF's own EMPATHY (most often DiscussProblems, "discussing
            -- their problems with [somebody]") stays only for a soft goblin.
            -- The rest feel it as their personality does: a cruel goblin is
            -- amused if it has a sense of humor and pleased if not, a hateful
            -- one feels scorn, any other feels nothing.
            -- The flip changes stress as well as the panel line. A record
            -- stores no divider (df-structures personality_moodst), so DF's
            -- count every 100 ticks (header) uses the divider of whatever
            -- emotion the record now holds: EMPATHY -2 (relief), AMUSEMENT
            -- and PLEASURE -4 (half that relief, what every goblin had when
            -- all were flipped to amusement), SCORN and nothing 0. CONTEMPT is
            -- not used: its +4 would turn the relief into stress.
            local unmoved = nil
            if p and not soft then
                if cruel then
                    unmoved = facet(c, 'HUMOR') >= FUNNY_HUMOR
                        and df.emotion_type.AMUSEMENT or df.emotion_type.PLEASURE
                elseif facet(c, 'HATE_PROPENSITY') >= SCORN_HATE then
                    unmoved = df.emotion_type.SCORN
                else
                    unmoved = indifferent
                end
            end
            if p then
                -- Every record is checked for EMPATHY, not only the newest 12:
                -- DF refreshes an existing record in place when its thought
                -- repeats (measured 2026-12-04, header), so an EMPATHY record
                -- that has sunk below the newest 12 would never be seen again
                -- (goblins were showing empathy everywhere, 2026-12-04).
                -- Waterfall bliss stays at the newest 12, as tested (each
                -- flip adds 600 stress).
                local n_emo = #p.emotions
                for i = n_emo - 1, 0, -1 do
                    local e = p.emotions[i]
                    if e then
                        if i >= n_emo - 12 and wf_thought ~= nil and indifferent ~= nil
                            and e.thought == wf_thought and e.type ~= indifferent then
                            e.type = indifferent
                            e.severity = 0
                            p.stress = p.stress + 600
                        elseif empathy ~= nil and unmoved ~= nil and e.type == empathy then
                            e.type = unmoved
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
                            goblin_witness(c, best_cg.elf, 'NearCagedHated', best_cg.race,
                                best_cg.elf and 1600 or 1000, best_cg.elf and 1 or 0)
                            caged_gloat_cd[c.id] = now + math.random(3600, 6000)
                        end
                    end
                    if soft and #loose_slaves > 0 and now >= (torment_cd[c.id] or 0) then
                        slip_food(c, loose_slaves, now, cx, cy, cz)
                    end
                    if not cruel and #loose_slaves > 0 and not c.job.current_job
                        and now >= (served_cd[c.id] or 0) then
                        feel_mastery(c, loose_slaves, now, cx, cy, cz)
                    end
                    if not soft and #loose_slaves > 0 and now >= (torment_cd[c.id] or 0) then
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
                                -- The slave's reaction leans on its own temper;
                                -- the goblin's thought names what it did.
                                local r = slave_reaction(su, {
                                    { 'ANGER',      'Argument',  'ANGER_PROPENSITY', 'Argument' },
                                    { 'RESENTMENT', 'Attacked',  'VENGEFUL', owns and 'InteractPet' or 'GaveBeating' },
                                    { 'FEAR',       'GotBeaten', 'ANXIETY_PROPENSITY', 'GaveBeating' },
                                })
                                add_emotion(su, r[1], r[2], st, cap, sev)
                                local gemo = goblin_pleasure(c, target.elf)
                                if gemo then
                                    add_emotion(c, gemo, r[4],
                                        target.elf and -1400 or -900, CRUEL_FLOOR, target.elf and 1 or 0)
                                end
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
    -- WitnessDeath: "after seeing somebody die", which is what they saw (the
    -- victim is out of its cage at the shop, so NearCagedHated was untrue).
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if slavery.is_slave(w) then
            if not is_goblin_unit(w) then
                local ws, wcap = scale_slave_stress(w, 2000, 22000)
                add_emotion(w, 'HORROR', 'WitnessDeath', ws, wcap, 2)
            elseif own_goblin then
                local ws, wcap = scale_slave_stress(w, 750, 18000)
                add_emotion(w, 'UNEASINESS', 'WitnessDeath', ws, wcap, 1)
            end
        elseif is_goblin_unit(w) then
            if own_goblin then
                -- Self-preservation ("could be me next"), not moral outrage over cannibalism.
                add_emotion(w, 'UNEASINESS', 'WitnessDeath', 600, 8000, 0)
            elseif not is_gob then
                goblin_witness(w, is_elf, 'WitnessDeath', -1,
                    is_elf and 2500 or 1500, is_elf and 2 or 1)
            end
        end
    end
end

function feel_breaking_round(u, trainer)
    local st, cap = scale_slave_stress(u, 1400, 24000)
    local r = slave_reaction(u, {
        { 'FEAR',       'GotBeaten', 'ANXIETY_PROPENSITY' },
        { 'RESENTMENT', 'GotBeaten', 'VENGEFUL' },
        { 'MISERY',     'Trauma',    'DEPRESSION_PROPENSITY' },
    })
    add_emotion(u, r[1], r[2], st, cap, 1)
    if trainer and not slavery.is_slave(trainer) and is_goblin_unit(trainer)
        and not is_goblin_unit(u) then
        local elf = is_elf_unit(u)
        goblin_beat(trainer, elf, 'GaveBeating', elf and 1800 or 1200, elf and 1 or 0)
    end
end
