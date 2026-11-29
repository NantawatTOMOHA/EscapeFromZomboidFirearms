require "ProjectALife/Offline/ALifeSquadLedger"
require "ProjectALife/Outposts/ALifeOutpostRegistry"
require "ProjectALife/World/ALifeRoadGraph"
require "ProjectALife/Compat/ALifeFeatureGate"

ProjectALife = ProjectALife or {}
local Ledger = ProjectALife.SquadLedger
local Sites = ProjectALife.OutpostRegistry
local Graph = ProjectALife.RoadGraph
local Gate = ProjectALife.FeatureGate
local E = { adapters = {}, state = { cursor = 1, missionCursor = 1, job = nil, nextMs = 0 },
    settings = { sliceMs = 3, scanBatch = 32, localTiles = 450, holdHours = 6, retireGraceMs = 6000,
        missionMaxHours = 24 * 7, routeMaximum = 256, graphMaximum = 4096, debtHours = 24 * 28, debtMaximum = 32,
        siteHistoryMaximum = 128 },
    metrics = { trios = 0, megas = 0, refused = 0, withdrawn = 0, returned = 0, wiped = 0,
        told = 0, steps = 0, scanSteps = 0, yields = 0, debt = 0, reasons = {} } }
ProjectALife.OutpostExpeditions = E

function E.copy(value, depth)
    if type(value) ~= "table" or (depth or 0) > 12 then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = E.copy(item, (depth or 0) + 1) end
    return result
end

function E.nowMs()
    if type(E.adapters.nowMs) == "function" then return E.adapters.nowMs() end
    return Gate.nowMs()
end

function E.configure(options)
    E.adapters = options or {}
    E.state = { cursor = 1, missionCursor = 1, job = nil, nextMs = 0 }
    return true
end

function E.reset()
    E.configure({})
    E.metrics = { trios = 0, megas = 0, refused = 0, withdrawn = 0, returned = 0, wiped = 0,
        told = 0, steps = 0, scanSteps = 0, yields = 0, debt = 0, reasons = {} }
end

function E.option(key, fallback)
    local value = E.adapters[key]
    local settings = ProjectALife.Settings
    if value == nil and settings ~= nil and type(settings.current) == "table" then value = settings.current[key] end
    if value == nil then return fallback end
    return value
end

function E.data()
    return Ledger.expeditionData()
end

function E.siteState(siteId)
    local data = E.data()
    if data == nil then return nil end
    return data.sites[tostring(siteId)]
end

function E.historyOrder(data)
    if type(data.siteOrder) ~= "table" then
        data.siteOrder, data.siteHistoryOverflow = {}, false
        for id in pairs(data.sites) do
            if #data.siteOrder >= E.settings.siteHistoryMaximum then data.siteHistoryOverflow = true; break end
            data.siteOrder[#data.siteOrder + 1] = id
        end
        Ledger.dirty = true
    end
    return data.siteOrder
end

function E.historyRoom(data, siteId)
    local order = E.historyOrder(data)
    return data.sites[siteId] ~= nil or (not data.siteHistoryOverflow and #order < E.settings.siteHistoryMaximum)
end

function E.pruneHistory(hours)
    local data = E.data()
    if data == nil then return end
    local order = E.historyOrder(data)
    if #order == 0 then return end
    local cursor = tonumber(E.state.historyCursor) or 1
    if cursor > #order then cursor = 1 end
    local id, row = order[cursor], data.sites[order[cursor]]
    local due = row and math.max(tonumber(row.trioDueHours) or 0, tonumber(row.megaDueHours) or 0) or 0
    local remove = row == nil
    if row ~= nil and row.activeMission == nil and hours >= due then
        local site = Sites.read(id)
        remove = site == nil or site.state == "expired"
    end
    if remove then
        data.sites[id] = nil
        table.remove(order, cursor)
        Ledger.dirty = true
        E.metrics.historyPruned = (tonumber(E.metrics.historyPruned) or 0) + 1
    else cursor = cursor + 1 end
    E.state.historyCursor = cursor
end

function E.refuse(why)
    E.metrics.refused = E.metrics.refused + 1
    E.metrics.reasons[why] = (E.metrics.reasons[why] or 0) + 1
    E.state.lastReason = why
    return false, why
end

function E.hostile(a, b)
    local relations = ProjectALife.Relations
    return a ~= nil and b ~= nil and a ~= b and relations ~= nil and type(relations.hostile) == "function"
        and relations.hostile({ factionId = a }, { factionId = b }) == true
end

function E.active(kind, faction)
    local data, count = E.data(), 0
    for _, id in ipairs(data and data.order or {}) do
        local m = data.missions[id]
        if m ~= nil and m.phase ~= "complete" and m.phase ~= "restore" and m.kind == kind and (faction == nil or m.factionId == faction) then count = count + 1 end
    end
    local job = E.state.job
    if job ~= nil and job.kind == kind and (faction == nil or job.site.factionId == faction) then count = count + 1 end
    return count
end

function E.targetAllowed(site, target, hours)
    if type(target) ~= "table" or Graph.nodes[target.nodeId] == nil or Graph.nodes[target.nodeId].seeded == true then return false end
    if target.kind == "poi" then return true end
    if target.kind == "site" then
        local rival = Sites.read(target.siteId)
        return rival ~= nil and rival.state ~= "expired" and E.hostile(site.factionId, rival.factionId)
            and Graph.nearest(rival.x, rival.y) == target.nodeId
    end
    if target.kind == "town" then
        local q = Ledger.peek(target.squadId)
        return q ~= nil and q.state ~= "wiped" and E.hostile(site.factionId, q.factionId)
            and q.nodeId == target.nodeId
    end
    if target.kind == "player" then
        local assassins = ProjectALife.Assassins
        local rules = ProjectALife.FactionSpawnRules
        local intel = assassins ~= nil and type(assassins.intelFor) == "function"
            and assassins.intelFor(target.playerKey, site.factionId, hours) or nil
        return rules ~= nil and type(rules.huntsPlayers) == "function" and rules.huntsPlayers(site.factionId)
            and intel ~= nil and type(assassins.hostileTo) == "function"
            and assassins.hostileTo(intel.knowledgeKey or target.repKey or target.playerKey, site.factionId,
                ProjectALife.Catalog.faction(site.factionId))
            and Graph.nearest(intel.x, intel.y) == target.nodeId
    end
    if target.kind == "zombie" then
        local actors, perception = ProjectALife.ActorRegistry, ProjectALife.Perception
        local witness = actors and (actors.peek or actors.read)(target.witnessUid)
        local cue = perception and perception.engagements and perception.engagements[target.witnessUid]
        return witness ~= nil and witness.lifecycle == "active" and witness.factionId == site.factionId
            and cue ~= nil and cue.kind == "zombie" and cue.atMs ~= nil and E.nowMs() >= cue.atMs
            and E.nowMs() - cue.atMs <= 5000 and tonumber(cue.x) ~= nil and tonumber(cue.y) ~= nil
            and Graph.nearest(cue.x, cue.y) == target.nodeId
    end
    return false
end

function E.targetFor(site, hours)
    local data = E.data()
    local debt = data.debts[site.id]
    if debt ~= nil and hours >= debt.untilHours then data.debts[site.id] = nil; debt = nil; Ledger.dirty = true end
    local store = Sites.storageForProps()
    local siteIds = store and store.order or {}
    for offset = 1, math.min(#siteIds, E.settings.scanBatch) do
        local index = ((E.state.cursor + offset - 1) % math.max(1, #siteIds)) + 1
        local rival = Sites.read(siteIds[index])
        if rival.state ~= "expired" and E.hostile(site.factionId, rival.factionId)
                and (debt == nil or hours >= debt.untilHours or debt.factionId == rival.factionId) then
            local node = Graph.nearest(rival.x, rival.y)
            if node ~= nil then return { kind = "site", siteId = rival.id, nodeId = node, factionId = rival.factionId } end
        end
    end
    local squadIds = Ledger.storage and Ledger.storage.order or {}
    for offset = 1, math.min(#squadIds, E.settings.scanBatch) do
        local index = ((E.state.cursor + offset - 1) % math.max(1, #squadIds)) + 1
        local rival = Ledger.peek(squadIds[index])
        if rival ~= nil and rival.state ~= "wiped" and E.hostile(site.factionId, rival.factionId)
                and rival.nodeId ~= nil and Graph.nodes[rival.nodeId] ~= nil
                and (debt == nil or debt.factionId == rival.factionId) then
            return { kind = "town", squadId = rival.id, nodeId = rival.nodeId, factionId = rival.factionId }
        end
    end
    local actors, perception = ProjectALife.ActorRegistry, ProjectALife.Perception
    for index = 1, math.min(E.settings.scanBatch, #(actors and actors.order or {})) do
        local uid = actors.order[index]
        local r = (actors.peek or actors.read)(uid)
        local cue = perception and perception.engagements and perception.engagements[uid]
        if r ~= nil and r.factionId == site.factionId and cue ~= nil and cue.kind == "zombie"
                and tonumber(cue.x) ~= nil and tonumber(cue.y) ~= nil then
            local target = { kind = "zombie", nodeId = Graph.nearest(cue.x, cue.y), witnessUid = uid }
            if E.targetAllowed(site, target, hours) then return target end
        end
    end
    local offline = ProjectALife.OfflineDirector
    for _, player in ipairs(offline and offline.playerList and offline.playerList() or {}) do
        local assassins = ProjectALife.Assassins
        local intel = assassins and assassins.intelFor(player.key, site.factionId, hours)
        if intel ~= nil then
            local target = { kind = "player", playerKey = player.key, repKey = player.repKey, nodeId = Graph.nearest(intel.x, intel.y) }
            if E.targetAllowed(site, target, hours) then return target end
        end
    end
    local home = Graph.nearest(site.x, site.y)
    local towns = Graph.towns or {}
    for offset = 1, math.min(#towns, E.settings.scanBatch) do
        local index = ((E.state.cursor + offset - 1) % math.max(1, #towns)) + 1
        local node = towns[index]
        if node ~= home and Graph.nodes[node] ~= nil and Graph.nodes[node].seeded ~= true then return { kind = "poi", nodeId = node } end
    end
    return nil
end

function E.dispatch(siteId, kind, hours, target)
    if not Gate.authority() then return E.refuse("server_authority_required") end
    if kind ~= "trio" and kind ~= "mega" then return E.refuse("kind_invalid") end
    local prefix = kind == "trio" and "outpostsTrio" or "outpostsMega"
    local gap = math.max(0, tonumber(E.option(prefix .. "GapDays", kind == "trio" and 5 or 12)) or 0)
    local maximum = math.max(0, math.floor(tonumber(E.option(prefix .. "MaxActive", kind == "trio" and 2 or 1)) or 0))
    if E.option(prefix .. "Enabled", true) ~= true or gap <= 0 or maximum <= 0 then return E.refuse("disabled") end
    local site = Sites.read(siteId)
    if site == nil or site.state == "expired" or (site.state ~= "built" and site.state ~= "garrisoned")
            or site.disabled == true or site.commsDisabled == true or site.factionId == nil then return E.refuse("site_unavailable") end
    local data = E.data()
    if data == nil then return E.refuse("storage_unavailable") end
    if not E.historyRoom(data, site.id) then return E.refuse("site_history_full") end
    local current = data.sites[site.id]
    if current ~= nil and current.activeMission ~= nil then return E.refuse("site_busy") end
    if E.state.job ~= nil then return E.refuse("planning_busy") end
    local age = tonumber(E.option(prefix .. "MinAgeDays", kind == "trio" and 7 or 10)) or 0
    if hours - (tonumber(site.createdHours) or hours) < math.max(0, age) * 24 then return E.refuse("site_too_young") end
    local due = current and tonumber(current[kind .. "DueHours"])
    if due ~= nil and hours < due then return E.refuse("site_cooldown") end
    if E.active(kind) >= maximum then return E.refuse("active_cap") end
    if kind == "mega" and E.active(kind, site.factionId) >= 1 then return E.refuse("faction_busy") end
    if kind == "mega" and (tonumber(E.option("outpostsMegaSize", 16)) or 0) <= 0 then return E.refuse("disabled") end
    if Graph.built ~= true then return E.refuse("roads_unavailable") end
    target = target or E.targetFor(site, hours)
    if not E.targetAllowed(site, target, hours) then return E.refuse("target_unverified") end
    local home = Graph.nearest(site.x, site.y)
    if home == nil then return E.refuse("home_unmapped") end
    E.state.job = { site = site, kind = kind, hours = hours, target = E.copy(target), gapHours = gap * 24,
        size = math.max(12, math.min(40, math.floor(tonumber(E.option("outpostsMegaSize", 16)) or 16))),
        home = home, ids = Ledger.liveIds(), at = 1, selected = {}, count = 0, guards = {}, guardAt = 1, phase = "guards",
        routeJob = { queue = { home }, at = 1, seen = { [home] = true }, previous = {}, visited = 1 } }
    return true, "planning"
end

function E.memberFor(record)
    local memory = type(record.memory) == "table" and record.memory or {}
    local shell = type(memory.shellState) == "table" and memory.shellState or {}
    local saved, resident = E.copy(memory), {}
    for _, key in ipairs({ "behavior", "adminMode", "behaviorProfile", "home", "spawnOrigin", "encounter", "encounterKind",
            "outpostId", "outpostSquadId", "stance", "stanceRole", "stanceAnchor", "stanceRoute", "stancePost", "stanceHeading", "moduleOverrides", "groupId" }) do
        resident[key] = saved[key]
    end
    return { profileId = record.profileId, health = (tonumber(shell.health) or 100) * 100 / math.max(1, tonumber(shell.maximumHealth) or 100),
        identitySeed = memory.identitySeed or record.uid, actorUid = record.uid, actorGeneration = record.generation,
        actorMemory = saved, residentMemory = resident, shellState = saved.shellState, name = memory.name }
end

function E.guardStep(job)
    if job.kind ~= "mega" then job.phase = "sources"; return true end
    local actors = ProjectALife.ActorRegistry
    local ids, found = actors and actors.order or {}, job.guardCandidates or {}
    job.guardCandidates = found
    for _ = 1, E.settings.scanBatch do
        local uid = ids[job.guardAt]
        job.guardAt = job.guardAt + 1
        if uid == nil then
            local number = math.min(8, math.floor(#found / 2), math.max(1, job.size - Ledger.settings.membersMaximum))
            if number < 1 then return false, "no_resident_defenders" end
            for i = 1, number do job.guards[i] = E.memberFor(found[i]) end
            job.phase = "sources"
            return true
        end
        local r = (actors.peek or actors.read)(uid)
        local memory = r and r.memory or {}
        if r ~= nil and (r.lifecycle == "active" or r.lifecycle == "dormant") and r.factionId == job.site.factionId
                and memory.squadId == nil and memory.outpostSquadId == nil
                and (memory.outpostId == job.site.id or memory.encounter == "outpost:" .. job.site.id)
                and memory.partyId == nil then found[#found + 1] = r end
    end
    return true
end

function E.sourceEligible(q, site)
    local kind = q.task and q.task.kind or "idle"
    return q.state == "offline" and q.factionId == site.factionId and q.expedition == nil and q.expeditionReservedFor == nil
        and q.stagePending == nil and q.releasePending == nil and q.revenge == nil and q.plan == nil and q.adoptedFrom == nil
        and #(q.members or {}) > 0 and (kind == "idle" or kind == "patrol" or kind == "guard" or kind == "rest")
        and (q.x - site.x)^2 + (q.y - site.y)^2 <= E.settings.localTiles^2
end

function E.sourceStep(job)
    for _ = 1, E.settings.scanBatch do
        local id = job.ids[job.at]
        job.at = job.at + 1
        if id == nil then break end
        local q = Ledger.peek(id)
        if q ~= nil and E.sourceEligible(q, job.site) then
            job.selected[#job.selected + 1] = { id = q.id, revision = q.revision }
            job.count = job.count + #q.members
            if (job.kind == "trio" and #job.selected == 3)
                    or (job.kind == "mega" and job.count + #job.guards >= job.size) then
                job.phase = "route"
                return true
            end
        end
    end
    if job.at > #job.ids then return false, "insufficient_existing_squads" end
    return true
end

function E.routeStep(job)
    local state = job.routeJob
    for _ = 1, E.settings.scanBatch do
        local id = state.queue[state.at]
        if id == nil then return false, "no_road_route" end
        state.at = state.at + 1
        if id == job.target.nodeId then
            local route, cursor = {}, id
            for _ = 1, E.settings.routeMaximum do
                table.insert(route, 1, cursor)
                if cursor == job.home then job.route = route; job.phase = "commit"; return true end
                cursor = state.previous[cursor]
                if cursor == nil then return false, "route_invalid" end
            end
            return false, "route_too_long"
        end
        for neighbour in pairs(Graph.adjacency[id] or {}) do
            if not state.seen[neighbour] and Graph.nodes[neighbour] ~= nil and Graph.nodes[neighbour].seeded ~= true then
                state.seen[neighbour], state.previous[neighbour] = true, id
                state.queue[#state.queue + 1] = neighbour
                state.visited = state.visited + 1
                if state.visited > E.settings.graphMaximum then return false, "route_budget" end
            end
        end
    end
    return true
end

function E.tell(mission)
    if mission.told == true then return end
    mission.told = true
    local offline, notice = ProjectALife.OfflineDirector, ProjectALife.Standoff
    local point = Graph.nodes[mission.target.nodeId]
    if point == nil or notice == nil or type(notice.notify) ~= "function" then return end
    local line = mission.kind == "mega" and "Heard a big armed group is coming down the road, get somewhere safe"
        or "Three groups just left together, keep your eyes on the road"
    local count = 0
    for _, player in ipairs(offline and offline.playerList and offline.playerList() or {}) do
        if count >= 4 then break end
        if (player.x - point.x)^2 + (player.y - point.y)^2 <= 1500^2 then
            if notice.notify(player.key, line) then E.metrics.told = E.metrics.told + 1 end
            count = count + 1
        end
    end
end

function E.commit(job, hours)
    local prefix = job.kind == "trio" and "outpostsTrio" or "outpostsMega"
    if E.option(prefix .. "Enabled", true) ~= true or (tonumber(E.option(prefix .. "GapDays", 0)) or 0) <= 0
            or (tonumber(E.option(prefix .. "MaxActive", 0)) or 0) <= 0 then return false, "disabled" end
    local site = Sites.read(job.site.id)
    if site == nil or site.state == "expired" or site.factionId ~= job.site.factionId
            or not E.targetAllowed(site, job.target, hours) then return false, "site_or_target_changed" end
    if not E.historyRoom(E.data(), site.id) then return false, "site_history_full" end
    local actors = ProjectALife.ActorRegistry
    for _, guard in ipairs(job.guards) do
        local r = actors and (actors.peek or actors.read)(guard.actorUid)
        if r == nil or r.generation ~= guard.actorGeneration or r.factionId ~= site.factionId
                or (r.lifecycle ~= "active" and r.lifecycle ~= "dormant") then return false, "resident_changed" end
    end
    local speed = tonumber(ProjectALife.OfflineDirector and ProjectALife.OfflineDirector.settings.travelTilesPerHour) or 150
    local duration = math.max(0.1, Graph.routeLength(job.route) / math.max(20, speed))
    local guards = {}
    for index, guard in ipairs(job.guards) do guards[index] = { actorUid = guard.actorUid, actorGeneration = guard.actorGeneration } end
    local mission, why = Ledger.commitExpedition({ kind = job.kind, size = job.size, factionId = site.factionId, siteId = site.id,
        phase = #job.guards > 0 and "withdraw" or "travel", route = job.route, target = job.target,
        homeNode = job.home, homeX = site.x, homeY = site.y, departureHours = hours, arrivalHours = hours + duration,
        durationHours = duration, lastHours = hours, expiresHours = hours + E.settings.missionMaxHours,
        guards = guards, withdrawn = 0 }, job.selected, job.guards)
    if mission == nil then return false, why end
    local data = E.data()
    local row = data.sites[site.id] or {}
    if data.sites[site.id] == nil then
        local order = E.historyOrder(data)
        order[#order + 1] = site.id
    end
    row.factionId, row.activeMission, row[job.kind .. "DueHours"] = site.factionId, mission.id, hours + job.gapHours
    data.sites[site.id] = row
    Sites.update(site.id, site.revision, function(s) s.expeditionMission = mission.id; s.expeditionAway = 0 end)
    Ledger.dirty = true
    E.metrics[job.kind == "mega" and "megas" or "trios"] = E.metrics[job.kind == "mega" and "megas" or "trios"] + 1
    Ledger.record("outpost_expedition", { site = site.id, mission = mission.id, kind = job.kind,
        target = job.target.kind, destination = job.target.nodeId, members = job.kind == "mega" and job.size or job.count })
    E.tell(data.missions[mission.id])
    return true
end

function E.withdraw(mission, hours)
    local guard = mission.guards[mission.withdrawCursor]
    if guard == nil then
        if E.nowMs() < (tonumber(mission.retireUntilMs) or 0) then return 0 end
        local q = Ledger.peek(mission.headId)
        if q == nil or not Ledger.expeditionWithdrawDone(q.id, q.revision) then return 0 end
        mission.phase, mission.departureHours = "travel", hours
        mission.arrivalHours = hours + mission.durationHours
        Ledger.dirty = true
        return 1
    end
    local actors, service = ProjectALife.ActorRegistry, ProjectALife.SpawnService
    local r = actors and (actors.peek or actors.read)(guard.actorUid)
    local q = Ledger.peek(mission.headId)
    if q == nil then return 0 end
    if r ~= nil and r.lifecycle == "dead" then
        local member = Ledger.expeditionClone(q.members[mission.withdrawCursor])
        member.health = 0
        if not Ledger.expeditionReplaceMember(q.id, q.revision, mission.withdrawCursor, member) then return 0 end
        mission.withdrawCursor = mission.withdrawCursor + 1
        Ledger.dirty = true
        return 1
    end
    mission.cleanupBlocked = mission.cleanupBlocked or {}
    if not E.cleanupRetry(mission, guard.actorUid) then return 0 end
    if r ~= nil and r.lifecycle == "active" then
        if service == nil or type(service.dehydrate) ~= "function" then E.state.lastReason = "dehydrate_unavailable"; return 0 end
        local watchdog = ProjectALife.Watchdog
        local binding = watchdog and watchdog.bindings and watchdog.bindings[r.uid]
        local shell = binding and binding.shell
        local ok, why = service.dehydrate(r.uid, "render_out")
        if why == "shell_cleanup_deferred" then
            mission.cleanupBlocked[guard.actorUid] = true
            mission.cleanupBlockedSince = mission.cleanupBlockedSince or {}
            mission.cleanupBlockedSince[guard.actorUid] = E.nowMs()
            E.state.cleanupShells = E.state.cleanupShells or {}
            E.state.cleanupShells[guard.actorUid] = shell
            Ledger.dirty = true
        end
        if ok ~= true or why == "shell_cleanup_deferred" then E.state.lastReason = why or "withdraw_pending"; return 0 end
        r = (actors.peek or actors.read)(guard.actorUid)
    end
    if r ~= nil and r.lifecycle ~= "dormant" and r.lifecycle ~= "dead" then return 0 end
    local watchdog = ProjectALife.Watchdog
    if watchdog ~= nil and watchdog.bindings and watchdog.bindings[guard.actorUid] ~= nil then return 0 end
    if mission.withdrawSaved[guard.actorUid] ~= true then
        if r == nil then E.state.lastReason = "withdraw_receipt_missing"; return 0 end
        local member = E.memberFor(r)
        member.expeditionSource = "garrison"
        member.residentMemory = q.members[mission.withdrawCursor].residentMemory
        if r.lifecycle == "dead" then member.health = 0 end
        local updated = Ledger.expeditionReplaceMember(q.id, q.revision, mission.withdrawCursor, member)
        if not updated then return 0 end
        mission.withdrawSaved[guard.actorUid] = true
        Ledger.dirty = true
    end
    if r ~= nil and not actors.remove(r.uid, r.revision, "outpost_expedition") then return 0 end
    mission.withdrawCursor, mission.withdrawn = mission.withdrawCursor + 1, mission.withdrawn + 1
    mission.retireUntilMs = E.nowMs() + E.settings.retireGraceMs
    local site = Sites.read(mission.siteId)
    if site ~= nil and site.factionId == mission.factionId then
        Sites.update(site.id, site.revision, function(s)
            s.expeditionAway = mission.withdrawn
            s.expeditionMission = mission.id
            s.garrisonCount = math.max(0, (tonumber(s.garrisonCount) or 0) - 1)
        end)
    end
    E.metrics.withdrawn = E.metrics.withdrawn + 1
    Ledger.dirty = true
    return 1
end

function E.cleanupRetry(mission, uid)
    if not (mission.cleanupBlocked and mission.cleanupBlocked[uid]) then return true end
    local shell = E.state.cleanupShells and E.state.cleanupShells[uid]
    local adapter, fence = ProjectALife.ShellAdapter, ProjectALife.AIFence
    if shell == nil and fence ~= nil and type(fence.owned) == "table" and adapter ~= nil and type(adapter.shellIdentity) == "function" then
        local count = 0
        for body in pairs(fence.owned) do
            count = count + 1
            if count > 256 then return false end
            local identity = adapter.shellIdentity(body)
            if identity == uid then shell = body; break end
        end
        local since = mission.cleanupBlockedSince and mission.cleanupBlockedSince[uid] or E.nowMs()
        if shell == nil and E.nowMs() - since >= E.settings.retireGraceMs then
            mission.cleanupBlocked[uid] = nil
            Ledger.dirty = true
            return true
        end
    end
    if shell == nil or adapter == nil or type(adapter.cleanupShell) ~= "function" or adapter.cleanupShell(shell) ~= true then
        E.state.lastReason = "shell_cleanup_deferred"
        return false
    end
    mission.cleanupBlocked[uid] = nil
    if E.state.cleanupShells then E.state.cleanupShells[uid] = nil end
    Ledger.dirty = true
    return true
end

function E.residentReserved(uid)
    local data = E.data()
    for _, id in ipairs(data and data.order or {}) do
        local mission = data.missions[id]
        if mission ~= nil and (mission.phase == "withdraw" or mission.phase == "restore") then
            for _, member in ipairs(mission.guards or {}) do if member.actorUid == uid then return true end end
        end
    end
    return false
end

function E.position(q, mission, hours)
    local route = mission.route
    if mission.phase == "return" then route = mission.returnRoute end
    local started = tonumber(mission.departureHours) or hours
    local elapsed = math.max(0, hours - started)
    local speed = Graph.routeLength(route) / math.max(0.1, mission.durationHours)
    local passed = 0
    for i = 1, #route - 1 do
        local from, to = route[i], route[i + 1]
        local duration = (Graph.adjacency[from] or {})[to] / math.max(1, speed)
        if elapsed < passed + duration then
            local a, b = Graph.nodes[from], Graph.nodes[to]
            local fraction = math.max(0, math.min(1, (elapsed - passed) / duration))
            local point = { x = a.x + (b.x - a.x) * fraction, y = a.y + (b.y - a.y) * fraction }
            local snapped
            if Graph.roadIndex ~= nil then snapped = Graph.nearestRect(point.x, point.y, Graph.settings.roadSnapRadius, Graph.roadIndex) end
            if snapped ~= nil then point = snapped end
            q.x, q.y, q.nodeId = point.x, point.y, nil
            q.route = {}
            for at = i + 1, #route do q.route[#q.route + 1] = route[at] end
            q.legFrom, q.legStartedHours, q.legHours = from, started + passed, duration
            return
        end
        passed = passed + duration
    end
    local id = route[#route]
    q.x, q.y, q.nodeId, q.route = Graph.nodes[id].x, Graph.nodes[id].y, id, {}
    q.legFrom, q.legHours = id, nil
end

function E.step(q, hours, elapsed)
    if q.expeditionReservedFor ~= nil then q.lastSimulatedHours = hours; return true end
    local data = E.data()
    local m = data and data.missions[q.expedition]
    if m == nil then q.expedition = nil; return false end
    if m.phase == "withdraw" or m.phase == "restore" then return true end
    E.position(q, m, hours)
    q.task = { kind = "expedition", mode = m.kind, phase = m.phase, missionId = m.id,
        dest = m.phase == "return" and m.homeNode or m.target.nodeId, assignedHours = m.departureHours,
        untilHours = m.arrivalHours + E.settings.holdHours, stationary = #q.route == 0 }
    q.lastSimulatedHours, q.decisionDueHours = hours, m.arrivalHours + E.settings.holdHours
    E.metrics.steps = E.metrics.steps + 1
    return true
end

function E.safeRelease(mission, hours)
    local render = ProjectALife.RenderProtocol
    for _, id in ipairs(mission.squads) do
        local q = Ledger.peek(id)
        if q ~= nil and (q.state == "rendered" or q.state == "staging" or q.releasePending ~= nil) then
            if render == nil or type(render.expeditionRelease) ~= "function" then return false end
            if not q.releasePending and not q.expeditionReleasing and not render.canRetask(q, true) then return false end
            render.expeditionRelease(q, hours)
            return false
        end
    end
    return true
end

function E.finish(mission, hours)
    local data = E.data()
    local site = Sites.read(mission.siteId)
    if site ~= nil and site.expeditionMission == mission.id then
        Sites.update(site.id, site.revision, function(s)
            s.expeditionAway, s.expeditionMission = nil, nil
            if mission.phase == "complete" and s.factionId == mission.factionId then
                s.garrisonCount = (tonumber(s.garrisonCount) or 0) + (tonumber(mission.restoredGuards) or 0)
            end
        end)
    end
    local row = data.sites[mission.siteId]
    if row ~= nil and row.activeMission == mission.id then row.activeMission = nil end
    data.missions[mission.id] = nil
    for i, id in ipairs(data.order) do if id == mission.id then table.remove(data.order, i); break end end
    if mission.wiped ~= true then E.metrics.returned = E.metrics.returned + 1 end
    Ledger.record("expedition_settled", { mission = mission.id, site = mission.siteId, hours = hours })
    Ledger.dirty = true
end

function E.missionStep(mission, hours)
    mission.lastHours = hours
    if mission.phase == "withdraw" then return E.withdraw(mission, hours) end
    if mission.phase == "restore" then
        if mission.restoreResident ~= true or not E.sourceValid(mission, hours) then
            mission.restoreResident = false
            local row = E.data().sites[mission.siteId]
            if row ~= nil and row.activeMission == mission.id then row.activeMission = nil end
            local site = Sites.read(mission.siteId)
            if site ~= nil and site.expeditionMission == mission.id then
                Sites.update(site.id, site.revision, function(s)
                    s.expeditionAway, s.expeditionMission = nil, nil
                end)
            end
            Ledger.dirty = true
        end
        local q = Ledger.peek(mission.headId)
        if q == nil then return 0 end
        if mission.restoreResident ~= true then
            local index = tonumber(mission.detachCursor) or 1
            if index <= #q.members then
                local actors = ProjectALife.ActorRegistry
                local member = q.members[index]
                local record = actors and (actors.peek or actors.read)(member.actorUid)
                if record ~= nil and record.lifecycle ~= "dead" and type(actors.updateTransient) == "function" then
                    local updated = actors.updateTransient(record.uid, record.revision, function(current)
                        current.memory = E.detachResident(current.memory or {}, q, mission)
                    end, true)
                    if not updated then return 0 end
                end
                mission.detachCursor, Ledger.dirty = index + 1, true
                return 1
            end
        end
        if #(q.renderedUids or {}) < #q.members then return 0 end
        local actors = ProjectALife.ActorRegistry
        local living = 0
        for _, member in ipairs(q.members) do
            local record = actors and (actors.peek or actors.read)(member.actorUid)
            if record == nil then return 0 end
            if record.lifecycle ~= "dead" and mission.withdrawSaved[member.actorUid] then living = living + 1 end
        end
        mission.restoredGuards = mission.restoreResident and living or 0
        if Ledger.finishExpeditionRestore(mission) then E.finish(mission, hours); return 1 end
        return 0
    end
    local wiped, remaining = true, 0
    for _, id in ipairs(mission.squads) do
        local q = Ledger.peek(id)
        if q ~= nil and q.state ~= "wiped" and #q.members > 0 then wiped = false; remaining = remaining + #q.members end
    end
    if wiped then
        mission.wiped = true
        E.metrics.wiped = E.metrics.wiped + 1
        Ledger.record("expedition_wiped", { mission = mission.id, faction = mission.factionId, site = mission.siteId,
            destination = mission.target.nodeId, hours = hours })
        Ledger.settleExpedition(mission, hours, false)
        E.finish(mission, hours)
        return 1
    end
    local site = Sites.read(mission.siteId)
    local sourceValid = site ~= nil and site.state ~= "expired" and site.factionId == mission.factionId
    if hours >= mission.expiresHours or not sourceValid then
        if E.safeRelease(mission, hours) then
            Ledger.settleExpedition(mission, hours, false)
            if mission.phase == "complete" then E.finish(mission, hours) end
        end
        return 1
    end
    if mission.refreshSquad ~= nil then
        local id = mission.squads[mission.refreshSquad]
        if id == nil then mission.refreshSquad, mission.refreshMember = nil, nil
        else
            local q = Ledger.peek(id)
            local index = mission.refreshMember or 1
            local render = ProjectALife.RenderProtocol
            if q ~= nil and q.renderedUids and q.renderedUids[index] ~= nil and render and render.refreshExpeditionMember then
                render.refreshExpeditionMember(q, index)
                mission.refreshMember = index + 1
            else mission.refreshSquad, mission.refreshMember = mission.refreshSquad + 1, 1 end
        end
        Ledger.dirty = true
        return 1
    end
    if mission.phase == "travel" and hours >= mission.arrivalHours then mission.phase = "hold"; Ledger.dirty = true end
    if mission.phase == "hold" and hours >= mission.arrivalHours + E.settings.holdHours then
        mission.returnRoute = {}
        for i = #mission.route, 1, -1 do mission.returnRoute[#mission.returnRoute + 1] = mission.route[i] end
        mission.phase, mission.departureHours, mission.arrivalHours = "return", hours, hours + mission.durationHours
        for _, id in ipairs(mission.squads) do
            local q = Ledger.peek(id)
            if q ~= nil and q.state ~= "wiped" then
                Ledger.expeditionStep(q.id, q.revision, hours, 0)
                if q.renderedUids and #q.renderedUids > 0 then mission.refreshSquad, mission.refreshMember = 1, 1 end
            end
        end
        Ledger.dirty = true
        return 1
    end
    if mission.phase == "return" and hours >= mission.arrivalHours then
        if not E.safeRelease(mission, hours) then return 0 end
        for _, id in ipairs(mission.squads) do
            local q = Ledger.peek(id)
            if q ~= nil and q.state ~= "wiped" then Ledger.expeditionStep(q.id, q.revision, hours, 0) end
        end
        Ledger.settleExpedition(mission, hours, true)
        if mission.phase == "complete" then E.finish(mission, hours) end
        return 1
    end
    return 0
end

function E.tick(hours)
    if not Gate.authority() then return 0 end
    hours = tonumber(hours) or Gate.worldHours()
    E.pruneHistory(hours)
    local started, work = E.nowMs(), 0
    local job = E.state.job
    if job ~= nil then
        local ok, why = true, nil
        if job.phase == "guards" then ok, why = E.guardStep(job)
        elseif job.phase == "sources" then ok, why = E.sourceStep(job)
        elseif job.phase == "route" then ok, why = E.routeStep(job)
        elseif job.phase == "commit" then ok, why = E.commit(job, hours); E.state.job = nil end
        E.metrics.scanSteps = E.metrics.scanSteps + 1
        if not ok then E.state.job = nil; E.refuse(why or "planning_failed") end
        work = work + 1
    end
    if E.nowMs() - started >= E.settings.sliceMs then E.metrics.yields = E.metrics.yields + 1; return work end
    local data = E.data()
    if data == nil then return work end
    if #data.order > 0 then
        if E.state.missionCursor > #data.order then E.state.missionCursor = 1 end
        local m = data.missions[data.order[E.state.missionCursor]]
        E.state.missionCursor = E.state.missionCursor + 1
        if m ~= nil then work = work + E.missionStep(m, hours) end
    end
    if E.state.job == nil and E.nowMs() >= E.state.nextMs then
        E.state.nextMs = E.nowMs() + 60000
        local store = Sites.storageForProps()
        local sites = store and store.order or {}
        if #sites > 0 then
            if E.state.cursor > #sites then E.state.cursor = 1 end
            local site = Sites.read(sites[E.state.cursor])
            E.state.cursor = E.state.cursor + 1
            local lab = ProjectALife.Experiments
            local standing = site ~= nil and (site.state == "built" or site.state == "garrisoned")
            if site ~= nil and (standing or lab == nil or not lab.enabled("audworld_exp_quiet")) then
                local ok = E.dispatch(site.id, "mega", hours)
                if not ok then E.dispatch(site.id, "trio", hours) end
            end
        end
    end
    return work
end

function E.detachResident(memory, q, mission)
    memory.outpostId, memory.outpostSquadId, memory.encounter, memory.encounterKind = nil, nil, nil, nil
    memory.stance, memory.stanceRole, memory.stanceAnchor, memory.stanceRoute = nil, nil, nil, nil
    memory.stancePost, memory.stanceHeading, memory.stanceRouteIndex, memory.stanceRouteOneWay = nil, nil, nil, nil
    memory.quietIndoors, memory.quietIndoorsUntilHours = nil, nil
    memory.behavior, memory.adminMode, memory.behaviorProfile = "patrol", "patrol", "patrol"
    memory.home, memory.spawnOrigin = { x = q.x, y = q.y, z = 0 }, "expedition_return"
    memory.groupId = "expedition_survivors:" .. mission.id
    return memory
end

function E.sourceValid(mission, hours)
    local site = Sites.read(mission.siteId)
    return site ~= nil and site.state ~= "expired" and site.factionId == mission.factionId
        and (tonumber(hours) or Gate.worldHours()) < mission.expiresHours
end

function E.memoryFor(memory, q, index)
    local data = E.data()
    local mission = data and data.missions[q.expedition]
    local member = q.members and q.members[index]
    if mission == nil or member == nil then return memory end
    local result = E.copy(member.actorMemory or {})
    if mission.phase == "restore" then
        local resident = member.residentMemory or {}
        for _, key in ipairs({ "behavior", "adminMode", "behaviorProfile", "home", "spawnOrigin", "encounter", "encounterKind",
                "outpostId", "outpostSquadId", "stance", "stanceRole", "stanceAnchor", "stanceRoute", "stancePost", "stanceHeading", "moduleOverrides" }) do
            result[key] = resident[key]
        end
        local residentValid = mission.restoreResident == true and E.sourceValid(mission, Gate.worldHours())
        if not residentValid then
            mission.restoreResident, Ledger.dirty = false, true
            E.detachResident(result, q, mission)
        end
        result.squadId, result.expeditionId = nil, nil
        result.groupId = residentValid and resident.groupId or ("expedition_survivors:" .. mission.id)
        result.shellState = member.shellState
        return result
    end
    for key, value in pairs(memory) do result[key] = value end
    result.outpostId, result.outpostSquadId, result.quietIndoors, result.quietIndoorsUntilHours = nil, nil, nil, nil
    result.expeditionId = mission.id
    result.groupRole = index == 1 and "leader" or "member"
    result.conduct = index == 1 and "leader" or nil
    result.moduleOverrides = result.moduleOverrides or {}
    if mission.kind == "mega" then
        if index == 2 then result.conduct = "medic"; result.moduleOverrides.medic = "on"
        elseif index >= 5 and (index - 5) % 6 == 0 then result.conduct = "gunner"; result.moduleOverrides.gunner = "on" end
        result.groupRole = result.conduct or "rifleman"
    end
    result.stance, result.stanceRoute, result.stanceRouteIndex, result.stanceRouteOneWay = "route", {}, 1, true
    for _, node in ipairs(q.route or {}) do
        local point = Graph.nodes[node]
        if point ~= nil then result.stanceRoute[#result.stanceRoute + 1] = { x = point.x, y = point.y, z = 0 } end
    end
    if #result.stanceRoute == 0 then
        local point = Graph.nodes[mission.phase == "return" and mission.homeNode or mission.target.nodeId]
        if point ~= nil then result.stanceRoute[1] = { x = point.x, y = point.y, z = 0 } end
    end
    result.stanceAnchor = { x = q.x, y = q.y, z = 0 }
    return result
end

function E.charge(mission, factionId, count, hours)
    if factionId == nil or not E.hostile(mission.factionId, factionId) or count <= 0 then return false end
    local data = E.data()
    local debt = data.debts[mission.siteId]
    if debt == nil or debt.factionId ~= factionId then debt = { factionId = factionId, count = 0 } end
    debt.count, debt.untilHours = math.min(40, debt.count + count), hours + E.settings.debtHours
    data.debts[mission.siteId] = debt
    local n = 0
    for key in pairs(data.debts) do n = n + 1; if n > E.settings.debtMaximum then data.debts[key] = nil end end
    E.metrics.debt = E.metrics.debt + count
    Ledger.dirty = true
    return true
end

function E.onBattle(loser, winner, lost, hours)
    if not Gate.authority() or type(lost) ~= "table" then return end
    local data = E.data()
    local lm, wm = data.missions[loser.expedition], data.missions[winner.expedition]
    if lm ~= nil then E.repay(lm, winner.factionId, tonumber(lost.winner) or 0) end
    if wm ~= nil then E.repay(wm, loser.factionId, tonumber(lost.loser) or 0) end
    if lm ~= nil then E.charge(lm, winner.factionId, tonumber(lost.loser) or 0, hours) end
    if wm ~= nil then E.charge(wm, loser.factionId, tonumber(lost.winner) or 0, hours) end
end

function E.repay(mission, factionId, count)
    local data = E.data()
    local debt = data.debts[mission.siteId]
    if debt == nil or debt.factionId ~= factionId or count <= 0 then return false end
    debt.count = math.max(0, debt.count - count)
    if debt.count == 0 then data.debts[mission.siteId] = nil end
    Ledger.dirty = true
    return true
end

function E.noteDeath(actor, kind, key, x, y)
    if not Gate.authority() or type(actor) ~= "table" then return end
    local memory = actor.memory or {}
    local data = E.data()
    local mission = data.missions[memory.expeditionId]
    if mission == nil then return end
    mission.deaths = mission.deaths or {}
    if mission.deaths[actor.uid] then return end
    mission.deaths[actor.uid] = true
    if kind == "actor" or kind == "npc" then
        local actors = ProjectALife.ActorRegistry
        local killer = actors and (actors.peek or actors.read)(key)
        if killer ~= nil then E.charge(mission, killer.factionId, 1, Gate.worldHours()) end
    end
    Ledger.dirty = true
end

function E.qa()
    local result = E.copy(E.metrics)
    local data = E.data()
    result.trioActive, result.megaActive = E.active("trio"), E.active("mega")
    result.active, result.restoring = result.trioActive + result.megaActive, 0
    for _, id in ipairs(data and data.order or {}) do
        if data.missions[id] ~= nil and data.missions[id].phase == "restore" then result.restoring = result.restoring + 1 end
    end
    result.lastReason = E.state.lastReason
    result.sites = {}
    for id, row in pairs(data and data.sites or {}) do
        if #result.sites >= 32 then break end
        result.sites[#result.sites + 1] = { id = id, factionId = row.factionId, active = row.activeMission,
            trioDueHours = row.trioDueHours, megaDueHours = row.megaDueHours }
    end
    return result
end

return E
