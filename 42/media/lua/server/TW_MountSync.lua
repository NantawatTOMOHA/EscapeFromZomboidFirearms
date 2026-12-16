-- Server validation, storage, and broadcast of TWMount/State.
-- Validates anti-replay sequence, sandbox options, player life/vehicle state,
-- equipped EFZ mountable firearm, installed bipod template, and metric proximity
-- before storing state in TWMount.state(player) and rebroadcasting to clients.

local C = require('TW/Core')
local R = require('TW/Runtime')
local Mount = require('TW/Mount')
local Options = require('TW/MountOptions')
local Data = Mount.Data

local S = {
    latest = {},
    revision = 0,
    accepted = 0,
    rejected = 0,
    lastReject = nil,
}
TWMountServer = S

local VALID_KINDS = {
    surface = true,
    bipod_surface = true,
    bipod_ground = true,
}

local VALID_PHASES = {
    enter = true,
    mounted = true,
    exit = true,
}

local VALID_SIDES = {
    top = true,
    left = true,
    right = true,
    ground = true,
}

local function isFinite(n)
    return type(n) == 'number' and n == n and n ~= math.huge and n ~= -math.huge
end

local function finiteIn(n, lo, hi)
    return isFinite(n) and n >= lo and n <= hi
end

-- The rectangle a resting weapon travels over (TWMount supportTop): six optional numbers in world cells. None is
-- the fixed contact point of every earlier client; all six must describe a top around the validated contact, no
-- larger than a weapon's travel. It moves the rest point of the drawn pose inside itself and decides nothing else.
local TOP_FIELDS = { 'tcx', 'tcy', 'tux', 'tuy', 'thu', 'thv' }
local TOP_MAX_HALF_METRES = 0.65
local TOP_SLACK_METRES = 0.01

local function validateTop(player, args, kind, px, py, pz, height)
    local present = 0
    for i = 1, #TOP_FIELDS do
        if args[TOP_FIELDS[i]] ~= nil then present = present + 1 end
    end
    if present == 0 then return true, nil end
    if present ~= #TOP_FIELDS or (kind ~= 'surface' and kind ~= 'bipod_surface')
        or (args.side ~= nil and args.side ~= 'top') then
        return false, nil
    end
    for i = 1, #TOP_FIELDS do
        if not isFinite(args[TOP_FIELDS[i]]) then return false, nil end
    end
    local len = math.sqrt(args.tux * args.tux + args.tuy * args.tuy)
    if len < 0.85 or len > 1.15 then return false, nil end
    local ux, uy = args.tux / len, args.tuy / len
    local cell = Data.pz.metresPerCell
    local maxHalf = (TOP_MAX_HALF_METRES + 1e-3) / cell
    if args.thu < 0.0 or args.thv < 0.0 or args.thu > maxHalf or args.thv > maxHalf then return false, nil end
    local dx, dy = px - args.tcx, py - args.tcy
    local slack = TOP_SLACK_METRES / cell
    if math.abs(dx * ux + dy * uy) > args.thu + slack or math.abs(-dx * uy + dy * ux) > args.thv + slack then
        return false, nil
    end
    if type(Mount.supportTopAt) ~= 'function' then return false, nil end
    local srvTop = Mount.supportTopAt(player, px, py, pz, height, args.surfaceKind)
    if type(srvTop) ~= 'table' then return false, nil end
    local sux, suy = srvTop[3], srvTop[4]
    if math.abs(ux * sux + uy * suy) < 0.999 then return false, nil end
    local dcx, dcy = args.tcx - srvTop[1], args.tcy - srvTop[2]
    local ou = dcx * sux + dcy * suy
    local ov = -dcx * suy + dcy * sux
    if math.abs(ou) + args.thu > srvTop[5] + slack or math.abs(ov) + args.thv > srvTop[6] + slack then
        return false, nil
    end
    local u1, u2 = math.max(-srvTop[5], ou - args.thu), math.min(srvTop[5], ou + args.thu)
    local v1, v2 = math.max(-srvTop[6], ov - args.thv), math.min(srvTop[6], ov + args.thv)
    if u2 < u1 or v2 < v1 then return false, nil end
    local mu, mv = 0.5 * (u1 + u2), 0.5 * (v1 + v2)
    local ncx = srvTop[1] + mu * sux - mv * suy
    local ncy = srvTop[2] + mu * suy + mv * sux
    local nhu, nhv = 0.5 * (u2 - u1), 0.5 * (v2 - v1)
    local ndx, ndy = px - ncx, py - ncy
    if math.abs(ndx * sux + ndy * suy) > nhu + slack or math.abs(-ndx * suy + ndy * sux) > nhv + slack then
        return false, nil
    end
    return true, { ncx, ncy, sux, suy, nhu, nhv }
end

function S.validateMessage(player, args, previous)
    if type(args) ~= 'table' or not player then return false, 'args' end
    if type(args.session) ~= 'string' or #args.session == 0 or #args.session > 40 then
        return false, 'session'
    end
    local seq = args.seq
    if not isFinite(seq) or seq < 1 or seq > 2147483647 or seq ~= math.floor(seq) then
        return false, 'sequence'
    end
    if previous and previous.player == player and previous.session == args.session and seq <= previous.seq then
        return false, 'replay'
    end

    if args.active == false then
        return true, nil, nil
    end
    if args.active ~= true then
        return false, 'active'
    end

    if (player.isDead and player:isDead()) or (player.getVehicle and player:getVehicle() ~= nil) then
        return false, 'player_state'
    end

    local kind = args.kind
    local phase = args.phase
    if not VALID_KINDS[kind] or not VALID_PHASES[phase] then
        return false, 'kind_or_phase'
    end

    local mountOn = Options.enabled() == true
    local bipodOn = Options.bipods() == true
    if kind == 'surface' and not mountOn then
        return false, 'mounting_disabled'
    end
    if (kind == 'bipod_ground' or kind == 'bipod_surface') and not bipodOn then
        return false, 'bipods_disabled'
    end

    local gun = type(player.getPrimaryHandItem) == 'function' and player:getPrimaryHandItem() or nil
    local key = gun and R.key(gun) or nil
    if not key or not C.data.weapons[key] or Data.unmountable[C.referenceKey(key)] then
        return false, 'weapon_unmountable'
    end
    if type(args.weaponKey) ~= 'string' or args.weaponKey ~= key then
        return false, 'weapon_mismatch'
    end
    if isFinite(args.weaponId) and args.weaponId >= 0 and type(gun.getID) == 'function' then
        if gun:getID() ~= args.weaponId then
            return false, 'weapon_id'
        end
    end

    local bipodArg = type(args.bipod) == 'string' and args.bipod ~= '' and args.bipod or nil
    if kind == 'surface' then
        if bipodArg ~= nil then return false, 'unexpected_bipod' end
    else
        local instTpl = Mount.installedBipod(gun)
        if not bipodArg or not Data.bipods[bipodArg] or instTpl ~= bipodArg then
            return false, 'bipod_mismatch'
        end
    end

    if not finiteIn(args.u, 0.0, 1.0) then return false, 'u' end
    if not finiteIn(args.height, -0.10, Data.detection.gridMaxHeight + 0.15) then return false, 'height' end
    if not finiteIn(args.yaw, -360.0, 360.0) then return false, 'yaw' end
    if not finiteIn(args.yawLo, -60.0, 60.0) or not finiteIn(args.yawHi, -60.0, 60.0) or args.yawLo > args.yawHi then
        return false, 'yaw_limits'
    end
    if not finiteIn(args.pitchLo, -60.0, 60.0) or not finiteIn(args.pitchHi, -60.0, 60.0) or args.pitchLo > args.pitchHi then
        return false, 'pitch_limits'
    end

    if not (isFinite(args.nx) and isFinite(args.ny) and isFinite(args.nz)) then
        return false, 'normal'
    end
    local nlen = math.sqrt(args.nx * args.nx + args.ny * args.ny + args.nz * args.nz)
    if nlen < 0.85 or nlen > 1.15 then
        return false, 'normal_unit'
    end

    local px, py, pz = args.px, args.py, args.pz
    local ox, oy, oz = player:getX(), player:getY(), player:getZ()
    if not (isFinite(px) and isFinite(py) and isFinite(pz) and isFinite(ox) and isFinite(oy) and isFinite(oz)) then
        return false, 'coords'
    end
    local dxM = (px - ox) * Data.pz.metresPerCell
    local dyM = (py - oy) * Data.pz.metresPerCell
    local maxReachM = Data.detection.edgeDetectionDistance + 0.70
    if (dxM * dxM + dyM * dyM) > (maxReachM * maxReachM) then
        return false, 'distance'
    end
    if math.abs(pz - oz) > 0.75 then
        return false, 'level'
    end

    if args.side ~= nil and not VALID_SIDES[args.side] then
        return false, 'side'
    end
    if args.surfaceKind ~= nil and (type(args.surfaceKind) ~= 'string' or #args.surfaceKind > 32) then
        return false, 'surface_kind'
    end
    local topOk, top = validateTop(player, args, kind, px, py, pz, args.height)
    if not topOk then
        return false, 'top'
    end

    local normalized = {
        active = true,
        kind = kind,
        phase = phase,
        u = args.u,
        px = px,
        py = py,
        pz = pz,
        nx = args.nx / nlen,
        ny = args.ny / nlen,
        nz = args.nz / nlen,
        yaw = args.yaw,
        yawLo = args.yawLo,
        yawHi = args.yawHi,
        pitchLo = args.pitchLo,
        pitchHi = args.pitchHi,
        height = args.height,
        bipod = bipodArg or '',
        weaponKey = key,
        weaponId = (type(gun.getID) == 'function' and gun:getID()) or -1,
        side = type(args.side) == 'string' and args.side or 'top',
        surfaceKind = type(args.surfaceKind) == 'string' and args.surfaceKind or 'surface',
    }
    if top then
        for i = 1, #TOP_FIELDS do normalized[TOP_FIELDS[i]] = top[i] end
    end
    return true, nil, normalized
end

function S.onClientCommand(module, command, player, args)
    if module ~= 'TWMount' or command ~= 'State' then return false end
    local oid = player and type(player.getOnlineID) == 'function' and player:getOnlineID() or nil
    if oid == nil or oid < 0 then
        S.rejected = S.rejected + 1
        S.lastReject = 'online_id'
        return false
    end

    local ok, why, normalized = S.validateMessage(player, args, S.latest[oid])
    if not ok then
        S.rejected = S.rejected + 1
        S.lastReject = why
        return false
    end

    S.accepted = S.accepted + 1
    S.revision = S.revision + 1
    S.latest[oid] = {
        player = player,
        session = args.session,
        seq = args.seq,
    }

    if not normalized then
        Mount.clearState(player, oid)
        if type(sendServerCommand) == 'function' then
            sendServerCommand('TWMount', 'State', {
                playerId = oid,
                active = false,
                revision = S.revision,
            })
        end
        return true
    end

    local st = Mount.fromWire(normalized)
    Mount.setRemoteState(player, oid, st)
    normalized.playerId = oid
    normalized.revision = S.revision
    if type(sendServerCommand) == 'function' then
        sendServerCommand('TWMount', 'State', normalized)
    end
    return true
end

function S.clearPlayer(player)
    if not player then return end
    local oid = type(player.getOnlineID) == 'function' and player:getOnlineID() or nil
    Mount.clearState(player, oid)
    if oid ~= nil and oid >= 0 then
        S.latest[oid] = nil
        S.revision = S.revision + 1
        if type(sendServerCommand) == 'function' then
            sendServerCommand('TWMount', 'State', {
                playerId = oid,
                active = false,
                revision = S.revision,
            })
        end
    end
end

Events.OnClientCommand.Add(S.onClientCommand)
if Events.OnPlayerDeath then Events.OnPlayerDeath.Add(S.clearPlayer) end
if Events.OnClientDisconnected then Events.OnClientDisconnected.Add(S.clearPlayer) end

return S
