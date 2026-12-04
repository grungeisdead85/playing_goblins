--@ module = true
-- internal/playing_goblins/slavery/adoption.lua
-- ==========================================
-- SLAVERY: GOBLINS ADOPTING SLAVES
-- ==========================================
-- DF's own adoption, with the goblin's personality as the gate. poll()
-- calls run() once per poll. Part of slavery.lua (overview and file list
-- there).
--
-- ADOPTION (read from Dwarf Fortress.exe 53.17, PG_Disassembly section 7):
--   DF's own citizen adoption, step for step. Every tick each citizen who
--   is ours, intelligent (CAN_LEARN), not following anyone, not a fresh
--   Migrant, not undead, not in a strange mood, not in a military
--   profession and not caged rolls 1789570 in 2^31 - 1, about 1 in 1200
--   (0x140DDDDCF). On a hit (0x14138EF30) the citizen's owned pets (pet
--   items plus living units with PetOwner = citizen) must be under DF's
--   cap: 4, or 4 + (30001 - best precedence) / 2250 for a position holder
--   in the fort's civ or site government. Candidates are fort-tame,
--   living, unowned, flagged for adoption, profession STANDARD, CHILD or
--   BABY (never TRAINED_WAR or TRAINED_HUNTER), PET or PET_EXOTIC in the
--   raw, not ADOPTS_OWNER, of a race the citizen has a LikeCreature
--   preference for; one is picked at random. DF assigns it with
--   0x140E74DA0, the routine the work animal screen uses: adoption flag
--   off, PetOwner, off every cage and chain assignment, create_nemesis
--   (0, 1, false), reaction cache reset, PET_OWNER hf link (pet's figure
--   to owner's figure, strength 100) with its history event, and a name
--   from the owner's civ if it has none. The citizen gets the AdoptedPet
--   thought: AFFECTION if they value NATURE above 10 or have
--   LOVE_PROPENSITY or EMOTIONALLY_OBSESSIVE above 60, else HAPPINESS
--   (0x140E38B5F). No announcement.
--   DF never adopts a slave: slave races carry no PET token.
--   run() takes the same steps with slaves as the candidates and two
--   changes. The goblin's own personality stands in for LikeCreature:
--   POWER above 10 (the bar DF's AdoptedPet reaction uses for "values"),
--   then DF's facet roll on CRUELTY at 61 (its "above 60" bar), so the
--   crueler the goblin, the likelier. Both are read the way DF reads
--   them; values fall back to the culture (the entity's VALUE tokens), so
--   most goblins agree and the CRUELTY spread makes the exceptions. And a
--   slave held in a cage or chain, or a baby kept caged until grown
--   (cages.lua header), is not a candidate. Kept from the old version: the
--   slave's own reaction (MISERY, Jailed). DF's work animal screen still
--   assigns any slave to any goblin.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery  = reqscript('internal/playing_goblins/slavery')
local links    = reqscript('internal/playing_goblins/slavery/links')
local cages    = reqscript('internal/playing_goblins/slavery/cages')
local feelings = reqscript('internal/playing_goblins/slavery/feelings')

-- DF's odds per tick per citizen (1789570 in 2^31 - 1, 0x140DDDDCF), turned
-- into odds per poll in run(), since poll() runs every POLL_TICKS ticks.
local PER_TICK = 1789570 / 2147483647

-- A value as DF reads it (0x140E30480): the unit's own value entry, else its
-- cultural identity's, else its civ's, else 0.
function value(soul, vtype)
    local p = soul.personality
    for _, v in ipairs(p.values) do
        if v.type == vtype then return v.strength end
    end
    if p.cultural_identity ~= -1 then
        local ci = df.cultural_identity.find(p.cultural_identity)
        if ci then return ci.values[vtype] end
    end
    if p.civ_id ~= -1 then
        local en = df.historical_entity.find(p.civ_id)
        if en then return en.resources.values[vtype] end
    end
    return 0
end

-- A facet as DF reads it (0x140073B70): the base facet plus any temporary
-- change (a syndrome's), held to 0-100.
function facet(soul, ftype)
    local p = soul.personality
    local v = p.traits[ftype]
    local tc = p.temporary_trait_changes
    if tc then
        v = v + tc.traits[ftype]
        if v < 0 then v = 0 elseif v > 100 then v = 100 end
    end
    return v
end

-- DF's facet-above-threshold roll (0x140E29A90): false below t, otherwise
-- true with chance (facet - t + 1) / (101 - t).
function facet_above(soul, ftype, t)
    local v = facet(soul, ftype)
    if v < t then return false end
    local n = 101 - t
    local r = n > 1 and math.random(0, n - 1) or 0
    return v - t >= r
end

-- DF's gate on the adopting citizen (0x140DDD4D0), with "ours" read as a
-- citizen who is not a slave.
function can_adopt(c)
    if dfhack.units.isDead(c) or not dfhack.units.isCitizen(c) or slavery.is_slave(c) then
        return false
    end
    if c.flags1.caged or c.flags1.chained or not c.status.current_soul then
        return false
    end
    if not c.enemy.caste_flags.CAN_LEARN or c.enemy.undead then return false end
    if c.following or c.mood ~= df.mood_type.None then return false end
    if c.profession >= df.profession.HAMMERMAN
        and c.profession <= df.profession.RECRUIT then
        return false
    end
    for _, mt in ipairs(c.status.misc_traits) do
        if mt.id == df.misc_trait_type.Migrant then return false end
    end
    return true
end

-- Owned pets as DF counts them (0x14138EF30): pet items with this owner plus
-- living units with this PetOwner.
function owned_pets(c)
    local n = 0
    for _, it in ipairs(df.global.world.items.other.PET) do
        if it.owner_id == c.id then n = n + 1 end
    end
    for _, x in ipairs(df.global.world.units.active) do
        if not x.flags1.inactive and x.relationship_ids.PetOwner == c.id then
            n = n + 1
        end
    end
    return n
end

-- DF's pet cap (0x141364430): 4, or for a position holder in the fort's civ
-- or site government 4 + (30001 - best precedence) / 2250.
function pet_cap(c)
    local civ = df.global.plotinfo.civ_id
    local grp = df.global.plotinfo.group_id
    local best = 30001
    for _, np in ipairs(dfhack.units.getNoblePositions(c) or {}) do
        local en, pos = np.entity, np.position
        if en and pos and (en.id == civ or en.id == grp)
            and pos.precedence < best then
            best = pos.precedence
        end
    end
    return 4 + math.floor((30001 - best) / 2250)
end

-- In place of DF's LikeCreature preference (header above): values POWER above
-- 10, then DF's CRUELTY roll at 61.
function wants_slave(c)
    local soul = c.status.current_soul
    if value(soul, df.value_type.POWER) <= 10 then return false end
    return facet_above(soul, df.personality_facet_type.CRUELTY, 61)
end

-- DF's PET_OWNER link as 0x140E74DA0 writes it: on the pet's figure, aimed
-- at the owner's figure, strength 100, with its history event.
function add_pet_owner_link(pet_hf, owner_hf_id)
    for _, l in ipairs(pet_hf.histfig_links) do
        if df.histfig_hf_link_pet_ownerst:is_instance(l)
            and l.target_hf == owner_hf_id then
            return
        end
    end
    local l = df.histfig_hf_link_pet_ownerst:new()
    l.target_hf = owner_hf_id
    l.link_strength = 100
    pet_hf.histfig_links:insert('#', l)
    local ev = df.history_event_add_hf_hf_linkst:new()
    ev.year = df.global.cur_year
    ev.seconds = df.global.cur_year_tick
    ev.hf = pet_hf.id
    ev.hf_target = owner_hf_id
    ev.type = df.histfig_hf_link_type.PET_OWNER
    ev.id = df.global.hist_event_next_id
    df.global.world.history.events:insert('#', ev)
    df.global.hist_event_next_id = df.global.hist_event_next_id + 1
end

-- DF's assignment (0x140E74DA0) and the adopter's AdoptedPet thought.
-- DF would also name an unnamed pet; slaves always have names.
function adopt(u, c)
    u.flags3.available_for_adoption = false
    u.relationship_ids.PetOwner = c.id
    cages.unassign_from_cages(u.id)
    for _, b in ipairs(df.global.world.buildings.other.CHAIN) do
        if b.assigned == u then b.assigned = nil end
    end
    local hf = links.promote_to_histfig(u)
    cages.flush_rel_map(u)
    if hf and c.hist_figure_id >= 0 then
        add_pet_owner_link(hf, c.hist_figure_id)
    end
    local soul = c.status.current_soul
    local F = df.personality_facet_type
    local fond = value(soul, df.value_type.NATURE) > 10
        or facet(soul, F.LOVE_PROPENSITY) > 60
        or facet(soul, F.EMOTIONALLY_OBSESSIVE) > 60
    feelings.add_emotion(c, fond and 'AFFECTION' or 'HAPPINESS', 'AdoptedPet',
        nil, nil, 0, u.race)
    -- The slave's own reaction is this mod's; DF gives a pet none.
    local st, cap = feelings.scale_slave_stress(u, 1100, 20000)
    feelings.add_emotion(u, 'MISERY', 'Jailed', st, cap, 1)
end

-- One poll of DF's adoption. Candidates are filtered as DF filters pets
-- (living, unowned, flagged for adoption, profession STANDARD, CHILD or
-- BABY), minus slaves held in a cage or chain and babies kept caged until
-- grown. Each citizen then rolls DF's odds and, past DF's gate, its pet cap
-- and the personality gate, takes one candidate picked at random.
function run()
    local cands = {}
    for key, rec in pairs(slavery.state.slaves) do
        local u = df.unit.find(tonumber(key))
        if u and not dfhack.units.isDead(u) and dfhack.units.isActive(u)
            and u.relationship_ids.PetOwner == -1
            and u.flags3.available_for_adoption
            and (u.profession == df.profession.STANDARD
                or u.profession == df.profession.CHILD
                or u.profession == df.profession.BABY)
            and not u.flags1.caged and not u.flags1.chained
            and not rec.caged_baby then
            cands[#cands + 1] = u
        end
    end
    if #cands == 0 then return end
    local roll = 1 - (1 - PER_TICK) ^ slavery.POLL_TICKS
    for _, c in ipairs(df.global.world.units.active) do
        if #cands == 0 then return end
        if math.random() < roll and can_adopt(c)
            and owned_pets(c) < pet_cap(c)
            and wants_slave(c) then
            adopt(table.remove(cands, math.random(1, #cands)), c)
        end
    end
end
