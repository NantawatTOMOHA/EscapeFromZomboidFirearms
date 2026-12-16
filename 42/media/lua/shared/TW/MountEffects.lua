-- Tarkov 1.x weapon-mounting and bipod gameplay effects, compatibility rules and HUD hint state.
-- Reads only the shared contract (TW/Mount), shared options (TW/MountOptions) and generated 1.x data (TW/Data/MountEffects).
-- Effects are transient and recomputed from base values on every query; weapon item stats are never mutated or stacked.

local Mount = require('TW/Mount')
local Options = require('TW/MountOptions')
local Data = require('TW/Data/MountEffects')
local R = require('TW/Runtime')
local okAnim, AnimOptOut = pcall(require, 'TW/AnimOptOut')
if not okAnim or type(AnimOptOut) ~= 'table' then AnimOptOut = nil end

local M = rawget(_G, 'TWMountEffects') or {}
TWMountEffects = M

M.Data = Data
M.Options = Options
M.Mount = Mount

-- Optional QA / offline test fixtures used ONLY when TWMount.state(player) returns nil (stub mode).
M.fixtures = M.fixtures or setmetatable({}, {__mode = 'k'})
M.globalFixture = nil

local function callBool(obj, method, ...)
    if not obj or type(obj[method]) ~= 'function' then return false end
    local ok, val = pcall(obj[method], obj, ...)
    return ok and val == true
end

local function callVal(obj, method, ...)
    if not obj or type(obj[method]) ~= 'function' then return nil end
    local ok, val = pcall(obj[method], obj, ...)
    if ok then return val end
    return nil
end

function M.setFixture(player, state, can, canReason)
    local entry = {state = state, can = can, canReason = canReason}
    if player ~= nil then
        M.fixtures[player] = entry
    else
        M.globalFixture = entry
    end
end

function M.clearFixture(player)
    if player ~= nil then
        M.fixtures[player] = nil
    else
        M.globalFixture = nil
    end
end

function M.clearFixtures()
    M.fixtures = setmetatable({}, {__mode = 'k'})
    M.globalFixture = nil
end

function M.rawState(player)
    if Mount and type(Mount.state) == 'function' then
        local ok, st = pcall(Mount.state, player)
        if ok and type(st) == 'table' then return st end
    end
    local fx = (player ~= nil and M.fixtures[player]) or M.globalFixture
    return fx and fx.state or nil
end

function M.rawCan(player, hintScene)
    if Mount and type(Mount.can) == 'function' then
        local ok, cand, why = pcall(Mount.can, player, false, hintScene)
        if ok and type(cand) == 'table' then return cand, nil end
        local fx = (player ~= nil and M.fixtures[player]) or M.globalFixture
        if fx and fx.can ~= nil then return fx.can, fx.canReason end
        return nil, ok and why or 'unavailable'
    end
    local fx = (player ~= nil and M.fixtures[player]) or M.globalFixture
    if fx and fx.can ~= nil then return fx.can, fx.canReason end
    return nil, 'unavailable'
end

-- Read-only check whether a foreign weapon uses Gunworks (SWMG) bipod mechanics.
function M.isGunworksBipodWeapon(gun)
    -- Gunworks calls HandWeapon-only methods before checking registration.
    -- Reject held food, devices and melee items before entering those helpers.
    if not gun or not instanceof(gun, 'HandWeapon') or not gun:isRanged() then return false end
    local okSys, bipodSys = pcall(require, 'WeaponSystems/Utils/BipodSystem')
    if okSys and type(bipodSys) == 'table' and type(bipodSys.IsRegisterBipodDeployed) == 'function' then
        local ok, res = pcall(bipodSys.IsRegisterBipodDeployed, gun)
        if ok and res == true then return true end
    end
    local okFold, foldSys = pcall(require, 'WeaponSystems/Utils/FoldingBipod')
    if okFold and type(foldSys) == 'table' and type(foldSys.HasFoldableBipod) == 'function' then
        local ok, res = pcall(foldSys.HasFoldableBipod, gun)
        if ok and res == true then return true end
    end
    return false
end

function M.weaponKey(gun)
    if not gun or type(R) ~= 'table' or type(R.key) ~= 'function' then return nil end
    local ok, key = pcall(R.key, gun)
    return ok and type(key) == 'string' and key or nil
end

function M.allowedForWeapon(gun)
    if not gun then return false, 'no_weapon', nil end
    local key = M.weaponKey(gun)
    if not key then
        return false, 'foreign_weapon', nil
    end
    if Data.mountable[key] ~= true then
        return false, 'unmountable_weapon', key
    end
    return true, nil, key
end

local function compareBipodPath(a, b) return a.path < b.path end
local bipodsMemo = setmetatable({}, {__mode = 'k'})

function M.installedBipods(gun)
    if not gun or type(R) ~= 'table' then return {} end
    local reader = R.viewTree or R.tree
    if type(reader) ~= 'function' then return {} end
    local ok, tree = pcall(reader, gun)
    if not ok or type(tree) ~= 'table' then return {} end
    local cached = bipodsMemo[gun]
    if cached and cached.tree == tree then return cached.out end
    local out = {}
    for path, tpl in pairs(tree) do
        local row = Data.bipods[tpl]
        if row then
            out[#out + 1] = {path = tostring(path), tpl = tpl, data = row}
        end
    end
    if #out > 1 then table.sort(out, compareBipodPath) end
    bipodsMemo[gun] = {tree = tree, out = out}
    return out
end

function M.installedBipod(gun, preferredTpl)
    local list = M.installedBipods(gun)
    if #list == 0 then return nil, nil, nil end
    if type(preferredTpl) == 'string' and preferredTpl ~= '' then
        for i = 1, #list do
            if list[i].tpl == preferredTpl then
                return list[i].path, list[i].tpl, list[i].data
            end
        end
    end
    return list[1].path, list[1].tpl, list[1].data
end

local function advMoveFacts(player)
    local adv = rawget(_G, 'TWAdvMove')
    if type(adv) == 'table' and type(adv.active) == 'function' then
        local okA, isAct = pcall(adv.active)
        if okA and isAct == false then
            return nil
        end
        if okA and isAct == true and type(adv.facts) == 'function' then
            local okF, facts = pcall(adv.facts, player)
            if okF and type(facts) == 'table' then
                return facts
            end
        end
    end
    -- Direct variable fallback when player carries VPAM animation variables in shared/server or test contexts.
    if player and type(player.getVariableBoolean) == 'function' then
        local vpamProne = callBool(player, 'getVariableBoolean', 'VPAM_Prone')
        local vpamRise = callBool(player, 'getVariableBoolean', 'VPAM_ProneRise')
        local vpamRoll = callBool(player, 'getVariableBoolean', 'VPAM_RollToBack')
            or callBool(player, 'getVariableBoolean', 'VPAM_RollToFront')
            or callBool(player, 'getVariableBoolean', 'VPAM_SideRollLeft')
            or callBool(player, 'getVariableBoolean', 'VPAM_SideRollRight')
        local vpamVault = callBool(player, 'getVariableBoolean', 'VPAM_WindowVault')
            or callBool(player, 'getVariableBoolean', 'VPAM_WindowVaultSprint')
        local climbStr = callVal(player, 'getVariableString', 'VPAM_Climb')
        local vpamClimb = type(climbStr) == 'string' and climbStr ~= ''
        if vpamProne or vpamRise or vpamRoll or vpamVault or vpamClimb then
            local anyProne = vpamProne or vpamRise
            return {
                active = true,
                climb = vpamClimb,
                vault = vpamVault,
                prone = anyProne,
                steadyProne = vpamProne and not (vpamRise or vpamRoll),
            }
        end
    end
    return nil
end

function M.isProne(player)
    if not player then return false end
    if callBool(player, 'isProne') then return true end
    local facts = advMoveFacts(player)
    if facts and facts.steadyProne == true then return true end
    return false
end

function M.poseName(player)
    if M.isProne(player) then return 'prone' end
    if callBool(player, 'isSneaking') then return 'crouch' end
    return 'stand'
end

function M.compatStatus(player, gun)
    gun = gun or callVal(player, 'getPrimaryHandItem')
    local okW, whyW, key = M.allowedForWeapon(gun)
    if not okW then
        return {
            allowed = false,
            recoilAllowed = false,
            reason = whyW,
            weaponKey = key,
            gunworksBipod = whyW == 'foreign_weapon' and M.isGunworksBipodWeapon(gun) or false,
            prone = false,
        }
    end
    if not player then
        return {allowed = false, recoilAllowed = false, reason = 'no_player', weaponKey = key, prone = false}
    end
    if callBool(player, 'isDead') then
        return {allowed = false, recoilAllowed = false, reason = 'dead', weaponKey = key, prone = false}
    end
    if callVal(player, 'getVehicle') ~= nil then
        return {allowed = false, recoilAllowed = false, reason = 'vehicle', weaponKey = key, prone = false}
    end

    local facts = advMoveFacts(player)
    if facts and facts.active then
        if facts.climb or facts.vault or (facts.prone and not facts.steadyProne) then
            return {
                allowed = false,
                recoilAllowed = false,
                reason = 'advmove_transition',
                weaponKey = key,
                prone = false,
            }
        end
    end

    local recoilAllowed = true
    local recoilReason = nil
    local vp = rawget(_G, 'TWViewpoint')
    if type(vp) == 'table' then
        local okStt, hasStt = pcall(vp.stt)
        local okGive, giveStt = pcall(vp.giveToStt)
        if okStt and hasStt == true and okGive and giveStt == true then
            recoilAllowed = false
            recoilReason = 'stt_owned'
        elseif type(vp.enabled) == 'function' then
            local zb = rawget(_G, 'TWZB')
            if type(zb) == 'table' and type(zb.vpViewActive) == 'function' then
                local okVp, vpOn = pcall(vp.enabled)
                if okVp and vpOn == false then
                    recoilAllowed = false
                    recoilReason = 'viewpoint_disabled'
                end
            end
        end
    end
    if recoilAllowed and AnimOptOut and type(AnimOptOut.view) == 'function' then
        local view = AnimOptOut.view()
        if (view == 1 and AnimOptOut.first == true) or (view == 2 and AnimOptOut.third == true) then
            recoilAllowed = false
            recoilReason = 'anim_opt_out'
        end
    end

    return {
        allowed = true,
        recoilAllowed = recoilAllowed,
        recoilReason = recoilReason,
        reason = nil,
        weaponKey = key,
        prone = callBool(player, 'isProne') or (facts ~= nil and facts.steadyProne == true),
    }
end

function M.isVerticalNormal(normal)
    if type(normal) ~= 'table' then return false end
    local nz = tonumber(normal.z)
    if nz == nil then nz = tonumber(normal[3]) end
    if nz == nil then return false end
    return math.abs(nz) < Data.globals.verticalNormalDot
end

local function neutralResult(key, pose, prone, bipodPath, bipodTpl, bipodRow, reason)
    local poseDrain = Data.globals.poseDrain[pose] or 1.0
    return {
        active = false,
        support = 'none',
        recoilSupportArg = '',
        recoilMultiplier = 1.0,
        returnSpeedMultiplier = 1.0,
        cameraSnapMultiplier = 1.0,
        swayMultiplier = 1.0,
        aimDrainMultiplier = 1.0,
        poseDrainMultiplier = poseDrain,
        combinedAimDrainMultiplier = poseDrain,
        outOfBreathMultiplier = 1.0,
        panicSwayMultiplier = 1.0,
        breathSuppressedAboveExhaustion = false,
        hipInaccuracyOnShot = true,
        ergonomicsSkillBonus = 0,
        bipodStaticErgonomics = bipodRow and bipodRow.ergonomics or 0,
        bipodPath = bipodPath,
        bipodTpl = bipodTpl,
        prone = prone == true,
        pose = pose,
        weaponKey = key,
        reason = reason or 'free',
    }
end

-- Pure resolver: computes all transient multipliers strictly from base Tarkov 1.x data.
function M.resolve(player, gun)
    gun = gun or callVal(player, 'getPrimaryHandItem')
    local pose = M.poseName(player)
    local compat = M.compatStatus(player, gun)
    local key = compat.weaponKey
    local bPath, bTpl, bRow = nil, nil, nil
    if key then
        bPath, bTpl, bRow = M.installedBipod(gun, nil)
    end
    if not compat.allowed then
        return neutralResult(key, pose, compat.prone, bPath, bTpl, bRow, compat.reason)
    end

    local st = M.rawState(player)
    if type(st) ~= 'table' then
        return neutralResult(key, pose, compat.prone, bPath, bTpl, bRow, 'free')
    end
    if st.phase ~= 'mounted' then
        return neutralResult(key, pose, compat.prone, bPath, bTpl, bRow, 'phase_' .. tostring(st.phase or 'unknown'))
    end

    local mountOn = Options.enabled()
    local bipodsOn = Options.bipods()
    local vertical = M.isVerticalNormal(st.normal)
    local kind = st.kind
    local support = 'none'
    local selPath, selTpl, selRow = bPath, bTpl, bRow
    if st.bipod and st.bipod ~= bTpl then
        local p2, t2, r2 = M.installedBipod(gun, st.bipod)
        if r2 then selPath, selTpl, selRow = p2, t2, r2 end
    end

    if kind == 'surface' then
        if not mountOn then
            return neutralResult(key, pose, compat.prone, selPath, selTpl, selRow, 'mounting_disabled')
        end
        support = vertical and 'vertical' or 'horizontal'
    elseif kind == 'bipod_ground' then
        if not bipodsOn then
            return neutralResult(key, pose, compat.prone, selPath, selTpl, selRow, 'bipods_disabled')
        end
        if not selRow then
            return neutralResult(key, pose, compat.prone, nil, nil, nil, 'no_installed_bipod')
        end
        support = 'bipod'
    elseif kind == 'bipod_surface' then
        if bipodsOn and selRow and not vertical then
            support = 'bipod'
        elseif mountOn then
            support = vertical and 'vertical' or 'horizontal'
        else
            return neutralResult(key, pose, compat.prone, selPath, selTpl, selRow, bipodsOn and 'no_installed_bipod' or 'bipods_disabled')
        end
    else
        return neutralResult(key, pose, compat.prone, selPath, selTpl, selRow, 'unknown_kind')
    end

    local wprof = Data.weaponOverrides[key] or Data.rootDefault
    local poseDrain = Data.globals.poseDrain[pose] or 1.0
    local recoilMult, retSpeed, camSnap, swayMult, aimDrain, oobMult
    local recoilArg = support

    if support == 'bipod' then
        recoilMult = selRow.recoil
        retSpeed = selRow.returnSpeed
        camSnap = selRow.cameraSnap
        swayMult = Data.globals.swayFactor
        aimDrain = Data.globals.aimDrain.bipod
        oobMult = selRow.outOfBreath
    elseif support == 'vertical' then
        recoilMult = wprof.verticalRecoil
        retSpeed = wprof.returnSpeed
        camSnap = wprof.cameraSnap
        swayMult = 1.0
        aimDrain = Data.globals.aimDrain.vertical
        oobMult = wprof.verticalOutOfBreath
    else
        recoilMult = wprof.horizontalRecoil
        retSpeed = wprof.returnSpeed
        camSnap = wprof.cameraSnap
        swayMult = 1.0
        aimDrain = Data.globals.aimDrain.horizontal
        oobMult = wprof.horizontalOutOfBreath
    end

    if not compat.recoilAllowed then
        recoilArg = ''
    end

    return {
        active = true,
        support = support,
        recoilSupportArg = recoilArg,
        recoilReason = compat.recoilReason,
        recoilMultiplier = recoilMult,
        returnSpeedMultiplier = retSpeed,
        cameraSnapMultiplier = camSnap,
        swayMultiplier = swayMult,
        aimDrainMultiplier = aimDrain,
        poseDrainMultiplier = poseDrain,
        combinedAimDrainMultiplier = poseDrain * aimDrain,
        outOfBreathMultiplier = oobMult,
        panicSwayMultiplier = oobMult,
        breathSuppressedAboveExhaustion = true,
        hipInaccuracyOnShot = Data.globals.hipInaccuracyOnShot,
        ergonomicsSkillBonus = 0,
        bipodStaticErgonomics = selRow and selRow.ergonomics or 0,
        bipodPath = support == 'bipod' and selPath or bPath,
        bipodTpl = support == 'bipod' and selTpl or bTpl,
        prone = compat.prone == true,
        pose = pose,
        weaponKey = key,
        reason = 'mounted',
    }
end

function M.armStaminaSupport(player, gun)
    local st = M.rawState(player)
    if not st or st.phase ~= 'mounted' then return '' end
    local res = M.resolve(player, gun)
    if not res.active then return '' end
    if res.support == 'bipod' and res.bipodPath then
        return 'bipod:' .. res.bipodPath
    end
    return res.support
end

function M.panicSwayMultiplier(player, gun)
    local st = M.rawState(player)
    if not st or st.phase ~= 'mounted' then return 1.0 end
    local res = M.resolve(player, gun)
    return res.active and res.panicSwayMultiplier or 1.0
end

function M.hintFor(player, gun, hintScene)
    gun = gun or callVal(player, 'getPrimaryHandItem')
    local compat = M.compatStatus(player, gun)
    if not compat.allowed then return nil end
    local mountOn = Options.enabled()
    local bipodsOn = Options.bipods()
    if not mountOn and not bipodsOn then return nil end

    local st = M.rawState(player)
    if type(st) == 'table' then
        if st.phase == 'mounted' then
            local res = M.resolve(player, gun)
            if not res.active then return nil end
            if res.support == 'bipod' then
                return {mode = 'mounted', kind = 'bipod', key = 'IGUI_TW_MountedBipod', showKey = true}
            elseif res.support == 'vertical' then
                return {mode = 'mounted', kind = 'vertical', key = 'IGUI_TW_MountedVertical', showKey = true}
            end
            return {mode = 'mounted', kind = 'surface', key = 'IGUI_TW_MountedSurface', showKey = true}
        elseif st.phase == 'enter' then
            local _, _, bRow = M.installedBipod(gun, st.bipod)
            if (st.kind == 'bipod_ground' or st.kind == 'bipod_surface') and bipodsOn and bRow and not M.isVerticalNormal(st.normal) then
                return {mode = 'entering', kind = 'bipod', key = 'IGUI_TW_MountingBipod', showKey = false}
            elseif st.kind ~= 'bipod_ground' and mountOn then
                return {mode = 'entering', kind = 'surface', key = 'IGUI_TW_MountingSurface', showKey = false}
            end
            return nil
        end
        -- phase == 'exit': hide prompt during exit transition.
        return nil
    end

    local cand = M.rawCan(player, hintScene)
    if type(cand) ~= 'table' then return nil end
    local _, _, bRow = M.installedBipod(gun, cand.bipod)
    if cand.kind == 'bipod_ground' then
        if bipodsOn and bRow then
            return {mode = 'can', kind = 'bipod', key = 'IGUI_TW_MountHintBipod', showKey = true}
        end
        return nil
    elseif cand.kind == 'bipod_surface' then
        if bipodsOn and bRow and not M.isVerticalNormal(cand.normal) then
            return {mode = 'can', kind = 'bipod', key = 'IGUI_TW_MountHintBipod', showKey = true}
        elseif mountOn then
            return {mode = 'can', kind = 'surface', key = 'IGUI_TW_MountHintSurface', showKey = true}
        end
        return nil
    elseif cand.kind == 'surface' then
        if mountOn then
            return {mode = 'can', kind = 'surface', key = 'IGUI_TW_MountHintSurface', showKey = true}
        end
    end
    return nil
end

return M
