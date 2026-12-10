--@ module = true
-- internal/playing_goblins/slavery/breaking.lua
-- ==========================================
-- SLAVERY: BREAKING IN, ENSLAVING AND FREEING
-- ==========================================
-- Breaking a captive in round by round, enslaving, freeing, releasing from
-- a cage, and slave upkeep: titles, runtime flags, reverting to wild,
-- slaves born in the fort, and putting it all back at load. Part of
-- slavery.lua (overview and file list there).
--
-- MULTI-ROUND NATIVE BREAK-IN & REVERSION (measured 2026-11-30/12-02):
--   Inserting a caged outsider into plotinfo.training.training_assignments
--   triggers DF's native TrainAnimal job while leaving outsider civ_id and
--   CAN_SPEAK intact (verified 2026-12-02 on U7354: keeping foreign civ_id
--   preserves the red Caged Prisoner label; setting civ_id = -1 flipped it
--   to green Friendly (Caged)). Only own-fort goblins need civ_id = -1.
--   One vanilla pass is instant (WildUntamed -> SemiWild+), so enslave()
--   runs 2-6 rounds weighted by Willpower, personality facets, stress, and
--   injuries with a 1-2 week cooldown (8400-16800 ticks) between passes.
--   Skilled ANIMALTRAIN goblins advance 2-3 rounds per pass.
--   First-gen slaves keep DF's rolled training_level, RevertWildTimer,
--   and training_assignments entry; DF sends trainers automatically to
--   uncaged slaves before reversion (verified 2026-11-30). If neglected
--   to WildUntamed, poll() turns them hostile (revolt). Offspring born
--   to slave mothers are registered as permanent Domesticated slaves.
--   Note: DF pauses TrainWarAnimal/TrainHuntingAnimal while a slave has
--   health.flags.should_not_move (verified 2026-12-01).
--   Hospital reversion (seen 2026-12-02 in pg_wt_watch.log): Tura (U7494)
--   had her RevertWildTimer run out at 100:222527 while laid up in the
--   hospital, reverted to WildUntamed, lost her training_assignments entry
--   (and her train_war flag with it) and had to be broken in again.
--   Trainers cannot reach a slave in bed, so cages.hold_revert_timer_in_bed()
--   keeps at least 3 days on the timer while she is laid up (poll() and
--   at load).
--   Exotic beasts (verified 2026-12-02 on U7293 CENOZOIC_KELENKEN): wild
--   caged PET_EXOTIC creatures with PET=false are hidden from all Creatures
--   lists until enemy.caste_flags.PET = true is set. With a Slave Master
--   appointed, we mirror PET_EXOTIC -> PET = true on fort-caged/tamed
--   non-sapients (and reapply on load since caste_flags is unsaved).
--   TameAnimal food requirement (read from Dwarf Fortress.exe 53.17,
--   2026-12-09: 0x140a24f50 -> 0x14138f9a0): before posting TameAnimal
--   (0x99) for a caged untamed captive, DF looks up a reachable food item
--   matching the CAPTIVE'S diet (ANY_EDIBLE_RAW / prepared meals at
--   0x142407b88 for omnivores, carnivore/bonecarn vectors at 0x142407ba0 /
--   0x142407bb8 for carnivores). If none exists, DF skips the job and puts
--   the trainer on a 1000-tick AnimalTrainCheck (0x33) cooldown — so a
--   carnivore goblin fort with only raw meat must cook a meal or gather
--   edible plants/cheese before trainers will break omnivorous captives.
--   0x140a24f50 reads the cage's tile via 0x14137fd40 (never unit.pos), so
--   caravan-bought cages built straight into the dungeon break cleanly even
--   while unit.pos is (-30000,-30000,-30000) and cage.flags.foreign is true.
--
-- THE RAW TRAINABLE FLAGS (read from Dwarf Fortress.exe 53.17):
--   DF's Creatures screen draws its War / Hunting icons only when the
--   CREATURE RAW has TRAINABLE_WAR / TRAINABLE_HUNTING, PetOwner == -1 and
--   the unit is not already trained, a child or a baby (0x140379B60); the
--   unit's own caste_flags are not consulted. So finish_enslave and
--   apply_slave_runtime_flags write the raw: it brings DF's own buttons
--   back. DF's training jobs do not need it (Tura war, Ricgo hunt).
--   Other readers of the raw TRAINABLE bits: migrant / visitor and invasion
--   arrival, world generation, adventure start, and one interaction that
--   raises a creature as a war animal.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery   = reqscript('internal/playing_goblins/slavery')
local links     = reqscript('internal/playing_goblins/slavery/links')
local growth    = reqscript('internal/playing_goblins/slavery/growth')
local cages     = reqscript('internal/playing_goblins/slavery/cages')
local feelings  = reqscript('internal/playing_goblins/slavery/feelings')
local snatching = reqscript('internal/playing_goblins/slavery/snatching')
local duty      = reqscript('internal/playing_goblins/slavery/duty')
local training  = reqscript('internal/playing_goblins/slavery/training')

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
function finish_enslave(u, brec)
    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local srec = slavery.state.snatch_marks[key]
    -- Promoted while the unit still carries its own civ, so the figure is
    -- a member of the civ it came from; add_slave_link() below adds ours
    -- (for a baby or child, not until it grows up: links.lua header).
    local hf = links.promote_to_histfig(u)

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
    -- Domesticated slaves until poll() sees them age up to CHILD (cages.lua header).
    if not is_baby then
        if u.flags1.caged then cages.release_from_cage(u) end
        if u.flags1.chained then cages.release_from_chain(u) end
        cages.unassign_from_cages(u.id)
    end

    cages.strip_weapons(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    cages.detach_followers(u)

    if u.military.squad_id ~= -1 then
        pcall(dfhack.military.removeFromSquad, u.id)
    end
    links.unassign_positions(u)
    cages.clear_kill_orders(u.id)
    cages.disengage_combat(u)

    cages.clear_hostile_and_visitor_flags(u)
    u.flags2.slaughter = false
    -- Former caravan/diplomat captives stay listed in plotinfo.meeting_requests
    -- (and carry u.meeting.target_entity >= 0), causing 0x140228290's
    -- "Attend Meeting" to repeatedly cancel their activities.
    pcall(function()
        local mr = df.global.plotinfo.meeting_requests
        if mr then
            for i = #mr - 1, 0, -1 do
                if mr[i] == u.id then mr:erase(i) end
            end
        end
        if u.meeting then
            u.meeting.state = 0
            u.meeting.target_entity = -1
            u.meeting.target_role = -1
        end
    end)

    -- Babies become permanent Domesticated slaves immediately; adults preserve
    -- DF's rolled training_level and RevertWildTimer from the break-in pass.
    if is_baby then
        u.training_level = df.animal_training_level.Domesticated
        cages.clear_revert_timer(u)
    elseif not cages.is_trained_level(u.training_level) then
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
        if not cages.has_labors(u) then
            dfhack.units.setAutomaticProfessions(u)
        end
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    -- Keep first-gen slaves assigned so native trainers maintain them uncaged.
    if not is_baby and u.training_level < df.animal_training_level.Domesticated then
        cages.ensure_training_assignment(u.id)
    else
        cages.remove_training_assignment(u.id)
    end

    -- No SLAVE link while a baby or child: poll()'s grow-up branch adds it
    -- (links.lua header).
    if hf then
        links.leave_fort_government(hf)
        if not is_juvenile then links.add_slave_link(hf, our_civ) end
    end

    local kept_caged = is_baby and (u.flags1.caged or u.flags1.chained)
    slavery.state.breaking[key] = nil
    slavery.state.snatch_marks[key] = nil
    slavery.state.freed_ids[key] = nil
    feelings.clear_slave_runtime_mood(u.id)
    slavery.state.slaves[key] = {
        hf = hf and hf.id or -1,
        orig_civ = orig_civ,
        orig_pop = orig_pop,
        orig_prof = orig_prof,
        orig_prof_enum = is_juvenile and df.profession.STANDARD or orig_prof_enum,
        born_slave = is_baby and true or nil,
        was_juvenile = is_juvenile and true or nil,
        caged_baby = kept_caged and true or nil,
        gelded = feelings.is_gelded(u),
        trained_prof = u.profession,
        last_revert_timer = (not is_baby) and cages.get_revert_timer(u) or nil,
        name = dfhack.df2utf(slavery.unit_name(u)),
    }
    slavery.state.stats.enslaved = (slavery.state.stats.enslaved or 0) + 1
    feelings.feel_enslaved(u, orig_civ)
    slavery.save()

    if kept_caged then
        slavery.announce(slavery.unit_name(u) .. ' has been enslaved (kept caged until grown).', COLOR_YELLOW)
    else
        slavery.announce(slavery.unit_name(u) .. ' has been broken and enslaved.', COLOR_YELLOW)
    end
    return true
end

function enslave(u)
    if slavery.is_breaking(u) then
        return false, 'Prisoner is already being broken in.'
    end
    if not slavery.can_enslave(u) then
        return false, 'Target must be a living caged sapient.'
    end
    local reason = cages.enslave_block_reason(u)
    if reason == 'no_slave_master' then
        slavery.announce('Appoint a slave master to enslave prisoners.', COLOR_LIGHTRED)
        return false, 'Requires an appointed slave master.'
    elseif reason == 'no_dungeon' then
        slavery.announce('Designate a dungeon zone to enslave prisoners.', COLOR_LIGHTRED)
        return false, 'Requires a dungeon zone.'
    elseif reason == 'not_in_dungeon' then
        slavery.announce('Prisoners are enslaved from a cage in the dungeon.', COLOR_LIGHTRED)
        return false, 'Requires a cage in a dungeon zone.'
    elseif reason == 'no_training_zone' then
        slavery.announce('Designate an animal training zone to break in prisoners.', COLOR_LIGHTRED)
        return false, 'Requires an animal training zone.'
    end

    -- Enslaving takes back a release still waiting (RELEASE, below). Only
    -- once the checks above pass, so a refused Enslave leaves it be.
    if slavery.state.releasing[tostring(u.id)] then cancel_release(u) end

    -- Already broken in (tame and trained) or a snatched baby: finalize immediately.
    if (u.flags1.tame and cages.is_trained_level(u.training_level))
        or u.profession == df.profession.BABY then
        return finish_enslave(u, nil)
    end

    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local srec = slavery.state.snatch_marks[key]
    -- Promote at the start of break-in: a pregnant captive can give birth
    -- in the cage before she is enslaved (links.lua header).
    local hf = links.promote_to_histfig(u)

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

    cages.strip_weapons(u)
    if u.job.current_job then pcall(dfhack.job.removeJob, u.job.current_job) end
    u.following = nil
    cages.detach_followers(u)
    if u.military.squad_id ~= -1 then
        pcall(dfhack.military.removeFromSquad, u.id)
    end
    links.unassign_positions(u)
    cages.clear_kill_orders(u.id)
    cages.disengage_combat(u)
    cages.clear_hostile_and_visitor_flags(u)
    u.flags2.slaughter = false
    -- Former caravan/diplomat captives stay listed in plotinfo.meeting_requests
    -- (and carry u.meeting.target_entity >= 0), causing 0x140228290's
    -- "Attend Meeting" to repeatedly cancel their activities.
    pcall(function()
        local mr = df.global.plotinfo.meeting_requests
        if mr then
            for i = #mr - 1, 0, -1 do
                if mr[i] == u.id then mr:erase(i) end
            end
        end
        if u.meeting then
            u.meeting.state = 0
            u.meeting.target_entity = -1
            u.meeting.target_role = -1
        end
    end)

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
    cages.clear_revert_timer(u)
    cages.flush_rel_map(u)

    local need = compute_break_rounds(u)
    cages.ensure_training_assignment(u.id)
    slavery.state.snatch_marks[key] = nil
    slavery.state.breaking[key] = {
        hf = hf and hf.id or -1,
        orig_civ = orig_civ,
        orig_pop = orig_pop,
        orig_prof = orig_prof,
        orig_prof_enum = orig_prof_enum,
        rounds_done = 0,
        rounds_needed = need,
        next_round_tick = 0,
        name = dfhack.df2utf(slavery.unit_name(u)),
    }
    slavery.save()

    slavery.announce(('Breaking in %s for slavery (0/%d).'):format(slavery.unit_name(u), need), COLOR_YELLOW)
    return true
end

function cancel_breaking(u)
    if not u or not slavery.is_breaking(u) then
        return false, 'Selected creature is not being broken in.'
    end
    local key = tostring(u.id)
    local brec = slavery.state.breaking[key]
    local our_civ = df.global.plotinfo.civ_id

    cages.remove_training_assignment(u.id)
    cages.clear_revert_timer(u)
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
    cages.flush_rel_map(u)

    slavery.state.breaking[key] = nil
    slavery.save()

    slavery.announce('Cancelled breaking in ' .. slavery.unit_name(u) .. '.', COLOR_GREY)
    return true
end

function free(u)
    if not u or not slavery.is_slave(u) then
        return false, 'Selected creature is not a slave.'
    end

    local key = tostring(u.id)
    local rec = slavery.state.slaves[key]
    local our_civ = df.global.plotinfo.civ_id
    local our_grp = df.global.plotinfo.group_id

    -- A caged baby stays caged, and on its cage's assignment, until it
    -- grows (cages.lua header): poll() section 1d lets it out as a child. An orphan
    -- baby popped out of a cage vanished (U7358).
    if u.flags1.caged and u.profession == df.profession.BABY then
        slavery.state.caged_freed[key] = true
    else
        if u.flags1.caged then cages.release_from_cage(u) end
        cages.unassign_from_cages(u.id)
    end
    training.leave_training(u)
    if u.flags1.chained then cages.release_from_chain(u) end
    cages.unlink_dragger(u, false)
    if slavery.state.snatch_marks[key] then
        slavery.state.snatch_marks[key] = nil
        snatching.sync_snatch_haul_suppression()
    end

    cages.remove_training_assignment(u.id)
    cages.clear_revert_timer(u)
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
        links.end_slave_link(hf, our_civ)
        if rec and rec.orig_civ and rec.orig_civ >= 0 and rec.orig_civ ~= our_civ then
            if links.convert_links(hf, rec.orig_civ,
                df.histfig_entity_link_memberst, df.histfig_entity_link_former_memberst) then
                links.link_event(false, rec.orig_civ, hf.id, links.LINK_TYPE.MEMBER)
            end
            links.remove_hf_from_entity(hf, rec.orig_civ)
        end
        links.join_entity(hf, our_civ)
        links.join_entity(hf, our_grp)
        hf.civ_id = our_civ
    end

    duty.restore_deployed_labors_for(u, key)
    if u.profession ~= df.profession.BABY and u.profession ~= df.profession.CHILD
        and not cages.has_labors(u) then
        dfhack.units.setAutomaticProfessions(u)
    end
    slavery.state.slaves[key] = nil
    slavery.state.freed_ids[key] = true
    feelings.clear_slave_runtime_mood(u.id)
    slavery.state.stats.freed = (slavery.state.stats.freed or 0) + 1
    feelings.feel_freed(u)
    slavery.save()

    slavery.announce(slavery.unit_name(u) .. ' has been freed and is now a citizen.', COLOR_LIGHTGREEN)
    return true
end

-- ---- RELEASE (the cage panel's Release) ----
-- Lets a captive out of its cage the way free() lets out an adult
-- (cages.release_from_cage, then off every cage's assignment). The click
-- only marks the release (state.releasing): the unit comes out on the first
-- game tick after it (finish_release()), so while the game is paused the
-- mark can still be taken back (cancel_release(), the cage panel's
-- "Releasing"). Breaking in is cancelled as the unit comes out. A baby
-- stays marked until it is a child (poll() section 4, slavery.lua), and its
-- breaking in is cancelled at once, the wait being long. A release still
-- marked in a save is done by the first poll after loading ('ticks'
-- timers are cancelled when the world unloads).
-- DF's own Release job is not used: DF
-- posts none for a cage in a dungeon zone (tested 2026-12-04, as with
-- CageLargeCreature), and when it does (cage detached), its
-- ReleaseLargeCreature moves the unit into a loose cage the worker brings
-- instead of letting it out; an Animals stockpile then takes that cage
-- (pg-cagewatch, 2026-12-04). The unit stays what it was: a slave is
-- still a slave, and a foreign prisoner (a marauder since it was caged) is
-- hostile again once out, like DF's own released invaders.

-- Lets a marked unit out now (header above). Called on the first game tick
-- after the click, or by poll() section 4 (a baby grown to a child, or a
-- mark left in a save).
function finish_release(u)
    slavery.state.releasing[tostring(u.id)] = nil
    if dfhack.units.isDead(u) or not u.flags1.caged then return false end
    if slavery.is_breaking(u) then cancel_breaking(u) end
    cages.release_from_cage(u)
    cages.unassign_from_cages(u.id)
    slavery.save()
    slavery.announce(slavery.unit_name(u) .. ' has been let out of the cage.', COLOR_WHITE)
    return true
end

function release(u)
    if not u or not u.flags1.caged then return false, 'Not in a cage.' end
    if slavery.is_releasing(u) then return true end
    local key = tostring(u.id)
    slavery.state.releasing[key] = true
    if u.profession == df.profession.BABY then
        if slavery.is_breaking(u) then cancel_breaking(u) end
        slavery.save()
        slavery.announce(slavery.unit_name(u) .. ' will be let out once it is a child.', COLOR_GREY)
        return true
    end
    slavery.save()
    -- Out on the first game tick, not on the click: a 'ticks' timer only
    -- counts while the game runs.
    local uid = u.id
    dfhack.timeout(1, 'ticks', function()
        local ru = df.unit.find(uid)
        if ru and slavery.state.releasing[tostring(uid)] then finish_release(ru) end
    end)
    return true
end

-- Takes back a release still waiting (the cage panel's "Releasing"). A
-- baby's breaking in, cancelled when it was marked, does not come back.
function cancel_release(u)
    if not u then return false end
    local key = tostring(u.id)
    if not slavery.state.releasing[key] then return false end
    slavery.state.releasing[key] = nil
    slavery.save()
    return true
end

-- ==========================================
-- SLAVE UPKEEP: TITLES, RUNTIME FLAGS, REVERSION, BIRTHS, LOAD
-- ==========================================
function sync_slave_title(u)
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

function apply_slave_runtime_flags(u)
    local is_juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)
    u.enemy.caste_flags.CAN_SPEAK = false
    u.enemy.caste_flags.PET = true
    -- Clear leftover caravan/diplomat meeting requests on saves from earlier versions.
    pcall(function()
        local mr = df.global.plotinfo.meeting_requests
        if mr then
            for i = #mr - 1, 0, -1 do
                if mr[i] == u.id then mr:erase(i) end
            end
        end
        if u.meeting and (u.meeting.target_entity ~= -1 or u.meeting.target_role ~= -1) then
            u.meeting.state = 0
            u.meeting.target_entity = -1
            u.meeting.target_role = -1
        end
    end)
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

function on_slave_reverted(u, rec, key)
    local our_civ = df.global.plotinfo.civ_id
    training.leave_training(u)
    cages.remove_training_assignment(u.id)
    cages.clear_revert_timer(u)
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
    if hf then links.end_slave_link(hf, our_civ) end

    duty.restore_deployed_labors_for(u, key)
    slavery.state.slaves[key] = nil
    feelings.clear_slave_runtime_mood(u.id)
    if not u.flags1.caged and not u.flags1.chained then
        snatching.provoke_hostile(u)
        if slavery.state.capture_downed and snatching.start_combat_watch then snatching.start_combat_watch() end
        slavery.announce(slavery.unit_name(u) .. ' broke free of training and turned hostile!', COLOR_LIGHTRED)
    else
        u.flags1.marauder = true
        cages.flush_rel_map(u)
        slavery.announce(slavery.unit_name(u) .. ' reverted to a wild prisoner!', COLOR_LIGHTRED)
    end
end

function register_born_slave(u)
    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local hf = df.historical_figure.find(u.hist_figure_id)
    local juvenile = (u.profession == df.profession.BABY or u.profession == df.profession.CHILD)

    u.civ_id = our_civ
    u.population_id = -1
    u.flags1.tame = true
    u.training_level = df.animal_training_level.Domesticated
    cages.clear_revert_timer(u)
    cages.remove_training_assignment(u.id)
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
    -- (links.lua header).
    if hf then
        links.leave_fort_government(hf)
        if not juvenile then links.add_slave_link(hf, our_civ) end
    end

    slavery.state.freed_ids[key] = nil
    feelings.clear_slave_runtime_mood(u.id)
    slavery.state.slaves[key] = {
        hf = hf and hf.id or -1,
        orig_civ = our_civ,
        orig_pop = -1,
        orig_prof = '',
        orig_prof_enum = df.profession.STANDARD,
        born_slave = true,
        was_juvenile = juvenile,
        gelded = feelings.is_gelded(u),
        trained_prof = u.profession,
        name = dfhack.df2utf(slavery.unit_name(u)),
    }
end

function reapply_slaves()
    local our_civ = df.global.plotinfo.civ_id
    local changed = false
    for key in pairs(slavery.state.slaves) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            cages.remove_training_assignment(tonumber(key))
            slavery.state.slaves[key] = nil
            changed = true
        elseif dfhack.units.isActive(u) and u.flags1.tame
            and u.civ_id == our_civ and cages.is_trained_level(u.training_level) then
            apply_slave_runtime_flags(u)
            -- A slave saved while laid up gets her timer floor before DF ticks.
            cages.hold_revert_timer_in_bed(u, slavery.state.slaves[key])
            local juvenile = growth.is_juvenile_unit(u)
            -- Slaves enslaved before promotion existed (links.lua header). They now
            -- carry our civ, so the new figure joins it; take it out of the
            -- site government and mark it a slave, as finish_enslave() does
            -- (a baby or child gets its SLAVE link when grown, links.lua header).
            if u.hist_figure_id < 0 then
                local hf = links.promote_to_histfig(u)
                if hf then
                    links.leave_fort_government(hf)
                    if not juvenile then links.add_slave_link(hf, our_civ) end
                    slavery.state.slaves[key].hf = hf.id
                    changed = true
                end
            end
            -- Juvenile slaves made by older versions carry a SLAVE link from
            -- birth (links.lua header). Take it off, make sure the grow-up branch in
            -- poll() adds it back, and have DF redraw the unit once.
            if juvenile then
                local hf = df.historical_figure.find(u.hist_figure_id)
                if hf and links.remove_slave_link(hf, our_civ) then
                    slavery.state.slaves[key].was_juvenile = true
                    u.flags4.any_texture_must_be_refreshed = true
                    changed = true
                end
            end
        end
    end
    for key in pairs(slavery.state.breaking) do
        local u = df.unit.find(tonumber(key))
        if not u or dfhack.units.isDead(u) then
            cages.remove_training_assignment(tonumber(key))
            slavery.state.breaking[key] = nil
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
            and slavery.is_living_sapient(u)
            and not slavery.is_slave(u) and not slavery.is_breaking(u) then
            local ta = tr[i]
            tr:erase(i)
            pcall(function() ta:delete() end)
        end
    end
    -- Reapply PET = true on fort-caged/tamed PET_EXOTIC beasts (unsaved flag).
    if cages.has_slave_master() then
        for _, u in ipairs(df.global.world.units.active) do
            if slavery.is_living_creature(u) and not slavery.caste_flag(u, 'CAN_LEARN')
                and slavery.caste_flag(u, 'PET_EXOTIC') and not u.enemy.caste_flags.PET
                and not u.flags2.locked_in_for_trading then
                if (u.flags1.caged and not u.flags1.tame and u.civ_id == -1)
                    or (u.flags1.tame and u.civ_id == our_civ) then
                    u.enemy.caste_flags.PET = true
                end
            end
        end
    end
    if changed then slavery.save() end
end

-- ==========================================
-- SLAVE TRADE HANDOFFS (CALLED BY trade.lua)
-- ==========================================
local function set_revert_timer(u, val)
    if not u or not u.status or not u.status.misc_traits then return end
    local rwt = df.misc_trait_type.RevertWildTimer
    for _, mt in ipairs(u.status.misc_traits) do
        if mt.id == rwt then
            mt.value = val
            return
        end
    end
    pcall(function()
        u.status.misc_traits:insert('#', { new = true, id = rwt, value = val })
    end)
end

-- Registers a pre-broken / combat-trained slave bought or seized from a
-- BABYSNATCHER caravan. Keeps the slave inside their cage until released,
-- preserves TRAINED_WAR / TRAINED_HUNTER profession, and writes clean
-- homeland MEMBER + prior-slaver FORMER_SLAVE + our-civ SLAVE history.
function adopt_bought_slave(u, entry)
    if not u or dfhack.units.isDead(u) then return false end
    local our_civ = df.global.plotinfo.civ_id
    local key = tostring(u.id)
    local orig_civ = (entry and entry.orig_civ_id and entry.orig_civ_id >= 0)
        and entry.orig_civ_id or -1
    local seller_civ = (entry and entry.caravan_ent_id and entry.caravan_ent_id >= 0)
        and entry.caravan_ent_id or -1

    -- Promote while holding homeland civ_id so the histfig gets MEMBER of
    -- their homeland rather than the selling caravan's civ.
    if u.hist_figure_id < 0 and orig_civ >= 0 then
        u.civ_id = orig_civ
    end
    local hf = links.promote_to_histfig(u)

    local is_baby = (u.profession == df.profession.BABY)
    local is_child = (u.profession == df.profession.CHILD)
    local is_juvenile = is_baby or is_child

    local keep_prof = df.profession.STANDARD
    if is_baby then
        keep_prof = df.profession.BABY
    elseif is_child then
        keep_prof = df.profession.CHILD
    elseif u.profession == df.profession.TRAINED_WAR
        or u.profession == df.profession.TRAINED_HUNTER then
        keep_prof = u.profession
    end

    cages.clear_hostile_and_visitor_flags(u)
    u.flags1.incoming = false
    u.flags2.locked_in_for_trading = false
    u.flags2.slaughter = false

    u.civ_id = our_civ
    u.population_id = -1
    u.flags1.tame = true
    u.profession = keep_prof
    u.profession2 = keep_prof
    if is_baby then
        u.training_level = df.animal_training_level.Domesticated
        cages.clear_revert_timer(u)
    else
        u.training_level = df.animal_training_level.SemiWild
        set_revert_timer(u, 100800)
    end

    u.custom_profession = ''
    apply_slave_runtime_flags(u)
    if is_juvenile then
        for i = 0, #u.status.labors - 1 do
            u.status.labors[i] = false
        end
    else
        if not cages.has_labors(u) then
            dfhack.units.setAutomaticProfessions(u)
        end
        u.status.labors[df.unit_labor.ANIMALTRAIN] = false
    end

    if not is_baby then
        cages.ensure_training_assignment(u.id)
    else
        cages.remove_training_assignment(u.id)
    end

    if hf then
        links.leave_fort_government(hf)
        if seller_civ >= 0 and seller_civ ~= our_civ and seller_civ ~= orig_civ then
            links.add_former_slave_link(hf, seller_civ)
        end
        if not is_juvenile then
            links.add_slave_link(hf, our_civ)
        end
    end

    local kept_caged_baby = is_baby and u.flags1.caged
    slavery.state.breaking[key] = nil
    slavery.state.snatch_marks[key] = nil
    slavery.state.freed_ids[key] = nil
    feelings.clear_slave_runtime_mood(u.id)
    slavery.state.slaves[key] = {
        hf = hf and hf.id or -1,
        orig_civ = orig_civ,
        orig_pop = -1,
        orig_prof = '',
        orig_prof_enum = df.profession.STANDARD,
        born_slave = is_baby and true or nil,
        was_juvenile = is_juvenile and true or nil,
        caged_baby = kept_caged_baby and true or nil,
        gelded = feelings.is_gelded(u),
        trained_prof = keep_prof,
        last_revert_timer = (not is_baby) and cages.get_revert_timer(u) or nil,
        name = dfhack.df2utf(slavery.unit_name(u)),
    }
    slavery.state.stats.enslaved = (slavery.state.stats.enslaved or 0) + 1
    cages.flush_rel_map(u)
    slavery.save()

    slavery.announce(('Acquired %s %s (caged).'):format(
        u.custom_profession ~= '' and u.custom_profession or 'Slave',
        slavery.unit_name(u)), COLOR_YELLOW)
    return true
end

-- Drops any in-progress breaking assignment once a captive is traded to a
-- caravan (without flipping marauder on the merchant's stock).
function on_captive_sold_pending(u)
    if not u then return false end
    local key = tostring(u.id)
    local changed = false
    if slavery.state.breaking[key] then
        cages.remove_training_assignment(u.id)
        slavery.state.breaking[key] = nil
        changed = true
    end
    if slavery.state.snatch_marks[key] then
        cages.unassign_from_cages(u.id)
        slavery.state.snatch_marks[key] = nil
        changed = true
    end
    if changed then slavery.save() end
    return changed
end

-- Restores a fort slave if bought or seized back before the caravan leaves.
function on_slave_reclaimed_from_trader(u)
    if not u or dfhack.units.isDead(u) then return false end
    local key = tostring(u.id)
    local rec = slavery.state.slaves[key]
    if not rec then return false end
    local our_civ = df.global.plotinfo.civ_id
    cages.clear_hostile_and_visitor_flags(u)
    u.flags1.incoming = false
    u.flags2.locked_in_for_trading = false
    u.civ_id = our_civ
    u.population_id = -1
    u.flags1.tame = true
    if not cages.is_trained_level(u.training_level) then
        u.training_level = df.animal_training_level.SemiWild
    end
    apply_slave_runtime_flags(u)
    if u.training_level < df.animal_training_level.Domesticated then
        cages.ensure_training_assignment(u.id)
    end
    cages.flush_rel_map(u)
    return true
end

-- Cleanly removes a sold slave from fort tracking once the caravan leaves
-- the map (history links/events are finalized by trade.lua).
function on_slave_sold_departed(u)
    if not u then return false end
    local uid = u.id
    local key = tostring(uid)
    if not slavery.state.slaves[key] then return false end
    training.leave_training(u)
    cages.remove_training_assignment(uid)
    cages.unassign_from_cages(uid)
    feelings.clear_slave_runtime_mood(uid)
    slavery.state.deployed_labors[key] = nil
    slavery.state.suppressed_haul[key] = nil
    slavery.state.boosted_haul[key] = nil
    slavery.state.training[key] = nil
    slavery.state.training_labors[key] = nil
    slavery.state.slave_uniforms[key] = nil
    slavery.state.slaves[key] = nil
    slavery.save()
    return true
end
