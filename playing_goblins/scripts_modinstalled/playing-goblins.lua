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
local slavery = nil
local trade = nil
local raids = nil

local function mod_active_here()
    local ok, list = pcall(scriptmanager.get_active_mods)
    if not ok or type(list) ~= 'table' then return false end
    for _, m in ipairs(list) do
        if m.id == MOD_ID then return true end
    end
    return false
end

local function apply_world_pricing()
    local ok, err = pcall(function()
        trade = reqscript('internal/playing_goblins/trade')
        trade.on_world_loaded()
    end)
    if not ok then
        dfhack.printerr('playing_goblins: could not apply petvalues: ' .. tostring(err))
    end
end

-- ==========================================
-- START AND STOP
-- ==========================================
local function start()
    if active then return end
    local ok, err = pcall(function()
        butchery = reqscript('internal/playing_goblins/butchery')
        diet = reqscript('internal/playing_goblins/diet')
        slavery = reqscript('internal/playing_goblins/slavery')
        trade = reqscript('internal/playing_goblins/trade')
        butchery.start()
        diet.start()
        slavery.start()
        trade.start()
        -- Raid captives (raids.lua). After slavery, which it hands captives to.
        raids = reqscript('internal/playing_goblins/raids')
        raids.start()
    end)
    if ok then
        active = true
    else
        if butchery then pcall(butchery.stop) end
        if diet then pcall(diet.stop) end
        if slavery then pcall(slavery.stop) end
        if trade then pcall(trade.stop) end
        if raids then pcall(raids.stop) end
        butchery, diet, slavery, trade, raids = nil, nil, nil, nil, nil
        dfhack.printerr('playing_goblins: could not start: ' .. tostring(err))
    end
end

local function stop()
    if not active then return end
    active = false
    if butchery then pcall(butchery.stop) end
    if diet then pcall(diet.stop) end
    if slavery then pcall(slavery.stop) end
    if trade then pcall(trade.stop) end
    if raids then pcall(raids.stop) end
    butchery, diet, slavery, trade, raids = nil, nil, nil, nil, nil
end

dfhack.onStateChange[HOOK] = function(sc)
    if sc == SC_WORLD_LOADED then
        if not dfhack.isWorldLoaded() then return end
        if not mod_active_here() then return end
        apply_world_pricing()
    elseif sc == SC_MAP_LOADED then
        if not dfhack.isMapLoaded() then return end
        if df.global.gamemode ~= df.game_mode.DWARF then return end
        if not mod_active_here() then return end
        start()
    elseif sc == SC_MAP_UNLOADED then
        stop()
    end
end

-- Loaded while a world or fortress is already up (DFHack reloading its scripts):
-- act now instead of waiting for a load that already happened.
if dfhack.isWorldLoaded() and not dfhack.isMapLoaded() and mod_active_here() then
    apply_world_pricing()
end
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
    { id = 'capture_downed', key = 'CUSTOM_CTRL_S', label = 'Snatch incapacitated sapients',
      goblin_only = true,
      get = function() return slavery.get_capture_downed() end,
      set = function(on) slavery.set_capture_downed(on) end },
    { id = 'capture_downed_beasts', key = 'CUSTOM_CTRL_A', label = 'Snatch incapacitated beasts',
      goblin_only = true,
      get = function() return slavery.get_capture_downed_beasts() end,
      set = function(on) slavery.set_capture_downed_beasts(on) end },
    { id = 'war_uniform', label = 'War slave uniform:',
      goblin_only = true,
      dynamic_options = function()
          local opts = {
              { label = 'Default', value = -1, pen = COLOR_GREY },
              { label = 'Unarmed', value = -2, pen = COLOR_BROWN },
          }
          if slavery and slavery.list_uniform_options then
              for _, uo in ipairs(slavery.list_uniform_options()) do
                  opts[#opts + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
              end
          end
          return opts
      end,
      get = function() return slavery.get_role_uniform('war') end,
      set = function(v) slavery.set_role_uniform('war', v) end },
    { id = 'hunter_uniform', label = 'Hunter slave uniform:',
      goblin_only = true,
      dynamic_options = function()
          local opts = {
              { label = 'Default', value = -1, pen = COLOR_GREY },
              { label = 'Unarmed', value = -2, pen = COLOR_BROWN },
          }
          if slavery and slavery.list_uniform_options then
              for _, uo in ipairs(slavery.list_uniform_options()) do
                  opts[#opts + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
              end
          end
          return opts
      end,
      get = function() return slavery.get_role_uniform('hunter') end,
      set = function(v) slavery.set_role_uniform('hunter', v) end },
    -- Every other slave: clothing and armor only (uniforms.lua header: WORK
    -- SLAVES), so no Unarmed choice; Default is DF's own clothing.
    { id = 'work_uniform', label = 'Work slave uniform:',
      goblin_only = true,
      dynamic_options = function()
          local opts = {
              { label = 'Default', value = -1, pen = COLOR_GREY },
          }
          if slavery and slavery.list_uniform_options then
              for _, uo in ipairs(slavery.list_uniform_options()) do
                  opts[#opts + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
              end
          end
          return opts
      end,
      get = function() return slavery.get_role_uniform('work') end,
      set = function(v) slavery.set_role_uniform('work', v) end },
    { id = 'beast_war_uniform', label = 'War beast uniform:',
      goblin_only = true,
      dynamic_options = function()
          local opts = {
              { label = 'Default', value = -1, pen = COLOR_GREY },
              { label = 'Unarmed', value = -2, pen = COLOR_BROWN },
          }
          if slavery and slavery.list_uniform_options then
              for _, uo in ipairs(slavery.list_uniform_options()) do
                  opts[#opts + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
              end
          end
          return opts
      end,
      get = function() return slavery.get_role_uniform('beast_war') end,
      set = function(v) slavery.set_role_uniform('beast_war', v) end },
    { id = 'beast_work_uniform', label = 'Work beast uniform:',
      goblin_only = true,
      dynamic_options = function()
          local opts = {
              { label = 'Default', value = -1, pen = COLOR_GREY },
          }
          if slavery and slavery.list_uniform_options then
              for _, uo in ipairs(slavery.list_uniform_options()) do
                  opts[#opts + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
              end
          end
          return opts
      end,
      get = function() return slavery.get_role_uniform('beast_work') end,
      set = function(v) slavery.set_role_uniform('beast_work', v) end },
}

GoblinSwitches = defclass(GoblinSwitches, overlay.OverlayWidget)
GoblinSwitches.ATTRS{
    desc = 'Playing goblins switches on the Standing Orders screen.',
    default_pos = { x = -45, y = 20 },
    default_enabled = true,
    viewscreens = 'dwarfmode/Info/LABOR/STANDING_ORDERS/AUTOMATED_WORKSHOPS',
    frame = { w = 46, h = #SWITCHES + 1 },
    version = '7',
    visible = function() return active and butchery ~= nil and diet ~= nil and slavery ~= nil end,
}

function GoblinSwitches:init()
    local views = {
        widgets.Label{ frame = { t = 0, l = 0 }, text = 'playing_goblins:' },
    }
    for i, sw in ipairs(SWITCHES) do
        -- A row with options or dynamic_options is a CycleHotkeyLabel; the
        -- rest are On/Off ToggleHotkeyLabels. Both share setOption and
        -- getOptionValue, so render treats them alike.
        local opts = sw.options or (sw.dynamic_options and sw.dynamic_options()) or nil
        local class = opts and widgets.CycleHotkeyLabel or widgets.ToggleHotkeyLabel
        views[#views + 1] = class{
            view_id = sw.id,
            frame = { t = i, l = 0 },
            key = sw.key,
            label = sw.label,
            options = opts,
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

local function refresh_cycle_options(w, opts)
    if not w or not opts or #opts == 0 then return end
    local cur_opts = w.options or {}
    local same = (#cur_opts == #opts)
    if same then
        for i = 1, #opts do
            if cur_opts[i].value ~= opts[i].value or cur_opts[i].label ~= opts[i].label then
                same = false; break
            end
        end
    end
    if not same then
        local cur_val = w:getOptionValue()
        local has_cur = false
        for i = 1, #opts do
            if opts[i].value == cur_val then has_cur = true; break end
        end
        w.options = opts
        w:setOption(has_cur and cur_val or opts[1].value, false)
    end
end

-- Keep each switch showing the saved value without firing on_change.
function GoblinSwitches:render(dc)
    if active and butchery and diet and slavery then
        for _, sw in ipairs(SWITCHES) do
            local w = self.subviews[sw.id]
            if sw.dynamic_options and w then
                refresh_cycle_options(w, sw.dynamic_options())
            end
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
    return active and butchery ~= nil and slavery ~= nil and butchery.is_goblin_fort()
end

-- Hide unit-sheet overlays when a modal (e.g. Squad kill-order UnitSelector
-- or the full-screen Info screen) is open over a unit sheet.
local function unit_sheet_clear()
    return not dfhack.gui.matchFocusString('dwarfmode/UnitSelector')
        and not dfhack.gui.matchFocusString('dwarfmode/Info')
end

local YES_NO_RED = {
    { label = 'No',  value = false, pen = COLOR_GREY },
    { label = 'Yes', value = true,  pen = COLOR_LIGHTRED },
}
local YES_NO_YELLOW = {
    { label = 'No',  value = false, pen = COLOR_GREY },
    { label = 'Yes', value = true,  pen = COLOR_YELLOW },
}

CaptiveMark = defclass(CaptiveMark, overlay.OverlayWidget)
CaptiveMark.ATTRS{
    desc = 'Slaughter mark for a caged prisoner, on its unit sheet.',
    -- In the blank rows below the yellow activity line, above the sheet tabs.
    -- Matches SlaveUnitAction (x = -52, w = 32) so both left edges sit flush.
    default_pos = { x = -52, y = 11 },
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets/UNIT',
    frame = { w = 32, h = 1 },
    version = '7',
    visible = function()
        return engine_ready() and unit_sheet_clear()
            and butchery.is_captive(dfhack.gui.getSelectedUnit(true))
    end,
}

function CaptiveMark:init()
    self:addviews{
        widgets.CycleHotkeyLabel{
            view_id = 'mark',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_K',
            label = 'Slaughter:',
            options = YES_NO_RED,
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

SlaveUnitAction = defclass(SlaveUnitAction, overlay.OverlayWidget)
SlaveUnitAction.ATTRS{
    desc = 'Enslave, free, or snatch action on a creature\'s unit sheet.',
    -- Directly below CaptiveMark on 1920x1080; left edge clears portrait.
    default_pos = { x = -52, y = 12 },
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets/UNIT',
    frame = { w = 32, h = 2 },
    version = '6',
    visible = function()
        if not engine_ready() or not unit_sheet_clear() then return false end
        local u = dfhack.gui.getSelectedUnit(true)
        return u ~= nil and (slavery.can_enslave(u) or slavery.is_breaking(u)
            or slavery.is_slave(u) or slavery.can_snatch(u)
            or slavery.can_move_off_chain(u) or slavery.is_moving_off_chain(u))
    end,
}

function SlaveUnitAction:init()
    self:addviews{
        widgets.HotkeyLabel{
            view_id = 'enslave',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_E',
            label = 'Enslave',
            auto_width = true,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == nil
            end,
            on_activate = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.enslave(u) end
            end,
        },
        widgets.HotkeyLabel{
            view_id = 'breaking',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_E',
            label = 'Cancel breaking',
            auto_width = true,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.is_breaking(u)
            end,
            on_activate = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.cancel_breaking(u) end
            end,
        },
        widgets.Label{
            view_id = 'breaking_prog',
            frame = { t = 0, l = 24 },
            text = {{ text = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if not (engine_ready() and u) then return '' end
                local done, need = slavery.get_breaking_progress(u)
                return done and ('(%d/%d)'):format(done, need) or ''
            end, pen = COLOR_YELLOW }},
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.is_breaking(u)
            end,
        },
        widgets.Label{
            view_id = 'enslave_nomaster',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no slave master)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_slave_master'
            end,
        },
        widgets.Label{
            view_id = 'enslave_nodung',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no dungeon)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_dungeon'
            end,
        },
        -- Out of the dungeon, Enslave waits: this row brings the prisoner
        -- back with DF's own cage job (cages.lua MOVING A PRISONER).
        widgets.HotkeyLabel{
            view_id = 'enslave_notindung',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_E',
            label = 'Move to dungeon',
            auto_width = true,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'not_in_dungeon'
                    and not slavery.is_moving(u)
            end,
            on_activate = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.move_to_dungeon(u) end
            end,
        },
        widgets.Label{
            view_id = 'enslave_moving',
            frame = { t = 0, l = 0 },
            text = {{ text = 'Moving to dungeon', pen = COLOR_GREY }},
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.is_moving(u)
            end,
        },
        -- A chained prisoner: off the chain into a dungeon cage, by the
        -- cage's own job (cages.lua CHAINS and MOVING A PRISONER).
        widgets.HotkeyLabel{
            view_id = 'chain_move',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_E',
            label = 'Move to cage',
            auto_width = true,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_move_off_chain(u)
                    and not slavery.is_moving(u)
            end,
            on_activate = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.move_to_dungeon(u) end
            end,
        },
        widgets.Label{
            view_id = 'chain_moving',
            frame = { t = 0, l = 0 },
            text = {{ text = 'Moving to cage', pen = COLOR_GREY }},
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.is_moving_off_chain(u)
                    and not u.flags1.caged
            end,
        },
        widgets.Label{
            view_id = 'enslave_notrain',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no training zone)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_training_zone'
            end,
        },
        widgets.HotkeyLabel{
            view_id = 'free',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_U',
            label = 'Free slave',
            auto_width = true,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.is_slave(u)
            end,
            on_activate = function()
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.free(u) end
            end,
        },
        widgets.Label{
            view_id = 'downed_wait',
            frame = { t = 0, l = 0 },
            text = {{ text = 'Incapacitated', pen = COLOR_YELLOW }},
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) == 'hauling'
                    and not slavery.is_being_hauled(u)
            end,
        },
        widgets.Label{
            view_id = 'captured',
            frame = { t = 0, l = 0 },
            text = {{ text = 'Drag to dungeon', pen = COLOR_YELLOW }},
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) == 'hauling'
                    and slavery.is_being_hauled(u)
            end,
        },
        widgets.CycleHotkeyLabel{
            view_id = 'snatch',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_N',
            label = 'Snatch prisoner:',
            options = YES_NO_YELLOW,
            initial_option = false,
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == nil
            end,
            on_change = function(on)
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and u then slavery.set_snatch(u, on) end
            end,
        },
        widgets.Label{
            view_id = 'snatch_nodung',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Snatch prisoner ', pen = COLOR_DARKGREY },
                { text = '(no dungeon)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == 'no_dungeon'
            end,
        },
        widgets.Label{
            view_id = 'snatch_hostile',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Snatch prisoner ', pen = COLOR_DARKGREY },
                { text = '(hostile)', pen = COLOR_LIGHTRED },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == 'hostile'
            end,
        },
        widgets.Label{
            view_id = 'snatch_nocage',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Snatch prisoner ', pen = COLOR_DARKGREY },
                { text = '(no cage)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == 'no_cage'
            end,
        },
        widgets.Label{
            view_id = 'snatch_unreachable',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Snatch prisoner ', pen = COLOR_DARKGREY },
                { text = '(unreachable)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == 'unreachable'
            end,
        },
        widgets.Label{
            view_id = 'snatch_nosnatchers',
            frame = { t = 0, l = 0 },
            text = {
                { text = 'Snatch prisoner ', pen = COLOR_DARKGREY },
                { text = '(no snatchers)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = dfhack.gui.getSelectedUnit(true)
                return engine_ready() and slavery.can_snatch(u)
                    and slavery.get_snatch_mode(u) ~= 'hauling'
                    and slavery.snatch_block_reason(u) == 'no_snatchers'
            end,
        },
    }
end

function SlaveUnitAction:render(dc)
    local u = dfhack.gui.getSelectedUnit(true)
    local w = self.subviews.snatch
    if u and w and slavery then
        local want = slavery.get_snatch(u)
        if w:getOptionValue() ~= want then w:setOption(want, false) end
    end
    local fw = self.subviews.free
    if u and fw and slavery then
        local want_t = (slavery.is_slave(u) and slavery.can_snatch(u)) and 1 or 0
        if fw.frame.t ~= want_t then
            fw.frame.t = want_t
            self:updateLayout()
        end
    end
    SlaveUnitAction.super.render(self, dc)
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
local LIST_ROWS = 4   -- two rows per captive (name, then Slaughter/Enslave): 9 rows total
local NAME_WIDTH = 36 -- the captive's name; Release sits after it on the same row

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
    frame = { w = 46, h = LIST_ROWS * 2 + 1 },
    find = DEFAULT_NIL,   -- each panel sets the function that lists captives
    can_release = false,  -- built cages only: DF's Release job needs a built cage
}

function CaptiveList:init()
    -- captives is refreshed every frame in render; the rows read it.
    self.captives = {}
    self.page = 1
    self.total = 0
    self.last_sel_id = nil
    local views = {
        widgets.Label{ frame = { t = 0, l = 0 }, text = 'Prisoners in cage:' },
        widgets.Label{
            view_id = 'page_info',
            frame = { t = 0, l = 19 },
            text = {{ text = function()
                if self.total <= LIST_ROWS then return '' end
                local s = (self.page - 1) * LIST_ROWS + 1
                local e = math.min(self.total, s + LIST_ROWS - 1)
                return ('(%d-%d/%d)'):format(s, e, self.total)
            end, pen = COLOR_GREY }},
            visible = function() return self.total > LIST_ROWS end,
        },
        widgets.HotkeyLabel{
            view_id = 'prev_page',
            frame = { t = 0, l = 32 },
            label = 'Prev',
            auto_width = true,
            visible = function() return self.total > LIST_ROWS end,
            on_activate = function()
                if self.page > 1 then self.page = self.page - 1 end
            end,
        },
        widgets.HotkeyLabel{
            view_id = 'next_page',
            frame = { t = 0, l = 39 },
            label = 'Next',
            auto_width = true,
            visible = function() return self.total > LIST_ROWS end,
            on_activate = function()
                local max_p = math.max(1, math.ceil(self.total / LIST_ROWS))
                if self.page < max_p then self.page = self.page + 1 end
            end,
        },
    }
    for i = 1, LIST_ROWS do
        local name_row = (i - 1) * 2 + 1
        local act_row  = name_row + 1
        views[#views + 1] = widgets.Label{
            view_id = 'name' .. i,
            frame = { t = name_row, l = 0, w = NAME_WIDTH },
            text = {{ text = function()
                local u = self.captives[i]
                return u and row_name(u) or ''
            end, pen = COLOR_LIGHTCYAN }},
            visible = function() return self.captives[i] ~= nil end,
        }
        -- Release, after the name: the cage posts DF's own Release job and a
        -- worker lets the unit out (slavery.release); "Releasing" until then,
        -- and for a baby until it is a child.
        views[#views + 1] = widgets.HotkeyLabel{
            view_id = 'release' .. i,
            frame = { t = name_row, l = NAME_WIDTH + 1 },
            label = 'Release',
            auto_width = true,
            visible = function()
                local u = self.captives[i]
                return self.can_release and u ~= nil and slavery ~= nil
                    and not slavery.is_releasing(u)
            end,
            on_activate = function()
                local u = self.captives[i]
                if engine_ready() and u then
                    butchery.set_mark(u, false)
                    slavery.release(u)
                end
            end,
        }
        -- "Releasing" until the unit is out. Clicking it takes back a release
        -- still waiting for the game to run (slavery.cancel_release); a freed
        -- baby waiting to grow is not affected.
        views[#views + 1] = widgets.HotkeyLabel{
            view_id = 'releasing' .. i,
            frame = { t = name_row, l = NAME_WIDTH + 1 },
            label = 'Releasing',
            text_pen = COLOR_GREY,
            auto_width = true,
            visible = function()
                local u = self.captives[i]
                return self.can_release and u ~= nil and slavery ~= nil
                    and slavery.is_releasing(u)
            end,
            on_activate = function()
                local u = self.captives[i]
                if engine_ready() and u then slavery.cancel_release(u) end
            end,
        }
        views[#views + 1] = widgets.CycleHotkeyLabel{
            view_id = 'row' .. i,
            frame = { t = act_row, l = 2, w = 16 },
            label = 'Slaughter:',
            options = YES_NO_RED,
            initial_option = false,
            visible = function() return self.captives[i] ~= nil end,
            on_change = function(on)
                local u = self.captives[i]
                if engine_ready() and u then butchery.set_mark(u, on) end
            end,
        }
        views[#views + 1] = widgets.HotkeyLabel{
            view_id = 'enslave' .. i,
            frame = { t = act_row, l = 19 },
            label = 'Enslave',
            auto_width = true,
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == nil
            end,
            on_activate = function()
                local u = self.captives[i]
                if engine_ready() and u then slavery.enslave(u) end
            end,
        }
        views[#views + 1] = widgets.Label{
            view_id = 'enslave_nomaster' .. i,
            frame = { t = act_row, l = 19 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no slave master)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_slave_master'
            end,
        }
        views[#views + 1] = widgets.Label{
            view_id = 'enslave_nodung' .. i,
            frame = { t = act_row, l = 19 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no dungeon)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_dungeon'
            end,
        }
        -- Out of the dungeon, Enslave waits: bring the prisoner back
        -- (cages.lua MOVING A PRISONER).
        views[#views + 1] = widgets.HotkeyLabel{
            view_id = 'enslave_notindung' .. i,
            frame = { t = act_row, l = 19 },
            label = 'Move to dungeon',
            auto_width = true,
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'not_in_dungeon'
                    and not slavery.is_moving(u)
            end,
            on_activate = function()
                local u = self.captives[i]
                if engine_ready() and u then slavery.move_to_dungeon(u) end
            end,
        }
        views[#views + 1] = widgets.Label{
            view_id = 'enslave_moving' .. i,
            frame = { t = act_row, l = 19 },
            text = {{ text = 'Moving to dungeon', pen = COLOR_GREY }},
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.is_moving(u)
            end,
        }
        views[#views + 1] = widgets.Label{
            view_id = 'enslave_notrain' .. i,
            frame = { t = act_row, l = 19 },
            text = {
                { text = 'Enslave ', pen = COLOR_DARKGREY },
                { text = '(no training zone)', pen = COLOR_BROWN },
            },
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.can_enslave(u)
                    and slavery.enslave_block_reason(u) == 'no_training_zone'
            end,
        }
        views[#views + 1] = widgets.HotkeyLabel{
            view_id = 'breaking' .. i,
            frame = { t = act_row, l = 19 },
            label = 'Cancel breaking',
            auto_width = true,
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.is_breaking(u)
            end,
            on_activate = function()
                local u = self.captives[i]
                if engine_ready() and u then slavery.cancel_breaking(u) end
            end,
        }
        views[#views + 1] = widgets.Label{
            view_id = 'breaking_prog' .. i,
            frame = { t = act_row, l = 35 },
            text = {{ text = function()
                local u = self.captives[i]
                if not (u and slavery) then return '' end
                local done, need = slavery.get_breaking_progress(u)
                return done and ('(%d/%d)'):format(done, need) or ''
            end, pen = COLOR_YELLOW }},
            visible = function()
                local u = self.captives[i]
                return u ~= nil and slavery ~= nil and slavery.is_breaking(u)
            end,
        }
    end
    self:addviews(views)
end

function CaptiveList:render(dc)
    local sel = dfhack.gui.getSelectedBuilding(true) or dfhack.gui.getSelectedItem(true)
    local sid = sel and sel.id or -1
    if sid ~= self.last_sel_id then
        self.last_sel_id = sid
        self.page = 1
    end
    local all = self.find() or {}
    self.total = #all
    local max_p = math.max(1, math.ceil(self.total / LIST_ROWS))
    if self.page > max_p then self.page = max_p end
    local slice = {}
    local start_i = (self.page - 1) * LIST_ROWS + 1
    for i = 1, LIST_ROWS do
        slice[i] = all[start_i + i - 1]
    end
    self.captives = slice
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
    desc = 'Slaughter and enslave controls for prisoners in a cage item.',
    -- The text starts at column 96 and the description ends on row 11
    -- (0-based): start on row 13. 46 wide, right edge column 141:
    -- x = -(192 - 141) = -51; row 13 is the 14th from the top: y = 14.
    default_pos = { x = -51, y = 14 },
    version = '2',
    find = loose_cage_captives,
    visible = function()
        if not engine_ready() then return false end
        local list = loose_cage_captives()
        return list ~= nil and #list > 0
    end,
}

BuiltMarks = defclass(BuiltMarks, CaptiveList)
BuiltMarks.ATTRS{
    desc = 'Slaughter, enslave and release controls for prisoners in a built cage.',
    -- Under the item row of the sheet's lower half (row 43, 0-based), with
    -- two blank rows: start on row 46, the 47th from the top: y = 47.
    -- Same columns as the loose cage panel: x = -51.
    default_pos = { x = -51, y = 47 },
    version = '2',
    find = built_captives,
    can_release = true,
    visible = function()
        if not engine_ready() then return false end
        local list = built_captives()
        return list ~= nil and #list > 0
    end,
}

-- ---- CHAINS ----
-- A built chain's sheet: the prisoner on it and Move to cage, the same move
-- as on its unit sheet (cages.lua CHAINS and MOVING A PRISONER), laid out
-- like the cage panels: a heading, the name, then the action row. Placed
-- where BuiltMarks sits, on the guess that DF lays out a chain's sheet like
-- a built cage's (not yet seen in a screenshot); move it with DFHack's
-- overlay editor if it lands on something.
-- A prisoner a worker has already taken off the chain is no longer on it,
-- so the panel goes with it; its unit sheet still shows "Moving to cage".
local function chained_prisoner()
    if not slavery then return nil end
    local b = dfhack.gui.getSelectedBuilding(true)
    if not b or not df.building_chainst:is_instance(b) then return nil end
    local u = b.chained
    if u and (slavery.can_move_off_chain(u) or slavery.is_moving_off_chain(u)) then return u end
end

ChainMarks = defclass(ChainMarks, overlay.OverlayWidget)
ChainMarks.ATTRS{
    desc = 'Move to cage for the prisoner on a built chain.',
    default_pos = { x = -51, y = 47 },
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets',
    frame = { w = 46, h = 3 },
    version = '1',
    visible = function()
        return engine_ready() and chained_prisoner() ~= nil
    end,
}

function ChainMarks:init()
    self:addviews{
        widgets.Label{ frame = { t = 0, l = 0 }, text = 'Prisoner on chain:' },
        widgets.Label{
            frame = { t = 1, l = 0, w = NAME_WIDTH },
            text = {{ text = function()
                local u = chained_prisoner()
                return u and row_name(u) or ''
            end }},
        },
        widgets.HotkeyLabel{
            view_id = 'chain_move',
            frame = { t = 2, l = 2 },
            label = 'Move to cage',
            auto_width = true,
            visible = function()
                local u = chained_prisoner()
                return u ~= nil and not slavery.is_moving(u)
            end,
            on_activate = function()
                local u = chained_prisoner()
                if engine_ready() and u then slavery.move_to_dungeon(u) end
            end,
        },
        widgets.Label{
            view_id = 'chain_moving',
            frame = { t = 2, l = 2 },
            text = {{ text = 'Moving to cage', pen = COLOR_GREY }},
            visible = function()
                local u = chained_prisoner()
                return u ~= nil and slavery.is_moving_off_chain(u)
            end,
        },
    }
end

OVERLAY_WIDGETS = {
    switches = GoblinSwitches,
    captive = CaptiveMark,
    slaveaction = SlaveUnitAction,
    -- 'cage' was the one panel for all cages; renamed so its stored
    -- position is not reused for either new panel
    cagelist = LooseCageMarks,
    builtlist = BuiltMarks,
    chainlist = ChainMarks,
}

local function is_combat_slave_unit(u)
    if not u or not slavery then return false end
    if not (slavery.is_slave(u) or slavery.is_work_beast(u)) then return false end
    return u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER
end

-- Any grown EQUIPS slave or work beast can have a uniform (uniforms.lua header);
-- only combat slaves / combat work beasts get the Unarmed choice.
local function is_uniform_slave_unit(u)
    if not u or not slavery then return false end
    if not (slavery.is_slave(u) or slavery.is_work_beast(u)) then return false end
    if not slavery.caste_flag(u, 'EQUIPS') then return false end
    return u.profession ~= df.profession.BABY and u.profession ~= df.profession.CHILD
end

SlaveUniform = defclass(SlaveUniform, overlay.OverlayWidget)
SlaveUniform.ATTRS{
    desc = 'Uniform selector for a slave on its unit sheet.',
    -- The row above SlaveUnitAction. A negative x anchors the right edge, so
    -- at 36 wide (room for long uniform names) it sits 4 to the right of the
    -- 32-wide rows' x = -52: the left edges line up and clear the portrait.
    -- version 3 drops any position saved for the old x = -52 placement,
    -- which ran under the portrait (2026-12-04).
    default_pos = { x = -48, y = 11 },
    default_enabled = true,
    viewscreens = 'dwarfmode/ViewSheets/UNIT',
    frame = { w = 36, h = 1 },
    version = '3',
    visible = function()
        local u = dfhack.gui.getSelectedUnit(true)
        return engine_ready() and unit_sheet_clear()
            and u ~= nil and not u.flags1.caged
            and is_uniform_slave_unit(u)
    end,
}

function SlaveUniform:init()
    local opts = {
        { label = 'Role Default', value = -999, pen = COLOR_GREY },
        { label = 'Unarmed',      value = -2,   pen = COLOR_BROWN },
    }
    self:addviews{
        widgets.CycleHotkeyLabel{
            view_id = 'unif',
            frame = { t = 0, l = 0 },
            key = 'CUSTOM_CTRL_G',
            label = 'Uniform:',
            options = opts,
            initial_option = -999,
            on_change = function(val)
                local u = dfhack.gui.getSelectedUnit(true)
                if engine_ready() and is_uniform_slave_unit(u) then
                    slavery.set_slave_uniform_override(u, val == -999 and nil or val)
                end
            end,
        },
    }
end

function SlaveUniform:render(dc)
    local u = dfhack.gui.getSelectedUnit(true)
    local w = self.subviews.unif
    if u and w and slavery and slavery.list_uniform_options then
        local built = {
            { label = 'Role Default', value = -999, pen = COLOR_GREY },
        }
        if is_combat_slave_unit(u) then
            built[#built + 1] = { label = 'Unarmed', value = -2, pen = COLOR_BROWN }
        end
        for _, uo in ipairs(slavery.list_uniform_options()) do
            built[#built + 1] = { label = uo.name, value = uo.id, pen = COLOR_YELLOW }
        end
        refresh_cycle_options(w, built)
        local ov = slavery.get_slave_uniform_override(u)
        local want = (ov == nil) and -999 or ov
        local has_want = false
        for i = 1, #built do
            if built[i].value == want then has_want = true; break end
        end
        if not has_want then want = -999 end
        if w:getOptionValue() ~= want then w:setOption(want, false) end
    end
    SlaveUniform.super.render(self, dc)
end

OVERLAY_WIDGETS.slaveuniform = SlaveUniform

-- ==========================================
-- TAKE PRISONERS: THE RAID SWITCH ON DF'S MISSION SCREEN
-- ==========================================
-- One button under DF's own raid options on the world map's mission screen
-- (focus world/MISSION_DETAILS, read in play 2026-12-12), in a small panel
-- of its own like theirs: a gold-edged dark panel holding a button drawn
-- with DF's own button art, the green one when on, the grey one when off.
-- Click it or press Ctrl+P. Shown only for a raid of ours set to Raid,
-- Pillage or Raze; what it does is in raids.lua's header. The raid it sets
-- is the one DF has selected on that screen
-- (viewscreen_worldst.army_controller[selected_ac]).
-- Fitted under DF's options panel (measured from a 1920x1080 screenshot,
-- 2026-12-12, cells 10x16 px): left edge on that panel's left edge (px
-- 1340, column 134), right edge against the "Center on fort" column's frame
-- (px 1730), top row on the row holding that panel's bottom border, so the
-- two panels share it. Right-anchored like DF's panel; gui/overlay moves
-- it. version 7 drops the earlier spots.
--
-- Layout (rows): 0 the top edge, its band right under DF's own bottom
-- border so the two run parallel and touching, 1-3 the button (DF's
-- height), 4 the bottom edge. Columns: 0 and
-- the last are the side edges, 1 and the second last dark, the button
-- between, inset 2 columns from each edge as DF's buttons are.
--
-- HOW THE LABEL SITS ON THE ART (2026-12-12). Tried and failed in play:
--   - a plain letter (pen ch) always paints its cell's background colour,
--     so it sat in a black box on the button;
--   - pen top_of_text / bottom_of_text (letter halves over a sprite) drew
--     no letters at all.
-- Now each letter is drawn as a sprite itself: DF keeps its text font as
-- textures (df.global.init.font.small_font_texpos, one per character), so
-- the letter's texture goes in the foreground over the button art in the
-- background (write_to_lower / keep_lower), as two stacked sprites with no
-- box. Confirmed in play 2026-12-12.
TakePrisoners = defclass(TakePrisoners, overlay.OverlayWidget)
TakePrisoners.ATTRS{
    desc = 'Take prisoners button for raids, on the world map mission screen.',
    default_pos = { x = -20, y = 44 },
    default_enabled = true,
    viewscreens = 'world/MISSION_DETAILS',
    frame = { w = 39, h = 5 },
    version = '7',
    visible = function()
        return engine_ready() and raids ~= nil and raids.mission_screen_raid() ~= nil
    end,
}

-- DF's button art: vanilla_interface graphics_interface.txt, sprite page
-- INTERFACE_BITS (8x12 tiles). Each is a 3x3 block (corners, edges,
-- middle), stretched to the button by repeating its middle column.
--   on : BUTTON_CATEGORY_RECTANGLE_ON at 26,9. Middle (24,124,54), the
--        exact green of DF's raid toggles in a mission screen screenshot.
--   off: BUTTON_CATEGORY_RECTANGLE at 12,16. Middle (78,71,78), the exact
--        grey of DF's raid intents not chosen.
local TAKE_BUTTON_ART = { on = { x = 26, y = 9 }, off = { x = 12, y = 16 } }

-- The panel edge. DF's own window border sprites (BORDER_* on
-- INTERFACE_BITS) have knotted corners several tiles big, too large for a
-- panel this small, so the edge is drawn from pixels in the colours of the
-- band around DF's options panel, sampled from the same screenshot pixel by
-- pixel from the outside in (DF's is 7 sprite pixels thick: the first try
-- at 4 read as a thin border), then the panel's dark fill (28,28,28).
-- Alpha 0 rounds off each outer corner pixel. All four sides have the
-- band, the top one sitting flush under DF's border (2026-12-12: a top row
-- without a band, sharing DF's, did not read as a panel of its own).
-- createTileset reads each pixel as 0xAABBGGRR (bytes R,G,B,A in memory):
-- written as 0xRRGGBBAA the gold came out magenta (2026-12-12).
local function rgba(r, g, b, a)
    return ((a or 255) << 24) | (b << 16) | (g << 8) | r
end
local PANEL_BAND = { rgba(167, 98, 36), rgba(228, 170, 46), rgba(255, 224, 55), rgba(238, 183, 44),
                     rgba(211, 143, 29), rgba(53, 35, 5), rgba(0, 0, 10) }
local PANEL_FILL = rgba(28, 28, 28)
local panel_handles = nil   -- the 9 tiles (3x3: corners, edges, middle), made once

local function panel_tiles()
    if panel_handles then return panel_handles end
    local W, H = 8, 12
    local px = {}
    for ty = 0, 3 * H - 1 do
        for tx = 0, 3 * W - 1 do
            local i, j = tx // W, ty // H      -- which of the 3x3 tiles
            local x, y = tx % W, ty % H        -- pixel inside it
            -- Distance in from the panel's outer edge, for edge tiles only.
            local dx = (i == 0) and x or ((i == 2) and (W - 1 - x) or 99)
            local dy = (j == 0) and y or ((j == 2) and (H - 1 - y) or 99)
            local d = math.min(dx, dy)
            local c = PANEL_BAND[d + 1] or PANEL_FILL
            if dx == 0 and dy == 0 then c = 0 end
            px[#px + 1] = c
        end
    end
    panel_handles = dfhack.textures.createTileset(px, 3 * W, 3 * H, W, H)
    return panel_handles
end

-- The texture DF draws a text character with, or nil.
local function font_tile(ch)
    local t
    pcall(function() t = df.global.init.font.small_font_texpos[ch:byte()] end)
    if t and t > 0 then return t end
    return nil
end

-- The raid on the mission screen, or nil.
local function mission_raid()
    if not (active and raids) then return nil end
    return raids.mission_screen_raid()
end

local TAKE_LABEL = 'Take prisoners'

function TakePrisoners:onRenderBody(dc)
    local ac = mission_raid()
    local on = ac ~= nil and raids.get_take(ac)
    local w, h = dc.width, dc.height
    local graphics = dfhack.screen.inGraphicsMode()

    -- Text mode: plain colour blocks and the label on the button's middle row.
    if not graphics then
        local bg = on and COLOR_GREEN or COLOR_DARKGREY
        dc:fill(0, 0, w - 1, h - 1, { ch = 32, bg = COLOR_BLACK })
        dc:fill(2, 1, w - 3, h - 2, { ch = 32, bg = bg })
        dc:seek(4, 2):string(TAKE_LABEL, { fg = COLOR_WHITE, bg = bg })
        return
    end

    local panel = panel_tiles()
    local art = on and TAKE_BUTTON_ART.on or TAKE_BUTTON_ART.off
    for y = 0, h - 1 do
        local prow = (y == 0) and 0 or ((y == h - 1) and 2 or 1)
        for x = 0, w - 1 do
            local pcol = (x == 0) and 0 or ((x == w - 1) and 2 or 1)
            if prow == 1 and x >= 2 and x <= w - 3 then
                -- The button: art rows 0, 1, 2 on its three rows; column 0
                -- and 2 at its ends, 1 between. Looked up every frame: a
                -- texpos can change when DF reloads its textures.
                local brow = y - 1
                local bcol = (x == 2) and 0 or ((x == w - 3) and 2 or 1)
                local btile = dfhack.screen.findGraphicsTile('INTERFACE_BITS', art.x + bcol, art.y + brow)
                -- Background layer: the panel's dark fill (the art's corner
                -- pixels are transparent), then the button art over it.
                dc:seek(x, y):char(' ', { tile = dfhack.textures.getTexposByHandle(panel[5]), write_to_lower = true })
                -- The label on the middle row, two cells into the button as
                -- DF places it.
                local k = x - 4
                local glyph = (y == 2 and k >= 0 and k < #TAKE_LABEL)
                    and font_tile(TAKE_LABEL:sub(k + 1, k + 1)) or nil
                if glyph then
                    dc:seek(x, y):char(' ', { tile = btile, write_to_lower = true })
                    dc:seek(x, y):char(' ', { tile = glyph, keep_lower = true })
                else
                    dc:seek(x, y):char(' ', { tile = btile, keep_lower = true })
                end
            else
                dc:seek(x, y):char(' ', { tile = dfhack.textures.getTexposByHandle(panel[prow * 3 + pcol + 1]) })
            end
        end
    end
end

function TakePrisoners:onInput(keys)
    if keys.CUSTOM_CTRL_P or (keys._MOUSE_L and self:getMousePos()) then
        local ac = mission_raid()
        if ac then raids.set_take(ac, not raids.get_take(ac)) end
        return true
    end
end

OVERLAY_WIDGETS.takeprisoners = TakePrisoners

-- ==========================================
-- COMMAND
-- ==========================================
if dfhack_flags.module then return end

if not active then
    print('playing_goblins is not running in this world.')
    return
end

local cmd = select(1, ...)
if cmd == 'enslave' or cmd == 'free' or cmd == 'snatch' then
    local u = dfhack.gui.getSelectedUnit(true)
    if not u and cmd == 'enslave' then
        local list = built_captives() or loose_cage_captives()
        u = list and list[1]
    end
    if not u then qerror('Select a unit (or cage) first.') end
    local ok, err
    if cmd == 'enslave' then
        ok, err = slavery.enslave(u)
    elseif cmd == 'free' then
        ok, err = slavery.free(u)
    else
        ok, err = slavery.set_snatch(u, not slavery.get_snatch(u))
    end
    if not ok then qerror(err or 'failed') end
    return
end

print('playing_goblins butchery: ' .. butchery.status())
print('playing_goblins diet: ' .. (diet.is_carnivore() and 'carnivore' or 'omnivore'))
print('playing_goblins slavery: ' .. slavery.status())
print('playing_goblins trade: ' .. trade.status())