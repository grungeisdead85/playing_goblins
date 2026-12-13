--@ module = true
-- internal/playing_goblins/raids.lua
-- ==========================================
-- PLAYING GOBLINS: RAID CAPTIVES
-- ==========================================
-- A raid sent from the world map with "Take prisoners" on can bring people
-- home. They are taken from whoever still lives at the raided site after
-- the battle, ride home inside the raiding army, walk in at the map edge
-- with the raiders, and are hauled to the dungeon like any other captive.
--
-- THE SWITCH
--   playing-goblins.lua puts a "Take prisoners" toggle on DF's mission
--   screen (world/MISSION_DETAILS) for Raid, Pillage and Raze
--   (invasion intents RAID, PILLAGE, OBLITERATION: the ones with a trip
--   home). On for every such raid unless the player turns it off, like
--   DF's own raid options; only the off choice is kept, per army
--   controller id in state.take, saved with the site. Raids are found by a
--   scan every 100 ticks (state.watch) rather than by the switch.
--
-- MEASURED 53.17 (pg-raid-probe and pg-site-probe, 2026-12-12)
--   - The battle is settled off the map in one tick, and RETURNING_HOME is
--     set in that same tick. Its events land in the controller's mission
--     report (mission_report.campaigns[].event_id).
--   - Every named adult who fights can die (site488: all 4 of a 4-person
--     garrison, twice). Nameless inhabitants (world_site.populace.
--     inhabitants) are never in the battle, and children were left alive
--     (site367 Coppertan: 9 named before, 4 children after, 7 nameless
--     untouched). So the pool is read AFTER the battle and the battle is
--     never touched.
--   - A named figure added to the returning army's members
--     (army.members, army_nemesisst, fields copied from a raider) walks in
--     with the raiders in the same tick, as himself (same unit, name and
--     figure), flagged visitor and guest, civ = his own (hf7235).
--   - A nameless group added to the army (army.squads, army_popst) walks
--     in as fort-owned tame units: civ = ours, hf = -1, no name, listed as
--     resident and livestock at once. The spoils report lists them.
--   - Copying the inhabitants' whole pop spec into that group (first raid
--     test, 2026-12-12) carried their squad fields along: DF then made the
--     arrival a figure (hf8627) in the site's own squad 17. So the group
--     gets only race, entity population and controlling civ, the set the
--     probe test used.
--   - Arrivals come in flagged inactive and incoming, like the raiders.
--     Touching one before DF activates it loses it: a nameless captive
--     handled after a 100-tick timeout while still inactive, with its
--     incoming flag cleared by us, never walked in and was listed in
--     Dead/Missing as deceased though alive (2026-12-12, Ak Corudvesh).
--     So nothing is done to an arrival until DF clears inactive itself,
--     and incoming is left to DF.
--
-- WHO GETS TAKEN, AND HOW MANY
--   Modelled on DF's own abduction mission (mode 0 of the mission resolver
--   FUN_140fba3a0, read 2026-12-12): each abductor makes a sneak-based try
--   and is paired with one target. Here:
--     - Only a raid that got in takes anyone: its mission report holds a
--       WAR_PLUNDERED_SITE or WAR_DESTROYED_SITE event for the site (won
--       the fight), or SNEAK_INTO_SITE (got in unseen; a Raid's aim, and
--       there is no fight then). Three Coppertan raids, 2026-12-12: a lost
--       fight (tactics 32 vs 41, no plunder event), a sneak-in with plunder,
--       a sneak-in that found nothing to loot (ENTITY_SEARCHED_SITE result
--       0, no plunder event). Only the lost fight should come home empty.
--     - Each raider still alive makes one try. Chance in percent:
--       BASE_CHANCE + PER_SNEAK x his Sneak skill level + the raid's
--       tactics margin (ours minus theirs, from TACTICAL_SITUATION) /
--       TACTICS_DIV, the margin part kept within +-TACTICS_CAP, the whole
--       kept within 0..MAX_CHANCE. Six unskilled raiders with a small
--       tactics edge come home with about one prisoner; often none.
--     - Each success takes one person at random from the survivors:
--       named residents still alive, and each nameless inhabitant.
--     - Never more than the dungeon has empty built cages right then, so
--       nobody comes home to a fort with nowhere to put them.
--
-- THE RECORD (what DF's abduction does, 2026-12-12 notes)
--   Named, at capture: a HIST_FIGURE_ABDUCTED event (target, snatcher,
--   site), also listed in the raid's mission report; MEMBER entity links
--   made FORMER_MEMBER without events, and the figure taken off those
--   entities' lists (as FUN_140bae090 with write_event 0); site links
--   cleared; taken off the site's resident list.
--   Nameless, at capture: the site's inhabitant count goes down. On
--   arrival: a name from DF's own generator, a figure through DF's own
--   routine (links.promote_to_histfig, unit:create_nemesis), then the same
--   event and link changes as a named captive.
--   Not done: DF also adds PRISONER/IMPRISONER figure links. An IMPRISONER
--   link makes DF draw a child with the adult sprite (links.lua header:
--   SPRITES AND THE SLAVE LINK), and children are much of the pool, so the
--   fort's slavery records the captivity instead (SLAVE link on
--   enslaving). Squad and position links of a captured adult are left
--   alone (DF removes those through routines not yet read).
--
-- ON ARRIVAL
--   Once the unit is active on the map, slavery.take_raid_captive puts it
--   in the same state as a downed outsider being hauled (snatching.lua
--   subdue_and_assign): pacified, assigned to an empty dungeon cage, its
--   own civ remembered for breaking in. If no cage is free it waits and
--   tries again each poll.
-- ==========================================

local repeatUtil = require('repeat-util')
local utils = require('utils')

-- The slavery engine and its figure-link helpers.
local slavery = reqscript('internal/playing_goblins/slavery')
local links   = reqscript('internal/playing_goblins/slavery/links')
local cages   = reqscript('internal/playing_goblins/slavery/cages')

local SITE_KEY   = 'playing_goblins_raids'
local REPEAT_KEY = 'playing_goblins_raids'

-- Every 10 ticks: the battle-to-return gap was ~140 ticks in the probes,
-- so a slower poll can miss the moment the raid turns for home.
local POLL_TICKS = 10

-- ---- CAPTURE ODDS (percent; see WHO GETS TAKEN in the header) ----
BASE_CHANCE  = 15
PER_SNEAK    = 3
TACTICS_DIV  = 4
TACTICS_CAP  = 10
MAX_CHANCE   = 60

-- If the mission report has no events yet when RETURNING_HOME is seen,
-- wait this many ticks for them before deciding with what is there.
local REPORT_WAIT_TICKS = 200
-- A captive that has not arrived after this long (the raiders died on the
-- road, say) is dropped from the watch.
local ARRIVAL_EXPIRE_TICKS = 1200 * 28 * 4

-- Invasion intents with a trip home: Raid, Pillage, Raze.
local function capture_intents()
    local t = {}
    for _, name in ipairs({ 'RAID', 'PILLAGE', 'OBLITERATION' }) do
        local v = df.invasion_intent_type[name]
        if v ~= nil then t[v] = true end
    end
    return t
end
local CAPTURE_INTENTS = capture_intents()

-- ==========================================
-- STATE
-- ==========================================
local function default_state()
    return {
        -- [tostring(ac_id)] = false: "Take prisoners" turned off for that
        -- raid. No entry means on.
        take = {},
        -- [tostring(ac_id)] = true: a raid of ours that comes home, being watched
        watch = {},
        -- [tostring(ac_id)] = { home_tick = first tick seen returning }
        returning = {},
        -- [tostring(ac_id)] = true: captures decided for that raid
        resolved = {},
        -- Captives on their way home:
        --   { kind = 'named', hf = id, orig_civ =, site =, snatcher =,
        --     title = mission report title, since = tick, cage_warned = bool }
        --   { kind = 'nameless', race =, left = count still to come,
        --     orig_civ =, site =, snatchers = {hf ids}, title =, since =,
        --     known = {[tostring(unit id)] = true} units on the map before }
        pending = {},
        -- [tostring(captor hf)] = { since = tick, x, y, z = where he waits,
        --   captive = unit id once handed over }: raiders who took someone,
        --   held at the map edge until their captive arrives, then given that
        --   captive's cage job (CAPTORS, below)
        captors = {},
    }
end

state = state or default_state()
running = running or false

local function save()
    if dfhack.isMapLoaded() and dfhack.world.isFortressMode() then
        dfhack.persistent.saveSiteData(SITE_KEY, state)
    end
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
    state.take = state.take or {}
    state.watch = state.watch or {}
    state.returning = state.returning or {}
    state.resolved = state.resolved or {}
    state.pending = state.pending or {}
    state.captors = state.captors or {}
end

-- ==========================================
-- HELPERS
-- ==========================================
local function now_ticks() return slavery.now_ticks() end

local function find_ac(id)
    local ok, ac = pcall(function() return df.army_controller.find(id) end)
    if ok and ac then return ac end
    for _, a in ipairs(df.global.world.army_controllers.all) do
        if a.id == id then return a end
    end
    return nil
end

local function armies_of(ac)
    local out = {}
    for _, a in ipairs(df.global.world.armies.all) do
        if a.controller_id == ac.id then out[#out + 1] = a end
    end
    return out
end

local function is_fort_entity(id)
    return id == df.global.plotinfo.civ_id or id == df.global.plotinfo.group_id
end

-- A site raid of ours with an intent that comes home.
local function is_capture_raid(ac)
    if not ac or ac.goal ~= df.army_controller_goal_type.SITE_INVASION then return false end
    if not is_fort_entity(ac.entity_id) then return false end
    local d = ac.data.goal_site_invasion
    return d ~= nil and CAPTURE_INTENTS[d.invasion_intent] == true
end

-- The civ that holds the site now: the current owner, or the civ above it
-- (its PARENT link). world_site.civ_id is the builder, which can be long
-- gone (site488: built by goblin civ 630, held under human civ 513).
local function current_civ_id(site)
    local owner = df.historical_entity.find(site.cur_owner_id)
    if not owner then return site.civ_id end
    for _, l in ipairs(owner.entity_links) do
        if l.type == df.entity_entity_link_type.PARENT then
            local civ = df.historical_entity.find(l.target)
            if civ then return civ.id end
        end
    end
    return owner.id
end

local function site_name(site_id)
    local s = df.world_site.find(site_id)
    if not s then return 'a far site' end
    return dfhack.translation.translateName(s.name, true)
end

-- Empty built cages in dungeon zones right now (reachability is checked
-- later, by the haul itself).
local function free_dungeon_cages()
    local n = 0
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        if b:getBuildStage() >= b:getMaxBuildStage()
            and #b.assigned_units == 0
            and not cages.cage_occupied(b)
            and cages.is_in_dungeon(b) then
            n = n + 1
        end
    end
    return n
end

-- Every history event id in a mission report.
local function report_events(report)
    local ids = {}
    if not report then return ids end
    pcall(function()
        for _, c in ipairs(report.campaigns) do
            for j = 0, c.events_count - 1 do ids[#ids + 1] = c.event_id[j] end
        end
    end)
    return ids
end

-- Lists an event in a mission report's last campaign, so DF's own report
-- screen shows it with the battle. A campaign holds 64 events at most.
local function add_to_report(report, ev)
    if not report then return end
    pcall(function()
        local c = report.campaigns[#report.campaigns - 1]
        if c and c.events_count < 64 then
            local n = c.events_count
            c.event_id[n] = ev.id
            c.event_year[n] = ev.year
            c.event_year_tick[n] = ev.seconds
            c.events_count = n + 1
        end
    end)
end

-- The finished report with this title (the controller and its report pointer
-- are gone by the time the raiders are home).
local function find_report(title)
    if not title then return nil end
    local list = df.global.world.status.mission_reports
    for i = #list - 1, 0, -1 do
        if list[i].title == title then return list[i] end
    end
    return nil
end

-- ==========================================
-- THE RECORD
-- ==========================================
-- HIST_FIGURE_ABDUCTED, the event DF's abduction writes (FUN_140a84530):
-- target, snatcher, site, region, layer.
local function abduction_event(target_hf, snatcher_hf, site_id)
    local ev = df.history_event_hist_figure_abductedst:new()
    ev.year = df.global.cur_year
    ev.seconds = df.global.cur_year_tick
    ev.target = target_hf
    ev.snatcher = snatcher_hf or -1
    ev.site = site_id or -1
    ev.region = -1
    ev.layer = -1
    ev.id = df.global.hist_event_next_id
    df.global.world.history.events:insert('#', ev)
    df.global.hist_event_next_id = df.global.hist_event_next_id + 1
    return ev
end

-- What DF's link step does to an abducted figure (FUN_140bae090 with
-- write_event 0): each MEMBER link becomes FORMER_MEMBER, no event, and the
-- figure comes off that entity's figure and nemesis lists. Then its site
-- links are cleared (FUN_14061b080, after the capture).
local function record_taken(hf)
    local member, former = df.histfig_entity_link_memberst, df.histfig_entity_link_former_memberst
    local ents = {}
    for _, l in ipairs(hf.entity_links) do
        if member:is_instance(l) then ents[#ents + 1] = l.entity_id end
    end
    for _, eid in ipairs(ents) do
        links.convert_links(hf, eid, member, former)
        links.remove_hf_from_entity(hf, eid)
    end
    pcall(function()
        for k = #hf.site_links - 1, 0, -1 do
            local l = hf.site_links[k]
            hf.site_links:erase(k)
            l:delete()
        end
    end)
end

-- ==========================================
-- DECIDING THE CAPTURES (when the raid turns for home)
-- ==========================================
-- Won, and our tactics margin, from the mission report's events.
local function raid_result(ac, raider_hfs)
    local won, margin = false, 0
    for _, id in ipairs(report_events(ac.mission_report)) do
        local ev = df.history_event.find(id)
        -- pcall: an event type without these fields is skipped, not fatal.
        if ev then pcall(function()
            local t = ev:getType()
            if (t == df.history_event_type.WAR_PLUNDERED_SITE
                or t == df.history_event_type.WAR_DESTROYED_SITE
                or t == df.history_event_type.SNEAK_INTO_SITE)
                and ev.site == ac.site_id and is_fort_entity(ev.attacker_civ) then
                won = true
            elseif t == df.history_event_type.TACTICAL_SITUATION and ev.site == ac.site_id then
                -- Either side can be "a"; ours is the one whose tactician rode with us.
                if raider_hfs[ev.a_tactician_hfid] then
                    margin = ev.a_tactics_roll - ev.d_tactics_roll
                elseif raider_hfs[ev.d_tactician_hfid] then
                    margin = ev.d_tactics_roll - ev.a_tactics_roll
                end
            end
        end) end
    end
    return won, margin
end

-- The raiders still alive in the returning armies, with their figures.
local function living_raiders(ac)
    local list, set = {}, {}
    for _, a in ipairs(armies_of(ac)) do
        for _, m in ipairs(a.members) do
            local nem = df.nemesis_record.find(m.nemesis_id)
            local hf = nem and nem.figure
            if hf and hf.died_year == -1 then
                list[#list + 1] = hf
                set[hf.id] = true
            end
        end
    end
    return list, set
end

local function sneak_level(hf)
    local u = df.unit.find(hf.unit_id)
    if not u then return 0 end
    return dfhack.units.getEffectiveSkill(u, df.job_skill.SNEAK) or 0
end

-- Everyone who could be taken: named residents still alive and not riding
-- in any army, and each nameless inhabitant (one slot per person).
local function survivor_slots(site)
    local in_army = {}
    for _, a in ipairs(df.global.world.armies.all) do
        for _, m in ipairs(a.members) do in_army[m.nemesis_id] = true end
    end
    local slots = {}
    for _, nid in ipairs(site.populace.nemesis) do
        local nem = df.nemesis_record.find(nid)
        local hf = nem and nem.figure
        if hf and hf.died_year == -1 and not in_army[nid] then
            slots[#slots + 1] = { nem = nem }
        end
    end
    for i, inh in ipairs(site.populace.inhabitants) do
        for _ = 1, inh.count do slots[#slots + 1] = { inh = i } end
    end
    return slots
end

-- A new army member for a captive: travel, timer and flag fields copied
-- from a raider (what DF wrote for him), then the captive's nemesis id.
local MEMBER_FIELDS = {'hunger_timer', 'thirst_timer', 'sleepiness_timer',
    'stored_fat', 'blood_thirst', 'abs_x', 'abs_y', 'abs_z', 'tracking_rating',
    'sneak_rating', 'smell_trigger', 'low_light_vision', 'odor_level',
    'needs_build_up', 'travel_rate', 'section_master_acid', 'section_index'}

local function add_member(army, nem)
    local ref = army.members[0]
    local m = df.army_nemesisst:new()
    if ref then
        for _, k in ipairs(MEMBER_FIELDS) do pcall(function() m[k] = ref[k] end) end
        pcall(function() m.flags.whole = ref.flags.whole end)
    end
    m.nemesis_id = nem.id
    pcall(function() m.mount_nemid = -1 end)
    army.members:insert('#', m)
end

-- A nameless group in the army: the inhabitants' race and entity
-- population, controlled by their civ. Every other field -1 (skill_add and
-- equip_add 0): copying the squad fields made DF enlist the arrival in the
-- site's own squad (header, MEASURED).
local POP_UNSET = {'breed_id', 'cultural_identity_id', 'interaction_index',
    'interaction_effect_index', 'squad_enid', 'squad_epp_id',
    'section_master_acid', 'section_index', 'wg_culture_reference_enid'}

local function add_group(army, inh, count, civ_id)
    local p = df.army_popst:new()
    p.count = count
    local ps = p.pop_spec
    for _, k in ipairs(POP_UNSET) do pcall(function() ps[k] = -1 end) end
    pcall(function() ps.skill_add = 0 end)
    pcall(function() ps.equip_add = 0 end)
    ps.race = inh.pop_spec.race
    ps.epid = inh.pop_spec.epid
    ps.special_controlling_enid = civ_id
    army.squads:insert('#', p)
end

local function known_units()
    local t = {}
    for _, u in ipairs(df.global.world.units.active) do t[tostring(u.id)] = true end
    return t
end

local function resolve(ac)
    local key = tostring(ac.id)
    state.resolved[key] = true
    local site = df.world_site.find(ac.site_id)
    local army = armies_of(ac)[1]
    if not site or not army then return end

    -- Every way a raid can end without prisoners says so in the console, so
    -- a raid that took nobody is never mistaken for the system doing nothing.
    local function none(why)
        print(dfhack.df2console(('playing_goblins: raid on %s took no prisoners: %s.'):format(
            site_name(site.id), why)))
    end
    local raiders, raider_set = living_raiders(ac)
    local won, margin = raid_result(ac, raider_set)
    if not won then return none('the raiders did not get in') end
    if #raiders == 0 then return none('no raider survived') end

    local slots = survivor_slots(site)
    if #slots == 0 then return none('nobody was left there') end

    local room = free_dungeon_cages()
    if room == 0 then
        slavery.announce(('The raiders spared the survivors of %s: no empty cage waits in the dungeon.'):format(
            site_name(site.id)), COLOR_YELLOW)
        return
    end

    local edge = math.max(-TACTICS_CAP, math.min(TACTICS_CAP, math.floor(margin / TACTICS_DIV)))
    local orig_civ = current_civ_id(site)
    local title = ac.mission_report and ac.mission_report.title or nil
    local taken = {}      -- slot picks, in order
    for _, hf in ipairs(raiders) do
        if #taken >= room or #slots == 0 then break end
        local chance = BASE_CHANCE + PER_SNEAK * sneak_level(hf) + edge
        chance = math.max(0, math.min(MAX_CHANCE, chance))
        if math.random(100) <= chance then
            local slot = table.remove(slots, math.random(#slots))
            slot.snatcher = hf.id
            state.captors[tostring(hf.id)] = { since = now_ticks() }
            taken[#taken + 1] = slot
        end
    end
    if #taken == 0 then
        return none(('%d raider(s) tried, %d survivor(s) there, no grab succeeded'):format(
            #raiders, #slots))
    end

    -- Named: into the army, off the site, the record written now.
    -- Nameless: counted per inhabitant group, one army group each.
    local groups = {}   -- [inhabitant index] = { n =, snatchers = {} }
    local named_n = 0
    for _, slot in ipairs(taken) do
        if slot.nem then
            local nem, hf = slot.nem, slot.nem.figure
            add_member(army, nem)
            for k = #site.populace.nemesis - 1, 0, -1 do
                if site.populace.nemesis[k] == nem.id then site.populace.nemesis:erase(k) end
            end
            local hf_civ = (hf.civ_id >= 0) and hf.civ_id or orig_civ
            record_taken(hf)
            add_to_report(ac.mission_report, abduction_event(hf.id, slot.snatcher, site.id))
            state.pending[#state.pending + 1] = {
                kind = 'named', hf = hf.id, orig_civ = hf_civ, site = site.id,
                snatcher = slot.snatcher, title = title, since = now_ticks(),
            }
            named_n = named_n + 1
        else
            local g = groups[slot.inh] or { n = 0, snatchers = {} }
            g.n = g.n + 1
            g.snatchers[#g.snatchers + 1] = slot.snatcher
            groups[slot.inh] = g
        end
    end
    local known = known_units()
    for i, g in pairs(groups) do
        local inh = site.populace.inhabitants[i]
        add_group(army, inh, g.n, orig_civ)
        inh.count = inh.count - g.n
        state.pending[#state.pending + 1] = {
            kind = 'nameless', race = inh.pop_spec.race, left = g.n,
            orig_civ = orig_civ, site = site.id, snatchers = g.snatchers,
            title = title, since = now_ticks(), known = known,
        }
    end
    print(dfhack.df2console(('playing_goblins: raid on %s took %d prisoner(s) (%d named).'):format(
        site_name(site.id), #taken, named_n)))
end

-- ==========================================
-- ARRIVAL
-- ==========================================
-- The arrived unit of a figure. Looked up among the units on the map, not
-- through hf.unit_id.
local function unit_of_hf(hf_id)
    for _, u in ipairs(df.global.world.units.active) do
        if u.hist_figure_id == hf_id then return u end
    end
    return nil
end

-- True once DF itself has activated an arrival (header, MEASURED: one
-- handled while still inactive was lost). No timeout. seen and now are
-- kept for the callers.
local function ready(u, seen, now)
    if dfhack.units.isDead(u) then return false end
    return not u.flags1.inactive
end

-- The nameless arrive with no name: one from DF's own generator in their
-- civ's language. Then a figure through DF's own routine if DF did not
-- make one, then the same record a named captive got at capture.
local function name_and_record(u, p, snatcher)
    u.civ_id = p.orig_civ
    if not u.name.has_name then
        pcall(function()
            local civ = df.historical_entity.find(p.orig_civ)
            local lang = civ and civ.name.language or 0
            local wt = df.global.world.raws.language.word_table
            dfhack.translation.generateName(u.name, lang, df.language_name_type.Figure,
                wt[0][df.language_name_category.Unit], wt[1][df.language_name_category.Unit])
        end)
    end
    local hf
    if u.hist_figure_id >= 0 then
        hf = df.historical_figure.find(u.hist_figure_id)
        if hf and not hf.name.has_name then pcall(function() hf.name:assign(u.name) end) end
    else
        hf = links.promote_to_histfig(u)
    end
    if not hf then return end
    record_taken(hf)
    add_to_report(find_report(p.title), abduction_event(hf.id, snatcher, p.site))
end

-- ==========================================
-- CAPTORS: THE RAIDER WHO TOOK THEM DRAGS THEM IN
-- ==========================================
-- Measured 2026-12-13 (Goodcleaned, third raid): raiders and captives come
-- in on the same tick, but DF activated the captives 540 and 1240 ticks
-- after the raiders, who had walked into the fort by then. A drag link set
-- from that far did nothing, and a Snatcher walked the map to each captive.
-- So each captor:
--   1. waits at the edge: while his captive is not yet handed over, he has
--      an individual move order (a squad_order_movest in his own squad
--      position's orders, recipient_hf = him) to a spot a few tiles in from
--      where he arrived (waiting_spot; his captive comes in on the same edge
--      tile). It is added once and removed when he is let go or takes the
--      cage job. The order alone held only a captor who came in already
--      active; ones DF activated later walked off on whatever path DF gave
--      them, order present. So hold_at_spot also sets his path goal to the
--      spot as a station (SquadStation) whenever he is more than a tile off
--      with no job. Confirmed 2026-12-13: two and three captors at once all
--      waited and dragged; arrivals were not slowed once the spot was off
--      the arrival tile.
--      Tried and failed (2026-12-13):
--        - pinning his station (idle_area, WaitOrder): he walked 33 tiles off;
--        - following the captive's still-inactive unit (unit.following),
--          with his jobs cancelled every poll: he walked off anyway, and the
--          fort dropped to 10-15 FPS while it ran;
--   2. drags them in: once the captive is handed over, the CageLargeCreature
--      job DF posts for the captive's cage is given to him (his move order
--      removed first), so he pulls them to the dungeon himself. He need not
--      be a Snatcher: work details only decide whom DF picks for a job, not
--      a job given directly (dfhack.job.addWorker). slavery.state.
--      snatch_marks[captive].captor_id tells the snatch code to leave his
--      job alone (snatching.prioritize_snatch_job).
-- A captor dead, gone or not on the map is let go, and the captive waits
-- for a Snatcher as before. All captors are let go after ARRIVAL_EXPIRE_TICKS.

-- Where a captor waits: a few tiles in from the arrival tile, not on it.
-- Measured 2026-12-13: a captor held on the arrival tile itself got pushed
-- aside by everyone walking in, and arrivals after the first slowed to a
-- crawl. So the spot is WAIT_INSET tiles inward (away from the map edge the
-- arrival tile sits on), or the nearest tile around that which DF's
-- pathing cache says is walkable and connected to the arrival tile
-- (dfhack.maps.canWalkBetween). Falls back to the arrival tile itself if no
-- such tile is found.
local WAIT_INSET = 3

local function waiting_spot(at)
    local m = df.global.world.map
    -- Inward direction from the edge the arrival tile is on (0 if not on it).
    local dx = (at.x == 0 and 1) or (at.x == m.x_count - 1 and -1) or 0
    local dy = (at.y == 0 and 1) or (at.y == m.y_count - 1 and -1) or 0
    local cands = {}
    for _, d in ipairs({ WAIT_INSET, WAIT_INSET - 1, WAIT_INSET + 1 }) do
        for _, side in ipairs({ 0, 1, -1, 2, -2 }) do
            if dx ~= 0 or dy ~= 0 then
                -- Inward by d, sideways (along the edge) by side.
                cands[#cands + 1] = { at.x + dx * d + (dx == 0 and side or 0),
                                      at.y + dy * d + (dy == 0 and side or 0) }
            else
                -- Not on an edge (arrived some other way): any tile d away.
                cands[#cands + 1] = { at.x + d, at.y + side }
                cands[#cands + 1] = { at.x - d, at.y + side }
                cands[#cands + 1] = { at.x + side, at.y + d }
                cands[#cands + 1] = { at.x + side, at.y - d }
            end
        end
    end
    for _, p in ipairs(cands) do
        local pos = xyz2pos(p[1], p[2], at.z)
        if p[1] >= 0 and p[2] >= 0 and p[1] < m.x_count and p[2] < m.y_count
            and dfhack.maps.canWalkBetween(at, pos) then
            return pos.x, pos.y, pos.z
        end
    end
    return at.x, at.y, at.z
end

-- His own squad position (the one his individual orders live in), or nil.
local function squad_position_of(u)
    local sq = u and df.squad.find(u.military.squad_id)
    if not sq then return nil end
    local sp = sq.positions[u.military.squad_position]
    if not sp or sp.occupant ~= u.hist_figure_id then return nil end
    return sp
end

-- Gives him an individual move order to c.x/y/z. False if he is in no squad.
local function order_to_wait(u, c)
    local sp = squad_position_of(u)
    if not sp then return false end
    local o = df.squad_order_movest:new()
    o.pos.x, o.pos.y, o.pos.z = c.x, c.y, c.z
    o.point_id = -1
    o.issuer_hf = -1
    o.recipient_hf = u.hist_figure_id
    o.year = df.global.cur_year
    o.year_tick = df.global.cur_year_tick
    pcall(function() o.origin_army_controller = -1 end)
    sp.orders:insert('#', o)
    return true
end

-- Removes the move order order_to_wait gave him (matched by its spot).
local function drop_wait_order(u, c)
    local sp = squad_position_of(u)
    if not sp or not c.x then return end
    for i = #sp.orders - 1, 0, -1 do
        local o = sp.orders[i]
        if df.squad_order_movest:is_instance(o)
            and o.pos.x == c.x and o.pos.y == c.y and o.pos.z == c.z then
            sp.orders:erase(i)
            o:delete()
        end
    end
end

local function release_captor(key, u)
    u = u or unit_of_hf(tonumber(key))
    local c = state.captors[key]
    if u and c and c.ordered then drop_wait_order(u, c) end
    state.captors[key] = nil
end

-- The CageLargeCreature job for this captive on its assigned cage, or nil.
local function cage_job_for(captive_id)
    local b = cages.assigned_cage_of(captive_id)
    if not b then return nil end
    for _, j in ipairs(b.jobs) do
        if j.job_type == df.job_type.CageLargeCreature then
            for _, r in ipairs(j.general_refs) do
                if df.general_ref_unit_cageest:is_instance(r) and r.unit_id == captive_id then
                    return j
                end
            end
        end
    end
    return nil
end

-- The arrived (possibly still inactive) unit of a captive this captor took,
-- to wait beside, or nil. Read only: nothing on the captive is changed.
--   named: its figure's unit; nameless: a new tame unit of the group's race
--   that DF made ours, not yet handed over (any of the group will do; the
--   captors of one group arrive and wait together).
local function captive_unit_for(hf_id)
    local our_civ = df.global.plotinfo.civ_id
    for _, p in ipairs(state.pending) do
        if p.snatcher == hf_id and p.kind == 'named' then
            return unit_of_hf(p.hf)
        end
        for _, s in ipairs(p.snatchers or {}) do
            if s == hf_id then
                for _, u in ipairs(df.global.world.units.active) do
                    if not p.known[tostring(u.id)] and u.race == p.race
                        and u.civ_id == our_civ and u.flags1.tame
                        and not dfhack.units.isDead(u) then
                        return u
                    end
                end
                return nil
            end
        end
    end
    return nil
end

-- True while a captive this captor took is still on its way.
local function captive_still_coming(hf_id)
    for _, p in ipairs(state.pending) do
        if p.snatcher == hf_id then return true end
        for _, s in ipairs(p.snatchers or {}) do
            if s == hf_id then return true end
        end
    end
    return false
end

-- Keeps a waiting captor at his spot. Measured 2026-12-13 (hold trace): the
-- captor who came in already active held on his move order; the ones DF
-- activated later walked off at about 8 tiles per 100 ticks with the order
-- present, DF saying they could follow it, and no job. So whatever path DF
-- gave them on activation is kept over the order. When he is more than one
-- tile off his spot, has no job, and is not already pathing to it as a
-- station (unit_path_goal SquadStation, DF's own goal for station orders),
-- his path is set to the spot as a station. setPathGoal changes nothing when
-- the goal is already that, so this is one field check per poll otherwise.
local function hold_at_spot(u, c)
    if u.job.current_job then return end
    if math.max(math.abs(u.pos.x - c.x), math.abs(u.pos.y - c.y)) <= 1 and u.pos.z == c.z then return end
    local station = df.unit_path_goal.SquadStation
    if u.path.goal == station and u.path.dest.x == c.x and u.path.dest.y == c.y and u.path.dest.z == c.z then return end
    dfhack.units.setPathGoal(u, xyz2pos(c.x, c.y, c.z), station)
end

local function tend_captors()
    local changed = false
    local now = now_ticks()
    for key, c in pairs(state.captors) do
        local u = unit_of_hf(tonumber(key))
        if not c.captive and not captive_still_coming(tonumber(key)) then
            release_captor(key, u)     -- their captive died or was lost on the road
            changed = true
        elseif now - (c.since or now) > ARRIVAL_EXPIRE_TICKS then
            release_captor(key, u)
            changed = true
        elseif u and dfhack.units.isDead(u) then
            release_captor(key, u)
            changed = true
        elseif u and not u.flags1.inactive then
            if not c.captive then
                -- 1. Wait at the edge, once: a few tiles in from where he
                -- came in (his captive comes in there too; waiting_spot),
                -- held by a move order and hold_at_spot.
                if not c.x then
                    local target = captive_unit_for(tonumber(key))
                    local at = target and target.pos or u.pos
                    c.x, c.y, c.z = waiting_spot(at)
                    c.ordered = order_to_wait(u, c)
                    print(dfhack.df2console(('playing_goblins: raid captor %s waits at the edge for his captive%s.'):format(
                        dfhack.units.getReadableName(u), c.ordered and '' or ' (no squad: cannot be ordered to wait)')))
                    changed = true
                end
                if c.ordered then hold_at_spot(u, c) end
            else
                -- 2. Drag them in.
                local captive = df.unit.find(c.captive)
                local rec = slavery.state.snatch_marks[tostring(c.captive)]
                if not captive or not rec or captive.flags1.caged then
                    release_captor(key, u)     -- caged, freed or gone
                    changed = true
                else
                    rec.captor_id = u.id
                    local j = cage_job_for(c.captive)
                    if j then
                        local w = dfhack.job.getWorker(j)
                        if not w or w.id ~= u.id then
                            if c.ordered then
                                drop_wait_order(u, c)
                                c.ordered = nil
                            end
                            if w then pcall(dfhack.job.removeWorker, j, 0) end
                            if u.job.current_job and u.job.current_job ~= j then
                                pcall(dfhack.job.removeJob, u.job.current_job)
                            end
                            if dfhack.job.addWorker(j, u) ~= false and not c.told then
                                c.told = true
                                print(dfhack.df2console(('playing_goblins: raid captor %s drags %s to the dungeon.'):format(
                                    dfhack.units.getReadableName(u), dfhack.units.getReadableName(captive))))
                                changed = true
                            end
                        end
                    end
                end
            end
        end
    end
    return changed
end

-- Hands one arrived captive to the slavery haul and to the raider who took
-- them (captor_hf, CAPTORS above). False if no cage could be used; the
-- player is told once, with the reason.
local function deliver(u, p, captor_hf)
    -- Off before the haul, so its announcement does not call them "(tame)".
    local was_tame = u.flags1.tame
    u.flags1.tame = false
    if slavery.take_raid_captive(u, p.orig_civ, site_name(p.site)) then
        pcall(function() u.flags3.guest = false end)
        -- His captor (CAPTORS, above) is told whom to drag in.
        local c = captor_hf and captor_hf >= 0 and state.captors[tostring(captor_hf)]
        if c then c.captive = u.id end
        return true
    end
    u.flags1.tame = was_tame
    -- No cage: his captor stops waiting; a Snatcher fetches them later.
    if captor_hf and captor_hf >= 0 and state.captors[tostring(captor_hf)] then
        release_captor(tostring(captor_hf))
    end
    if not p.cage_warned then
        local _, why = cages.find_free_cage(u)
        slavery.announce(dfhack.units.getReadableName(u) .. ' was dragged back from the raid, but '
            .. (why == 'unreachable' and 'no empty dungeon cage can be reached from the map edge.'
                or 'the dungeon has no empty cage. Build one.'), COLOR_LIGHTRED)
        p.cage_warned = true
    end
    return false
end

local function watch_arrivals()
    if #state.pending == 0 then return false end
    local changed = false
    local our_civ = df.global.plotinfo.civ_id
    local now = now_ticks()
    for i = #state.pending, 1, -1 do
        local p = state.pending[i]
        p.seen = p.seen or {}
        local done = false
        if p.kind == 'named' then
            local hf = df.historical_figure.find(p.hf)
            local u = hf and hf.died_year == -1 and unit_of_hf(p.hf)
            if not hf or hf.died_year ~= -1 then
                done = true
            elseif u and ready(u, p.seen, now) then
                u.civ_id = p.orig_civ
                done = deliver(u, p, p.snatcher)
                changed = true
            end
        else
            -- Nameless: a new tame unit of their race that DF made ours.
            for _, u in ipairs(df.global.world.units.active) do
                if p.left <= 0 then break end
                if not p.known[tostring(u.id)] and u.race == p.race
                    and u.civ_id == our_civ and u.flags1.tame
                    and ready(u, p.seen, now) then
                    p.known[tostring(u.id)] = true
                    local snatcher = p.snatchers[#p.snatchers] or -1
                    if #p.snatchers > 1 then p.snatchers[#p.snatchers] = nil end
                    name_and_record(u, p, snatcher)
                    p.left = p.left - 1
                    -- No cage now: it stays on the watch as a named captive.
                    if not deliver(u, p, snatcher) and u.hist_figure_id >= 0 then
                        state.pending[#state.pending + 1] = {
                            kind = 'named', hf = u.hist_figure_id, orig_civ = p.orig_civ,
                            site = p.site, title = p.title, since = now, cage_warned = true,
                            snatcher = snatcher,
                        }
                    end
                    changed = true
                end
            end
            done = p.left <= 0
        end
        if not done and now - (p.since or now) > ARRIVAL_EXPIRE_TICKS then done = true end
        if done then
            table.remove(state.pending, i)
            changed = true
        end
    end
    return changed
end

-- ==========================================
-- POLL
-- ==========================================
-- Every DISCOVER_POLLS polls (100 ticks): find our raids that come home,
-- and forget the switch of raids that no longer exist.
local DISCOVER_POLLS = 10
local poll_count = 0

local function discover()
    local changed = false
    for _, ac in ipairs(df.global.world.army_controllers.all) do
        if is_capture_raid(ac) then
            local key = tostring(ac.id)
            if not state.watch[key] then
                state.watch[key] = true
                changed = true
            end
        end
    end
    for key in pairs(state.take) do
        if not find_ac(tonumber(key)) then
            state.take[key] = nil
            changed = true
        end
    end
    return changed
end

local function poll()
    if not slavery.is_goblin_fort() then return end
    local changed = false
    poll_count = poll_count + 1
    if poll_count >= DISCOVER_POLLS then
        poll_count = 0
        if discover() then changed = true end
    end
    for key in pairs(state.watch) do
        local ac = find_ac(tonumber(key))
        if not ac then
            -- Raid over (or cancelled): stop watching it.
            state.watch[key], state.returning[key], state.resolved[key] = nil, nil, nil
            changed = true
        elseif not state.resolved[key] and state.take[key] ~= false and is_capture_raid(ac)
            and ac.data.goal_site_invasion.flag.RETURNING_HOME then
            local r = state.returning[key]
            if not r then
                r = { home_tick = now_ticks() }
                state.returning[key] = r
                changed = true
            end
            if #report_events(ac.mission_report) > 0
                or now_ticks() - r.home_tick >= REPORT_WAIT_TICKS then
                local ok, err = xpcall(resolve, debug.traceback, ac)
                if not ok then slavery.log_error('raids.resolve', err) end
                state.resolved[key] = true
                changed = true
            end
        end
    end
    if watch_arrivals() then changed = true end
    if tend_captors() then changed = true end
    if changed then save() end
end

-- ==========================================
-- THE SWITCH (called by the mission screen overlay)
-- ==========================================
-- The raid being set up on the mission screen, if it is ours and can bring
-- prisoners home; nil otherwise.
function mission_screen_raid()
    local scr = dfhack.gui.getDFViewscreen(true)
    if not df.viewscreen_worldst:is_instance(scr) then return nil end
    local ac
    pcall(function() ac = scr.army_controller[scr.selected_ac] end)
    if is_capture_raid(ac) then return ac end
    return nil
end

-- On unless turned off for this raid.
function get_take(ac)
    return ac ~= nil and state.take[tostring(ac.id)] ~= false
end

function set_take(ac, on)
    if not ac then return end
    -- Only "off" is stored; no entry means on. (Not written as
    -- "x and false or nil": that is always nil in Lua.)
    if on then
        state.take[tostring(ac.id)] = nil
    else
        state.take[tostring(ac.id)] = false
    end
    save()
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
function start()
    if running then return end
    load()
    repeatUtil.scheduleEvery(REPEAT_KEY, POLL_TICKS, 'ticks', function()
        local ok, err = xpcall(poll, debug.traceback)
        if not ok then slavery.log_error('raids.poll', err) end
    end)
    running = true
end

function stop()
    repeatUtil.cancel(REPEAT_KEY)
    running = false
end

function is_running()
    return running
end