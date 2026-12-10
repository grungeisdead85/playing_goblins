--@ module = true
-- internal/playing_goblins/slavery/links.lua
-- ==========================================
-- SLAVERY: HISTORICAL FIGURES AND ENTITY LINKS
-- ==========================================
-- Promotion to historical figure, entity links (member, slave, former
-- slave) with their history events, site positions, and leaving the fort
-- government. Part of slavery.lua (overview and file list there).
--
-- HISTORICAL FIGURES AND BIRTHS (measured 2026-12-02/12-03, and read
-- from Dwarf Fortress.exe 53.17: playing_goblins/PG_Disassembly_53.17.md):
--   Vanilla spawns caravan guards and cavern dwellers at hf = -1 (merchants
--   get one). DF's birth code promotes the newborn BEFORE it writes the
--   newborn's Mother / Father ids, then links the baby to the mother's
--   hist_figure_id as it is at that moment; with an hf = -1 mother the
--   link is silently skipped and nothing promotes her (U7596: no mother
--   in Relations). Slaves that already had an hf (U7491, U7494) got native
--   family links, so our flags do not block it.
--   The fix is DF's own promotion routine: unit vmethod create_nemesis
--   (unitst vtable slot 4), with the arguments DF's work animal screen
--   and adoption use (important 0, inplay 1, just_born false). It builds
--   the historical figure, nemesis record and IS_NEMESIS ref, sets both
--   important_historical_figure flags, does nothing if already promoted,
--   and also promotes the unit's loaded Mother, Father and Spouse.
--   Confirmed from Lua 2026-12-03: hf -1 -> HF12836 / nemesis 7816,
--   entity links [member of the unit's civ]. promote_to_histfig() is
--   called when a captive starts breaking in, when enslaved, and at load.
--   Do NOT build historical figures by hand (modtools/create-unit's
--   createFigure leaves the nemesis record and unit refs incomplete, and
--   Ancestry walks histfig family links).
--
-- SPRITES AND THE SLAVE LINK (read from Dwarf Fortress.exe 53.17 and
-- measured 2026-12-03; addresses and details in PG_Disassembly_53.17.md):
--   Two DF routines bake the same unit map sprite and list icon
--   (unit.texpos, sheet_icon_texpos). Each bakes only when they are empty
--   or flags4.any_texture_must_be_refreshed is set, and the bake clears
--   that flag, so whichever runs first after a refresh decides the sprite
--   until the next refresh:
--     - Map drawing (0x1413AEBF0, picker 0x1406F11D0) first reads the
--       unit's historical figure. A SLAVE entity link with link_strength
--       above 0 (or a PRISONER entity link / IMPRISONER hf link) makes the
--       picker want a layer set keyed to that link AND the profession.
--       Vanilla graphics have no such layer sets, so it falls back to
--       LAYER_SET:DEFAULT, the adult body.
--     - Unit lists and sheet icons (0x1406EFB50, from about a dozen UI
--       call sites) never pass a link, so they pick by profession:
--       LAYER_SET:BABY or LAYER_SET:CHILD.
--   A baby or child with a SLAVE link therefore comes out adult or baby
--   depending on which routine got to it first. The portrait has its own
--   picker (0x1401BC220) that falls back to the profession, so it always
--   shows the baby. Measured on slave babies: link_strength 0 + refresh
--   gave a baby every time; 100 + refresh gave adult or baby.
--   The layer-set choice does not depend on CAN_SPEAK, PET, the TRAINABLE
--   flags or age.
--   So a baby or child slave gets no SLAVE entity link; the grow-up branch
--   of poll() (slavery.lua, section 1) adds it, with its history event,
--   once the slave is grown. breaking.reapply_slaves() takes the link off
--   juvenile slaves made by older versions and has DF redraw them once.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery = reqscript('internal/playing_goblins/slavery')
local utils = require('utils')

-- DF's entity link classes and link types.
local SlaveLink       = df.histfig_entity_link_slavest
local FormerSlaveLink = df.histfig_entity_link_former_slavest
LINK_TYPE       = df.histfig_entity_link_type

local function has_link(hf, cls, entity_id)
    for _, l in ipairs(hf.entity_links) do
        if cls:is_instance(l) and l.entity_id == entity_id then return true end
    end
    return false
end

function link_event(add, entity_id, hf_id, link_type, position_id)
    if link_type == nil then return end
    local ev = add and df.history_event_add_hf_entity_linkst:new()
                    or df.history_event_remove_hf_entity_linkst:new()
    ev.year = df.global.cur_year
    ev.seconds = df.global.cur_year_tick
    ev.civ = entity_id
    ev.histfig = hf_id
    ev.link_type = link_type
    ev.position_id = position_id or -1
    ev.id = df.global.hist_event_next_id
    df.global.world.history.events:insert('#', ev)
    df.global.hist_event_next_id = df.global.hist_event_next_id + 1
end

function convert_links(hf, entity_id, from_cls, to_cls)
    local changed = false
    for k = #hf.entity_links - 1, 0, -1 do
        local l = hf.entity_links[k]
        if from_cls:is_instance(l) and l.entity_id == entity_id then
            local nl = to_cls:new()
            nl.entity_id = entity_id
            nl.link_strength = l.link_strength
            hf.entity_links[k] = nl
            l:delete()
            changed = true
        end
    end
    return changed
end

function remove_hf_from_entity(hf, entity_id)
    local en = df.historical_entity.find(entity_id)
    if not en then return end
    utils.erase_sorted(en.histfig_ids, hf.id)
    utils.erase_sorted(en.hist_figures, hf, 'id')
    if hf.nemesis_id >= 0 then
        utils.erase_sorted(en.nemesis_ids, hf.nemesis_id)
    end
end

function join_entity(hf, entity_id)
    local en = df.historical_entity.find(entity_id)
    if not en or has_link(hf, df.histfig_entity_link_memberst, entity_id) then return end
    local link = df.histfig_entity_link_memberst:new()
    link.entity_id = entity_id
    link.link_strength = 100
    hf.entity_links:insert('#', link)
    utils.insert_sorted(en.histfig_ids, hf.id)
    utils.insert_sorted(en.hist_figures, hf, 'id')
    if hf.nemesis_id >= 0 then
        utils.insert_sorted(en.nemesis_ids, hf.nemesis_id)
    end
    link_event(true, entity_id, hf.id, LINK_TYPE.MEMBER)
end

function leave_fort_government(hf)
    local gid = df.global.plotinfo.group_id
    local changed = false
    for k = #hf.entity_links - 1, 0, -1 do
        local l = hf.entity_links[k]
        if df.histfig_entity_link_memberst:is_instance(l) and l.entity_id == gid then
            hf.entity_links:erase(k)
            l:delete()
            changed = true
        end
    end
    if changed then
        remove_hf_from_entity(hf, gid)
        link_event(false, gid, hf.id, LINK_TYPE.MEMBER)
    end
end

-- Adds our SLAVE entity link (strength 100) with its history event. Not for
-- babies or children: DF draws a juvenile with a SLAVE link as an adult
-- (header above), so callers skip it until poll()'s grow-up branch.
-- Like DF's own entity-link add (0x140BAFBB0), a FORMER_SLAVE link to the
-- same civ comes off first and its strength carries over if higher, so a
-- freed slave taken again is listed as a slave, not as both.
function add_slave_link(hf, civ_id)
    if not SlaveLink or has_link(hf, SlaveLink, civ_id) then return end
    local strength = 100
    if FormerSlaveLink then
        for k = #hf.entity_links - 1, 0, -1 do
            local l = hf.entity_links[k]
            if FormerSlaveLink:is_instance(l) and l.entity_id == civ_id then
                if l.link_strength > strength then strength = l.link_strength end
                hf.entity_links:erase(k)
                l:delete()
            end
        end
    end
    local link = SlaveLink:new()
    link.entity_id = civ_id
    link.link_strength = strength
    hf.entity_links:insert('#', link)
    link_event(true, civ_id, hf.id, LINK_TYPE.SLAVE)
end

function end_slave_link(hf, civ_id)
    if not SlaveLink or not FormerSlaveLink then return end
    if convert_links(hf, civ_id, SlaveLink, FormerSlaveLink) then
        link_event(false, civ_id, hf.id, LINK_TYPE.SLAVE)
    end
end

-- Records a prior enslaver (e.g. a slaver caravan civ we bought a pre-broken
-- slave from) without duplicating an existing SLAVE or FORMER_SLAVE link.
function add_former_slave_link(hf, civ_id)
    if not hf or not FormerSlaveLink or not civ_id or civ_id < 0 then return end
    if (SlaveLink and has_link(hf, SlaveLink, civ_id))
        or has_link(hf, FormerSlaveLink, civ_id) then
        return
    end
    local link = FormerSlaveLink:new()
    link.entity_id = civ_id
    link.link_strength = 100
    hf.entity_links:insert('#', link)
end

-- Logs a clean Settled (state = 1) CHANGE_HF_STATE history event when a sold
-- slave or captive departs with a caravan for one of the buying civ's sites.
function record_sold_departure(hf, dest_site_id)
    if not hf or not dest_site_id or dest_site_id < 0 then return false end
    local ok = pcall(function()
        local ev = df.history_event_change_hf_statest:new()
        ev.year = df.global.cur_year
        ev.seconds = df.global.cur_year_tick
        ev.hfid = hf.id
        ev.state = 1 -- Settled
        ev.site = dest_site_id
        pcall(function() ev.subregion = -1 end)
        pcall(function() ev.feature_layer = -1 end)
        ev.id = df.global.hist_event_next_id
        df.global.world.history.events:insert('#', ev)
        df.global.hist_event_next_id = df.global.hist_event_next_id + 1
    end)
    return ok
end

-- Takes our SLAVE entity link off a juvenile slave's figure, with a history
-- event (header above). Only reapply_slaves() needs it, for juvenile slaves made
-- by versions that linked them at birth. Returns true if a link was removed.
function remove_slave_link(hf, civ_id)
    if not SlaveLink then return false end
    local removed = false
    for k = #hf.entity_links - 1, 0, -1 do
        local l = hf.entity_links[k]
        if SlaveLink:is_instance(l) and l.entity_id == civ_id then
            hf.entity_links:erase(k)
            l:delete()
            removed = true
        end
    end
    if removed then link_event(false, civ_id, hf.id, LINK_TYPE.SLAVE) end
    return removed
end

function unassign_positions(u)
    local hf = df.historical_figure.find(u.hist_figure_id)
    if not hf then return end
    local nps = dfhack.units.getNoblePositions(u)
    if not nps then return end
    for _, np in ipairs(nps) do
        local a, ent, pos = np.assignment, np.entity, np.position
        if a.histfig == hf.id then a.histfig = -1 end
        if a.histfig2 == hf.id then a.histfig2 = -1 end
        for k = #hf.entity_links - 1, 0, -1 do
            local l = hf.entity_links[k]
            if df.histfig_entity_link_positionst:is_instance(l)
                and l.entity_id == ent.id and l.assignment_id == a.id then
                local start_year = l.start_year
                hf.entity_links:erase(k)
                l:delete()
                hf.entity_links:insert('#', {
                    new = df.histfig_entity_link_former_positionst,
                    assignment_id = a.id,
                    start_year = start_year,
                    end_year = df.global.cur_year,
                    entity_id = ent.id,
                    link_strength = 100,
                })
            end
        end
        link_event(false, ent.id, hf.id, LINK_TYPE.POSITION, pos.id)
    end
end

-- Makes u a historical figure through DF's own routine (header above), so DF
-- can link her children to her at birth. Returns u's historical figure,
-- or nil if DF made none. Already promoted units are returned untouched.
function promote_to_histfig(u)
    if u.hist_figure_id < 0 then
        local ok, err = pcall(function() u:create_nemesis(0, 1, false) end)
        if not ok then slavery.log_error('promote_to_histfig', err) end
    end
    return df.historical_figure.find(u.hist_figure_id)
end
