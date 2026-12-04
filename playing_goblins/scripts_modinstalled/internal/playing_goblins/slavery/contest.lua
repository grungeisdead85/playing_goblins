--@ module = true
-- internal/playing_goblins/slavery/contest.lua
-- ==========================================
-- SLAVERY: THE GRAB AND ESCAPE CONTESTS
-- ==========================================
-- Who wins when a snatcher grabs a victim, and whether the victim breaks
-- free while being hauled. poll() section 2 (slavery.lua) makes the rolls.
-- Part of slavery.lua (overview and file list there).
--
-- CONTEST MATH (measured 2026-12-02):
--   DF STRENGTH (~1000 avg for every species including ravens and crundles)
--   is applied as a multiplier on size_cur (size * (0.5 + str/2000)),
--   paired with natural attack flags (edge/latch/special interactions
--   scaled by size), predator/webber/flier/buildingdestroyer/megabeast
--   bonuses, and wound/blood/limb penalties. Grab and escape chances have a
--   0% floor; struggle rolls run every STRUGGLE_INTERVAL ticks and are
--   capped per haul.
--   DF's own struggle code (breaking a grip, slipping a choke hold or a
--   joint lock) is at 0x1406604F0, called from the combat resolver
--   0x140663940 (PG_Disassembly_53.17.md section 13).
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery = reqscript('internal/playing_goblins/slavery')

-- Ticks between escape rolls while a snatch or haul is under way (poll()
-- section 2, slavery.lua).
STRUGGLE_INTERVAL = 500

function is_helpless_for_snatch(u)
    if not u then return true end
    if u.profession == df.profession.BABY or u.profession == df.profession.CHILD then
        return true
    end
    if (u.counters.unconscious or 0) > 0 then return true end
    if (u.counters.webbed or 0) > 0 then return true end
    if (u.counters2.paralysis or 0) >= 75 then return true end
    local j = u.job.current_job
    if j and j.job_type == df.job_type.Sleep then return true end
    -- Predators, bosses, and large non-sapients remain dangerous while awake.
    if not slavery.caste_flag(u, 'CAN_LEARN') and slavery.is_predator_or_large_beast(u) then
        return false
    end
    if not slavery.caste_flag(u, 'NOPAIN') and (u.counters.pain or 0) >= 75 then return true end
    if (u.counters.nausea or 0) > 0 or (u.counters.dizziness or 0) > 0 then return true end
    if u.status2.limbs_stand_max > 0 and u.status2.limbs_stand_count == 0 then
        return true
    end
    if u.status2.limbs_grasp_max > 0 and u.status2.limbs_grasp_count == 0 then
        return true
    end
    local bmax = u.body.blood_max
    if bmax and bmax > 0 and (u.body.blood_count / bmax) <= 0.65 then
        return true
    end
    if u.health and u.health.flags and u.health.flags.should_not_move then
        return true
    end
    return false
end

function unit_armed_state(u)
    local has_weapon, has_shield = false, false
    local r_wep = df.inv_item_role_type.Weapon
    local r_worn = df.inv_item_role_type.Worn
    local r_strap = df.inv_item_role_type.Strapped
    for _, inv in ipairs(u.inventory) do
        if inv.mode == r_wep and df.item_weaponst:is_instance(inv.item) then
            has_weapon = true
        elseif (inv.mode == r_wep or inv.mode == r_worn or inv.mode == r_strap)
            and df.item_shieldst:is_instance(inv.item) then
            has_shield = true
        end
    end
    return has_weapon, has_shield
end

local function best_weapon_skill(u)
    local best = 0
    for _, name in ipairs({
        'AXE', 'SWORD', 'MACE', 'HAMMER', 'SPEAR', 'PIKE', 'WHIP', 'DAGGER',
        'MELEE_COMBAT', 'BITE', 'GRASP_STRIKE', 'STANCE_STRIKE',
    }) do
        local v = slavery.unit_skill(u, name)
        if v > best then best = v end
    end
    return best
end

local function natural_threat_bonus(u, size)
    local bonus = 0
    local size_scale = math.min(1.0, math.max(0.05, size / 6000))
    local sapient = slavery.caste_flag(u, 'CAN_LEARN')

    -- Natural weapons (claws, fangs, venom) matter for beasts and non-equipped threats.
    if not sapient and u.body and u.body.body_plan and u.body.body_plan.attacks then
        local has_edge, has_latch, has_special = false, false, false
        for _, a in ipairs(u.body.body_plan.attacks) do
            if a.flags then
                if a.flags.edge then has_edge = true end
                if a.flags.latch then has_latch = true end
            end
            local ok_sp, nsp = pcall(function() return #a.specialattack_interaction_id end)
            if ok_sp and nsp > 0 then has_special = true end
        end
        local nat = (has_edge and 10 or 0) + (has_latch and 10 or 0) + (has_special and 15 or 0)
        bonus = bonus + nat * size_scale
    end

    if slavery.caste_flag(u, 'LARGE_PREDATOR') or slavery.caste_flag(u, 'AMBUSHPREDATOR') then
        bonus = bonus + 20 * size_scale
    end
    if slavery.caste_flag(u, 'WEBBER') or slavery.caste_flag(u, 'THICKWEB') then
        bonus = bonus + 20 * size_scale
    end
    if slavery.caste_flag(u, 'FLIER') and not u.flags1.on_ground then
        bonus = bonus + 25
    end
    local ok_bd, bd = pcall(function()
        return df.global.world.raws.creatures.all[u.race].caste[u.caste].misc.buildingdestroyer
    end)
    if ok_bd and type(bd) == 'number' and bd >= 1 then
        bonus = bonus + (bd >= 2 and 25 or 15)
    end
    if slavery.is_boss_caste(u) then
        bonus = bonus + 45
    end
    return bonus
end

local function snatch_contest_diff(snatcher, victim)
    local function base_power(u)
        -- Measured 2026-12-02: size_cur is ~1/10th raw BODY_SIZE (115 raven, 1196 crundle,
        -- 4600-6000 goblin/elf, 23476 grizzly, 25872 troll, 48391 horse, 55372 cave croc).
        -- STRENGTH (~1000 avg across all species) multiplies effective size rather than
        -- adding flat points so tiny high-STR critters don't out-muscle humanoids.
        local size = u.body.size_info.size_cur
        if size <= 0 then size = 6000 end
        local str = u.body.physical_attrs[df.physical_attribute_type.STRENGTH].value
        local eff_size = size * (0.5 + math.max(0, str) / 2000)
        local score = math.sqrt(math.max(100, eff_size) / 100) * 6.5

        local pain = slavery.caste_flag(u, 'NOPAIN') and 0 or (u.counters.pain or 0)
        local exh  = slavery.caste_flag(u, 'NOEXERT') and 0 or (u.counters2.exhaustion or 0)
        local stun = slavery.caste_flag(u, 'NOSTUN') and 0 or (u.counters.stunned or 0)
        local wind = slavery.caste_flag(u, 'NOEXERT') and 0 or (u.counters.winded or 0)
        local gnd  = u.flags1.on_ground and 1 or 0
        score = score - math.min(45, pain * 0.65) - math.min(20, exh / 200)
            - math.min(25, stun * 0.5) - math.min(20, wind * 0.5) - (gnd * 15)

        local bmax = u.body.blood_max
        if bmax and bmax > 0 and u.body.blood_count < bmax then
            score = score - (1.0 - (u.body.blood_count / bmax)) * 110
        end
        local nwounds = #u.body.wounds
        if nwounds > 0 then
            score = score - math.min(50, nwounds * 8)
        end
        local smax, scnt = u.status2.limbs_stand_max, u.status2.limbs_stand_count
        if smax > 0 and scnt < smax then
            score = score - ((smax - scnt) / smax) * 35
        end
        local gmax, gcnt = u.status2.limbs_grasp_max, u.status2.limbs_grasp_count
        if gmax > 0 and gcnt < gmax then
            score = score - ((gmax - gcnt) / gmax) * 35
        end
        if u.health and u.health.flags and u.health.flags.needs_healthcare then
            score = score - 20
        end
        return score, size
    end

    local s_base = base_power(snatcher)
    local s_score = s_base
        + slavery.unit_skill(snatcher, 'WRESTLING') * 3
        + slavery.unit_skill(snatcher, 'SNEAK') * 2.5
        + best_weapon_skill(snatcher) * 1.2

    -- Nearby free fort allies within 5 tiles help hold the target down.
    local allies = 0
    local vx, vy, vz = dfhack.units.getPosition(victim)
    if vx then
        local oc = df.global.plotinfo.civ_id
        for _, c in ipairs(df.global.world.units.active) do
            if c.id ~= snatcher.id and c.id ~= victim.id and c.civ_id == oc
                and not dfhack.units.isDead(c) and not c.flags1.caged
                and (c.counters.unconscious or 0) <= 0
                and c.profession ~= df.profession.BABY
                and c.profession ~= df.profession.CHILD then
                local cx, cy, cz = dfhack.units.getPosition(c)
                if cx and math.abs(cz - vz) <= 1
                    and math.max(math.abs(cx - vx), math.abs(cy - vy)) <= 5 then
                    allies = allies + 1
                    if allies >= 3 then break end
                end
            end
        end
    end
    s_score = s_score + allies * 12

    local v_base, v_size = base_power(victim)
    local has_wep, has_shd = unit_armed_state(victim)
    local v_score = v_base
        + natural_threat_bonus(victim, v_size)
        + slavery.unit_skill(victim, 'WRESTLING') * 3
        + slavery.unit_skill(victim, 'DODGING') * 2
    if has_wep then
        v_score = v_score + 35 + best_weapon_skill(victim) * 2.5
    end
    if has_shd then
        v_score = v_score + 10 + slavery.unit_skill(victim, 'SHIELD') * 1.5
    end

    return s_score - v_score
end

function snatch_grab_succeeds(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) - 10
    local chance = math.max(0.0, math.min(0.92, 0.50 + diff / 100))
    if chance <= 0 then return false end
    return math.random() < chance
end

function snatch_escape_succeeds(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) + 20
    local escape_chance = math.max(0.0, math.min(0.85, 0.25 - diff / 140))
    if escape_chance <= 0 then return false end
    return math.random() < escape_chance
end
