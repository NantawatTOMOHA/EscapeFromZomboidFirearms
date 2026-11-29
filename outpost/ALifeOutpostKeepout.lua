require "ProjectALife/Core/ALifeExperiments"

ProjectALife = ProjectALife or {}

local Keepout = {
    settings = {
        radius = 60,
        cell = 16,
        cap = 900,
        keepDays = 45,
        observeReach = 40,
        observeEveryMs = 3000,
        observeBudget = 80,
        scanStep = 6,
        scanChunk = 32,
        buildEveryMs = 10000,
        ignoreMargin = 12,
        memoMs = 2000,
    },
    adapters = {},
    cursors = {},
    lastMs = {},
    buildAt = {},
    fallback = nil,
    metrics = { observed = 0, noted = 0, pruned = 0, siteRefused = 0, buildRefused = 0, scans = 0, scanHits = 0,
        saved = 0 },
}
ProjectALife.OutpostKeepout = Keepout

function Keepout.on(row)
    local lab = ProjectALife.Experiments
    return lab ~= nil and type(lab.enabled) == "function" and lab.enabled(row) == true
end

function Keepout.nowMs()
    if type(Keepout.adapters.nowMs) == "function" then return Keepout.adapters.nowMs() end
    if type(getTimestampMs) == "function" then return tonumber(getTimestampMs()) or 0 end
    return 0
end

function Keepout.hours()
    if type(Keepout.adapters.worldHours) == "function" then return tonumber(Keepout.adapters.worldHours()) or 0 end
    local hours = 0
    if type(getGameTime) == "function" then
        local ok, value = pcall(function() return getGameTime():getWorldAgeHours() end)
        if ok then hours = tonumber(value) or 0 end
    end
    return hours
end

function Keepout.radius()
    local radius = tonumber(Keepout.settings.radius) or 60
    local policy = ProjectALife.SpawnPolicy
    local wide = policy ~= nil and tonumber(policy.installationMargin) or nil
    if wide ~= nil and wide > radius then radius = wide end
    return radius
end

function Keepout.store()
    local persistence = ProjectALife.Persistence
    local value = nil
    if persistence ~= nil and type(persistence.bucket) == "function" then
        value = persistence.bucket("outpostKeepout", { cells = {}, count = 0 })
    end
    if type(value) ~= "table" then
        Keepout.fallback = Keepout.fallback or { cells = {}, count = 0 }
        value = Keepout.fallback
    end
    value.cells = type(value.cells) == "table" and value.cells or {}
    value.count = tonumber(value.count) or 0
    return value
end

function Keepout.touch()
    local persistence = ProjectALife.Persistence
    if persistence ~= nil and type(persistence.touch) == "function" then persistence.touch() end
end

function Keepout.reset()
    Keepout.cursors, Keepout.lastMs, Keepout.buildAt, Keepout.fallback, Keepout.memo = {}, {}, {}, nil, nil
    Keepout.metrics = { observed = 0, noted = 0, pruned = 0, siteRefused = 0, buildRefused = 0, scans = 0,
        scanHits = 0, saved = 0 }
end

function Keepout.cellKey(x, y)
    local size = Keepout.settings.cell
    return tostring(math.floor(x / size)) .. ":" .. tostring(math.floor(y / size))
end

function Keepout.prune(store, hours)
    local limit = (tonumber(Keepout.settings.keepDays) or 45) * 24
    local stale, oldest, oldestKey = 0, nil, nil
    for key, row in pairs(store.cells) do
        if type(row) ~= "table" or hours - (tonumber(row.h) or 0) > limit then
            store.cells[key] = nil
            store.count = math.max(0, store.count - 1)
            stale = stale + 1
        elseif oldest == nil or (tonumber(row.h) or 0) < oldest then
            oldest, oldestKey = tonumber(row.h) or 0, key
        end
    end
    if stale == 0 and oldestKey ~= nil and store.count >= Keepout.settings.cap then
        store.cells[oldestKey] = nil
        store.count = math.max(0, store.count - 1)
        stale = 1
    end
    Keepout.metrics.pruned = Keepout.metrics.pruned + stale
    return stale
end

function Keepout.note(x, y, kind, hours)
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or type(kind) ~= "string" then return false end
    hours = tonumber(hours) or Keepout.hours()
    local store = Keepout.store()
    local key = Keepout.cellKey(x, y)
    local row = store.cells[key]
    if type(row) == "table" then
        if hours - (tonumber(row.h) or 0) >= 1 then
            row.h = hours
            Keepout.touch()
        end
        return false
    end
    if store.count >= Keepout.settings.cap then Keepout.prune(store, hours) end
    store.cells[key] = { x = math.floor(x), y = math.floor(y), k = kind, h = hours }
    store.count = store.count + 1
    Keepout.metrics.noted = Keepout.metrics.noted + 1
    Keepout.touch()
    return true
end

function Keepout.covered(store, x, y, hours)
    local row = store.cells[Keepout.cellKey(x, y)]
    return type(row) == "table" and hours - (tonumber(row.h) or 0) < 1
end

function Keepout.gap(x, y, box)
    local dx, dy = 0, 0
    if x < box.x1 then dx = box.x1 - x elseif x > box.x2 then dx = x - box.x2 end
    if y < box.y1 then dy = box.y1 - y elseif y > box.y2 then dy = y - box.y2 end
    return math.sqrt(dx * dx + dy * dy)
end

function Keepout.boxGap(a, b)
    local dx = math.max(0, a.x1 - b.x2, b.x1 - a.x2)
    local dy = math.max(0, a.y1 - b.y2, b.y1 - a.y2)
    return math.sqrt(dx * dx + dy * dy)
end

function Keepout.boxesApart(a, b)
    return a.x2 < b.x1 or a.x1 > b.x2 or a.y2 < b.y1 or a.y1 > b.y2
end

function Keepout.ownBoxes()
    local boxes = {}
    local registry = ProjectALife.OutpostRegistry
    if registry == nil or type(registry.list) ~= "function" then return boxes end
    local margin = Keepout.settings.ignoreMargin
    for _, site in ipairs(registry.list()) do
        local bounds = type(site) == "table" and site.bounds or nil
        if type(bounds) == "table" and tonumber(bounds.x1) ~= nil
                and (site.state ~= "expired" or (tonumber(site.propCount) or 0) > 0) then
            boxes[#boxes + 1] = { x1 = bounds.x1 - margin, y1 = bounds.y1 - margin,
                x2 = bounds.x2 + margin, y2 = bounds.y2 + margin }
        end
    end
    local havens = ProjectALife.Havens
    if havens ~= nil and type(havens.activeList) == "function" then
        for _, haven in ipairs(havens.activeList()) do
            local b = type(haven) == "table" and haven.bounds or nil
            if type(b) == "table" and tonumber(b.x1) ~= nil then
                boxes[#boxes + 1] = { x1 = b.x1 - margin, y1 = b.y1 - margin, x2 = b.x2 + margin, y2 = b.y2 + margin }
            end
        end
    end
    return boxes
end

function Keepout.ignored(x, y, boxes)
    for _, box in ipairs(boxes or {}) do
        if x >= box.x1 and x <= box.x2 and y >= box.y1 and y <= box.y2 then return true end
    end
    return false
end

function Keepout.siteTag(object)
    if object.getModData == nil then return nil end
    local data = object:getModData()
    if type(data) ~= "table" then return nil end
    return data.ProjectALifeSiteId or data.ProjectALifeOutpostSite or data.ProjectALifeRadioSite
        or data.ProjectALifeHeliCrate or data.ProjectALifeOutpostVehicleSite
end

function Keepout.plantData(object)
    if object.hasModData == nil or object.getModData == nil or object:hasModData() ~= true then return false end
    local data = object:getModData()
    return type(data) == "table" and data.state ~= nil and data.nbOfGrow ~= nil and data.health ~= nil
end

function Keepout.objectKind(object)
    if object == nil or type(instanceof) ~= "function" then return nil end
    if instanceof(object, "IsoThumpable") then
        if Keepout.siteTag(object) ~= nil then return nil end
        if object.isDismantable ~= nil and object:isDismantable() == true then return "build" end
        return nil
    end
    if instanceof(object, "IsoGenerator") then return "generator" end
    if Keepout.plantData(object) then return "farm" end
    return nil
end

function Keepout.squareKind(square)
    if square == nil or square.getObjects == nil then return nil end
    local objects = square:getObjects()
    if objects == nil then return nil end
    for index = 0, (tonumber(objects:size()) or 0) - 1 do
        local kind = Keepout.objectKind(objects:get(index))
        if kind ~= nil then return kind end
    end
    return nil
end

function Keepout.squareAt(x, y, z)
    if type(Keepout.adapters.squareAt) == "function" then return Keepout.adapters.squareAt(x, y, z) end
    if type(getCell) ~= "function" then return nil end
    local cell = getCell()
    if cell == nil or cell.getGridSquare == nil then return nil end
    return cell:getGridSquare(x, y, z)
end

function Keepout.asleep(player)
    if type(Keepout.adapters.asleep) == "function" then return Keepout.adapters.asleep(player) == true end
    local kind = type(player)
    if (kind ~= "userdata" and kind ~= "table") or player.isAsleep == nil then return false end
    return player:isAsleep() == true
end

function Keepout.sleepers()
    local result = {}
    local source = Keepout.adapters.players
    local list = nil
    if type(source) == "function" then
        list = source()
    else
        local locator = ProjectALife.PlayerLocator
        if locator ~= nil and type(locator.list) == "function" then list = locator.list() end
    end
    for _, player in ipairs(type(list) == "table" and list or {}) do
        local at = nil
        if type(player) == "table" and player.player ~= nil then
            at = player
            player = player.player
        elseif type(Keepout.adapters.position) == "function" then
            at = Keepout.adapters.position(player)
        elseif player ~= nil and player.getX ~= nil then
            at = { x = player:getX(), y = player:getY() }
        end
        if at ~= nil and tonumber(at.x) ~= nil and tonumber(at.y) ~= nil and Keepout.asleep(player) then
            result[#result + 1] = { x = tonumber(at.x), y = tonumber(at.y) }
        end
    end
    return result
end

function Keepout.homeBoxes()
    local boxes = {}
    local heat = ProjectALife.BaseHeat
    if heat ~= nil then
        if type(heat.zones) == "function" then
            local ok, zones = pcall(heat.zones)
            for _, zone in ipairs(ok and type(zones) == "table" and zones or {}) do
                if type(zone) == "table" and tonumber(zone.x1) ~= nil and tonumber(zone.y1) ~= nil
                        and tonumber(zone.x2) ~= nil and tonumber(zone.y2) ~= nil then
                    boxes[#boxes + 1] = { x1 = tonumber(zone.x1), y1 = tonumber(zone.y1),
                        x2 = tonumber(zone.x2), y2 = tonumber(zone.y2), kind = "base" }
                end
            end
        end
        if type(heat.occupiedBases) == "function" then
            local ok, bases = pcall(heat.occupiedBases)
            for _, base in ipairs(ok and type(bases) == "table" and bases or {}) do
                if type(base) == "table" and tonumber(base.x1) ~= nil and tonumber(base.y1) ~= nil
                        and tonumber(base.x2) ~= nil and tonumber(base.y2) ~= nil then
                    boxes[#boxes + 1] = { x1 = tonumber(base.x1), y1 = tonumber(base.y1),
                        x2 = tonumber(base.x2), y2 = tonumber(base.y2), kind = "base" }
                end
            end
        end
    end
    if type(Keepout.adapters.safehouses) == "function" then
        local ok, houses = pcall(Keepout.adapters.safehouses)
        for _, house in ipairs(ok and type(houses) == "table" and houses or {}) do
            boxes[#boxes + 1] = { x1 = house.x, y1 = house.y, x2 = house.x + (house.w or 0),
                y2 = house.y + (house.h or 0), kind = "safehouse" }
        end
    elseif SafeHouse ~= nil and type(SafeHouse.getSafehouseList) == "function" then
        local ok, list = pcall(SafeHouse.getSafehouseList)
        if ok and list ~= nil and list.size ~= nil then
            for index = 0, (tonumber(list:size()) or 0) - 1 do
                local house = list:get(index)
                if house ~= nil and house.getX ~= nil and house.getW ~= nil then
                    boxes[#boxes + 1] = { x1 = house:getX(), y1 = house:getY(), x2 = house:getX() + house:getW(),
                        y2 = house:getY() + house:getH(), kind = "safehouse" }
                end
            end
        end
    end
    return boxes
end

function Keepout.find(bounds, ignore)
    if type(bounds) ~= "table" or tonumber(bounds.x1) == nil then return nil end
    local radius = Keepout.radius()
    local hours = Keepout.hours()
    local limit = (tonumber(Keepout.settings.keepDays) or 45) * 24
    if Keepout.on("outpost_keepout_evidence") then
        local store = Keepout.store()
        for _, row in pairs(store.cells) do
            if type(row) == "table" and tonumber(row.x) ~= nil and hours - (tonumber(row.h) or 0) <= limit
                    and Keepout.gap(row.x, row.y, bounds) <= radius
                    and not (ignore ~= nil and Keepout.ignored(row.x, row.y, { ignore })) then
                return tostring(row.k or "build"), row.x, row.y
            end
        end
    end
    for _, box in ipairs(Keepout.homeBoxes()) do
        if not (ignore ~= nil and not Keepout.boxesApart(box, ignore)) and Keepout.boxGap(box, bounds) <= radius then
            return box.kind, box.x1, box.y1
        end
    end
    for _, at in ipairs(Keepout.sleepers()) do
        if Keepout.gap(at.x, at.y, bounds) <= radius then return "sleep", at.x, at.y end
    end
    return nil
end

function Keepout.siteWhy(bounds, ignore)
    if not Keepout.on("outpost_keepout_site") or type(bounds) ~= "table" then return nil end
    local now = Keepout.nowMs()
    local key = tostring(bounds.x1) .. ":" .. tostring(bounds.y1) .. ":" .. tostring(bounds.x2) .. ":" .. tostring(bounds.y2)
    local memo = Keepout.memo
    if memo ~= nil and memo.key == key and now >= memo.atMs and now - memo.atMs < Keepout.settings.memoMs then
        return memo.why
    end
    local kind = Keepout.find(bounds, ignore)
    local why = nil
    if kind ~= nil then
        why = "keepout_" .. kind
        Keepout.metrics.siteRefused = Keepout.metrics.siteRefused + 1
    end
    Keepout.memo = { key = key, atMs = now, why = why }
    return why
end

function Keepout.pointWhy(x, y, bounds)
    if not Keepout.on("outpost_keepout_haven") then return nil end
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil then return nil end
    local box = type(bounds) == "table" and tonumber(bounds.x1) ~= nil and bounds
        or { x1 = x, y1 = y, x2 = x, y2 = y }
    local kind = Keepout.find(box, nil)
    if kind == nil then return nil end
    Keepout.metrics.siteRefused = Keepout.metrics.siteRefused + 1
    return "keepout_" .. kind
end

function Keepout.scanBegin(bounds)
    if type(bounds) ~= "table" or tonumber(bounds.x1) == nil then return nil end
    local radius = Keepout.radius()
    local step = math.max(2, math.floor(tonumber(Keepout.settings.scanStep) or 6))
    local x1, y1 = math.floor(bounds.x1 - radius), math.floor(bounds.y1 - radius)
    local x2, y2 = math.floor(bounds.x2 + radius), math.floor(bounds.y2 + radius)
    local firstX = x1 + (step - x1 % step) % step
    local firstY = y1 + (step - y1 % step) % step
    local lines = math.floor((x2 - firstX) / step) + 1
    local rows = math.floor((y2 - firstY) / step) + 1
    Keepout.metrics.scans = Keepout.metrics.scans + 1
    return { bounds = bounds, radius = radius, step = step, x1 = x1, y1 = y1, x2 = x2, y2 = y2,
        firstX = firstX, firstY = firstY, lines = math.max(0, lines), rows = math.max(0, rows),
        height = y2 - y1 + 1, width = x2 - x1 + 1, index = 0, boxes = Keepout.ownBoxes() }
end

function Keepout.scanPoint(scan, index)
    local verticals = scan.lines * scan.height
    if index < verticals then
        local line = math.floor(index / scan.height)
        return scan.firstX + line * scan.step, scan.y1 + index % scan.height
    end
    local rest = index - verticals
    local row = math.floor(rest / scan.width)
    return scan.x1 + rest % scan.width, scan.firstY + row * scan.step
end

function Keepout.scanStep(scan, budgetMs, clock)
    if scan == nil then return true, nil end
    local total = scan.lines * scan.height + scan.rows * scan.width
    local began = type(clock) == "function" and clock() or 0
    local chunk = math.max(1, math.floor(tonumber(Keepout.settings.scanChunk) or 32))
    local sinceClock = 0
    while scan.index < total do
        local x, y = Keepout.scanPoint(scan, scan.index)
        scan.index = scan.index + 1
        if Keepout.gap(x, y, scan.bounds) <= scan.radius and not Keepout.ignored(x, y, scan.boxes) then
            local kind = Keepout.squareKind(Keepout.squareAt(x, y, 0))
            if kind ~= nil then
                Keepout.metrics.scanHits = Keepout.metrics.scanHits + 1
                return true, kind, x, y
            end
        end
        sinceClock = sinceClock + 1
        if budgetMs ~= nil and type(clock) == "function" and sinceClock >= chunk then
            sinceClock = 0
            if clock() - began >= budgetMs then return false, nil end
        end
    end
    return true, nil
end

function Keepout.observePlayer(index, row, hours, boxes)
    local x, y = tonumber(row.x), tonumber(row.y)
    if x == nil or y == nil then return 0 end
    local noted = 0
    if Keepout.asleep(row.player) and Keepout.note(x, y, "sleep", hours) then noted = noted + 1 end
    local reach = math.max(4, math.floor(tonumber(Keepout.settings.observeReach) or 40))
    local side = reach * 2 + 1
    local total = side * side
    local store = Keepout.store()
    local cursor = tonumber(Keepout.cursors[index]) or 0
    local originX, originY = math.floor(x) - reach, math.floor(y) - reach
    local size, memo = Keepout.settings.cell, {}
    for _ = 1, math.max(1, math.floor(tonumber(Keepout.settings.observeBudget) or 80)) do
        local at = cursor % total
        cursor = cursor + 1
        local sx, sy = originX + at % side, originY + math.floor(at / side)
        local cellId = math.floor(sx / size) * 65536 + math.floor(sy / size)
        local held = memo[cellId]
        if held == nil then
            held = Keepout.covered(store, sx, sy, hours)
            memo[cellId] = held
        end
        if not held and not Keepout.ignored(sx, sy, boxes) then
            local kind = Keepout.squareKind(Keepout.squareAt(sx, sy, 0))
            if kind ~= nil and Keepout.note(sx, sy, kind, hours) then
                noted = noted + 1
                memo[cellId] = true
            end
        end
    end
    Keepout.cursors[index] = cursor % total
    Keepout.metrics.observed = Keepout.metrics.observed + 1
    return noted
end

function Keepout.tick(list, hours, now)
    if not Keepout.on("outpost_keepout_evidence") then return 0 end
    now = tonumber(now) or Keepout.nowMs()
    local work, boxes = 0, nil
    for index, row in ipairs(type(list) == "table" and list or {}) do
        local last = Keepout.lastMs[index]
        if type(row) == "table" and (last == nil or now < last or now - last >= Keepout.settings.observeEveryMs) then
            Keepout.lastMs[index] = now
            boxes = boxes or Keepout.ownBoxes()
            work = work + Keepout.observePlayer(index, row, tonumber(hours) or Keepout.hours(), boxes)
        end
    end
    return work
end

function Keepout.indoors(player)
    if player == nil or player.getCurrentSquare == nil then return false end
    local square = player:getCurrentSquare()
    return square ~= nil and square.getBuilding ~= nil and square:getBuilding() ~= nil
end

function Keepout.onSave()
    if not Keepout.on("outpost_keepout_evidence") then return 0 end
    local hours = Keepout.hours()
    local noted = 0
    local locator = ProjectALife.PlayerLocator
    local list = type(Keepout.adapters.players) == "function" and Keepout.adapters.players()
        or (locator ~= nil and type(locator.list) == "function" and locator.list() or {})
    for _, player in ipairs(type(list) == "table" and list or {}) do
        local source = type(player) == "table" and player.player or player
        local at = type(player) == "table" and player.x ~= nil and player
            or (source ~= nil and source.getX ~= nil and { x = source:getX(), y = source:getY() } or nil)
        if at ~= nil and (Keepout.asleep(source) or Keepout.indoors(source)) and Keepout.note(at.x, at.y, "save", hours) then
            noted = noted + 1
        end
    end
    Keepout.metrics.saved = Keepout.metrics.saved + noted
    return noted
end

function Keepout.buildWhy(site, now)
    if type(site) ~= "table" or site.adminBuilt == true or not Keepout.on("outpost_keepout_build") then return nil end
    now = tonumber(now) or Keepout.nowMs()
    local last = Keepout.buildAt[site.id]
    if last ~= nil and now >= last and now - last < Keepout.settings.buildEveryMs then return nil end
    Keepout.buildAt[site.id] = now
    local kind = Keepout.find(site.bounds, nil)
    if kind == nil then return nil end
    Keepout.metrics.buildRefused = Keepout.metrics.buildRefused + 1
    return "keepout_" .. kind
end

function Keepout.drainWhy(site)
    if type(site) ~= "table" or site.adminBuilt == true or not Keepout.on("outpost_keepout_drain") then return nil end
    local bounds = type(site.bounds) == "table" and site.bounds or nil
    if bounds == nil or tonumber(bounds.x1) == nil then return nil end
    local margin = Keepout.settings.ignoreMargin
    local own = { x1 = bounds.x1 - margin, y1 = bounds.y1 - margin, x2 = bounds.x2 + margin, y2 = bounds.y2 + margin }
    local kind = Keepout.find(bounds, own)
    if kind == nil then return nil end
    return "keepout_" .. kind
end

if type(Events) == "table" and Events.OnSave ~= nil and type(Events.OnSave.Add) == "function" then
    Events.OnSave.Add(function() pcall(Keepout.onSave) end)
end

return Keepout
