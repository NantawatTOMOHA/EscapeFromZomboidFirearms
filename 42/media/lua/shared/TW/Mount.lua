-- Shared weapon-mounting and bipod core:
--   * Tarkov 1.x PointDetectionSettings raycast grids in metric world space
--     (horizontal top surface, vertical wall/frame edge, prone bipod ground/edge)
--   * Weapon eligibility (IsMountable on 134/163 EFZ weapons; never touches SWMG/vanilla)
--   * Bipod detection (9 real Bipod parts in TW/Core.data.items + TWMountOptions.bipods())
--   * State machine (enter -> mounted -> exit -> nil) with Tarkov yaw/pitch clamping
--     and excess unmount thresholds, plus shared MP state storage for remote players.
--
-- State / candidate table shape returned by TWMount.state(player) and TWMount.can(player):
--   kind        : "surface" | "bipod_surface" | "bipod_ground"
--   point       : {x, y, z, [1]=x, [2]=y, [3]=z} world contact (x, y in PZ tiles as getX/getY;
--                 z in PZ world levels as getZ, i.e. floorZ + heightMetres / levelMetres)
--   normal      : {x, y, z, [1]=x, [2]=y, [3]=z} unit outward/support normal in the isotropic world frame
--   yaw         : number, degrees the weapon faces when mounted (0 = +X, 90 = +Y, as deg(getLookAngleRadians()))
--   yawLimits   : {min = number, max = number, [1] = min, [2] = max} degrees relative to yaw
--   pitchLimits : {min = number, max = number, [1] = min, [2] = max} degrees relative to horizontal (+up, -down)
--   height      : number, contact height above the square's floor in metres
--   phase       : "enter" | "mounted" | "exit"
--   u           : number in [0, 1], progress within "enter" (0 -> 1) or "exit" (0 -> 1); 1 when "mounted"
--   bipod       : string | nil, Tarkov template id of the active bipod part, nil for "surface"
--
-- Events via TWMount.on(name, fn):
--   "enter"   : fn(player, state)
--   "mounted" : fn(player, state)
--   "exit"    : fn(player, state, reason)
--   "blocked" : fn(player, reason)

local okWorld, W = pcall(require, 'TW/WorldObjects')
local okCore, C = pcall(require, 'TW/Core')
if not okCore then C = nil end
local okRuntime, R = pcall(require, 'TW/Runtime')
if not okRuntime then R = nil end
local okData, Data = pcall(require, 'TW/Data/Mounting')
if not okData or type(Data) ~= 'table' then
    Data = {
        pz = {
            modelScale = 0.578,
            propScale = 1.5,
            unitsPerMetre = 0.867,
            metresPerCell = 1.1534025374855825,
            levelHeight = 2.44949,
            metresPerLevel = 2.8252479815455596,
            surfaceUnitsPerLevel = 96,
            lowWallTop = 0.39,
            fenceLowTop = 0.34,
            fenceTallTop = 0.95,
            windowBottom = 0.31,
            windowTop = 0.81,
            doorTop = 0.86,
            solidTop = 0.92,
            standWeaponHeightMetres = 1.28,
            crouchWeaponHeightMetres = 0.85,
            proneBipodOriginHeightMetres = 0.22,
            vehicleCabinHalfFraction = 0.35,
            vehicleHoodFraction = 0.66,
        },
        movement = {
            approachTime = 0.5,
            minApproachTime = 0.2,
            maxApproachTime = 1.0,
            exitTime = 0.2,
            approachAngleModifier = 0.01,
            pitchLimitHorizontal = { -15.0, 15.0 },
            pitchLimitHorizontalBipod = { -20.0, 20.0 },
            pitchLimitVertical = { -15.0, 15.0 },
            maxVerticalMountAngle = 23.0,
            maxPitchLimitExcess = 10.0,
            maxYawLimitExcess = 25.0,
            tiltPositionOffset = 0.25,
            defaultLHandMarkerOffset = { 0.05, -0.18, 0.025 },
            moveExitDistSq = 0.008,
        },
        detection = {
            edgeDetectionDistance = 1.2,
            raycastDistance = 1.6,
            gridMinHeight = 0.81,
            gridMaxHeight = 1.4,
            verticalGridSize = 1.0,
            verticalGridStepsAmount = 20,
            horizontalGridSize = 0.5,
            horizontalGridStepsAmount = 15,
            horizontalGridFromTopOffset = 0.15,
            secondCheckVerticalGridOffset = 0.05,
            secondCheckVerticalDistance = 0.07,
            secondCheckVerticalGridSize = 0.05,
            secondCheckVerticalGridStepsAmount = 5,
            checkWallOffset = 0.1,
            checkHorizontalSecondaryOffset = 0.02,
            pointHorizontalMountOffset = 0.02,
            pointVerticalMountOffset = 0.05,
            proneCastDistance = 0.4,
            maxProneMountAngleDotDelta = 0.939,
            maxHorizontalMountAngleDotDelta = 0.707,
            maxVerticalMountAngleDotDelta = 0.707,
        },
        bipods = {},
        unmountable = {},
        positions = {},
    }
end
local okOptions, Options = pcall(require, 'TW/MountOptions')
if not okOptions or type(Options) ~= 'table' then
    Options = {
        enabled = function() return true end,
        bipods = function() return true end,
        auto = function() return false end,
    }
end

local okTargets, Targets = pcall(require, 'TW/GripTargets')
if not okTargets then Targets = nil end

local M = rawget(_G, 'TWMount') or {}
TWMount = M

M.VERSION = '1.0.0'
M.Data = Data
M.Options = Options

local VALID_EVENTS = {
    enter = true,
    mounted = true,
    exit = true,
    blocked = true,
}

M.listeners = M.listeners or {
    enter = {},
    mounted = {},
    exit = {},
    blocked = {},
}
M.states = M.states or setmetatable({}, { __mode = 'k' })
M.onlineStates = M.onlineStates or {}

local sqrt, abs, min, max, floor, ceil = math.sqrt, math.abs, math.min, math.max, math.floor, math.ceil
local sin, cos, atan, atan2 = math.sin, math.cos, math.atan, math.atan2
local pi = math.pi
local DEG = 180.0 / pi
local RAD = pi / 180.0
local EPS = 1e-6

local PZ = Data.pz
local MOV = Data.movement
local DET = Data.detection
local METRES_PER_CELL = PZ.metresPerCell
local METRES_PER_LEVEL = PZ.metresPerLevel

local function isFinite(v)
    return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function wrapRad(a)
    a = (a + pi) % (2.0 * pi)
    if a <= 0 then a = a + 2.0 * pi end
    return a - pi
end

local function wrapDeg(d)
    d = (d + 180.0) % 360.0
    if d <= 0 then d = d + 360.0 end
    return d - 180.0
end

local function makeVec3(x, y, z)
    return { x = x, y = y, z = z, [1] = x, [2] = y, [3] = z }
end

local function makeRange(lo, hi)
    return { min = lo, max = hi, [1] = lo, [2] = hi }
end

local function nowSeconds()
    if type(M.clockFn) == 'function' then
        local t = M.clockFn()
        if isFinite(t) then return t end
    end
    if type(getTimestampMs) == 'function' then
        local ok, ms = pcall(getTimestampMs)
        if ok and isFinite(ms) then return ms * 0.001 end
    end
    local zb = rawget(_G, 'TWZB')
    if type(zb) == 'table' and type(zb.nanoTime) == 'function' then
        local ok, ns = pcall(zb.nanoTime)
        if ok and isFinite(ns) then return ns * 1e-9 end
    end
    return os.clock()
end

local function boolVar(character, name)
    if not character or type(character.getVariableBoolean) ~= 'function' then return false end
    local ok, v = pcall(character.getVariableBoolean, character, name)
    return ok and v == true or false
end

local function textVar(character, name)
    if not character or type(character.getVariableString) ~= 'function' then return false end
    local ok, v = pcall(character.getVariableString, character, name)
    return ok and type(v) == 'string' and v ~= '' or false
end

local function isInstance(obj, className)
    if not obj then return false end
    if type(obj) == 'table' and obj.__class == className then return true end
    if type(instanceof) == 'function' then
        local ok, res = pcall(instanceof, obj, className)
        if ok and res then return true end
    end
    return false
end

local function propHasFlag(props, flagName)
    if not props then return false end
    if type(props.hasFlag) == 'function' then
        local ok, v = pcall(props.hasFlag, props, flagName)
        if ok then return v == true end
    end
    local isoFlags = rawget(_G, 'IsoFlagType')
    if isoFlags ~= nil then
        local flagEnum = isoFlags[flagName]
        if flagEnum == nil or type(props.has) ~= 'function' then return false end
        return props:has(flagEnum) == true
    end
    if type(props.has) == 'function' then
        local ok, v = pcall(props.has, props, flagName)
        if ok and v == true then return true end
    end
    return false
end

local function propString(props, key)
    if not props or type(props.get) ~= 'function' then return nil end
    local val = props:get(key)
    if val == nil or val == '' then return nil end
    return tostring(val)
end

local function propNumber(props, key)
    local s = propString(props, key)
    if not s then return nil end
    local n = tonumber(s)
    return isFinite(n) and n or nil
end

local function listSize(list)
    if not list then return 0 end
    if type(list.size) == 'function' then return list:size() end
    if type(list) == 'table' then return #list end
    return 0
end

local function listGet(list, idx0)
    if type(list.get) == 'function' then return list:get(idx0) end
    return list[idx0 + 1]
end

-- ---------------------------------------------------------------------------
-- Events (contract from def1f5cb24)
-- ---------------------------------------------------------------------------

function M.on(name, fn)
    assert(VALID_EVENTS[name], '[TW-MOUNT] unknown event: ' .. tostring(name))
    local t = type(fn)
    assert(t == 'function' or t == 'userdata' or t == 'table', '[TW-MOUNT] listener must be callable')
    local list = M.listeners[name]
    for i = 1, #list do
        if list[i] == fn then return fn end
    end
    list[#list + 1] = fn
    return fn
end

function M.off(name, fn)
    local list = M.listeners[name]
    if not list then return false end
    if fn == nil then
        local had = #list > 0
        for i = #list, 1, -1 do list[i] = nil end
        return had
    end
    for i = #list, 1, -1 do
        if list[i] == fn then
            table.remove(list, i)
            return true
        end
    end
    return false
end

function M.emit(name, ...)
    local list = M.listeners[name]
    if not list or #list == 0 then return end
    local copy = {}
    for i = 1, #list do copy[i] = list[i] end
    for i = 1, #copy do
        local fn = copy[i]
        if fn then pcall(fn, ...) end
    end
end

function M.keyLabel()
    local combo = rawget(_G, 'TWKeyCombo')
    if type(combo) == 'table' and type(combo.option) == 'function' and type(combo.textOf) == 'function' then
        local opt = combo.option('MountWeapon')
        if opt and (tonumber(opt.key) or 0) > 0 then
            local ok, text = pcall(combo.textOf, opt)
            if ok and type(text) == 'string' and text ~= '' and text ~= 'NONE' then
                return text
            end
        end
    end
    local api = rawget(_G, 'PZAPI')
    local dict = api and api.ModOptions and api.ModOptions.Dict
    if type(dict) == 'table' then
        for _, pageId in ipairs({ 'EscapeFromZomboidFirearmsControls', 'EscapeFromZomboidFirearms' }) do
            local page = dict[pageId]
            local opt = page and ((type(page.getOption) == 'function' and page:getOption('MountWeapon'))
                or (type(page.dict) == 'table' and page.dict.MountWeapon))
            if opt then
                local code = tonumber(opt.key) or (type(opt.getValue) == 'function' and tonumber(opt:getValue())) or 0
                if code > 0 and type(getKeyName) == 'function' then
                    local ok, label = pcall(getKeyName, code)
                    if ok and type(label) == 'string' and label ~= '' and label ~= 'NONE' then
                        return label
                    end
                end
            end
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- Stance, weapon, bipod, and player orientation
-- ---------------------------------------------------------------------------

-- Viewpoint Advanced Movement non-steady or back-lying prone animation variables:
-- state 1 (front steady prone) has VPAM_Prone == true and none of these active.
local PRONE_NON_STEADY_VARS = {
    'VPAM_ProneBack',
    'VPAM_ProneCrawl',
    'VPAM_ProneAimCrawl',
    'VPAM_CrawlBack',
    'VPAM_ProneRise',
    'VPAM_RollToBack',
    'VPAM_RollToFront',
    'VPAM_SideRollLeft',
    'VPAM_SideRollRight',
}

local function vpamMayExist()
    local adv = rawget(_G, 'TWAdvMove')
    if type(adv) == 'table' and type(adv.active) == 'function' then
        return adv.active() == true
    end
    return true
end

-- Returns 'stand', 'crouch', 'prone', 'transition', or 'blocked'.
function M.stance(player)
    if not player then return 'blocked' end
    if (player.isDead and player:isDead()) or (player.getVehicle and player:getVehicle() ~= nil) then
        return 'blocked'
    end
    local checkVpam = vpamMayExist()
    if boolVar(player, 'ClimbFenceStarted') or boolVar(player, 'ClimbWindowStarted') or boolVar(player, 'VaultOverStarted') then
        return 'transition'
    end
    if checkVpam and (textVar(player, 'VPAM_Climb') or boolVar(player, 'VPAM_WindowVault') or boolVar(player, 'VPAM_WindowVaultSprint')) then
        return 'transition'
    end
    if (player.isSitOnGround and player:isSitOnGround()) or (player.isSittingOnFurniture and player:isSittingOnFurniture()) then
        return 'blocked'
    end

    local hi = rawget(_G, 'HardshipInertia')
    if type(hi) == 'table' and type(player.getVariableString) == 'function' then
        local pose = player:getVariableString(hi.VAR or 'HIPose')
        if textVar(player, hi.DOWNVAR or 'HIDown') or textVar(player, hi.WALLVAR or 'HIWall')
            or textVar(player, hi.FENCEVAR or 'HIFence') then
            return 'transition'
        end
        if pose == 'prone' then
            if player.isPlayerMoving and player:isPlayerMoving() then return 'transition' end
            return 'prone'
        end
        if pose and pose ~= '' and pose ~= 'none' then return 'transition' end
    end

    -- Explicit numeric prone state hook for synthetic tests or external bridges (0 none, 1 front steady prone, >=2 transition/back).
    if type(player.vpamProneState) == 'number' then
        if player.vpamProneState == 1 then return 'prone' end
        if player.vpamProneState >= 2 then return 'transition' end
    end

    if checkVpam then
        local adv = rawget(_G, 'TWAdvMove')
        if type(adv) == 'table' and type(adv.facts) == 'function' then
            local ok, f = pcall(adv.facts, player)
            if ok and type(f) == 'table' and f.active then
                if f.climb or f.vault then return 'transition' end
                if f.prone then
                    if not f.steadyProne then return 'transition' end
                    for i = 1, #PRONE_NON_STEADY_VARS do
                        if boolVar(player, PRONE_NON_STEADY_VARS[i]) then return 'transition' end
                    end
                    if not boolVar(player, 'VPAM_Prone') then return 'transition' end
                    return 'prone'
                end
            end
        end

        if boolVar(player, 'VPAM_Prone') then
            for i = 1, #PRONE_NON_STEADY_VARS do
                if boolVar(player, PRONE_NON_STEADY_VARS[i]) then return 'transition' end
            end
            return 'prone'
        end
        for i = 1, #PRONE_NON_STEADY_VARS do
            if boolVar(player, PRONE_NON_STEADY_VARS[i]) then return 'transition' end
        end
    end

    if player.isOnFloor and player:isOnFloor() then
        return 'blocked'
    end
    if player.isSneaking and player:isSneaking() then
        return 'crouch'
    end
    return 'stand'
end

function M.isAiming(player)
    if not player then return false end
    local zb = rawget(_G, 'TWZB')
    if type(zb) == 'table' and type(zb.aimIntent) == 'function' and (not player.isLocalPlayer or player:isLocalPlayer()) then
        local ok, v = pcall(zb.aimIntent, player)
        if ok and type(v) == 'boolean' then return v end
    end
    if type(player.isAiming) == 'function' then
        return player:isAiming() == true
    end
    return false
end

function M.isLocalViewpoint(player)
    if not player or (player.isLocalPlayer and not player:isLocalPlayer()) then return false end
    local zb = rawget(_G, 'TWZB')
    if type(zb) ~= 'table' or type(zb.vpState) ~= 'function' then return false end
    local ok, st = pcall(zb.vpState)
    return ok and (st == 1 or st == 2)
end

function M.bodyYawRad(player)
    if not player then return 0.0 end
    if type(player.getForwardDirectionX) == 'function' and type(player.getForwardDirectionY) == 'function' then
        local fx, fy = player:getForwardDirectionX(), player:getForwardDirectionY()
        if isFinite(fx) and isFinite(fy) and (fx * fx + fy * fy > 1e-8) then
            return atan2(fy, fx)
        end
    end
    if type(player.getForwardDirection) == 'function' then
        local okD, dir = pcall(player.getForwardDirection, player)
        if okD and dir and type(dir.getX) == 'function' and type(dir.getY) == 'function' then
            local fx, fy = dir:getX(), dir:getY()
            if isFinite(fx) and isFinite(fy) and (fx * fx + fy * fy > 1e-8) then
                return atan2(fy, fx)
            end
        end
    end
    if type(player.getLookAngleRadians) == 'function' then
        local ok, y = pcall(player.getLookAngleRadians, player)
        if ok and isFinite(y) then return wrapRad(y) end
    end
    return 0.0
end

function M.bodyYawDeg(player)
    return wrapDeg(M.bodyYawRad(player) * DEG)
end

function M.lookYawRad(player)
    if not player then return 0.0 end
    if M.isLocalViewpoint(player) then
        local zb = rawget(_G, 'TWZB')
        if type(zb.vpLookYaw) == 'function' then
            local ok, y = pcall(zb.vpLookYaw)
            if ok and isFinite(y) then return wrapRad(y) end
        end
    end
    return M.bodyYawRad(player)
end

function M.lookYawDeg(player)
    return wrapDeg(M.lookYawRad(player) * DEG)
end

function M.lookPitchDeg(player)
    if not player then return 0.0 end
    if M.isLocalViewpoint(player) then
        local zb = rawget(_G, 'TWZB')
        if type(zb.vpLookPitch) == 'function' then
            local ok, p = pcall(zb.vpLookPitch)
            if ok and isFinite(p) then return p * DEG end
        end
    end
    if type(player.getCurrentVerticalAimAngle) == 'function' then
        local ok, p = pcall(player.getCurrentVerticalAimAngle, player)
        if ok and isFinite(p) then return p end
    end
    return 0.0
end

local bipodMemo = setmetatable({}, { __mode = 'k' })

function M.installedBipod(gun)
    if not gun or not R then return nil, nil, nil end
    local treeFn = R.viewTree or R.tree
    local tree = type(treeFn) == 'function' and treeFn(gun) or nil
    if type(tree) ~= 'table' then return nil, nil, nil end
    local cached = bipodMemo[gun]
    if cached and cached.tree == tree then
        return cached.tpl, cached.path, cached.def
    end
    local bestPath, bestTpl, bestDef = nil, nil, nil
    for path, tpl in pairs(tree) do
        local def = Data.bipods[tpl]
        if def and (bestPath == nil or tostring(path) < bestPath) then
            bestPath = tostring(path)
            bestTpl = tpl
            bestDef = def
        end
    end
    bipodMemo[gun] = { tree = tree, tpl = bestTpl, path = bestPath, def = bestDef }
    return bestTpl, bestPath, bestDef
end

-- Returns weapon info or nil, reason.
-- Strictly ignores non-EFZ weapons (vanilla, Gunworks SWMG, spent tubes) with reason 'not_efz'.
function M.weaponInfo(player, ignoreOptions)
    if not player then return nil, 'no_player' end
    local gun = type(player.getPrimaryHandItem) == 'function' and player:getPrimaryHandItem() or nil
    if not gun or not R or type(R.key) ~= 'function' then return nil, 'not_efz' end
    local key = R.key(gun)
    if not key then return nil, 'not_efz' end
    if C and C.data and C.data.weapons and not C.data.weapons[key] then return nil, 'not_efz' end
    local reference = C and C.referenceKey(key) or key
    if Data.unmountable[reference] then return nil, 'unmountable' end

    local mountOn = ignoreOptions and true or (Options.enabled() == true)
    local bipodOn = ignoreOptions and true or (Options.bipods() == true)
    if not mountOn and not bipodOn then
        return nil, 'disabled'
    end

    local bipodTpl, bipodPath, bipodDef = M.installedBipod(gun)
    local hasBipod = (bipodTpl ~= nil) and bipodOn
    if not mountOn and not hasBipod then
        return nil, 'disabled'
    end

    local treeFn = R and (R.viewTree or R.tree) or nil
    local tree = (type(treeFn) == 'function' and treeFn(gun)) or {}
    local pivotArm = nil
    if hasBipod and bipodPath and C and type(C.placement) == 'function' then
        local ok, place = pcall(C.placement, key, tree, bipodPath)
        if ok and place and place[2] and isFinite(place[2][4]) then
            pivotArm = abs(place[2][4]) / PZ.modelScale
        end
    end
    if not pivotArm and Data.positions[reference] then
        pivotArm = abs(Data.positions[reference][2])
    end
    if not pivotArm and Targets and type(Targets.forGun) == 'function' then
        local female = type(player.isFemale) == 'function' and player:isFemale() or false
        local ok, tgt = pcall(Targets.forGun, gun, female)
        if ok and tgt and tgt.left and isFinite(tgt.left[2]) then
            pivotArm = abs(tgt.left[2]) / PZ.modelScale + abs(MOV.defaultLHandMarkerOffset[2])
        end
    end
    pivotArm = clamp(pivotArm or 0.48, 0.25, 1.10)

    local itemId = nil
    if type(gun.getID) == 'function' then
        local ok, id = pcall(gun.getID, gun)
        if ok and isFinite(id) then itemId = id end
    end

    return {
        gun = gun,
        key = key,
        weaponId = itemId,
        mountEnabled = mountOn,
        bipod = hasBipod and bipodTpl or nil,
        hasBipod = hasBipod,
        bipodInstalled = bipodTpl ~= nil,
        bipodTpl = hasBipod and bipodTpl or nil,
        bipodPath = hasBipod and bipodPath or nil,
        bipodDef = hasBipod and bipodDef or nil,
        pivotArmMetres = pivotArm,
    }, nil
end

function M.horizontalYawHalfLimit(pivotArmMetres)
    local arm = clamp(pivotArmMetres or 0.48, 0.20, 1.20)
    return clamp(atan(0.55 / arm) * DEG, 36.0, 44.0)
end

-- ---------------------------------------------------------------------------
-- Posture: the aiming eye over the sight line resting on the contact
-- ---------------------------------------------------------------------------
-- Tarkov 0.16.9 (_EBF3._E004 after FindMountingPoint, and the mounted state's _E001 every update): a standing or
-- crouched mount sets the body's pose level from the contact, InverseLerp(GridMinHeight, GridMaxHeight,
-- contact - feet - MountingRotationCenter.z), and holds it there while mounted (pitch moves it inside PoseLimit) -
-- a top at the grid's upper end stands a crouched player up, so the eye looks along the sight over the top. A prone
-- mount keeps the pose level (it passes the current one and a zero PoseLimit); its ray starts at the prone grid
-- root, so the surface stays below the prone weapon. PZ has two postures instead of a pose level: the mount takes
-- the lowest posture, from the player's own upward, whose aiming eye is at or above the sight line resting on the
-- contact (contact height + the weapon's sight line above its contact node); with none, the mount is refused.
-- Eye heights above the feet: the highest eye the body really gives in each stance, from the skeleton, plus the game's
-- eye 11.53 cm above Bip01_Head (FpPose); model units / modelScale = metres. Standing: for a high mount the body
-- straightens up and the head leaves the stock, so the limit is the ordinary standing pose, Bip01_Head of the game's
-- Bob_Idle (0.8246 model units). Crouched: MountPose does not straighten a crouched body, so the limit is the crouched
-- aiming skeleton as the game poses it (neck 0.6265 in game) with the head upright on it
-- (Neck -> Head 0.0337, Bob's skeleton); a higher sight line stands the player up. Prone keeps its pose (Tarkov): the
-- prone aiming skeleton's neck (0.1456) with the head upright. Male and female play the same Bob clips on the same
-- skeleton (the female aiming pelvis in game, 0.5050, is Bob_Idle's). The mountheight QA case logs the live eye.
M.EYE_HEIGHT = M.EYE_HEIGHT or {
    male = { stand = 1.5419, crouch = 1.2575, prone = 0.4255 },
    female = { stand = 1.5419, crouch = 1.2575, prone = 0.4255 },
}
M.POSTURE_UP = M.POSTURE_UP or { prone = { 'prone' }, crouch = { 'crouch', 'stand' }, stand = { 'stand' } }

function M.eyeHeights(player)
    local female = player and type(player.isFemale) == 'function' and player:isFemale() == true
    return female and M.EYE_HEIGHT.female or M.EYE_HEIGHT.male
end

-- The weapon's sight line above its contact node in metres, from the assembly's geometry: the selected sight's camera
-- (TWSight.current, else the assembly's first sight channel) and TWMountPose.contactPoint for the mount kind, both in
-- the weapon's Prop1 space (+Z up, model units = metres * modelScale, as MountPose.java's contactHeightMm). nil when
-- the weapon has no sight or the pose module is not loaded; an actual contact-provider failure is an explicit error.
function M.sightAboveContact(player, winfo, kind)
    if not (C and winfo and winfo.key) or type(C.placement) ~= 'function' or type(C.mul) ~= 'function' then return nil end
    local key = winfo.key
    local treeFn = R and (R.viewTree or R.tree) or nil
    local tree = (type(treeFn) == 'function' and treeFn(winfo.gun)) or {}
    local MP = rawget(_G, 'TWMountPose')
    if type(MP) ~= 'table' or type(MP.contactPoint) ~= 'function' then return nil end
    local ok, contact = pcall(MP.contactPoint, key, tree, kind, winfo.bipodTpl)
    if not ok or type(contact) ~= 'table' or not isFinite(contact[3]) then
        return nil, 'contact_geometry_unavailable'
    end
    local frame, path = nil, nil
    local S = rawget(_G, 'TWSight')
    if player and type(S) == 'table' and type(S.current) == 'function' then
        local okView, view = pcall(S.current, player)
        if okView and type(view) == 'table' and type(view.frame) == 'table' then frame, path = view.frame, view.path end
    end
    if not frame and type(C.sights) == 'function' then
        local okSights, list = pcall(C.sights, tree, key)
        local ch = okSights and type(list) == 'table' and list[1] or nil
        if ch and type(ch.frame) == 'table' then frame, path = ch.frame, ch.path end
    end
    if not frame then return nil end
    local place = (path == nil or path == '') and C.identity or C.placement(key, tree, path)
    if not place then return nil, 'contact_geometry_unavailable' end
    local m = C.mul(place, frame)
    if type(C.renderMatrix) == 'function' then m = C.renderMatrix(key, m) end
    if type(m) ~= 'table' or type(m[3]) ~= 'table' or not isFinite(m[3][4]) then
        return nil, 'contact_geometry_unavailable'
    end
    return (m[3][4] - contact[3]) / PZ.modelScale
end

-- Completed unmounted WORLD_PZ rest height, never a neutral/look/carry fallback.
function M.weaponRestHeight(player, winfo, kind, stance)
    if M.states[player] then return nil, 'pose_contact_not_ready' end
    local gate = rawget(_G, 'TWDeviceGate')
    if type(gate) == 'table' and type(gate.weaponDrawn) == 'function' then
        local ok, drawn = pcall(gate.weaponDrawn, player)
        if not ok or drawn ~= true then return nil, 'pose_contact_not_ready' end
    end
    local MP = rawget(_G, 'TWMountPose')
    if type(MP) ~= 'table' or type(MP.naturalFrame) ~= 'function' or type(MP.contactPoint) ~= 'function' then
        return nil, 'pose_contact_not_ready'
    end
    local ok, frame = pcall(MP.naturalFrame, player, winfo.gun)
    if not ok or type(frame) ~= 'table' or frame.space ~= 'WORLD_PZ_UNLATCHED'
        or frame.unmountedAtCapture ~= true or frame.coverage ~= 'completed-main-pose' then
        return nil, 'pose_contact_not_ready'
    end
    if type(frame.stance) ~= 'string' or frame.stance == '' or (stance and frame.stance ~= stance)
        or not isFinite(frame.view) or frame.view < 0 or frame.view > 2
        or not isFinite(frame.producerWorldFrame) or not isFinite(frame.observedWorldFrame) then
        return nil, 'pose_contact_not_ready'
    end
    local age = frame.observedWorldFrame - frame.producerWorldFrame
    if age < 0 or age > 1 or not isFinite(frame.metresPerLevel) or frame.metresPerLevel <= 0 then
        return nil, 'pose_contact_not_ready'
    end
    for i = 1, 12 do if not isFinite(frame[i]) then return nil, 'pose_contact_not_ready' end end
    for axis = 4, 10, 3 do
        if frame[axis] * frame[axis] + frame[axis + 1] * frame[axis + 1] + frame[axis + 2] * frame[axis + 2] < 1e-14 then
            return nil, 'pose_contact_not_ready'
        end
    end
    local zb = rawget(_G, 'TWZB')
    if type(zb) == 'table' and type(zb.vpState) == 'function' then
        local okView, view = pcall(zb.vpState)
        if not okView or not isFinite(view) or frame.view ~= view then return nil, 'pose_contact_not_ready' end
    end
    local treeFn = R and (R.viewTree or R.tree) or nil
    local tree = (type(treeFn) == 'function' and treeFn(winfo.gun)) or {}
    local okContact, contact = pcall(MP.contactPoint, winfo.key, tree, kind or 'surface', winfo.bipodTpl)
    if not okContact or type(contact) ~= 'table'
        or not isFinite(contact[1]) or not isFinite(contact[2]) or not isFinite(contact[3]) then
        return nil, 'contact_geometry_unavailable'
    end
    local floorZ = floor(player:getZ() + 0.01)
    local aboveFloor = (frame[3] + contact[1] * frame[6] + contact[2] * frame[9] + contact[3] * frame[12] - floorZ)
        * frame.metresPerLevel
    if not isFinite(aboveFloor) then return nil, 'pose_contact_not_ready' end
    return aboveFloor, nil
end

-- Returns posture, nil, sightLine, eye; or nil, reason, sightLine, the stance eye.
function M.mountPosture(stance, contactHeight, sightAbove, eyes, geometryError)
    eyes = eyes or M.EYE_HEIGHT.male
    local order = M.POSTURE_UP[stance]
    local line = (tonumber(contactHeight) or 0.0) + max(0.0, tonumber(sightAbove) or 0.0)
    if not order or not isFinite(line) then return nil, 'stance', line, nil end
    if geometryError then return nil, geometryError, line, eyes[stance] end
    -- Standing uses a broader sight-line lower bound so MountBody/MountReach can adapt
    -- smoothly on low walls without forcing a crouch, while still rejecting knee-low ledges.
    local standLower = min(eyes.crouch or 1.25, PZ.standLowerSightMetres or 1.10)
    local lower = stance == 'stand' and standLower or (stance == 'crouch' and PZ.crouchWeaponHeightMetres or nil)
    if lower and line + 1e-4 < lower then return nil, 'support_too_low', line, eyes[stance] end
    for i = 1, #order do
        local eye = eyes[order[i]]
        if eye and line <= eye + 1e-4 then return order[i], nil, line, eye end
    end
    return nil, 'sight_above_eye', line, eyes[order[#order]]
end

local function settlePosture(player, cand, stance, winfo)
    -- One search may test horizontal and vertical supports. Resolve the assembly geometry
    -- once for that search, and only when the scene has produced a candidate.
    if not winfo.sightAbove then
        winfo.eyes = M.eyeHeights(player)
        local sight, why = M.sightAboveContact(player, winfo, 'surface')
        winfo.sightAbove = { surface = sight }
        winfo.sightErrors = { surface = why }
        if winfo.hasBipod then
            local bipodSight, bipodError = M.sightAboveContact(player, winfo, stance == 'prone' and 'bipod_ground' or 'bipod_surface')
            winfo.sightAbove.bipod = bipodSight
            winfo.sightErrors.bipod = bipodError
        end
    end
    local sights = winfo.sightAbove
    local errors = winfo.sightErrors
    local s = cand.kind == 'surface' and sights.surface or sights.bipod
    local geometryError = cand.kind == 'surface' and errors.surface or errors.bipod
    local posture, why, line, eye = M.mountPosture(stance, cand.height, s, winfo.eyes, geometryError)
    cand.sightAbove = s
    cand.sightLine = line
    cand.eyeHeight = eye
    if not posture then return nil, why end
    cand.posture = posture
    cand.raisedFrom = posture ~= stance and stance or nil
    return cand, nil
end

-- ---------------------------------------------------------------------------
-- Natural reach: the body that will be drawn on the support keeps the stock in the shoulder
-- ---------------------------------------------------------------------------
-- The eye over the sight line (M.mountPosture) is necessary, not sufficient: a support the planted body cannot bring
-- the stock to - too near, too far, to the side, too high or too low for the pose the player holds - would be drawn
-- with the stock at the ear or the chest, a broken waist or a lifted foot. The solver of the mounted pose answers
-- for the actual pose (MountReach.java, asked through TWMountPose.reach), the same in every view; nothing here
-- moves the player or picks another point. Without the pose layer (server, pose option off, prone and ground
-- bipods, which it does not carry as a whole body) the eye rule stands alone, as before.
local REACH_REFUSAL = {
    close = 'support_too_close',
    far = 'support_too_far',
    aside = 'support_off_axis',
    high = 'support_too_high',
    low = 'support_too_low',
    invalid = 'pose_contact_not_ready',
}

-- Where the weapon points when the mount begins, relative to the candidate's yaw, and how far the body turns for it.
local function reachEntry(player, cand)
    if not M.isLocalViewpoint(player) then return 0.0, 0.0 end
    local cur = wrapDeg(M.lookYawDeg(player) - cand.yaw)
    local entry = clamp(cur, cand.yawLimits[1], cand.yawLimits[2])
    return entry, entry - cur
end

local function askReach(player, cand, dYawDeg, pitchDeg, turnDeg)
    local MP = rawget(_G, 'TWMountPose')
    if type(MP) ~= 'table' or type(MP.reach) ~= 'function' then return nil, true end
    local ok, out = pcall(MP.reach, player, cand, cand.yaw + dYawDeg, pitchDeg, turnDeg)
    if not ok then return nil, false end
    return out, true
end

local function settleReach(player, cand, stance)
    -- A weapon that is not at the shoulder has no pose to answer for; posture transitions still answer reach.
    if not M.isAiming(player) then return cand, nil end
    local dYaw, turn = reachEntry(player, cand)
    local out, asked = askReach(player, cand, dYaw, 0.0, turn)
    if not asked then return nil, 'pose_contact_not_ready' end
    if type(out) ~= 'table' or out.state == nil or out.state == 'off' or out.state == 'upper' then return cand, nil end
    if out.state ~= 'whole' then return nil, 'pose_contact_not_ready' end
    cand.reach = out
    if out.verdict ~= 'ok' then return nil, REACH_REFUSAL[out.verdict] or 'pose_contact_not_ready' end
    return cand, nil
end

-- The look limits of a mount, narrowed to what the planted body follows with the stock in the shoulder: each old
-- limit stands when the body reaches it, else the nearest look towards it that it does reach. Never wider than the
-- old limits; the look the mount begins at is inside by settleReach.
local function naturalLimits(player, cand, yLo, yHi, pLo, pHi)
    if type(cand.reach) ~= 'table' or cand.reach.state ~= 'whole' then return yLo, yHi, pLo, pHi end
    local cur = wrapDeg(M.lookYawDeg(player) - cand.yaw)
    local entry = clamp(cur, yLo, yHi)
    local function reaches(dYaw, pitch)
        local out = askReach(player, cand, dYaw, pitch, dYaw - cur)
        return type(out) == 'table' and out.state == 'whole' and out.verdict == 'ok'
    end
    if not reaches(entry, 0.0) then return yLo, yHi, pLo, pHi end
    local function towards(from, limit, probe)
        if limit == from or probe(limit) then return limit end
        local good, bad = from, limit
        for _ = 1, 5 do
            local mid = (good + bad) * 0.5
            if probe(mid) then good = mid else bad = mid end
        end
        return good
    end
    local atEntry = function(pitch) return reaches(entry, pitch) end
    local level = function(dYaw) return reaches(dYaw, 0.0) end
    local nyLo, nyHi = towards(entry, yLo, level), towards(entry, yHi, level)
    local npLo, npHi = towards(0.0, min(pLo, 0.0), atEntry), towards(0.0, max(pHi, 0.0), atEntry)
    -- The corners of the look box: a turned and tilted weapon asks more of the body than either alone.
    -- Preserve horizontal yaw reach first by trimming extreme corner pitch when level yaw already reaches;
    -- otherwise bisect both together so all four corners remain strictly reachable.
    local function cornersReach(y0, y1, p0, p1)
        return reaches(y0, p0) and reaches(y0, p1) and reaches(y1, p0) and reaches(y1, p1)
    end
    if not cornersReach(nyLo, nyHi, npLo, npHi) then
        if cornersReach(nyLo, nyHi, npLo * 0.15, npHi * 0.15) then
            local lo, hi = 0.15, 1.0
            for _ = 1, 7 do
                local mid = (lo + hi) * 0.5
                if cornersReach(nyLo, nyHi, npLo * mid, npHi * mid) then lo = mid else hi = mid end
            end
            npLo, npHi = npLo * lo, npHi * lo
        else
            local lo, hi = 0.0, 1.0
            for _ = 1, 8 do
                local mid = (lo + hi) * 0.5
                local y0, y1 = entry + (nyLo - entry) * mid, entry + (nyHi - entry) * mid
                if cornersReach(y0, y1, npLo * mid, npHi * mid) then lo = mid else hi = mid end
            end
            nyLo, nyHi = entry + (nyLo - entry) * lo, entry + (nyHi - entry) * lo
            npLo, npHi = npLo * lo, npHi * lo
        end
    end
    return nyLo, nyHi, max(npLo, pLo), min(npHi, pHi)
end

-- ---------------------------------------------------------------------------
-- Metric World Geometry Collector & Raycaster
-- ---------------------------------------------------------------------------
-- Metric coordinates around (ox, oy, floorZ):
--   mx = (wx - ox) * METRES_PER_CELL     (+East)
--   my = (wy - oy) * METRES_PER_CELL     (+South)
--   mz = (wz - floorZ) * METRES_PER_LEVEL (+Up)

local function addMetricBox(out, x1, y1, z1, x2, y2, z2, surfaceKind, space, slopeNz)
    if x2 <= x1 + 1e-5 or y2 <= y1 + 1e-5 or z2 <= z1 + 1e-5 then return end
    out[#out + 1] = {
        lo = { x1, y1, z1 },
        hi = { x2, y2, z2 },
        surfaceKind = surfaceKind or 'surface',
        space = space,
        slopeNz = slopeNz,
    }
end

local function addTileBox(out, ox, oy, floorZ, wx1, wy1, wz1, wx2, wy2, wz2, surfaceKind)
    addMetricBox(
        out,
        (wx1 - ox) * METRES_PER_CELL,
        (wy1 - oy) * METRES_PER_CELL,
        (wz1 - floorZ) * METRES_PER_LEVEL,
        (wx2 - ox) * METRES_PER_CELL,
        (wy2 - oy) * METRES_PER_CELL,
        (wz2 - floorZ) * METRES_PER_LEVEL,
        surfaceKind
    )
end

local function addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, u1, u2, h1, h2, halfThickCells, surfaceKind)
    local n0 = #out
    local t = halfThickCells or 0.04
    if side == 'N' then
        addTileBox(out, ox, oy, floorZ, sx + u1, sy - t, sz + h1, sx + u2, sy + t, sz + h2, surfaceKind)
    elseif side == 'W' then
        addTileBox(out, ox, oy, floorZ, sx - t, sy + u1, sz + h1, sx + t, sy + u2, sz + h2, surfaceKind)
    elseif side == 'S' then
        addTileBox(out, ox, oy, floorZ, sx + u1, sy + 1.0 - t, sz + h1, sx + u2, sy + 1.0 + t, sz + h2, surfaceKind)
    elseif side == 'E' then
        addTileBox(out, ox, oy, floorZ, sx + 1.0 - t, sy + u1, sz + h1, sx + 1.0 + t, sy + u2, sz + h2, surfaceKind)
    end
    for i = n0 + 1, #out do
        out[i].edgeU1 = u1
        out[i].edgeU2 = u2
    end
end

local function objectLowerName(obj, props)
    local parts = {}
    if type(obj.getSprite) == 'function' then
        local ok, spr = pcall(obj.getSprite, obj)
        if ok and spr and type(spr.getName) == 'function' then
            local okN, sn = pcall(spr.getName, spr)
            if okN and sn then parts[#parts + 1] = tostring(sn):lower() end
        end
    end
    if type(obj.getName) == 'function' then
        local ok, n = pcall(obj.getName, obj)
        if ok and n then parts[#parts + 1] = tostring(n):lower() end
    end
    local cn = propString(props, 'CustomName')
    if cn then parts[#parts + 1] = cn:lower() end
    local gn = propString(props, 'GroupName')
    if gn then parts[#parts + 1] = gn:lower() end
    return table.concat(parts, ' ')
end

local function apertureInfo(obj)
    if isInstance(obj, 'IsoWindow') then
        return (obj:getNorth() and 'N' or 'W'), 'window'
    end
    if isInstance(obj, 'IsoDoor') then
        return (obj:getNorth() and 'N' or 'W'), 'door'
    end
    if isInstance(obj, 'IsoThumpable') then
        if obj.isDoor and obj:isDoor() then
            return (obj:getNorth() and 'N' or 'W'), 'door'
        end
        if obj.isWindowN and obj:isWindowN() then return 'N', 'window' end
        if obj.isWindowW and obj:isWindowW() then return 'W', 'window' end
        if obj.isDoorFrame and obj:isDoorFrame() then
            return (obj:getNorth() and 'N' or 'W'), 'door_frame'
        end
    end
    return nil, nil
end

-- ---------------------------------------------------------------------------
-- Drawn contact heights
-- ---------------------------------------------------------------------------
-- Fences, railings, low walls, sandbag walls, tall fences, wall edges, door leaves, window openings and
-- volumes without Surface/ItemHeight carry no PZ surface data. Their heights come from the tile's own sprite:
-- the opaque top over the edge it blocks, in the game's projection. A sprite frame is W x H (128 x 256 at 2x
-- textures); the square's north corner sits at (W/2, H - W/2), one level is 1.5 W px (192 px at 2x), and the
-- floor under column c of an edge is base(c) = H - W/2 + u(c) * W/4, u = 0 at the north corner and 1 at the
-- west (W edge) or east (N edge) corner. An edge has TOP_SEGMENTS segments; a segment's top is its highest
-- column top. tools/mount_tile_tops.py measures the vanilla catalogue from the game's texture packs into
-- TW/Data/MountTileTops; a sprite (or measurement) it lacks, as a modded tile, is measured once here from its
-- texture's mask (Mask = alpha > 0) with the same algorithm, or from its trim offsets without a mask.
local okTops, Tops = pcall(require, 'TW/Data/MountTileTops')
if not okTops or type(Tops) ~= 'table' or type(Tops.tiles) ~= 'table' then Tops = nil end
local TOP_SEGMENTS = Tops and Tops.segments or 16
local TOP_PX_PER_LEVEL = 192
local TOP_MIN_GAP = Tops and Tops.minGap or 6
local TOP_SURFACE_TOL = Tops and Tops.surfaceTol or 2
M.TileTops = Tops
M.TOP_SEGMENTS = TOP_SEGMENTS
M.tileTopCache = M.tileTopCache or {}

local decodedProfiles = {}
local function profileLevels(id)
    local p = decodedProfiles[id]
    if p then return p end
    local hex = Tops and Tops.profiles and Tops.profiles[id]
    if type(hex) ~= 'string' or #hex < 2 * TOP_SEGMENTS then return nil end
    p = {}
    for k = 1, TOP_SEGMENTS do
        p[k] = (tonumber(hex:sub(2 * k - 1, 2 * k), 16) or 0) / TOP_PX_PER_LEVEL
    end
    decodedProfiles[id] = p
    return p
end

local function spriteOf(obj)
    if not obj or type(obj.getSprite) ~= 'function' then return nil, nil end
    local ok, spr = pcall(obj.getSprite, obj)
    if not ok or not spr or type(spr.getName) ~= 'function' then return nil, spr end
    local okN, n = pcall(spr.getName, spr)
    if not okN or n == nil or n == '' then return nil, spr end
    return tostring(n), spr
end

local function tableEntry(name)
    if not Tops or not name then return nil end
    local tset, idx = name:match('^(.*)_(%d+)$')
    local group = Tops.tiles[tset or name]
    return group and group[tonumber(idx) or -1] or nil
end

local function spriteTexture(spr, name)
    local tex = nil
    if spr and type(spr.getTextureForCurrentFrame) == 'function' then
        local dirs = rawget(_G, 'IsoDirections')
        local ok, t = pcall(spr.getTextureForCurrentFrame, spr, dirs and dirs.N or nil)
        if ok then tex = t end
    end
    local gt = rawget(_G, 'getTexture')
    if not tex and name and type(gt) == 'function' then
        local ok, t = pcall(gt, name)
        if ok then tex = t end
    end
    return tex
end

local function textureFrame(tex)
    if not tex then return nil end
    local function num(f)
        if type(tex[f]) ~= 'function' then return nil end
        local ok, v = pcall(tex[f], tex)
        return ok and tonumber(v) or nil
    end
    local fw, fh, w, h = num('getWidthOrig'), num('getHeightOrig'), num('getWidth'), num('getHeight')
    if not fw or not fh or not w or not h or fw < 8 or fh < 8 then return nil end
    local hasMask = false
    if type(tex.getMask) == 'function' and type(tex.isMaskSet) == 'function' then
        local ok, m = pcall(tex.getMask, tex)
        hasMask = ok and m ~= nil
    end
    return {
        tex = tex, fw = floor(fw), fh = floor(fh), w = floor(w), h = floor(h),
        ox = floor(num('getOffsetX') or 0), oy = floor(num('getOffsetY') or 0), mask = hasMask,
    }
end

local function maskSet(fi, x, y)
    if x < fi.ox or y < fi.oy or x >= fi.ox + fi.w or y >= fi.oy + fi.h then return false end
    return fi.tex:isMaskSet(x, y) == true
end

local function to2x(px, fw)
    return floor(px * 128.0 / fw + 0.5)
end

-- [(column, u, base)] of an edge, as tools/mount_tile_tops.edge_columns.
local function edgeColumns(fi, side)
    local half = floor(fi.fw / 2)
    local ny = fi.fh - half
    local cols = {}
    for k = 0, half - 1 do
        local c = side == 'W' and (half - 1 - k) or (half + k)
        local u = (k + 0.5) / half
        cols[#cols + 1] = { c, u, ny + u * half / 2.0 }
    end
    return cols
end

local function columnTop(fi, c, base)
    local last = min(floor(base), fi.oy + fi.h - 1)
    for r = max(0, fi.oy), last do
        if maskSet(fi, c, r) then return base - r end
    end
    return 0.0
end

local function columnAperture(fi, c, base, minGap)
    local r = min(floor(base), fi.oy + fi.h - 1)
    while r >= fi.oy and not maskSet(fi, c, r) do r = r - 1 end
    if r < fi.oy then return nil end
    while r >= fi.oy and maskSet(fi, c, r) do r = r - 1 end
    if r < fi.oy then return nil end
    local sillRow = r + 1
    local g = r
    while g >= fi.oy and not maskSet(fi, c, g) do g = g - 1 end
    if g < fi.oy or r - g < minGap then return nil end
    return base - sillRow, base - (g + 1)
end

local function upperMedian(vals)
    table.sort(vals)
    return vals[floor(#vals / 2) + 1]
end

-- The boards' surface per segment, as Tarkov's horizontal mount takes the surface under its downward rays and
-- not the tips (tools/mount_tile_tops.edge_profile): slits of up to 2 columns are closed, the edge's surface is
-- the upper median of its column tops, a segment takes the upper median of its own columns, or the edge's
-- surface when within TOP_SURFACE_TOL px (2x) of it.
local function measureEdge(fi, side)
    local seg = {}
    if not fi.mask then
        -- Trim offsets only: the topmost drawn row over the north corner, flat along the edge.
        local v = to2x(max(0.0, (fi.fh - floor(fi.fw / 2)) - fi.oy), fi.fw) / TOP_PX_PER_LEVEL
        for k = 1, TOP_SEGMENTS do seg[k] = v end
        return seg
    end
    local cols = edgeColumns(fi, side)
    local n = #cols
    local tops, dil, closed = {}, {}, {}
    for i = 1, n do tops[i] = columnTop(fi, cols[i][1], cols[i][3]) end
    for i = 1, n do dil[i] = max(tops[max(1, i - 1)], tops[i], tops[min(n, i + 1)]) end
    for i = 1, n do closed[i] = min(dil[max(1, i - 1)], dil[i], dil[min(n, i + 1)]) end
    local segCols, drawn = {}, {}
    for k = 1, TOP_SEGMENTS do segCols[k] = {} end
    for i = 1, n do
        if closed[i] > 0 then
            local k = min(TOP_SEGMENTS - 1, floor(cols[i][2] * TOP_SEGMENTS)) + 1
            segCols[k][#segCols[k] + 1] = closed[i]
            drawn[#drawn + 1] = closed[i]
        end
    end
    if #drawn == 0 then
        for k = 1, TOP_SEGMENTS do seg[k] = 0.0 end
        return seg
    end
    local surface = upperMedian(drawn)
    local tol = TOP_SURFACE_TOL * fi.fw / 128.0
    for k = 1, TOP_SEGMENTS do
        if #segCols[k] == 0 then
            seg[k] = 0.0
        else
            local m = upperMedian(segCols[k])
            seg[k] = to2x((abs(m - surface) <= tol + 1e-9) and surface or m, fi.fw) / TOP_PX_PER_LEVEL
        end
    end
    return seg
end

local function measureAperture(fi, side)
    if not fi.mask then return nil, nil end
    local minGap = max(1, floor(TOP_MIN_GAP * fi.fw / 128.0 + 0.5))
    local drawn, opens = {}, {}
    for k = 1, TOP_SEGMENTS do drawn[k] = 0; opens[k] = {} end
    for _, col in ipairs(edgeColumns(fi, side)) do
        local k = min(TOP_SEGMENTS - 1, floor(col[2] * TOP_SEGMENTS)) + 1
        if columnTop(fi, col[1], col[3]) > 0 then drawn[k] = drawn[k] + 1 end
        local s, l = columnAperture(fi, col[1], col[3], minGap)
        if s then opens[k][#opens[k] + 1] = { s, l } end
    end
    local sill, lintel = {}, {}
    for k = 1, TOP_SEGMENTS do
        sill[k], lintel[k] = 0.0, 0.0
        local n = #opens[k]
        if n > 0 and 2 * n >= max(1, drawn[k]) then
            local hs, ll = 0.0, math.huge
            for _, a in ipairs(opens[k]) do
                if a[1] > hs then hs = a[1] end
                if a[2] < ll then ll = a[2] end
            end
            sill[k] = max(1, to2x(hs, fi.fw)) / TOP_PX_PER_LEVEL
            lintel[k] = to2x(ll, fi.fw) / TOP_PX_PER_LEVEL
        end
    end
    return sill, lintel
end

local function measureBand(fi, base)
    local half = floor(fi.fw / 2)
    local band = max(1, floor(fi.fw / 32))
    if not fi.mask then return to2x(max(0, base - fi.oy), fi.fw) / TOP_PX_PER_LEVEL end
    for r = max(0, fi.oy), min(floor(base), fi.oy + fi.h - 1) do
        for c = half - band, half + band - 1 do
            if maskSet(fi, c, r) then return to2x(base - r, fi.fw) / TOP_PX_PER_LEVEL end
        end
    end
    return 0.0
end

local function measureKey(fi, key)
    if key == 'N' or key == 'W' then return measureEdge(fi, key) end
    if key == 'sN' or key == 'sW' or key == 'lN' or key == 'lW' then
        local side = key:sub(2, 2)
        local s, l = measureAperture(fi, side)
        if not s then return nil end
        local any = false
        for k = 1, TOP_SEGMENTS do if s[k] > 0 then any = true end end
        if not any then return nil end
        return key:sub(1, 1) == 's' and s or l
    end
    local v = nil
    if key == 'V' then v = measureBand(fi, fi.fh - floor(fi.fw / 2)) end
    if key == 'D' then v = measureBand(fi, fi.fh - floor(fi.fw / 2) / 2.0) end
    return (v and v > 0) and v or nil
end

-- Drawn height of a sprite: 'N'/'W' edge top profile, 'sN'/'sW' and 'lN'/'lW' opening sill and lintel
-- profiles (levels per segment), 'D' WallSE top and 'V' volume far-corner top (levels). Returns the value
-- (nil when the sprite draws nothing usable there) and its source: 'table', 'mask', 'trim' or 'none'.
function M.tileTop(obj, key)
    local name, spr = spriteOf(obj)
    if not name then return nil, 'none' end
    local e = tableEntry(name)
    if e and e[key] ~= nil then
        -- A zero value is a measurement too: nothing drawn there.
        local v = e[key]
        if key == 'D' or key == 'V' then
            return (v > 0) and (v / TOP_PX_PER_LEVEL) or nil, 'table'
        end
        return profileLevels(v), 'table'
    end
    local cache = M.tileTopCache[name]
    if not cache then
        cache = {}
        M.tileTopCache[name] = cache
    end
    if cache[key] == nil then
        local fi = textureFrame(spriteTexture(spr, name))
        if not fi then
            cache[key] = false
            cache.source = 'none'
        else
            cache[key] = measureKey(fi, key) or false
            cache.source = fi.mask and 'mask' or 'trim'
        end
    end
    return cache[key] or nil, cache.source or 'none'
end

-- Tags boxes added since `n0` with the sprite and the source of their height (QA logs, gates).
local function tagBoxes(out, n0, src, name)
    for i = n0 + 1, #out do
        out[i].heightSource = src
        out[i].sprite = name
    end
end

local function objectSquare(obj)
    if not obj then return nil end
    if type(obj.getSquare) == 'function' then
        local ok, sq = pcall(obj.getSquare, obj)
        if ok then return sq end
    end
    return obj.square
end

local function tagSupportProof(out, n0, obj, side)
    local sq = objectSquare(obj)
    for i = n0 + 1, #out do
        out[i].sourceObject = obj
        out[i].sourceSquare = sq
        out[i].edgeSide = side
    end
end

local function tagMeasuredFrameTop(out, n0, obj, side)
    local prof, src = M.tileTop(obj, side)
    if not prof then return end
    local name = spriteOf(obj)
    for i = n0 + 1, #out do
        local top = 0.0
        local first = floor((out[i].edgeU1 or 0.0) * TOP_SEGMENTS) + 1
        local last = ceil((out[i].edgeU2 or 1.0) * TOP_SEGMENTS)
        for k = first, last do top = max(top, prof[k]) end
        out[i].heightSource = src
        out[i].sprite = name
        out[i].visibleTop = top * METRES_PER_LEVEL
    end
end

-- One box per run of equal (h1, h2, kind, thick) segments along the edge.
local function addSegmentRuns(out, ox, oy, floorZ, sx, sy, sz, side, segs, src, name)
    local k = 1
    while k <= TOP_SEGMENTS do
        local s = segs[k]
        local j = k
        while j < TOP_SEGMENTS do
            local n = segs[j + 1]
            if not s or not n or n[1] ~= s[1] or n[2] ~= s[2] or n[3] ~= s[3] or n[4] ~= s[4] then break end
            j = j + 1
        end
        if s and s[2] > s[1] + 1e-6 then
            local n0 = #out
            addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, (k - 1) / TOP_SEGMENTS, j / TOP_SEGMENTS,
                s[1], s[2], s[4], s[3])
            tagBoxes(out, n0, src, name)
        end
        k = j + 1
    end
end

-- An edge drawn by `obj` on `side`: one box per run of equal segment tops; without drawn data, the old
-- hand-picked fraction (`fallbackTop`, source 'constant').
local function addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, side, obj, kind, thick, fallbackTop)
    local n0 = #out
    local prof, src = M.tileTop(obj, side)
    local name = spriteOf(obj)
    if not prof then
        if src == 'table' or src == 'mask' then return end   -- measured: nothing drawn on this edge
        addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.0, 1.0, 0.0, fallbackTop, thick, kind)
        tagBoxes(out, n0, 'constant', name)
        tagSupportProof(out, n0, obj, side)
        return
    end
    local segs = {}
    for k = 1, TOP_SEGMENTS do
        segs[k] = prof[k] > 0 and { 0.0, prof[k], kind, thick } or false
    end
    addSegmentRuns(out, ox, oy, floorZ, sx, sy, sz, side, segs, src, name)
    tagSupportProof(out, n0, obj, side)
end

-- Window opening on `side`: the wall's opening (sprite with Window<side>) narrowed by the IsoWindow's own frame
-- when that is open or smashed. Open segments get the sill below and the lintel above (plus a barricade or
-- closed-pane box when blocked); solid segments a frame box up to the wall's drawn top.
local function addWindowGeometry(out, ox, oy, floorZ, sx, sy, sz, side, blockedAperture, wallObj, winObj)
    local n0 = #out
    local t = 0.045
    local wallSill, srcW = nil, nil
    local wallLintel, wallTop = nil, nil
    if wallObj then
        wallSill, srcW = M.tileTop(wallObj, 's' .. side)
        wallLintel = M.tileTop(wallObj, 'l' .. side)
        wallTop = M.tileTop(wallObj, side)
    end
    local winSill, winLintel, srcO = nil, nil, nil
    if winObj and not blockedAperture then
        winSill, srcO = M.tileTop(winObj, 's' .. side)
        winLintel = M.tileTop(winObj, 'l' .. side)
    end
    local function opening(p, l)
        if not p or not l then return false end
        for k = 1, TOP_SEGMENTS do
            if p[k] > 0 then return true end
        end
        return false
    end
    local sill, lintel, src = nil, nil, nil
    local wallOpen, winOpen = opening(wallSill, wallLintel), opening(winSill, winLintel)
    if wallOpen and winOpen then
        sill, lintel, src = {}, {}, srcW
        for k = 1, TOP_SEGMENTS do
            local open = wallSill[k] > 0 and winSill[k] > 0
            sill[k] = open and max(wallSill[k], winSill[k]) or 0.0
            lintel[k] = open and min(wallLintel[k], winLintel[k]) or 0.0
        end
    elseif wallOpen then
        sill, lintel, src = wallSill, wallLintel, srcW
    elseif winOpen then
        sill, lintel, src = winSill, winLintel, srcO
    end
    local name = spriteOf(wallObj or winObj)
    local anyOpen = false
    if sill and lintel then
        for k = 1, TOP_SEGMENTS do
            if sill[k] > 0 then anyOpen = true end
        end
    end
    if not anyOpen then
        addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.0, 0.075, 0.0, 1.0, t, 'window_frame')
        addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.925, 1.0, 0.0, 1.0, t, 'window_frame')
        addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.075, 0.925, 0.0, PZ.windowBottom, t, 'window_frame')
        addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.075, 0.925, PZ.windowTop, 1.0, t, 'window_frame')
        if blockedAperture then
            addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.075, 0.925, PZ.windowBottom, PZ.windowTop, 0.025, 'barricade')
        end
        tagBoxes(out, n0, 'constant', name)
        tagSupportProof(out, n0, wallObj or winObj, side)
    tagMeasuredFrameTop(out, n0, wallObj or winObj, side)
        return
    end
    local below, above, pane = {}, {}, {}
    for k = 1, TOP_SEGMENTS do
        local top = (wallTop and wallTop[k] > 0) and wallTop[k] or 1.0
        if sill[k] > 0 then
            below[k] = { 0.0, sill[k], 'window_frame', t }
            above[k] = lintel[k] > sill[k] and { lintel[k], max(top, lintel[k]), 'window_frame', t } or false
            pane[k] = (blockedAperture and lintel[k] > sill[k]) and { sill[k], lintel[k], 'barricade', 0.025 } or false
        else
            below[k] = { 0.0, top, 'window_frame', t }
            above[k], pane[k] = false, false
        end
    end
    addSegmentRuns(out, ox, oy, floorZ, sx, sy, sz, side, below, src, name)
    addSegmentRuns(out, ox, oy, floorZ, sx, sy, sz, side, above, src, name)
    addSegmentRuns(out, ox, oy, floorZ, sx, sy, sz, side, pane, src, name)
    tagSupportProof(out, n0, wallObj or winObj, side)
    tagMeasuredFrameTop(out, n0, wallObj or winObj, side)
end

local function addDoorFrameGeometry(out, ox, oy, floorZ, sx, sy, sz, side, obj)
    local n0 = #out
    local t = 0.045
    addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.0, 0.075, 0.0, 1.0, t, 'door_frame')
    addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.925, 1.0, 0.0, 1.0, t, 'door_frame')
    addTileEdge(out, ox, oy, floorZ, sx, sy, sz, side, 0.075, 0.925, PZ.doorTop, 1.0, t, 'door_frame')
    tagSupportProof(out, n0, obj, side)
    tagMeasuredFrameTop(out, n0, obj, side)
end

local function isWindowBlocked(winObj)
    if not winObj then return false end
    if type(winObj.isBarricaded) == 'function' and winObj:isBarricaded() then return true end
    local open = type(winObj.IsOpen) == 'function' and winObj:IsOpen() or false
    local smashed = type(winObj.isSmashed) == 'function' and winObj:isSmashed() or false
    local glassRemoved = type(winObj.isGlassRemoved) == 'function' and winObj:isGlassRemoved() or false
    local destroyed = type(winObj.isDestroyed) == 'function' and winObj:isDestroyed() or false
    if open or smashed or glassRemoved or destroyed then return false end
    return true
end

-- Kind, fallback top (level fraction, used only without drawn data) and half thickness (cells) of a low edge.
-- Hoppable edges are transparent by flag synthesis, so only the sprite name tells a railing from a fence.
local function classifyEdgeKind(name, props, side, isLowWallFlag)
    if name:find('sandbag', 1, true) or propString(props, 'Material') == 'Sandbag' then
        return 'sandbag', 0.36, 0.09
    end
    if isLowWallFlag or name:find('wall', 1, true) then
        return 'low_wall', PZ.lowWallTop, 0.05
    end
    if name:find('rail', 1, true) then
        return 'railing', PZ.fenceLowTop, 0.045
    end
    return 'fence', PZ.fenceLowTop, 0.045
end

-- Kind, top (level fraction), inset (cells) and whether the top is PZ surface data (Surface/ItemHeight).
-- Furniture keeps PZ's surface data; a volume without it takes the drawn top (collectSquareShapes).
local function classifyVolume(name, props)
    if name:find('shelv', 1, true) or name:find('bookcase', 1, true) or name:find('wardrobe', 1, true)
        or name:find('locker', 1, true) or name:find('fridge', 1, true) or name:find('refriger', 1, true)
        or name:find('vending', 1, true) then
        if not propHasFlag(props, 'halfheight') and not propString(props, 'IsLow') then
            return 'tall_furniture', 0.85, 0.06, false
        end
    end
    local itemH = propNumber(props, 'ItemHeight') or -1
    local surf = propNumber(props, 'Surface') or -1
    if surf < 0 and props and type(props.getSurface) == 'function' then
        local ok, sv = pcall(props.getSurface, props)
        if ok and isFinite(sv) and sv > 0 then surf = sv end
    end
    local px = max(itemH, surf)
    local hasSurf = px > 0

    if name:find('sandbag', 1, true) or propString(props, 'Material') == 'Sandbag' then
        local top = hasSurf and clamp(px / PZ.surfaceUnitsPerLevel, 0.30, 0.48) or 0.36
        return 'sandbag', top, 0.04, hasSurf
    end
    if name:find('crate', 1, true) or name:find('cardboardbox', 1, true) or name:find('barrel', 1, true)
        or name:find('bin', 1, true) or name:find('trashcontainer', 1, true) then
        local top = hasSurf and clamp(px / PZ.surfaceUnitsPerLevel, 0.30, 0.49) or 0.39
        return 'crate', top, 0.05, hasSurf
    end
    if name:find('counter', 1, true) or name:find('bar', 1, true) then
        local top = hasSurf and clamp(px / PZ.surfaceUnitsPerLevel, 0.30, 0.46) or 0.36
        return 'counter', top, 0.03, hasSurf
    end
    if name:find('table', 1, true) or name:find('desk', 1, true) or propString(props, 'IsTable') ~= nil then
        local top = hasSurf and clamp(px / PZ.surfaceUnitsPerLevel, 0.29, 0.45) or 0.34
        return 'table', top, 0.05, hasSurf
    end
    if propHasFlag(props, 'bed') or propString(props, 'SeatMaterial') ~= nil
        or name:find('bed', 1, true) or name:find('chair', 1, true) or name:find('couch', 1, true) then
        local top = hasSurf and clamp(px / PZ.surfaceUnitsPerLevel, 0.12, 0.27) or 0.22
        return 'low_furniture', top, 0.06, hasSurf
    end
    if hasSurf then
        return 'surface', clamp(px / PZ.surfaceUnitsPerLevel, 0.08, 1.0), 0.05, true
    end
    if propHasFlag(props, 'halfheight') or propString(props, 'IsLow') ~= nil then
        return 'low_wall', 0.36, 0.05, false
    end
    return 'tall_furniture', PZ.solidTop, 0.06, false
end

local function collectSquareShapes(sq, out, ox, oy, floorZ)
    if not sq then return end
    local sx, sy, sz = sq:getX(), sq:getY(), sq:getZ()
    local sqProps = type(sq.getProperties) == 'function' and sq:getProperties() or nil
    local hasFloor = (type(sq.isSolidFloor) == 'function' and sq:isSolidFloor())
        or propHasFlag(sqProps, 'solidfloor')
    if hasFloor then
        local floorSlope = isFinite(sq.mountFloorNormalZ) and sq.mountFloorNormalZ or nil
        addMetricBox(
            out,
            (sx - ox) * METRES_PER_CELL,
            (sy - oy) * METRES_PER_CELL,
            (sz - 0.03 - floorZ) * METRES_PER_LEVEL,
            (sx + 1.0 - ox) * METRES_PER_CELL,
            (sy + 1.0 - oy) * METRES_PER_CELL,
            (sz - floorZ) * METRES_PER_LEVEL,
            'ground',
            nil,
            floorSlope
        )
    end

    local rawObjects = type(sq.getObjects) == 'function' and (okWorld and W.structural(sq) or sq:getObjects()) or nil
    local specialObjects = type(sq.getSpecialObjects) == 'function' and sq:getSpecialObjects() or nil
    if not rawObjects and not specialObjects then return end
    local objList, seenObj = {}, {}
    if rawObjects then
        for i = 0, listSize(rawObjects) - 1 do
            local o = listGet(rawObjects, i)
            if o and not seenObj[o] then seenObj[o] = true; objList[#objList + 1] = o end
        end
    end
    if specialObjects then
        for i = 0, listSize(specialObjects) - 1 do
            local o = listGet(specialObjects, i)
            if o and not seenObj[o] then seenObj[o] = true; objList[#objList + 1] = o end
        end
    end
    local nObj = #objList
    local floorObj = type(sq.getFloor) == 'function' and sq:getFloor() or nil

    local openings = {}
    local windowWalls = {}
    for i = 1, nObj do
        local obj = objList[i]
        local side, kind = apertureInfo(obj)
        if side then
            openings[side] = { kind = kind, obj = obj }
        end
        if not isInstance(obj, 'IsoWindow') and type(obj.getProperties) == 'function' then
            local wp = obj:getProperties()
            for _, ws in ipairs({ 'N', 'W' }) do
                if propHasFlag(wp, 'Window' .. ws) or propHasFlag(wp, 'window' .. ws) then
                    windowWalls[ws] = obj
                end
            end
        end
    end

    for i = 1, nObj do
        local obj = objList[i]
        if obj and obj ~= floorObj then
            if type(obj.isDestroyed) == 'function' and obj:isDestroyed() and not isInstance(obj, 'IsoWindow') then
                -- Skip destroyed non-window objects.
            elseif isInstance(obj, 'IsoWindow') then
                local side = obj:getNorth() and 'N' or 'W'
                addWindowGeometry(out, ox, oy, floorZ, sx, sy, sz, side, isWindowBlocked(obj), windowWalls[side], obj)
            elseif isInstance(obj, 'IsoBarricade') then
                local dir = type(obj.getDir) == 'function' and tostring(obj:getDir()) or 'N'
                addTileEdge(out, ox, oy, floorZ, sx, sy, sz, dir, 0.05, 0.95, 0.0, PZ.windowTop, 0.035, 'barricade')
            elseif isInstance(obj, 'IsoDoor') then
                local side = obj:getNorth() and 'N' or 'W'
                addDoorFrameGeometry(out, ox, oy, floorZ, sx, sy, sz, side, obj)
                local props = type(obj.getProperties) == 'function' and obj:getProperties() or nil
                local lowGate = propHasFlag(props, 'HoppableN') or propHasFlag(props, 'HoppableW')
                    or propString(props, 'FenceTypeLow') ~= nil
                local open = type(obj.IsOpen) == 'function' and obj:IsOpen() or false
                local edgeSide = side
                if open and type(obj.getSpriteEdge) == 'function' then
                    local okE, se = pcall(obj.getSpriteEdge, obj, false)
                    if okE and se then edgeSide = tostring(se) end
                end
                if not open or edgeSide ~= side then
                    addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, edgeSide, obj,
                        lowGate and 'fence' or 'door', 0.04, lowGate and 0.36 or PZ.doorTop)
                end
            else
                local props = type(obj.getProperties) == 'function' and obj:getProperties() or nil
                local name = objectLowerName(obj, props)
                local aSide, aKind = apertureInfo(obj)
                if aKind == 'window' then
                    local blocked = type(obj.isBarricaded) == 'function' and obj:isBarricaded() or false
                    addWindowGeometry(out, ox, oy, floorZ, sx, sy, sz, aSide, blocked, obj, nil)
                elseif aKind == 'door_frame' then
                    addDoorFrameGeometry(out, ox, oy, floorZ, sx, sy, sz, aSide, obj)
                elseif aKind == 'door' then
                    addDoorFrameGeometry(out, ox, oy, floorZ, sx, sy, sz, aSide, obj)
                    local open = type(obj.IsOpen) == 'function' and obj:IsOpen() or false
                    if not open then
                        local lowGate = propHasFlag(props, 'HoppableN') or propHasFlag(props, 'HoppableW')
                        addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, aSide, obj,
                            lowGate and 'fence' or 'door', 0.04, lowGate and 0.36 or PZ.doorTop)
                    end
                elseif props then
                    local handledEdge = false
                    for _, side in ipairs({ 'N', 'W' }) do
                        local wall = propHasFlag(props, 'Wall' .. side) or propHasFlag(props, 'cut' .. side)
                            or propHasFlag(props, 'collide' .. side)
                        local doorWall = propHasFlag(props, 'DoorWall' .. side) or propHasFlag(props, 'door' .. side)
                        local winWall = propHasFlag(props, 'Window' .. side) or propHasFlag(props, 'window' .. side)
                        local low = propHasFlag(props, 'Hoppable' .. side)
                            or (side == 'N' and propString(props, 'FenceTypeLow') ~= nil and not propHasFlag(props, 'collideW'))
                        local tall = propHasFlag(props, 'TallHoppable' .. side)
                        local halfWall = wall and (propHasFlag(props, 'halfheight') or propString(props, 'IsLow') ~= nil)

                        if winWall or (openings[side] and openings[side].kind == 'window') then
                            handledEdge = true
                            if not openings[side] then
                                addWindowGeometry(out, ox, oy, floorZ, sx, sy, sz, side, false, obj, nil)
                            end
                        elseif doorWall or (openings[side] and (openings[side].kind == 'door' or openings[side].kind == 'door_frame')) then
                            handledEdge = true
                            if not openings[side] then
                                addDoorFrameGeometry(out, ox, oy, floorZ, sx, sy, sz, side, obj)
                            end
                        elseif low or halfWall or (wall and name:find('sandbag', 1, true)) then
                            handledEdge = true
                            local kind, topFrac, thick = classifyEdgeKind(name, props, side, halfWall)
                            addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, side, obj, kind, thick, topFrac)
                        elseif tall then
                            handledEdge = true
                            addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, side, obj, 'tall_fence', 0.04, PZ.fenceTallTop)
                        elseif wall then
                            handledEdge = true
                            addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, side, obj, 'wall_edge', 0.045, 1.0)
                        end
                    end

                    if propHasFlag(props, 'WallNW') then
                        handledEdge = true
                        local halfWall = propHasFlag(props, 'halfheight') or propString(props, 'IsLow') ~= nil
                        local h = halfWall and PZ.lowWallTop or 1.0
                        local k = halfWall and 'low_wall' or 'wall_edge'
                        addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, 'N', obj, k, 0.045, h)
                        addDrawnEdge(out, ox, oy, floorZ, sx, sy, sz, 'W', obj, k, 0.045, h)
                    end

                    if propHasFlag(props, 'WallSE') then
                        handledEdge = true
                        local cx = (sx + 0.5 - ox) * METRES_PER_CELL
                        local cy = (sy + 0.5 - oy) * METRES_PER_CELL
                        local space = { x = cx, y = cy, fx = 0.70710678, fy = -0.70710678 }
                        local halfLen = 0.70710678 * METRES_PER_CELL
                        local baseZ = (sz - floorZ) * METRES_PER_LEVEL
                        local top, src = M.tileTop(obj, 'D')
                        if not top then src = 'constant' end
                        local n0 = #out
                        addMetricBox(out, -0.04, -halfLen, baseZ, 0.04, halfLen, baseZ + (top or 1.0) * METRES_PER_LEVEL,
                            'wall_edge', space)
                        tagBoxes(out, n0, src, spriteOf(obj))
                        tagSupportProof(out, n0, obj, 'D')
                    end

                    if not handledEdge then
                        local ignore = propHasFlag(props, 'water') or propHasFlag(props, 'solidfloor')
                            or propHasFlag(props, 'FloorOverlay') or propHasFlag(props, 'attachedCeiling')
                            or propHasFlag(props, 'ontable') or propHasFlag(props, 'attachedSurface')
                            or propString(props, 'IsTableTop') ~= nil or propString(props, 'IsSurfaceOffset') ~= nil
                            or propHasFlag(props, 'vegitation') or propHasFlag(props, 'canBeCut')
                            or name:find('bush', 1, true)
                        if not ignore then
                            local hasSurf = (propNumber(props, 'Surface') or -1) > 0
                                or (type(props.getSurface) == 'function' and (select(2, pcall(props.getSurface, props)) or 0) > 0)
                            if propHasFlag(props, 'solid') or propHasFlag(props, 'solidtrans')
                                or hasSurf or propString(props, 'IsTable') ~= nil
                                or propHasFlag(props, 'halfheight') or name:find('sandbag', 1, true)
                                or name:find('counter', 1, true) or name:find('table', 1, true)
                                or name:find('crate', 1, true) then
                                local kind, topFrac, inset, fromSurface = classifyVolume(name, props)
                                local src = 'surface'
                                if not fromSurface then
                                    -- The drawn far top corner sits at the north corner of the inset box: +inset/3 level.
                                    local v, vsrc = M.tileTop(obj, 'V')
                                    if v then topFrac, src = v + inset / 3.0, vsrc else src = 'constant' end
                                end
                                local slope = isFinite(obj.mountTopNormalZ) and obj.mountTopNormalZ or nil
                                local n0 = #out
                                addMetricBox(
                                    out,
                                    (sx + inset - ox) * METRES_PER_CELL,
                                    (sy + inset - oy) * METRES_PER_CELL,
                                    (sz - floorZ) * METRES_PER_LEVEL,
                                    (sx + 1.0 - inset - ox) * METRES_PER_CELL,
                                    (sy + 1.0 - inset - oy) * METRES_PER_CELL,
                                    (sz + topFrac - floorZ) * METRES_PER_LEVEL,
                                    kind,
                                    nil,
                                    slope
                                )
                                tagBoxes(out, n0, src, spriteOf(obj))
                            end
                        end
                    end
                end
            end
        end
    end
end

local function collectVehicleShapes(vehicle, out, ox, oy, floorZ)
    if not vehicle or type(vehicle.getScript) ~= 'function' then return end
    local script = vehicle:getScript()
    if not script or type(script.getExtents) ~= 'function' then return end
    local ext = script:getExtents()
    if not ext then return end
    local vx, vy, vz = vehicle:getX(), vehicle:getY(), vehicle:getZ()
    if not (isFinite(vx) and isFinite(vy) and isFinite(vz)) then return end
    if type(vehicle.getSquare) == 'function' then
        local okSq, vsq = pcall(vehicle.getSquare, vehicle)
        if okSq and vsq and type(vsq.getZ) == 'function' then
            local sqZ = vsq:getZ()
            if isFinite(sqZ) and abs(vz - sqZ) < 0.45 then vz = sqZ end
        end
    end

    local fx, fy = 0.0, 1.0
    if type(vehicle.getWorldPos) == 'function' then
        local vecCtor = rawget(_G, 'Vector3f')
        local tmp0 = vecCtor ~= nil and type(vecCtor.new) == 'function' and vecCtor.new() or { x = 0, y = 0, z = 0 }
        local tmp1 = vecCtor ~= nil and type(vecCtor.new) == 'function' and vecCtor.new() or { x = 0, y = 0, z = 1 }
        local ok0, p0 = pcall(vehicle.getWorldPos, vehicle, 0, 0, 0, tmp0)
        local ok1, p1 = pcall(vehicle.getWorldPos, vehicle, 0, 0, 1, tmp1)
        if ok0 and ok1 and p0 and p1 then
            local p0x = type(p0.x) == 'function' and p0:x() or p0.x
            local p0y = type(p0.y) == 'function' and p0:y() or p0.y
            local p1x = type(p1.x) == 'function' and p1:x() or p1.x
            local p1y = type(p1.y) == 'function' and p1:y() or p1.y
            if isFinite(p0x) and isFinite(p0y) and isFinite(p1x) and isFinite(p1y) then
                local dx, dy = p1x - p0x, p1y - p0y
                local len = sqrt(dx * dx + dy * dy)
                if len > 0.01 then fx, fy = dx / len, dy / len end
            end
        end
    elseif type(vehicle.getForwardVector) == 'function' then
        local vecCtor = rawget(_G, 'Vector3f')
        local tmp = vecCtor ~= nil and type(vecCtor.new) == 'function' and vecCtor.new() or { x = 0, y = 0, z = 1 }
        local ok, dir = pcall(vehicle.getForwardVector, vehicle, tmp)
        if ok and dir then
            local dx = type(dir.x) == 'function' and dir:x() or dir.x
            local dz = type(dir.z) == 'function' and dir:z() or dir.z
            if isFinite(dx) and isFinite(dz) then
                local len = sqrt(dx * dx + dz * dz)
                if len > 0.01 then fx, fy = dx / len, dz / len end
            end
        end
    elseif isFinite(vehicle.fx) and isFinite(vehicle.fy) then
        local len = sqrt(vehicle.fx * vehicle.fx + vehicle.fy * vehicle.fy)
        if len > 0.01 then fx, fy = vehicle.fx / len, vehicle.fy / len end
    end

    local ex = type(ext.x) == 'function' and ext:x() or ext.x
    local ey = type(ext.y) == 'function' and ext:y() or ext.y
    local ez = type(ext.z) == 'function' and ext:z() or ext.z
    if not (isFinite(ex) and isFinite(ey) and isFinite(ez) and ex > 0 and ey > 0 and ez > 0) then return end

    local halfW = ex * 0.5 * METRES_PER_CELL
    local halfL = ez * 0.5 * METRES_PER_CELL
    local baseZ = (vz - floorZ) * METRES_PER_LEVEL
    local roofM = isFinite(vehicle.mountRoofMetres) and vehicle.mountRoofMetres or (ey * METRES_PER_CELL)
    local hoodM = isFinite(vehicle.mountHoodMetres) and vehicle.mountHoodMetres or (roofM * PZ.vehicleHoodFraction)
    local cabMinL = -halfL * PZ.vehicleCabinHalfFraction
    local cabMaxL = halfL * PZ.vehicleCabinHalfFraction

    if not isFinite(vehicle.mountHoodMetres) and type(script.getPhysicsShapeCount) == 'function' and type(script.getCenterOfMassOffset) == 'function' then
        local com = script:getCenterOfMassOffset()
        local comY = com and (type(com.y) == 'function' and com:y() or com.y) or nil
        local count = script:getPhysicsShapeCount()
        if isFinite(comY) and isFinite(count) and count > 1 then
            local minY, maxY = comY - ey * 0.5, comY + ey * 0.5
            local minBot = math.huge
            for i = 0, count - 1 do
                local ps = script:getPhysicsShape(i)
                local so = ps and ps.getOffset and ps:getOffset()
                local se = ps and ps.getExtents and ps:getExtents()
                if so and se then
                    local sex = type(se.x) == 'function' and se:x() or se.x
                    local sey = type(se.y) == 'function' and se:y() or se.y
                    local soy = type(so.y) == 'function' and so:y() or so.y
                    if sex >= 0.5 * ex then minBot = min(minBot, soy - sey * 0.5) end
                end
            end
            if minBot < math.huge then
                local bestZ, chassisTop = -1, maxY
                for i = 0, count - 1 do
                    local ps = script:getPhysicsShape(i)
                    local so = ps and ps.getOffset and ps:getOffset()
                    local se = ps and ps.getExtents and ps:getExtents()
                    if so and se then
                        local sex = type(se.x) == 'function' and se:x() or se.x
                        local sey = type(se.y) == 'function' and se:y() or se.y
                        local sez = type(se.z) == 'function' and se:z() or se.z
                        local soy = type(so.y) == 'function' and so:y() or so.y
                        if sex >= 0.5 * ex and (soy - sey * 0.5) <= minBot + 0.15 and sez > bestZ then
                            bestZ = sez
                            chassisTop = soy + sey * 0.5
                        end
                    end
                end
                if bestZ > 0 and chassisTop < maxY - 0.05 then
                    local splitM = (chassisTop - minY) * METRES_PER_CELL
                    if splitM >= DET.gridMinHeight and splitM < roofM - 0.08 then
                        hoodM = splitM
                    end
                    local cMin, cMax = math.huge, -math.huge
                    for i = 0, count - 1 do
                        local ps = script:getPhysicsShape(i)
                        local so = ps and ps.getOffset and ps:getOffset()
                        local se = ps and ps.getExtents and ps:getExtents()
                        if so and se then
                            local sex = type(se.x) == 'function' and se:x() or se.x
                            local sey = type(se.y) == 'function' and se:y() or se.y
                            local sez = type(se.z) == 'function' and se:z() or se.z
                            local soy = type(so.y) == 'function' and so:y() or so.y
                            local soz = type(so.z) == 'function' and so:z() or so.z
                            if sex >= 0.5 * ex and (soy + sey * 0.5) > chassisTop + 0.03 then
                                cMin = min(cMin, (soz - sez * 0.5) * METRES_PER_CELL)
                                cMax = max(cMax, (soz + sez * 0.5) * METRES_PER_CELL)
                            end
                        end
                    end
                    if cMin < cMax then
                        cabMinL = max(-halfL, cMin)
                        cabMaxL = min(halfL, cMax)
                    end
                end
            end
        end
    end

    local space = {
        x = (vx - ox) * METRES_PER_CELL,
        y = (vy - oy) * METRES_PER_CELL,
        fx = fx,
        fy = fy,
    }
    local slopeNz = isFinite(vehicle.mountTopNormalZ) and vehicle.mountTopNormalZ or nil
    addMetricBox(out, -halfW, -halfL, baseZ + 0.08, halfW, halfL, baseZ + hoodM, 'vehicle_hood', space, slopeNz)
    if roofM > hoodM + 0.05 then
        addMetricBox(out, -halfW * 0.92, cabMinL, baseZ + hoodM, halfW * 0.92, cabMaxL, baseZ + roofM, 'vehicle_roof', space, slopeNz)
    end
end

local function activeCell(player)
    if player and type(player.getCell) == 'function' then
        local ok, c = pcall(player.getCell, player)
        if ok and c then return c end
    end
    if type(getCell) == 'function' then
        local ok, c = pcall(getCell)
        if ok and c then return c end
    end
    local world = rawget(_G, 'IsoWorld')
    if world ~= nil and world.instance and type(world.instance.getCell) == 'function' then
        return world.instance:getCell()
    end
    return nil
end

local function nearVehicle(v, ox, oy, radius)
    if not v then return false end
    local x, y = v:getX(), v:getY()
    return isFinite(x) and isFinite(y) and abs(x - ox) + abs(y - oy) <= radius
end

local function nearbyVehicles(cell, ox, oy, radius)
    local result = {}
    local vehicles = cell.getVehicles and cell:getVehicles()
    if not vehicles then return result end
    if type(vehicles.size) == 'function' and type(vehicles.get) == 'function' then
        for i = 0, vehicles:size() - 1 do
            local v = vehicles:get(i)
            if nearVehicle(v, ox, oy, radius) then result[#result+1] = v end
        end
    elseif type(vehicles.iterator) == 'function' then
        local it = vehicles:iterator()
        while it and it:hasNext() do
            local v = it:next()
            if nearVehicle(v, ox, oy, radius) then result[#result+1] = v end
        end
    else
        for i = 0, listSize(vehicles) - 1 do
            local v = listGet(vehicles, i)
            if nearVehicle(v, ox, oy, radius) then result[#result+1] = v end
        end
    end
    return result
end

local function appendDynamicShapes(cell, shapes, ox, oy, floorZ, nearby)
    local vehicles = nearby or nearbyVehicles(cell, ox, oy, 6.5)
    for i = 1, #vehicles do
        local v = vehicles[i]
        if not nearby or nearVehicle(v, ox, oy, 6.5) then
            collectVehicleShapes(v, shapes, ox, oy, floorZ)
        end
    end
    if type(cell.extraMountShapes) == 'table' then
        for i = 1, #cell.extraMountShapes do
            shapes[#shapes + 1] = cell.extraMountShapes[i]
        end
    end
end

local function collectTile(cell, shapes, x, y, floorZ, ox, oy, recordOrigin)
    local sq = cell:getGridSquare(x, y, floorZ)
    if not sq then return end
    local first = #shapes + 1
    collectSquareShapes(sq, shapes, ox, oy, floorZ)
    if recordOrigin then
        for i = first, #shapes do shapes[i].tileX, shapes[i].tileY = x, y end
    end
end

function M.collectScene(player, ox, oy, floorZ, supportBoxes)
    local shapes = {}
    local cell = activeCell(player)
    if not cell then return shapes end
    local gx, gy = floor(ox), floor(oy)
    if supportBoxes and #supportBoxes > 0 and type(cell.getGridSquare) == 'function' then
        local visited = {}
        for i = 1, #supportBoxes do
            local x, y = supportBoxes[i].tileX, supportBoxes[i].tileY
            if not x or not y then break end
            local key = (x-gx+2)*5 + y-gy+2
            if not visited[key] then
                collectTile(cell, shapes, x, y, floorZ, ox, oy)
                visited[key] = true
            end
            if i == #supportBoxes then return shapes, true end
        end
        shapes = {}
    end
    if type(cell.getGridSquare) == 'function' then
        for dx = -2, 2 do
            for dy = -2, 2 do
                collectTile(cell, shapes, gx + dx, gy + dy, floorZ, ox, oy, true)
            end
        end
    end
    appendDynamicShapes(cell, shapes, ox, oy, floorZ)
    return shapes
end

-- The HUD can wait for a snapshot. An actual mount and its lifetime checks always read the live scene.
-- Build a few squares per tick, keeping the last complete snapshot while refreshing the same area.
function M.advanceHintScene(cache, player, ox, oy, floorZ, now)
    local gx, gy = floor(ox), floor(oy)
    local cell = activeCell(player)
    if not cell then return nil end
    if not cache or cache.cell ~= cell or cache.gx ~= gx or cache.gy ~= gy or cache.z ~= floorZ
            or now < (cache.completed or cache.started) or now < cache.started then
        cache = {cell=cell, gx=gx, gy=gy, z=floorZ, started=now}
    end
    if not cache.pending then
        if cache.ready and now - cache.completed < 220 then return cache end
        cache.pending = {shapes={}, x=ox, y=oy}
        cache.nextTile = 0
        cache.started = now
    end
    local pending = cache.pending
    if cache.nextTile < 25 and type(cell.getGridSquare) == 'function' then
        local start = getTimestampMs()
        local limit = min(25, cache.nextTile + 5)
        repeat
            local i = cache.nextTile
            collectTile(cell, pending.shapes, gx + floor(i / 5) - 2, gy + (i % 5) - 2, floorZ, pending.x, pending.y)
            cache.nextTile = i + 1
        until cache.nextTile >= limit or getTimestampMs() - start >= 1
        return cache
    end
    -- Enumerate the cell once per refresh, apart from tile work. Sample nearby vehicle transforms on each query.
    pending.vehicles = nearbyVehicles(cell, ox, oy, 9)
    pending.tileCount = #pending.shapes
    cache.ready, cache.pending, cache.completed = pending, nil, now
    return cache
end

local function hintShapes(cache, player, ox, oy, floorZ)
    local snapshot = cache.ready
    if not snapshot or cache.gx ~= floor(ox) or cache.gy ~= floor(oy) or cache.z ~= floorZ
            or cache.cell ~= activeCell(player) then return nil end
    local shapes = snapshot.shapes
    for i = #shapes, snapshot.tileCount + 1, -1 do shapes[i] = nil end
    -- Tile boxes use player-relative metres. Vehicle boxes use their own rotated space and are rebuilt below.
    if ox ~= snapshot.x or oy ~= snapshot.y then
        local dx, dy = (snapshot.x - ox) * METRES_PER_CELL, (snapshot.y - oy) * METRES_PER_CELL
        for i = 1, snapshot.tileCount do
            local lo, hi = shapes[i].lo, shapes[i].hi
            lo[1], lo[2] = lo[1] + dx, lo[2] + dy
            hi[1], hi[2] = hi[1] + dx, hi[2] + dy
        end
        snapshot.x, snapshot.y = ox, oy
    end
    appendDynamicShapes(cache.cell, shapes, ox, oy, floorZ, snapshot.vehicles)
    return shapes
end

local function intersectBox(ox, oy, oz, dx, dy, dz, range, s)
    local lx, ly = ox, oy
    local ldx, ldy = dx, dy
    if s.space then
        local b = s.space
        local rx, ry = ox - b.x, oy - b.y
        lx = rx * b.fy - ry * b.fx
        ly = rx * b.fx + ry * b.fy
        ldx = dx * b.fy - dy * b.fx
        ldy = dx * b.fx + dy * b.fy
    end

    local enter, leave = 0.0, range
    local hitAxis, hitSign = 0, 0
    for axis = 1, 3 do
        local o = axis == 1 and lx or (axis == 2 and ly or oz)
        local d = axis == 1 and ldx or (axis == 2 and ldy or dz)
        local lo, hi = s.lo[axis], s.hi[axis]
        if abs(d) < 1e-8 then
            -- The same closed interval as the slab test below: a ray that misses a box by a hair on one axis (a
            -- forward of (1.19e-8, -1), the game's own north, on a boundary of two drawn segments) must not start
            -- inside it on the next, parallel ray (run3: the second check aborted on the taller neighbour).
            if o < lo or o > hi then return nil end
        else
            local t1 = (lo - o) / d
            local t2 = (hi - o) / d
            local sgn = -1.0
            if t1 > t2 then t1, t2 = t2, t1; sgn = 1.0 end
            if t1 > enter then
                enter = t1
                hitAxis = axis
                hitSign = sgn
            end
            if t2 < leave then leave = t2 end
            if enter > leave + EPS then return nil end
        end
    end
    if leave < EPS or enter > range then return nil end

    local nx, ny, nz = 0.0, 0.0, 0.0
    if hitAxis == 0 then
        local len = sqrt(dx * dx + dy * dy + dz * dz)
        if len > 1e-8 then nx, ny, nz = -dx / len, -dy / len, -dz / len else nz = 1.0 end
        return 0.0, nx, ny, nz
    elseif hitAxis == 1 then
        nx = hitSign
    elseif hitAxis == 2 then
        ny = hitSign
    else
        nz = hitSign
    end

    if s.space and (hitAxis == 1 or hitAxis == 2) then
        local b = s.space
        nx, ny = nx * b.fy + ny * b.fx, -nx * b.fx + ny * b.fy
    end
    if hitAxis == 3 and hitSign > 0 and s.slopeNz then
        local snz = clamp(s.slopeNz, 0.0, 1.0)
        local horiz = sqrt(max(0.0, 1.0 - snz * snz))
        local fLen = sqrt(dx * dx + dy * dy)
        local sx, sy = fLen > 1e-6 and (-dx / fLen) or 1.0, fLen > 1e-6 and (-dy / fLen) or 0.0
        nx, ny, nz = sx * horiz, sy * horiz, snz
        local nlen = sqrt(nx * nx + ny * ny + nz * nz)
        if nlen > 1e-8 then nx, ny, nz = nx / nlen, ny / nlen, nz / nlen end
    end
    return max(0.0, enter), nx, ny, nz
end

local function raycastMetric(shapes, ox, oy, oz, dx, dy, dz, range, skipGround)
    local bestT = nil
    local bestHit = nil
    for i = 1, #shapes do
        local s = shapes[i]
        if not (skipGround and s.surfaceKind == 'ground')
                and (dz ~= 0 or (oz >= s.lo[3] and oz <= s.hi[3])) then
            local t, nx, ny, nz = intersectBox(ox, oy, oz, dx, dy, dz, range, s)
            if t and (bestT == nil or t < bestT) then
                bestT = t
                bestHit = {
                    distance = t,
                    x = ox + dx * t,
                    y = oy + dy * t,
                    z = oz + dz * t,
                    nx = nx,
                    ny = ny,
                    nz = nz,
                    surfaceKind = s.surfaceKind,
                    shape = s,
                }
            end
        end
    end
    return bestHit
end

-- ---------------------------------------------------------------------------
-- Tarkov 3-Path Point Detection (Prone Bipod, Horizontal Top, Vertical Edge)
-- ---------------------------------------------------------------------------

function M.approachDuration(distanceMetres, deltaYawDeg, deltaPitchDeg, isProne)
    if isProne then return MOV.minApproachTime end
    local t = clamp((distanceMetres or 0.6) / max(0.1, DET.edgeDetectionDistance), 0.0, 1.0)
    local base = MOV.minApproachTime + (MOV.maxApproachTime - MOV.minApproachTime) * t
    local angleScale = 1.0 + (abs(deltaYawDeg or 0.0) + abs(deltaPitchDeg or 0.0)) * MOV.approachAngleModifier
    return clamp(base * angleScale, MOV.minApproachTime, MOV.maxApproachTime)
end

local function toPzPoint(ox, oy, floorZ, mx, my, mz)
    return makeVec3(
        ox + mx / METRES_PER_CELL,
        oy + my / METRES_PER_CELL,
        floorZ + mz / METRES_PER_LEVEL
    )
end

local function detectProneBipod(shapes, ox, oy, floorZ, yawRad, pitchDeg, winfo)
    if not winfo.hasBipod or not winfo.bipodDef then return nil, 'prone_requires_bipod' end
    local fx, fy = cos(yawRad), sin(yawRad)
    local reach = clamp(winfo.pivotArmMetres, 0.45, min(0.95, DET.edgeDetectionDistance - 0.1))

    local chestZ = PZ.proneBipodOriginHeightMetres
    local frontHit = raycastMetric(shapes, 0.0, 0.0, chestZ, fx, fy, 0.0, reach + 0.12, true)
    local probeDist = reach
    if frontHit then
        local clearAbove = raycastMetric(shapes, 0.0, 0.0, DET.proneCastDistance + 0.02, fx, fy, 0.0, frontHit.distance + 0.06, true)
        if clearAbove then
            return nil, 'no_surface'
        end
        probeDist = frontHit.distance + 0.025
    end
    if probeDist > DET.edgeDetectionDistance then return nil, 'no_surface' end

    local castTop = DET.proneCastDistance - 0.01
    local downHit = raycastMetric(shapes, fx * probeDist, fy * probeDist, castTop, 0.0, 0.0, -1.0, DET.proneCastDistance + 0.05, false)
    if not downHit or downHit.distance <= 1e-5 then return nil, 'no_surface' end
    if downHit.nz < DET.maxProneMountAngleDotDelta then return nil, 'steep_slope' end

    local bdef = winfo.bipodDef
    local pitchLo, pitchHi = bdef.pitchLimitProne[1], bdef.pitchLimitProne[2]
    if pitchDeg < pitchLo - MOV.maxPitchLimitExcess or pitchDeg > pitchHi + MOV.maxPitchLimitExcess then
        return nil, 'pitch_excess'
    end

    local isRaised = downHit.surfaceKind ~= 'ground' and downHit.z > 0.03
    local kind = isRaised and 'bipod_surface' or 'bipod_ground'
    local contactZ = downHit.z
    local yawDeg = wrapDeg(yawRad * DEG)
    return {
        kind = kind,
        phase = 'enter',
        u = 0.0,
        weight = 0.0,
        point = toPzPoint(ox, oy, floorZ, downHit.x, downHit.y, contactZ),
        normal = makeVec3(downHit.nx, downHit.ny, downHit.nz),
        yaw = yawDeg,
        yawLimits = makeRange(bdef.yawLimitProne[1], bdef.yawLimitProne[2]),
        pitchLimits = makeRange(pitchLo, pitchHi),
        height = downHit.z,
        bipod = winfo.bipodTpl,
        bipodTpl = winfo.bipodTpl,
        bipodPath = winfo.bipodPath,
        weaponKey = winfo.key,
        weaponId = winfo.weaponId,
        side = isRaised and 'top' or 'ground',
        surfaceKind = isRaised and downHit.surfaceKind or 'ground',
        supportBox = downHit.shape,
        distance = probeDist,
        approachTime = M.approachDuration(probeDist, 0.0, 0.0, true),
    }, nil
end

-- The flat top a weapon rests on, as the rectangle its rest point may travel over (MountPose.java restOnTop): the
-- box the contact lies on, joined with the boxes that continue it in a straight line at the same height and width
-- (a low wall is one box per tile), and cut to TOP_REACH around the contact. Returns {cx, cy, ux, uy, hu, hv} -
-- centre and half extents in world cells, (ux, uy) the unit axis of hu - and the boxes it is made of; nil for a
-- sloped top or a contact that is not on the top of its box, which keep the fixed contact point.
local TOP_REACH = 0.65
local TOP_SAME = 1e-3
local LOW_CONTINUOUS_TOPS = {
    fence = true,
    railing = true,
    low_wall = true,
    sandbag = true,
}

local function supportTop(shapes, hit, ox, oy)
    local shape = hit and hit.shape
    if type(shape) ~= 'table' or not shape.lo or not shape.hi or shape.slopeNz ~= nil then return nil end
    local topZ = shape.hi[3]
    if not isFinite(topZ) or abs(hit.z - topZ) > TOP_SAME then return nil end
    local lo1, hi1, lo2, hi2 = shape.lo[1], shape.hi[1], shape.lo[2], shape.hi[2]
    local baseZ = shape.lo[3]
    local boxes = { shape }
    local b = shape.space
    local hx, hy = hit.x, hit.y
    if b then
        local rx, ry = hit.x - b.x, hit.y - b.y
        hx, hy = rx * b.fy - ry * b.fx, rx * b.fx + ry * b.fy
    else
        local minTopZ, maxTopZ, alongGap = topZ - TOP_SAME, topZ + TOP_SAME, TOP_SAME
        if LOW_CONTINUOUS_TOPS[shape.surfaceKind] then
            minTopZ = max(0.35, topZ - 0.35)
            maxTopZ = min(DET.gridMaxHeight + 0.15, topZ + 0.30)
            alongGap = 0.16
        elseif shape.surfaceKind == 'window_frame' then
            minTopZ = max(0.35, topZ - 0.08)
            maxTopZ = min(DET.gridMaxHeight + 0.15, topZ + 0.06)
        end
        local joined = { [shape] = true }
        for _ = 1, 16 do
            local grew = false
            for i = 1, #shapes do
                local s = shapes[i]
                if not joined[s] and s.space == nil and s.slopeNz == nil and s.surfaceKind == shape.surfaceKind
                    and abs(s.lo[3] - baseZ) <= TOP_SAME
                    and s.hi[3] >= minTopZ and s.hi[3] <= maxTopZ then
                    local alongX = abs(s.lo[2] - lo2) <= TOP_SAME and abs(s.hi[2] - hi2) <= TOP_SAME
                        and s.lo[1] <= hi1 + alongGap and s.hi[1] >= lo1 - alongGap
                    local alongY = abs(s.lo[1] - lo1) <= TOP_SAME and abs(s.hi[1] - hi1) <= TOP_SAME
                        and s.lo[2] <= hi2 + alongGap and s.hi[2] >= lo2 - alongGap
                    if alongX then
                        lo1, hi1 = min(lo1, s.lo[1]), max(hi1, s.hi[1])
                    elseif alongY then
                        lo2, hi2 = min(lo2, s.lo[2]), max(hi2, s.hi[2])
                    end
                    if alongX or alongY then
                        joined[s] = true
                        boxes[#boxes + 1] = s
                        grew = true
                    end
                end
            end
            if not grew then break end
        end
    end
    lo1, hi1 = max(lo1, hx - TOP_REACH), min(hi1, hx + TOP_REACH)
    lo2, hi2 = max(lo2, hy - TOP_REACH), min(hi2, hy + TOP_REACH)
    if not (hi1 >= lo1 and hi2 >= lo2) then return nil end
    local cx, cy = (lo1 + hi1) * 0.5, (lo2 + hi2) * 0.5
    local ux, uy = 1.0, 0.0
    if b then
        cx, cy = b.x + cx * b.fy + cy * b.fx, b.y - cx * b.fx + cy * b.fy
        ux, uy = b.fy, -b.fx
    end
    return {
        ox + cx / METRES_PER_CELL, oy + cy / METRES_PER_CELL, ux, uy,
        (hi1 - lo1) * 0.5 / METRES_PER_CELL, (hi2 - lo2) * 0.5 / METRES_PER_CELL,
    }, boxes
end

function M.supportTopAt(player, px, py, pz, height, surfaceKind)
    if not player or not (isFinite(px) and isFinite(py) and isFinite(pz) and isFinite(height)) then return nil end
    if type(player.getX) ~= 'function' or type(player.getY) ~= 'function' or type(player.getZ) ~= 'function' then
        return nil
    end
    local ox, oy, oz = player:getX(), player:getY(), player:getZ()
    if not (isFinite(ox) and isFinite(oy) and isFinite(oz)) then return nil end
    local floorZ = floor(oz + 0.01)
    if abs((pz - floorZ) * METRES_PER_LEVEL - height) > 0.025 then return nil end
    local shapes = M.collectScene(player, ox, oy, floorZ)
    local mx, my = (px - ox) * METRES_PER_CELL, (py - oy) * METRES_PER_CELL
    local tol = 0.015
    local bestShape, bestErr = nil, math.huge
    for i = 1, #shapes do
        local s = shapes[i]
        if s and s.lo and s.hi and s.surfaceKind ~= 'ground' and s.slopeNz == nil then
            if type(surfaceKind) ~= 'string' or surfaceKind == '' or s.surfaceKind == surfaceKind then
                local topZ = s.hi[3]
                if isFinite(topZ) and topZ <= DET.gridMaxHeight + 0.30 then
                    local zTol = s.heightSource == 'constant' and 0.30 or 0.025
                    local zErr = abs(topZ - height)
                    if zErr <= zTol then
                        local lx, ly = mx, my
                        if s.space then
                            local b = s.space
                            local rx, ry = mx - b.x, my - b.y
                            lx = rx * b.fy - ry * b.fx
                            ly = rx * b.fx + ry * b.fy
                        end
                        if lx >= s.lo[1] - tol and lx <= s.hi[1] + tol
                            and ly >= s.lo[2] - tol and ly <= s.hi[2] + tol
                            and zErr < bestErr then
                            bestShape = s
                            bestErr = zErr
                        end
                    end
                end
            end
        end
    end
    if not bestShape then return nil end
    local top = supportTop(shapes, { shape = bestShape, x = mx, y = my, z = bestShape.hi[3] }, ox, oy)
    return top
end

-- Both initial ray grids lie inside this horizontal strip. Keep scene order for equal-distance hits.
-- Secondary rays and joined tops still use the full scene, including boxes outside the strip.
local function gridCandidates(shapes, yawRad)
    local fx, fy = cos(yawRad), sin(yawRad)
    local rx, ry = fx * DET.raycastDistance, fy * DET.raycastDistance
    local half = DET.horizontalGridSize * 0.5
    local padX, padY = abs(fy) * half + EPS, abs(fx) * half + EPS
    local x0, x1 = min(0, rx) - padX, max(0, rx) + padX
    local y0, y1 = min(0, ry) - padY, max(0, ry) + padY
    local out = {}
    for i = 1, #shapes do
        local s = shapes[i]
        local lo, hi = s.lo, s.hi
        if s.surfaceKind ~= 'ground' and hi[3] >= DET.gridMinHeight - EPS and lo[3] <= DET.gridMaxHeight + EPS
                and (s.space or (hi[1] >= x0 and lo[1] <= x1 and hi[2] >= y0 and lo[2] <= y1)) then
            out[#out + 1] = s
        end
    end
    return out
end

local function detectHorizontalSurface(shapes, grid, ox, oy, floorZ, yawRad, pitchDeg, stance, winfo)
    if #grid == 0 then return nil end
    local fx, fy = cos(yawRad), sin(yawRad)
    local refH = stance == 'crouch' and PZ.crouchWeaponHeightMetres or PZ.standWeaponHeightMetres
    -- Tarkov 0.16.9 _EBF2._E003 (FindMountingPoint from TryMountWeapon, baseHeight = MovementContext.TransformPosition.y):
    -- the vertical grid spans VerticalGridSize around the grid root's height above the feet, clamped into
    -- [GridMinHeight, GridMaxHeight] + MountingRotationCenter.z. The grid root here is the stance's weapon height
    -- (refH); the rotation-centre offset is 0. Sampled at <= VerticalGridSize / VerticalGridStepsAmount (0.05 m)
    -- spacing so SecondCheckVerticalGridOffset (0.05 m) and SecondCheckVerticalDistance (0.07 m) bracket every ledge.
    local halfGrid = DET.verticalGridSize * 0.5
    local topGrid = clamp(refH + halfGrid, DET.gridMinHeight, DET.gridMaxHeight)
    local botGrid = clamp(refH - halfGrid, DET.gridMinHeight, DET.gridMaxHeight)
    local targetStep = DET.verticalGridSize / max(1, DET.verticalGridStepsAmount)
    local span = max(0.01, topGrid - botGrid)
    local steps = max(DET.verticalGridStepsAmount, ceil(span / targetStep) + 1)

    local hits = {}
    for i = 1, steps do
        local z = topGrid - span * (i - 1) / (steps - 1)
        hits[i] = raycastMetric(grid, 0.0, 0.0, z, fx, fy, 0.0, DET.raycastDistance, true) or false
    end

    local bestHit = nil
    local bestDistToRef = math.huge
    local bestIdx = 0
    for i = 1, steps do
        local h = hits[i]
        if h and h.distance <= DET.edgeDetectionDistance then
            local prev = i > 1 and hits[i - 1] or false
            local topEdge = (i == 1) or (not prev) or (prev.distance > DET.edgeDetectionDistance)
            local stepCloser = (bestHit ~= nil) and (bestIdx == i - 1)
                and ((bestHit.distance - h.distance) > DET.edgeDetectionDistance * 0.2)
            local distToRef = abs(h.z - refH)
            if (topEdge and distToRef < bestDistToRef) or stepCloser then
                bestHit = h
                bestDistToRef = distToRef
                bestIdx = i
            end
        end
    end

    if not bestHit then return nil end

    local clearZ = bestHit.z + DET.secondCheckVerticalGridOffset
    local blockedForward = raycastMetric(
        shapes,
        bestHit.x - fx * 0.005,
        bestHit.y - fy * 0.005,
        clearZ,
        fx, fy, 0.0,
        DET.secondCheckVerticalGridSize + 0.01,
        true
    )
    if blockedForward then return nil end

    local blockedLine = raycastMetric(shapes, 0.0, 0.0, clearZ, fx, fy, 0.0, bestHit.distance + 0.02, true)
    if blockedLine then return nil end

    local subSteps = max(2, DET.secondCheckVerticalGridStepsAmount)
    local bestTop = nil
    for j = 1, subSteps do
        local stepFwd = (j - 1) * (DET.secondCheckVerticalGridSize / subSteps) + 0.008
        local px = bestHit.x + fx * stepFwd
        local py = bestHit.y + fy * stepFwd
        local dh = raycastMetric(shapes, px, py, clearZ, 0.0, 0.0, -1.0, DET.secondCheckVerticalDistance + 0.02, true)
        if dh then
            if dh.distance <= 1e-5 then
                bestTop = nil
                break
            end
            -- Tarkov's second check keeps the highest near-horizontal top above the first hit; it does not clamp
            -- it to the grid, so a top up to SecondCheckVerticalGridOffset above GridMaxHeight still mounts.
            if dh.nz >= DET.maxHorizontalMountAngleDotDelta
                and dh.z > bestHit.z
                and (bestTop == nil or dh.z > bestTop.z) then
                bestTop = dh
            end
        end
    end

    if not bestTop then return nil end
    local horizDist = sqrt(bestTop.x * bestTop.x + bestTop.y * bestTop.y)
    if horizDist > DET.edgeDetectionDistance + DET.secondCheckVerticalGridSize + 1e-4 then return nil end

    local useBipod = winfo.hasBipod == true
    if not useBipod and not winfo.mountEnabled then return nil end

    local pitchLim = useBipod and MOV.pitchLimitHorizontalBipod or MOV.pitchLimitHorizontal
    if pitchDeg < pitchLim[1] - MOV.maxPitchLimitExcess or pitchDeg > pitchLim[2] + MOV.maxPitchLimitExcess then
        return nil
    end

    local yawHalf = M.horizontalYawHalfLimit(winfo.pivotArmMetres)
    local contactZ = bestTop.z
    local yawDeg = wrapDeg(yawRad * DEG)
    local deltaPitch = 0.0
    if pitchDeg < pitchLim[1] or pitchDeg > pitchLim[2] then
        deltaPitch = abs(pitchDeg)
    end
    local top, topBoxes = supportTop(shapes, bestTop, ox, oy)

    return {
        kind = useBipod and 'bipod_surface' or 'surface',
        phase = 'enter',
        u = 0.0,
        weight = 0.0,
        point = toPzPoint(ox, oy, floorZ, bestTop.x, bestTop.y, contactZ),
        normal = makeVec3(bestTop.nx, bestTop.ny, bestTop.nz),
        yaw = yawDeg,
        yawLimits = makeRange(-yawHalf, yawHalf),
        pitchLimits = makeRange(pitchLim[1], pitchLim[2]),
        height = bestTop.z,
        bipod = useBipod and winfo.bipodTpl or nil,
        bipodTpl = useBipod and winfo.bipodTpl or nil,
        bipodPath = useBipod and winfo.bipodPath or nil,
        weaponKey = winfo.key,
        weaponId = winfo.weaponId,
        side = 'top',
        surfaceKind = bestTop.surfaceKind,
        edgeSide = bestTop.shape and bestTop.shape.edgeSide or nil,
        supportBox = bestTop.shape,
        top = top,
        topBoxes = topBoxes,
        heightSource = bestTop.shape and bestTop.shape.heightSource or nil,
        sprite = bestTop.shape and bestTop.shape.sprite or nil,
        distance = horizDist,
        approachTime = M.approachDuration(horizDist, 0.0, deltaPitch, false),
    }
end

local MEASURED_VERTICAL_SOURCES = { table = true, mask = true, trim = true }
local VISIBILITY_PROOF_KINDS = {
    wall_edge = true, low_wall = true, fence = true, railing = true, tall_fence = true,
    door = true, door_frame = true, window_frame = true, barricade = true,
}

function M.verticalSupportVisible(player, shape, contactHeight)
    if type(shape) ~= 'table' or type(shape.hi) ~= 'table' or not isFinite(contactHeight) then
        return false, 'height'
    end
    local top = isFinite(shape.visibleTop) and shape.visibleTop or shape.hi[3]
    if not isFinite(top) or top + 1e-6 < contactHeight then return false, 'height' end
    local kind = shape.surfaceKind
    if not VISIBILITY_PROOF_KINDS[kind] then return true, nil end
    if not MEASURED_VERTICAL_SOURCES[shape.heightSource] then return false, 'height_source' end
    local sq, side = shape.sourceSquare, shape.edgeSide
    if not sq or (side ~= 'N' and side ~= 'W' and side ~= 'D') then return false, 'proof' end
    local localPlayer = player ~= nil and (not player.isLocalPlayer or player:isLocalPlayer()) or false
    if localPlayer and not M.isLocalViewpoint(player) then
        if type(sq.getPlayerCutawayFlag) ~= 'function' then return false, 'cutaway_api' end
        local playerNum = type(player.getPlayerNum) == 'function' and player:getPlayerNum() or 0
        local now = type(getTimestampMs) == 'function' and getTimestampMs() or 0
        local ok, flags = pcall(sq.getPlayerCutawayFlag, sq, playerNum, now)
        if not ok or not isFinite(flags) then return false, 'cutaway_api' end
        local cutN, cutW = flags % 2 >= 1, flags % 4 >= 2
        if (side == 'N' and cutN) or (side == 'W' and cutW) or (side == 'D' and (cutN or cutW)) then
            return false, 'cutaway'
        end
    end
    return true, nil
end

local function detectVerticalEdge(player, shapes, grid, ox, oy, floorZ, yawRad, pitchDeg, stance, winfo)
    if not winfo.mountEnabled then return nil end
    local fx, fy = cos(yawRad), sin(yawRad)
    local rx, ry = -fy, fx -- Player right in PZ (+East, +South)

    local refH, restWhy = M.weaponRestHeight(player, winfo, 'surface', stance)
    if not refH then return nil, restWhy end
    if #grid == 0 then return nil end
    local zProbe = clamp(refH, DET.gridMinHeight, DET.gridMaxHeight - DET.horizontalGridFromTopOffset)
    local steps = max(3, DET.horizontalGridStepsAmount)
    local halfSpan = DET.horizontalGridSize * 0.5
    local stepSize = DET.horizontalGridSize / (steps - 1)

    local hits = {}
    local minDotFwd = 1.0
    for i = 1, steps do
        local lat = halfSpan - (i - 1) * stepSize
        local sx, sy = rx * lat, ry * lat
        local h = raycastMetric(grid, sx, sy, zProbe, fx, fy, 0.0, DET.raycastDistance, true)
        hits[i] = h or false
        if h and i > 1 and i < steps and h.distance <= DET.edgeDetectionDistance then
            local df = h.nx * fx + h.ny * fy
            if df < minDotFwd then minDotFwd = df end
        end
    end

    local hasBoth = {}
    local blockedDot = {}
    for i = 2, steps - 1 do
        hasBoth[i] = (hits[i - 1] ~= false) and (hits[i + 1] ~= false)
        local h = hits[i]
        if h and abs((h.nx * fx + h.ny * fy) - minDotFwd) > 0.02 then
            blockedDot[i] = true
        end
    end

    local centerIdx = floor((steps + 1) * 0.5)
    local bestK, bestCenterDist, bestHit, sideDir = nil, math.huge, nil, nil
    for k = 2, steps - 1 do
        local h = hits[k]
        if h and not blockedDot[k]
            and abs(h.nz) <= DET.maxVerticalMountAngleDotDelta
            and h.distance <= DET.edgeDetectionDistance then
            local rightOpen = (hits[k - 1] == false) and not hasBoth[k - 1]
            local leftOpen = (hits[k + 1] == false) and not hasBoth[k + 1]
            if rightOpen or leftOpen then
                local cdist = abs(k - centerIdx)
                if bestK == nil or cdist < bestCenterDist or (cdist == bestCenterDist and h.distance < bestHit.distance) then
                    bestK = k
                    bestCenterDist = cdist
                    bestHit = h
                    sideDir = rightOpen and 'right' or 'left'
                end
            end
        end
    end

    if not bestHit then return nil end
    local visible = M.verticalSupportVisible(player, bestHit.shape, refH)
    if not visible then return nil, 'support_not_visible' end

    local nlen = sqrt(bestHit.nx * bestHit.nx + bestHit.ny * bestHit.ny)
    if nlen < 1e-5 then return nil end
    local wnx, wny = bestHit.nx / nlen, bestHit.ny / nlen

    if (wnx * fx + wny * fy) > -0.50 then return nil end

    local oxDir = sideDir == 'right' and rx or -rx
    local oyDir = sideDir == 'right' and ry or -ry
    local proj = oxDir * wnx + oyDir * wny
    local tx, ty = oxDir - proj * wnx, oyDir - proj * wny
    local tlen = sqrt(tx * tx + ty * ty)
    if tlen < 1e-5 then return nil end
    tx, ty = tx / tlen, ty / tlen

    local cOx = bestHit.x + (tx + wnx) * DET.checkWallOffset
    local cOy = bestHit.y + (ty + wny) * DET.checkWallOffset
    local blockedOpening = raycastMetric(shapes, cOx, cOy, zProbe, -wnx, -wny, 0.0, DET.checkWallOffset, true)
    if blockedOpening then return nil end

    local sOx = bestHit.x - wnx * DET.checkHorizontalSecondaryOffset + tx * DET.checkWallOffset
    local sOy = bestHit.y - wny * DET.checkHorizontalSecondaryOffset + ty * DET.checkWallOffset
    local sideHit = raycastMetric(shapes, sOx, sOy, zProbe, -tx, -ty, 0.0, DET.checkWallOffset + 0.05, true)
    local edgeAdvance = DET.checkWallOffset
    if sideHit and abs(sideHit.nz) <= DET.maxVerticalMountAngleDotDelta then
        edgeAdvance = max(0.0, DET.checkWallOffset - sideHit.distance)
    end

    local diagX, diagY = tx + wnx, ty + wny
    local diagLen = sqrt(diagX * diagX + diagY * diagY)
    if diagLen > 1e-5 then diagX, diagY = diagX / diagLen, diagY / diagLen end

    local mx = bestHit.x + tx * edgeAdvance + diagX * DET.pointVerticalMountOffset
    local my = bestHit.y + ty * edgeAdvance + diagY * DET.pointVerticalMountOffset
    local shape = bestHit.shape
    if shape and shape.lo and shape.hi then
        if shape.space then
            local b = shape.space
            local dx, dy = mx - b.x, my - b.y
            local lx = clamp(dx * b.fy - dy * b.fx, shape.lo[1], shape.hi[1])
            local ly = clamp(dx * b.fx + dy * b.fy, shape.lo[2], shape.hi[2])
            mx = b.x + lx * b.fy + ly * b.fx
            my = b.y - lx * b.fx + ly * b.fy
        else
            mx = clamp(mx, shape.lo[1], shape.hi[1])
            my = clamp(my, shape.lo[2], shape.hi[2])
        end
    end
    local plane = wnx * bestHit.x + wny * bestHit.y
    if abs(wnx) >= abs(wny) and abs(wnx) > 1e-8 then
        mx = (plane - wny * my) / wnx
    elseif abs(wny) > 1e-8 then
        my = (plane - wnx * mx) / wny
    end
    local horizDist = sqrt(mx * mx + my * my)

    local wallFacingYawDeg = wrapDeg(atan2(-wny, -wnx) * DEG)
    local yawLo = sideDir == 'right' and 0.0 or -MOV.maxVerticalMountAngle
    local yawHi = sideDir == 'right' and MOV.maxVerticalMountAngle or 0.0
    local deltaYawDeg = wrapDeg((yawRad * DEG) - wallFacingYawDeg)
    if deltaYawDeg < yawLo - MOV.maxYawLimitExcess or deltaYawDeg > yawHi + MOV.maxYawLimitExcess then
        return nil
    end

    local pitchLo, pitchHi = MOV.pitchLimitVertical[1], MOV.pitchLimitVertical[2]
    if pitchDeg < pitchLo - MOV.maxPitchLimitExcess or pitchDeg > pitchHi + MOV.maxPitchLimitExcess then
        return nil
    end

    return {
        kind = 'surface',
        phase = 'enter',
        u = 0.0,
        weight = 0.0,
        point = toPzPoint(ox, oy, floorZ, mx, my, refH),
        normal = makeVec3(wnx, wny, 0.0),
        yaw = wallFacingYawDeg,
        yawLimits = makeRange(yawLo, yawHi),
        pitchLimits = makeRange(pitchLo, pitchHi),
        height = refH,
        bipod = nil,
        bipodTpl = nil,
        bipodPath = nil,
        weaponKey = winfo.key,
        weaponId = winfo.weaponId,
        side = sideDir,
        surfaceKind = bestHit.surfaceKind == 'wall_edge' and 'wall_edge' or bestHit.surfaceKind,
        supportBox = bestHit.shape,
        distance = horizDist,
        approachTime = M.approachDuration(horizDist, deltaYawDeg, 0.0, false),
    }
end

function M.can(player, ignoreAim, hintScene)
    if not player then return nil, 'no_player' end
    if M.isLoadingMagazine(player) then return nil, 'magazine_loading' end
    local stance = M.stance(player)
    if stance ~= 'stand' and stance ~= 'crouch' and stance ~= 'prone' then
        return nil, 'stance'
    end
    local winfo, werr = M.weaponInfo(player, false)
    if not winfo then return nil, werr or 'unavailable' end

    if not ignoreAim and stance ~= 'prone' and not M.isAiming(player) then
        return nil, 'not_aiming'
    end

    if type(player.getX) ~= 'function' or type(player.getY) ~= 'function' or type(player.getZ) ~= 'function' then
        return nil, 'invalid_position'
    end
    local ox, oy, oz = player:getX(), player:getY(), player:getZ()
    if not (isFinite(ox) and isFinite(oy) and isFinite(oz)) then return nil, 'invalid_position' end
    local floorZ = floor(oz + 0.01)
    local yawRad = M.lookYawRad(player)
    local pitchDeg = M.lookPitchDeg(player)
    if stance == 'prone' and not winfo.hasBipod then return nil, 'prone_requires_bipod' end
    local shapes
    if hintScene then
        shapes = hintShapes(hintScene, player, ox, oy, floorZ)
        if not shapes then return nil, 'scene_pending' end
    else
        shapes = M.collectScene(player, ox, oy, floorZ)
    end

    if stance == 'prone' then
        local cand, why = detectProneBipod(shapes, ox, oy, floorZ, yawRad, pitchDeg, winfo)
        if not cand then return nil, why end
        return settlePosture(player, cand, stance, winfo)
    end

    local refused = nil
    local grid = gridCandidates(shapes, yawRad)
    if hintScene and #grid == 0 then return nil, 'no_surface' end
    local horiz = detectHorizontalSurface(shapes, grid, ox, oy, floorZ, yawRad, pitchDeg, stance, winfo)
    if horiz then
        local cand, why = settlePosture(player, horiz, stance, winfo)
        if cand then cand, why = settleReach(player, cand, stance) end
        if cand then return cand, nil end
        refused = why
    end
    local vert, vertWhy = detectVerticalEdge(player, shapes, grid, ox, oy, floorZ, yawRad, pitchDeg, stance, winfo)
    if vert then
        local cand, why = settlePosture(player, vert, stance, winfo)
        if cand then cand, why = settleReach(player, cand, stance) end
        if cand then return cand, nil end
        refused = refused or why
    else
        refused = refused or vertWhy
    end
    return nil, refused or 'no_surface'
end

-- ---------------------------------------------------------------------------
-- State Machine (enter -> mounted -> exit -> nil) & Remote Player Storage
-- ---------------------------------------------------------------------------

local function playerOnlineId(player)
    if not player or type(player.getOnlineID) ~= 'function' then return nil end
    local ok, id = pcall(player.getOnlineID, player)
    if ok and isFinite(id) and id >= 0 then return id end
    return nil
end

function M.state(player)
    if not player then return nil end
    local st = M.states[player]
    if st then return st end
    local oid = playerOnlineId(player)
    if oid ~= nil then
        return M.onlineStates[oid]
    end
    return nil
end

function M.setRemoteState(player, onlineId, st)
    if player then
        M.states[player] = st
    end
    if isFinite(onlineId) and onlineId >= 0 then
        M.onlineStates[onlineId] = st
    end
end

function M.clearState(player, onlineId)
    if player then M.states[player] = nil end
    local oid = onlineId or playerOnlineId(player)
    if oid ~= nil then M.onlineStates[oid] = nil end
end

function M.tryMount(player, opts)
    if not player then return nil, 'no_player' end
    local existing = M.states[player]
    if existing and existing.phase ~= 'exit' then
        return existing, 'already_mounted'
    end

    local winfo, werr = M.weaponInfo(player, false)
    if not winfo then
        if werr ~= 'not_efz' and werr ~= 'no_player' then
            M.emit('blocked', player, werr or 'unavailable')
        end
        return nil, werr or 'not_efz'
    end

    local stance = M.stance(player)
    if stance ~= 'stand' and stance ~= 'crouch' and stance ~= 'prone' then
        M.emit('blocked', player, 'stance')
        return nil, 'stance'
    end

    local requireAim = not (opts and opts.requireAim == false)
    local aiming = M.isAiming(player)
    if requireAim and stance ~= 'prone' and not aiming then
        M.emit('blocked', player, 'not_aiming')
        return nil, 'not_aiming'
    end

    -- An external candidate is only a hint: eligibility and support evidence always come from the current scene.
    local cand, cerr = M.can(player, not requireAim)
    if not cand then
        local why = cerr or 'no_surface'
        M.emit('blocked', player, why)
        return nil, why
    end

    -- Tarkov's pose level from the contact (M.mountPosture): a crouched player stands up for a top the crouched eye
    -- cannot look over. An automatic mount never moves the body; it is refused instead.
    local posture = cand.posture or stance
    if posture ~= stance then
        if (opts and opts.auto == true) or posture ~= 'stand' or type(player.setSneaking) ~= 'function' then
            M.emit('blocked', player, 'sight_above_eye')
            return nil, 'sight_above_eye'
        end
        pcall(player.setSneaking, player, false)
        if M.stance(player) ~= posture then
            M.emit('blocked', player, 'stance')
            return nil, 'stance'
        end
    end

    local now = nowSeconds()
    local approach = max(0.001, cand.approachTime or MOV.approachTime)
    local yawDeg = cand.yaw
    local yLo, yHi, pLo, pHi = naturalLimits(player, cand, cand.yawLimits[1], cand.yawLimits[2],
        cand.pitchLimits[1], cand.pitchLimits[2])
    local curYawDeg = M.lookYawDeg(player)
    local curPitchDeg = M.lookPitchDeg(player)

    local st = {
        kind = cand.kind,
        phase = 'enter',
        u = 0.0,
        weight = 0.0,
        point = makeVec3(cand.point[1], cand.point[2], cand.point[3]),
        normal = makeVec3(cand.normal[1], cand.normal[2], cand.normal[3]),
        yaw = yawDeg,
        yawLimits = makeRange(yLo, yHi),
        pitchLimits = makeRange(pLo, pHi),
        height = cand.height,
        bipod = cand.bipod,
        bipodTpl = cand.bipod,
        bipodPath = cand.bipodPath,
        weaponKey = cand.weaponKey,
        weaponId = cand.weaponId,
        weaponRef = winfo.gun,
        side = cand.side,
        surfaceKind = cand.surfaceKind,
        edgeSide = cand.edgeSide,
        supportBox = cand.supportBox,
        top = cand.top,
        topBoxes = cand.topBoxes,
        reach = cand.reach,
        supportCheckElapsed = 0.0,
        heightSource = cand.heightSource,
        sprite = cand.sprite,
        stance = posture,
        raisedFrom = posture ~= stance and stance or nil,
        sightAbove = cand.sightAbove,
        sightLine = cand.sightLine,
        eyeHeight = cand.eyeHeight,
        anchorX = player:getX(),
        anchorY = player:getY(),
        anchorZ = player:getZ(),
        approachTime = approach,
        exitTime = MOV.exitTime,
        phaseElapsed = 0.0,
        lastTickAt = now,
        autoMounted = (opts and opts.auto == true) or false,
        adsCoupled = (stance ~= 'prone') or (opts and opts.auto == true) or aiming,
        yawExcess = 0.0,
        pitchExcess = 0.0,
        manipulating = false,
        clampedYaw = wrapDeg(yawDeg + clamp(wrapDeg(curYawDeg - yawDeg), yLo, yHi)),
        lockedBodyYaw = M.isLocalViewpoint(player) and M.bodyYawDeg(player)
            or wrapDeg(yawDeg + clamp(wrapDeg(curYawDeg - yawDeg), yLo, yHi)),
        clampedPitchDeg = clamp(curPitchDeg, pLo, pHi),
    }

    M.states[player] = st
    local oid = playerOnlineId(player)
    if oid ~= nil then M.onlineStates[oid] = st end
    M.emit('enter', player, st)
    return st, nil
end

function M.exitMount(player, reason)
    if not player then return nil end
    local st = M.states[player]
    if not st then return nil end
    if st.phase == 'exit' then return st end

    local why = reason or 'manual'
    local startWeight = st.phase == 'mounted' and 1.0 or clamp(st.u or 1.0, 0.05, 1.0)
    st.phase = 'exit'
    st.exitReason = why
    st.manipulating = false
    st.exitStartWeight = startWeight
    st.u = 0.0
    st.weight = startWeight
    st.phaseElapsed = 0.0
    st.lastTickAt = nowSeconds()
    M.emit('exit', player, st, why)
    return st
end

function M.toggle(player, opts)
    local st = player and M.states[player] or nil
    if st and st.phase ~= 'exit' then
        return M.exitMount(player, 'key'), 'exiting'
    end
    local entered, err = M.tryMount(player, opts)
    if entered then return entered, 'entered' end
    return nil, err
end

local function lockBodyYaw(player, yawDeg)
    if not player or not isFinite(yawDeg) then return end
    local rad = wrapRad(yawDeg * RAD)
    local fx, fy = cos(rad), sin(rad)
    if type(player.setForwardDirection) == 'function' then
        pcall(player.setForwardDirection, player, fx, fy)
    end
end

local function applyLookLimits(player, st, manipulating)
    local curYawDeg = M.lookYawDeg(player)
    local curPitchDeg = M.lookPitchDeg(player)
    local dyawDeg = wrapDeg(curYawDeg - st.yaw)
    local yLo, yHi = st.yawLimits[1], st.yawLimits[2]
    local pLo, pHi = st.pitchLimits[1], st.pitchLimits[2]

    if manipulating then
        st.clampedYaw = isFinite(st.clampedYaw) and st.clampedYaw or wrapDeg(st.yaw + clamp(dyawDeg, yLo, yHi))
        st.clampedPitchDeg = isFinite(st.clampedPitchDeg) and st.clampedPitchDeg or clamp(curPitchDeg, pLo, pHi)
        if not isFinite(st.lockedBodyYaw) then
            st.lockedBodyYaw = M.isLocalViewpoint(player) and M.bodyYawDeg(player) or st.clampedYaw
        end
        st.yawExcess = 0.0
        st.pitchExcess = 0.0
        if M.isLocalViewpoint(player) then
            local zb = rawget(_G, 'TWZB')
            if (dyawDeg < yLo or dyawDeg > yHi) and type(zb.vpSetLookYaw) == 'function' then
                pcall(zb.vpSetLookYaw, wrapRad((st.yaw + clamp(dyawDeg, yLo, yHi)) * RAD))
            end
            if (curPitchDeg < pLo or curPitchDeg > pHi) and type(zb.vpSetLookPitch) == 'function' then
                pcall(zb.vpSetLookPitch, clamp(curPitchDeg, pLo, pHi) * RAD)
            end
        end
        lockBodyYaw(player, st.lockedBodyYaw)
        return nil
    end

    local yawOver = 0.0
    if dyawDeg < yLo then
        yawOver = yLo - dyawDeg
    elseif dyawDeg > yHi then
        yawOver = dyawDeg - yHi
    end

    local pitchOver = 0.0
    if curPitchDeg < pLo then
        pitchOver = pLo - curPitchDeg
    elseif curPitchDeg > pHi then
        pitchOver = curPitchDeg - pHi
    end

    if yawOver > MOV.maxYawLimitExcess then
        return 'yaw_excess'
    end
    if pitchOver > MOV.maxPitchLimitExcess then
        return 'pitch_excess'
    end

    if M.isLocalViewpoint(player) then
        local zb = rawget(_G, 'TWZB')
        if yawOver > 0 then
            st.yawExcess = yawOver
            local clampedDyaw = clamp(dyawDeg, yLo, yHi)
            if type(zb.vpSetLookYaw) == 'function' then
                pcall(zb.vpSetLookYaw, wrapRad((st.yaw + clampedDyaw) * RAD))
            end
        else
            st.yawExcess = 0.0
        end

        if pitchOver > 0 then
            st.pitchExcess = pitchOver
            local clampedP = clamp(curPitchDeg, pLo, pHi)
            if type(zb.vpSetLookPitch) == 'function' then
                pcall(zb.vpSetLookPitch, clampedP * RAD)
            end
        else
            st.pitchExcess = 0.0
        end
    end

    st.clampedYaw = wrapDeg(st.yaw + clamp(dyawDeg, yLo, yHi))
    st.clampedPitchDeg = clamp(curPitchDeg, pLo, pHi)
    st.lockedBodyYaw = M.isLocalViewpoint(player) and M.bodyYawDeg(player) or st.clampedYaw
    return nil
end

local function sameSupportValue(a, b)
    if a == nil or b == nil then return a == b end
    return isFinite(a) and isFinite(b) and abs(a - b) <= 1e-4
end

local function sameSupportBox(a, b)
    if type(a) ~= 'table' or type(b) ~= 'table' or a.surfaceKind ~= b.surfaceKind then return false end
    for axis = 1, 3 do
        if not sameSupportValue(a.lo and a.lo[axis], b.lo and b.lo[axis]) then return false end
        if not sameSupportValue(a.hi and a.hi[axis], b.hi and b.hi[axis]) then return false end
    end
    if (a.space == nil) ~= (b.space == nil) then return false end
    if a.space then
        for _, key in ipairs({ 'x', 'y', 'fx', 'fy' }) do
            if not sameSupportValue(a.space[key], b.space[key]) then return false end
        end
    end
    return sameSupportValue(a.slopeNz, b.slopeNz)
end

local function containsSupport(shapes, box)
    for i = 1, #shapes do
        if sameSupportBox(box, shapes[i]) then return true end
    end
    return false
end

local function supportStillPresent(player, st)
    local box = st.supportBox
    if box == nil then return true end
    if not activeCell(player) then return true end
    if st.kind == 'surface' and st.side ~= 'top' and isFinite(st.height)
        and not M.verticalSupportVisible(player, box, st.height) then
        return false
    end
    local ox, oy, oz = st.anchorX, st.anchorY, st.anchorZ
    if not (isFinite(ox) and isFinite(oy) and isFinite(oz)) then return true end
    -- A weapon that travels over a joined top (supportTop) needs every box of it, not only the one it began on.
    local boxes = type(st.topBoxes) == 'table' and st.topBoxes or { box }
    local floorZ = floor(oz + 0.01)
    local shapes, partial = M.collectScene(player, ox, oy, floorZ, boxes)
    for b = 1, #boxes do
        if not containsSupport(shapes, boxes[b]) then
            if not partial then return false end
            -- The same geometry can now belong to a neighbouring tile or a replacement object.
            shapes, partial = M.collectScene(player, ox, oy, floorZ)
            if not containsSupport(shapes, boxes[b]) then return false end
        end
    end
    return true
end

local function isMagLoadAction(act)
    if not act then return false end
    local t = type(act) == 'table' and act.Type or nil
    if t == 'ISLoadBulletsInMagazine' or t == 'ISUnloadBulletsFromMagazine'
        or t == 'TWLoadBulletsInMagazine' or t == 'TWUnloadBulletsFromMagazine' then
        return true
    end
    return isInstance(act, 'ISLoadBulletsInMagazine') or isInstance(act, 'ISUnloadBulletsFromMagazine')
end

function M.isLoadingMagazine(player)
    if not player then return false end
    local loading = rawget(_G, 'TWMagazineLoading')
    if type(loading) == 'table' and type(loading.isLoading) == 'function' then
        local ok, b = pcall(loading.isLoading, player)
        if ok and b == true then return true end
    end
    if type(player.getVariableString) == 'function' then
        local okPa, pa = pcall(player.getVariableString, player, 'PerformingAction')
        if okPa and (pa == 'InsertBullets' or pa == 'RemoveBullets') then
            return true
        end
    end
    local Q = rawget(_G, 'ISTimedActionQueue')
    local q = Q and Q.queues and Q.queues[player]
    local list = q and q.queue
    if type(list) == 'table' then
        for i = 1, #list do
            if isMagLoadAction(list[i]) then return true end
        end
    end
    if type(player.getCharacterActions) == 'function' then
        local okA, acts = pcall(player.getCharacterActions, player)
        if okA and acts then
            local sz = listSize(acts)
            for i = 0, sz - 1 do
                if isMagLoadAction(listGet(acts, i)) then return true end
            end
        end
    end
    return false
end

function M.isManipulatingWeapon(player, gun)
    if not player then return false end
    if M.isLoadingMagazine(player) then return false end
    if type(player.getVariableBoolean) == 'function' then
        for _, v in ipairs({ 'isLoading', 'isReloadingWeapon', 'isRacking', 'isUnloading', 'TWMagCheck', 'TWMagDrop' }) do
            local ok, b = pcall(player.getVariableBoolean, player, v)
            if ok and b == true then return true end
        end
    end
    if type(player.getVariableString) == 'function' then
        local okPa, pa = pcall(player.getVariableString, player, 'PerformingAction')
        if okPa and pa == 'Reload' then return true end
        for _, v in ipairs({ 'TWWeaponUtility', 'TWRoundKind', 'TWManualKind' }) do
            local okS, s = pcall(player.getVariableString, player, v)
            if okS and type(s) == 'string' and s ~= '' then return true end
        end
    end
    local Q = rawget(_G, 'ISTimedActionQueue')
    local q = Q and Q.queues and Q.queues[player]
    local act = q and q.queue and q.queue[1]
    if type(act) == 'table' and gun ~= nil and (act.gun == gun or act.weapon == gun or act.item == gun) then
        return true
    end
    return false
end

local function checkExitConditions(player, st)
    st.manipulating = false
    if st.bipod ~= nil then
        if not Options.bipods() and (st.kind == 'bipod_ground' or not Options.enabled()) then
            return 'option_disabled'
        end
    else
        if not Options.enabled() then
            return 'option_disabled'
        end
    end
    if player.isDead and player:isDead() then return 'dead' end
    if player.getVehicle and player:getVehicle() ~= nil then return 'vehicle' end

    local stance = M.stance(player)
    if stance ~= st.stance then
        return 'stance_changed'
    end

    local winfo = M.weaponInfo(player, false)
    if not winfo or winfo.key ~= st.weaponKey then
        return 'weapon_changed'
    end
    if st.weaponRef ~= nil and winfo.gun ~= st.weaponRef then
        return 'weapon_changed'
    end
    if st.bipod ~= nil and winfo.bipod ~= st.bipod then
        if st.kind == 'bipod_ground' or not winfo.mountEnabled then
            return 'bipod_removed'
        end
        return 'bipod_removed'
    end

    if M.isLoadingMagazine(player) then
        return 'magazine_loading'
    end

    local manipulating = M.isManipulatingWeapon(player, winfo.gun)
    st.manipulating = manipulating
    if st.adsCoupled and (st.stance ~= 'prone' or st.autoMounted) and not M.isAiming(player)
        and not manipulating then
        return 'aim_released'
    end

    local dx = (player:getX() - st.anchorX) * METRES_PER_CELL
    local dy = (player:getY() - st.anchorY) * METRES_PER_CELL
    local dz = (player:getZ() - st.anchorZ) * METRES_PER_LEVEL
    if (dx * dx + dy * dy + dz * dz) > MOV.moveExitDistSq then
        return 'moved'
    end
    if type(player.isPlayerMoving) == 'function' and player:isPlayerMoving() then
        return 'moved'
    end

    return applyLookLimits(player, st, manipulating)
end

function M.update(player, dtOverride)
    if not player then return nil end
    local st = M.states[player]
    if not st then return nil end

    local now = nowSeconds()
    local dt = dtOverride
    if not isFinite(dt) then
        dt = max(0.0, min(0.25, now - (st.lastTickAt or now)))
    end
    st.lastTickAt = now

    if st.phase == 'exit' then
        st.phaseElapsed = st.phaseElapsed + dt
        local exitDur = max(0.001, st.exitTime or MOV.exitTime)
        local frac = clamp(st.phaseElapsed / exitDur, 0.0, 1.0)
        st.u = frac
        st.weight = max(0.0, (st.exitStartWeight or 1.0) * (1.0 - frac))
        if frac >= 1.0 - 1e-6 then
            M.clearState(player)
            return nil
        end
        return st
    end

    local exitReason = checkExitConditions(player, st)
    if exitReason then
        if exitReason == 'dead' or exitReason == 'vehicle' then
            st.phase = 'exit'
            st.u = 1.0
            st.weight = 0.0
            st.exitReason = exitReason
            M.emit('exit', player, st, exitReason)
            M.clearState(player)
            return nil
        end
        return M.exitMount(player, exitReason)
    end

    st.supportCheckElapsed = (st.supportCheckElapsed or 0.0) + dt
    if st.supportCheckElapsed >= MOV.exitTime then
        st.supportCheckElapsed = 0.0
        if not supportStillPresent(player, st) then
            return M.exitMount(player, 'support_lost')
        end
    end

    if st.phase == 'enter' then
        st.phaseElapsed = st.phaseElapsed + dt
        local appDur = max(0.001, st.approachTime or MOV.approachTime)
        if st.phaseElapsed >= appDur - 1e-6 then
            st.phase = 'mounted'
            st.u = 1.0
            st.weight = 1.0
            st.phaseElapsed = 0.0
            M.emit('mounted', player, st)
        else
            st.u = clamp(st.phaseElapsed / appDur, 0.0, 1.0)
            st.weight = st.u
        end
    else
        st.u = 1.0
        st.weight = 1.0
    end

    return st
end

function M.postUpdate(player)
    if not player then return nil end
    local st = M.states[player]
    if not st or st.remote or st.phase == 'exit' then return nil end
    local winfo = M.weaponInfo(player, false)
    local manipulating = (st.manipulating == true) or (winfo ~= nil and M.isManipulatingWeapon(player, winfo.gun))
    if manipulating then
        local yaw = isFinite(st.lockedBodyYaw) and st.lockedBodyYaw or st.clampedYaw
        if isFinite(yaw) then
            lockBodyYaw(player, yaw)
        end
    end
    return st
end

-- The top rectangle of a mount on a flat top (supportTop) travels as six optional numbers; a state or a message
-- without all six is the fixed contact point of every earlier build.
local function wireTop(top)
    if type(top) ~= 'table' then return nil end
    for i = 1, 6 do
        if not isFinite(top[i]) then return nil end
    end
    return { top[1], top[2], top[3], top[4], top[5], top[6] }
end

function M.toWire(player, st, session, seq)
    if not st then
        return {
            active = false,
            session = session,
            seq = seq,
        }
    end
    local top = wireTop(st.top) or {}
    return {
        active = true,
        session = session,
        seq = seq,
        tcx = top[1],
        tcy = top[2],
        tux = top[3],
        tuy = top[4],
        thu = top[5],
        thv = top[6],
        kind = st.kind,
        phase = st.phase,
        u = clamp(tonumber(st.u) or 0.0, 0.0, 1.0),
        px = st.point[1],
        py = st.point[2],
        pz = st.point[3],
        nx = st.normal[1],
        ny = st.normal[2],
        nz = st.normal[3],
        yaw = st.yaw,
        yawLo = st.yawLimits[1],
        yawHi = st.yawLimits[2],
        pitchLo = st.pitchLimits[1],
        pitchHi = st.pitchLimits[2],
        height = st.height,
        bipod = st.bipod or '',
        weaponKey = st.weaponKey or '',
        weaponId = st.weaponId or -1,
        side = st.side or 'top',
        surfaceKind = st.surfaceKind or 'surface',
    }
end

function M.fromWire(args)
    if type(args) ~= 'table' or args.active ~= true then return nil end
    local u = clamp(tonumber(args.u) or 0.0, 0.0, 1.0)
    local phase = args.phase
    local weight = phase == 'mounted' and 1.0 or (phase == 'exit' and (1.0 - u) or u)
    local bipod = type(args.bipod) == 'string' and args.bipod ~= '' and args.bipod or nil
    return {
        kind = args.kind,
        phase = phase,
        u = u,
        weight = weight,
        point = makeVec3(tonumber(args.px) or 0.0, tonumber(args.py) or 0.0, tonumber(args.pz) or 0.0),
        normal = makeVec3(tonumber(args.nx) or 0.0, tonumber(args.ny) or 0.0, tonumber(args.nz) or 1.0),
        yaw = tonumber(args.yaw) or 0.0,
        yawLimits = makeRange(tonumber(args.yawLo) or -25.0, tonumber(args.yawHi) or 25.0),
        pitchLimits = makeRange(tonumber(args.pitchLo) or -15.0, tonumber(args.pitchHi) or 15.0),
        height = tonumber(args.height) or 1.0,
        bipod = bipod,
        bipodTpl = bipod,
        weaponKey = type(args.weaponKey) == 'string' and args.weaponKey ~= '' and args.weaponKey or nil,
        weaponId = isFinite(args.weaponId) and args.weaponId >= 0 and args.weaponId or nil,
        side = type(args.side) == 'string' and args.side or 'top',
        surfaceKind = type(args.surfaceKind) == 'string' and args.surfaceKind or 'surface',
        top = wireTop({ args.tcx, args.tcy, args.tux, args.tuy, args.thu, args.thv }),
        remote = true,
    }
end

M.probe = M.can
M.unmount = M.exitMount
M.step = M.update
M.tryEnter = M.tryMount
function M.isMounted(player)
    local st = M.state(player)
    return st ~= nil and st.phase == 'mounted'
end

return M
