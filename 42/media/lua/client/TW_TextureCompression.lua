-- Client option for compressing opaque weapon and part textures in video memory even when
-- global game texture compression is disabled. Restored early via TW/SavedModOptions and
-- pushed on change to TWZB.setOpaqueTextureCompression(bool); safe no-op without Java.
require 'PZAPI/ModOptions'
require('TW_Tactical')
local okSaved,SavedOptions=pcall(require,'TW/SavedModOptions')
if not okSaved then SavedOptions=nil end
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local opt=options:addTickBox('OpaqueTextureCompression',getText('UI_TW_OpaqueTextureCompression'),true,getText('UI_TW_OpaqueTextureCompression_tooltip'))

local M={loaded=false,applied=0,sent=nil,errors=0,lastError=''}
TWTextureCompression=M
local SAVED_PAGES={EscapeFromZomboidFirearms=true,EscapeFromZomboidFirearmsEffects=true,EscapeFromZomboidFirearmsCompat=true}
local loadedOnce=false

local function option()
    return (opt and opt.getValue) and opt or (options and options.getOption and options:getOption('OpaqueTextureCompression'))
end

function M.loadSaved()
    if M.loaded then return end
    M.loaded=true
    local saved
    if SavedOptions then
        if loadedOnce then SavedOptions.invalidate() end
        saved=SavedOptions.bool('OpaqueTextureCompression',SAVED_PAGES)
    elseif getFileReader then
        pcall(function()
            local file=getFileReader('ModOptions.ini',false)
            if not file then return end
            while true do
                local line=file:readLine()
                if line==nil then break end
                local pageId,id,value=string.match(line,'^[^|]*|([^|]*)|([^|]*)|([^|\r\n]*)')
                if id=='OpaqueTextureCompression' and SAVED_PAGES[pageId] then
                    if value=='true' then saved=true elseif value=='false' then saved=false end
                end
            end
            file:close()
        end)
    end
    loadedOnce=true
    local o=option()
    if saved~=nil and o and o.setValue then o:setValue(saved) end
end

function M.enabled()
    M.loadSaved()
    local o=option()
    return o~=nil and o:getValue()==true
end

function M.apply(force)
    local on=M.enabled()
    local zb=rawget(_G,'TWZB')
    if type(zb)~='table' or type(zb.setOpaqueTextureCompression)~='function' then return false end
    if not force and M.sent==on then return false end
    local ok,err=pcall(zb.setOpaqueTextureCompression,on)
    if ok then
        M.sent=on
        M.applied=M.applied+1
        return true
    end
    M.errors=M.errors+1
    M.lastError=tostring(err)
    return false
end

local function hookOption()
    local o=option()
    if not o or o.twTexCompHooked then return end
    o.twTexCompHooked=true
    if o.setValue then
        local origSet=o.setValue
        o.setValue=function(self,value,...)
            local res=origSet(self,value,...)
            M.apply()
            return res
        end
    end
    local origChange=o.onChange
    o.onChange=function(self,value,...)
        if origChange then origChange(self,value,...) end
        M.apply()
    end
    local origApply=o.onChangeApply
    o.onChangeApply=function(self,value,...)
        if origApply then origApply(self,value,...) end
        M.apply()
    end
end
hookOption()

local function onBoot()
    M.loadSaved()
    hookOption()
    M.apply()
end

Events.OnGameBoot.Add(onBoot)
Events.OnGameStart.Add(function()
    hookOption()
    M.apply(true)
end)
if Events.OnMainMenuEnter then
    Events.OnMainMenuEnter.Add(function()
        hookOption()
        M.apply()
    end)
end

return M
