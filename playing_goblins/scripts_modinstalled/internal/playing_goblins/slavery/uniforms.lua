--@ module = true
-- internal/playing_goblins/slavery/uniforms.lua
-- ==========================================
-- SLAVERY: SLAVE GEAR AND UNIFORMS
-- ==========================================
-- Finding gear for war and hunting slaves, DF uniforms for the role rows
-- on Standing Orders (war, hunter, work) and the per-slave choice on the
-- unit sheet, and handing the items to DF's own pickup job. Part of
-- slavery.lua (overview and file list there).
--
-- WAR / HUNTING SLAVE EQUIPMENT (measured 2026-12-02):
--   Non-squad slaves never auto-equip via military uniforms, but adding
--   item IDs to u.uniform.uniforms.CLOTHING + u.uniform.uniform_pickup
--   triggers DF's native PickupEquipment job (labor = -1) for non-squad
--   slaves (verified 2026-12-02); DF draws Strapped melee weapons/shields
--   into hand natively in combat, while HUNT labor natively equips bows,
--   quivers, and shared Hunters ammo.
--
-- WORK SLAVES (2026-12-04):
--   Any other slave can have a DF uniform too: the Work slave row on
--   Standing Orders, or the unit sheet's selector. A work slave wears the
--   uniform's clothing and armor (body, head, legs, hands, feet) through
--   the same pickup job, never its weapons or shield, and its own weapons
--   (the pick or axe it works with) are never dropped. Default leaves it to
--   DF's own clothing, as before.
--   DF's Squads > Equip screen cannot list combat slaves: its rows are squad
--   positions (squad_equipment_interfacest.squad_id / squad_pos), so only a
--   squad member has one; the role rows and the unit sheet selector stand
--   in for it.
-- ==========================================

-- The files this one calls (slavery.lua header: HOW THE FILES TALK).
local slavery  = reqscript('internal/playing_goblins/slavery')
local training = reqscript('internal/playing_goblins/slavery/training')

-- Runtime caches, keyed by unit id: reset() clears them all when the mod
-- stops, forget() one unit's when it becomes a slave or stops being one.
local equip_cd          = {}
local equip_attempted   = {}

-- Called by slavery.stop().
function reset()
    equip_cd = {}
    equip_attempted = {}
end

-- Called by feelings.clear_slave_runtime_mood().
function forget(uid)
    equip_cd[uid] = nil
    equip_attempted[uid] = nil
end

-- Ticks until a slave's next equip pass (EQUIP_COOLDOWN, or EQUIP_UNARMED_CD
-- while nothing it wants has been found), and how long an item already queued
-- for a slave is passed over before it may be queued again.
local EQUIP_COOLDOWN        = 2400
local EQUIP_UNARMED_CD      = 600
local EQUIP_ITEM_RETRY_TTL  = 7200

local EQUIP_SKIP_JOBS = {}
for _, name in ipairs({
    'PickupEquipment', 'Dig', 'CarveTrack', 'FellTree', 'Hunt',
    'Rest', 'RecoverWounded', 'Sleep', 'TrainWarAnimal', 'TrainHuntingAnimal',
}) do
    if df.job_type[name] ~= nil then
        EQUIP_SKIP_JOBS[df.job_type[name]] = true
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

local function item_free_for_slave(it, upos, claimed, tried, now, prefer_high_qual)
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
    -- Slaves prefer mundane gear first; work beasts (Trolls/Ogres) take higher quality.
    local q_term = prefer_high_qual and ((10 - qual) * 1000000) or (qual * 1000000)
    return q_term + dist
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

local function is_two_handed_for(it, u_size)
    local st = it and it.subtype
    if not st then return false end
    local ok_th, th = pcall(function() return st.two_handed end)
    return ok_th and type(th) == 'number' and th > u_size
end

local function find_slave_weapon(u, upos, claimed, tried, now)
    local u_size = u.body.size_info.size_cur
    if u_size <= 0 then u_size = 6000 end
    local is_beast = slavery.is_work_beast(u)
    local mining_sk = df.job_skill.MINING
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.WEAPON) do
        local score = item_free_for_slave(it, upos, claimed, tried, now, is_beast)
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
                    -- Big work beasts prefer heavy two-handed weapons (mauls, great axes, etc.).
                    if is_beast and u_size >= 15000 then
                        local ok_th, th = pcall(function() return st.two_handed end)
                        if ok_th and type(th) == 'number' and th > 10000 then
                            score = score - 50000000
                        end
                    end
                    if not best_score or score < best_score then
                        best, best_score = it, score
                    end
                end
            end
        end
    end
    return best
end

local function find_slave_shield(u, upos, claimed, tried, now)
    local is_beast = slavery.is_work_beast(u)
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.SHIELD) do
        local score = item_free_for_slave(it, upos, claimed, tried, now, is_beast)
        if score and (not best_score or score < best_score) then
            best, best_score = it, score
        end
    end
    return best
end

-- TORCHLIGHT LANTERNS (2026-12-18): Torchlight's lanterns are PANTS items
-- (ITEM_PANTS_TORCHLIGHT_LANTERN and every coloured one) that hang from the
-- belt, so size means nothing for them. Without this, a goblin-made lantern
-- (adult size 60k) never fit a troll (250k), and a troll's uniform lantern
-- was never queued. Matched by id prefix, so Torchlight need not be installed.
local TORCHLIGHT_LANTERN_PREFIX = 'ITEM_PANTS_TORCHLIGHT_LANTERN'
local function is_torchlight_lantern(it)
    if not it or it:getType() ~= df.item_type.PANTS then return false end
    local st = it.subtype
    return st ~= nil and st.id:sub(1, #TORCHLIGHT_LANTERN_PREFIX) == TORCHLIGHT_LANTERN_PREFIX
end

-- Matches DF's species armor sizing (strict 6:7 adultsize ratio: 60k Goblin/Elf/Dwarf
-- armors fit each other, while 70k Human requires Human-sized armor).
-- Torchlight lanterns fit everyone (above).
local function armor_fits_unit(it, u)
    if not it or not u then return false end
    if is_torchlight_lantern(it) then return true end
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
    local is_beast = slavery.is_work_beast(u)
    local best, best_score
    for _, it in ipairs(df.global.world.items.other.ARMOR) do
        local score = item_free_for_slave(it, upos, claimed, tried, now, is_beast)
        local mat_ok = is_leather_material(it) or (is_beast and is_metal_material(it))
        if score and mat_ok and is_combat_armor_item(it)
            and armor_fits_unit(it, u) then
            if is_beast and is_metal_material(it) then
                score = score - 50000000
            end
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
    -- A lantern is sized for its wearer before DF's pickup job sees it, so
    -- DF's own size check passes too. maker_race is the field DFHack's
    -- resize-armor changes; the lantern keeps that size until whoever takes
    -- it next is queued for it and it is resized again.
    local lantern = df.item.find(item_id)
    if is_torchlight_lantern(lantern) and lantern.maker_race ~= u.race then
        lantern.maker_race = u.race
    end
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
        return slavery.state.war_uniform_id ~= nil and slavery.state.war_uniform_id or -1
    elseif role == 'hunter' or role == df.profession.TRAINED_HUNTER then
        return slavery.state.hunter_uniform_id ~= nil and slavery.state.hunter_uniform_id or -1
    elseif role == 'work' then
        return slavery.state.work_uniform_id ~= nil and slavery.state.work_uniform_id or -1
    elseif role == 'beast_war' then
        return slavery.state.beast_war_uniform_id ~= nil and slavery.state.beast_war_uniform_id or -1
    elseif role == 'beast_work' then
        return slavery.state.beast_work_uniform_id ~= nil and slavery.state.beast_work_uniform_id or -1
    end
    return -1
end

function set_role_uniform(role, unif_id)
    local val = tonumber(unif_id)
    if val == nil then val = -1 end
    if role == 'war' or role == df.profession.TRAINED_WAR then
        slavery.state.war_uniform_id = val
    elseif role == 'hunter' or role == df.profession.TRAINED_HUNTER then
        slavery.state.hunter_uniform_id = val
    elseif role == 'work' then
        -- Work slaves have no Unarmed choice: they never carry combat gear.
        slavery.state.work_uniform_id = (val >= 0) and val or -1
    elseif role == 'beast_war' then
        slavery.state.beast_war_uniform_id = val
    elseif role == 'beast_work' then
        slavery.state.beast_work_uniform_id = (val >= 0) and val or -1
    else
        return false
    end
    equip_cd = {}
    slavery.save()
    return true
end

function get_slave_uniform_override(u)
    if not u then return nil end
    return slavery.state.slave_uniforms[tostring(u.id)]
end

function set_slave_uniform_override(u, unif_id)
    if not u then return false end
    local key = tostring(u.id)
    if unif_id == nil then
        slavery.state.slave_uniforms[key] = nil
    else
        local val = tonumber(unif_id)
        slavery.state.slave_uniforms[key] = (val ~= nil) and val or -1
    end
    equip_cd[u.id] = 0
    slavery.save()
    return true
end

function effective_slave_uniform(u)
    if not u then return -1 end
    local ov = slavery.state.slave_uniforms[tostring(u.id)]
    if ov ~= nil then return ov end
    if slavery.is_work_beast(u) then
        if u.profession == df.profession.TRAINED_WAR
            or u.profession == df.profession.TRAINED_HUNTER then
            return slavery.state.beast_war_uniform_id ~= nil and slavery.state.beast_war_uniform_id or -1
        end
        return slavery.state.beast_work_uniform_id ~= nil and slavery.state.beast_work_uniform_id or -1
    end
    if u.profession == df.profession.TRAINED_WAR then
        return slavery.state.war_uniform_id ~= nil and slavery.state.war_uniform_id or -1
    elseif u.profession == df.profession.TRAINED_HUNTER then
        return slavery.state.hunter_uniform_id ~= nil and slavery.state.hunter_uniform_id or -1
    end
    return slavery.state.work_uniform_id ~= nil and slavery.state.work_uniform_id or -1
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

local function is_mining_pick_item(it)
    if not it or it:getType() ~= df.item_type.WEAPON then return false end
    local st = it.subtype
    if not st then return false end
    local ok_m, sm = pcall(function() return st.skill_melee end)
    if ok_m and sm == df.job_skill.MINING then return true end
    local ok_id, id = pcall(function() return st.id end)
    return ok_id and id ~= nil and id:upper():find('PICK', 1, true) ~= nil
end

local function unit_has_labor_or_paused(u, labor_idx)
    if not u or labor_idx == nil then return false end
    if u.status and u.status.labors and u.status.labors[labor_idx] then
        return true
    end
    local key = tostring(u.id)
    for _, tbl in ipairs({ slavery.state.training_labors, slavery.state.deployed_labors }) do
        local saved = tbl and tbl[key]
        if saved then
            for _, idx in ipairs(saved) do
                if idx == labor_idx then return true end
            end
        end
    end
    return false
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
        -- Don't let a carried mining pick satisfy a generic melee weapon slot.
        if (want_sub == nil or want_sub < 0) and is_mining_pick_item(it) then return false end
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
    local keep_pick = unit_has_labor_or_paused(u, df.unit_labor.MINE)
    local drop_ids = {}
    local in_inv = {}
    for _, inv in ipairs(u.inventory) do
        local it = inv.item
        in_inv[it.id] = true
        local t = it:getType()
        local is_combat_item = false
        if t == df.item_type.WEAPON then
            is_combat_item = not (keep_ranged and is_ranged_weapon_item(it))
                and not (keep_pick and is_mining_pick_item(it))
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
    local is_beast = slavery.is_work_beast(u)
    local mining_sk = df.job_skill.MINING
    local is_worn = WORN_ARMOR_TYPES[slot.item_type]
    local explicit_sub = (entry.item_subtype ~= nil and entry.item_subtype >= 0)

    local best, best_score
    for _, it in ipairs(list_other) do
        local score = item_free_for_slave(it, upos, claimed, tried, now, is_beast)
        if score then
            local ok = true
            if slot.item_type == df.item_type.WEAPON then
                local ranged = is_ranged_weapon_item(it)
                if is_training_weapon(it) then
                    ok = false
                elseif ranged then
                    if not entry.ic_ranged and not explicit_sub then
                        ok = false
                    end
                else
                    local st = it.subtype
                    local ok_m, sm = pcall(function() return st and st.skill_melee end)
                    local ok_id, id = pcall(function() return st and st.id end)
                    local up = (ok_id and id) and id:upper() or ''
                    -- Allow picks (e.g. Great Pick) only when explicitly specified in the uniform.
                    local is_pick = (not explicit_sub)
                        and ((ok_m and sm == mining_sk) or up:find('PICK', 1, true) ~= nil)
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

-- worn_only (work slaves, header: WORK SLAVES): the uniform's weapon and
-- shield entries are skipped, and the slave's own weapons and shields are
-- never dropped (its pick or axe is a weapon item).
local function equip_from_df_uniform(u, un, now, claimed_cache, worn_only)
    local is_ranged = u.status.labors[df.unit_labor.HUNT] and true or false
    local exact_mat = true
    pcall(function() exact_mat = un.flags.exact_matches == true end)

    local entries_by_slot = {}
    local total_wanted = 0
    for _, slot in ipairs(UNIFORM_SLOTS) do
        local arr = {}
        if not (worn_only and (slot.item_type == df.item_type.WEAPON
                or slot.item_type == df.item_type.SHIELD)) then
            arr = read_uniform_entries(un, slot)
        end
        entries_by_slot[slot.key] = arr
        total_wanted = total_wanted + #arr
    end

    -- Drop combat gear that doesn't match the selected uniform (never touching
    -- civilian clothes or HUNT-managed bows/quivers/ammo).
    drop_unwanted_combat_gear(u, function(it)
        local t = it:getType()
        if worn_only and (t == df.item_type.WEAPON or t == df.item_type.SHIELD) then
            return true
        end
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

-- A work slave (header: WORK SLAVES): only a chosen DF uniform does anything,
-- and only its clothing and armor; Default (-1, or Unarmed left over from a
-- combat role) leaves the slave to DF's own clothing.
local function equip_work_slave(u, now, claimed_cache)
    -- Babies and children do no work and wear no uniform.
    if u.profession == df.profession.BABY or u.profession == df.profession.CHILD then
        return claimed_cache
    end
    if u.flags1.caged or u.flags1.chained or slavery.is_unconscious(u) then return claimed_cache end
    local ux, uy, uz = dfhack.units.getPosition(u)
    if prune_stale_pickups(u, ux and xyz2pos(ux, uy, uz) or nil) then
        equip_cd[u.id] = 0
    end
    if now < (equip_cd[u.id] or 0) then return claimed_cache end
    if u.health and u.health.flags and u.health.flags.should_not_move then
        return claimed_cache
    end
    local j = u.job.current_job
    if j and EQUIP_SKIP_JOBS[j.job_type] then return claimed_cache end
    local un = find_df_uniform(effective_slave_uniform(u))
    if not un then
        equip_cd[u.id] = now + EQUIP_COOLDOWN
        return claimed_cache
    end
    return equip_from_df_uniform(u, un, now, claimed_cache, true)
end

-- Called by poll() for every EQUIPS slave and work beast: war and hunting
-- units get combat gear, the rest go to equip_work_slave() above.
function equip_combat_slave(u, now, claimed_cache)
    if not slavery.caste_flag(u, 'EQUIPS') then return claimed_cache end
    if u.profession ~= df.profession.TRAINED_WAR
        and u.profession ~= df.profession.TRAINED_HUNTER then
        return equip_work_slave(u, now, claimed_cache)
    end
    if u.flags1.caged or u.flags1.chained or slavery.is_unconscious(u) then return claimed_cache end
    -- Do not touch uniforms while a training session has cur_uniform locked
    -- to REGULAR/TRAINING/TRAINING_RANGED (training.lua header).
    if training.is_training(u) or (u.uniform and u.uniform.cur_uniform ~= 0) then
        return claimed_cache
    end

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

    local u_size = u.body.size_info.size_cur
    if u_size <= 0 then u_size = 6000 end
    local tried = equip_attempted[u.id]
    local has_wep, has_shd, has_arm, has_2h = false, false, false, false
    local is_ranged = u.status.labors[df.unit_labor.HUNT] and true or false
    local function note_gear_item(it)
        local t = it:getType()
        if t == df.item_type.WEAPON and not is_training_weapon(it) and not is_mining_pick_item(it) then
            has_wep = true
            if is_ranged_weapon_item(it) then is_ranged = true end
            if is_two_handed_for(it, u_size) then has_2h = true end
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
        if w then
            picks[#picks + 1] = w
            if is_two_handed_for(w, u_size) then has_2h = true end
        end
    end
    if not has_shd and not has_2h then
        local s = find_slave_shield(u, upos, claimed_cache, tried, now)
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
