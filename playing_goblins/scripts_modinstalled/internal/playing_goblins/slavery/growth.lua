--@ module = true
-- internal/playing_goblins/slavery/growth.lua
-- ==========================================
-- SLAVERY: GROWING UP
-- ==========================================
-- One redraw per stage (baby, child, grown) for slaves, captives being
-- broken in, and anyone else in a cage. Part of slavery.lua (overview and
-- file list there).
--
-- GROWING UP (read from Dwarf Fortress.exe 53.17 and measured 2026-12-03):
--   DF's growth only asks for a portrait redraw (flags4 bit 14), so the
--   map sprite and list icon keep the baby or child body until something
--   else refreshes them. Vanilla does this to every creature that grows up
--   (DF bug 12597, open since 50.11); measured 2026-12-03, a slave needed a
--   manual redraw at both steps.
--   Growth inside a cage: DF asks for a redraw when a unit straps or draws
--   gear, changes profession or transforms, not when it grows, and a caged
--   unit does none of those (measured 2026-12-03: a caged human child kept
--   the baby sprite until redrawn).
--   redraw() has poll() ask DF for one redraw whenever a slave or a captive
--   being broken in changes stage, and scan_cages() does the same for
--   anyone else in a cage. Safe for babies and children because they carry
--   no SLAVE link (links.lua header), so both of DF's bakers pick the same
--   layer set.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery = reqscript('internal/playing_goblins/slavery')

-- True for a baby or child.
function is_juvenile_unit(u)
    return u.profession == df.profession.BABY or u.profession == df.profession.CHILD
end

-- Stages of the units scan_cages() watches, keyed by unit id (runtime only).
local caged = {}

-- Called by slavery.stop().
function reset()
    caged = {}
end

-- ---- GROWING UP: ONE REDRAW PER STAGE ----
-- poll() calls redraw() for every slave and every captive being broken in,
-- and scan_cages() for anyone else in a cage. rec.stage holds the stage
-- last seen; when it changes, DF is asked for one redraw through the flag
-- DF itself uses (header above). A record with no stage yet (new, or from
-- an older version) only stores it. redraw() returns true when rec
-- changed, so the caller saves.
function redraw(u, rec)
    local stage = (u.profession == df.profession.BABY and 'baby')
        or (u.profession == df.profession.CHILD and 'child')
        or 'grown'
    if rec.stage == stage then return false end
    if rec.stage ~= nil then
        u.flags4.any_texture_must_be_refreshed = true
    end
    rec.stage = stage
    return true
end

-- Anyone in a cage who is not a slave or a captive being broken in (a
-- captive still waiting, a caged pet): their stages live in the caged table,
-- keyed by unit id, runtime only, because a load redraws every unit anyway
-- (texpos starts empty). Units that leave the cages drop out.
function scan_cages()
    local seen = {}
    for _, cage in ipairs(df.global.world.items.other.CAGE) do
        for _, ref in ipairs(cage.general_refs) do
            if df.general_ref_contains_unitst:is_instance(ref) then
                local cu = df.unit.find(ref.unit_id)
                if cu and not dfhack.units.isDead(cu) and not slavery.is_slave(cu)
                    and not slavery.state.breaking[tostring(cu.id)] then
                    local rec = caged[cu.id]
                    if not rec then
                        rec = {}
                        caged[cu.id] = rec
                    end
                    redraw(cu, rec)
                    seen[cu.id] = true
                end
            end
        end
    end
    for id in pairs(caged) do
        if not seen[id] then caged[id] = nil end
    end
end
