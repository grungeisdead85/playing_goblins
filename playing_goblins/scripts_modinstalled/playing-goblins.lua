--@ module = true
-- playing-goblins.lua
-- ==========================================
-- PLAYING GOBLINS: THE SWITCHBOARD AND THE STANDING ORDERS SWITCHES
-- ==========================================
-- The one file DFHack can always see. It does two things, both gated on
-- this mod being in the LOADED world's mod list:
--   1. At map load in fortress mode, starts the butchery engine and the
--      diet switch (internal/playing_goblins/butchery.lua and diet.lua,
--      beside this file in scripts_modinstalled); at map unload, stops
--      them.
--   2. Adds the mod's switches to DF's Standing Orders screen, on the tab
--      that holds DF's own automatic butchering switch: three for butchery,
--      one for the goblin diet.
--   3. Adds a slaughter mark for captives (caged sapients) to
--      the unit's sheet and to the cage's sheet.
--
-- WHY HERE, AND WHY GATED (the layout Ancestry and Refinish Metal use)
-- DFHack registers a script's world-load hook and overlay widgets by
-- loading it as a module, for the scripts on its path. scripts_modactive
-- only joins the path once a world with the mod is loaded, too late for
-- that, so this file lives in scripts_modinstalled. DFHack's Lua state
-- outlives worlds, so the hook stays registered in every world loaded
-- afterwards and must decide for itself whether to act.
-- script-manager's get_active_mods() is scoped to the loaded world, so it
-- is the gate. In a world without this mod nothing here acts.
--
-- THE ENGINE LIVES HERE TOO. It was first put in scripts_modactive, as
-- Ancestry does, and reqscript could not find it in play (2026-11-28).
-- scripts_modinstalled is on the path in every world, and the engine does
-- nothing until start() is called from the gated hook below, so it is
-- just as inert in other worlds.
--
-- Usage:
--   playing-goblins        show whether the engine runs and its switches
-- ==========================================

local scriptmanager = require('script-manager')
local overlay = require('plugins.overlay')
local widgets = require('gui.widgets')

local MOD_ID = 'playing_goblins'   -- must match [ID:...] in info.txt
local HOOK = 'playing_goblins_switchboard'

-- ---- RUNNING STATE ----
-- The module tables are kept from the start, so the stop at map unload
-- never has to look a script up while DFHack rebuilds its paths.
local active = false
local butchery = nil
local diet = nil

local function mod_active_here()
    local ok, list = pcall(scriptmanager.get_active_mods)
    if not ok or type(list) ~= 'table' then return false end
    for _, m in ipairs(list) do
        if m.id == MOD_ID then return true end
    end
    return false
end

-- ==========================================
-- START AND STOP
-- ==========================================
local function start()
    if active then return end
    local ok, err = pcall(function()
        butchery = reqscript('internal/playing_goblins/butchery')
        diet = reqscript('internal/playing_goblins/diet')
        butchery.start()
        diet.start()
    end)
    if ok then
        active = true
    else
        butchery, diet = nil, nil
        dfhack.printerr('playing_goblins: could not start: ' .. tostring(err))
    end
end

local function stop()
    if not active then return end
    active = false
    if butchery then pcall(butchery.stop) end
    if diet then pcall(diet.stop) end
    butchery, diet = nil, nil
end

dfhack.onStateChange[HOOK] = function(sc)
    if sc == SC_MAP_LOADED then
        if not dfhack.isMapLoaded() then return end
        if df.global.gamemode ~= df.game_mode.DWARF then return end
        if not mod_active_here() then return end
        start()
    elseif sc == SC_MAP_UNLOADED then
        stop()
    end
end

-- Loaded while a fortress is already up (DFHack reloading its scripts):
-- act now instead of waiting for a map load that already happened.
if dfhack.isMapLoaded() and df.global.gamemode == df.game_mode.DWARF
        and mod_active_here() then
    start()
end

-- ==========================================
-- THE STANDING ORDERS SWITCHES
-- ==========================================
-- Shown on the Standing Orders tab DF calls AUTOMATED_WORKSHOPS, beside
-- DF's own automatic butchering switch (focus string read in play,
-- 2026-11-28). The default position sits clear of DF's own list (seen in
-- play); gui/overlay can still move it, and the position is kept.
--
-- The switches read the saved state every time they draw, so they always
-- show the loaded fort's settings, and a click writes straight back to it.
--
-- ONE TABLE FOR ALL SWITCHES. Each row names its label, its hotkey and how
-- to read and write it, so the panel is built from this list alone.
-- Livestock comes first and is the only row shown in a fort of another
-- race (goblin_only marks the rest), so it never leaves a gap above it.
local SWITCHES = {
    { id = 'livestock', key = 'CUSTOM_CTRL_L', label = 'Butcher dead livestock (not pets)',
      get = function() return butchery.get_switch('livestock') end,
      set = function(on) butchery.set_switch('livestock', on) end },
    { id = 'outsiders', key = 'CUSTOM_CTRL_E', label = 'Butcher enemies, strangers, wild',
      goblin_only = true,
      get = function() return butchery.get_switch('outsiders') end,
      set = function(on) butchery.set_switch('outsiders', on) end },
    { id = 'own_dead', key = 'CUSTOM_CTRL_O', label = 'Butcher our own dead and pets',
      goblin_only = true,
      get = function() return butchery.get_switch('own_dead') end,
      set = function(on) butchery.set_switch('own_dead', on) end },
    -- options turn this row from On/Off into a named choice
    { id = 'carnivore', key = 'CUSTOM_CTRL_M', label = 'Goblin diet:',
      goblin_only = true,
      options = { { label = 'Carnivorous', value = true, pen = COLOR_RED },
                  { label = 'Omnivorous', value = false, pen = COLOR_GREEN } },
      get = function() return diet.is_carnivore() end,
      set = function(on) diet.set_carnivore(on) end },
}

GoblinSwitches = defclass(GoblinSwitches, overlay.OverlayWidget)
GoblinSwitches.ATTRS{
    desc = 'Playing goblins switches on the Standing Orders screen.',
    default_pos = { x = -45, y = 20 },
    default_enabled = true,
    viewscreens = 'dwarfmode/Info/LABOR/STANDING_ORDERS/AUTOMATED_WORKSHOPS',
    frame = { w = 46, h = #SWITCHES + 1 },
    -- '1' was the three-row butchery panel; a new version resets its frame
    version = '2',
    visible = function() return active and butchery ~= nil and diet ~= nil end,
}

function GoblinSwitches:init()
    local views = {
        widgets.Label{ frame = { t = 0, l = 0 }, text = 'playing_goblins:' },
    }
    for i, sw in ipairs(SWITCHES) do
        -- A row with options is a CycleHotkeyLabel (its own labels); the
        -- rest are On/Off ToggleHotkeyLabels. Both share setOption and
        -- getOptionValue, so render treats them alike.
        local class = sw.options and widgets.CycleHotkeyLabel or widgets.ToggleHotkeyLabel
        views[#views + 1] = class{
            view_id = sw.id,
            frame = { t = i, l = 0 },
            key = sw.key,
            label = sw.label,
            options = sw.options,
            visible = function()
                return not sw.goblin_only or (butchery ~= nil and butchery.is_goblin_fort())
            end,
            on_change = function(on)
                if active then sw.set(on) end
            end,
        }
    end
    self:addviews(views)
end

-- Keep each switch showing the saved value without firing on_change.
function GoblinSwitches:render(dc)
    if active and butchery and diet then
        for _, sw in ipairs(SWITCHES) do
            local w = self.subviews[sw.id]
            local want = sw.get()
            if w and w:getOptionValue() ~= want then w:setOption(want, false) end
        end
    end
    GoblinSwitches.super.render(self, dc)
end

-- ==========================================
-- SLAUGHTER MARK FOR CAPTIVES
-- ==========================================
-- DF has no slaughter order for sapients, but its SlaughterAnimal job takes
-- one once the unit carries the mark (flags2.slaughter), switches or not
-- (seen in play 2026-11-28). The engine turns the parts into food.
-- Two places to set it, since DF's cage sheet does not open the captive's
-- unit sheet (seen in play, 2026-11-28):
--   CaptiveMark  on the unit sheet (focus string from DFHack's keybinding
--                docs), for a caged sapient
--   CageMarks    on a cage, one clickable row per captive inside
-- Positions are first guesses; gui/overlay moves them and keeps the place.

-- Captive marks are a goblin fort feature.
local function engine_ready()
    return active and butchery ~= nil and butchery.is_goblin_fort()
end

CaptiveMark = defclass(CaptiveMark, overlay.OverlayWidget)
CaptiveMark.ATTRS{
    desc = 'Slaughter mark for a caged captive, on its unit sheet.',
    -- In the sheet's header, on the "(Caged)" line, just right of that
    -- word: where the eye already goes on a captive, and the same row on
    -- every tab. (Version 1 sat inside the thoughts box, version 2 on the
    -- bottom border, too easy to miss.) Placed from a 1920x1080 screenshot
    -- (192 x 67 cells of 10 x 16 pixels, the grid Ancestry's sheet link was
    -- placed on): "(Caged)" is row 9 (0-based), columns 109 to 116; the
    -- sheet's icon buttons start at column 141. The label starts at column
    -- 119 and is 21 wide, so its right edge is column 139:
    -- x = -(192 - 139) = -53; row 9 is the 10th from the top: y = 10.
    -- Other resolutions may need gui/overlay.
    default_pos = { x = -53, y = 10 },
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets/UNIT',
    frame = { w = 21, h = 1 },
    version = '3',
    visible = function()
        return engine_ready() and butchery.is_captive(dfhack.gui.getSelectedUnit(true))
    end,
}

function CaptiveMark:init()
    self:addviews{
        widgets.ToggleHotkeyLabel{
            view_id = 'mark',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_K',
            label = 'Slaughter',   -- short: it sits on a border
            initial_option = false,
            on_change = function(on)
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and butchery.is_captive(u) then butchery.set_mark(u, on) end
            end,
        },
    }
end

function CaptiveMark:render(dc)
    local u = dfhack.gui.getSelectedUnit(true)
    local w = self.subviews.mark
    if u and w then
        local want = butchery.get_mark(u)
        if w:getOptionValue() ~= want then w:setOption(want, false) end
    end
    CaptiveMark.super.render(self, dc)
end

-- ---- CAGES ----
-- Registered on every sheet (focus paths match by prefix at a "/"), then
-- shown only when the sheet is for a cage holding a captive. Chains are not
-- covered: see is_captive in butchery.lua. Two
-- panels, because DF lays the sheets out differently (screenshots,
-- 2026-11-28, 1920x1080, 192 x 67 grid):
--   LooseCageMarks  a cage ITEM's sheet: name, a short description, then
--                   empty space, so the panel goes just under the text
--   BuiltMarks      a BUILT cage's sheet: the occupant list
--                   from row 12 down, DFHack's assign button near row 33,
--                   a divider near row 41 and the item's own row 43; the
--                   space under that is empty, so the panel goes there
-- Both share one class (CaptiveList) that differs only in where it sits
-- and how it finds its captives.
local LIST_ROWS = 8   -- a cage rarely holds more; extra captives are not listed
local NAME_WIDTH = 36 -- room for a name before the On/Off value

-- A captive's name for a row: the name as DF shows it (false identities
-- included), nickname kept, profession left off; getReadableName added the
-- profession and the row cut it off mid-word. A name still too long is
-- cut at the last space that fits, so a word is never split.
local function row_name(u)
    local name = dfhack.translation.translateName(dfhack.units.getVisibleName(u))
    if #name <= NAME_WIDTH then return name end
    -- the next character is a space: the first NAME_WIDTH end on a word
    if name:sub(NAME_WIDTH + 1, NAME_WIDTH + 1) == ' ' then return name:sub(1, NAME_WIDTH) end
    local cut = name:sub(1, NAME_WIDTH):match('^(.*%S)%s') or name:sub(1, NAME_WIDTH)
    return cut
end

-- The captives on the current sheet, or nil when it is not ours to show.
local function loose_cage_captives()
    if dfhack.gui.getSelectedBuilding(true) then return nil end
    local it = dfhack.gui.getSelectedItem(true)
    if it and it:getType() == df.item_type.CAGE then return butchery.captives_in(it) end
end

local function built_captives()
    local b = dfhack.gui.getSelectedBuilding(true)
    if not b then return nil end
    if df.building_cagest:is_instance(b) then
        local cage = butchery.cage_item_of(b)
        return cage and butchery.captives_in(cage)
    end
end

CaptiveList = defclass(CaptiveList, overlay.OverlayWidget)
CaptiveList.ATTRS{
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets',
    frame = { w = 46, h = LIST_ROWS + 1 },
    find = DEFAULT_NIL,   -- each panel sets the function that lists captives
}

function CaptiveList:init()
    -- captives is refreshed every frame in render; the rows read it.
    self.captives = {}
    local views = {
        widgets.Label{ frame = { t = 0, l = 0 }, text = 'Slaughter captives (click):' },
    }
    for i = 1, LIST_ROWS do
        views[#views + 1] = widgets.ToggleHotkeyLabel{
            view_id = 'row' .. i,
            frame = { t = i, l = 0 },
            label = function()
                local u = self.captives[i]
                return u and row_name(u) or ''
            end,
            label_width = NAME_WIDTH,
            initial_option = false,
            visible = function() return self.captives[i] ~= nil end,
            on_change = function(on)
                local u = self.captives[i]
                if engine_ready() and u then butchery.set_mark(u, on) end
            end,
        }
    end
    self:addviews(views)
end

function CaptiveList:render(dc)
    self.captives = self.find() or {}
    for i = 1, LIST_ROWS do
        local u, w = self.captives[i], self.subviews['row' .. i]
        if u and w then
            local want = butchery.get_mark(u)
            if w:getOptionValue() ~= want then w:setOption(want, false) end
        end
    end
    CaptiveList.super.render(self, dc)
end

LooseCageMarks = defclass(LooseCageMarks, CaptiveList)
LooseCageMarks.ATTRS{
    desc = 'Slaughter marks for the captives in a cage item, on its sheet.',
    -- The text starts at column 96 and the description ends on row 11
    -- (0-based): start on row 13. 46 wide, right edge column 141:
    -- x = -(192 - 141) = -51; row 13 is the 14th from the top: y = 14.
    default_pos = { x = -51, y = 14 },
    version = '1',
    find = loose_cage_captives,
    visible = function()
        if not engine_ready() then return false end
        local list = loose_cage_captives()
        return list ~= nil and #list > 0
    end,
}

BuiltMarks = defclass(BuiltMarks, CaptiveList)
BuiltMarks.ATTRS{
    desc = 'Slaughter marks for the captives in a built cage, on its sheet.',
    -- Under the item row of the sheet's lower half (row 43, 0-based), with
    -- two blank rows: start on row 46, the 47th from the top: y = 47.
    -- Same columns as the loose cage panel: x = -51.
    default_pos = { x = -51, y = 47 },
    version = '1',
    find = built_captives,
    visible = function()
        if not engine_ready() then return false end
        local list = built_captives()
        return list ~= nil and #list > 0
    end,
}

OVERLAY_WIDGETS = {
    switches = GoblinSwitches,
    captive = CaptiveMark,
    -- 'cage' was the one panel for all cages; renamed so its stored
    -- position is not reused for either new panel
    cagelist = LooseCageMarks,
    builtlist = BuiltMarks,
}

-- ==========================================
-- COMMAND
-- ==========================================
if dfhack_flags.module then return end

if not active then
    print('playing_goblins is not running in this world.')
    return
end
print('playing_goblins butchery: ' .. butchery.status())
print('playing_goblins diet: ' .. (diet.is_carnivore() and 'carnivore' or 'omnivore'))