-- Shared weapon-mounting and bipod option readers.
-- Server sandbox options (EscapeFromZomboidFirearmsBallistics):
--   WeaponMounting (boolean, default true)
--   WeaponBipods   (boolean, default true)
-- Client ModOptions (EscapeFromZomboidFirearmsHandling):
--   WeaponMounting (boolean, default true)
--   WeaponBipods   (boolean, default true)
--   AutoMount      (boolean, default false)
--
-- Precedence:
--   * On a server (isServer() == true), only SandboxVars apply (auto() is false).
--   * When SandboxVars.EscapeFromZomboidFirearms.<id> is false, the server/world sandbox
--     disables the mechanic regardless of the client option.
--   * Otherwise, the client option decides (defaults: true, true, false).

local M = rawget(_G, 'TWMountOptions') or {}
TWMountOptions = M

M.NAMESPACE = 'EscapeFromZomboidFirearms'
M.PAGES = {
    EscapeFromZomboidFirearms = true,
    EscapeFromZomboidFirearmsHandling = true,
}
M.DEFAULTS = {
    WeaponMounting = true,
    WeaponBipods = true,
    AutoMount = false,
}

local savedLoaded = false
local savedValues = {}

local function serverOnly()
    return type(isServer) == 'function' and isServer() == true
end

local function modOption(id)
    local api = rawget(_G, 'PZAPI')
    local modOptions = type(api) == 'table' and api.ModOptions or nil
    local dict = type(modOptions) == 'table' and modOptions.Dict or nil
    if type(dict) ~= 'table' then return nil end
    for _, pageId in ipairs({'EscapeFromZomboidFirearmsHandling', 'EscapeFromZomboidFirearms'}) do
        local page = dict[pageId]
        if type(page) == 'table' then
            local opt = nil
            if type(page.getOption) == 'function' then
                opt = page:getOption(id)
            end
            if opt == nil and type(page.dict) == 'table' then
                opt = page.dict[id]
            end
            if opt ~= nil then return opt end
        end
    end
    return nil
end

-- Vanilla loads ModOptions.ini only when the Mods tab opens; restore saved client booleans
-- once on cold boot so saved preferences apply immediately in a session.
function M.loadSaved()
    if savedLoaded or serverOnly() then return end
    savedLoaded = true
    savedValues = {}
    if type(getFileReader) ~= 'function' then return end
    pcall(function()
        local file = getFileReader('ModOptions.ini', false)
        if not file then return end
        while true do
            local line = file:readLine()
            if line == nil then break end
            local _, page, id, value = string.match(line, '^([^|]*)|([^|]*)|([^|]*)|([^|\r\n]*)')
            if page and M.PAGES[page] and M.DEFAULTS[id] ~= nil and (value == 'true' or value == 'false') then
                savedValues[id] = (value == 'true')
            end
        end
        file:close()
    end)
    for id, val in pairs(savedValues) do
        local opt = modOption(id)
        if opt and type(opt.setValue) == 'function' then
            pcall(opt.setValue, opt, val)
        elseif opt then
            opt.value = val
        end
    end
end

function M.syncOption(opt, id)
    if not opt or M.DEFAULTS[id] == nil or serverOnly() then return opt end
    M.loadSaved()
    if savedValues[id] ~= nil then
        if type(opt.setValue) == 'function' then
            pcall(opt.setValue, opt, savedValues[id])
        else
            opt.value = savedValues[id]
        end
    end
    return opt
end

function M.resetSaved()
    savedLoaded = false
    savedValues = {}
end

function M.sandbox(id)
    local default = M.DEFAULTS[id]
    local root = rawget(_G, 'SandboxVars')
    local vars = type(root) == 'table' and root[M.NAMESPACE] or nil
    if type(vars) == 'table' then
        local v = vars[id]
        if type(v) == 'boolean' then return v end
    end
    return default
end

function M.client(id)
    local default = M.DEFAULTS[id]
    if serverOnly() then return default end
    M.loadSaved()
    local opt = modOption(id)
    if opt and type(opt.getValue) == 'function' then
        local ok, v = pcall(opt.getValue, opt)
        if ok and type(v) == 'boolean' then return v end
    elseif opt and type(opt.value) == 'boolean' then
        return opt.value
    end
    if savedValues[id] ~= nil then return savedValues[id] end
    return default
end

function M.enabled()
    if M.sandbox('WeaponMounting') == false then return false end
    if serverOnly() then return true end
    return M.client('WeaponMounting') ~= false
end

function M.bipods()
    if M.sandbox('WeaponBipods') == false then return false end
    if serverOnly() then return true end
    return M.client('WeaponBipods') ~= false
end

function M.auto()
    if serverOnly() then return false end
    return M.client('AutoMount') == true
end

if type(Events) == 'table' and Events.OnGameBoot and Events.OnGameBoot.Add then
    Events.OnGameBoot.Add(M.loadSaved)
end

return M
