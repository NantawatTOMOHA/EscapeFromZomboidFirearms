require "ProjectALife/Core/ALifeRuntime"
require "ProjectALife/Core/ALifeLifecycle"
require "ProjectALife/Core/ALifeSettings"
require "ProjectALife/Records/ALifeStartApply"
require "ProjectALife/Shells/ALifeAIFence"
require "ProjectALife/Interface/ALifeStatusService"
require "ProjectALife/Admin/ALifeDebugService"
require "ProjectALife/Decisions/ALifeReputation"
require "ProjectALife/Decisions/ALifeCharacterReset"
require "ProjectALife/Core/ALifeExecutor"
require "ProjectALife/Core/ALifeRuntimeRetry"
require "ProjectALife/Core/ALifeSleepPace"

ProjectALife = ProjectALife or {}

if not ProjectALife.ServerBootstrapRegistered and type(Events) == "table" then
    ProjectALife.ServerBootstrapRegistered = true
    local Runtime = ProjectALife.Runtime

    local function add(name, callback)
        local event = Events[name]
        if event ~= nil and type(event.Add) == "function" then event.Add(callback) end
    end

    local runtimeStart

    local function start()
        pcall(ProjectALife.Settings.applySavedPresetUpgrade)
        local startApply = ProjectALife.StartApply
        if startApply ~= nil then pcall(startApply.onStart) end
        local retry = ProjectALife.RuntimeRetry
        if retry ~= nil and retry.on() then
            local ok, thrown = pcall(runtimeStart)
            if not ok and not Runtime.started then Runtime.lastError = tostring(thrown) end
            retry.begin(runtimeStart)
        else
            runtimeStart()
        end
    end

    runtimeStart = function()
        Runtime.safeStart(ProjectALife.Settings.runtimeOptions())

        local graph, offline = ProjectALife.RoadGraph, ProjectALife.OfflineDirector
        if Runtime.started and offline ~= nil and offline.enabled == true and graph ~= nil
                and graph.roadIndex == nil and type(graph.buildRoadIndex) == "function" then
            pcall(graph.buildRoadIndex)
        end
    end
    add("OnGameStart", start)
    add("OnServerStarted", start)
    add("OnTick", function()
        local retry = ProjectALife.RuntimeRetry
        if retry ~= nil and retry.state.nextAtMs ~= nil then pcall(retry.tick) end
        local ok, reason = pcall(Runtime.tick)
        if not ok then
            Runtime.lastError = "bootstrap_tick:" .. tostring(reason)
            ProjectALife.Telemetry.emit("runtime_fault", {
                subsystem = "bootstrap", error = reason,
            })
        end
    end)

    local function edgeSweep()
        if type(isServer) ~= "function" or not isServer() or not Runtime.started or not Runtime.enabled then return end
        local ok, reason = pcall(Runtime.timeHook, "hook_edge", ProjectALife.Population.edgeSweep)
        if not ok then
            Runtime.lastError = "edge_sweep:" .. tostring(reason)
            ProjectALife.Telemetry.emit("runtime_fault", { subsystem = "edge_sweep", error = reason })
        end
    end
    add("OnTickEvenPaused", edgeSweep)

    add("EveryOneMinute", function()
        local pace = ProjectALife.SleepPace
        if pace ~= nil and not pace.minuteDue(type(getTimestampMs) == "function" and getTimestampMs() or nil) then return end
        Runtime.timeHook("hook_flush", Runtime.flush)

        local settings = ProjectALife.Settings
        if settings ~= nil and type(settings.refreshLive) == "function" then pcall(settings.refreshLive) end
        pcall(ProjectALife.CharacterReset.checkAll)
    end)
    add("OnSave", function()
        pcall(function() ProjectALife.OrphanGuard.recordSaved() end)
        Runtime.timeHook("hook_flush", Runtime.save)
    end)
    add("OnZombieDead", function(shell)
        Runtime.timeHook("hook_death", ProjectALife.Lifecycle.onShellDeath, shell)
    end)
    add("OnCreatePlayer", function(first, second)
        pcall(ProjectALife.CharacterReset.check, second or first)
        ProjectALife.Reputation.sync(second or first)
    end)
    add("OnPlayerDeath", function(player)
        pcall(ProjectALife.CharacterReset.onPlayerDied, player)
        if ProjectALife.Companions ~= nil then pcall(ProjectALife.Companions.onOwnerDeath, player) end
        ProjectALife.Reputation.onCharacterDied(player)
    end)
    add("OnCharacterDeath", function(character)
        ProjectALife.Reputation.onCharacterDied(character)
    end)
    ProjectALife.AIFence.register()
    ProjectALife.StatusService.register()
    ProjectALife.DebugService.register()
    ProjectALife.Executor.register()
end
