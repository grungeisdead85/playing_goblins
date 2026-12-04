--@ module = true
-- internal/playing_goblins/slavery.lua
-- ==========================================
-- PLAYING GOBLINS: SLAVERY AND SNATCHING
-- ==========================================
-- Goblin-fort slavery built on DF's native troll-laborer state, native
-- built-cage hauling (CageLargeCreature via cage.assigned_units), native
-- animal training (plotinfo.training.training_assignments), and native
-- uniform pickup (u.uniform.uniforms.CLOTHING + uniform_pickup).
--
-- MEASURED 53.17 MECHANICS:
--   1. SLAVE STATE:
--      civ_id = fort_civ, population_id = -1, no site-government (group_id)
--      membership, flags1.tame = true, enemy.caste_flags.CAN_SPEAK = false,
--      PET = true, TRAINABLE_WAR/TRAINABLE_HUNTING = true (both per-unit
--      and caste raw), custom_profession = 'Slave' / 'War Slave' / 'Hunting
--      Slave'. DF lists them under Livestock with native slaughter, gelding,
--      adoption, and war/hunting buttons, keeps them on Labor, blocks squads
--      and nobles, and sends wounded slaves to the hospital.
--      enemy.caste_flags is unsaved in DF (same as diet.lua's CARNIVORE),
--      so start() reapplies it at load without clobbering training_level.
--
--   2. MULTI-ROUND NATIVE BREAK-IN & REVERSION (measured 2026-11-30/12-02):
--      Inserting a caged outsider into plotinfo.training.training_assignments
--      triggers DF's native TrainAnimal job while leaving outsider civ_id and
--      CAN_SPEAK intact (verified 2026-12-02 on U7354: keeping foreign civ_id
--      preserves the red Caged Prisoner label; setting civ_id = -1 flipped it
--      to green Friendly (Caged)). Only own-fort goblins need civ_id = -1.
--      One vanilla pass is instant (WildUntamed -> SemiWild+), so enslave()
--      runs 2-6 rounds weighted by Willpower, personality facets, stress, and
--      injuries with a 1-2 week cooldown (8400-16800 ticks) between passes.
--      Skilled ANIMALTRAIN goblins advance 2-3 rounds per pass.
--      First-gen slaves keep DF's rolled training_level, RevertWildTimer,
--      and training_assignments entry; DF sends trainers automatically to
--      uncaged slaves before reversion (verified 2026-11-30). If neglected
--      to WildUntamed, poll() turns them hostile (revolt). Offspring born
--      to slave mothers are registered as permanent Domesticated slaves.
--      Note: DF pauses TrainWarAnimal/TrainHuntingAnimal while a slave has
--      health.flags.should_not_move (verified 2026-12-01).
--      Hospital reversion (seen 2026-12-02 in pg_wt_watch.log): Tura (U7494)
--      had her RevertWildTimer run out at 100:222527 while laid up in the
--      hospital, reverted to WildUntamed, lost her training_assignments entry
--      (and her train_war flag with it) and had to be broken in again.
--      Trainers cannot reach a slave in bed, so hold_revert_timer_in_bed()
--      keeps at least 3 days on the timer while she is laid up (poll() and
--      at load).
--      Exotic beasts (verified 2026-12-02 on U7293 CENOZOIC_KELENKEN): wild
--      caged PET_EXOTIC creatures with PET=false are hidden from all Creatures
--      lists until enemy.caste_flags.PET = true is set. With a Slave Master
--      appointed, we mirror PET_EXOTIC -> PET = true on fort-caged/tamed
--      non-sapients (and reapply on load since caste_flags is unsaved).
--
--   3. SNATCHING, BEAST CAPTURE & CONTEST MATH (measured 2026-12-01/12-02):
--      Requires a Slave Master, a Dungeon zone, and a reachable empty built
--      cage inside the dungeon (temporarily detached from Dungeon relations
--      during the haul so DF's CageLargeCreature job can run).
--      Manual snatching works on any living creature (except fort-owned tame
--      non-sapients). Auto combat-capture is split into two Standing Orders
--      switches: capture_downed (sapients, default ON) and
--      capture_downed_beasts (non-sapients >= size_cur 3000 / dog-sized,
--      default OFF; predators/bosses/large beasts >= 15000 require true
--      incapacitation: unconscious >= 250, paralysis >= 75, or webbed).
--      DF's animal-hauling labor enum is HAUL_ANIMALS (plural; singular
--      HAUL_ANIMAL is nil). Standing Orders switches (slaves_snatch,
--      beasts_snatch) pause HAUL_ANIMALS on excluded workers only while a
--      snatch is active and restore it once snatches clear.
--      Contest math (measured 2026-12-02): DF STRENGTH (~1000 avg for every
--      species including ravens and crundles) is applied as a multiplier on
--      size_cur (size * (0.5 + str/2000)), paired with natural attack flags
--      (edge/latch/special interactions scaled by size), predator/webber/
--      flier/buildingdestroyer/megabeast bonuses, and wound/blood/limb
--      penalties. Grab and escape chances have a 0% floor; struggle rolls
--      run every 500 ticks and are capped per haul.
--
--   4. EVENT-DRIVEN PSYCHOLOGY (measured 2026-12-01/12-02):
--      No background misery timer. Real negative DF thoughts (where
--      emotion_type.attrs[t].divider > 0) are amplified by training_level
--      (1.25x for fort-born Domesticated up to 2.40x for SemiWild), paired
--      with varied vanilla unit_thought_type reactions for breaking rounds,
--      re-training, adoption, gelding, war/hunting training, slave snatching,
--      slaughter witnessing, and passing goblin cruelty (plus neutralizing
--      waterfall bliss for goblins).
--
--   5. WAR / HUNTING SLAVE DUTY & EQUIPMENT (measured 2026-12-02):
--      Non-squad slaves never auto-equip via military uniforms, but adding
--      item IDs to u.uniform.uniforms.CLOTHING + u.uniform.uniform_pickup
--      triggers DF's native PickupEquipment job (labor = -1); DF draws
--      Strapped melee weapons/shields into hand natively in combat, while
--      HUNT labor natively equips bows, quivers, and shared Hunters ammo.
--      enforce_combat_slave_duty() pauses non-HUNT civilian labors (with a
--      1-day stand-down hold) while the handler is in combat, hunting, or
--      on a squad order, or while a trainer is leading the slave, safely
--      preserving construction sites and workshop orders.
--      sync_combat_train_jobs() cancels any stale in-flight TrainAnimal job
--      on the tick train_war/train_hunting is toggled so it can't finish
--      first and clear the player's selection.
--
--   6. HISTORICAL FIGURES AND BIRTHS (measured 2026-12-02/12-03, and read
--      from Dwarf Fortress.exe 53.17: playing_goblins/PG_Disassembly_53.17.md):
--      Vanilla spawns caravan guards and cavern dwellers at hf = -1 (merchants
--      get one). DF's birth code promotes the newborn BEFORE it writes the
--      newborn's Mother / Father ids, then links the baby to the mother's
--      hist_figure_id as it is at that moment; with an hf = -1 mother the
--      link is silently skipped and nothing promotes her (U7596: no mother
--      in Relations). Slaves that already had an hf (U7491, U7494) got native
--      family links, so our flags do not block it.
--      The fix is DF's own promotion routine: unit vmethod create_nemesis
--      (unitst vtable slot 4), with the arguments DF's work animal screen
--      and adoption use (important 0, inplay 1, just_born false). It builds
--      the historical figure, nemesis record and IS_NEMESIS ref, sets both
--      important_historical_figure flags, does nothing if already promoted,
--      and also promotes the unit's loaded Mother, Father and Spouse.
--      Confirmed from Lua 2026-12-03: hf -1 -> HF12836 / nemesis 7816,
--      entity links [member of the unit's civ]. promote_to_histfig() calls
--      it when a captive starts breaking in, when enslaved, and at load.
--      Do NOT build historical figures by hand (modtools/create-unit's
--      createFigure leaves the nemesis record and unit refs incomplete, and
--      Ancestry walks histfig family links).
--
--   7. SPRITES, THE SLAVE LINK, AND THE RAW TRAINABLE FLAGS (read from
--      Dwarf Fortress.exe 53.17 and measured 2026-12-03; addresses and
--      details in playing_goblins/PG_Disassembly_53.17.md):
--      Two DF routines bake the same unit map sprite and list icon
--      (unit.texpos, sheet_icon_texpos). Each bakes only when they are empty
--      or flags4.any_texture_must_be_refreshed is set, and the bake clears
--      that flag, so whichever runs first after a refresh decides the sprite
--      until the next refresh:
--        - Map drawing (0x1413AEBF0, picker 0x1406F11D0) first reads the
--          unit's historical figure. A SLAVE entity link with link_strength
--          above 0 (or a PRISONER entity link / IMPRISONER hf link) makes the
--          picker want a layer set keyed to that link AND the profession.
--          Vanilla graphics have no such layer sets, so it falls back to
--          LAYER_SET:DEFAULT, the adult body.
--        - Unit lists and sheet icons (0x1406EFB50, from about a dozen UI
--          call sites) never pass a link, so they pick by profession:
--          LAYER_SET:BABY or LAYER_SET:CHILD.
--      A baby or child with a SLAVE link therefore comes out adult or baby
--      depending on which routine got to it first. The portrait has its own
--      picker (0x1401BC220) that falls back to the profession, so it always
--      shows the baby. Measured on slave babies: link_strength 0 + refresh
--      gave a baby every time; 100 + refresh gave adult or baby.
--      The layer-set choice does not depend on CAN_SPEAK, PET, the TRAINABLE
--      flags or age.
--      So a baby or child slave gets no SLAVE entity link; poll()'s grow-up
--      branch adds it, with its history event, once the slave is grown.
--      reapply_slaves() takes the link off juvenile slaves made by older
--      versions and has DF redraw them once.
--      Growing up: DF's growth only asks for a portrait redraw (flags4 bit
--      14), so the map sprite and list icon keep the baby or child body
--      until something else refreshes them. Vanilla does this to every
--      creature that grows up (DF bug 12597, open since 50.11); measured
--      2026-12-03, a slave needed a manual redraw at both steps.
--      growth.redraw() has poll() ask DF for one redraw whenever a slave or
--      a captive being broken in changes stage (baby, child, grown), and
--      growth.scan_cages() does the same for anyone else in a cage (header 9).
--      DF's Creatures screen draws its War / Hunting icons only when the
--      CREATURE RAW has TRAINABLE_WAR / TRAINABLE_HUNTING, PetOwner == -1 and
--      the unit is not already trained, a child or a baby (0x140379B60); the
--      unit's own caste_flags are not consulted. So finish_enslave and
--      apply_slave_runtime_flags write the raw: it brings DF's own buttons
--      back. DF's training jobs do not need it (Tura war, Ricgo hunt).
--      Other readers of the raw TRAINABLE bits: migrant / visitor and invasion
--      arrival, world generation, adventure start, and one interaction that
--      raises a creature as a war animal.
--
--   8. ADOPTION (read from Dwarf Fortress.exe 53.17, PG_Disassembly section 7):
--      DF's own citizen adoption, step for step. Every tick each citizen who
--      is ours, intelligent (CAN_LEARN), not following anyone, not a fresh
--      Migrant, not undead, not in a strange mood, not in a military
--      profession and not caged rolls 1789570 in 2^31 - 1, about 1 in 1200
--      (0x140DDDDCF). On a hit (0x14138EF30) the citizen's owned pets (pet
--      items plus living units with PetOwner = citizen) must be under DF's
--      cap: 4, or 4 + (30001 - best precedence) / 2250 for a position holder
--      in the fort's civ or site government. Candidates are fort-tame,
--      living, unowned, flagged for adoption, profession STANDARD, CHILD or
--      BABY (never TRAINED_WAR or TRAINED_HUNTER), PET or PET_EXOTIC in the
--      raw, not ADOPTS_OWNER, of a race the citizen has a LikeCreature
--      preference for; one is picked at random. DF assigns it with
--      0x140E74DA0, the routine the work animal screen uses: adoption flag
--      off, PetOwner, off every cage and chain assignment, create_nemesis
--      (0, 1, false), reaction cache reset, PET_OWNER hf link (pet's figure
--      to owner's figure, strength 100) with its history event, and a name
--      from the owner's civ if it has none. The citizen gets the AdoptedPet
--      thought: AFFECTION if they value NATURE above 10 or have
--      LOVE_PROPENSITY or EMOTIONALLY_OBSESSIVE above 60, else HAPPINESS
--      (0x140E38B5F). No announcement.
--      DF never adopts a slave: slave races carry no PET token.
--      adoption.run() takes the same steps with slaves as the candidates and
--      two changes. The goblin's own personality stands in for LikeCreature:
--      POWER above 10 (the bar DF's AdoptedPet reaction uses for "values"),
--      then DF's facet roll on CRUELTY at 61 (its "above 60" bar), so the
--      crueler the goblin, the likelier. Both are read the way DF reads
--      them; values fall back to the culture (the entity's VALUE tokens), so
--      most goblins agree and the CRUELTY spread makes the exceptions. And a
--      slave held in a cage or chain, or a baby kept caged until grown
--      (header 9), is not a candidate. Kept from the old version: the
--      slave's own reaction (MISERY, Jailed). DF's work animal screen still
--      assigns any slave to any goblin.
--
--   9. CAGES AND RELEASE (read from Dwarf Fortress.exe 53.17):
--      DF releases a caged unit itself. A built cage posts ReleasePet or
--      ReleaseLargeCreature for every occupant missing from its
--      assigned_units (cage vmethod 31, 0x1405806C0). The worker's job step
--      uncages the unit (0x14137F3D0: CONTAINED_IN_ITEM / CONTAINS_UNIT
--      refs, a JailReleased thought, the caged and trade flags, its path,
--      the reaction cache) and sets it down on the worker's own tile
--      (0x141392330). release_from_cage() puts the unit on the cage's tile
--      instead and skips DF's steps. Adults walk off fine, but an orphan
--      baby released that way (U7358, 2026-12-02) vanished from the map and
--      every list while staying alive. The cause is not pinned down, so a
--      snatched baby is kept caged until it grows (finish_enslave), and so
--      is a caged baby that is freed (free(), state.caged_freed): a baby
--      waits in the cage rather than risk vanishing.
--      Growth inside a cage: DF asks for a redraw when a unit straps or draws
--      gear, changes profession or transforms, not when it grows, and a
--      caged unit does none of those. growth.scan_cages() asks for it
--      (measured 2026-12-03: a caged human child kept the baby sprite until
--      redrawn).
--
--   NOTE: the main chunk is at Lua's limit of 200 locals; one more top-level
--      local stops this file loading ("too many local variables"). New
--      helpers go into tables (growth, adoption).
-- ==========================================

local repeatUtil = require('repeat-util')
local utils      = require('utils')

local SITE_KEY          = 'playing_goblins_slavery'
local REPEAT_KEY        = 'playing_goblins_slavery'
local COMBAT_REPEAT_KEY = 'playing_goblins_slavery_combat'

-- Maintenance poll; combat capture shifts to every 1 tick while hostiles are present.
local POLL_TICKS = 20
local start_combat_watch

-- Awake same-civ witness radius for quiet snatches on incapacitated targets.
local WITNESS_RADIUS = 10

local SlaveLink       = df.histfig_entity_link_slavest
local FormerSlaveLink = df.histfig_entity_link_former_slavest
local LINK_TYPE       = df.histfig_entity_link_type

-- ==========================================
-- STATE
-- ==========================================
local function default_state()
    return {
        capture_downed = true,
        capture_downed_beasts = false,
        slaves_snatch = false,
        beasts_snatch = false,
        -- [tostring(unit_id)] = { hf=, orig_civ=, orig_pop=, orig_prof=, name= }
        slaves = {},
        -- [tostring(unit_id)] = { hf=, orig_civ=, orig_pop=, orig_prof=, orig_prof_enum=, name= }
        breaking = {},
        -- [tostring(unit_id)] = {
        --   mode = 'snatching'|'own_snatch'|'hauling',
        --   explicit = bool, cage_id = int, aggro_civ = int,
        --   orig_civ = int, alerted = bool,
        -- }
        snatch_marks = {},
        -- [tostring(cage_id)] = { dungeon_zone_id, ... } temporarily detached during haul
        detached_cages = {},
        -- [tostring(unit_id)] = true when HAUL_ANIMAL is temporarily paused during a snatch
        suppressed_haul = {},
        -- [tostring(unit_id)] = { labor_idx, ... } paused only while handler fights/hunts/marches
        deployed_labors = {},
        -- [tostring(unit_id)] = true so freed fort-born slaves are never auto-re-enslaved
        freed_ids = {},
        -- Configurable combat uniforms (-1 = default auto-gear, -2 = unarmed/none, >=0 = entity_uniform.id)
        war_uniform_id = -1,
        hunter_uniform_id = -1,
        slave_uniforms = {},
        -- [tostring(unit_id)] = true: freed babies kept caged until grown (header 9)
        caged_freed = {},
        stats = { enslaved = 0, freed = 0, snatched = 0 },
    }
end

state = state or default_state()
running = running or false
goblin_fort = goblin_fort or false

local function save()
    if dfhack.isMapLoaded() and dfhack.world.isFortressMode() then
        dfhack.persistent.saveSiteData(SITE_KEY, state)
    end
end

local function load()
    state = default_state()
    utils.assign(state, dfhack.persistent.getSiteData(SITE_KEY, {}))
    state.slaves = state.slaves or {}
    state.breaking = state.breaking or {}
    state.snatch_marks = state.snatch_marks or {}
    state.detached_cages = state.detached_cages or {}
    state.suppressed_haul = state.suppressed_haul or {}
    state.deployed_labors = state.deployed_labors or {}
    state.freed_ids = state.freed_ids or {}
    if state.war_uniform_id == nil then state.war_uniform_id = -1 end
    if state.hunter_uniform_id == nil then state.hunter_uniform_id = -1 end
    state.slave_uniforms = state.slave_uniforms or {}
    state.caged_freed = state.caged_freed or {}
    state.stats = state.stats or { enslaved = 0, freed = 0, snatched = 0 }
end

local function read_goblin_fort()
    local civ = df.historical_entity.find(df.global.plotinfo.civ_id)
    local cr = civ and df.global.world.raws.creatures.all[civ.race]
    return cr ~= nil and cr.creature_id == 'GOBLIN'
end

function is_goblin_fort()
    return goblin_fort
end

local sync_snatch_haul_suppression
local restore_deployed_labors_for

function get_capture_downed()
    return state.capture_downed and true or false
end

function set_capture_downed(on)
    state.capture_downed = on and true or false
    save()
end

function get_capture_downed_beasts()
    return state.capture_downed_beasts and true or false
end

function set_capture_downed_beasts(on)
    state.capture_downed_beasts = on and true or false
    save()
end

function get_slaves_snatch()
    return state.slaves_snatch and true or false
end

function set_slaves_snatch(on)
    state.slaves_snatch = on and true or false
    if sync_snatch_haul_suppression then sync_snatch_haul_suppression() end
    save()
end

function get_beasts_snatch()
    return state.beasts_snatch and true or false
end

function set_beasts_snatch(on)
    state.beasts_snatch = on and true or false
    if sync_snatch_haul_suppression then sync_snatch_haul_suppression() end
    save()
end

-- ==========================================
-- HELPERS
-- ==========================================
local function unit_name(u)
    return dfhack.units.getReadableName(u)
end

local function announce(text, color)
    dfhack.gui.showAnnouncement(text, color or COLOR_YELLOW)
    print(dfhack.df2console('playing_goblins: ' .. text))
end

local logged_errors = {}

local function log_error(context, err)
    local text = tostring(err)
    local key = context .. ':' .. (text:match('^[^\r\n]+') or text)
    if logged_errors[key] then return end
    logged_errors[key] = true
    local stamp = dfhack.isMapLoaded()
        and ('%d:%06d'):format(df.global.cur_year, df.global.cur_year_tick)
        or 'no-map'
    local entry = ('[%s] playing_goblins slavery (%s): %s'):format(stamp, context, text)
    dfhack.printerr(entry)
    local ok, root = pcall(dfhack.getDFPath)
    local path = (ok and root and root ~= '') and (root .. '/pg_errors.log') or 'pg_errors.log'
    local f = io.open(path, 'a')
    if f then
        f:write(entry .. '\n')
        f:close()
    end
end

-- Measured 2026-12-02: CAT=500, CRUNDLE=1000, DOG=3000, WOLF=4000, GOBLIN=6000,
-- BEAR_GRIZZLY=20000, TROLL=25000, HORSE=50000, CROCODILE_CAVE=60000.
local AUTO_BEAST_MIN_SIZE = 3000

local function caste_flag(u, name)
    local fl = df.caste_raw_flags[name]
    if not fl or not u then return false end
    return dfhack.units.casteFlagSet(u.race, u.caste, fl)
end

local function is_living_creature(u)
    if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u) then
        return false
    end
    if dfhack.units.isUndead(u) or dfhack.units.isGhost(u) then
        return false
    end
    return true
end

local function is_living_sapient(u)
    return is_living_creature(u) and caste_flag(u, 'CAN_LEARN')
end

local function is_boss_caste(u)
    return caste_flag(u, 'MEGABEAST') or caste_flag(u, 'SEMIMEGABEAST')
        or caste_flag(u, 'FEATURE_BEAST') or caste_flag(u, 'TITAN')
        or caste_flag(u, 'UNIQUE_DEMON')
end

local function is_predator_or_large_beast(u)
    if is_boss_caste(u) then return true end
    if caste_flag(u, 'LARGE_PREDATOR') or caste_flag(u, 'AMBUSHPREDATOR')
        or caste_flag(u, 'WEBBER') or caste_flag(u, 'THICKWEB') then
        return true
    end
    return (u.body and u.body.size_info and u.body.size_info.size_cur or 0) >= 15000
end

local function is_hostile(u)
    if not u then return false end
    local f1 = u.flags1
    if f1.marauder or f1.active_invader or f1.invades or f1.hidden_ambusher then
        return true
    end
    if u.invasion_id >= 0 and u.civ_id ~= df.global.plotinfo.civ_id then
        return true
    end
    return false
end

local function is_unconscious(u)
    return u ~= nil and (u.counters.unconscious or 0) > 0
end

-- Incapacitated enough to spare and haul in combat (covers war spiders too).
-- Predators, bosses, and large non-sapients (>= 15000 size_cur) require true
-- incapacitation (unconscious, paralyzed, or webbed) so boss fights don't stall
-- while the beast is still awake and biting.
local function is_downed(u)
    if not u then return false end
    if u.profession == df.profession.BABY then return true end
    local unc = u.counters.unconscious or 0
    local web = u.counters.webbed or 0
    local par = u.counters2.paralysis or 0
    if unc >= 250 or par >= 75 or web > 0 then return true end
    if not caste_flag(u, 'CAN_LEARN') and is_predator_or_large_beast(u) then
        return false
    end
    local pain = caste_flag(u, 'NOPAIN') and 0 or (u.counters.pain or 0)
    local crippled = u.status2.limbs_stand_max > 0
        and u.status2.limbs_stand_count == 0
    if unc > 0 and (pain >= 50 or crippled) then return true end
    if caste_flag(u, 'CAN_LEARN') and pain >= 100 then return true end
    if crippled then return true end
    return false
end

-- Asleep, unconscious, webbed, paralyzed, or dizzy/nauseous (quiet-snatch eligible).
local function is_vulnerable(u)
    if is_downed(u) then return true end
    if u.job.current_job and u.job.current_job.job_type == df.job_type.Sleep then
        return true
    end
    if (u.counters.dizziness or 0) > 0 or (u.counters.nausea or 0) > 0 then
        return true
    end
    return false
end

function is_slave(u)
    return u ~= nil and state.slaves[tostring(u.id)] ~= nil
end

function is_breaking(u)
    return u ~= nil and state.breaking[tostring(u.id)] ~= nil
end

function get_breaking_progress(u)
    local brec = u and state.breaking[tostring(u.id)]
    if not brec then return nil end
    return brec.rounds_done or 0, brec.rounds_needed or 1
end

-- Living caged or chained sapient (own goblins and outsiders alike).
function can_enslave(u)
    if not goblin_fort or not is_living_sapient(u) or is_slave(u) or is_breaking(u) then
        return false
    end
    return u.flags1.caged or u.flags1.chained
end

-- Any living uncaged, unchained creature (including own slaves; excluding
-- fort-owned tame non-sapients, which already have native cage controls).
function can_snatch(u)
    if not goblin_fort or not is_living_creature(u) then
        return false
    end
    if u.flags1.caged or u.flags1.chained then
        return false
    end
    local our_civ = df.global.plotinfo.civ_id
    if u.civ_id == our_civ and u.flags1.tame and not caste_flag(u, 'CAN_LEARN') then
        return false
    end
    return true
end

function get_snatch(u)
    return u ~= nil and state.snatch_marks[tostring(u.id)] ~= nil
end

function get_snatch_mode(u)
    local rec = u and state.snatch_marks[tostring(u.id)]
    return rec and rec.mode or nil
end

function is_being_hauled(u)
    return u ~= nil and u.relationship_ids ~= nil and u.relationship_ids.Dragger >= 0
end

-- ==========================================
-- HISTORICAL FIGURE LINKS AND CIVIC CLEANUP
-- ==========================================
local function has_link(hf, cls, entity_id)
    for _, l in ipairs(hf.entity_links) do
        if cls:is_instance(l) and l.entity_id == entity_id then return true end
    end
    return false
end

local function link_event(add, entity_id, hf_id, link_type, position_id)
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

local function convert_links(hf, entity_id, from_cls, to_cls)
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

local function remove_hf_from_entity(hf, entity_id)
    local en = df.historical_entity.find(entity_id)
    if not en then return end
    utils.erase_sorted(en.histfig_ids, hf.id)
    utils.erase_sorted(en.hist_figures, hf, 'id')
    if hf.nemesis_id >= 0 then
        utils.erase_sorted(en.nemesis_ids, hf.nemesis_id)
    end
end

local function join_entity(hf, entity_id)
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

local function leave_fort_government(hf)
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
-- (header 7), so callers skip it until poll()'s grow-up branch.
-- Like DF's own entity-link add (0x140BAFBB0), a FORMER_SLAVE link to the
-- same civ comes off first and its strength carries over if higher, so a
-- freed slave taken again is listed as a slave, not as both.
local function add_slave_link(hf, civ_id)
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

local function end_slave_link(hf, civ_id)
    if not SlaveLink or not FormerSlaveLink then return end
    if convert_links(hf, civ_id, SlaveLink, FormerSlaveLink) then
        link_event(false, civ_id, hf.id, LINK_TYPE.SLAVE)
    end
end

-- Takes our SLAVE entity link off a juvenile slave's figure, with a history
-- event (header 7). Only reapply_slaves() needs it, for juvenile slaves made
-- by versions that linked them at birth. Returns true if a link was removed.
local function remove_slave_link(hf, civ_id)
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

-- True for a baby or child.
local function is_juvenile_unit(u)
    return u.profession == df.profession.BABY or u.profession == df.profession.CHILD
end

-- ---- GROWING UP: ONE REDRAW PER STAGE ----
-- DF's growth asks only for a portrait redraw (header 7). poll() calls
-- growth.redraw() for every slave and every captive being broken in, and
-- growth.scan_cages() for anyone else in a cage (header 9). rec.stage holds
-- the stage last seen; when it changes, DF is asked for one redraw through
-- the flag DF itself uses. Safe for babies and children because they carry
-- no SLAVE link (header 7), so both of DF's bakers pick the same layer set.
-- A record with no stage yet (new, or from an older version) only stores
-- it. growth.redraw() returns true when rec changed, so the caller saves.
-- One table, not separate locals: the main chunk is at Lua's 200-local
-- limit (header NOTE).
local growth = { caged = {} }

function growth.redraw(u, rec)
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
-- captive still waiting, a caged pet): their stages live in growth.caged,
-- keyed by unit id, runtime only, because a load redraws every unit anyway
-- (texpos starts empty). Units that leave the cages drop out.
function growth.scan_cages()
    local seen = {}
    for _, cage in ipairs(df.global.world.items.other.CAGE) do
        for _, ref in ipairs(cage.general_refs) do
            if df.general_ref_contains_unitst:is_instance(ref) then
                local cu = df.unit.find(ref.unit_id)
                if cu and not dfhack.units.isDead(cu) and not is_slave(cu)
                    and not state.breaking[tostring(cu.id)] then
                    local rec = growth.caged[cu.id]
                    if not rec then
                        rec = {}
                        growth.caged[cu.id] = rec
                    end
                    growth.redraw(cu, rec)
                    seen[cu.id] = true
                end
            end
        end
    end
    for id in pairs(growth.caged) do
        if not seen[id] then growth.caged[id] = nil end
    end
end

local function unassign_positions(u)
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

-- Makes u a historical figure through DF's own routine (header 6), so DF
-- can link her children to her at birth. Returns u's historical figure,
-- or nil if DF made none. Already promoted units are returned untouched.
local function promote_to_histfig(u)
    if u.hist_figure_id < 0 then
        local ok, err = pcall(function() u:create_nemesis(0, 1, false) end)
        if not ok then log_error('promote_to_histfig', err) end
    end
    return df.historical_figure.find(u.hist_figure_id)
end

-- ==========================================
-- RESTRAINTS, WEAPONS, AND COMBAT BREAK-OFF
-- ==========================================
local function cage_item_of(b)
    for _, ci in ipairs(b.contained_items) do
        if df.item_cagest:is_instance(ci.item) then return ci.item end
    end
end

local function cage_occupied(b)
    local it = cage_item_of(b)
    if not it then return true end
    for _, r in ipairs(it.general_refs) do
        if df.general_ref_contains_unitst:is_instance(r) then return true end
    end
    return false
end

local function assigned_cage_of(unit_id)
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        for _, uid in ipairs(b.assigned_units) do
            if uid == unit_id then return b end
        end
    end
end

local function is_dungeon_zone(b)
    return df.building_civzonest:is_instance(b) and b.type == df.civzone_type.Dungeon
end

local function is_in_dungeon(cage)
    if state.detached_cages[tostring(cage.id)] then return true end
    for _, r in ipairs(cage.relations) do
        if is_dungeon_zone(r) then return true end
    end
    return false
end

local function detach_dungeon_zones(cage)
    local key = tostring(cage.id)
    local zids = state.detached_cages[key] or {}
    local seen = {}
    for _, zid in ipairs(zids) do seen[zid] = true end
    for i = #cage.relations - 1, 0, -1 do
        local r = cage.relations[i]
        if is_dungeon_zone(r) then
            local zid = r.id
            cage.relations:erase(i)
            for j = #r.contained_buildings - 1, 0, -1 do
                if r.contained_buildings[j].id == cage.id then
                    r.contained_buildings:erase(j)
                end
            end
            if not seen[zid] then
                zids[#zids + 1] = zid
                seen[zid] = true
            end
        end
    end
    if #zids > 0 then
        state.detached_cages[key] = zids
    end
end

local function reattach_dungeon_zones(cage_id)
    local key = tostring(cage_id)
    local zids = state.detached_cages[key]
    if not zids then return false end
    local cage = df.building.find(cage_id)
    if cage and df.building_cagest:is_instance(cage) then
        for _, zid in ipairs(zids) do
            local z = df.building.find(zid)
            if z and is_dungeon_zone(z) then
                local has_rel = false
                for _, r in ipairs(cage.relations) do
                    if r.id == zid then has_rel = true; break end
                end
                if not has_rel then cage.relations:insert('#', z) end
                local has_cb = false
                for _, b in ipairs(z.contained_buildings) do
                    if b.id == cage.id then has_cb = true; break end
                end
                if not has_cb then z.contained_buildings:insert('#', cage) end
            end
        end
    end
    state.detached_cages[key] = nil
    return true
end

local function assign_to_cage(cage, unit_id)
    detach_dungeon_zones(cage)
    for _, uid in ipairs(cage.assigned_units) do
        if uid == unit_id then return end
    end
    cage.assigned_units:insert('#', unit_id)
end

local function unassign_from_cages(unit_id)
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        local removed = false
        for i = #b.assigned_units - 1, 0, -1 do
            if b.assigned_units[i] == unit_id then
                b.assigned_units:erase(i)
                removed = true
            end
        end
        if removed then
            for i = #b.jobs - 1, 0, -1 do
                local j = b.jobs[i]
                if j and j.job_type == df.job_type.CageLargeCreature then
                    for _, r in ipairs(j.general_refs) do
                        if df.general_ref_unit_cageest:is_instance(r) and r.unit_id == unit_id then
                            pcall(dfhack.job.removeJob, j)
                            break
                        end
                    end
                end
            end
            if #b.assigned_units == 0 and state.detached_cages[tostring(b.id)] then
                reattach_dungeon_zones(b.id)
            end
        end
    end
end

function has_slave_master()
    local grp = df.historical_entity.find(df.global.plotinfo.group_id)
    if not grp then return false end
    local dm_pos_id = nil
    for _, p in ipairs(grp.positions.own) do
        if p.code == 'DUNGEON_MASTER' then
            dm_pos_id = p.id
            break
        end
    end
    if not dm_pos_id then return false end
    for _, asgn in ipairs(grp.positions.assignments) do
        if asgn.position_id == dm_pos_id and asgn.histfig >= 0 then
            for _, u in ipairs(dfhack.units.getCitizens(true)) do
                if u.hist_figure_id == asgn.histfig
                    and not dfhack.units.isDead(u)
                    and not u.flags1.caged
                    and not is_slave(u) then
                    return true
                end
            end
        end
    end
    return false
end

function has_dungeon_zone()
    for _, b in ipairs(df.global.world.buildings.all) do
        if is_dungeon_zone(b) then return true end
    end
    return false
end

local function is_training_zone(b)
    return df.building_civzonest:is_instance(b) and b.type == df.civzone_type.AnimalTraining
end

function has_animal_training_zone()
    for _, b in ipairs(df.global.world.buildings.all) do
        if is_training_zone(b) then return true end
    end
    return false
end

local function is_trained_level(tl)
    return tl ~= nil
        and tl >= df.animal_training_level.SemiWild
        and tl <= df.animal_training_level.Domesticated
end

local function get_revert_timer(u)
    if not u or not u.status or not u.status.misc_traits then return nil end
    local rwt = df.misc_trait_type.RevertWildTimer
    for _, mt in ipairs(u.status.misc_traits) do
        if mt.id == rwt then return mt.value end
    end
    return nil
end

local function clear_revert_timer(u)
    if not u or not u.status or not u.status.misc_traits then return end
    local rwt = df.misc_trait_type.RevertWildTimer
    for i = #u.status.misc_traits - 1, 0, -1 do
        local mt = u.status.misc_traits[i]
        if mt.id == rwt then
            u.status.misc_traits:erase(i)
            pcall(function() mt:delete() end)
        end
    end
end

-- ---- HOSPITAL: HOLD THE REVERSION TIMER WHILE LAID UP ----
-- Trainers cannot reach a slave laid up in bed (DF pauses training while
-- should_not_move, measured 2026-12-01), so RevertWildTimer can run out on
-- the hospital bed (Tura, header 2). While she is laid up, keep at least
-- 3 days (3600 ticks) on the timer so a trainer can come once she is up.
-- rec.last_revert_timer follows the raise so update_slave_feelings() does
-- not read it as a training session.
-- Laid up = any of:
--   unconscious (counters.unconscious);
--   health.flags.should_not_move (DF's SHOULD_NOT_MOVE patient flag);
--   flags1.on_ground (DF's GROUNDED: lying down, conscious or not);
--   on DF's Rest job (REST: an injured unit lying in bed to heal).
-- RecoverWounded is not checked: that job (BEDCARRY) belongs to whoever
-- carries the patient. Units without the timer (Domesticated) are skipped.
local REVERT_FLOOR_IN_BED = 3600

local function hold_revert_timer_in_bed(u, rec)
    if not u.status or not u.status.misc_traits then return end
    local j = u.job.current_job
    local laid_up = is_unconscious(u)
        or (u.health ~= nil and u.health.flags.should_not_move)
        or u.flags1.on_ground
        or (j ~= nil and j.job_type == df.job_type.Rest)
    if not laid_up then return end
    local rwt = df.misc_trait_type.RevertWildTimer
    for _, mt in ipairs(u.status.misc_traits) do
        if mt.id == rwt then
            if mt.value < REVERT_FLOOR_IN_BED then
                mt.value = REVERT_FLOOR_IN_BED
                if rec then rec.last_revert_timer = REVERT_FLOOR_IN_BED end
            end
            return
        end
    end
end

local function ensure_training_assignment(unit_id)
    local tr = df.global.plotinfo.training.training_assignments
    local idx = #tr
    for i = 0, #tr - 1 do
        local aid = tr[i].animal_id
        if aid == unit_id then
            return false
        elseif aid > unit_id then
            idx = i
            break
        end
    end
    local ta = df.training_assignment:new()
    ta.animal_id = unit_id
    ta.trainer_id = -1
    ta.flags.any_trainer = true
    tr:insert(idx, ta)
    return true
end

local function remove_training_assignment(unit_id)
    local tr = df.global.plotinfo.training.training_assignments
    local removed = false
    for i = #tr - 1, 0, -1 do
        if tr[i].animal_id == unit_id then
            local ta = tr[i]
            tr:erase(i)
            pcall(function() ta:delete() end)
            removed = true
        end
    end
    return removed
end

-- Nearest reachable empty built cage placed inside a Dungeon zone.
-- Second return value distinguishes 'unreachable' (submerged/unpathable) from 'no_cage'.
local function find_free_cage(u, reserved)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil, 'unreachable' end
    local des = dfhack.maps.getTileFlags(ux, uy, uz)
    if des and (des.flow_size >= 4
        or (des.flow_size > 0 and des.liquid_type == df.tile_liquid.Magma)) then
        return nil, 'unreachable'
    end
    local upos = xyz2pos(ux, uy, uz)
    local best, best_d, any_empty = nil, nil, false
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        if (not reserved or not reserved[b.id])
            and b:getBuildStage() >= b:getMaxBuildStage()
            and #b.assigned_units == 0
            and not cage_occupied(b)
            and is_in_dungeon(b) then
            any_empty = true
            local cpos = xyz2pos(b.centerx, b.centery, b.z)
            if dfhack.maps.canWalkBetween(upos, cpos) then
                local d = (b.centerx - ux)^2 + (b.centery - uy)^2 + ((b.z - uz) * 3)^2
                if not best or d < best_d then
                    best, best_d = b, d
                end
            end
        end
    end
    if best then return best, nil end
    return nil, any_empty and 'unreachable' or 'no_cage'
end

-- Nil when u can be enslaved; otherwise reason code.
function enslave_block_reason(u)
    if not can_enslave(u) then return 'cannot_enslave' end
    if not has_slave_master() then return 'no_slave_master' end
    if not has_dungeon_zone() then return 'no_dungeon' end
    if not (u.flags1.tame and is_trained_level(u.training_level))
        and u.profession ~= df.profession.BABY
        and not has_animal_training_zone() then
        return 'no_training_zone'
    end
    return nil
end

-- Nil when u can be toggled for snatching; otherwise reason code.
function snatch_block_reason(u)
    if not u then return 'no_cage' end
    if get_snatch(u) then return nil end
    if not has_slave_master() then return 'no_slave_master' end
    if not has_dungeon_zone() then return 'no_dungeon' end
    if is_hostile(u) then return 'hostile' end
    if not assigned_cage_of(u.id) then
        local cage, fail = find_free_cage(u)
        if not cage then return fail or 'no_cage' end
    end
    return nil
end

local function release_from_cage(u)
    local cage = dfhack.units.getContainer(u)
    local x, y, z
    if cage then
        x, y, z = dfhack.items.getPosition(cage)
        for i = #cage.general_refs - 1, 0, -1 do
            local r = cage.general_refs[i]
            if df.general_ref_contains_unitst:is_instance(r) and r.unit_id == u.id then
                cage.general_refs:erase(i)
                r:delete()
            end
        end
        pcall(function()
            local b = dfhack.items.getHolderBuilding(cage)
            if b and df.building_cagest:is_instance(b) then
                for i = #b.assigned_units - 1, 0, -1 do
                    if b.assigned_units[i] == u.id then b.assigned_units:erase(i) end
                end
            end
        end)
    end
    for i = #u.general_refs - 1, 0, -1 do
        local r = u.general_refs[i]
        if df.general_ref_contained_in_itemst:is_instance(r) then
            u.general_refs:erase(i)
            r:delete()
        end
    end
    u.flags1.caged = false
    if not x then x, y, z = dfhack.units.getPosition(u) end
    if x then dfhack.units.teleport(u, xyz2pos(x, y, z)) end
end

local function release_from_chain(u)
    for _, b in ipairs(df.global.world.buildings.other.CHAIN) do
        if b.chained == u then b.chained = nil end
        if b.assigned == u then b.assigned = nil end
    end
    u.flags1.chained = false
end

local function strip_weapons(u)
    local x, y, z = dfhack.units.getPosition(u)
    if not x then return 0 end
    local pos = xyz2pos(x, y, z)
    local drop = {}
    for _, inv in ipairs(u.inventory) do
        local t = inv.item:getType()
        if inv.mode == df.inv_item_role_type.Weapon
            or t == df.item_type.WEAPON
            or t == df.item_type.SHIELD then
            drop[#drop + 1] = inv.item
        end
    end
    local n = 0
    for _, it in ipairs(drop) do
        if dfhack.items.moveToGround(it, pos) then n = n + 1 end
    end
    return n
end

local function erase_kill_order_list(orders, unit_id)
    for _, ord in ipairs(orders) do
        if df.squad_order_kill_listst:is_instance(ord) then
            for i = #ord.units - 1, 0, -1 do
                if ord.units[i] == unit_id then ord.units:erase(i) end
            end
        end
    end
end

local function clear_kill_orders(unit_id)
    for _, sq in ipairs(df.global.world.squads.all) do
        erase_kill_order_list(sq.orders, unit_id)
        for _, pos in ipairs(sq.positions) do
            erase_kill_order_list(pos.orders, unit_id)
        end
    end
end

local function flush_rel_map(u)
    if not u then return end
    local esc = df.global.world.enemy_status_cache
    local us = u.enemy.enemy_status_slot
    if not esc or us == nil or us < 0 then return end
    local rm = esc.rel_map
    local n = math.min(#rm - 1, #esc.slot_used - 1)
    for i = 0, n do
        if esc.slot_used[i] or i == us then
            rm[i][us].ur = -1
            rm[us][i].ur = -1
        end
    end
end

local function unlink_dragger(u, drop_draggee)
    if not u or not u.relationship_ids then return end
    local did = u.relationship_ids.Dragger
    if did and did >= 0 then
        local d = df.unit.find(did)
        if d and d.relationship_ids and d.relationship_ids.Draggee == u.id then
            d.relationship_ids.Draggee = -1
            d.flags4.carrying_somebody = false
            flush_rel_map(d)
        end
        u.relationship_ids.Dragger = -1
    end
    if drop_draggee then
        local gid = u.relationship_ids.Draggee
        if gid and gid >= 0 then
            local g = df.unit.find(gid)
            if g and g.relationship_ids and g.relationship_ids.Dragger == u.id then
                g.relationship_ids.Dragger = -1
                flush_rel_map(g)
            end
            u.relationship_ids.Draggee = -1
            u.flags4.carrying_somebody = false
        end
    end
end

local function strip_unit_from_activity(aid, uid, hfid)
    local a = df.activity_entry.find(aid)
    if not a then return false end
    local hit = false
    for _, ev in ipairs(a.events) do
        if df.activity_event_conflictst:is_instance(ev) then
            for _, side in ipairs(ev.sides) do
                for i = #side.unit_ids - 1, 0, -1 do
                    if side.unit_ids[i] == uid then
                        side.unit_ids:erase(i)
                        hit = true
                    end
                end
                if hfid and hfid >= 0 then
                    for i = #side.histfig_ids - 1, 0, -1 do
                        if side.histfig_ids[i] == hfid then
                            side.histfig_ids:erase(i)
                            hit = true
                        end
                    end
                end
            end
        end
    end
    return hit
end

local function remove_from_conflicts(u, extra_unit)
    if not u then return false end
    local uid, hfid = u.id, u.hist_figure_id
    local seen, removed = {}, false
    for i = #u.activities - 1, 0, -1 do
        local aid = u.activities[i]
        seen[aid] = true
        if strip_unit_from_activity(aid, uid, hfid) then
            u.activities:erase(i)
            removed = true
        end
    end
    if extra_unit and extra_unit.activities then
        for _, aid in ipairs(extra_unit.activities) do
            if not seen[aid] then
                seen[aid] = true
                if strip_unit_from_activity(aid, uid, hfid) then
                    removed = true
                end
            end
        end
    end
    u.enemy.combat_side_id = 0
    return removed
end

local function disengage_attacker(a, u)
    if not a or not u then return end
    local uid = u.id
    if a.opponent and a.opponent.unit_id == uid then
        a.opponent.unit_id = -1
    end
    if a.relationship_ids and a.relationship_ids.LastAttacker == uid then
        a.relationship_ids.LastAttacker = -1
    end
    local aw = a.enemy and a.enemy.attack_awareness
    if aw and aw.unit_id then
        for i = 0, #aw.unit_id - 1 do
            if aw.unit_id[i] == uid then
                aw.unit_id[i] = -1
                aw.unit_mvid[i] = -1
            end
        end
    end
    for _, act in ipairs(a.actions) do
        if act.type == df.unit_action_type.Attack
            and act.data.attack.target_unit_id == uid then
            act.type = df.unit_action_type.None
            act.data.attack.target_unit_id = -1
        end
    end
    remove_from_conflicts(u, a)
    flush_rel_map(a)
end

local function disengage_combat(u)
    if not u then return end
    local uid = u.id
    if u.opponent then u.opponent.unit_id = -1 end
    if u.relationship_ids then u.relationship_ids.LastAttacker = -1 end
    local aw = u.enemy and u.enemy.attack_awareness
    if aw and aw.unit_id then
        for i = 0, #aw.unit_id - 1 do
            aw.unit_id[i] = -1
            aw.unit_mvid[i] = -1
        end
    end
    for _, act in ipairs(u.actions) do
        if act.type == df.unit_action_type.Attack then
            act.type = df.unit_action_type.None
            act.data.attack.target_unit_id = -1
        end
    end
    remove_from_conflicts(u)
    for _, a in ipairs(df.global.world.units.active) do
        if a.id ~= uid and not dfhack.units.isDead(a) then
            local hit = (a.opponent and a.opponent.unit_id == uid)
                or (a.relationship_ids and a.relationship_ids.LastAttacker == uid)
            if not hit then
                local aaw = a.enemy and a.enemy.attack_awareness
                if aaw and aaw.unit_id then
                    for i = 0, #aaw.unit_id - 1 do
                        if aaw.unit_id[i] == uid then hit = true; break end
                    end
                end
                if not hit then
                    for _, act in ipairs(a.actions) do
                        if act.type == df.unit_action_type.Attack
                            and act.data.attack.target_unit_id == uid then
                            hit = true; break
                        end
                    end
                end
            end
            if hit then disengage_attacker(a, u) end
        end
    end
    flush_rel_map(u)
end

local function clear_hostile_and_visitor_flags(u)
    u.flags1.marauder = false
    u.flags1.active_invader = false
    u.flags1.invader_origin = false
    u.flags1.invades = false
    u.flags1.hidden_ambusher = false
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags1.forest = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false
    u.flags2.resident = false
    u.invasion_id = -1
    flush_rel_map(u)
end

local function detach_followers(u)
    for _, other in ipairs(df.global.world.units.active) do
        if other.following == u then other.following = nil end
    end
end

local function has_labors(u)
    for _, enabled in ipairs(u.status.labors) do
        if enabled then return true end
    end
    return false
end

-- ==========================================
-- THOUGHTS AND EMOTIONS
-- ==========================================
local TICKS_PER_YEAR    = 403200
local FEAR_RADIUS       = 14
local CRUEL_FLOOR       = -35000
local caged_gloat_cd    = {}
local torment_cd        = {}
local victim_torment_cd = {}
local slave_emo_cursor  = {}
local own_injected_emos = {}
local equip_cd          = {}
local equip_attempted   = {}
local combat_train_want = {}
local combat_duty_cd    = {}
local deploy_hold_until = {}

local function now_ticks()
    return df.global.cur_year * TICKS_PER_YEAR + df.global.cur_year_tick
end

local function is_goblin_unit(u)
    if not u then return false end
    local cr = df.global.world.raws.creatures.all[u.race]
    return cr ~= nil and cr.creature_id == 'GOBLIN'
end

local function is_elf_unit(u)
    if not u then return false end
    local cr = df.global.world.raws.creatures.all[u.race]
    return cr ~= nil and cr.creature_id == 'ELF'
end

local function is_gelded(u)
    local ok, v = pcall(function() return u.flags3.gelded end)
    return ok and v == true
end

-- Stress multiplier by training_level: even fort-born Domesticated slaves feel
-- captivity harder than free citizens (1.25x), scaling up to SemiWild (2.40x).
local function slave_stress_mult(u)
    local dom = df.animal_training_level.Domesticated
    local tl = (u and u.training_level) or dom
    if tl < 0 or tl > dom then tl = 0 end
    local gap = dom - tl
    return 1.25 + gap * 0.165, gap
end

local function scale_slave_stress(u, base, base_cap)
    local mult, gap = slave_stress_mult(u)
    local stress = math.floor(base * mult + 0.5)
    local cap = base_cap and (base_cap + gap * 5000) or nil
    return stress, cap
end

local function emotion_divider(etype)
    if etype == nil or etype < 0 then return 0 end
    local ok, div = pcall(function() return df.emotion_type.attrs[etype].divider end)
    return (ok and type(div) == 'number') and div or 0
end

local function clear_slave_runtime_mood(uid)
    slave_emo_cursor[uid] = nil
    own_injected_emos[uid] = nil
    victim_torment_cd[uid] = nil
    equip_cd[uid] = nil
    equip_attempted[uid] = nil
    combat_train_want[uid] = nil
    combat_duty_cd[uid] = nil
    deploy_hold_until[uid] = nil
end

local function add_emotion(u, emo_name, thought_name, stress_delta, stress_limit, sev, subthought)
    if not u or dfhack.units.isDead(u) then return false end
    local soul = u.status and u.status.current_soul
    local p = soul and soul.personality
    if not p then return false end
    local et = df.emotion_type[emo_name]
    local tt = df.unit_thought_type[thought_name]
    if et == nil or tt == nil then return false end
    local yr, yt = df.global.cur_year, df.global.cur_year_tick
    pcall(function()
        p.emotions:insert('#', {
            new = true,
            type = et,
            strength = 0,
            relative_strength = 0,
            thought = tt,
            subthought = subthought ~= nil and subthought or -1,
            severity = sev or 0,
            year = yr,
            year_tick = yt,
        })
        if is_slave(u) then
            local q = own_injected_emos[u.id]
            if not q then q = {}; own_injected_emos[u.id] = q end
            q[#q + 1] = { abs = yr * TICKS_PER_YEAR + yt, et = et, tt = tt }
        end
        if stress_delta and stress_delta ~= 0 then
            if stress_delta > 0 then
                if not stress_limit or p.stress < stress_limit then
                    local next_s = p.stress + stress_delta
                    if stress_limit and next_s > stress_limit then next_s = stress_limit end
                    p.stress = next_s
                end
            else
                if not stress_limit or p.stress > stress_limit then
                    local next_s = p.stress + stress_delta
                    if stress_limit and next_s < stress_limit then next_s = stress_limit end
                    p.stress = next_s
                end
            end
        end
    end)
    return true
end

local function consume_own_emotion(uid, abs_t, et, tt)
    local q = own_injected_emos[uid]
    if not q or #q == 0 then return false end
    for i = 1, #q do
        local item = q[i]
        if item.abs == abs_t and item.et == et and item.tt == tt then
            table.remove(q, i)
            return true
        end
    end
    return false
end

-- Amplifies genuine negative DF thoughts (bad sleep, rain, wounds, hauling
-- corpses, tattered clothes, etc.) weighted by training_level. Skips thoughts
-- we injected ourselves so nothing is double-counted.
local function amplify_real_negative_thoughts(u)
    local soul = u.status and u.status.current_soul
    local p = soul and soul.personality
    if not p then return end
    local emos = p.emotions
    local n = #emos
    local cur = slave_emo_cursor[u.id]

    if n == 0 then
        if not cur then
            slave_emo_cursor[u.id] = { abs = now_ticks(), count_at_abs = 0 }
            own_injected_emos[u.id] = nil
        end
        return
    end

    local last = emos[n - 1]
    local newest_abs = last.year * TICKS_PER_YEAR + last.year_tick
    local newest_count = 0
    for i = n - 1, 0, -1 do
        local e = emos[i]
        if e.year * TICKS_PER_YEAR + e.year_tick == newest_abs then
            newest_count = newest_count + 1
        else
            break
        end
    end

    -- Silent initialization on first sight (load or fresh enslavement).
    if not cur then
        slave_emo_cursor[u.id] = { abs = newest_abs, count_at_abs = newest_count }
        own_injected_emos[u.id] = nil
        return
    end

    if newest_abs < cur.abs or (newest_abs == cur.abs and newest_count <= cur.count_at_abs) then
        return
    end

    local mult, gap = slave_stress_mult(u)
    local extra_factor = mult - 1.0
    local extra_total = 0
    local same_tick_seen = 0

    for i = n - 1, 0, -1 do
        local e = emos[i]
        local e_abs = e.year * TICKS_PER_YEAR + e.year_tick
        if e_abs < cur.abs then break end
        local is_new = (e_abs > cur.abs)
        if not is_new then
            same_tick_seen = same_tick_seen + 1
            if same_tick_seen > (newest_count - cur.count_at_abs) then break end
            is_new = true
        end
        if is_new and not consume_own_emotion(u.id, e_abs, e.type, e.thought) then
            local div = emotion_divider(e.type)
            if div > 0 then
                local base = (div <= 1 and 900) or (div <= 2 and 550) or (div <= 4 and 320) or 160
                extra_total = extra_total + math.floor(base * extra_factor + 0.5)
            end
        end
    end

    slave_emo_cursor[u.id] = { abs = newest_abs, count_at_abs = newest_count }
    local q = own_injected_emos[u.id]
    if q then
        for i = #q, 1, -1 do
            if q[i].abs < newest_abs then table.remove(q, i) end
        end
    end

    local cap = 35000 + gap * 7000
    if extra_total > 0 and p.stress < cap then
        p.stress = math.min(cap, p.stress + extra_total)
    end
end

local function nearby_witnesses(x, y, z, radius, exclude_id)
    local out = {}
    if not x then return out end
    local our_civ = df.global.plotinfo.civ_id
    for _, w in ipairs(df.global.world.units.active) do
        if w.id ~= exclude_id and w.civ_id == our_civ
            and not dfhack.units.isDead(w) and not w.flags1.caged
            and not is_unconscious(w) and w.profession ~= df.profession.BABY
            and is_living_sapient(w) then
            local wx, wy, wz = dfhack.units.getPosition(w)
            if wx and math.abs(wz - z) <= 1
                and math.max(math.abs(wx - x), math.abs(wy - y)) <= radius then
                out[#out + 1] = w
            end
        end
    end
    return out
end

local function find_nearby_trainer(u)
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return nil end
    local our_civ = df.global.plotinfo.civ_id
    local best, best_score = nil, nil
    for _, c in ipairs(df.global.world.units.active) do
        if c.id ~= u.id and c.civ_id == our_civ and not dfhack.units.isDead(c)
            and not c.flags1.caged and not is_slave(c)
            and not is_unconscious(c) and c.profession ~= df.profession.BABY then
            local cx, cy, cz = dfhack.units.getPosition(c)
            if cx and math.abs(cz - uz) <= 1 then
                local d = math.max(math.abs(cx - ux), math.abs(cy - uy))
                if d <= 6 then
                    local is_tr = c.status.labors[df.unit_labor.ANIMALTRAIN] and 0 or 10
                    local gob_pen = is_goblin_unit(c) and 0 or 2
                    local score = is_tr + gob_pen + d
                    if not best_score or score < best_score then
                        best, best_score = c, score
                    end
                end
            end
        end
    end
    return best
end

local function feel_own_goblin_snatched(u)
    if not u or not is_goblin_unit(u) then return end
    add_emotion(u, 'FEAR', 'Jailed', 2500, 18000, 1)
    local x, y, z = dfhack.units.getPosition(u)
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if not is_slave(w) and is_goblin_unit(w) then
            add_emotion(w, 'UNEASINESS', 'NearCaged', 400, 6000, 0, u.race)
        end
    end
end

local function feel_slave_snatched_victim(snatcher, victim)
    if not snatcher or not victim or not is_slave(snatcher) then return end
    if not is_living_sapient(victim) then return end
    local srec = state.slaves[tostring(snatcher.id)]
    local same_kind = (snatcher.race == victim.race)
        or (srec and srec.orig_civ and srec.orig_civ >= 0 and srec.orig_civ == victim.civ_id)
    -- Abducted renders "after abducting somebody" (verified 2026-12-02): fits the snatcher.
    if same_kind then
        local st, cap = scale_slave_stress(snatcher, 2200, 24000)
        add_emotion(snatcher, 'HORROR', 'Abducted', st, cap, 2)
    else
        local st, cap = scale_slave_stress(snatcher, 1300, 20000)
        add_emotion(snatcher, 'MISERY', 'Abducted', st, cap, 1)
    end
end

local function feel_enslaved(u, orig_civ)
    local our_civ = df.global.plotinfo.civ_id
    local st1, cap1 = scale_slave_stress(u, 2400, 20000)
    add_emotion(u, 'MISERY', 'Jailed', st1, cap1, 1)
    local is_gob = is_goblin_unit(u)
    local is_elf = is_elf_unit(u)
    local own_goblin = is_gob and orig_civ == our_civ
    local x, y, z = dfhack.units.getPosition(u)
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if is_slave(w) then
            if not is_goblin_unit(w) then
                local ws, wcap = scale_slave_stress(w, 1200, 18000)
                add_emotion(w, 'FEAR', 'NearCaged', ws, wcap, 1, u.race)
            elseif own_goblin then
                local ws, wcap = scale_slave_stress(w, 450, 16000)
                add_emotion(w, 'UNEASINESS', 'NearCaged', ws, wcap, 0, u.race)
            end
        elseif is_goblin_unit(w) then
            if own_goblin then
                add_emotion(w, 'UNEASINESS', 'NearCaged', 500, 6000, 0, u.race)
            elseif not is_gob then
                add_emotion(w, is_elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'NearCagedHated',
                    is_elf and -2800 or -1800, CRUEL_FLOOR, is_elf and 2 or 1, u.race)
            end
        end
    end
end

local function feel_freed(u)
    add_emotion(u, 'RELIEF', 'JailReleased', -6000, nil, 1)
end

local function gloat_over_slave_misery(u, radius, base_relief, elf_relief, emo, elf_emo, sev, thought_name)
    if is_goblin_unit(u) then return end
    local is_elf = is_elf_unit(u)
    local relief = is_elf and elf_relief or base_relief
    local em = is_elf and elf_emo or emo
    local th = thought_name or 'NearCagedHated'
    local sub = (th == 'NearCagedHated') and u.race or -1
    local x, y, z = dfhack.units.getPosition(u)
    local seen = {}
    for _, w in ipairs(nearby_witnesses(x, y, z, radius, u.id)) do
        if not is_slave(w) and is_goblin_unit(w) then
            add_emotion(w, em, th, -relief, CRUEL_FLOOR, sev or 1, sub)
            seen[w.id] = true
        end
    end
    local owner_id = u.relationship_ids and u.relationship_ids.PetOwner or -1
    if owner_id >= 0 and not seen[owner_id] then
        local o = df.unit.find(owner_id)
        if o and not dfhack.units.isDead(o) and not o.flags1.caged
            and not is_slave(o) and is_goblin_unit(o) then
            add_emotion(o, em, th, -relief, CRUEL_FLOOR, sev or 1, sub)
        end
    end
end

local function update_slave_feelings(u, rec)
    if u.profession == df.profession.BABY then return false end
    local changed = false

    -- 1. Amplify real DF negative thoughts weighted by training_level.
    amplify_real_negative_thoughts(u)

    -- 2. Re-breaking / training maintenance session completed on an uncaged first-gen slave.
    local cur_rwt = get_revert_timer(u)
    if cur_rwt ~= nil then
        if rec.last_revert_timer == nil then
            rec.last_revert_timer = cur_rwt
            changed = true
        elseif cur_rwt > rec.last_revert_timer + 1000 then
            rec.last_revert_timer = cur_rwt
            local st1, cap1 = scale_slave_stress(u, 1300, 22000)
            local sev = (u.training_level <= df.animal_training_level.Trained) and 1 or 0
            local pick = math.random(1, 3)
            local emo = (pick == 1) and 'RESENTMENT' or ((pick == 2) and 'FEAR' or 'ANGER')
            local th  = (pick == 2) and 'Trauma' or 'GotBeaten'
            add_emotion(u, emo, th, st1, cap1, sev)
            local trainer = find_nearby_trainer(u)
            if trainer and not is_slave(trainer) and is_goblin_unit(trainer)
                and not is_goblin_unit(u) then
                local elf = is_elf_unit(u)
                local owns = u.relationship_ids and u.relationship_ids.PetOwner == trainer.id
                local gth = (owns and math.random(1, 2) == 1) and 'InteractPet' or 'GaveBeating'
                add_emotion(trainer, elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', gth,
                    elf and -1800 or -1200, CRUEL_FLOOR, elf and 1 or 0)
            end
            changed = true
        elseif cur_rwt < rec.last_revert_timer then
            rec.last_revert_timer = cur_rwt
        end
    end

    -- 3. Gelding check (initialize silently for pre-existing saves).
    local geld = is_gelded(u)
    if rec.gelded == nil then
        rec.gelded = geld
        changed = true
    elseif geld and not rec.gelded then
        rec.gelded = true
        local st1, cap1 = scale_slave_stress(u, 2400, 26000)
        local st2, cap2 = scale_slave_stress(u, 1600, 26000)
        add_emotion(u, 'ANGER', 'Trauma', st1, cap1, 2)
        add_emotion(u, 'MISERY', 'Trauma', st2, cap2, 1)
        gloat_over_slave_misery(u, FEAR_RADIUS, 1600, 2600, 'AMUSEMENT', 'GRIM_SATISFACTION', 1)
        changed = true
    end

    -- 4. War / Hunting training check.
    if rec.trained_prof == nil then
        rec.trained_prof = u.profession
        changed = true
    elseif u.profession ~= rec.trained_prof then
        rec.trained_prof = u.profession
        if u.profession == df.profession.TRAINED_WAR
            or u.profession == df.profession.TRAINED_HUNTER then
            local st1, cap1 = scale_slave_stress(u, 1800, 22000)
            add_emotion(u, 'FEAR', 'Trauma', st1, cap1, 1)
            gloat_over_slave_misery(u, FEAR_RADIUS, 1100, 1800, 'GRIM_SATISFACTION', 'AMUSEMENT', 1, 'GaveBeating')
        end
        changed = true
    end

    return changed
end

-- Replaces waterfall mist bliss for goblins with cruelty near caged non-goblins
-- and active intimidation/torment of passing non-goblin slaves.
local function poll_goblin_cruelty()
    local wf_thought  = df.unit_thought_type.Waterfall
    local indifferent = df.emotion_type.ANYTHING
    local empathy     = df.emotion_type.EMPATHY
    local amusement   = df.emotion_type.AMUSEMENT
    local now = now_ticks()
    local caged, loose_slaves = {}, {}
    for _, u in ipairs(df.global.world.units.active) do
        if not is_goblin_unit(u) and is_living_sapient(u) then
            local x, y, z = dfhack.units.getPosition(u)
            if x then
                if u.flags1.caged then
                    caged[#caged + 1] = { x = x, y = y, z = z, race = u.race, elf = is_elf_unit(u) }
                elseif is_slave(u) and not is_unconscious(u)
                    and u.profession ~= df.profession.BABY
                    and now >= (victim_torment_cd[u.id] or 0) then
                    loose_slaves[#loose_slaves + 1] = { u = u, x = x, y = y, z = z, elf = is_elf_unit(u) }
                end
            end
        end
    end

    local our_civ = df.global.plotinfo.civ_id
    for _, c in ipairs(df.global.world.units.active) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and not c.flags1.caged
            and not is_slave(c) and is_goblin_unit(c)
            and c.profession ~= df.profession.BABY then
            local soul = c.status and c.status.current_soul
            local p = soul and soul.personality
            if p then
                for i = #p.emotions - 1, math.max(0, #p.emotions - 12), -1 do
                    local e = p.emotions[i]
                    if e then
                        if wf_thought ~= nil and indifferent ~= nil
                            and e.thought == wf_thought and e.type ~= indifferent then
                            e.type = indifferent
                            e.severity = 0
                            p.stress = p.stress + 600
                        elseif empathy ~= nil and amusement ~= nil and e.type == empathy then
                            -- Goblins find others' complaints and problems amusing, not sympathetic.
                            e.type = amusement
                        end
                    end
                end
            end
            if not is_unconscious(c) then
                local cx, cy, cz = dfhack.units.getPosition(c)
                if cx then
                    if #caged > 0 and now >= (caged_gloat_cd[c.id] or 0) then
                        local best_cg = nil
                        for _, cg in ipairs(caged) do
                            if cg.z == cz and math.max(math.abs(cg.x - cx), math.abs(cg.y - cy)) <= 6 then
                                if not best_cg or (cg.elf and not best_cg.elf) then
                                    best_cg = cg
                                    if cg.elf then break end
                                end
                            end
                        end
                        if best_cg then
                            local em = best_cg.elf and 'GRIM_SATISFACTION'
                                or ((math.random(1, 2) == 1) and 'GRIM_SATISFACTION' or 'AMUSEMENT')
                            add_emotion(c, em, 'NearCagedHated',
                                best_cg.elf and -1600 or -1000, CRUEL_FLOOR, best_cg.elf and 1 or 0, best_cg.race)
                            caged_gloat_cd[c.id] = now + math.random(3600, 6000)
                        end
                    end
                    if #loose_slaves > 0 and now >= (torment_cd[c.id] or 0) then
                        local target = nil
                        for _, sl in ipairs(loose_slaves) do
                            if sl.z == cz and now >= (victim_torment_cd[sl.u.id] or 0)
                                and math.max(math.abs(sl.x - cx), math.abs(sl.y - cy)) <= 3 then
                                if not target or (sl.elf and not target.elf) then
                                    target = sl
                                    if sl.elf then break end
                                end
                            end
                        end
                        if target then
                            local cruelty = 65
                            if p then
                                local ok, v = pcall(function() return p.traits.CRUELTY end)
                                if ok and type(v) == 'number' then cruelty = v end
                            end
                            local chance = math.min(0.55, (cruelty / 280) + (target.elf and 0.10 or 0))
                            if math.random() < chance then
                                local su = target.u
                                local st, cap = scale_slave_stress(su, 450, 20000)
                                local sev = (su.training_level <= df.animal_training_level.Trained) and 1 or 0
                                -- Strictly screenshot-verified vanilla thoughts (2026-12-02).
                                -- Only emit InteractPet if this goblin actually owns the slave as a pet.
                                local owns = su.relationship_ids and su.relationship_ids.PetOwner == c.id
                                local roll = math.random(1, 3)
                                local semo, sth, gth
                                if roll == 1 then
                                    semo, sth, gth = 'ANGER', 'Argument', 'Argument'
                                elseif roll == 2 then
                                    semo, sth, gth = 'RESENTMENT', 'Attacked', owns and 'InteractPet' or 'GaveBeating'
                                else
                                    semo, sth, gth = 'FEAR', 'GotBeaten', 'GaveBeating'
                                end
                                add_emotion(su, semo, sth, st, cap, sev)
                                local gemo = target.elf and 'GRIM_SATISFACTION' or 'AMUSEMENT'
                                add_emotion(c, gemo, gth,
                                    target.elf and -1400 or -900, CRUEL_FLOOR, target.elf and 1 or 0)
                                torment_cd[c.id] = now + math.random(4800, 8400)
                                victim_torment_cd[su.id] = now + math.random(8400, 16800)
                            else
                                torment_cd[c.id] = now + math.random(600, 1200)
                            end
                        end
                    end
                end
            end
        end
    end
end

-- Called by butchery.lua when a living sapient is slaughtered at a butcher shop.
function on_slaughter(u, shop, was_ours)
    if not goblin_fort or not u or not shop then return end
    local is_gob = is_goblin_unit(u)
    local is_elf = is_elf_unit(u)
    local own_goblin = is_gob and (was_ours or u.civ_id == df.global.plotinfo.civ_id)
    local x, y, z = shop.centerx, shop.centery, shop.z
    for _, w in ipairs(nearby_witnesses(x, y, z, FEAR_RADIUS, u.id)) do
        if is_slave(w) then
            if not is_goblin_unit(w) then
                local ws, wcap = scale_slave_stress(w, 2000, 22000)
                add_emotion(w, 'HORROR', 'Trauma', ws, wcap, 2)
            elseif own_goblin then
                local ws, wcap = scale_slave_stress(w, 750, 18000)
                add_emotion(w, 'UNEASINESS', 'Trauma', ws, wcap, 1)
            end
        elseif is_goblin_unit(w) then
            if own_goblin then
                -- Self-preservation ("could be me next"), not moral outrage over cannibalism.
                add_emotion(w, 'UNEASINESS', 'Trauma', 600, 8000, 0)
            elseif not is_gob then
                add_emotion(w, is_elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'NearCagedHated',
                    is_elf and -2500 or -1500, CRUEL_FLOOR, is_elf and 2 or 1, u.race)
            end
        end
    end
end

local function feel_breaking_round(u, trainer)
    local st, cap = scale_slave_stress(u, 1400, 24000)
    local roll = math.random(1, 3)
    local emo = (roll == 1) and 'FEAR' or ((roll == 2) and 'RESENTMENT' or 'MISERY')
    local th  = (roll == 3) and 'Trauma' or 'GotBeaten'
    add_emotion(u, emo, th, st, cap, 1)
    if trainer and not is_slave(trainer) and is_goblin_unit(trainer)
        and not is_goblin_unit(u) then
        local elf = is_elf_unit(u)
        add_emotion(trainer, elf and 'GRIM_SATISFACTION' or 'AMUSEMENT', 'GaveBeating',
            elf and -1800 or -1200, CRUEL_FLOOR, elf and 1 or 0)
    end
end

-- ==========================================
-- ENSLAVE, BREAK-IN, AND FREE
-- ==========================================
local function compute_break_rounds(u)
    if u and u.profession == df.profession.CHILD then return 1 end
    local rounds = 3
    local soul = u and u.status and u.status.current_soul
    if soul then
        local ok_wp, wp = pcall(function()
            return soul.mental_attrs[df.mental_attribute_type.WILLPOWER].value
        end)
        if ok_wp and type(wp) == 'number' then
            if wp >= 1800 then
                rounds = rounds + 2
            elseif wp >= 1350 then
                rounds = rounds + 1
            elseif wp < 700 then
                rounds = rounds - 1
            end
        end
        local p = soul.personality
        if p and p.traits then
            local function tr(name)
                local ok, v = pcall(function() return p.traits[name] end)
                return (ok and type(v) == 'number') and v or 50
            end
            if tr('BRAVERY') + tr('PERSEVERANCE') + tr('PRIDE') >= 195 then
                rounds = rounds + 1
            elseif tr('BRAVERY') <= 25 or tr('STRESS_VULNERABILITY') >= 75
                or tr('DEPRESSION_PROPENSITY') >= 75 then
                rounds = rounds - 1
            end
            if (p.stress or 0) >= 10000 then
                rounds = rounds - 1
            end
        end
    end
    if u and ((u.body and #u.body.wounds >= 4)
        or (u.health and u.health.flags and u.health.flags.needs_healthcare)) then
        rounds = rounds - 1
    end
    return math.max(2, math.min(6, rounds))
end
local function finish_enslave(u, brec)
    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local srec = state.snatch_marks[key]
    -- Promoted while the unit still carries its own civ, so the figure is
    -- a member of the civ it came from; add_slave_link() below adds ours
    -- (for a baby or child, not until it grows up: header 7).
    local hf = promote_to_histfig(u)

    local orig_civ = (brec and brec.orig_civ) or u.civ_id
    if orig_civ < 0 and srec and srec.orig_civ and srec.orig_civ >= 0 then
        orig_civ = srec.orig_civ
    end
    if orig_civ < 0 and hf and hf.civ_id >= 0 then
        orig_civ = hf.civ_id
    end
    local orig_pop = (brec and brec.orig_pop) or u.population_id
    local orig_prof = (brec and brec.orig_prof) or (u.custom_profession or '')
    local orig_prof_enum = (brec and brec.orig_prof_enum) or u.profession

    local is_baby = (u.profession == df.profession.BABY)
    local is_child = (u.profession == df.profession.CHILD)
    local is_juvenile = is_baby or is_child
    -- Orphan babies disappear from the map and UI if popped out of a cage
    -- without a carrier (seen 2026-12-02 on U7358). Keep them caged as
    -- Domesticated slaves until poll() sees them age up to CHILD (header 9).
    if not is_baby then
        if u.flags1.caged then release_from_cage(u) end
        if u.flags1.chained then release_from_chain(u) end
        unassign_from_cages(u.id)
    end

    strip_weapons(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    detach_followers(u)

    if u.military.squad_id ~= -1 then
        pcall(dfhack.military.removeFromSquad, u.id)
    end
    unassign_positions(u)
    clear_kill_orders(u.id)
    disengage_combat(u)

    clear_hostile_and_visitor_flags(u)
    u.flags2.slaughter = false

    -- Babies become permanent Domesticated slaves immediately; adults preserve
    -- DF's rolled training_level and RevertWildTimer from the break-in pass.
    if is_baby then
        u.training_level = df.animal_training_level.Domesticated
        clear_revert_timer(u)
    elseif not is_trained_level(u.training_level) then
        u.training_level = df.animal_training_level.SemiWild
    end

    -- Native troll-laborer state: Livestock + Labor, no squads, no nobles.
    u.civ_id = our_civ
    u.population_id = -1
    u.flags1.tame = true
    if is_baby then
        u.profession = df.profession.BABY
        u.profession2 = df.profession.BABY
    elseif is_child then
        u.profession = df.profession.CHILD
        u.profession2 = df.profession.CHILD
    else
        u.profession = df.profession.STANDARD
        u.profession2 = df.profession.STANDARD
    end
    u.enemy.caste_flags.CAN_SPEAK = false
    u.enemy.caste_flags.PET = true
    u.enemy.caste_flags.TRAINABLE_WAR = not is_juvenile
    u.enemy.caste_flags.TRAINABLE_HUNTING = not is_juvenile
    if not is_juvenile then
        local cf = df.global.world.raws.creatures.all[u.race].caste[u.caste].flags
        cf.TRAINABLE_WAR = true
        cf.TRAINABLE_HUNTING = true
    end
    u.custom_profession = is_baby and 'Slave Baby' or (is_child and 'Slave Child' or 'Slave')
    if is_juvenile then
        for i = 0, #u.status.labors - 1 do
            u.status.labors[i] = false
        end
    else
        if not has_labors(u) then
            dfhack.units.setAutomaticProfessions(u)
        end
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    -- Keep first-gen slaves assigned so native trainers maintain them uncaged.
    if not is_baby and u.training_level < df.animal_training_level.Domesticated then
        ensure_training_assignment(u.id)
    else
        remove_training_assignment(u.id)
    end

    -- No SLAVE link while a baby or child: poll()'s grow-up branch adds it
    -- (header 7).
    if hf then
        leave_fort_government(hf)
        if not is_juvenile then add_slave_link(hf, our_civ) end
    end

    local kept_caged = is_baby and (u.flags1.caged or u.flags1.chained)
    state.breaking[key] = nil
    state.snatch_marks[key] = nil
    state.freed_ids[key] = nil
    clear_slave_runtime_mood(u.id)
    state.slaves[key] = {
        hf = hf and hf.id or -1,
        orig_civ = orig_civ,
        orig_pop = orig_pop,
        orig_prof = orig_prof,
        orig_prof_enum = is_juvenile and df.profession.STANDARD or orig_prof_enum,
        born_slave = is_baby and true or nil,
        was_juvenile = is_juvenile and true or nil,
        caged_baby = kept_caged and true or nil,
        gelded = is_gelded(u),
        trained_prof = u.profession,
        last_revert_timer = (not is_baby) and get_revert_timer(u) or nil,
        name = dfhack.df2utf(unit_name(u)),
    }
    state.stats.enslaved = (state.stats.enslaved or 0) + 1
    feel_enslaved(u, orig_civ)
    save()

    if kept_caged then
        announce(unit_name(u) .. ' has been enslaved (kept caged until grown).', COLOR_YELLOW)
    else
        announce(unit_name(u) .. ' has been broken and enslaved.', COLOR_YELLOW)
    end
    return true
end

function enslave(u)
    if is_breaking(u) then
        return false, 'Captive is already being broken in.'
    end
    if not can_enslave(u) then
        return false, 'Target must be a living caged or chained sapient.'
    end
    local reason = enslave_block_reason(u)
    if reason == 'no_slave_master' then
        announce('Appoint a slave master to enslave captives.', COLOR_LIGHTRED)
        return false, 'Requires an appointed slave master.'
    elseif reason == 'no_dungeon' then
        announce('Designate a dungeon zone to enslave captives.', COLOR_LIGHTRED)
        return false, 'Requires a dungeon zone.'
    elseif reason == 'no_training_zone' then
        announce('Designate an animal training zone to break in captives.', COLOR_LIGHTRED)
        return false, 'Requires an animal training zone.'
    end

    -- Already broken in (tame and trained) or a snatched baby: finalize immediately.
    if (u.flags1.tame and is_trained_level(u.training_level))
        or u.profession == df.profession.BABY then
        return finish_enslave(u, nil)
    end

    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local srec = state.snatch_marks[key]
    -- Promote at the start of break-in: a pregnant captive can give birth
    -- in the cage before she is enslaved (header 6).
    local hf = promote_to_histfig(u)

    local orig_civ = u.civ_id
    if orig_civ < 0 and srec and srec.orig_civ and srec.orig_civ >= 0 then
        orig_civ = srec.orig_civ
    end
    if orig_civ < 0 and hf and hf.civ_id >= 0 then
        orig_civ = hf.civ_id
    end
    local orig_pop = u.population_id
    local orig_prof = u.custom_profession or ''
    local orig_prof_enum = u.profession

    strip_weapons(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    detach_followers(u)
    if u.military.squad_id ~= -1 then
        pcall(dfhack.military.removeFromSquad, u.id)
    end
    unassign_positions(u)
    clear_kill_orders(u.id)
    disengage_combat(u)
    clear_hostile_and_visitor_flags(u)
    u.flags2.slaughter = false

    -- Queue native DF animal training while keeping outsider civ_id and
    -- CAN_SPEAK intact (verified 2026-12-02 on U7354: TrainAnimal runs with
    -- foreign civ_id and preserves the red Caged Prisoner label). Only drop
    -- civ_id to -1 when breaking our own fort's goblins.
    if orig_civ == our_civ then
        u.civ_id = -1
    end
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    if u.flags1.caged and orig_civ ~= our_civ then
        u.flags1.marauder = true
    end
    u.enemy.caste_flags.PET = false
    clear_revert_timer(u)
    flush_rel_map(u)

    local need = compute_break_rounds(u)
    ensure_training_assignment(u.id)
    state.snatch_marks[key] = nil
    state.breaking[key] = {
        hf = hf and hf.id or -1,
        orig_civ = orig_civ,
        orig_pop = orig_pop,
        orig_prof = orig_prof,
        orig_prof_enum = orig_prof_enum,
        rounds_done = 0,
        rounds_needed = need,
        next_round_tick = 0,
        name = dfhack.df2utf(unit_name(u)),
    }
    save()

    announce(('Breaking in %s for slavery (0/%d).'):format(unit_name(u), need), COLOR_YELLOW)
    return true
end

function cancel_breaking(u)
    if not u or not is_breaking(u) then
        return false, 'Selected creature is not being broken in.'
    end
    local key = tostring(u.id)
    local brec = state.breaking[key]
    local our_civ = df.global.plotinfo.civ_id

    remove_training_assignment(u.id)
    clear_revert_timer(u)
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    u.civ_id = (brec and brec.orig_civ and brec.orig_civ >= 0) and brec.orig_civ or -1
    if u.flags1.caged and u.civ_id ~= our_civ then
        u.flags1.marauder = true
    else
        u.flags1.marauder = false
    end
    u.enemy.caste_flags.CAN_SPEAK = dfhack.units.casteFlagSet(
        u.race, u.caste, df.caste_raw_flags.CAN_SPEAK)
    u.enemy.caste_flags.PET = false
    flush_rel_map(u)

    state.breaking[key] = nil
    save()

    announce('Cancelled breaking in ' .. unit_name(u) .. '.', COLOR_GREY)
    return true
end

function free(u)
    if not u or not is_slave(u) then
        return false, 'Selected creature is not a slave.'
    end

    local key = tostring(u.id)
    local rec = state.slaves[key]
    local our_civ = df.global.plotinfo.civ_id
    local our_grp = df.global.plotinfo.group_id

    -- A caged baby stays caged, and on its cage's assignment, until it
    -- grows (header 9): poll() section 1d lets it out as a child. An orphan
    -- baby popped out of a cage vanished (U7358).
    if u.flags1.caged and u.profession == df.profession.BABY then
        state.caged_freed[key] = true
    else
        if u.flags1.caged then release_from_cage(u) end
        unassign_from_cages(u.id)
    end
    if u.flags1.chained then release_from_chain(u) end
    unlink_dragger(u, false)
    if state.snatch_marks[key] then
        state.snatch_marks[key] = nil
        sync_snatch_haul_suppression()
    end

    remove_training_assignment(u.id)
    clear_revert_timer(u)
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    u.relationship_ids.PetOwner = -1
    if u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER
        or u.profession == df.profession.STANDARD then
        local rp = (rec and rec.orig_prof_enum) or df.profession.STANDARD
        u.profession = rp
        u.profession2 = rp
    end
    u.enemy.caste_flags.CAN_SPEAK = dfhack.units.casteFlagSet(
        u.race, u.caste, df.caste_raw_flags.CAN_SPEAK)
    u.enemy.caste_flags.PET = false
    u.enemy.caste_flags.TRAINABLE_WAR = false
    u.enemy.caste_flags.TRAINABLE_HUNTING = false
    u.custom_profession = (rec and rec.orig_prof) or ''
    if rec and rec.orig_civ == our_civ and rec.orig_pop and rec.orig_pop >= 0 then
        u.population_id = rec.orig_pop
    end

    local hf = df.historical_figure.find(u.hist_figure_id)
    if hf then
        end_slave_link(hf, our_civ)
        if rec and rec.orig_civ and rec.orig_civ >= 0 and rec.orig_civ ~= our_civ then
            if convert_links(hf, rec.orig_civ,
                df.histfig_entity_link_memberst, df.histfig_entity_link_former_memberst) then
                link_event(false, rec.orig_civ, hf.id, LINK_TYPE.MEMBER)
            end
            remove_hf_from_entity(hf, rec.orig_civ)
        end
        join_entity(hf, our_civ)
        join_entity(hf, our_grp)
        hf.civ_id = our_civ
    end

    restore_deployed_labors_for(u, key)
    if u.profession ~= df.profession.BABY and u.profession ~= df.profession.CHILD
        and not has_labors(u) then
        dfhack.units.setAutomaticProfessions(u)
    end
    state.slaves[key] = nil
    state.freed_ids[key] = true
    clear_slave_runtime_mood(u.id)
    state.stats.freed = (state.stats.freed or 0) + 1
    feel_freed(u)
    save()

    announce(unit_name(u) .. ' has been freed and is now a citizen.', COLOR_LIGHTGREEN)
    return true
end

-- ==========================================
-- SNATCHING
-- ==========================================
local function provoke_hostile(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    unlink_dragger(u, false)
    local fleeing_merchant = u.flags1.merchant
    u.following = nil
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false
    u.flags1.marauder = true
    if fleeing_merchant then
        u.flags1.forest = true
        u.flags1.active_invader = false
        u.flags1.invades = false
    else
        u.flags1.forest = false
        u.flags1.active_invader = true
        u.flags1.invades = true
    end
    flush_rel_map(u)
end

local function same_civ_nearby(u, civ_id, radius, z_band)
    local out = {}
    if not civ_id or civ_id < 0 then return out end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return out end
    local upos = xyz2pos(ux, uy, uz)
    for _, other in ipairs(df.global.world.units.active) do
        if other.id ~= u.id and other.civ_id == civ_id
            and is_living_sapient(other) and not is_slave(other)
            and not other.flags1.caged and not other.flags1.chained
            and not is_vulnerable(other) then
            local ox, oy, oz = dfhack.units.getPosition(other)
            if ox and math.abs(oz - uz) <= z_band
                and math.max(math.abs(ox - ux), math.abs(oy - uy)) <= radius
                and dfhack.maps.canWalkBetween(upos, xyz2pos(ox, oy, oz)) then
                out[#out + 1] = other
            end
        end
    end
    return out
end

-- True once the CageLargeCreature snatcher physically reaches the target (or bags them).
local function snatch_contact(u, rec)
    if u.flags1.caged then return true end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return false end
    local cage = (rec.cage_id and rec.cage_id >= 0) and df.building.find(rec.cage_id)
        or assigned_cage_of(u.id)
    local our_civ = df.global.plotinfo.civ_id
    for _, w in ipairs(df.global.world.units.active) do
        if w.id ~= u.id and w.civ_id == our_civ and not dfhack.units.isDead(w) then
            local j = w.job.current_job
            if j and j.job_type == df.job_type.CageLargeCreature then
                local holder = nil
                pcall(function() holder = dfhack.job.getHolder(j) end)
                local same_cage = (not cage)
                    or (holder and holder.id == cage.id)
                    or (j.pos.x == cage.centerx and j.pos.y == cage.centery and j.pos.z == cage.z)
                if same_cage then
                    if u.following == w then return true end
                    local wx, wy, wz = dfhack.units.getPosition(w)
                    if wx and wz == uz
                        and math.max(math.abs(wx - ux), math.abs(wy - uy)) <= 2 then
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- Flips every other living awake outsider of civ_id on the map hostile, and
-- cancels any pending peaceful snatch cages on them so they must be won in combat.
local function aggro_civ_on_map(civ_id, snatched_id)
    local our_civ = df.global.plotinfo.civ_id
    if not civ_id or civ_id < 0 or civ_id == our_civ then return 0 end
    local n = 0
    for _, other in ipairs(df.global.world.units.active) do
        if other.id ~= snatched_id and other.civ_id == civ_id
            and is_living_sapient(other) and not is_slave(other)
            and not other.flags1.caged and not other.flags1.chained
            and not is_downed(other) then
            provoke_hostile(other)
            local okey = tostring(other.id)
            local orec = state.snatch_marks[okey]
            if orec and orec.mode == 'snatching' then
                unassign_from_cages(other.id)
                state.snatch_marks[okey] = nil
            end
            n = n + 1
        end
    end
    if n > 0 and state.capture_downed and start_combat_watch then
        start_combat_watch()
    end
    return n
end

local function has_active_snatcher(u, rec)
    local our_civ = df.global.plotinfo.civ_id
    if u.following and u.following.civ_id == our_civ
        and not dfhack.units.isDead(u.following) then
        return true
    end
    local cage = (rec.cage_id and rec.cage_id >= 0) and df.building.find(rec.cage_id)
        or assigned_cage_of(u.id)
    if not cage then return false end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return false end
    for _, j in ipairs(cage.jobs) do
        if j and j.job_type == df.job_type.CageLargeCreature then
            local w = dfhack.job.getWorker(j)
            if w and not dfhack.units.isDead(w) then
                local wx, wy, wz = dfhack.units.getPosition(w)
                if wx and wz == uz
                    and math.max(math.abs(wx - ux), math.abs(wy - uy)) <= 4 then
                    return true
                end
            end
        end
    end
    return false
end

local function on_outsider_snatched(u, rec)
    rec.alerted = true
    local civ_id = rec.aggro_civ
    -- Drop merchant/visitor departure ties without making the grabbed victim hostile.
    u.flags1.merchant = false
    u.flags1.diplomat = false
    u.flags2.visitor = false
    u.flags2.visitor_uninvited = false

    local witnesses = same_civ_nearby(u, civ_id, WITNESS_RADIUS, 0)
    if is_vulnerable(u) and #witnesses == 0 then
        announce('Quietly snatched ' .. unit_name(u) .. '.', COLOR_LIGHTCYAN)
        return
    end

    rec.loud = true
    local n = aggro_civ_on_map(civ_id, u.id)
    if n > 0 then
        announce(('%s was snatched - %d %s turned hostile!'):format(
            unit_name(u), n, n == 1 and 'companion has' or 'companions have'), COLOR_LIGHTRED)
    else
        announce('Snatched ' .. unit_name(u) .. '.', COLOR_YELLOW)
    end
end

local HAUL_ANIMAL = df.unit_labor.HAUL_ANIMALS

local function is_excluded_snatcher(w)
    if not w then return false end
    if not get_slaves_snatch() and is_slave(w) then return true end
    if not get_beasts_snatch() and not is_slave(w) and w.flags1.tame then return true end
    return false
end

local function restore_suppressed_haul()
    if not HAUL_ANIMAL or not state.suppressed_haul then return false end
    local changed = false
    for uid_str in pairs(state.suppressed_haul) do
        local u = df.unit.find(tonumber(uid_str))
        if u and not dfhack.units.isDead(u) then
            u.status.labors[HAUL_ANIMAL] = true
        end
        state.suppressed_haul[uid_str] = nil
        changed = true
    end
    return changed
end

sync_snatch_haul_suppression = function()
    if not HAUL_ANIMAL or not goblin_fort then return false end
    local snatch_active = (next(state.snatch_marks) ~= nil)
    if not snatch_active or (get_slaves_snatch() and get_beasts_snatch()) then
        return restore_suppressed_haul()
    end
    local our_civ = df.global.plotinfo.civ_id
    local changed = false
    for _, u in ipairs(df.global.world.units.active) do
        if u.civ_id == our_civ and not dfhack.units.isDead(u) then
            local key = tostring(u.id)
            if is_excluded_snatcher(u) then
                if u.status.labors[HAUL_ANIMAL] then
                    u.status.labors[HAUL_ANIMAL] = false
                    state.suppressed_haul[key] = true
                    changed = true
                end
            elseif state.suppressed_haul[key] then
                u.status.labors[HAUL_ANIMAL] = true
                state.suppressed_haul[key] = nil
                changed = true
            end
        end
    end
    for uid_str in pairs(state.suppressed_haul) do
        local u = df.unit.find(tonumber(uid_str))
        if not u or dfhack.units.isDead(u) then
            state.suppressed_haul[uid_str] = nil
            changed = true
        end
    end
    return changed
end

local function prioritize_snatch_job(unit_id, rec)
    local b = assigned_cage_of(unit_id)
    if not b then return end
    local found = false
    for i = #b.jobs - 1, 0, -1 do
        local j = b.jobs[i]
        if j and j.job_type == df.job_type.CageLargeCreature then
            local w = dfhack.job.getWorker(j)
            if w and (w.id == unit_id or is_excluded_snatcher(w)) then
                local target = df.unit.find(unit_id)
                if target and target.relationship_ids
                    and target.relationship_ids.Dragger == w.id then
                    unlink_dragger(target, false)
                end
                pcall(dfhack.job.removeJob, j)
            else
                found = true
                j.flags.do_now = true
                j.recheck_cntdn = 0
            end
        end
    end
    if found then
        if rec then rec.no_job_polls = 0 end
    elseif rec then
        rec.no_job_polls = (rec.no_job_polls or 0) + 1
        if rec.no_job_polls >= 2 then
            rec.no_job_polls = 0
            unassign_from_cages(unit_id)
            assign_to_cage(b, unit_id)
        end
    end
end

local function unpacify_captive(u, rec)
    if not u or not rec or not rec.pacified then return end
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    u.civ_id = (rec.orig_civ and rec.orig_civ >= 0) and rec.orig_civ or -1
    flush_rel_map(u)
    rec.pacified = false
    rec.unpacify_tick = nil
end

local function get_kill_order_squads(uid)
    local out, seen = {}, {}
    for _, sq in ipairs(df.global.world.squads.all) do
        local hit = false
        for _, ord in ipairs(sq.orders) do
            if df.squad_order_kill_listst:is_instance(ord) then
                for _, id in ipairs(ord.units) do
                    if id == uid then hit = true; break end
                end
            end
            if hit then break end
        end
        if not hit then
            for _, pos in ipairs(sq.positions) do
                for _, ord in ipairs(pos.orders) do
                    if df.squad_order_kill_listst:is_instance(ord) then
                        for _, id in ipairs(ord.units) do
                            if id == uid then hit = true; break end
                        end
                    end
                    if hit then break end
                end
                if hit then break end
            end
        end
        if hit and not seen[sq.id] then
            seen[sq.id] = true
            out[#out + 1] = sq.id
        end
    end
    return out
end

local function restore_kill_orders(uid, squad_ids)
    if not squad_ids or #squad_ids == 0 then return end
    for _, sid in ipairs(squad_ids) do
        local sq = df.squad.find(sid)
        if sq then
            for _, ord in ipairs(sq.orders) do
                if df.squad_order_kill_listst:is_instance(ord) then
                    local has = false
                    for _, id in ipairs(ord.units) do
                        if id == uid then has = true; break end
                    end
                    if not has then ord.units:insert('#', uid) end
                    break
                end
            end
        end
    end
end

local STRUGGLE_INTERVAL = 500

local function is_helpless_for_snatch(u)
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
    if not caste_flag(u, 'CAN_LEARN') and is_predator_or_large_beast(u) then
        return false
    end
    if not caste_flag(u, 'NOPAIN') and (u.counters.pain or 0) >= 75 then return true end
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

local function unit_skill(u, name)
    local sk = df.job_skill[name]
    if sk == nil then
        log_error('unit_skill', 'unknown job_skill ' .. tostring(name))
        return 0
    end
    return dfhack.units.getEffectiveSkill(u, sk) or 0
end

local function unit_armed_state(u)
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
        local v = unit_skill(u, name)
        if v > best then best = v end
    end
    return best
end

local function natural_threat_bonus(u, size)
    local bonus = 0
    local size_scale = math.min(1.0, math.max(0.05, size / 6000))
    local sapient = caste_flag(u, 'CAN_LEARN')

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

    if caste_flag(u, 'LARGE_PREDATOR') or caste_flag(u, 'AMBUSHPREDATOR') then
        bonus = bonus + 20 * size_scale
    end
    if caste_flag(u, 'WEBBER') or caste_flag(u, 'THICKWEB') then
        bonus = bonus + 20 * size_scale
    end
    if caste_flag(u, 'FLIER') and not u.flags1.on_ground then
        bonus = bonus + 25
    end
    local ok_bd, bd = pcall(function()
        return df.global.world.raws.creatures.all[u.race].caste[u.caste].misc.buildingdestroyer
    end)
    if ok_bd and type(bd) == 'number' and bd >= 1 then
        bonus = bonus + (bd >= 2 and 25 or 15)
    end
    if is_boss_caste(u) then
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

        local pain = caste_flag(u, 'NOPAIN') and 0 or (u.counters.pain or 0)
        local exh  = caste_flag(u, 'NOEXERT') and 0 or (u.counters2.exhaustion or 0)
        local stun = caste_flag(u, 'NOSTUN') and 0 or (u.counters.stunned or 0)
        local wind = caste_flag(u, 'NOEXERT') and 0 or (u.counters.winded or 0)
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
        + unit_skill(snatcher, 'WRESTLING') * 3
        + unit_skill(snatcher, 'SNEAK') * 2.5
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
        + unit_skill(victim, 'WRESTLING') * 3
        + unit_skill(victim, 'DODGING') * 2
    if has_wep then
        v_score = v_score + 35 + best_weapon_skill(victim) * 2.5
    end
    if has_shd then
        v_score = v_score + 10 + unit_skill(victim, 'SHIELD') * 1.5
    end

    return s_score - v_score
end

local function snatch_grab_succeeds(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) - 10
    local chance = math.max(0.0, math.min(0.92, 0.50 + diff / 100))
    if chance <= 0 then return false end
    return math.random() < chance
end

local function snatch_escape_succeeds(snatcher, victim)
    local diff = snatch_contest_diff(snatcher, victim) + 20
    local escape_chance = math.max(0.0, math.min(0.85, 0.25 - diff / 140))
    if escape_chance <= 0 then return false end
    return math.random() < escape_chance
end

local function subdue_and_assign(u, cage, explicit)
    local orig_civ = u.civ_id
    if orig_civ < 0 then
        local hf = df.historical_figure.find(u.hist_figure_id)
        if hf and hf.civ_id >= 0 then orig_civ = hf.civ_id end
    end
    local kill_squads = get_kill_order_squads(u.id)
    strip_weapons(u)
    clear_kill_orders(u.id)
    clear_hostile_and_visitor_flags(u)
    unlink_dragger(u, true)
    -- Civ-less untamed neutral for the haul: never touches fort Residents or
    -- hospital systems, stops war-civ re-aggro, and prevents caravan allies
    -- from attacking their own downed companion. unpacify_captive() restores
    -- orig_civ once caged or released.
    u.civ_id = -1
    u.flags1.tame = false
    disengage_combat(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    -- Keep caravan guards/escorts fighting instead of walking off the map
    -- when pacifying their merchant drops u.civ_id to -1 (traced 2026-12-02).
    -- Must run BEFORE detach_followers(u) clears g.following.
    local oc = df.global.plotinfo.civ_id
    if orig_civ and orig_civ >= 0 and orig_civ ~= oc then
        local ux, uy, uz = dfhack.units.getPosition(u)
        for _, g in ipairs(df.global.world.units.active) do
            if g.id ~= u.id and g.civ_id == orig_civ
                and is_living_sapient(g) and not g.flags1.caged
                and not is_slave(g) and not state.snatch_marks[tostring(g.id)]
                and g.profession ~= df.profession.BABY
                and g.profession ~= df.profession.CHILD then
                local is_escort = (g.following and g.following.id == u.id)
                local near_guard = false
                if not is_escort and ux and not g.flags1.merchant then
                    local gx, gy, gz = dfhack.units.getPosition(g)
                    if gx and math.abs(gz - uz) <= 2
                        and math.max(math.abs(gx - ux), math.abs(gy - uy)) <= 25 then
                        local has_wep = unit_armed_state(g)
                        if has_wep then near_guard = true end
                    end
                end
                if is_escort or near_guard then
                    g.flags1.forest = false
                    g.flags1.marauder = true
                    g.flags1.active_invader = true
                    g.flags1.invades = true
                    flush_rel_map(g)
                end
            end
        end
    end
    detach_followers(u)

    local rec = {
        mode = 'hauling',
        explicit = explicit and true or false,
        cage_id = cage.id,
        orig_civ = orig_civ,
        kill_squads = kill_squads,
        pacified = true,
        alerted = true,
    }
    state.snatch_marks[tostring(u.id)] = rec
    sync_snatch_haul_suppression()
    assign_to_cage(cage, u.id)
    prioritize_snatch_job(u.id, rec)
    if start_combat_watch then start_combat_watch() end
    announce(unit_name(u) .. ' is incapacitated and marked for the dungeon.', COLOR_YELLOW)
end

function set_snatch(u, on)
    if not u then return false, 'No unit selected.' end
    local key = tostring(u.id)

    if not on then
        unpacify_captive(u, state.snatch_marks[key])
        unlink_dragger(u, false)
        state.snatch_marks[key] = nil
        if not u.flags1.caged then unassign_from_cages(u.id) end
        sync_snatch_haul_suppression()
        save()
        return true
    end

    if not can_snatch(u) then
        return false, 'Target cannot be snatched.'
    end

    local reason = snatch_block_reason(u)
    if reason == 'no_slave_master' then
        announce('Appoint a slave master to snatch captives.', COLOR_LIGHTRED)
        return false, 'Requires an appointed slave master.'
    elseif reason == 'no_dungeon' then
        announce('Designate a dungeon zone with built cages to snatch captives.', COLOR_LIGHTRED)
        return false, 'Requires a dungeon zone.'
    elseif reason == 'hostile' then
        return false, 'Target is hostile.'
    end

    local our_civ = df.global.plotinfo.civ_id

    -- Non-hostile targets need a reachable empty built cage in a dungeon right now.
    local cage = assigned_cage_of(u.id) or find_free_cage(u)
    if not cage then
        announce('No reachable empty built cage in a dungeon (chains not used) for ' .. unit_name(u) .. '.', COLOR_LIGHTRED)
        return false, 'No reachable empty built cage in a dungeon (chains not used).'
    end

    -- Own citizens/residents: drag straight to the cage without aggroing the fort.
    if u.civ_id == our_civ then
        state.snatch_marks[key] = {
            mode = 'own_snatch',
            explicit = true,
            cage_id = cage.id,
            orig_civ = our_civ,
            alerted = true,
        }
        sync_snatch_haul_suppression()
        assign_to_cage(cage, u.id)
        announce('Hauling ' .. unit_name(u) .. ' to the cages.', COLOR_YELLOW)
        save()
        return true
    end

    -- Outsider: dispatch snatcher first; comrades only aggro once contact is made.
    state.snatch_marks[key] = {
        mode = 'snatching',
        explicit = true,
        cage_id = cage.id,
        aggro_civ = u.civ_id,
        orig_civ = u.civ_id,
        alerted = false,
    }
    sync_snatch_haul_suppression()
    assign_to_cage(cage, u.id)
    announce('Sending a snatcher for ' .. unit_name(u) .. '.', COLOR_YELLOW)
    save()
    return true
end

-- ==========================================
-- LOAD REAPPLY AND POLL
-- ==========================================
local function sync_slave_title(u)
    local cur = u.custom_profession or ''
    if cur ~= '' and cur ~= 'Slave' and cur ~= 'Slave Baby' and cur ~= 'Slave Child'
        and cur ~= 'War Slave' and cur ~= 'Hunting Slave' then
        return
    end
    local want = 'Slave'
    if u.profession == df.profession.BABY then
        want = 'Slave Baby'
    elseif u.profession == df.profession.CHILD then
        want = 'Slave Child'
    elseif u.profession == df.profession.TRAINED_WAR then
        want = 'War Slave'
    elseif u.profession == df.profession.TRAINED_HUNTER then
        want = 'Hunting Slave'
    end
    if cur ~= want then u.custom_profession = want end
end

local function apply_slave_runtime_flags(u)
    local is_juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)
    u.enemy.caste_flags.CAN_SPEAK = false
    u.enemy.caste_flags.PET = true
    u.enemy.caste_flags.TRAINABLE_WAR = not is_juvenile
    u.enemy.caste_flags.TRAINABLE_HUNTING = not is_juvenile
    if not is_juvenile then
        pcall(function()
            local cf = df.global.world.raws.creatures.all[u.race].caste[u.caste].flags
            cf.TRAINABLE_WAR = true
            cf.TRAINABLE_HUNTING = true
        end)
    end
    u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    sync_slave_title(u)
end

local function on_slave_reverted(u, rec, key)
    local our_civ = df.global.plotinfo.civ_id
    remove_training_assignment(u.id)
    clear_revert_timer(u)
    u.flags1.tame = false
    u.training_level = df.animal_training_level.WildUntamed
    u.flags2.resident = false
    u.relationship_ids.PetOwner = -1
    if u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER
        or u.profession == df.profession.STANDARD then
        local rp = (rec and rec.orig_prof_enum) or df.profession.STANDARD
        u.profession = rp
        u.profession2 = rp
    end
    u.enemy.caste_flags.CAN_SPEAK = dfhack.units.casteFlagSet(
        u.race, u.caste, df.caste_raw_flags.CAN_SPEAK)
    u.enemy.caste_flags.PET = false
    u.enemy.caste_flags.TRAINABLE_WAR = false
    u.enemy.caste_flags.TRAINABLE_HUNTING = false
    u.custom_profession = (rec and rec.orig_prof) or ''
    if rec and rec.orig_civ and rec.orig_civ >= 0 and rec.orig_civ ~= our_civ then
        u.civ_id = rec.orig_civ
    else
        u.civ_id = -1
    end

    local hf = df.historical_figure.find(u.hist_figure_id)
    if hf then end_slave_link(hf, our_civ) end

    restore_deployed_labors_for(u, key)
    state.slaves[key] = nil
    clear_slave_runtime_mood(u.id)
    if not u.flags1.caged and not u.flags1.chained then
        provoke_hostile(u)
        if state.capture_downed and start_combat_watch then start_combat_watch() end
        announce(unit_name(u) .. ' broke free of training and turned hostile!', COLOR_LIGHTRED)
    else
        u.flags1.marauder = true
        flush_rel_map(u)
        announce(unit_name(u) .. ' reverted to a wild prisoner!', COLOR_LIGHTRED)
    end
end

local function register_born_slave(u)
    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local hf = df.historical_figure.find(u.hist_figure_id)
    local juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)

    u.civ_id = our_civ
    u.population_id = -1
    u.flags1.tame = true
    u.training_level = df.animal_training_level.Domesticated
    clear_revert_timer(u)
    remove_training_assignment(u.id)
    u.enemy.caste_flags.CAN_SPEAK = false
    u.enemy.caste_flags.PET = true
    u.enemy.caste_flags.TRAINABLE_WAR = not juvenile
    u.enemy.caste_flags.TRAINABLE_HUNTING = not juvenile
    if not juvenile then
        pcall(function()
            local cf = df.global.world.raws.creatures.all[u.race].caste[u.caste].flags
            cf.TRAINABLE_WAR = true
            cf.TRAINABLE_HUNTING = true
        end)
    end
    u.custom_profession = ''
    sync_slave_title(u)
    if juvenile then
        for i = 0, #u.status.labors - 1 do
            u.status.labors[i] = false
        end
    else
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    -- No SLAVE link while a baby or child: poll()'s grow-up branch adds it
    -- (header 7).
    if hf then
        leave_fort_government(hf)
        if not juvenile then add_slave_link(hf, our_civ) end
    end

    state.freed_ids[key] = nil
    clear_slave_runtime_mood(u.id)
    state.slaves[key] = {
        hf = hf and hf.id or -1,
        orig_civ = our_civ,
        orig_pop = -1,
        orig_prof = '',
        orig_prof_enum = df.profession.STANDARD,
        born_slave = true,
        was_juvenile = juvenile,
        gelded = is_gelded(u),
        trained_prof = u.profession,
        name = dfhack.df2utf(unit_name(u)),
    }
end

local function reapply_slaves()
    local our_civ = df.global.plotinfo.civ_id
    local changed = false
    for key in pairs(state.slaves) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            remove_training_assignment(tonumber(key))
            state.slaves[key] = nil
            changed = true
        elseif dfhack.units.isActive(u) and u.flags1.tame
            and u.civ_id == our_civ and is_trained_level(u.training_level) then
            apply_slave_runtime_flags(u)
            -- A slave saved while laid up gets her timer floor before DF ticks.
            hold_revert_timer_in_bed(u, state.slaves[key])
            local juvenile = is_juvenile_unit(u)
            -- Slaves enslaved before promotion existed (header 6). They now
            -- carry our civ, so the new figure joins it; take it out of the
            -- site government and mark it a slave, as finish_enslave() does
            -- (a baby or child gets its SLAVE link when grown, header 7).
            if u.hist_figure_id < 0 then
                local hf = promote_to_histfig(u)
                if hf then
                    leave_fort_government(hf)
                    if not juvenile then add_slave_link(hf, our_civ) end
                    state.slaves[key].hf = hf.id
                    changed = true
                end
            end
            -- Juvenile slaves made by older versions carry a SLAVE link from
            -- birth (header 7). Take it off, make sure the grow-up branch in
            -- poll() adds it back, and have DF redraw the unit once.
            if juvenile then
                local hf = df.historical_figure.find(u.hist_figure_id)
                if hf and remove_slave_link(hf, our_civ) then
                    state.slaves[key].was_juvenile = true
                    u.flags4.any_texture_must_be_refreshed = true
                    changed = true
                end
            end
        end
    end
    for key in pairs(state.breaking) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            remove_training_assignment(tonumber(key))
            state.breaking[key] = nil
            changed = true
        elseif dfhack.units.isActive(u) and not u.flags1.tame then
            u.enemy.caste_flags.PET = false
        end
    end
    -- Clean up any orphaned training_assignments left on free fort sapients.
    local tr = df.global.plotinfo.training.training_assignments
    for i = #tr - 1, 0, -1 do
        local u = df.unit.find(tr[i].animal_id)
        if u and not dfhack.units.isDead(u)
            and u.civ_id == our_civ and not u.flags1.tame
            and is_living_sapient(u)
            and not is_slave(u) and not is_breaking(u) then
            local ta = tr[i]
            tr:erase(i)
            pcall(function() ta:delete() end)
        end
    end
    -- Reapply PET = true on fort-caged/tamed PET_EXOTIC beasts (unsaved flag).
    if has_slave_master() then
        for _, u in ipairs(df.global.world.units.active) do
            if is_living_creature(u) and not caste_flag(u, 'CAN_LEARN')
                and caste_flag(u, 'PET_EXOTIC') and not u.enemy.caste_flags.PET
                and not u.flags2.locked_in_for_trading then
                if (u.flags1.caged and not u.flags1.tame and u.civ_id == -1)
                    or (u.flags1.tame and u.civ_id == our_civ) then
                    u.enemy.caste_flags.PET = true
                end
            end
        end
    end
    if changed then save() end
end

-- ---- ADOPTION: DF'S OWN, WITH THE GOBLIN'S PERSONALITY AS THE GATE ----
-- Header 8 has DF's routine and what changes for slaves. One table, not
-- separate locals: the main chunk is at Lua's 200-local limit (header NOTE).
local adoption = {}

-- DF's odds per tick per citizen (1789570 in 2^31 - 1, 0x140DDDDCF), turned
-- into odds per poll, since poll() runs every POLL_TICKS ticks.
adoption.ROLL = 1 - (1 - 1789570 / 2147483647) ^ POLL_TICKS

-- A value as DF reads it (0x140E30480): the unit's own value entry, else its
-- cultural identity's, else its civ's, else 0.
function adoption.value(soul, vtype)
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
function adoption.facet(soul, facet)
    local p = soul.personality
    local v = p.traits[facet]
    local tc = p.temporary_trait_changes
    if tc then
        v = v + tc.traits[facet]
        if v < 0 then v = 0 elseif v > 100 then v = 100 end
    end
    return v
end

-- DF's facet-above-threshold roll (0x140E29A90): false below t, otherwise
-- true with chance (facet - t + 1) / (101 - t).
function adoption.facet_above(soul, facet, t)
    local v = adoption.facet(soul, facet)
    if v < t then return false end
    local n = 101 - t
    local r = n > 1 and math.random(0, n - 1) or 0
    return v - t >= r
end

-- DF's gate on the adopting citizen (0x140DDD4D0), with "ours" read as a
-- citizen who is not a slave.
function adoption.can_adopt(c)
    if dfhack.units.isDead(c) or not dfhack.units.isCitizen(c) or is_slave(c) then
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
function adoption.owned_pets(c)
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
function adoption.pet_cap(c)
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

-- In place of DF's LikeCreature preference (header 8): values POWER above
-- 10, then DF's CRUELTY roll at 61.
function adoption.wants_slave(c)
    local soul = c.status.current_soul
    if adoption.value(soul, df.value_type.POWER) <= 10 then return false end
    return adoption.facet_above(soul, df.personality_facet_type.CRUELTY, 61)
end

-- DF's PET_OWNER link as 0x140E74DA0 writes it: on the pet's figure, aimed
-- at the owner's figure, strength 100, with its history event.
function adoption.add_pet_owner_link(pet_hf, owner_hf_id)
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
function adoption.adopt(u, c)
    u.flags3.available_for_adoption = false
    u.relationship_ids.PetOwner = c.id
    unassign_from_cages(u.id)
    for _, b in ipairs(df.global.world.buildings.other.CHAIN) do
        if b.assigned == u then b.assigned = nil end
    end
    local hf = promote_to_histfig(u)
    flush_rel_map(u)
    if hf and c.hist_figure_id >= 0 then
        adoption.add_pet_owner_link(hf, c.hist_figure_id)
    end
    local soul = c.status.current_soul
    local F = df.personality_facet_type
    local fond = adoption.value(soul, df.value_type.NATURE) > 10
        or adoption.facet(soul, F.LOVE_PROPENSITY) > 60
        or adoption.facet(soul, F.EMOTIONALLY_OBSESSIVE) > 60
    add_emotion(c, fond and 'AFFECTION' or 'HAPPINESS', 'AdoptedPet',
        nil, nil, 0, u.race)
    -- The slave's own reaction is this mod's; DF gives a pet none.
    local st, cap = scale_slave_stress(u, 1100, 20000)
    add_emotion(u, 'MISERY', 'Jailed', st, cap, 1)
end

-- One poll of DF's adoption. Candidates are filtered as DF filters pets
-- (living, unowned, flagged for adoption, profession STANDARD, CHILD or
-- BABY), minus slaves held in a cage or chain and babies kept caged until
-- grown. Each citizen then rolls DF's odds and, past DF's gate, its pet cap
-- and the personality gate, takes one candidate picked at random.
function adoption.run()
    local cands = {}
    for key, rec in pairs(state.slaves) do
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
    for _, c in ipairs(df.global.world.units.active) do
        if #cands == 0 then return end
        if math.random() < adoption.ROLL and adoption.can_adopt(c)
            and adoption.owned_pets(c) < adoption.pet_cap(c)
            and adoption.wants_slave(c) then
            adoption.adopt(table.remove(cands, math.random(1, #cands)), c)
        end
    end
end

-- ==========================================
-- WAR AND HUNTING SLAVE DUTY & EQUIPMENT (PickupEquipment)
-- ==========================================
-- Verified 2026-12-02: inserting item IDs into u.uniform.uniforms.CLOTHING
-- and u.uniform.uniform_pickup triggers DF's native PickupEquipment job
-- (labor = -1) for non-squad slaves. Clearing civilian labors on combat
-- slaves keeps them following their assigned handler (u.following) while
-- still running PickupEquipment, Eat, Drink, Sleep, and Rest natively.
local EQUIP_COOLDOWN        = 2400
local EQUIP_UNARMED_CD      = 600
local EQUIP_ITEM_RETRY_TTL  = 7200

local COMBAT_SLAVE_KEEP_JOBS = {}
for _, name in ipairs({
    'PickupEquipment', 'Eat', 'Drink', 'DrinkItem', 'DrinkBlood', 'Sleep',
    'Rest', 'RecoverWounded', 'CleanSelf', 'SeekInfant',
    'TrainAnimal', 'TrainWarAnimal', 'TrainHuntingAnimal',
}) do
    if df.job_type[name] ~= nil then
        COMBAT_SLAVE_KEEP_JOBS[df.job_type[name]] = true
    end
end

local EQUIP_SKIP_JOBS = {}
for _, name in ipairs({
    'PickupEquipment', 'Dig', 'CarveTrack', 'FellTree', 'Hunt',
    'Rest', 'RecoverWounded', 'Sleep', 'TrainWarAnimal', 'TrainHuntingAnimal',
}) do
    if df.job_type[name] ~= nil then
        EQUIP_SKIP_JOBS[df.job_type[name]] = true
    end
end

restore_deployed_labors_for = function(u, key)
    local saved = state.deployed_labors[key]
    if not saved then return false end
    if u and not dfhack.units.isDead(u) then
        local block_haul = HAUL_ANIMAL and (next(state.snatch_marks) ~= nil)
            and is_excluded_snatcher(u)
        for _, idx in ipairs(saved) do
            if idx ~= df.unit_labor.ANIMALTRAIN and idx < #u.status.labors then
                if block_haul and idx == HAUL_ANIMAL then
                    state.suppressed_haul[key] = true
                else
                    u.status.labors[idx] = true
                end
            end
        end
    end
    state.deployed_labors[key] = nil
    return true
end

local function restore_all_deployed_labors()
    if not state.deployed_labors then return false end
    local changed = false
    for key in pairs(state.deployed_labors) do
        local u = df.unit.find(tonumber(key))
        if restore_deployed_labors_for(u, key) then changed = true end
    end
    return changed
end

local function is_handler_deployed(fol)
    if not fol or dfhack.units.isDead(fol) or fol.flags1.caged then return false end
    if (fol.opponent and fol.opponent.unit_id or -1) >= 0 then return true end
    local fj = fol.job.current_job
    if fj and fj.job_type == df.job_type.Hunt then return true end
    local sq_id = fol.military and fol.military.squad_id or -1
    if sq_id >= 0 then
        local sq = df.squad.find(sq_id)
        if sq then
            local ok_o, has_o = pcall(function() return #sq.orders > 0 end)
            if ok_o and has_o then return true end
            local pos_idx = fol.military.squad_position
            if pos_idx >= 0 and pos_idx < #sq.positions then
                local ok_po, has_po = pcall(function() return #sq.positions[pos_idx].orders > 0 end)
                if ok_po and has_po then return true end
            end
        end
    end
    return false
end

local DEPLOY_HOLD_TICKS = 1200

local function is_train_job_type(jt)
    return jt == df.job_type.TrainAnimal
        or jt == df.job_type.TrainWarAnimal
        or jt == df.job_type.TrainHuntingAnimal
end

local function unit_leading_training(fol)
    if not fol or dfhack.units.isDead(fol) then return false end
    local fj = fol.job.current_job
    return fj ~= nil and is_train_job_type(fj.job_type)
end

local function cancel_basic_train_job_for(uid)
    local lk = df.global.world.jobs.list.next
    while lk do
        local j = lk.item
        lk = lk.next
        if j and j.job_type == df.job_type.TrainAnimal then
            for _, r in ipairs(j.general_refs) do
                if r:getType() ~= df.general_ref_type.UNIT_WORKER then
                    local ok, vid = pcall(function() return r.unit_id end)
                    if ok and vid == uid then
                        pcall(dfhack.job.removeJob, j)
                        return true
                    end
                end
            end
        end
    end
    return false
end

local function effective_combat_handler(u)
    local fol = u.following
    if fol and not dfhack.units.isDead(fol) and not unit_leading_training(fol) then
        return fol
    end
    local pid = u.relationship_ids and u.relationship_ids.PetOwner or -1
    if pid >= 0 then
        local owner = df.unit.find(pid)
        if owner and not dfhack.units.isDead(owner) and not owner.flags1.caged then
            return owner
        end
    end
    return nil
end

local function is_protected_building_job(j)
    if not j then return false end
    local jt = j.job_type
    return jt == df.job_type.ConstructBuilding
        or jt == df.job_type.DestroyBuilding
        or jt == df.job_type.PullLever
        or jt == df.job_type.CageLargeCreature
end

local function is_hauling_item(u)
    local r_haul = df.inv_item_role_type.Hauled
    for _, inv in ipairs(u.inventory) do
        if inv.mode == r_haul then return true end
    end
    return false
end

-- Safely detaches a slave from a non-essential job without destroying
-- construction sites or deleting queued workshop orders. Returns true when
-- the slave is clear to have civilian labors paused.
local function release_slave_job(u, j, keep_hunt)
    if not j then return true end
    if COMBAT_SLAVE_KEEP_JOBS[j.job_type] then return true end
    if keep_hunt and j.job_type == df.job_type.Hunt then return true end
    if is_protected_building_job(j) then return false end
    local ok_h, holder = pcall(dfhack.job.getHolder, j)
    if ok_h and holder ~= nil then
        if is_hauling_item(u) then return false end
        local ok_r, detached = pcall(dfhack.job.removeWorker, j, 0)
        return ok_r and detached == true
    end
    pcall(dfhack.job.removeJob, j)
    return true
end

local function enforce_combat_slave_duty(u)
    local key = tostring(u.id)
    if u.status.labors[df.unit_labor.ANIMALTRAIN] then
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    local is_combat = (u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER)
    local now = now_ticks()
    local handler, self_fighting, active_now, deployed = nil, false, false, false

    if is_combat and not state.snatch_marks[key] then
        handler = effective_combat_handler(u)
        self_fighting = (u.opponent and u.opponent.unit_id or -1) >= 0
        active_now = self_fighting or is_handler_deployed(handler)
        if active_now then
            deploy_hold_until[u.id] = now + DEPLOY_HOLD_TICKS
        end
        deployed = active_now or (now < (deploy_hold_until[u.id] or 0))
    else
        deploy_hold_until[u.id] = nil
    end

    -- If a basic TrainAnimal pass hijacked u.following while the handler
    -- deployed, drop that maintenance pass and reattach to the handler.
    if deployed and handler and u.following ~= handler and unit_leading_training(u.following) then
        local fj = u.following.job.current_job
        if fj and fj.job_type == df.job_type.TrainAnimal then
            cancel_basic_train_job_for(u.id)
            u.following = handler
        end
    end

    local being_trained = unit_leading_training(u.following)
    local hunt_labor = df.unit_labor.HUNT
    local changed = false

    if deployed or being_trained then
        local fol_hunt = handler and handler.job.current_job
            and handler.job.current_job.job_type == df.job_type.Hunt
        local keep_hunt = deployed and fol_hunt and (u.status.labors[hunt_labor] and true or false)
        if release_slave_job(u, u.job.current_job, keep_hunt) then
            if not state.deployed_labors[key] then
                local saved = {}
                for i = 0, #u.status.labors - 1 do
                    if i ~= hunt_labor and u.status.labors[i] then
                        saved[#saved + 1] = i
                        u.status.labors[i] = false
                    end
                end
                state.deployed_labors[key] = saved
                changed = true
            else
                for i = 0, #u.status.labors - 1 do
                    if i ~= hunt_labor and u.status.labors[i] then
                        u.status.labors[i] = false
                    end
                end
            end
        end
        if deployed and active_now and now >= (combat_duty_cd[u.id] or 0) then
            local fol_opp = handler and (handler.opponent and handler.opponent.unit_id or -1) >= 0
            local fol_hunt = handler and handler.job.current_job
                and handler.job.current_job.job_type == df.job_type.Hunt
            if self_fighting or fol_opp then
                local st, cap = scale_slave_stress(u, 1500, 24000)
                add_emotion(u, 'FEAR', 'Attacked', st, cap, 1)
                combat_duty_cd[u.id] = now + 3600
            elseif fol_hunt then
                local st, cap = scale_slave_stress(u, 1100, 22000)
                add_emotion(u, 'RESENTMENT', 'Trauma', st, cap, 0)
                combat_duty_cd[u.id] = now + 3600
            end
        end
    else
        deploy_hold_until[u.id] = nil
        if restore_deployed_labors_for(u, key) then changed = true end
    end
    return changed
end

local function has_combat_train_flag(flags)
    local hit = false
    pcall(function()
        for k, v in pairs(flags) do
            if v == true then
                local ks = tostring(k)
                if ks == 'train_war' or ks:find('hunt', 1, true) then
                    hit = true
                    return
                end
            end
        end
    end)
    return hit
end

local function sync_combat_train_jobs()
    local want = {}
    local tr = df.global.plotinfo.training.training_assignments
    for _, a in ipairs(tr) do
        if state.slaves[tostring(a.animal_id)] and has_combat_train_flag(a.flags) then
            want[a.animal_id] = true
        end
    end
    local newly_flagged = nil
    for uid in pairs(want) do
        if not combat_train_want[uid] then
            newly_flagged = newly_flagged or {}
            newly_flagged[uid] = true
        end
    end
    combat_train_want = want
    if not newly_flagged then return end
    local lk = df.global.world.jobs.list.next
    while lk do
        local j = lk.item
        lk = lk.next
        if j and j.job_type == df.job_type.TrainAnimal then
            local target_uid = nil
            for _, r in ipairs(j.general_refs) do
                if r:getType() ~= df.general_ref_type.UNIT_WORKER then
                    local ok, vid = pcall(function() return r.unit_id end)
                    if ok and vid and newly_flagged[vid] then
                        target_uid = vid
                        break
                    end
                end
            end
            if target_uid then
                pcall(dfhack.job.removeJob, j)
            end
        end
    end
end

local CLOTHING_ARMOR_WORDS = { 'TUNIC', 'CLOAK', 'ROBE', 'DRESS', 'SHIRT', 'VEST', 'COAT', 'CAPE', 'TOGA' }

local function is_training_weapon(it)
    local st = it.subtype
    if st then
        local ok_id, id = pcall(function() return st.id end)
        if ok_id and id and id:upper():find('TRAINING', 1, true) then return true end
        local ok_fl, tr = pcall(function() return st.flags.TRAINING end)
        if ok_fl and tr then return true end
    end
    local ok_d, desc = pcall(dfhack.items.getDescription, it, 0)
    return ok_d and desc ~= nil and desc:lower():find('training', 1, true) ~= nil
end

local function is_combat_armor_item(it)
    local st = it.subtype
    if not st then return false end
    local ok_lvl, lvl = pcall(function() return st.armorlevel end)
    if ok_lvl and type(lvl) == 'number' then
        return lvl > 0
    end
    local ok_id, id = pcall(function() return st.id end)
    if not (ok_id and id) then return false end
    local up = id:upper()
    for _, w in ipairs(CLOTHING_ARMOR_WORDS) do
        if up:find(w, 1, true) then return false end
    end
    return up:find('ARMOR', 1, true) ~= nil or up:find('LEATHER', 1, true) ~= nil
end

local function is_leather_material(it)
    local ok, mi = pcall(dfhack.matinfo.decode, it)
    if not (ok and mi and mi.material) then return false end
    local ok_f, v = pcall(function() return mi.material.flags.LEATHER end)
    return ok_f and v == true
end

local function is_metal_material(it)
    local ok, mi = pcall(dfhack.matinfo.decode, it)
    if not (ok and mi and mi.material) then return false end
    local ok_f, v = pcall(function() return mi.material.flags.IS_METAL end)
    return ok_f and v == true
end

local function collect_claimed_uniform_items()
    local claimed = {}
    local our_civ = df.global.plotinfo.civ_id
    for _, c in ipairs(df.global.world.units.active) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and c.uniform then
            pcall(function()
                for _, id in ipairs(c.uniform.uniform_pickup) do claimed[id] = true end
                for _, vec in pairs(c.uniform.uniforms) do
                    for _, id in ipairs(vec) do claimed[id] = true end
                end
            end)
        end
    end
    return claimed
end

local function item_free_for_slave(it, upos, claimed, tried, now)
    if claimed[it.id] or (tried and (tried[it.id] or 0) > now) then return nil end
    local f = it.flags
    if f.in_inventory or f.forbid or f.in_job or f.trader or f.hostile
        or f.in_building or f.hidden or f.on_fire or f.removed
        or f.garbage_collect or f.construction then
        return nil
    end
    local ok_a, art = pcall(function() return f.artifact end)
    if ok_a and art then return nil end
    local ok_d, dmp = pcall(function() return f.dump end)
    if ok_d and dmp then return nil end
    local ok_o, owner = pcall(dfhack.items.getOwner, it)
    if ok_o and owner ~= nil then return nil end
    local ix, iy, iz = dfhack.items.getPosition(it)
    if not ix then return nil end
    if not dfhack.maps.canWalkBetween(upos, xyz2pos(ix, iy, iz)) then return nil end
    local dist = (ix - upos.x)^2 + (iy - upos.y)^2 + ((iz - upos.z) * 3)^2
    local ok_q, q = pcall(function() return it:getQuality() end)
    local qual = (ok_q and type(q) == 'number') and q or 0
    -- Prefer lower-quality mundane gear first so slaves leave masterworks for goblins.
    return qual * 1000000 + dist
end

local function is_ranged_weapon_item(it)
    local st = it and it.subtype
    if not st then return false end
    local none_sk = df.job_skill.NONE
    local ok_r, sr = pcall(function() return st.skill_ranged end)
    if ok_r and type(sr) == 'number' and sr >= 0 and sr ~= none_sk then
        return true
    end
    local ok_id, id = pcall(function() return st.id end)
    local up = (ok_id and id) and id:upper() or ''
    return up:find('BOW', 1, true) ~= nil
        or up:find('BLOWGUN', 1, true) ~= nil
        or up:find('SLING', 1, true) ~= nil
end

local function find_slave_weapon(u, upos, claimed, tried, now)
    local u_size = u.body.size_info.size_cur
    if u_size <= 0 then u_size = 6000 end
    local mining_sk = df.job_skill.MINING
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.WEAPON) do
        local score = item_free_for_slave(it, upos, claimed, tried, now)
        if score and not is_training_weapon(it) and not is_ranged_weapon_item(it) then
            local st = it.subtype
            if st then
                local ok_id, id = pcall(function() return st.id end)
                local up = (ok_id and id) and id:upper() or ''
                local ok_m, sm = pcall(function() return st.skill_melee end)
                local ok_sz, minsz = pcall(function() return st.minimum_size end)
                local is_pick = (ok_m and sm == mining_sk) or up:find('PICK', 1, true) ~= nil
                local fits = (not ok_sz) or (type(minsz) ~= 'number') or (u_size >= minsz)
                if not is_pick and fits then
                    if not best_score or score < best_score then
                        best, best_score = it, score
                    end
                end
            end
        end
    end
    return best
end

local function find_slave_shield(upos, claimed, tried, now)
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.SHIELD) do
        local score = item_free_for_slave(it, upos, claimed, tried, now)
        if score and (not best_score or score < best_score) then
            best, best_score = it, score
        end
    end
    return best
end

-- Matches DF's species armor sizing (strict 6:7 adultsize ratio: 60k Goblin/Elf/Dwarf
-- armors fit each other, while 70k Human requires Human-sized armor).
local function armor_fits_unit(it, u)
    if not it or not u then return false end
    local ok_mr, mr = pcall(function() return it:getMakerRace() end)
    if not ok_mr or mr == nil or mr < 0 then return true end
    if mr == u.race then return true end
    local crs = df.global.world.raws.creatures.all
    local cr_i, cr_u = crs[mr], crs[u.race]
    if not cr_i or not cr_u then return false end
    local si, su = cr_i.adultsize or 0, cr_u.adultsize or 0
    if si <= 0 or su <= 0 then return false end
    local lo, hi = math.min(si, su), math.max(si, su)
    return (lo * 7) > (hi * 6)
end

local function find_slave_leather_armor(u, upos, claimed, tried, now)
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.ARMOR) do
        local score = item_free_for_slave(it, upos, claimed, tried, now)
        if score and is_leather_material(it) and is_combat_armor_item(it)
            and armor_fits_unit(it, u) then
            if not best_score or score < best_score then
                best, best_score = it, score
            end
        end
    end
    return best
end

local function queue_slave_pickup(u, item_id)
    local unif = u.uniform
    if not unif then return end
    local clothing = unif.uniforms.CLOTHING
    local has_c = false
    for _, id in ipairs(clothing) do
        if id == item_id then has_c = true; break end
    end
    if not has_c then clothing:insert('#', item_id) end
    local pickup = unif.uniform_pickup
    local has_p = false
    for _, id in ipairs(pickup) do
        if id == item_id then has_p = true; break end
    end
    if not has_p then pickup:insert('#', item_id) end
end

local function root_holder_unit(it)
    local cur = it
    for _ = 1, 8 do
        if not cur then return nil end
        local h = dfhack.items.getHolderUnit(cur)
        if h then return h end
        cur = dfhack.items.getContainer(cur)
    end
    return nil
end

-- Removes wedged pickup entries (e.g. forbidden caravan clothes, destroyed,
-- unreachable, or already taken by another unit) from uniform_pickup and CLOTHING.
local function prune_stale_pickups(u, upos)
    local unif = u.uniform
    if not unif or #unif.uniform_pickup == 0 then return false end
    local in_inv = {}
    for _, inv in ipairs(u.inventory) do in_inv[inv.item.id] = true end
    local pick = unif.uniform_pickup
    local drop_from_cloth = {}
    local pruned = false
    for i = #pick - 1, 0, -1 do
        local id = pick[i]
        local it = df.item.find(id)
        local stale = false
        if not it or in_inv[id] then
            stale = true
        else
            local f = it.flags
            local ok_d, dmp = pcall(function() return f.dump end)
            local it_t = it:getType()
            local worn_armor = (it_t == df.item_type.ARMOR or it_t == df.item_type.HELM
                or it_t == df.item_type.PANTS or it_t == df.item_type.GLOVES
                or it_t == df.item_type.SHOES)
            if f.forbid or (ok_d and dmp) or f.removed or f.garbage_collect
                or f.hidden or f.on_fire or f.trader or f.hostile
                or (worn_armor and not armor_fits_unit(it, u)) then
                stale = true
            else
                local h = root_holder_unit(it)
                if h and h.id ~= u.id then
                    stale = true
                elseif upos then
                    local ix, iy, iz = dfhack.items.getPosition(it)
                    if not ix or not dfhack.maps.canWalkBetween(upos, xyz2pos(ix, iy, iz)) then
                        stale = true
                    end
                end
            end
        end
        if stale then
            pick:erase(i)
            if not in_inv[id] then drop_from_cloth[id] = true end
            pruned = true
        end
    end
    if next(drop_from_cloth) then
        local cloth = unif.uniforms.CLOTHING
        for i = #cloth - 1, 0, -1 do
            if drop_from_cloth[cloth[i]] then cloth:erase(i) end
        end
    end
    return pruned
end

local UNIFORM_SLOTS = {
    { cat = 'weapon', key = 'WEAPON', item_type = df.item_type.WEAPON },
    { cat = 'shield', key = 'SHIELD', item_type = df.item_type.SHIELD },
    { cat = 'body',   key = 'ARMOR',  item_type = df.item_type.ARMOR  },
    { cat = 'head',   key = 'HELM',   item_type = df.item_type.HELM   },
    { cat = 'pants',  key = 'PANTS',  item_type = df.item_type.PANTS  },
    { cat = 'gloves', key = 'GLOVES', item_type = df.item_type.GLOVES },
    { cat = 'shoes',  key = 'SHOES',  item_type = df.item_type.SHOES  },
}

local WORN_ARMOR_TYPES = {
    [df.item_type.ARMOR]  = true,
    [df.item_type.HELM]   = true,
    [df.item_type.PANTS]  = true,
    [df.item_type.GLOVES] = true,
    [df.item_type.SHOES]  = true,
}

local function item_armor_level(it)
    local st = it and it.subtype
    if not st then return 0 end
    local ok, lvl = pcall(function() return st.armorlevel end)
    return (ok and type(lvl) == 'number') and lvl or 0
end

local function get_fort_uniforms()
    local grp = df.historical_entity.find(df.global.plotinfo.group_id)
    if not grp then return nil end
    local ok, list = pcall(function() return grp.uniforms end)
    return (ok and list) or nil
end

local function find_df_uniform(uid_val)
    if uid_val == nil or uid_val < 0 then return nil end
    local list = get_fort_uniforms()
    if not list then return nil end
    for _, un in ipairs(list) do
        if un.id == uid_val then return un end
    end
    return nil
end

function list_uniform_options()
    local out = {}
    local list = get_fort_uniforms()
    if list then
        for _, un in ipairs(list) do
            local nm = dfhack.df2utf(un.name or '')
            if nm == '' then nm = ('Uniform #%d'):format(un.id) end
            out[#out + 1] = { id = un.id, name = nm }
        end
    end
    return out
end

function get_role_uniform(role)
    if role == 'war' or role == df.profession.TRAINED_WAR then
        return state.war_uniform_id ~= nil and state.war_uniform_id or -1
    elseif role == 'hunter' or role == df.profession.TRAINED_HUNTER then
        return state.hunter_uniform_id ~= nil and state.hunter_uniform_id or -1
    end
    return -1
end

function set_role_uniform(role, unif_id)
    local val = tonumber(unif_id)
    if val == nil then val = -1 end
    if role == 'war' or role == df.profession.TRAINED_WAR then
        state.war_uniform_id = val
    elseif role == 'hunter' or role == df.profession.TRAINED_HUNTER then
        state.hunter_uniform_id = val
    else
        return false
    end
    for k in pairs(state.slaves) do
        local uid = tonumber(k)
        if uid then equip_cd[uid] = 0 end
    end
    save()
    return true
end

function get_slave_uniform_override(u)
    if not u then return nil end
    return state.slave_uniforms[tostring(u.id)]
end

function set_slave_uniform_override(u, unif_id)
    if not u then return false end
    local key = tostring(u.id)
    if unif_id == nil then
        state.slave_uniforms[key] = nil
    else
        local val = tonumber(unif_id)
        state.slave_uniforms[key] = (val ~= nil) and val or -1
    end
    equip_cd[u.id] = 0
    save()
    return true
end

function effective_slave_uniform(u)
    if not u then return -1 end
    local ov = state.slave_uniforms[tostring(u.id)]
    if ov ~= nil then return ov end
    if u.profession == df.profession.TRAINED_WAR then
        return state.war_uniform_id ~= nil and state.war_uniform_id or -1
    elseif u.profession == df.profession.TRAINED_HUNTER then
        return state.hunter_uniform_id ~= nil and state.hunter_uniform_id or -1
    end
    return -1
end

local function material_matches_category(mi, mc)
    if mc == nil or mc < 0 then return true end
    if not (mi and mi.material) then return false end
    local f = mi.material.flags
    local name = df.entity_material_category[mc]
    if not name then return true end
    if name == 'Leather' then
        return f.LEATHER == true
    elseif name == 'Armor' or name == 'WeaponMelee' or name == 'Pick' or name == 'AmmoMetal' then
        return f.IS_METAL == true
    elseif name == 'WeaponRanged' then
        return f.IS_METAL == true or f.WOOD == true or f.BONE == true
    elseif name == 'Wood' then
        return f.WOOD == true
    elseif name == 'Bone' then
        return f.BONE == true
    elseif name == 'Shell' then
        return f.SHELL == true
    elseif name == 'Ivory' then
        return f.TOOTH == true
    elseif name == 'Horn' then
        return f.HORN == true
    elseif name == 'PlantFiber' then
        return f.THREAD_PLANT == true
    elseif name == 'Silk' then
        return f.SILK == true
    elseif name == 'Wool' then
        return f.YARN == true
    elseif name == 'Cloth' or name == 'Clothing' then
        return f.THREAD_PLANT == true or f.SILK == true or f.YARN == true or f.LEATHER == true
    end
    return true
end

local function read_uniform_entries(un, slot)
    local out = {}
    pcall(function()
        local iv = un.uniform_item_info[slot.cat]
        local tv = un.uniform_item_types[slot.cat]
        local sv = un.uniform_item_subtypes[slot.cat]
        if not iv then return end
        for j = 0, #iv - 1 do
            local info = iv[j]
            local ic_melee, ic_ranged = false, false
            pcall(function()
                if info.indiv_choice then
                    ic_melee = info.indiv_choice.melee == true
                    ic_ranged = info.indiv_choice.ranged == true
                end
            end)
            out[#out + 1] = {
                item_type = (tv and j < #tv and tv[j] >= 0) and tv[j] or slot.item_type,
                item_subtype = (sv and j < #sv) and sv[j] or -1,
                mattype = info.mattype or -1,
                matindex = info.matindex or -1,
                material_class = info.material_class or -1,
                ic_melee = ic_melee,
                ic_ranged = ic_ranged,
            }
        end
    end)
    return out
end

local function item_matches_uniform_entry(it, entry, require_mat)
    if not it or not entry then return false end
    local it_t = it:getType()
    if entry.item_type ~= nil and entry.item_type >= 0 and it_t ~= entry.item_type then
        return false
    end
    local want_sub = entry.item_subtype
    if want_sub ~= nil and want_sub >= 0 then
        if it:getSubtype() ~= want_sub then return false end
    elseif WORN_ARMOR_TYPES[it_t] then
        -- Generic armor/helm/pants/gloves/shoes entries require real armor, not clothes.
        if item_armor_level(it) <= 0 then return false end
    end
    if it_t == df.item_type.WEAPON then
        if is_training_weapon(it) then return false end
        local ranged = is_ranged_weapon_item(it)
        if entry.ic_melee and ranged then return false end
        if entry.ic_ranged and not ranged then return false end
    end
    if not require_mat then return true end
    local ok_mi, mi = pcall(dfhack.matinfo.decode, it)
    if entry.mattype ~= nil and entry.mattype >= 0 then
        if not (ok_mi and mi and mi.type == entry.mattype) then return false end
        if entry.matindex ~= nil and entry.matindex >= 0 and mi.index ~= entry.matindex then
            return false
        end
        return true
    end
    if entry.material_class ~= nil and entry.material_class >= 0 then
        return ok_mi and material_matches_category(mi, entry.material_class)
    end
    return true
end

local function drop_unwanted_combat_gear(u, keep_pred, keep_ranged)
    if not u or not u.uniform then return end
    local drop_ids = {}
    local in_inv = {}
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        in_inv[it.id] = true
        local t = it:getType()
        local is_combat_item = false
        if t == df.item_type.WEAPON then
            is_combat_item = not (keep_ranged and is_ranged_weapon_item(it))
        elseif t == df.item_type.SHIELD then
            is_combat_item = true
        elseif WORN_ARMOR_TYPES[t] then
            is_combat_item = item_armor_level(it) > 0
        end
        if is_combat_item and (not keep_pred or not keep_pred(it)) then
            drop_ids[it.id] = true
        end
    end
    if not next(drop_ids) then return end
    local cloth = u.uniform.uniforms.CLOTHING
    for i = #cloth - 1, 0, -1 do
        if drop_ids[cloth[i]] then cloth:erase(i) end
    end
    local pick = u.uniform.uniform_pickup
    for i = #pick - 1, 0, -1 do
        if drop_ids[pick[i]] then pick:erase(i) end
    end
    local in_drop = {}
    for _, id in ipairs(u.uniform.uniform_drop) do in_drop[id] = true end
    for id in pairs(drop_ids) do
        if in_inv[id] and not in_drop[id] then
            u.uniform.uniform_drop:insert('#', id)
            in_drop[id] = true
        end
    end
end

local function get_handedness(it)
    local ok, h = pcall(function() return it.handedness end)
    return (ok and type(h) == 'number') and h or 0
end

local function find_uniform_entry_item(u, upos, slot, entry, exact_mat, claimed, tried, now, want_hand)
    local list_other = df.global.world.items.other[slot.key]
    if not list_other then return nil end
    local u_size = u.body.size_info.size_cur
    if u_size <= 0 then u_size = 6000 end
    local mining_sk = df.job_skill.MINING
    local is_worn = WORN_ARMOR_TYPES[slot.item_type]

    local best, best_score
    for _, it in ipairs(list_other) do
        local score = item_free_for_slave(it, upos, claimed, tried, now)
        if score then
            local ok = true
            if slot.item_type == df.item_type.WEAPON then
                local ranged = is_ranged_weapon_item(it)
                if is_training_weapon(it) then
                    ok = false
                elseif ranged then
                    if not entry.ic_ranged and (entry.item_subtype == nil or entry.item_subtype < 0) then
                        ok = false
                    end
                else
                    local st = it.subtype
                    local ok_m, sm = pcall(function() return st and st.skill_melee end)
                    local ok_id, id = pcall(function() return st and st.id end)
                    local up = (ok_id and id) and id:upper() or ''
                    local is_pick = (ok_m and sm == mining_sk) or up:find('PICK', 1, true) ~= nil
                    local ok_sz, minsz = pcall(function() return st and st.minimum_size end)
                    local fits = (not ok_sz) or (type(minsz) ~= 'number') or (u_size >= minsz)
                    if is_pick or not fits then ok = false end
                end
            elseif is_worn then
                if not armor_fits_unit(it, u) then ok = false end
                if ok and want_hand and want_hand > 0 then
                    local h = get_handedness(it)
                    if h > 0 and h ~= want_hand then ok = false end
                end
            end
            if ok then
                local exact_hit = item_matches_uniform_entry(it, entry, true)
                local loose_hit = (not exact_hit) and (not exact_mat)
                    and item_matches_uniform_entry(it, entry, false)
                if exact_hit or loose_hit then
                    local adj = score + (exact_hit and 0 or 100000000)
                    if not best_score or adj < best_score then
                        best, best_score = it, adj
                    end
                end
            end
        end
    end
    return best
end

local function equip_from_df_uniform(u, un, now, claimed_cache)
    local is_ranged = u.status.labors[df.unit_labor.HUNT] and true or false
    local exact_mat = true
    pcall(function() exact_mat = un.flags.exact_matches == true end)

    local entries_by_slot = {}
    local total_wanted = 0
    for _, slot in ipairs(UNIFORM_SLOTS) do
        local arr = read_uniform_entries(un, slot)
        entries_by_slot[slot.key] = arr
        total_wanted = total_wanted + #arr
    end

    -- Drop combat gear that doesn't match the selected uniform (never touching
    -- civilian clothes or HUNT-managed bows/quivers/ammo).
    drop_unwanted_combat_gear(u, function(it)
        local t = it:getType()
        if is_ranged and t == df.item_type.SHIELD then return false end
        for _, slot in ipairs(UNIFORM_SLOTS) do
            if t == slot.item_type then
                for _, entry in ipairs(entries_by_slot[slot.key]) do
                    if item_matches_uniform_entry(it, entry, exact_mat) then return true end
                end
                return false
            end
        end
        return true
    end, is_ranged)

    local owned_items = {}
    local tried = equip_attempted[u.id]
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if tried and tried[it.id] then tried[it.id] = nil end
        owned_items[#owned_items + 1] = it
    end
    if u.uniform then
        for _, id in ipairs(u.uniform.uniform_pickup) do
            local it = df.item.find(id)
            if it then owned_items[#owned_items + 1] = it end
        end
    end

    local used_owned = {}
    local satisfied = 0
    local missing = {}
    for _, slot in ipairs(UNIFORM_SLOTS) do
        local arr = entries_by_slot[slot.key]
        for _, entry in ipairs(arr) do
            if is_ranged and (slot.item_type == df.item_type.WEAPON or slot.item_type == df.item_type.SHIELD) then
                satisfied = satisfied + 1
            elseif slot.item_type == df.item_type.GLOVES then
                for _, hand in ipairs({ 1, 2 }) do
                    local found = false
                    for _, it in ipairs(owned_items) do
                        if not used_owned[it.id] and item_matches_uniform_entry(it, entry, exact_mat) then
                            local h = get_handedness(it)
                            if h == 0 or h == hand then
                                used_owned[it.id] = true
                                found = true
                                break
                            end
                        end
                    end
                    if found then
                        satisfied = satisfied + 1
                    else
                        missing[#missing + 1] = { slot = slot, entry = entry, hand = hand }
                    end
                end
            elseif slot.item_type == df.item_type.SHOES then
                for _ = 1, 2 do
                    local found = false
                    for _, it in ipairs(owned_items) do
                        if not used_owned[it.id] and item_matches_uniform_entry(it, entry, exact_mat) then
                            used_owned[it.id] = true
                            found = true
                            break
                        end
                    end
                    if found then
                        satisfied = satisfied + 1
                    else
                        missing[#missing + 1] = { slot = slot, entry = entry }
                    end
                end
            else
                local found = false
                for _, it in ipairs(owned_items) do
                    if not used_owned[it.id] and item_matches_uniform_entry(it, entry, exact_mat) then
                        used_owned[it.id] = true
                        found = true
                        break
                    end
                end
                if found then
                    satisfied = satisfied + 1
                else
                    missing[#missing + 1] = { slot = slot, entry = entry }
                end
            end
        end
    end

    equip_cd[u.id] = now + ((satisfied > 0 or total_wanted == 0) and EQUIP_COOLDOWN or EQUIP_UNARMED_CD)
    if #missing == 0 then return claimed_cache end

    local ux, uy, uz = dfhack.units.getPosition(u)
    if not ux then return claimed_cache end
    local upos = xyz2pos(ux, uy, uz)
    claimed_cache = claimed_cache or collect_claimed_uniform_items()
    if not tried then tried = {}; equip_attempted[u.id] = tried end

    for _, m in ipairs(missing) do
        local it = find_uniform_entry_item(u, upos, m.slot, m.entry, exact_mat, claimed_cache, tried, now, m.hand)
        if it then
            queue_slave_pickup(u, it.id)
            claimed_cache[it.id] = true
            tried[it.id] = now + EQUIP_ITEM_RETRY_TTL
        end
    end
    return claimed_cache
end

local function equip_combat_slave(u, now, claimed_cache)
    if u.profession ~= df.profession.TRAINED_WAR
        and u.profession ~= df.profession.TRAINED_HUNTER then
        return claimed_cache
    end
    if u.flags1.caged or u.flags1.chained or is_unconscious(u) then return claimed_cache end

    local ux, uy, uz = dfhack.units.getPosition(u)
    local upos = ux and xyz2pos(ux, uy, uz) or nil
    if prune_stale_pickups(u, upos) then
        equip_cd[u.id] = 0
    end

    if now < (equip_cd[u.id] or 0) then return claimed_cache end
    if u.health and u.health.flags and u.health.flags.should_not_move then
        return claimed_cache
    end
    local j = u.job.current_job
    if j and EQUIP_SKIP_JOBS[j.job_type] then return claimed_cache end

    local chosen = effective_slave_uniform(u)
    if chosen == -2 then
        local is_ranged = u.status.labors[df.unit_labor.HUNT] and true or false
        drop_unwanted_combat_gear(u, nil, is_ranged)
        equip_cd[u.id] = now + EQUIP_COOLDOWN
        return claimed_cache
    elseif chosen >= 0 then
        local un = find_df_uniform(chosen)
        if un then
            return equip_from_df_uniform(u, un, now, claimed_cache)
        end
    end

    local tried = equip_attempted[u.id]
    local has_wep, has_shd, has_arm = false, false, false
    local is_ranged = u.status.labors[df.unit_labor.HUNT] and true or false
    local function note_gear_item(it)
        local t = it:getType()
        if t == df.item_type.WEAPON and not is_training_weapon(it) then
            has_wep = true
            if is_ranged_weapon_item(it) then is_ranged = true end
        elseif t == df.item_type.SHIELD then
            has_shd = true
        elseif t == df.item_type.ARMOR and is_combat_armor_item(it)
            and (is_leather_material(it) or is_metal_material(it)) then
            has_arm = true
        end
    end
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        if tried and tried[it.id] then tried[it.id] = nil end
        note_gear_item(it)
    end
    if u.uniform then
        for _, id in ipairs(u.uniform.uniform_pickup) do
            local it = df.item.find(id)
            if it then note_gear_item(it) end
        end
    end
    -- Don't hand shields or melee weapons to hunters / ranged-weapon carriers,
    -- and drop any leftover shield previously added to CLOTHING.
    if is_ranged then
        if has_shd and u.uniform then
            local drop_ids = {}
            local cloth = u.uniform.uniforms.CLOTHING
            for i = #cloth - 1, 0, -1 do
                local it = df.item.find(cloth[i])
                if it and it:getType() == df.item_type.SHIELD then
                    drop_ids[it.id] = true
                    cloth:erase(i)
                end
            end
            local pick = u.uniform.uniform_pickup
            for i = #pick - 1, 0, -1 do
                local it = df.item.find(pick[i])
                if it and it:getType() == df.item_type.SHIELD then
                    drop_ids[it.id] = true
                    pick:erase(i)
                end
            end
            if next(drop_ids) then
                local in_drop = {}
                for _, id in ipairs(u.uniform.uniform_drop) do in_drop[id] = true end
                for _, inv in ipairs(u.inventory) do
                    if drop_ids[inv.item.id] and not in_drop[inv.item.id] then
                        u.uniform.uniform_drop:insert('#', inv.item.id)
                        in_drop[inv.item.id] = true
                    end
                end
            end
        end
        has_wep = true
        has_shd = true
    end

    equip_cd[u.id] = now + (has_wep and EQUIP_COOLDOWN or EQUIP_UNARMED_CD)
    if has_wep and has_shd and has_arm then return claimed_cache end
    if not upos then return claimed_cache end
    claimed_cache = claimed_cache or collect_claimed_uniform_items()
    if not tried then tried = {}; equip_attempted[u.id] = tried end

    local picks = {}
    if not has_wep then
        local w = find_slave_weapon(u, upos, claimed_cache, tried, now)
        if w then picks[#picks + 1] = w end
    end
    if not has_shd then
        local s = find_slave_shield(upos, claimed_cache, tried, now)
        if s then picks[#picks + 1] = s end
    end
    if not has_arm then
        local a = find_slave_leather_armor(u, upos, claimed_cache, tried, now)
        if a then picks[#picks + 1] = a end
    end
    for _, it in ipairs(picks) do
        queue_slave_pickup(u, it.id)
        claimed_cache[it.id] = true
        tried[it.id] = now + EQUIP_ITEM_RETRY_TTL
    end
    return claimed_cache
end

local function poll()
    if not goblin_fort or not dfhack.isMapLoaded() then return end

    local changed = false
    local reserved = {}

    local our_civ = df.global.plotinfo.civ_id

    local now = now_ticks()
    local claimed_gear = nil

    -- 1. Prune dead slaves, catch wild reversions, sync titles, feelings, and combat gear.
    for key, rec in pairs(state.slaves) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) then
            remove_training_assignment(uid)
            clear_slave_runtime_mood(uid)
            state.deployed_labors[key] = nil
            state.slaves[key] = nil
            changed = true
        elseif dfhack.units.isActive(u) then
            if not u.flags1.tame or u.civ_id ~= our_civ
                or not is_trained_level(u.training_level) then
                on_slave_reverted(u, rec, key)
                changed = true
            else
                if rec.caged_baby and u.profession ~= df.profession.BABY then
                    if u.flags1.caged then release_from_cage(u) end
                    if u.flags1.chained then release_from_chain(u) end
                    unassign_from_cages(u.id)
                    rec.caged_baby = false
                    announce(unit_name(u) .. ' has grown and been released from the cage.', COLOR_YELLOW)
                    changed = true
                end
                if rec.was_juvenile and u.profession ~= df.profession.BABY
                    and u.profession ~= df.profession.CHILD then
                    rec.was_juvenile = false
                    u.profession = df.profession.STANDARD
                    u.profession2 = df.profession.STANDARD
                    -- Grown: the figure gets its SLAVE link now (header 7).
                    local grown_hf = df.historical_figure.find(u.hist_figure_id)
                    if grown_hf then add_slave_link(grown_hf, our_civ) end
                    apply_slave_runtime_flags(u)
                    if not has_labors(u) then
                        dfhack.units.setAutomaticProfessions(u)
                    end
                    u.status.labors[df.unit_labor.ANIMALTRAIN] = false
                    changed = true
                end
                if growth.redraw(u, rec) then changed = true end
                sync_slave_title(u)
                hold_revert_timer_in_bed(u, rec)
                if update_slave_feelings(u, rec) then changed = true end
                if enforce_combat_slave_duty(u) then changed = true end
                claimed_gear = equip_combat_slave(u, now, claimed_gear)
            end
        end
    end

    -- 1a. DF's own adoption with slaves as the candidates (header 8).
    adoption.run()

    -- 1b. Register fort-born Domesticated offspring of slave mothers, mark caged outsiders,
    -- and unlock caged/tamed PET_EXOTIC beasts so DF lists them in Creatures -> Other/Pets.
    local sm_ready = has_slave_master()
    for _, u in ipairs(df.global.world.units.active) do
        if is_living_sapient(u) and not is_slave(u) then
            local key_u = tostring(u.id)
            local juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)
            if u.civ_id == our_civ and not u.flags1.caged
                and not is_breaking(u) and not state.freed_ids[key_u]
                and (juvenile or u.flags1.tame)
                and u.relationship_ids and u.relationship_ids.Mother >= 0
                and state.slaves[tostring(u.relationship_ids.Mother)] ~= nil then
                register_born_slave(u)
                changed = true
            elseif u.flags1.caged and not u.flags1.tame and u.civ_id ~= our_civ
                and not u.flags1.marauder then
                local brec = state.breaking[key_u]
                if not (brec and brec.orig_civ == our_civ) then
                    u.flags1.marauder = true
                    flush_rel_map(u)
                end
            end
        elseif sm_ready and is_living_creature(u) and not caste_flag(u, 'CAN_LEARN')
            and caste_flag(u, 'PET_EXOTIC') and not u.enemy.caste_flags.PET
            and not u.flags2.locked_in_for_trading then
            if (u.flags1.caged and not u.flags1.tame and u.civ_id == -1)
                or (u.flags1.tame and u.civ_id == our_civ) then
                u.enemy.caste_flags.PET = true
            end
        end
    end

    -- 1c. Track captives currently being broken in via multi-round native TrainAnimal.
    for key, brec in pairs(state.breaking) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u) or is_slave(u) then
            remove_training_assignment(uid)
            state.breaking[key] = nil
            changed = true
        elseif not u.flags1.caged and not u.flags1.chained then
            -- Released manually before training finished: abort break-in.
            cancel_breaking(u)
            changed = true
        elseif u.flags1.tame and is_trained_level(u.training_level) then
            local trainer = find_nearby_trainer(u)
            local sk = trainer and unit_skill(trainer, 'ANIMALTRAIN') or 0
            local gain = (sk >= 10 and 3) or (sk >= 5 and 2) or 1
            local need = brec.rounds_needed or 1
            local done = math.min(need, (brec.rounds_done or 0) + gain)
            brec.rounds_done = done
            brec.rounds_needed = need
            feel_breaking_round(u, trainer)
            if done >= need then
                finish_enslave(u, brec)
            else
                -- Keep caged as untamed red Caged Prisoner during 1-2 week cooldown.
                remove_training_assignment(uid)
                clear_revert_timer(u)
                local cool_civ = (brec.orig_civ and brec.orig_civ >= 0 and brec.orig_civ ~= our_civ)
                    and brec.orig_civ or -1
                u.civ_id = cool_civ
                u.flags1.tame = false
                u.training_level = df.animal_training_level.WildUntamed
                u.flags2.resident = false
                if u.flags1.caged and brec.orig_civ ~= our_civ then
                    u.flags1.marauder = true
                end
                u.enemy.caste_flags.CAN_SPEAK = dfhack.units.casteFlagSet(
                    u.race, u.caste, df.caste_raw_flags.CAN_SPEAK)
                u.enemy.caste_flags.PET = false
                flush_rel_map(u)
                brec.next_round_tick = now + math.random(8400, 16800)
                announce(('%s endured breaking (%d/%d).'):format(
                    unit_name(u), done, need), COLOR_YELLOW)
            end
            changed = true
        else
            -- A captive can grow up while waiting between rounds.
            if growth.redraw(u, brec) then changed = true end
            u.flags2.resident = false
            u.enemy.caste_flags.PET = false
            local want_civ = (brec.orig_civ and brec.orig_civ >= 0 and brec.orig_civ ~= our_civ)
                and brec.orig_civ or -1
            if u.civ_id ~= want_civ then
                u.civ_id = want_civ
                if u.flags1.caged and brec.orig_civ ~= our_civ then
                    u.flags1.marauder = true
                end
                flush_rel_map(u)
            end
            if now >= (brec.next_round_tick or 0) then
                ensure_training_assignment(uid)
            else
                remove_training_assignment(uid)
            end
        end
    end

    -- 1d. Anyone else in a cage who grows up gets one redraw (header 9).
    growth.scan_cages()
    -- Freed babies kept caged (free()) come out once they are children; an
    -- entry also drops if the unit is gone or no longer caged.
    for key in pairs(state.caged_freed) do
        local cu = df.unit.find(tonumber(key))
        if not cu or dfhack.units.isDead(cu) or not cu.flags1.caged then
            state.caged_freed[key] = nil
            changed = true
        elseif cu.profession ~= df.profession.BABY then
            release_from_cage(cu)
            unassign_from_cages(cu.id)
            state.caged_freed[key] = nil
            changed = true
        end
    end

    -- 2. Maintain active snatch marks and fire aggro on first outsider grab.
    for key, rec in pairs(state.snatch_marks) do
        local uid = tonumber(key)
        local u = df.unit.find(uid)
        if not u or dfhack.units.isDead(u) or not dfhack.units.isActive(u)
            or (is_slave(u) and rec.mode ~= 'own_snatch') then
            if u and not is_slave(u) then unpacify_captive(u, rec) end
            unassign_from_cages(uid)
            state.snatch_marks[key] = nil
            changed = true
        elseif u.flags1.caged or u.flags1.chained then
            if rec.mode == 'snatching' and not rec.alerted then
                on_outsider_snatched(u, rec)
            elseif rec.mode == 'own_snatch' then
                if is_slave(u) then
                    local st, cap = scale_slave_stress(u, 2000, 22000)
                    add_emotion(u, 'FEAR', 'Jailed', st, cap, 1)
                else
                    feel_own_goblin_snatched(u)
                end
            end
            unpacify_captive(u, rec)
            if u.flags1.caged then
                if is_living_sapient(u) then
                    if u.civ_id ~= our_civ and not u.flags1.tame then
                        u.flags1.marauder = true
                        flush_rel_map(u)
                    end
                else
                    -- Convert snatched foreign mounts/beasts into trainable wild captives.
                    if u.civ_id ~= our_civ then
                        u.civ_id = -1
                        u.flags1.tame = false
                        u.flags1.forest = false
                        u.flags2.locked_in_for_trading = false
                        u.training_level = df.animal_training_level.WildUntamed
                        flush_rel_map(u)
                    end
                    if has_slave_master() and caste_flag(u, 'PET_EXOTIC') then
                        u.enemy.caste_flags.PET = true
                    end
                end
            end
            state.stats.snatched = (state.stats.snatched or 0) + 1
            state.snatch_marks[key] = nil
            changed = true
        elseif rec.mode == 'snatching' then
            if not rec.alerted and snatch_contact(u, rec) then
                on_outsider_snatched(u, rec)
                changed = true
            end
            local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
            local broke_free, break_msg = false, nil
            if drg >= 0 then
                local snatcher = df.unit.find(drg)
                if snatcher and not rec.slave_snatcher_felt and is_slave(snatcher) then
                    rec.slave_snatcher_felt = true
                    feel_slave_snatched_victim(snatcher, u)
                    changed = true
                end
                if not rec.grab_checked then
                    rec.grab_checked = true
                    if is_helpless_for_snatch(u) then
                        strip_weapons(u)
                        rec.next_struggle = now_ticks() + STRUGGLE_INTERVAL
                    elseif snatcher and not snatch_grab_succeeds(snatcher, u) then
                        broke_free = true
                        break_msg = unit_name(u) .. ' fought off ' .. unit_name(snatcher) .. '!'
                    else
                        rec.next_struggle = now_ticks() + STRUGGLE_INTERVAL
                    end
                    changed = true
                elseif snatcher and not is_helpless_for_snatch(u)
                    and (rec.struggles or 0) < 3
                    and now_ticks() >= (rec.next_struggle or 0) then
                    rec.next_struggle = now_ticks() + STRUGGLE_INTERVAL
                    rec.struggles = (rec.struggles or 0) + 1
                    changed = true
                    if snatch_escape_succeeds(snatcher, u) then
                        broke_free = true
                        break_msg = unit_name(u) .. ' broke free from ' .. unit_name(snatcher) .. '!'
                    end
                end
            elseif rec.alerted and rec.loud and not is_helpless_for_snatch(u) and not has_active_snatcher(u, rec) then
                broke_free = true
                break_msg = unit_name(u) .. ' broke free and turned hostile!'
            end
            if broke_free then
                if not rec.alerted then on_outsider_snatched(u, rec) end
                provoke_hostile(u)
                unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                if (state.capture_downed or state.capture_downed_beasts)
                    and start_combat_watch then
                    start_combat_watch()
                end
                announce(break_msg, COLOR_LIGHTRED)
                changed = true
            else
                if not assigned_cage_of(uid) then
                    local cage = find_free_cage(u, reserved)
                    if cage then
                        assign_to_cage(cage, uid)
                        reserved[cage.id] = true
                        rec.cage_id = cage.id
                        changed = true
                    end
                end
                prioritize_snatch_job(uid, rec)
            end
        elseif rec.mode == 'hauling' or rec.mode == 'own_snatch' then
            local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
            local unc = (u.counters and u.counters.unconscious) or 0
            local broke_free, break_msg = false, nil
            if drg >= 0 and not rec.slave_snatcher_felt then
                local snatcher = df.unit.find(drg)
                if snatcher and is_slave(snatcher) then
                    rec.slave_snatcher_felt = true
                    feel_slave_snatched_victim(snatcher, u)
                    changed = true
                end
            end
            if rec.mode == 'hauling' and rec.pacified and not rec.explicit then
                if drg < 0 and unc <= 0 and not is_downed(u)
                    and not is_helpless_for_snatch(u) and not u.flags1.on_ground then
                    broke_free = true
                    break_msg = unit_name(u) .. ' recovered and broke free!'
                elseif drg >= 0 then
                    if not rec.next_struggle then
                        rec.next_struggle = now_ticks() + STRUGGLE_INTERVAL
                        changed = true
                    elseif not is_helpless_for_snatch(u)
                        and (rec.struggles or 0) < 2
                        and now_ticks() >= rec.next_struggle then
                        rec.next_struggle = now_ticks() + STRUGGLE_INTERVAL
                        rec.struggles = (rec.struggles or 0) + 1
                        changed = true
                        local snatcher = df.unit.find(drg)
                        if snatcher and snatch_escape_succeeds(snatcher, u) then
                            broke_free = true
                            break_msg = unit_name(u) .. ' broke free from ' .. unit_name(snatcher) .. '!'
                        end
                    end
                end
            end
            if broke_free then
                unpacify_captive(u, rec)
                provoke_hostile(u)
                restore_kill_orders(uid, rec.kill_squads)
                unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                if (state.capture_downed or state.capture_downed_beasts)
                    and start_combat_watch then
                    start_combat_watch()
                end
                announce(break_msg, COLOR_LIGHTRED)
                changed = true
            else
                if rec.pacified then
                    clear_kill_orders(uid)
                    if start_combat_watch then start_combat_watch() end
                end
                if not assigned_cage_of(uid) then
                    local cage = find_free_cage(u, reserved)
                    if cage then
                        assign_to_cage(cage, uid)
                        reserved[cage.id] = true
                        rec.cage_id = cage.id
                        changed = true
                    elseif not rec.explicit then
                        unpacify_captive(u, rec)
                        state.snatch_marks[key] = nil
                        changed = true
                    end
                end
                prioritize_snatch_job(uid, rec)
            end
        end
    end

    -- 2b. Dead-fort guard: release pacified captives if no free citizens remain.
    local any_free_citizen = false
    for _, c in ipairs(df.global.world.units.active) do
        if c.civ_id == our_civ and not dfhack.units.isDead(c) and not c.flags1.caged
            and not c.flags1.tame and not is_slave(c)
            and not state.snatch_marks[tostring(c.id)]
            and is_living_sapient(c) then
            any_free_citizen = true
            break
        end
    end
    if not any_free_citizen then
        for key, rec in pairs(state.snatch_marks) do
            if rec.pacified then
                local uid = tonumber(key)
                unpacify_captive(df.unit.find(uid), rec)
                unassign_from_cages(uid)
                state.snatch_marks[key] = nil
                changed = true
            end
        end
    end

    -- 3. Catch downed hostiles and arm 1-tick combat watch while any are active.
    if state.capture_downed or state.capture_downed_beasts then
        local any_hostile, captured = check_downed_hostiles(reserved)
        if captured then changed = true end
        if any_hostile and start_combat_watch then start_combat_watch() end
    end

    -- 1d. Cancel any stale basic TrainAnimal job when War/Hunting training is toggled on.
    sync_combat_train_jobs()

    -- 3a. Sync HAUL_ANIMALS suppression for excluded slave/beast snatchers.
    if sync_snatch_haul_suppression() then changed = true end

    -- 3b. Goblin waterfall-of-cruelty thoughts, mist neutralization, and slave torment.
    poll_goblin_cruelty()

    -- 4. Re-attach any dungeon cages once their haul finishes, cancels, or vanishes.
    for cid_str in pairs(state.detached_cages) do
        local cid = tonumber(cid_str)
        local cage = cid and df.building.find(cid)
        if not cage or not df.building_cagest:is_instance(cage)
            or cage_occupied(cage) or #cage.assigned_units == 0 then
            reattach_dungeon_zones(cid)
            changed = true
        end
    end

    if changed then save() end
end

local combat_watching = false
local cached_hostiles = {}
local cage_fail_tick  = {}
local downed_streak   = {}

local function is_confirmed_downed(u)
    if not is_downed(u) then
        downed_streak[u.id] = nil
        return false
    end
    if (u.counters.unconscious or 0) >= 250
        or (u.counters.webbed or 0) > 0
        or (u.counters2.paralysis or 0) >= 75
        or (caste_flag(u, 'CAN_LEARN') and not caste_flag(u, 'NOPAIN')
            and (u.counters.pain or 0) >= 100) then
        downed_streak[u.id] = nil
        return true
    end
    -- Require 2 consecutive ticks for crippled-only captures so the 1-tick lag
    -- when spider-venom paralysis wears off never triggers a false capture.
    local n = (downed_streak[u.id] or 0) + 1
    downed_streak[u.id] = n
    return n >= 2
end

local function auto_capture_eligible(u)
    if not is_living_creature(u) then return false end
    if caste_flag(u, 'CAN_LEARN') then
        return state.capture_downed and true or false
    end
    if not state.capture_downed_beasts then return false end
    local sz = (u.body and u.body.size_info and u.body.size_info.size_cur) or 0
    return sz >= AUTO_BEAST_MIN_SIZE
end

local function has_any_empty_cage()
    for _, b in ipairs(df.global.world.buildings.other.CAGE) do
        if b:getBuildStage() >= b:getMaxBuildStage()
            and #b.assigned_units == 0
            and not cage_occupied(b)
            and is_in_dungeon(b) then
            return true
        end
    end
    return false
end

local function stop_combat_watch()
    if combat_watching then
        repeatUtil.cancel(COMBAT_REPEAT_KEY)
        combat_watching = false
        cached_hostiles = {}
        cage_fail_tick = {}
        downed_streak = {}
    end
end

local function collect_active_combat_ids(our_civ)
    local targets, fort_units = {}, {}
    for _, sq in ipairs(df.global.world.squads.all) do
        for _, ord in ipairs(sq.orders) do
            if df.squad_order_kill_listst:is_instance(ord) then
                for _, uid in ipairs(ord.units) do targets[uid] = true end
            end
        end
        for _, pos in ipairs(sq.positions) do
            for _, ord in ipairs(pos.orders) do
                if df.squad_order_kill_listst:is_instance(ord) then
                    for _, uid in ipairs(ord.units) do targets[uid] = true end
                end
            end
        end
    end
    for _, u in ipairs(df.global.world.units.active) do
        if u.civ_id == our_civ and not dfhack.units.isDead(u) then
            fort_units[u.id] = true
            local opp = u.opponent and u.opponent.unit_id or -1
            if opp >= 0 then targets[opp] = true end
        end
    end
    return targets, fort_units
end

-- Full scan (called every 20 ticks from poll): refreshes cached_hostiles.
function check_downed_hostiles(reserved)
    if not has_slave_master() or not has_dungeon_zone() then
        cached_hostiles = {}
        return false, false
    end
    reserved = reserved or {}
    local our_civ = df.global.plotinfo.civ_id
    local combat_ids, fort_units = collect_active_combat_ids(our_civ)
    local list, captured = {}, false
    local any_cage = has_any_empty_cage()
    for _, u in ipairs(df.global.world.units.active) do
        if not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained
            and u.civ_id ~= our_civ and not is_slave(u)
            and not state.snatch_marks[tostring(u.id)]
            and auto_capture_eligible(u) then
            local opp = u.opponent and u.opponent.unit_id or -1
            if is_hostile(u) or combat_ids[u.id] or (opp >= 0 and fort_units[opp]) then
                list[#list + 1] = u.id
                if any_cage and is_confirmed_downed(u) and not assigned_cage_of(u.id) then
                    local cage = find_free_cage(u, reserved)
                    if cage then
                        reserved[cage.id] = true
                        downed_streak[u.id] = nil
                        subdue_and_assign(u, cage, false)
                        captured = true
                        any_cage = has_any_empty_cage()
                    end
                end
            end
        end
    end
    cached_hostiles = list
    return #list > 0, captured
end

-- Lightweight 1-tick check: only touches cached combat IDs, bails immediately
-- if no empty cage exists, and throttles pathing checks on unreachable units.
local function tick_cached_hostiles()
    if #cached_hostiles == 0 then return false, false end
    if not has_slave_master() or not has_dungeon_zone() then
        cached_hostiles = {}
        return false, false
    end
    local any_cage = has_any_empty_cage()
    local our_civ = df.global.plotinfo.civ_id
    local now = df.global.cur_year_tick
    local alive, captured = {}, false
    for _, uid in ipairs(cached_hostiles) do
        local u = df.unit.find(uid)
        if u and not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained
            and u.civ_id ~= our_civ and not is_slave(u)
            and not state.snatch_marks[tostring(uid)]
            and auto_capture_eligible(u) then
            if any_cage and is_confirmed_downed(u) and not assigned_cage_of(uid) then
                local last_fail = cage_fail_tick[uid]
                if not last_fail or (now - last_fail) >= POLL_TICKS then
                    local cage = find_free_cage(u)
                    if cage then
                        downed_streak[uid] = nil
                        subdue_and_assign(u, cage, false)
                        captured = true
                        cage_fail_tick[uid] = nil
                        any_cage = has_any_empty_cage()
                    else
                        cage_fail_tick[uid] = now
                        alive[#alive + 1] = uid
                    end
                else
                    alive[#alive + 1] = uid
                end
            else
                alive[#alive + 1] = uid
            end
        end
    end
    cached_hostiles = alive
    return #alive > 0, captured
end

local function guard_pacified_hauls()
    local watched, any, changed = {}, false, false
    for key, rec in pairs(state.snatch_marks) do
        if rec.pacified then
            local uid = tonumber(key)
            local u = df.unit.find(uid)
            if u and not dfhack.units.isDead(u) and not u.flags1.caged and not u.flags1.chained then
                local drg = (u.relationship_ids and u.relationship_ids.Dragger) or -1
                local unc = (u.counters and u.counters.unconscious) or 0
                if rec.mode == 'hauling' and not rec.explicit
                    and drg < 0 and unc <= 0 and not is_downed(u)
                    and not is_helpless_for_snatch(u) and not u.flags1.on_ground then
                    unpacify_captive(u, rec)
                    provoke_hostile(u)
                    restore_kill_orders(uid, rec.kill_squads)
                    unassign_from_cages(uid)
                    state.snatch_marks[key] = nil
                    cached_hostiles[#cached_hostiles + 1] = uid
                    announce(unit_name(u) .. ' recovered and broke free!', COLOR_LIGHTRED)
                    changed = true
                else
                    watched[uid] = u
                    any = true
                    clear_kill_orders(uid)
                    u.civ_id = -1
                    u.flags1.tame = false
                    u.flags1.marauder = false
                    u.flags1.active_invader = false
                    u.flags1.invades = false
                    u.invasion_id = -1
                    if #u.activities > 0 then remove_from_conflicts(u) end
                    if u.opponent and u.opponent.unit_id >= 0 then u.opponent.unit_id = -1 end
                    if u.relationship_ids and u.relationship_ids.LastAttacker >= 0 then
                        u.relationship_ids.LastAttacker = -1
                    end
                end
            else
                if u then unpacify_captive(u, rec) else rec.pacified = false end
                changed = true
            end
        end
    end
    if any then
        for _, a in ipairs(df.global.world.units.active) do
            if not dfhack.units.isDead(a) then
                local tid = a.opponent and a.opponent.unit_id or -1
                local u = watched[tid]
                if not u and a.relationship_ids then
                    u = watched[a.relationship_ids.LastAttacker]
                end
                if not u then
                    for _, act in ipairs(a.actions) do
                        if act.type == df.unit_action_type.Attack then
                            local target = watched[act.data.attack.target_unit_id]
                            if target then u = target; break end
                        end
                    end
                end
                if u then
                    disengage_attacker(a, u)
                    flush_rel_map(u)
                end
            end
        end
    end
    if changed then save() end
    return any
end

start_combat_watch = function()
    if combat_watching or not goblin_fort then return end
    local has_pacified = guard_pacified_hauls()
    if #cached_hostiles == 0 and not has_pacified then
        local any_hostile, captured = check_downed_hostiles()
        if captured then save() end
        if not any_hostile then return end
    end
    combat_watching = true
    repeatUtil.scheduleEvery(COMBAT_REPEAT_KEY, 1, 'ticks', function()
        local ok, err = xpcall(function()
            if not goblin_fort or not dfhack.isMapLoaded() then
                stop_combat_watch()
                return
            end
            local any_hostile, captured = false, false
            if state.capture_downed or state.capture_downed_beasts then
                any_hostile, captured = tick_cached_hostiles()
                if captured then save() end
            end
            local pac = guard_pacified_hauls()
            if not any_hostile and not pac then stop_combat_watch() end
        end, debug.traceback)
        if not ok then
            log_error('combat_watch', err)
            stop_combat_watch()
        end
    end)
end

-- ==========================================
-- LIFECYCLE: CALLED BY playing-goblins.lua
-- ==========================================
function start()
    if running then return end
    load()
    goblin_fort = read_goblin_fort()
    if goblin_fort then
        reapply_slaves()
        repeatUtil.scheduleEvery(REPEAT_KEY, POLL_TICKS, 'ticks', function()
            local ok, err = xpcall(poll, debug.traceback)
            if not ok then log_error('poll', err) end
        end)
    end
    running = true
end

function stop()
    stop_combat_watch()
    repeatUtil.cancel(REPEAT_KEY)
    if dfhack.isMapLoaded() then
        local c1 = restore_suppressed_haul()
        local c2 = restore_all_deployed_labors()
        if c1 or c2 then save() end
    end
    caged_gloat_cd = {}
    torment_cd = {}
    victim_torment_cd = {}
    slave_emo_cursor = {}
    own_injected_emos = {}
    equip_cd = {}
    equip_attempted = {}
    combat_train_want = {}
    combat_duty_cd = {}
    deploy_hold_until = {}
    growth.caged = {}
    logged_errors = {}
    running = false
end

function is_running()
    return running
end

function status()
    if not goblin_fort then return 'non-goblin fort (inactive)' end
    local n, b, m = 0, 0, 0
    for _ in pairs(state.slaves) do n = n + 1 end
    for _ in pairs(state.breaking) do b = b + 1 end
    for _ in pairs(state.snatch_marks) do m = m + 1 end
    return ('slave master %s, dungeon %s, training zone %s; slaves %d, breaking %d, snatch marks %d, snatch incapacitated sapients %s / beasts %s, haulers slaves=%s beasts=%s; totals: %d enslaved, %d freed, %d snatched'):format(
        has_slave_master() and 'yes' or 'no',
        has_dungeon_zone() and 'yes' or 'no',
        has_animal_training_zone() and 'yes' or 'no',
        n, b, m,
        get_capture_downed() and 'on' or 'off',
        get_capture_downed_beasts() and 'on' or 'off',
        get_slaves_snatch() and 'on' or 'off',
        get_beasts_snatch() and 'on' or 'off',
        state.stats.enslaved or 0, state.stats.freed or 0, state.stats.snatched or 0)
end