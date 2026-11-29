require "ProjectALife/Core/ALifeExperiments"
require "ProjectALife/Core/ALifeServerDiag"
require "ProjectALife/Records/ALifeFactionSpawnRules"
require "ProjectALife/Outposts/ALifeOutpostPresets"
require "ProjectALife/Outposts/ALifeOutpostTemplates"
ProjectALife = ProjectALife or {}

local Diag = {
    lineRow = "outpostdiag_holders",
    bootRow = "outpostdiag_bloc_boot",
    tag = "OUTPOST_HOLDERS",
    marker = "[ALIFE-OUTPOST]",
    everyMs = 600000,
    idsPerReason = 8,
    bootIds = 16,
    lineMax = 1800,
    triggers = { no_eligible_preset = true, no_preset_for_day = true },
    adapters = {},
    lastAtMs = nil,
    heldSince = 0,
    bootDone = false,
    lastLine = nil,
    bootLine = nil,
    metrics = { lines = 0, held = 0, bootLines = 0 },
}
ProjectALife.OutpostHolderDiag = Diag

function Diag.on(name)
    local lab = ProjectALife.Experiments
    return lab ~= nil and type(lab.enabled) == "function" and lab.enabled(name) == true
end

function Diag.nowMs()
    if type(Diag.adapters.nowMs) == "function" then return Diag.adapters.nowMs() end
    if type(getTimestampMs) == "function" then return getTimestampMs() end
    return 0
end

function Diag.say(line)
    local sd = ProjectALife.ServerDiag
    if sd ~= nil and type(sd.say) == "function" then return sd.say(Diag.tag, line, false) end
    print(line)
    return true
end

function Diag.kindOf(preset)
    if type(preset) == "table" and preset.id == "forest_camp" then return "camp" end
    return "outpost"
end

function Diag.source(catalog)
    local custom = ProjectALife.CustomFactions
    local records = {}
    if type(custom) == "table" and type(custom.factions) == "table" then records = custom.factions end
    local shipped = nil
    if type(catalog) == "table" and type(catalog.shipped) == "table" and type(catalog.shipped.factions) == "table" then
        shipped = catalog.shipped.factions
    end
    local out = { new = 0, edited = 0, deleted = 0, ids = {}, kind = "default", file = "local" }
    for _, record in ipairs(records) do
        if type(record) == "table" and type(record.id) == "string" then
            if type(record.general) == "table" and record.general.deleted == true then
                out.deleted = out.deleted + 1
            else
                out.ids[record.id] = true
                if shipped ~= nil and shipped[record.id] ~= nil then
                    out.edited = out.edited + 1
                else
                    out.new = out.new + 1
                end
            end
        end
    end
    if out.new + out.edited + out.deleted > 0 then out.kind = "creator" end
    if type(custom) == "table" and custom.serverManaged == true then out.file = "server" end
    return out
end

function Diag.sourceText(src)
    if src.kind == "default" then return "default(file=" .. src.file .. ")" end
    return "creator(new=" .. tostring(src.new) .. " edited=" .. tostring(src.edited) .. " deleted="
        .. tostring(src.deleted) .. " file=" .. src.file .. ")"
end

function Diag.baseWhy(rules, faction, day, hour, populated)
    if populated[faction.id] ~= true then return "no_members" end
    local late = ProjectALife.LateFactions
    if late ~= nil and type(late.allows) == "function" and not late.allows(faction, day) then return "season_day" end
    if rules.visitorOnly(faction) then return "visitor_only" end
    if rules.collapsed(faction, day) then return "settings_outbreak_collapse" end
    local switch = ProjectALife.FactionSwitch
    local off = nil
    if switch ~= nil and type(switch.reason) == "function" then off = switch.reason(faction) end
    if off == "admin" then return "faction_override" end
    if off ~= nil then return "settings_faction_group" end
    if not rules.hostileAllowed() and (rules.hostile(faction) or faction.id == "alife_the_tithe") then
        return "settings_hostile_off"
    end
    if faction.test == true then return "test_faction" end
    local spawn = faction.spawn
    if type(spawn) ~= "table" or spawn.enabled == false or spawn.natural == false or spawn.hiddenFromSpawn == true then
        return "disabled"
    end
    if (tonumber(spawn.odds) or 0) <= 0 then return "odds_zero" end
    if rules.earlyLooterScale(faction, day) <= 0 then return "settings_early_looters" end
    if not rules.withinDays(spawn, rules.windowDay(faction, day)) or not rules.funnelOpen(faction, day)
            or rules.eraScale(faction, day) <= 0 then
        return "season_day"
    end
    if not rules.activeAtHour(spawn, hour) then return "hour_window" end
    return nil
end

function Diag.templateWhy(rules, faction, preset)
    local templates = ProjectALife.OutpostTemplates
    local pool = templates ~= nil and type(templates.pools) == "table" and templates.pools[preset.family] or nil
    if pool == nil then return "template_no_pool" end
    if type(faction.general) == "table" and faction.general.checkpoint == true then return "checkpoint_faction" end
    local bloc = rules.blocOf(faction)
    if bloc == nil then return "missing_bloc" end
    if type(pool.blocs) ~= "table" or pool.blocs[tostring(bloc)] ~= true then return "bloc_not_in_pool" end
    local hostile = rules.hostile(faction) == true
    if pool.hostile == true and not hostile then return "pool_needs_hostile" end
    if pool.peaceful == true and hostile then return "pool_needs_peaceful" end
    if not hostile and pool.state ~= true and rules.survivorOutposts() ~= true then return "settings_survivor_holds_off" end
    return "unexplained"
end

function Diag.groundWhy(rules, faction, preset)
    if preset.template == true then return Diag.templateWhy(rules, faction, preset) end
    if rules.hostile(faction) or faction.id == "alife_the_tithe" and rules.outlaw(faction) then
        if rules.blocOf(faction) == nil then return "missing_bloc" end
        return "bloc_not_outlaw"
    end
    if preset.hostileToPlayers == true then return "preset_hostile_only" end
    if rules.survivorHolders[tostring(faction.id)] ~= true then return "not_holder_list" end
    local relation = type(faction.relations) == "table" and faction.relations.player or nil
    local fair = relation == "careful" or relation == "friendly"
    if relation == "neutral" and rules.federationHolders[tostring(faction.id)] == true then fair = true end
    if not fair then return "relation_player" end
    if rules.survivorOutposts() ~= true then return "settings_survivor_holds_off" end
    return "unexplained"
end

function Diag.presetWhys(rules, faction, preset, day, counts, cap, out)
    local kind = Diag.kindOf(preset)
    local before = #out
    if rules.encounters(faction.spawn, day)[kind] ~= true then out[#out + 1] = "no_" .. kind .. "_encounter" end
    if cap > 0 and (counts[faction.id] or 0) >= cap then out[#out + 1] = "faction_cap" end
    if not rules.holdsGround(faction, preset) then out[#out + 1] = Diag.groundWhy(rules, faction, preset) end
    if not rules.seatAllows(faction, preset.id) then out[#out + 1] = "seats" end
    if #out == before then out[#out + 1] = "unexplained" end
    return out
end

function Diag.group(groups, order, why, id, mine)
    local row = groups[why]
    if row == nil then
        row = { n = 0, mine = {}, other = {} }
        groups[why] = row
        order[#order + 1] = why
    end
    row.n = row.n + 1
    local list = row.other
    if mine then list = row.mine end
    if #list < Diag.idsPerReason then list[#list + 1] = tostring(id) end
end

function Diag.census(director, day)
    local presets = ProjectALife.OutpostPresets
    local counts = { total = 0, manual = 0, day = 0, compound = 0, rotation = 0, considered = 0 }
    local considered = {}
    for _, preset in ipairs(presets ~= nil and presets.list or {}) do
        counts.total = counts.total + 1
        if preset.placeholder == true or preset.manualOnly == true then
            counts.manual = counts.manual + 1
        elseif day < (tonumber(preset.minDay) or 0) or (preset.lastDay ~= nil and day >= preset.lastDay) then
            counts.day = counts.day + 1
        elseif not director.compoundAllowed(preset) then
            counts.compound = counts.compound + 1
        elseif not presets.rotationOk(preset) then
            counts.rotation = counts.rotation + 1
        else
            considered[#considered + 1] = preset
        end
    end
    counts.considered = #considered
    return considered, counts
end

function Diag.holderless(director, considered)
    local rules, catalog = ProjectALife.FactionSpawnRules, ProjectALife.Catalog
    if not director.rotationOn() then return nil, "not_checked(rotation_off)" end
    if rules == nil or type(rules.pickList) ~= "function" or catalog == nil or catalog.current == nil then
        return nil, "not_checked(no_catalog)"
    end
    local missing = {}
    for _, preset in ipairs(considered) do
        local rows = rules.pickList(catalog.current, Diag.kindOf(preset), false, nil, nil, nil, director.holdsFilter(preset))
        if #rows == 0 then missing[#missing + 1] = preset end
    end
    return missing, "checked"
end

function Diag.explain(director, missing, day, hour, src)
    local rules, catalog = ProjectALife.FactionSpawnRules, ProjectALife.Catalog
    local current = catalog.current
    local populated = rules.populatedFactions(current)
    local cap = 0
    if director.rotationOn() then cap = tonumber(director.settings.perFaction) or 0 end
    local counts = {}
    if cap > 0 then counts = director.factionCounts() end
    local groups, order, factions = {}, {}, 0
    for _, faction in ipairs(current.factionOrder or {}) do
        if type(faction) == "table" and faction.id ~= nil then
            factions = factions + 1
            local mine = src.ids[faction.id] == true
            local base = Diag.baseWhy(rules, faction, day, hour, populated)
            if base ~= nil then
                Diag.group(groups, order, base, faction.id, mine)
            else
                local seen, whys = {}, {}
                for _, preset in ipairs(missing) do Diag.presetWhys(rules, faction, preset, day, counts, cap, whys) end
                for _, why in ipairs(whys) do
                    if seen[why] ~= true then
                        seen[why] = true
                        Diag.group(groups, order, why, faction.id, mine)
                    end
                end
            end
        end
    end
    return groups, order, factions
end

function Diag.reasonText(groups, order)
    table.sort(order, function(a, b)
        if groups[a].n ~= groups[b].n then return groups[a].n > groups[b].n end
        return a < b
    end)
    local parts = {}
    for _, why in ipairs(order) do
        local row = groups[why]
        local ids = {}
        for _, id in ipairs(row.mine) do ids[#ids + 1] = id .. "*" end
        for _, id in ipairs(row.other) do
            if #ids < Diag.idsPerReason then ids[#ids + 1] = id end
        end
        local text = why .. "(" .. tostring(row.n) .. "):" .. table.concat(ids, ",")
        if row.n > #ids then text = text .. ",+" .. tostring(row.n - #ids) end
        parts[#parts + 1] = text
    end
    if #parts == 0 then return "none" end
    return table.concat(parts, "; ")
end

function Diag.line(why)
    local director = ProjectALife.OutpostDirector
    local rules, catalog = ProjectALife.FactionSpawnRules, ProjectALife.Catalog
    local day, hour = rules.clock()
    local src = Diag.source(catalog)
    local considered, counts = Diag.census(director, day)
    local missing, holders = Diag.holderless(director, considered)
    local reasons, factions = "n/a", 0
    local tally = {}
    if missing ~= nil and #missing > 0 then
        local groups, order
        groups, order, factions = Diag.explain(director, missing, day, hour, src)
        for _, key in ipairs(order) do tally[key] = groups[key].n end
        reasons = Diag.reasonText(groups, order)
    elseif missing ~= nil and counts.considered == 0 then
        reasons = "none(no_preset_considered)"
    elseif missing ~= nil then
        reasons = "none(holders_found)"
    end
    if type(director.metrics) == "table" then director.metrics.holderWhy = tally end
    local onOff = function(value) if value then return "on" end return "off" end
    local line = Diag.marker .. " no_holder why=" .. tostring(why)
        .. " day=" .. tostring(math.floor((tonumber(day) or 0) * 10) / 10) .. " hour=" .. tostring(math.floor(tonumber(hour) or 0))
        .. " source=" .. Diag.sourceText(src)
        .. " presets=total:" .. tostring(counts.total) .. " manual:" .. tostring(counts.manual) .. " day_gate:" .. tostring(counts.day)
        .. " compound_cap:" .. tostring(counts.compound) .. " rotation:" .. tostring(counts.rotation)
        .. " considered:" .. tostring(counts.considered) .. " no_holder:" .. tostring(missing ~= nil and #missing or 0)
        .. " holders=" .. holders .. " factions=" .. tostring(factions)
        .. " survivor_holds=" .. onOff(rules.survivorOutposts() == true) .. " hostile=" .. onOff(rules.hostileAllowed() == true)
        .. " held=" .. tostring(Diag.heldSince or 0)
        .. " reasons=" .. reasons
    if #line > Diag.lineMax then line = string.sub(line, 1, Diag.lineMax - 4) .. " ..." end
    return line
end

function Diag.onRefused(why)
    if Diag.triggers[tostring(why)] ~= true or not Diag.on(Diag.lineRow) then return false end
    if ProjectALife.OutpostDirector == nil or ProjectALife.FactionSpawnRules == nil then return false end
    local now = Diag.nowMs()
    if Diag.lastAtMs ~= nil and now >= Diag.lastAtMs and now - Diag.lastAtMs < Diag.everyMs then
        Diag.metrics.held = Diag.metrics.held + 1
        Diag.heldSince = (Diag.heldSince or 0) + 1
        return false
    end
    Diag.lastAtMs = now
    local line = Diag.line(tostring(why))
    Diag.heldSince = 0
    Diag.lastLine = line
    Diag.metrics.lines = Diag.metrics.lines + 1
    local director = ProjectALife.OutpostDirector
    if type(director.metrics) == "table" then director.metrics.holderLines = Diag.metrics.lines end
    Diag.say(line)
    return true
end

function Diag.boot()
    if Diag.bootDone == true then return false end
    local catalog = ProjectALife.Catalog
    if type(catalog) ~= "table" or type(catalog.current) ~= "table" then return false end
    Diag.bootDone = true
    local rules = ProjectALife.FactionSpawnRules
    if not Diag.on(Diag.bootRow) or rules == nil or type(rules.blocOf) ~= "function" then return false end
    local src = Diag.source(catalog)
    local ids, total, mine, enabled = {}, 0, 0, 0
    for _, faction in ipairs(catalog.current.factionOrder or {}) do
        if type(faction) == "table" and faction.id ~= nil and type(faction.spawn) == "table" and faction.spawn.enabled ~= false then
            enabled = enabled + 1
            if rules.blocOf(faction) == nil then
                total = total + 1
                local own = src.ids[faction.id] == true
                if own then mine = mine + 1 end
                if #ids < Diag.bootIds then
                    local id = tostring(faction.id)
                    if own then id = id .. "*" end
                    ids[#ids + 1] = id
                end
            end
        end
    end
    local director = ProjectALife.OutpostDirector
    if director ~= nil and type(director.metrics) == "table" then director.metrics.holderNoBloc = total end
    if total == 0 then return false end
    local list = table.concat(ids, ",")
    if total > #ids then list = list .. ",+" .. tostring(total - #ids) end
    local line = Diag.marker .. " bloc_missing count=" .. tostring(total) .. " enabled=" .. tostring(enabled)
        .. " creator=" .. tostring(mine) .. " source=" .. Diag.sourceText(src) .. " ids=" .. list
        .. " note=a faction with no bloc can not hold a template outpost and a hostile one can not hold any outpost"
    Diag.bootLine = line
    Diag.metrics.bootLines = Diag.metrics.bootLines + 1
    Diag.say(line)
    return true
end

return Diag
