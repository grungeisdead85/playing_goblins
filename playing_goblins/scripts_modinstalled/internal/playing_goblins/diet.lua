--@ module = true
-- internal/playing_goblins/diet.lua
-- ==========================================
-- PLAYING GOBLINS: CARNIVOROUS GOBLINS SWITCH
-- ==========================================
-- Goblins eat meat only by default: the creature raws give every goblin
-- caste CARNIVORE (meat, not plants) and BONECARN (as vanilla goblins
-- had; the DF wiki says it means eating bones, but no goblin was seen
-- eating bones in play, 2026-11-28). Decided 2026-11-28: carnivore by default,
-- omnivore on a switch, saved per fort.
--
-- HOW THE SWITCH WORKS
--   Off clears both flags at run time; on sets them again. Two places hold
--   them and both are written:
--     1. each goblin caste's raw flags (caste.flags), which DF reads for
--        anyone born or arriving later
--     2. each living goblin's own cached copy (unit.enemy.caste_flags,
--        marked unsaved in df-structures: DF fills it from the raw when the
--        fort loads)
--   DF's item code has separate edibility tests for carnivores and bone
--   eaters (item vmethods isEdibleCarnivore and isEdibleBonecarn), so the
--   two flags are what it goes by.
--
-- WHY IT IS REAPPLIED AT EVERY LOAD
--   DF reads raws from the mod's files when a world loads, so a run time
--   edit never reaches the save. The choice lives in DFHack's site data and
--   is written back into the raws and units every time the fort loads.
--
-- COST. One walk of the active units, at load and when the switch flips.
-- Nothing polls.
-- ==========================================

local utils = require('utils')

local SITE_KEY = 'playing_goblins_diet'
local FLAGS = { 'CARNIVORE', 'BONECARN' }

local function default_state()
    return { carnivore = true }
end

state = state or default_state()

local function save()
    dfhack.persistent.saveSiteData(SITE_KEY, state)
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
end

-- The goblin creature's index in the creature raws, or nil.
local function goblin_race()
    for i, cr in ipairs(df.global.world.raws.creatures.all) do
        if cr.creature_id == 'GOBLIN' then return i, cr end
    end
end

-- Writes the current choice into the raws and every living goblin.
local function apply()
    local race, cr = goblin_race()
    if not race then return 0 end
    local on = state.carnivore and true or false
    for _, caste in ipairs(cr.caste) do
        for _, f in ipairs(FLAGS) do caste.flags[f] = on end
    end
    local n = 0
    for _, u in ipairs(df.global.world.units.active) do
        if u.race == race then
            for _, f in ipairs(FLAGS) do u.enemy.caste_flags[f] = on end
            n = n + 1
        end
    end
    return n
end

function is_carnivore()
    return state.carnivore and true or false
end

function set_carnivore(on)
    state.carnivore = on and true or false
    save()
    apply()
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
function start()
    load()
    apply()
end

-- Nothing to undo: DF reloads the raws from the mod's files with the next
-- world, and the units go with this one.
function stop() end