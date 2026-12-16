if TWKeyboardLayout then return TWKeyboardLayout end
require('ISUI/ISModalDialog')
local K=require('TW_KeyCombo')
local SavedOptions=require('TW/SavedModOptions')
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
    local found,optionKeys,ok=SavedOptions.legacyKeys(L.ownsPage)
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
    K.mergeZoomBinding()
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
        elseif line=='END' and version and version>=2 then complete=true
        elseif version==3 and not current and not state.review then
            local review=line:match('^MODIFIER_REVIEW=(%a+)$')
            if review~='checked' and review~='offered' and review~='kept' and review~='accepted' then return nil end
            state.review=review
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
        elseif not version and (line=='VERSION=1' or line=='VERSION=2' or line=='VERSION=3') then version=tonumber(line:sub(-1))
        else return nil end
    end
    local function valid(row)
        if not row or not row.mouse or (row.mode~='new' and row.mode~='legacy') then return false end
        for _ in pairs(row.bindings) do return true end
        return false
    end
    if not version or version>=2 and not complete or not valid(state.active) or state.backup and not valid(state.backup) then return nil end
    return state
end

local function encode(active,backup,review)
    local lines=review and {'VERSION=3','MODIFIER_REVIEW='..review} or {'VERSION=2'}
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
    K.mergeZoomBinding()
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

function L.defaultBinding(id)
    if L.isNew() then return NEW[id] end
end

local function commit(saved,active,backup,review)
    local bridge=api()
    review=review or saved.review
    local contents=encode(active,backup,review)
    if not bridge then return false end
    if saved.text==contents then
        if bridge.keyLayoutRead()~=saved.text then return false end
    elseif not bridge.keyLayoutWrite(saved.text,contents) then
        return false
    end
    observed={text=contents,active=active,backup=backup,review=review}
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
    local review=saved.review or (ModOptionsScreen and ModOptionsScreen.twComboControls and 'checked')
    if not commit(saved,active,backup,review) then return false end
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
    SavedOptions.invalidate()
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

-- Restore only this mod's saved options from the shared ModOptions.ini cache without triggering
-- a global PZAPI.ModOptions:load() across every other installed mod.
local function loadOwnOptions(legacy,combos,keys)
    local apiMod=PZAPI and PZAPI.ModOptions
    local dict=apiMod and apiMod.Dict
    if dict then
        local data,ok=SavedOptions.read()
        if ok and data and data.entries then
            for i=1,#data.entries do
                local e=data.entries[i]
                if L.ownsPage(e.page) then
                    local page=dict[e.page]
                    local opt=page and page.dict and page.dict[e.id]
                    if opt then
                        local kind,val=e.kind,e.value
                        if kind=='textentry' and val~='' then
                            opt.value=val
                        elseif kind=='tickbox' and (val=='true' or val=='false') then
                            opt.value=val=='true'
                        elseif kind=='slider' then
                            local num=tonumber(val)
                            if num~=nil then opt.value=num end
                        elseif kind=='combobox' then
                            local num=tonumber(val)
                            if num~=nil then opt.selected=num end
                        elseif kind=='keybind' then
                            local num=tonumber(val)
                            if num~=nil then opt.key=num end
                        elseif kind=='multipletickbox' and opt.values then
                            local idx=0
                            for tok in tostring(val or ''):gmatch('%S+') do
                                idx=idx+1
                                if opt.values[idx] and (tok=='true' or tok=='false') then
                                    opt.values[idx].value=tok=='true'
                                end
                            end
                        elseif kind=='colorpicker' then
                            local r,g,b,a=tostring(val or ''):match('(%S+)%s+(%S+)%s+(%S+)%s+(%S+)')
                            r,g,b,a=tonumber(r),tonumber(g),tonumber(b),tonumber(a)
                            if r and g and b and a then opt.color={r=r,g=g,b=b,a=a} end
                        end
                    end
                end
            end
        end
    end
    K.prepare()
    K.applySaved()
    if legacy and combos and keys then loadComboOnly(combos,keys) end
end

local polling=false
local profilePoll=0
local pollTries=0
local MAX_POLL_TRIES=120
local reviewPending,reviewFinished
local waitForProfileScreen

local function stopPolling()
    if polling and Events.OnPostUIDraw and Events.OnPostUIDraw.Remove then
        Events.OnPostUIDraw.Remove(waitForProfileScreen)
    end
    polling=false
    profilePoll=0
    pollTries=0
end

local function startPolling()
    if polling or L.ready and not reviewPending or not (Events.OnPostUIDraw and Events.OnPostUIDraw.Add) then return end
    polling=true
    profilePoll=0
    pollTries=0
    Events.OnPostUIDraw.Add(waitForProfileScreen)
end

waitForProfileScreen=function()
    if not api() or not (L.waitingForMenu or reviewPending) then
        reviewPending=nil
        stopPolling()
        return
    end
    profilePoll=profilePoll+1
    if profilePoll<30 then return end
    profilePoll=0
    pollTries=pollTries+1
    if L.waitingForMenu and not L.ready then L.firstReady() end
    if reviewPending and L.ready and L.checkModifierReview() then
        reviewFinished=true
        reviewPending=nil
    end
    if not (L.waitingForMenu or reviewPending) then
        stopPolling()
    elseif pollTries>=MAX_POLL_TRIES then
        L.waitingForMenu=nil
        reviewPending=nil
        stopPolling()
    elseif not polling then
        startPolling()
    end
end

function L.firstReady()
    if L.ready then stopPolling(); return end
    if L.waitingForMenu and not offerScreenReady() then
        startPolling()
        return
    end
    local bridge=api()
    if not bridge then stopPolling(); return end
    local offer=bridge.keyLayoutOffer()
    if offer==nil then return end
    local saved=state()
    if not saved then return end
    if saved.active then
        if not K.install() then return end
        observed=saved
        bind(saved.active)
        if offer=='' and not bridge.claimKeyLayoutOffer(false) then return end
        L.waitingForMenu=nil
        L.ready=true
        stopPolling()
        return
    end
    if offer=='legacy' then
        local legacy,combos,keys=L.detectLegacy()
        if legacy==nil or not K.install() then return end
        loadOwnOptions(legacy,combos,keys)
        observed=saved
        L.waitingForMenu=nil
        L.ready=true
        stopPolling()
        return
    end
    if offer=='new' then
        if not K.install() then return end
        loadOwnOptions(false,nil,nil)
        observed=saved
        if not L.isNew() and not useNew(true) then return end
        L.waitingForMenu=nil
        L.ready=true
        stopPolling()
        return
    end
    local legacy,combos,keys=L.detectLegacy()
    if legacy==nil or not K.install() then return end
    if not legacy then
        observed=saved
        if not bridge.claimKeyLayoutOffer(false) then return end
        if not L.isNew() and not useNew(true) then return end
        L.waitingForMenu=nil
        L.ready=true
        stopPolling()
        return
    end
    loadOwnOptions(true,combos,keys)
    observed=saved
    if not offerScreenReady() then
        L.waitingForMenu=true
        startPolling()
        return
    end
    local modal=prepareOffer()
    if not bridge.claimKeyLayoutOffer(true) then return end
    L.waitingForMenu=nil
    L.ready=true
    stopPolling()
    modal:addToUIManager()
end

local function missingModifiers(option,stored,combos)
    if not L.isNew() then return end
    local key,shift,ctrl,alt
    if stored then key,shift,ctrl,alt=stored[1],stored[2],stored[3],stored[4]
    else key,shift,ctrl,alt=K.rowBinding(option) end
    if key==0 or K.isWheel(key) or shift or ctrl or alt then return end
    local old=combos and combos[option.id]
    if not (old and old.key==key and (old.shift or old.ctrl or old.alt)) then old=K.migrate(option) end
    if old and old.key==key and (old.shift or old.ctrl or old.alt) then
        return {key,old.shift,old.ctrl,old.alt}
    end
    local row=NEW[option.id]
    if row and key==row[1] and (row[2] or row[3] or row[4]) then return row end
end

local function repairChoices(active)
    local choices={}
    local combos=K.readCombos()
    for _,binding in ipairs(K.keybinds()) do
        local stored=active and active.bindings[binding.id]
        local row
        if not active or stored then row=missingModifiers(binding.option,stored,combos) end
        if row then choices[#choices+1]={option=binding.option,row=row} end
    end
    return choices
end

local function reviewDialog(choices,title,finish)
    local font=getTextManager():getFontHeight(UIFont.Small)
    local list=ISTickBox:new(18,36+font,300,font+3,'')
    list:initialise()
    for _,choice in ipairs(choices) do
        local row=choice.row
        local i=list:addOption(getText(choice.option.name)..'   '..K.text(row[1],row[2],row[3],row[4]))
        list:setSelected(i,true)
    end
    list:setWidthToFit()
    local modal=ISModalDialog:new(0,0,math.max(420,list:getWidth()+40),list:getY()+list:getHeight()+font+56,
        getText(title),true,L,function(_,button)
            local selected={}
            if button.internal=='YES' then
                for i,choice in ipairs(choices) do if list:isSelected(i) then selected[#selected+1]=choice end end
            end
            finish(button.internal=='YES',selected)
        end)
    modal:initialise()
    modal:addChild(list)
    local core=getCore()
    modal:setX(math.max(0,(core:getScreenWidth()-modal:getWidth())/2))
    modal:setY(math.max(0,(core:getScreenHeight()-modal:getHeight())/2))
    modal:setWantKeyEvents(true)
    modal.isKeyConsumed=function(_,key) return key==Keyboard.KEY_ESCAPE end
    modal.onKeyRelease=function(self,key) if key==Keyboard.KEY_ESCAPE then self:onClick(self.no) end end
    return modal
end

local function show(modal)
    modal:addToUIManager()
    modal:setAlwaysOnTop(true)
    return modal
end

function L.repairModifiers()
    local choices=repairChoices()
    if #choices==0 then notice('UI_TW_NoMissingModifiers');return end
    return show(reviewDialog(choices,'UI_TW_ChooseModifiers',function(_,selected)
        for _,choice in ipairs(selected) do
            local key,s,c,a=K.rowBinding(choice.option)
            local row=choice.row
            if key==row[1] and not (s or c or a) then K.stageRow(choice.option,key,row[2],row[3],row[4]) end
        end
    end))
end

local function finishReview(accepted,selected)
    local saved=state()
    if not saved or saved.review~='offered' or saved.active.mode~='new' then L.loadBindings();return end
    for _,choice in ipairs(selected) do
        local id,row=choice.option.id,choice.row
        local old=saved.active.bindings[id]
        if old and old[1]==row[1] and not (old[2] or old[3] or old[4]) then saved.active.bindings[id]=row end
    end
    if not commit(saved,saved.active,saved.backup,accepted and 'accepted' or 'kept') then
        L.loadBindings();notice('UI_TW_KeyLayoutSaveFailed');return
    end
    bind(saved.active)
    K.restoreKnownCombos(saved.active.bindings,observed.text,true)
end

-- A plain binding in an older layout does not record whether its modifiers were removed intentionally.
function L.checkModifierReview()
    if not (ModOptionsScreen and ModOptionsScreen.twComboControls) then return true end
    if not L.ready or not offerScreenReady() or ModOptionsScreen.instance then return false end
    local options=MainOptions and MainOptions.instance
    if options and options.isReallyVisible and options:isReallyVisible() then return false end
    local saved=state()
    if not saved or not saved.active or saved.active.mode~='new' then return true end
    if not observed or saved.text~=observed.text then
        observed=saved
        bind(saved.active)
    end
    K.restoreKnownCombos(saved.active.bindings,saved.text,saved.review and saved.review~='offered')
    if saved.review then return true end
    local choices=repairChoices(saved.active)
    if #choices==0 then
        return commit(saved,saved.active,saved.backup,'checked')
    end
    local modal=reviewDialog(choices,'UI_TW_AutoModifierReview',finishReview)
    -- Claim before showing so concurrent clients and an interrupted session cannot show it twice.
    if not commit(saved,saved.active,saved.backup,'offered') then return false end
    show(modal)
    return true
end

local function scheduleReview()
    if reviewFinished or not api() or not (ModOptionsScreen and ModOptionsScreen.createOptionControls) then return end
    reviewPending=true
    startPolling()
end

function L.registerOptions()
    local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
    if not options or options.dict.ApplyKeyboardLayout then return end
    options:addButton('ApplyKeyboardLayout',getText('UI_TW_KeyLayoutAccept'),getText('UI_TW_KeyLayoutApplyTip'),L.apply)
    options:addButton('RestoreKeyboardLayout',getText('UI_TW_KeyLayoutRestore'),getText('UI_TW_KeyLayoutRestoreTip'),L.restore)
    options:addButton('RepairKeyboardModifiers',getText('UI_TW_RepairModifiers'),getText('UI_TW_RepairModifiersTip'),L.repairModifiers)
end
Events.OnGameBoot.Add(L.registerOptions)
Events.OnMainMenuEnter.Add(L.firstReady)
Events.OnGameStart.Add(L.firstReady)
Events.OnMainMenuEnter.Add(scheduleReview)
Events.OnGameStart.Add(scheduleReview)

return L
