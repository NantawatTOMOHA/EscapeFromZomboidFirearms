-- The native Real Limbs reaction gets first chance, including its own killing-blow handling.
-- API v3+ supplies an exact-part reaction if the native hit did not reach Real Limbs.
local M = {}
TWCompatRealLimbs = M

local hitEvent = setmetatable({}, {__mode = 'k'})
local pellets = setmetatable({}, {__mode = 'k'})
local RECENT_PELLETS = 32
local hooked

-- Super Gore 3.0 groups contacts per zombie and resolves each queued wound next tick.
-- Its firearm resolver does not use OnRealLimbsHit. Bind the first EFZ contact that
-- actually queued the wound, even when more pellets or different body zones follow.
local goreQueue = setmetatable({}, {__mode = 'k'})
local goreHooked
local gorePart = {pelvis=0, gut=0, chest=1, head=2, neck=2,
    thighL=3, shinL=4, footL=4, thighR=5, shinR=6, footR=6,
    armL=7, forearmL=8, handL=8, armR=9, forearmR=10, handR=10}

local function bindGore()
    local sg = SuperGore
    if not sg or isClient() then return false end
    if sg == goreHooked then return true end
    if type(sg.queueHit) ~= 'function' or type(sg.hitCut) ~= 'function'
        or type(sg.VP_WHERE) ~= 'table' then return false end
    local queue, resolve = sg.queueHit, sg.hitCut
    sg.queueHit = function(z, x, y, gun, sharp, attacker, roll)
        goreQueue[z] = gun and {attacker=attacker} or nil
        return queue(z, x, y, gun, sharp, attacker, roll)
    end
    sg.hitCut = function(z, x, y, gun, sharp, attacker, roll)
        local entry = goreQueue[z]
        goreQueue[z] = nil
        local part = entry and entry.part
        if gun and part and entry.attacker == attacker then
            local md = z:getModData()
            md.SGVPPart, md.SGVPT = gorePart[part], getTimestampMs()
            md.SGAim = part == 'neck' and 'neck' or nil
            -- Viewpoint's cached spread and lateral coordinates belong to a different shot.
            -- Super Gore counts pellets itself when it has no native spread count.
            md.SGVPPel, md.SGVPX, md.SGVPY = nil, nil, nil
        end
        return resolve(z, x, y, gun, sharp, attacker, roll)
    end
    goreHooked = sg
    return true
end

local function onHit(zombie)
    hitEvent[zombie] = (hitEvent[zombie] or 0) + 1
end

local function subscribe()
    local event = Events.OnRealLimbsHit
    if event and event ~= hooked then
        event.Add(onHit)
        hooked = event
    end
end

function M.before(zombie, pellet)
    local gore = bindGore()
    if not RealLimbs_apiVersion or RealLimbs_apiVersion() < 3 or not RealLimbs_hit
        or not RealLimbs_on() or RealLimbs_get('efzRounds') == 'false' then
        return gore and {gore=goreQueue[zombie], goreOnly=true} or nil
    end
    subscribe()
    local part, dx, dy, strength, source, age = RealLimbs_lastHit(zombie)
    return {pellet = pellet, gore = goreQueue[zombie], event = hitEvent[zombie], body = RealLimbs_inBody(zombie),
        lastPart = part, dx = dx, dy = dy, strength = strength, source = source, age = age}
end

function M.after(zombie, shooter, part, dx, dy, prior)
    local entry = goreQueue[zombie]
    if entry and entry ~= prior.gore and not entry.part and entry.attacker == shooter and gorePart[part] then
        entry.part = part
    end
    if prior.goreOnly then return end
    if prior.pellet then
        local recent = pellets[zombie]
        if not recent then
            recent = {next = 1, seen = {}}
            pellets[zombie] = recent
        end
        if recent.seen[prior.pellet] then return end
        local old = recent[recent.next]
        if old then recent.seen[old] = nil end
        recent[recent.next] = prior.pellet
        recent.seen[prior.pellet] = true
        recent.next = recent.next % RECENT_PELLETS + 1
    end
    if hitEvent[zombie] ~= prior.event or (not prior.body and RealLimbs_inBody(zombie)) then return end
    local lastPart, lastX, lastY, strength, source, age = RealLimbs_lastHit(zombie)
    if lastPart ~= prior.lastPart or lastX ~= prior.dx or lastY ~= prior.dy or strength ~= prior.strength
        or source ~= prior.source or age ~= prior.age then return end
    return RealLimbs_hit(zombie, shooter, 'shot', part, dx, dy, 1, zombie:isKnockedDown())
end
