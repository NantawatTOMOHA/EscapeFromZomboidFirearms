require "ProjectALife/Core/ALifeTelemetry"

ProjectALife = ProjectALife or {}

local Chatter = {
    adapters = {},
    settings = {

        beatMs = 4000,

        playerRadius = 60,

        candidateCap = 12,

        pairReach = 16,
    },

    topics = {
        guard = "outpost_guard", gate = "outpost_guard", tower = "outpost_guard",
        roof = "outpost_guard", window = "outpost_guard", sniper = "outpost_guard",
        patrol = "outpost_guard", squad = "outpost_guard",
        farm = "outpost_farm", work = "outpost_farm",
        mechanic = "outpost_mechanic",
        sit = "outpost_fire", eat = "outpost_fire", drink = "outpost_fire",
        guitar = "outpost_fire", rest = "outpost_fire", fire = "outpost_fire",
        medic = "outpost_medic", healer = "outpost_medic",
    },
    state = { nextBeatMs = 0, cursor = 0, siteCursor = 0 },
    metrics = { attempts = 0, started = 0, refused = 0, reasons = {}, skips = {} },
}
ProjectALife.OutpostGossip = Chatter

Chatter.globalReasons = {
    gossip_context_busy = true, gossip_global_cooldown = true, gossip_disabled = true,
    gossip_server_authority_required = true, gossip_context_invalid = true,
}

function Chatter.refuse(reason, detail)
    reason = tostring(reason or "no_reason_given")
    local metrics = Chatter.metrics
    if type(metrics.reasons) ~= "table" then metrics.reasons = {} end
    metrics.reasons[reason] = (metrics.reasons[reason] or 0) + 1
    metrics.lastRefusal = detail ~= nil and (reason .. " " .. tostring(detail)) or reason
end

function Chatter.skip(reason, detail)
    reason = tostring(reason or "no_reason_given")
    local metrics = Chatter.metrics
    if type(metrics.skips) ~= "table" then metrics.skips = {} end
    metrics.skips[reason] = (metrics.skips[reason] or 0) + 1
    metrics.lastSkip = detail ~= nil and (reason .. " " .. tostring(detail)) or reason
end

function Chatter.spotOf(shell)
    if shell == nil or type(shell.getX) ~= "function" then return nil end
    local ok, x, y, z = pcall(function() return shell:getX(), shell:getY(), shell:getZ() end)
    if not ok or tonumber(x) == nil or tonumber(y) == nil then return nil end
    return { x = tonumber(x), y = tonumber(y), z = tonumber(z) or 0 }
end

function Chatter.hasPartner(spots, index)
    local here = spots[index]
    if here == nil then return false end
    local reach = Chatter.settings.pairReach
    for other, there in pairs(spots) do
        if other ~= index and math.abs(there.z - here.z) <= 1
                and (there.x - here.x) ^ 2 + (there.y - here.y) ^ 2 <= reach * reach then
            return true
        end
    end
    return false
end

local function nowMs()
    if type(Chatter.adapters.nowMs) == "function" then
        return math.floor(tonumber(Chatter.adapters.nowMs()) or 0)
    end
    if type(getTimestampMs) == "function" then return getTimestampMs() end
    return math.floor(os.time() * 1000)
end

function Chatter.topicFor(stanceRole)
    local role = tostring(stanceRole or "")
    return Chatter.topics[role] or "any"
end

Chatter.siteTopics = { bridge_checkpoint = "checkpoint" }

function Chatter.siteTopicFor(site, stanceRole)
    local topic = Chatter.topicFor(stanceRole)
    local own = type(site) == "table" and Chatter.siteTopics[tostring(site.presetId or "")] or nil
    if own ~= nil and topic == "outpost_guard" then return own end
    return topic
end

function Chatter.resident(record, siteId)
    if type(record) ~= "table" or record.lifecycle ~= "active" then return false end
    local memory = type(record.memory) == "table" and record.memory or {}
    return memory.outpostId == siteId and memory.outpostSquadId == nil
end

local function shellFor(uid)
    local watchdog = Chatter.adapters.watchdog or ProjectALife.Watchdog
    local bindings = watchdog ~= nil and watchdog.bindings or nil
    local binding = bindings ~= nil and bindings[uid] or nil
    if binding ~= nil then return binding.shell end
    return ProjectALife.Talk and ProjectALife.Talk.shellFor(uid) or nil
end

function Chatter.speakAt(site, players, now)
    if type(site) ~= "table" or site.state ~= "garrisoned" then return false end
    local gossip = ProjectALife.Gossip
    if gossip == nil or type(gossip.tryStart) ~= "function" then
        Chatter.skip("gossip_module_missing")
        return false
    end
    local actors = Chatter.adapters.actors or ProjectALife.ActorRegistry
    if actors == nil or type(actors.list) ~= "function" then
        Chatter.skip("registry_missing")
        return false
    end

    local near = false
    for _, player in ipairs(players or {}) do
        local dx, dy = site.x - player.x, site.y - player.y
        if dx * dx + dy * dy <= Chatter.settings.playerRadius * Chatter.settings.playerRadius then
            near = true
            break
        end
    end
    if not near then
        Chatter.skip("no_player_near")
        return false
    end
    local ids, candidates = {}, {}
    local function collect(record)
        if Chatter.resident(record, site.id) then ids[#ids + 1] = record.uid end
    end
    if actors.each then actors.each(collect) else
        for _, record in ipairs(actors.list()) do collect(record) end
    end
    if #ids < 2 then
        Chatter.skip("fewer_than_two_residents", #ids)
        return false
    end
    local first = Chatter.state.cursor % #ids
    for offset = 0, math.min(#ids, Chatter.settings.candidateCap) - 1 do
        local id = ids[(first + offset) % #ids + 1]
        if actors.read then candidates[#candidates + 1] = actors.read(id) else
            for _, record in ipairs(actors.list()) do if record.uid == id then candidates[#candidates + 1] = record; break end end
        end
    end

    if #candidates == 0 then
        Chatter.skip("no_candidate_records")
        return false
    end

    local start = (Chatter.state.cursor % #candidates) + 1
    Chatter.state.cursor = Chatter.state.cursor + 1
    local shells, spots, withShell = {}, {}, 0
    for index, record in ipairs(candidates) do
        shells[index] = shellFor(record.uid)
        spots[index] = Chatter.spotOf(shells[index])
        if shells[index] ~= nil then withShell = withShell + 1 end
    end
    if withShell == 0 then
        Chatter.skip("no_body_loaded", #candidates)
        return false
    end
    local paired = false
    for offset = 0, #candidates - 1 do
        local index = ((start + offset - 1) % #candidates) + 1
        local record = candidates[index]
        local memory = type(record.memory) == "table" and record.memory or {}
        if shells[index] == nil then
            Chatter.skip("no_body_loaded", record.uid)
        elseif not Chatter.hasPartner(spots, index) then
            Chatter.skip("no_partner_in_reach", record.uid)
        else
            paired = true
            Chatter.metrics.attempts = Chatter.metrics.attempts + 1
            local ok, reason = gossip.tryStart(shells[index], {
                context = "ambient",
                groupId = memory.groupId or ("outpost:" .. tostring(site.id)),
                topic = Chatter.siteTopicFor(site, memory.stanceRole),
                reach = Chatter.settings.pairReach,
                now = now,
            })
            if ok then
                Chatter.metrics.started = Chatter.metrics.started + 1
                return true
            end
            Chatter.metrics.refused = Chatter.metrics.refused + 1
            Chatter.refuse(reason, record.uid)
            if Chatter.globalReasons[tostring(reason)] == true then return false end
        end
    end
    if not paired then Chatter.skip("residents_apart", site.id) end
    return false
end

Chatter.encounterTopics = { car_crash = "crash_talk", broken_car = "breakdown_talk" }

function Chatter.encounterTopicFor(encounterId)
    return Chatter.encounterTopics[tostring(encounterId or "")]
end

function Chatter.roadTopic(memory)
    if type(memory) ~= "table" then return nil end
    return Chatter.encounterTopicFor(memory.encounterKind or memory.encounter)
end

function Chatter.speakOnTheRoad(players, now)
    local gossip = ProjectALife.Gossip
    if gossip == nil or type(gossip.tryStart) ~= "function" then return false end
    local actors = Chatter.adapters.actors or ProjectALife.ActorRegistry
    if actors == nil or type(actors.list) ~= "function" then return false end
    local candidates = {}
    for _, record in ipairs(actors.list()) do
        local memory = type(record.memory) == "table" and record.memory or {}
        if record.lifecycle == "active" and memory.outpostId == nil
                and Chatter.roadTopic(memory) ~= nil
                and type(memory.groupId) == "string" then
            candidates[#candidates + 1] = record
            if #candidates >= Chatter.settings.candidateCap then break end
        end
    end
    if #candidates < 2 then
        Chatter.skip("fewer_than_two_road_crew", #candidates)
        return false
    end
    local start = (Chatter.state.cursor % #candidates) + 1
    Chatter.state.cursor = Chatter.state.cursor + 1
    for offset = 0, #candidates - 1 do
        local record = candidates[((start + offset - 1) % #candidates) + 1]
        local memory = record.memory
        local near = false
        local p = record.worldPosition
        for _, player in ipairs(players or {}) do
            if p ~= nil and (p.x - player.x) ^ 2 + (p.y - player.y) ^ 2
                    <= Chatter.settings.playerRadius * Chatter.settings.playerRadius then
                near = true
                break
            end
        end
        local shell = near and shellFor(record.uid) or nil
        if shell ~= nil then
            Chatter.metrics.attempts = Chatter.metrics.attempts + 1
            local ok, reason = gossip.tryStart(shell, {
                context = "ambient", groupId = memory.groupId,
                topic = Chatter.roadTopic(memory), now = now,
            })
            if ok then
                Chatter.metrics.started = Chatter.metrics.started + 1
                Chatter.metrics.roadside = (Chatter.metrics.roadside or 0) + 1
                return true
            end
            Chatter.metrics.refused = Chatter.metrics.refused + 1
            Chatter.refuse(reason, record.uid)
            if Chatter.globalReasons[tostring(reason)] == true then return false end
        elseif not near then
            Chatter.skip("road_crew_far_from_players")
        else
            Chatter.skip("no_body_loaded", record.uid)
        end
    end
    return false
end

function Chatter.coreOn(name)
    local lab = ProjectALife.Experiments
    return lab ~= nil and type(lab.enabled) == "function" and lab.enabled(name) == true
end

function Chatter.tick(sites, players)
    local now = nowMs()
    if now < Chatter.state.nextBeatMs then return false end
    Chatter.state.nextBeatMs = now + Chatter.settings.beatMs
    Chatter.state.beat = (Chatter.state.beat or 0) + 1
    if Chatter.state.beat % 2 == 0 then
        local spoke = false
        local ok, err = pcall(function() spoke = Chatter.speakOnTheRoad(players, now) == true end)
        if not ok then Chatter.refuse("road_error", err) end
        return spoke
    end
    if type(sites) ~= "table" or #sites == 0 then
        Chatter.skip("no_sites")
        return false
    end
    local garrisoned = {}
    for _, site in ipairs(sites) do
        if site.state == "garrisoned" then garrisoned[#garrisoned + 1] = site end
    end
    if #garrisoned == 0 then
        Chatter.skip("no_garrisoned_site")
        return false
    end
    local siteCursor = Chatter.state.cursor
    if Chatter.coreOn("core_site_gossip_cursor") then
        siteCursor = Chatter.state.siteCursor or 0
        Chatter.state.siteCursor = siteCursor + 1
    end
    local index = (siteCursor % #garrisoned) + 1
    local spoke = false
    local ok, err = pcall(function() spoke = Chatter.speakAt(garrisoned[index], players, now) == true end)
    if not ok then Chatter.refuse("site_error", err) end
    return spoke
end

function Chatter.configure(adapters)
    Chatter.adapters = adapters or {}
    Chatter.state = { nextBeatMs = 0, cursor = 0, siteCursor = 0 }
    Chatter.metrics = { attempts = 0, started = 0, refused = 0, reasons = {}, skips = {} }
    return true
end

return Chatter
