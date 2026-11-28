--@ module = true
-- internal/playing_goblins/gear.lua
-- ==========================================
-- PLAYING GOBLINS: GEAR FROM WHATEVER IS LOADED
-- ==========================================
-- The goblin entity (objects/entity_playing_goblins.txt) lists only vanilla
-- item IDs, so it loads under vanilla and under any overhaul that keeps
-- those IDs (AACO does: it cuts and redefines every one of them). What the
-- raws cannot do is pick up an overhaul's EXTRA items without naming them,
-- and the mod must not name AACO or any other overhaul (2026-11-28: it
-- has to work with real AACO, a modified copy of it, and neither).
--
-- SO THIS READS THE LOADED RAWS INSTEAD. Our entity was built from two
-- vanilla entities, and every overhaul in the tested stack defines both:
--   EVIL      the goblin civ: diggers, weapons, ammo, armour, shields
--   MOUNTAIN  the dwarven civ: fort tools, trap parts, siege ammo, toys
-- Whatever those two permit in THIS install is added to every goblin civ
-- built from GOBLIN_PLAYABLE. Under vanilla that adds nothing new; under
-- AACO (or any version of it) it adds that overhaul's extra gear.
--
-- HOW. A civ's usable items live in historical_entity.resources
-- (digger_type, weapon_type, ...), filled from the entity raw when the
-- world is made. This adds the missing subtypes to those lists. Additions
-- only: nothing is ever removed, and running it twice adds nothing.
--
-- SIZE. A digger or weapon with a MINIMUM_SIZE above a grown goblin's size
-- is skipped. EVIL's great pick is why: goblins got great picks at embark,
-- cannot wield one, and could not dig (2026-11-28).
--
-- UNTESTED: whether DF's forge and embark screens read resources live. If
-- the new items never appear, they only read them at world creation, and
-- this file can go.
--
-- COST. Once per fort load: one pass over the world's entities, a few
-- short vector walks per goblin civ. Nothing polls.
-- ==========================================

local OUR_ENTITY = 'GOBLIN_PLAYABLE'

-- source entity raw code -> { {raw equipment field, civ resources field}, ... }
local SOURCES = {
    EVIL = {
        { 'digger_id', 'digger_type' },
        { 'weapon_id', 'weapon_type' },
        { 'ammo_id',   'ammo_type' },
        { 'armor_id',  'armor_type' },
        { 'helm_id',   'helm_type' },
        { 'gloves_id', 'gloves_type' },
        { 'shoes_id',  'shoes_type' },
        { 'pants_id',  'pants_type' },
        { 'shield_id', 'shield_type' },
    },
    MOUNTAIN = {
        { 'tool_id',      'tool_type' },
        { 'trapcomp_id',  'trapcomp_type' },
        { 'siegeammo_id', 'siegeammo_type' },
        { 'toy_id',       'toy_type' },
    },
}

-- The fields whose items are wielded, so the size check applies.
local WIELDED = { digger_type = true, weapon_type = true }

-- What the last run added, for the playing-goblins command.
last_report = last_report or 'not run yet'

local function entity_raw(code)
    for _, er in ipairs(df.global.world.raws.entities.all) do
        if er.code == code then return er end
    end
end

-- A grown goblin's size: the largest adult size among the goblin castes.
local function goblin_size()
    for _, cr in ipairs(df.global.world.raws.creatures.all) do
        if cr.creature_id == 'GOBLIN' then
            local size = 0
            for _, caste in ipairs(cr.caste) do
                if caste.misc.adult_size > size then size = caste.misc.adult_size end
            end
            return size
        end
    end
end

-- Can a goblin of this size wield this weapon subtype?
local function wieldable(subtype, size)
    local def = dfhack.items.getSubtypeDef(df.item_type.WEAPON, subtype)
    return def ~= nil and def.minimum_size <= size
end

-- Adds every subtype in from_list that to_list lacks. Returns the count.
local function merge(from_list, to_list, check_size, size)
    local have = {}
    for _, v in ipairs(to_list) do have[v] = true end
    local n = 0
    for _, v in ipairs(from_list) do
        if not have[v] and (not check_size or wieldable(v, size)) then
            to_list:insert('#', v)
            have[v] = true
            n = n + 1
        end
    end
    return n
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
function start()
    local size = goblin_size()
    if not size then
        last_report = 'no GOBLIN creature loaded; nothing done'
        return
    end
    local civs, added = 0, 0
    for _, ent in ipairs(df.global.world.entities.all) do
        if ent.type == df.historical_entity_type.Civilization
                and ent.entity_raw and ent.entity_raw.code == OUR_ENTITY then
            civs = civs + 1
            for code, fields in pairs(SOURCES) do
                local src = entity_raw(code)
                if src then
                    for _, pair in ipairs(fields) do
                        local from = src.equipment[pair[1]]
                        local to = ent.resources[pair[2]]
                        added = added + merge(from, to, WIELDED[pair[2]], size)
                    end
                end
            end
        end
    end
    last_report = ('%d goblin civs, %d item types added'):format(civs, added)
end

function stop() end

function status()
    return last_report
end