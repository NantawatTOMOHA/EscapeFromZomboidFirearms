require 'PZAPI/ModOptions'
require('TW_Tactical')
local okSaved,SavedOptions=pcall(require,'TW/SavedModOptions')
if not okSaved then SavedOptions=nil end
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local option=options:addTickBox('NearbyAssemblyParts',getText('UI_TW_NearbyAssemblyParts'),true,getText('UI_TW_NearbyAssemblyParts_tooltip'))
local M={loaded=false}
TWAssemblyInventoryOptions=M
local SAVED_PAGES={EscapeFromZomboidFirearms=true,EscapeFromZomboidFirearmsHandling=true}
local loadedOnce=false

-- Vanilla normally loads ModOptions.ini when the Mods tab opens. Respect a saved opt-out on
-- cold boot too, before the player opens a weapon screen or the settings page.
function M.loadSaved()
    if M.loaded then return end
    M.loaded=true
    local saved
    if SavedOptions then
        if loadedOnce then SavedOptions.invalidate() end
        saved=SavedOptions.bool('NearbyAssemblyParts',SAVED_PAGES)
    elseif getFileReader then
        pcall(function()
            local file=getFileReader('ModOptions.ini',false)
            if not file then return end
            while true do
                local line=file:readLine()
                if line==nil then break end
                local pageId,id,value=string.match(line,'^[^|]+|([^|]+)|([^|]+)|([^|\r\n]*)')
                if id=='NearbyAssemblyParts' and SAVED_PAGES[pageId] then
                    if value=='true' then saved=true elseif value=='false' then saved=false end
                end
            end
            file:close()
        end)
    end
    loadedOnce=true
    if saved~=nil then option:setValue(saved) end
end
function M.enabled()
    M.loadSaved()
    return option:getValue()~=false
end
Events.OnGameBoot.Add(M.loadSaved)
return M
