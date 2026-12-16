-- Client controls, per-tick update, automatic mounting, and MP synchronization
-- for weapon mounting and bipods.
--
-- Default key: Right Alt (Keyboard.KEY_RMENU, code 184; verified free in check_keybinds.py).
-- Gamepad chord: LT + R3 (GamepadMountWeapon in TW_Gamepad.lua).
-- Never touches Gunworks (SWMG) weapons or its G / Y keys.

require 'PZAPI/ModOptions'
require('TW_Tactical')

local Keys = require('TW/WeaponKeyOwnership')
local Mount = require('TW/Mount')
local Options = require('TW/MountOptions')
local R = require('TW/Runtime')

local modOptions = PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
    or PZAPI.ModOptions:create('EscapeFromZomboidFirearms', 'Escape From Zomboid Firearms')
modOptions:addKeyBind('MountWeapon', getText('UI_TW_MountWeapon'), Keyboard.KEY_RMENU)

local M = {
    session = tostring(getTimestampMs and getTimestampMs() or 0),
    sequence = 0,
    sent = setmetatable({}, { __mode = 'k' }),
    receivedRev = {},
    autoCooldown = setmetatable({}, { __mode = 'k' }),
    autoProbedAt = setmetatable({}, { __mode = 'k' }),
    presses = 0,
    errors = 0,
    lastError = '',
}
TWMountClient = M

local AUTO_PROBE_MS = 90
local SYNC_TRANSITION_MS = 80
local SYNC_IDLE_MS = 1000
local MANUAL_SUPPRESS_MOVE_SQ = 0.0225 -- (0.15 m)^2 in metres

local function nowMs()
    if type(getTimestampMs) == 'function' then
        local ok, t = pcall(getTimestampMs)
        if ok and type(t) == 'number' then return t end
    end
    return math.floor(os.clock() * 1000)
end

local function windowBlocked(player)
    if type(isGamePaused) == 'function' and isGamePaused() then return true end
    local chat = rawget(_G, 'ISChat')
    if chat and chat.instance and chat.instance.chatText and chat.instance.chatText.focus then
        return true
    end
    local win = rawget(_G, 'TWAssemblyWindow')
    local pnum = player and type(player.getPlayerNum) == 'function' and player:getPlayerNum() or 0
    local inst = win and win.instances and win.instances[pnum]
    if inst and inst.getIsVisible and inst:getIsVisible() then return true end
    local sightIn = rawget(_G, 'TWSightInput')
    if sightIn and type(sightIn.blockedNow or sightIn.blocked) == 'function' then
        local fn = sightIn.blockedNow or sightIn.blocked
        local ok, blk = pcall(fn, player)
        if ok and blk == true then return true end
    end
    return false
end

local function ownGun(player)
    if not player then return nil, nil end
    local gun = type(player.getPrimaryHandItem) == 'function' and player:getPrimaryHandItem() or nil
    if not gun then return nil, nil end
    local key = R.key(gun)
    if not key then return nil, nil end
    return gun, key
end

function M.sendState(player, force)
    if type(isClient) ~= 'function' or not isClient() then return false end
    if not player or (type(player.isLocalPlayer) == 'function' and not player:isLocalPlayer()) then
        return false
    end
    if type(sendClientCommand) ~= 'function' then return false end

    local st = Mount.state(player)
    local prior = M.sent[player]
    local now = nowMs()

    if not st then
        if not prior or prior.active == false then return false end
        M.sequence = M.sequence + 1
        local payload = Mount.toWire(player, nil, M.session, M.sequence)
        M.sent[player] = { active = false, time = now, phase = 'none', u = 0 }
        sendClientCommand(player, 'TWMount', 'State', payload)
        return true
    end

    if st.remote then return false end

    if not force and prior and prior.active == true and prior.phase == st.phase and prior.kind == st.kind and prior.bipod == st.bipod then
        local interval = (st.phase == 'enter' or st.phase == 'exit') and SYNC_TRANSITION_MS or SYNC_IDLE_MS
        if now - prior.time < interval then return false end
        if st.phase == 'mounted' and math.abs((prior.yaw or 0) - st.yaw) < 0.05 then return false end
    end

    M.sequence = M.sequence + 1
    local payload = Mount.toWire(player, st, M.session, M.sequence)
    M.sent[player] = {
        active = true,
        time = now,
        phase = st.phase,
        kind = st.kind,
        bipod = st.bipod,
        u = st.u,
        yaw = st.yaw,
    }
    sendClientCommand(player, 'TWMount', 'State', payload)
    return true
end

function M.press(player)
    if not player or (player.isDead and player:isDead()) or (player.getVehicle and player:getVehicle() ~= nil) then
        return false, 'unavailable'
    end
    local gun = ownGun(player)
    if not gun then
        -- Never intercept keys when holding vanilla or Gunworks (SWMG) items.
        return false, 'not_efz'
    end

    M.presses = M.presses + 1
    local st, outcome = Mount.toggle(player)
    if outcome == 'exiting' then
        -- Suppress immediate AutoMount re-trigger until the player releases ADS or moves away.
        M.autoCooldown[player] = {
            x = player:getX(),
            y = player:getY(),
            wasAiming = Mount.isAiming(player),
        }
        M.sendState(player, true)
        return true, 'exiting'
    elseif outcome == 'entered' then
        M.autoCooldown[player] = nil
        M.sendState(player, true)
        return true, 'entered'
    end
    return false, outcome
end

function M.gamepadPress(player)
    if windowBlocked(player) then return false end
    return M.press(player)
end

local function updateAutoMount(player)
    if not Options.auto() then
        M.autoCooldown[player] = nil
        return
    end
    if Mount.state(player) ~= nil then return end
    if windowBlocked(player) then return end
    if Mount.isLoadingMagazine and Mount.isLoadingMagazine(player) then
        M.autoCooldown[player] = {
            x = player:getX(),
            y = player:getY(),
            wasAiming = Mount.isAiming(player),
        }
        return
    end

    local gun = ownGun(player)
    if not gun then return end

    local aiming = Mount.isAiming(player)
    local cd = M.autoCooldown[player]
    if cd then
        if not aiming then
            M.autoCooldown[player] = nil
        else
            local dx = (player:getX() - cd.x) * Mount.Data.pz.metresPerCell
            local dy = (player:getY() - cd.y) * Mount.Data.pz.metresPerCell
            if (dx * dx + dy * dy) >= MANUAL_SUPPRESS_MOVE_SQ then
                M.autoCooldown[player] = nil
            else
                return
            end
        end
    end

    if not aiming then return end
    if type(player.isPlayerMoving) == 'function' and player:isPlayerMoving() then return end

    local now = nowMs()
    local lastProbe = M.autoProbedAt[player] or 0
    if now - lastProbe < AUTO_PROBE_MS then return end
    M.autoProbedAt[player] = now

    local hints = rawget(_G, 'TWMountEffectsClient')
    local probe = hints and hints.canAutoMount or Mount.can
    if probe(player) then
        local st = Mount.tryMount(player, { auto = true })
        if st then
            M.sendState(player, true)
        end
    end
end

local function onKeyPressed(key)
    if not Keys.matches('MountWeapon', key) then return end
    local n = type(getNumActivePlayers) == 'function' and getNumActivePlayers() or 1
    for i = 0, math.max(0, n - 1) do
        local p = type(getSpecificPlayer) == 'function' and getSpecificPlayer(i) or nil
        if p and (not p.isLocalPlayer or p:isLocalPlayer()) and (not p.getJoypadBind or p:getJoypadBind() < 0) then
            if not windowBlocked(p) then
                M.press(p)
            end
            return
        end
    end
end

local function onPlayerUpdate(player)
    if not player or (type(player.isLocalPlayer) == 'function' and not player:isLocalPlayer()) then
        return
    end
    local hadState = Mount.states[player] ~= nil
    local prevPhase = hadState and Mount.states[player].phase or nil
    local st = Mount.update(player)
    if st and st.phase == 'exit' and st.exitReason == 'magazine_loading' and not M.autoCooldown[player] then
        M.autoCooldown[player] = {
            x = player:getX(),
            y = player:getY(),
            wasAiming = Mount.isAiming(player),
        }
    end
    if hadState and (st == nil or st.phase ~= prevPhase) then
        M.sendState(player, true)
    elseif st ~= nil then
        M.sendState(player, false)
    else
        updateAutoMount(player)
    end
end

local function findRemotePlayer(onlineId)
    if type(getOnlinePlayers) ~= 'function' then return nil end
    local ok, list = pcall(getOnlinePlayers)
    if not ok or not list then return nil end
    local count = type(list.size) == 'function' and list:size() or #list
    for i = 0, count - 1 do
        local p = type(list.get) == 'function' and list:get(i) or list[i + 1]
        if p and type(p.getOnlineID) == 'function' and p:getOnlineID() == onlineId then
            return p
        end
    end
    return nil
end

function M.onServerCommand(module, command, args)
    if module ~= 'TWMount' or command ~= 'State' or type(args) ~= 'table' then return end
    local oid = tonumber(args.playerId)
    local rev = tonumber(args.revision)
    if not oid or oid < 0 or not rev then return end
    if M.receivedRev[oid] and rev <= M.receivedRev[oid] then return end
    M.receivedRev[oid] = rev

    local remote = findRemotePlayer(oid)
    if remote and type(remote.isLocalPlayer) == 'function' and remote:isLocalPlayer() then
        return
    end

    if args.active ~= true then
        Mount.clearState(remote, oid)
        return
    end

    local st = Mount.fromWire(args)
    if st then
        Mount.setRemoteState(remote, oid, st)
    end
end

local function onTick()
    local n = type(getNumActivePlayers) == 'function' and getNumActivePlayers() or 1
    for i = 0, math.max(0, n - 1) do
        local p = type(getSpecificPlayer) == 'function' and getSpecificPlayer(i) or nil
        if p and (type(p.isLocalPlayer) ~= 'function' or p:isLocalPlayer()) then
            Mount.postUpdate(p)
        end
    end
end

Events.OnKeyPressed.Add(onKeyPressed)
Events.OnPlayerUpdate.Add(onPlayerUpdate)
Events.OnTick.Add(onTick)
Events.OnServerCommand.Add(M.onServerCommand)
Events.OnPlayerDeath.Add(function(player)
    if player then
        Mount.clearState(player)
        M.autoCooldown[player] = nil
        M.sendState(player, true)
    end
end)
Events.OnGameStart.Add(function()
    M.session = tostring(nowMs())
    M.sequence = 0
    M.sent = setmetatable({}, { __mode = 'k' })
    M.receivedRev = {}
    M.autoCooldown = setmetatable({}, { __mode = 'k' })
    M.autoProbedAt = setmetatable({}, { __mode = 'k' })
    Mount.onlineStates = {}
end)

return M
