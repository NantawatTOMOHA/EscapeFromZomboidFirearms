require "ProjectALife/Core/ALifeFloorGuard"

ProjectALife = ProjectALife or {}

local Scar = { fallbackFloor = "blends_natural_01_64", margin = 6, metrics = { filled = 0, refused = 0 } }
ProjectALife.ScarFix = Scar

local function number(value)
    local n = tonumber(value)
    if n == nil or n ~= n then return nil end
    return n
end

function Scar.rects(sites)
    local list = {}
    for _, site in pairs(type(sites) == "table" and sites or {}) do
        local bounds = type(site) == "table" and site.bounds or nil
        if type(bounds) == "table" then
            local x1, y1, x2, y2 = number(bounds.x1), number(bounds.y1), number(bounds.x2), number(bounds.y2)
            if x1 ~= nil and y1 ~= nil and x2 ~= nil and y2 ~= nil then
                list[#list + 1] = { x1 = math.min(x1, x2), y1 = math.min(y1, y2), x2 = math.max(x1, x2), y2 = math.max(y1, y2) }
            end
        end
    end
    return list
end

function Scar.inside(rects, x, y, margin)
    x, y = number(x), number(y)
    if x == nil or y == nil then return false end
    margin = number(margin) or Scar.margin
    for _, rect in ipairs(rects or {}) do
        if x >= rect.x1 - margin and x <= rect.x2 + margin and y >= rect.y1 - margin and y <= rect.y2 + margin then return true end
    end
    return false
end

function Scar.bare(square, z)
    if square == nil or math.floor(number(z) or 0) ~= 0 or type(square.getFloor) ~= "function" then return false end
    local ok, floor = pcall(square.getFloor, square)
    return ok and floor == nil
end

function Scar.fill(square, z)
    if not Scar.bare(square, z) then return false end
    if type(square.addFloor) ~= "function" then
        Scar.metrics.refused = Scar.metrics.refused + 1
        return false
    end
    local ok, floor = pcall(ProjectALife.FloorGuard.add, square, Scar.fallbackFloor)
    if ok and floor ~= nil then
        Scar.metrics.filled = Scar.metrics.filled + 1
        if type(isServer) == "function" and isServer() and type(floor.transmitCompleteItemToClients) == "function" then
            pcall(floor.transmitCompleteItemToClients, floor)
        end
        return true
    end
    Scar.metrics.refused = Scar.metrics.refused + 1
    return false
end

return Scar
