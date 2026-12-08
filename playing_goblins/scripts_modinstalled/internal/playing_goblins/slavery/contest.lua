--@ module = true
-- internal/playing_goblins/slavery/contest.lua
-- ==========================================
-- SLAVERY: THE GRAB AND ESCAPE CONTESTS
-- ==========================================
-- Who wins when a snatcher grabs a victim, and whether the victim breaks
-- free while being hauled. poll() section 2 (slavery.lua) makes the rolls.
-- Part of slavery.lua (overview and file list there).
--
-- HELPLESS (no grab contest, no escape rolls while it lasts):
--   is_helpless_for_snatch(), the list tested in play (2026-12-01/12-02):
--   babies and children (a baby's mother fights for it instead: MOTHER
--   CONTEST, below); out cold, any web, paralysis 75+, asleep; and,
--   for all but predators, bosses and large beasts, pain 75+, nausea or
--   dizziness, no working legs, no working hands, blood at 65% or less, or
--   a patient DF keeps in bed. The trauma tests came from play: a downed
--   merchant left waiting days for a hauler walked off once her pain wore
--   off, and wounded captives were not to RNG free of a hauler on a long
--   walk. Whatever combat capture counts as downed (slavery.is_downed) is
--   helpless here too, so a captive taken in a fight cannot win the haul
--   back. DF's own incapacitation (unconscious, webbed 10+, paralysis 100+;
--   slavery.is_incapacitated) falls inside this list. Asleep is DF's way:
--   on the Sleep job and gone to sleep (slavery.is_asleep); a unit still
--   walking to bed is awake.
--
-- CONTEST MATH (tuning of 2026-12-02, with DF's grip struggle 2026-12-04):
--   Each side's strength is its body size scaled by STRENGTH plus DF's
--   grip-struggle core (skill and the other attributes; DF'S GRIP STRUGGLE,
--   below), less the scuffle penalties: pain, exhaustion, stun, winding,
--   lying down, blood lost, wounds, lost legs and hands, needing a doctor.
--   On top go the parts DF's struggle does not cover: the snatcher's
--   sneaking, weapon skill and helpers; the victim's dodging, weapons,
--   shield and natural weapons (edge/latch/special interactions scaled by
--   size, predator/webber/flier/buildingdestroyer/megabeast bonuses). Grab
--   and escape chances come from the difference, with a 0% floor; struggle
--   rolls run every STRUGGLE_INTERVAL ticks and are capped per haul.
--   Every factor of the 2026-12-02 tuning keeps its tested weight, so pain,
--   wounds and exhaustion take the fight out of a victim as they did. DF
--   adds what that tuning did not weigh, each as DF's own roll does: the
--   MELEE_COMBAT route to skill, the other attributes, a martial trance,
--   fever, blindness, extreme thirst, hunger or sleepiness, light
--   paralysis, and the tiring cost of each struggle. A factor both weigh
--   (pain, exhaustion, stun, winding) counts once, at the tested weight,
--   with DF's soldier-mood immunities.
--   DF's own struggle code (breaking a grip, slipping a choke hold or a
--   joint lock) is at 0x1406604F0, called from the combat resolver
--   0x140663940 (PG_Disassembly_53.17.md section 13).
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery   = reqscript('internal/playing_goblins/slavery')
local snatching = reqscript('internal/playing_goblins/slavery/snatching')

-- Ticks between escape rolls while a snatch or haul is under way (poll()
-- section 2, slavery.lua).
STRUGGLE_INTERVAL = 500

-- Helpless: grabbed with no contest, and no escape rolls while it lasts
-- (poll() section 2, slavery.lua). Header: HELPLESS.
function is_helpless_for_snatch(u)
    if not u then return true end
    -- Babies and children are carried off without a fight (design).
    if u.profession == df.profession.BABY or u.profession == df.profession.CHILD then
        return true
    end
    -- Whatever stops a fight stops a haul struggle too.
    if slavery.is_downed(u) then return true end
    -- Out cold, webbed, paralyzed or asleep.
    if (u.counters.unconscious or 0) > 0 then return true end
    if (u.counters.webbed or 0) > 0 then return true end
    if (u.counters2.paralysis or 0) >= 75 then return true end
    if slavery.is_asleep(u) then return true end
    -- Predators, bosses, and large non-sapients remain dangerous while awake.
    if not slavery.caste_flag(u, 'CAN_LEARN') and slavery.is_predator_or_large_beast(u) then
        return false
    end
    -- Beaten down: heavy pain, sick, no legs or no hands, heavy blood loss,
    -- or a patient DF keeps in bed (health flag SHOULD_NOT_MOVE).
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

-- ---- DF'S GRIP STRUGGLE (read from the 53.17 exe, 2026-12-04) ----
-- The struggle 0x1406604F0 rolls 0x1413812a0(unit, type 6, flags 9) for the
-- unit breaking free and for the one holding it, and the unit breaks free
-- when its roll is >= the holder's. Each struggle costs both 40 exhaustion
-- (struggle_exertion(), below) and teaches both WRESTLING and MELEE_COMBAT.
-- The roll, piece by piece:
--   skill  S = max(WRESTLING, MELEE_COMBAT / 4); in a martial trance it
--          becomes 5 * (S + 1)
--   core   rand(31) + 2 * rand(floor(15S / 2) + 1)          (rand(n) = 0..n-1)
--          + rand(STR) / 100 + rand(AGI) / 250 + rand(END) / 250
--          + rand(KIN) / 100 + rand(SPA) / 250 + rand(WIL) / 250
--          (rand(v) = 0..v, v the effective attribute)
--   the core is then halved for each of nausea, winded, stunned, dizzy and
--   fever (none of these in any soldier mood); quartered when blind; halved
--   in extreme pain (pain 100+; not in a martial trance or a strange mood);
--   cut to 3/4 at exhaustion 2000, again at 4000 and again at 6000 (not in a
--   martial trance); halved at thirst 50000, hunger 75000 and sleepiness
--   150000, each (fort mode)
--   + size_cur / 20, added after all of that, so none of it touches size
--   the whole roll is then halved when partly webbed, halved at any
--   paralysis and quartered at 50+, and 0 when unconscious, webbed 10+ or
--   paralysis 100+ (DF's incapacitation, slavery.is_incapacitated).
-- How the contest uses it (struggle_power(), base_power()):
--   size   the tested curve 6.5 * sqrt(size_cur * (0.5 + STR / 2000) / 100).
--          STRENGTH scales body size (2026-12-02) so a tiny strong creature
--          does not out-muscle a goblin, and so it stays out of the core
--   core   DF's, each random term at its average, worth CORE_PTS contest
--          points a point (WRESTLING keeps its tested +3 a level)
--   core multipliers  DF's, for what the tested tuning did not weigh:
--          fever, nausea, dizziness, blindness, extreme needs
--   pain, exhaustion, stun, winding  the tested scuffle penalties in place
--          of DF's multipliers, so each counts once. DF's immunities hold:
--          in any soldier mood stun and winding do not count, and in a
--          martial trance pain and exhaustion do not either (pain neither in
--          a strange mood)
--   partial web and paralysis  DF's multipliers on the whole strength

-- Contest points per point of DF's roll core. WRESTLING 10 adds 75 to the
-- core on average, so 0.4 keeps it at +30, the 2026-12-02 tuning.
local CORE_PTS = 0.4

-- Effective attributes, as DF's roll reads them (DFHack takes off soft
-- demotion and applies curses).
local function phys_attr(u, name)
    local ok, v = pcall(dfhack.units.getPhysicalAttrValue, u, df.physical_attribute_type[name])
    return (ok and type(v) == 'number') and v or 0
end

local function mental_attr(u, name)
    local ok, v = pcall(dfhack.units.getMentalAttrValue, u, df.mental_attribute_type[name])
    return (ok and type(v) == 'number') and v or 0
end

-- DF's blindness for the roll (0x14139bee0, 0x14133cae0): a unit that sees
-- with eyes (no EXTRAVISION from its caste or a syndrome, not a ghost) and
-- has neither good nor damaged vision left.
local function is_blind(u)
    if u.flags3.ghostly then return false end
    local extra = slavery.caste_flag(u, 'EXTRAVISION')
    local ok_add, add = pcall(function() return u.uwss_add_caste_flag.EXTRAVISION end)
    local ok_rem, rem = pcall(function() return u.uwss_remove_caste_flag.EXTRAVISION end)
    if ok_add and add then extra = true end
    if ok_rem and rem then extra = false end
    if extra then return false end
    return not u.flags2.vision_good and not u.flags2.vision_damaged
end

-- DF's multipliers on the roll's core (0x14138393c to 0x141383c0f), for the
-- conditions the tested tuning did not weigh. Pain, exhaustion, stun and
-- winding are the tested scuffle penalties instead (base_power()).
local function core_mult(u)
    local c, c2 = u.counters, u.counters2
    local mood = c.soldier_mood
    local m = 1
    -- Shrugged off in any soldier mood (trance, rage, tantrum and the rest).
    if mood == df.soldier_mood_type.None then
        if (c.nausea or 0) > 0 then m = m / 2 end
        if (c.dizziness or 0) > 0 then m = m / 2 end
        if (c2.fever or 0) > 0 then m = m / 2 end
    end
    -- Shrugged off only in a martial trance.
    if mood ~= df.soldier_mood_type.MartialTrance and is_blind(u) then m = m / 4 end
    -- DF's fort-mode thresholds (adventure mode uses others).
    if (c2.thirst_timer or 0) >= 50000 then m = m / 2 end
    if (c2.hunger_timer or 0) >= 75000 then m = m / 2 end
    if (c2.sleepiness_timer or 0) >= 150000 then m = m / 2 end
    return m
end

-- DF's multipliers on the whole roll, body size included (0x141383c2c):
-- partial web and partial paralysis (the full ones are helpless).
local function web_paralysis_mult(u)
    local m = 1
    if (u.counters.webbed or 0) > 0 then m = m / 2 end
    local par = u.counters2.paralysis or 0
    if par >= 50 then
        m = m / 4
    elseif par > 0 then
        m = m / 2
    end
    return m
end

-- A unit's grip-struggle strength on the contest points scale, with its
-- pieces (pg-contest.lua prints them). DF's random terms enter at their
-- averages: rand(31) is 15, 2 * rand(floor(15S / 2) + 1) is floor(15S / 2),
-- and rand(v) / d is v / (2d).
local function struggle_power(u)
    local p = {}
    -- Measured 2026-12-02: size_cur is ~1/10th raw BODY_SIZE (115 raven, 1196
    -- crundle, 4600-6000 goblin/elf, 23476 grizzly, 25872 troll, 48391 horse,
    -- 55372 cave croc). DF adds size_cur / 20 to the roll as it is; the
    -- tested square-root curve keeps big beasts from swamping every other part.
    p.size = u.body.size_info.size_cur
    if p.size <= 0 then p.size = 6000 end
    -- STRENGTH (~1000 avg across all species) multiplies effective size
    -- rather than adding flat points, so tiny high-STR critters don't
    -- out-muscle humanoids (tuning of 2026-12-02).
    p.str = phys_attr(u, 'STRENGTH')
    p.size_pts = math.sqrt(math.max(100, p.size * (0.5 + math.max(0, p.str) / 2000)) / 100) * 6.5
    p.skill = math.max(slavery.unit_skill(u, 'WRESTLING'),
        math.floor(slavery.unit_skill(u, 'MELEE_COMBAT') / 4))
    if u.counters.soldier_mood == df.soldier_mood_type.MartialTrance then
        p.skill = 5 * (p.skill + 1)
    end
    -- DF's core without its STRENGTH term (STRENGTH scales size, above).
    p.core = 15 + math.floor(15 * p.skill / 2)
        + phys_attr(u, 'AGILITY') / 500 + phys_attr(u, 'ENDURANCE') / 500
        + mental_attr(u, 'KINESTHETIC_SENSE') / 200
        + mental_attr(u, 'SPATIAL_SENSE') / 500 + mental_attr(u, 'WILLPOWER') / 500
    p.core_mult = core_mult(u)
    p.wp_mult = web_paralysis_mult(u)
    p.power = (p.size_pts + p.core * p.core_mult * CORE_PTS) * p.wp_mult
    return p
end

-- One side's strength: its struggle power less the scuffle penalties of the
-- 2026-12-02 tuning (header: CONTEST MATH). Returns the score and size_cur.
local function base_power(u)
    local p = struggle_power(u)
    local score = p.power
    local c, c2 = u.counters, u.counters2
    local mood = c.soldier_mood
    local calm = mood == df.soldier_mood_type.None
    local trance = mood == df.soldier_mood_type.MartialTrance
    -- Pain and exhaustion count except in a martial trance (pain not in a
    -- strange mood either); stun and winding count only out of any soldier
    -- mood. These are DF's own immunities for the same conditions.
    local pain = 0
    if not slavery.caste_flag(u, 'NOPAIN') and not trance and u.mood == df.mood_type.None then
        pain = c.pain or 0
    end
    local exh = 0
    if not slavery.caste_flag(u, 'NOEXERT') and not trance then exh = c2.exhaustion or 0 end
    local stun = 0
    if calm and not slavery.caste_flag(u, 'NOSTUN') then stun = c.stunned or 0 end
    local wind = 0
    if calm and not slavery.caste_flag(u, 'NOEXERT') then wind = c.winded or 0 end
    local gnd = u.flags1.on_ground and 1 or 0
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
    return score, p.size
end

local function snatch_contest_diff(snatcher, victim)
    local s_base = base_power(snatcher)
    local s_score = s_base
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
        + slavery.unit_skill(victim, 'DODGING') * 2
    if has_wep then
        v_score = v_score + 35 + best_weapon_skill(victim) * 2.5
    end
    if has_shd then
        v_score = v_score + 10 + slavery.unit_skill(victim, 'SHIELD') * 1.5
    end

    return s_score - v_score
end

-- The snatcher's chance to take the victim at first contact.
function grab_chance(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) - 10
    return math.max(0.0, math.min(0.92, 0.50 + diff / 100))
end

-- The victim's chance to break free on one escape roll.
function escape_chance(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) + 20
    return math.max(0.0, math.min(0.85, 0.25 - diff / 140))
end

-- Each struggle to break free costs both sides 40 exhaustion (0x140660a1e)
-- and teaches WRESTLING and MELEE_COMBAT (0x1406604F0 -> 0x141101600);
-- NOEXERT creatures never tire.
local function struggle_exertion(u)
    if not slavery.caste_flag(u, 'NOEXERT') then
        u.counters2.exhaustion = (u.counters2.exhaustion or 0) + 40
    end
end

function snatch_grab_succeeds(snatcher, victim)
    local chance = grab_chance(snatcher, victim)
    if chance <= 0 then return false end
    return math.random() < chance
end

function snatch_escape_succeeds(snatcher, victim)
    local chance = escape_chance(snatcher, victim)
    struggle_exertion(snatcher)
    struggle_exertion(victim)
    local escaped = (chance > 0) and (math.random() < chance) or false
    snatching.award_snatch_struggle_xp(snatcher, victim, escaped)
    return escaped
end

-- ==========================================
-- MOTHER CONTEST
-- ==========================================
-- A baby cannot fight, but its mother can. When a snatcher takes a baby, a
-- mother close enough to fight for it (MOTHER_REACH tiles, same level) is
-- the one the snatcher has to beat, with the same grab roll as a grab on
-- her; a helpless mother loses it. Settled once per snatch by snatching.lua
-- (BABY WATCH). Returns the mother when she was there to fight (nil when
-- not), and true when the snatcher wins.
MOTHER_REACH = 3

function mother_contest(snatcher, baby)
    local mid = baby.relationship_ids.Mother
    local m = (mid and mid >= 0) and df.unit.find(mid) or nil
    if not m or dfhack.units.isDead(m) or not dfhack.units.isActive(m)
        or m.flags1.caged or m.flags1.chained then
        return nil, true
    end
    local bx, by, bz = dfhack.units.getPosition(baby)
    local mx, my, mz = dfhack.units.getPosition(m)
    if not bx or not mx or mz ~= bz
        or math.max(math.abs(mx - bx), math.abs(my - by)) > MOTHER_REACH then
        return nil, true
    end
    if is_helpless_for_snatch(m) then return m, true end
    return m, snatch_grab_succeeds(snatcher, m)
end

-- For instruments (pg-contest.lua): one unit's contest strength in pieces,
-- plus the helpless test.
function explain(u)
    local p = struggle_power(u)
    p.score = base_power(u)
    p.scuffle = p.score - p.power
    p.helpless = is_helpless_for_snatch(u)
    return p
end