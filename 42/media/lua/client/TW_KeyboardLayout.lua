if TWKeyboardLayout then return TWKeyboardLayout end
require('ISUI/ISModalDialog')
local K=require('TW_KeyCombo')
local L={}
TWKeyboardLayout=L
local observed

local NEW={
    FireModeSwitch={Keyboard.KEY_B,false,false,true},
    FireModeCheck={0},
    MagazineCheck={Keyboard.KEY_T,false,false,true},
    CheckChamber={Keyboard.KEY_T,true},
    ToggleDevice={Keyboard.KEY_T,false,true},
    CycleDeviceMode={0},
    CycleOpticMode={0},
    SightMenu={Keyboard.KEY_V,false,false,true},
    CycleSight={10001,false,true,false}, -- Ctrl + right mouse button
    ReadyToggle={Keyboard.KEY_C,false,false,true},
    StanceEnter={0},
    StanceLeave={0},
    StanceToggle={0},
    MountWeapon={Keyboard.KEY_X,false,false,true},
    WeaponInspect={Keyboard.KEY_R,false,false,true},
    HoldBreath={Keyboard.KEY_LSHIFT},
    SightZoomModifier={0},
    SightZeroIncrease={0},
    SightZeroDecrease={0},
    SightZoomWheel={K.WHEEL_CODE,false,false,true},
    SightZeroWheel={K.WHEEL_CODE,true},
    ReticleBrightness={K.WHEEL_CODE,true,false,true},
}

local function api()
    local bridge=rawget(_G,'TWZB')
    if bridge and bridge.keyLayoutOffer and bridge.claimKeyLayoutOffer and bridge.keyLayoutRead and bridge.keyLayoutWrite then
        return bridge
    end
end

local function mouseOption()
    local page=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearmsCarry')
    return page and page.dict and page.dict.StanceMouse
end

function L.detectLegacy()
    local combos,readOK=K.readCombos()
    if readOK==false then return nil end
    local hasCombo=false
    for id in pairs(combos) do
        local option=K.option(id)
        if NEW[id] or option and option.type=='keybind' then hasCombo=true; break end
    end
    local found=false
    local optionKeys={}
    local ok=pcall(function()
        local file=getFileReader('ModOptions.ini',false)
        if not file then return end
        while true do
            local line=file:readLine()
            if line==nil then break end
            local kind,page,id,value=line:match('^([^|]+)|([^|]+)|([^|]+)|([^|]*)')
            if L.ownsPage(page) then
                found=true
                if kind=='keybind' then optionKeys[id]=tonumber(value) end
            end
        end
        file:close()
    end)
    if ok then return found or hasCombo,combos,optionKeys end
end

local profilePages={EscapeFromZomboidFirearmsHandling=true,EscapeFromZomboidFirearmsAudio=true,
    EscapeFromZomboidFirearmsCompat=true,EscapeFromZomboidFirearmsGamepad=true}
for _,page in ipairs(K.PAGES) do profilePages[page]=true end
function L.ownsPage(page) return profilePages[page]==true end

local function loadComboOnly(combos,keys)
    for _,row in ipairs(K.keybinds()) do
        local combo=combos[row.id]
        if combo and keys[row.id]==nil then
            K.set(row.id,combo.key,combo.shift,combo.ctrl,combo.alt)
        end
    end
end

local function snapshot(mode)
    local state={mode=mode or 'legacy',bindings={}}
    for _,row in ipairs(K.keybinds()) do
        local option=row.option
        state.bindings[row.id]={tonumber(option.key) or 0,option.shift==true,option.ctrl==true,option.alt==true}
    end
    local mouse=mouseOption()
    state.mouse=mouse and tonumber(mouse:getValue()) or 2
    return state
end

local function parse(text)
    if text==nil then return nil end
    if text=='' then return {text=text} end
    local state={text=text}
    local current,version,complete
    for line in text:gmatch('[^\r\n]+') do
        if complete then return nil
        elseif line=='END' and version==2 then complete=true
        elseif line=='[active]' or line=='[backup]' then
            local section=line:sub(2,-2)
            if state[section] then return nil end
            current={bindings={}}
            state[section]=current
        elseif current then
            local mode=line:match('^mode=(%a+)$')
            local mouse=line:match('^mouse=([123])$')
            local id,key,shift,ctrl,alt=line:match('^([%w_]+)=(%-?%d+),([01]),([01]),([01])$')
            if mode and not current.mode then current.mode=mode
            elseif mouse and not current.mouse then current.mouse=tonumber(mouse)
            elseif id and not current.bindings[id] then current.bindings[id]={tonumber(key),shift=='1',ctrl=='1',alt=='1'}
            else return nil end
        elseif not version and (line=='VERSION=1' or line=='VERSION=2') then version=tonumber(line:sub(-1))
        else return nil end
    end
    local function valid(row)
        if not row or not row.mouse or (row.mode~='new' and row.mode~='legacy') then return false end
        for _ in pairs(row.bindings) do return true end
        return false
    end
    if not version or version==2 and not complete or not valid(state.active) or state.backup and not valid(state.backup) then return nil end
    return state
end

local function encode(active,backup)
    local lines={'VERSION=2'}
    local function section(name,state)
        lines[#lines+1]='['..name..']'
        lines[#lines+1]='mode='..state.mode
        lines[#lines+1]='mouse='..state.mouse
        local ids={}
        for id in pairs(state.bindings) do ids[#ids+1]=id end
        table.sort(ids)
        for _,id in ipairs(ids) do
            local row=state.bindings[id]
            lines[#lines+1]=string.format('%s=%d,%d,%d,%d',id,row[1],row[2] and 1 or 0,row[3] and 1 or 0,row[4] and 1 or 0)
        end
    end
    section('active',active)
    if backup then section('backup',backup) end
    lines[#lines+1]='END'
    return table.concat(lines,'\n')..'\n'
end

local function bind(state)
    for id,row in pairs(state.bindings) do K.set(id,row[1],row[2],row[3],row[4]) end
    local mouse=mouseOption()
    if mouse then
        mouse:setValue(state.mouse)
        if mouse.element and mouse.element.setSelected then mouse.element:setSelected(state.mouse) end
    end
    L.mode=state.mode
end

local function state()
    local bridge=api()
    return bridge and parse(bridge.keyLayoutRead())
end

function L.loadBindings()
    local saved=state()
    if saved then
        observed=saved
        if saved.active then bind(saved.active)
        else
            local legacy,combos,keys=L.detectLegacy()
            if legacy then loadComboOnly(combos,keys) end
        end
    end
    return saved
end

function L.isNew()
    return L.mode=='new'
end

local function commit(saved,active,backup)
    local bridge=api()
    local contents=encode(active,backup)
    if not bridge then return false end
    if saved.text==contents then
        if bridge.keyLayoutRead()~=saved.text then return false end
    elseif not bridge.keyLayoutWrite(saved.text,contents) then
        return false
    end
    observed={text=contents,active=active,backup=backup}
    return true
end

local function notice(key)
    local modal=ISModalDialog:new(0,0,460,150,getText(key),false,L,nil)
    modal:initialise()
    modal:addToUIManager()
end

local function useNew(clean)
    local saved=observed or state()
    if not saved then return false end
    if not clean then
        K.capture()
        local mouse=mouseOption()
        local selected=mouse and mouse.element and mouse.element.selected
        if type(selected)=='number' and selected>=1 and selected<=3 then mouse:setValue(selected) end
    end
    local previous=snapshot(L.mode or saved.active and saved.active.mode)
    local active=snapshot('new')
    if clean then active.mouse=2 end
    for id,row in pairs(NEW) do active.bindings[id]=row end
    local backup=saved.backup or (not clean and previous or nil)
    if not commit(saved,active,backup) then return false end
    bind(active)
    return true
end

function L.apply()
    if not useNew(false) then L.loadBindings(); notice('UI_TW_KeyLayoutSaveFailed'); return false end
    local bridge=api()
    if bridge.keyLayoutOffer()=='' then bridge.claimKeyLayoutOffer(false) end
    return true
end

function L.restore()
    local saved=observed or state()
    if not saved or not saved.backup then notice('UI_TW_KeyLayoutNoBackup'); return false end
    if not commit(saved,saved.backup,saved.backup) then L.loadBindings(); notice('UI_TW_KeyLayoutSaveFailed'); return false end
    bind(saved.backup)
    return true
end

-- The PZ options save hook calls this after capturing the visible key rows.
function L.storeEdits()
    local bridge=api()
    if not bridge then return true end
    local saved=observed or state()
    if not saved then return false end
    if not observed and saved.active then
        bind(saved.active)
        observed=saved
        return true
    end
    if not saved.active then
        local mark=bridge.keyLayoutOffer()
        if mark=='' then
            local legacy=L.detectLegacy()
            if legacy then return observed~=nil end
            if legacy==nil then return false end
            if not bridge.claimKeyLayoutOffer(false) then mark=bridge.keyLayoutOffer() else mark='new' end
        end
        if mark=='new' then
            -- An options save may precede the first safe screen. Classify the untouched
            -- profile before the vanilla save and our combo writer can create EFZ rows.
            if not L.loadBindings() then return false end
            if observed.active or useNew(true) then return true end
        elseif mark=='legacy' then
            if not observed then return false end
            if commit(saved,snapshot('legacy'),nil) then return true end
        end
    elseif commit(saved,snapshot(saved.active.mode),saved.backup) then
        return true
    end
    -- Keep the other mods' normal options save. Its EFZ rows must reflect the
    -- last durable layout when this client lost the revision race or write access.
    local latest=L.loadBindings()
    if not latest and saved.active then bind(saved.active) end
    notice('UI_TW_KeyLayoutSaveFailed')
    return false,(latest and latest.active or saved.active)~=nil
end

-- PZ rewrites every mod's rows in one file. When EFZ cannot classify or read
-- its profile, carry its existing raw lines through that save unchanged.
function L.saveOtherOptions(save,options,...)
    options.twKeyLayoutKeptRaw=true
    local pages,other={},{}
    for _,page in ipairs(options.Data) do
        if not L.ownsPage(page.modOptionsID) then pages[#pages+1]=page end
    end
    for _,line in ipairs(options.OtherOptions or {}) do
        if not L.ownsPage(line:match('^[^|]*|([^|]*)|')) then
            other[#other+1]=line:match('[\r\n]$') and line or line..'\r\n'
        end
    end
    local input=getFileReader('ModOptions.ini',false)
    if input then
        while true do
            local line=input:readLine()
            if not line then break end
            if L.ownsPage(line:match('^[^|]*|([^|]*)|')) then other[#other+1]=line..'\r\n' end
        end
        input:close()
    end
    local originalPages,originalOther=options.Data,options.OtherOptions
    options.Data,options.OtherOptions=pages,other
    local ok,result=pcall(save,options,...)
    options.Data,options.OtherOptions=originalPages,originalOther
    if not ok then error(result) end
    return result
end

local function prepareOffer()
    local modal=ISModalDialog:new(0,0,500,175,getText('UI_TW_KeyLayoutOffer'),true,L,function(_,button)
        if button.internal=='YES' then L.apply() end
    end)
    modal:initialise()
    local core=getCore()
    modal:setX(math.max(0,(core:getScreenWidth()-modal:getWidth())/2))
    modal:setY(math.max(0,(core:getScreenHeight()-modal:getHeight())/2))
    modal.yes:setTitle(getText('UI_TW_KeyLayoutAccept'))
    modal.no:setTitle(getText('UI_TW_KeyLayoutKeep'))
    modal.yes:setX(modal:getWidth()/2-170)
    modal.yes:setWidth(160)
    modal.no:setX(modal:getWidth()/2+10)
    modal.no:setWidth(160)
    modal:setWantKeyEvents(true)
    modal.isKeyConsumed=function(_,key) return key==Keyboard.KEY_ESCAPE end
    modal.onKeyRelease=function(self,key)
        if key==Keyboard.KEY_ESCAPE then self:onClick(self.no) end
    end
    return modal
end

local function offerScreenReady()
    local menu=MainScreen and MainScreen.instance
    return menu and (not menu.inGame or menu:getIsVisible())
        and not (UIManager and UIManager.isModalVisible and UIManager.isModalVisible())
end

function L.firstReady()
    if L.ready then return end
    if L.waitingForMenu and not offerScreenReady() then return end
    local bridge=api()
    if not bridge then return end
    local offer=bridge.keyLayoutOffer()
    if offer==nil then return end
    local legacy=L.detectLegacy()
    if legacy==nil or not K.install() then return end
    PZAPI.ModOptions:load()
    local saved=L.loadBindings()
    if not saved then return end
    if saved.active then
        if offer=='' and not bridge.claimKeyLayoutOffer(false) then return end
        L.ready=true
        return
    end
    if offer=='legacy' then L.ready=true; return end
    if offer=='new' or not legacy then
        if offer=='' and not bridge.claimKeyLayoutOffer(false) then return end
        if not L.isNew() and not useNew(true) then return end
        L.ready=true
        return
    end
    if not offerScreenReady() then L.waitingForMenu=true; return end
    local modal=prepareOffer()
    if not bridge.claimKeyLayoutOffer(true) then return end
    L.ready=true
    modal:addToUIManager()
end

function L.registerOptions()
    local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
    if not options or options.dict.ApplyKeyboardLayout then return end
    options:addButton('ApplyKeyboardLayout',getText('UI_TW_KeyLayoutAccept'),getText('UI_TW_KeyLayoutApplyTip'),L.apply)
    options:addButton('RestoreKeyboardLayout',getText('UI_TW_KeyLayoutRestore'),getText('UI_TW_KeyLayoutRestoreTip'),L.restore)
end
Events.OnGameBoot.Add(L.registerOptions)
Events.OnMainMenuEnter.Add(L.firstReady)
Events.OnGameStart.Add(L.firstReady)

local profilePoll=0
local function waitForProfileScreen()
    if L.ready then Events.OnPostUIDraw.Remove(waitForProfileScreen); return end
    profilePoll=(profilePoll+1)%30
    if profilePoll==0 then L.firstReady() end
end
if Events.OnPostUIDraw then Events.OnPostUIDraw.Add(waitForProfileScreen) end

return L
