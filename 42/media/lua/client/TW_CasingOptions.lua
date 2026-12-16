-- Client option controlling spent-casing physics, sound budget, and ground pile detail.
-- Restored early via TW/SavedModOptions; Auto selects Lite when EFZLiteTextures is active.
require 'PZAPI/ModOptions'
require('TW_Tactical')
local okSaved,SavedOptions=pcall(require,'TW/SavedModOptions')
if not okSaved then SavedOptions=nil end
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local optPhys=options:addTickBox('CasingPhysics',getText('UI_TW_CasingPhysics'),true,getText('UI_TW_CasingPhysics_tooltip'))
local opt=options:addComboBox('CasingDetail',getText('UI_TW_CasingDetail'),getText('UI_TW_CasingDetail_tooltip'))
opt:addItem(getText('UI_TW_CasingDetailAuto'),true)
opt:addItem(getText('UI_TW_CasingDetailFull'))
opt:addItem(getText('UI_TW_CasingDetailLite'))

local M={loaded=false,applied=0,sent=nil,sentPhysics=nil,errors=0,lastError=''}
TWCasingOptions=M
local SAVED_PAGES={EscapeFromZomboidFirearms=true,EscapeFromZomboidFirearmsEffects=true}
local loadedOnce=false
local liteModDetected=nil
local listeners={}

local function option()
    return (opt and opt.getValue) and opt or (options and options.getOption and options:getOption('CasingDetail'))
end

local function physOption()
    return (optPhys and optPhys.getValue) and optPhys or (options and options.getOption and options:getOption('CasingPhysics'))
end

local function normalizeModId(raw)
    local id=tostring(raw or '')
    while string.sub(id,1,1)=='\\' do id=string.sub(id,2) end
    return id
end

function M.resetModCache()
    liteModDetected=nil
end

function M.hasLiteTextures()
    if liteModDetected~=nil then return liteModDetected end
    local found=false
    local getMods=rawget(_G,'getActivatedMods')
    if type(getMods)=='function' then
        local ok,mods=pcall(getMods)
        if ok and mods and mods.size and mods.get then
            for i=0,mods:size()-1 do
                if normalizeModId(mods:get(i))=='EFZLiteTextures' then
                    found=true
                    break
                end
            end
        end
    end
    liteModDetected=found
    return found
end

function M.loadSaved()
    if M.loaded then return end
    M.loaded=true
    local saved,savedPhys
    if SavedOptions then
        if loadedOnce then SavedOptions.invalidate() end
        saved=SavedOptions.number('CasingDetail',SAVED_PAGES,'combobox')
        savedPhys=SavedOptions.bool('CasingPhysics',SAVED_PAGES)
    elseif getFileReader then
        local file=getFileReader('ModOptions.ini',false)
        if file then
            while true do
                local line=file:readLine()
                if line==nil then break end
                local kind,pageId,id,value=string.match(line,'^([^|]*)|([^|]*)|([^|]*)|([^|\r\n]*)')
                if SAVED_PAGES[pageId] then
                    if kind=='combobox' and id=='CasingDetail' then
                        local num=tonumber(value)
                        if num then saved=num end
                    elseif id=='CasingPhysics' then
                        if value=='true' then savedPhys=true elseif value=='false' then savedPhys=false end
                    end
                end
            end
            file:close()
        end
    end
    loadedOnce=true
    if saved~=nil then
        local idx=math.floor(saved)
        if idx>=1 and idx<=3 then
            local o=option()
            if o and o.setValue then o:setValue(idx) end
        end
    end
    if savedPhys~=nil then
        local op=physOption()
        if op and op.setValue then op:setValue(savedPhys) end
    end
end

function M.mode()
    M.loadSaved()
    local o=option()
    local v=o and o.getValue and tonumber(o:getValue()) or 1
    if v==2 or v==3 then return v end
    return 1
end

function M.isLite()
    local m=M.mode()
    if m==2 then return false end
    if m==3 then return true end
    return M.hasLiteTextures()
end

function M.physicsEnabled()
    M.loadSaved()
    local o=physOption()
    return o==nil or o:getValue()==true
end

function M.onChanged(fn)
    if type(fn)~='function' then return end
    for i=1,#listeners do
        if listeners[i]==fn then return end
    end
    listeners[#listeners+1]=fn
end

local function pushNative(globalName,lite,phys)
    local target=rawget(_G,globalName)
    if type(target)~='table' then return false end
    local fn=type(target.configure)=='function' and target.configure or (type(target.setLite)=='function' and target.setLite)
    if not fn then return false end
    local ok,err
    if globalName=='TWCasingMotion' and type(target.configure)=='function' then
        ok,err=pcall(fn,lite,phys)
    else
        ok,err=pcall(fn,lite)
    end
    if ok then return true end
    M.errors=M.errors+1
    M.lastError=tostring(err)
    return false
end

function M.apply(force)
    local lite=M.isLite()
    local phys=M.physicsEnabled()
    local changed=(M.sent~=lite) or (M.sentPhysics~=phys)
    if not force and not changed then return false end
    local pushed=pushNative('TWCasingMotion',lite,phys)
    if pushNative('TWCasingRender',lite,phys) then pushed=true end
    M.sent=lite
    M.sentPhysics=phys
    M.applied=M.applied+1
    if changed or force then
        for i=1,#listeners do
            local ok,err=pcall(listeners[i],lite,phys)
            if not ok then
                M.errors=M.errors+1
                M.lastError=tostring(err)
            end
        end
    end
    return pushed or changed
end

local function hookOne(o)
    if not o or o.twCasingHooked then return end
    o.twCasingHooked=true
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

local function hookOption()
    hookOne(option())
    hookOne(physOption())
end
hookOption()

local function onBoot()
    M.resetModCache()
    M.loadSaved()
    hookOption()
    M.apply()
end

Events.OnGameBoot.Add(onBoot)
Events.OnGameStart.Add(function()
    M.resetModCache()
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
