require 'PZAPI/ModOptions'
require('TW_Tactical')
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local option=options:addTickBox('NearbyAssemblyParts',getText('UI_TW_NearbyAssemblyParts'),true,getText('UI_TW_NearbyAssemblyParts_tooltip'))
local M={loaded=false}
TWAssemblyInventoryOptions=M

-- Vanilla normally loads ModOptions.ini when the Mods tab opens. Respect a saved opt-out on
-- cold boot too, before the player opens a weapon screen or the settings page.
function M.loadSaved()
    if M.loaded then return end
    M.loaded=true
    pcall(function()
        local file=getFileReader('ModOptions.ini',false)
        if not file then return end
        local saved
        while true do
            local line=file:readLine()
            if line==nil then break end
            local _,page,id,value=string.match(line,'^([^|]*)|([^|]*)|([^|]*)|([^|\r\n]*)')
            if (page=='EscapeFromZomboidFirearms' or page=='EscapeFromZomboidFirearmsHandling')
                and id=='NearbyAssemblyParts' and (value=='true' or value=='false') then saved=value=='true' end
        end
        file:close()
        if saved~=nil then option:setValue(saved) end
    end)
end
function M.enabled()
    M.loadSaved()
    return option:getValue()~=false
end
Events.OnGameBoot.Add(M.loadSaved)
return M
