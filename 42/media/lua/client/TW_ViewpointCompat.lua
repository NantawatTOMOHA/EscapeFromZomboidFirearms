-- Client policy for optional Viewpoint add-ons. EFZ weapon fullTypes opt out of
-- third-party generic ADS, presence and click-aim layers while non-EFZ weapons keep them.
local D=require('TW/Data')
local R=require('TW/Runtime')
local Launchers=require('TW/Data/Launchers')
local V={}
TWViewpoint=V
local options,active
local reported=false
local seen=setmetatable({},{__mode='k'})
local fullTypes={}
for fullType in pairs(D.byType) do fullTypes[fullType]=true end
for _,row in ipairs(Launchers.underbarrels or {}) do fullTypes[row.weapon]=true end
if Launchers.disposable then
    fullTypes[Launchers.disposable.weapon]=true
    fullTypes[Launchers.disposable.spent]=true
end

V.qaBypassPvads=false
local pvadsSuppressed=false
local restoringPvadsSettings=false
local origApplySettings=nil
local wrappedPresenceTick=nil
local wrappedRemoteAim=nil

-- All capability queries share this cache. B42 can prefix active IDs with '\'.
local function detected()
    if active then return active end
    local found={}
    if getActivatedMods then
        local ok=pcall(function()
            local mods=getActivatedMods()
            if not mods then return end
            for i=0,mods:size()-1 do
                local id=tostring(mods:get(i))
                while string.sub(id,1,1)=='\\' do id=string.sub(id,2) end
                found[id]=true
            end
        end)
        if not ok then found={} end
    end
    active=found
    return active
end

local function option(id,default)
    local entry=options and options:getOption(id)
    if entry then return entry:getValue()==true end
    return default
end

function V.enabled() return option('ViewpointSupport',true) and detected().Viewpoint==true end
function V.stt() return detected().ShootToThrill==true or detected().ShootToThrillMultiplayer==true end
function V.pvads() return detected().ProjectViewpointADS==true end
function V.vtb() return detected().ViewpointTrueBallistics==true end
function V.giveToStt() return option('ViewpointGiveToStt',false) end
-- Viewpoint draws its 3D view while our bridge is off (an unsupported Viewpoint version): the mod's
-- isometric overlays (sensor cones, beams, light cones) belong to the isometric frame and are not
-- drawn over Viewpoint's (a night vision cone over the whole first-person frame).
function V.isoBlocked()
    local zb=rawget(_G,'TWZB')
    if type(zb)~='table' or not zb.vpViewActive or not zb.vpState then return false end
    local ok,isActive=pcall(zb.vpViewActive)
    if not ok or isActive~=true then return false end
    local ok2,state=pcall(zb.vpState)
    return ok2 and state==0
end

function V.ownsPvads(weapon)
    if not weapon or not instanceof(weapon,'HandWeapon') or type(weapon.getFullType)~='function' then return false end
    local okFt,ft=pcall(weapon.getFullType,weapon)
    if not okFt or type(ft)~='string' or ft=='' then return false end
    return fullTypes[ft]==true or string.sub(ft,1,26)=='EscapeFromZomboidFirearms.'
end

function V.pvadsSuppressed() return pvadsSuppressed==true end

local function localPrimaryWeapon()
    local p=type(getSpecificPlayer)=='function' and getSpecificPlayer(0) or nil
    if not p and type(getNumActivePlayers)=='function' and type(getSpecificPlayer)=='function' then
        for i=0,getNumActivePlayers()-1 do
            local cand=getSpecificPlayer(i)
            if cand and (type(cand.isLocalPlayer)~='function' or cand:isLocalPlayer()) then p=cand;break end
        end
    end
    if not p or type(p.getPrimaryHandItem)~='function' then return nil end
    local ok,item=pcall(p.getPrimaryHandItem,p)
    return ok and item or nil
end

local function wrapPvadsJavaGlobals()
    local pt=rawget(_G,'PVADS_presenceTick')
    if type(pt)=='function' and pt~=wrappedPresenceTick then
        local origPt=pt
        wrappedPresenceTick=function()
            if not pvadsSuppressed or V.qaBypassPvads then origPt() end
            if not V.qaBypassPvads then
                local native=rawget(_G,'TWPvadsCompat')
                if type(native)=='table' and type(native.scrubRemote)=='function' then
                    pcall(native.scrubRemote)
                end
            end
        end
        _G.PVADS_presenceTick=wrappedPresenceTick
    end
    local ra=rawget(_G,'PVADS_setRemoteAim')
    if type(ra)=='function' and ra~=wrappedRemoteAim then
        local origRa=ra
        wrappedRemoteAim=function(id,deg,aiming)
            if not V.qaBypassPvads then
                local native=rawget(_G,'TWPvadsCompat')
                if type(native)=='table' and type(native.isRemoteModWeapon)=='function' then
                    local ok,ours=pcall(native.isRemoteModWeapon,tonumber(id) or -1)
                    if ok and ours==true then
                        if type(native.scrubRemote)=='function' then pcall(native.scrubRemote) end
                        return
                    end
                end
            end
            return origRa(id,deg,aiming)
        end
        _G.PVADS_setRemoteAim=wrappedRemoteAim
    end
end

function V.installPvads()
    local pv=rawget(_G,'PVADS')
    if type(pv)~='table' then return false end
    if type(pv.bindJava)=='function' and not pv.twBindWrapped then
        local origBind=pv.bindJava
        pv.twBindWrapped=true
        pv.bindJava=function(...)
            local r=origBind(...)
            wrapPvadsJavaGlobals()
            return r
        end
    end
    wrapPvadsJavaGlobals()
    local C=pv.Controller
    if type(C)=='table' then
        if type(C.weapon)=='function' and not C.twPvadsWrapped then
            local origWeapon=C.weapon
            C.twPvadsWrapped=true
            C.weapon=function(pl)
                local w=origWeapon(pl)
                if w and not V.qaBypassPvads and V.ownsPvads(w) then return nil end
                return w
            end
        end
        if type(C.refresh)=='function' and not C.twRefreshWrapped then
            local origRefresh=C.refresh
            C.twRefreshWrapped=true
            C.refresh=function(force)
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then
                    V.syncPvads()
                    return
                end
                return origRefresh(force)
            end
        end
        if type(C.tick)=='function' and not C.twTickWrapped then
            local origTick=C.tick
            C.twTickWrapped=true
            C.tick=function(...)
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then
                    V.syncPvads()
                    return
                end
                return origTick(...)
            end
        end
    end
    local P=pv.Priority
    if type(P)=='table' then
        if type(P.ownsKey)=='function' and not P.twOwnsKeyWrapped then
            local origOwnsKey=P.ownsKey
            P.twOwnsKeyWrapped=true
            P.ownsKey=function(key)
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then return false end
                return origOwnsKey(key)
            end
        end
        if type(P.aimingGun)=='function' and not P.twAimingWrapped then
            local origAiming=P.aimingGun
            P.twAimingWrapped=true
            P.aimingGun=function()
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then return false end
                return origAiming()
            end
        end
    end
    local S=pv.Scope
    if type(S)=='table' then
        if type(S.zero)=='function' and not S.twZeroWrapped then
            local origZero=S.zero
            S.twZeroWrapped=true
            S.zero=function(dir)
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then return false end
                return origZero(dir)
            end
        end
        if type(S.zoom)=='function' and not S.twZoomWrapped then
            local origZoom=S.zoom
            S.twZoomWrapped=true
            S.zoom=function(dir)
                if not V.qaBypassPvads and V.ownsPvads(localPrimaryWeapon()) then return false end
                return origZoom(dir)
            end
        end
    end
    local B=pv.Bipod
    if type(B)=='table' and type(B.inspect)=='function' and not B.twPvadsWrapped then
        local origInspect=B.inspect
        B.twPvadsWrapped=true
        B.inspect=function(w)
            if w and not V.qaBypassPvads and V.ownsPvads(w) then return nil end
            return origInspect(w)
        end
    end
    if type(pv.applySettings)=='function' and not pv.twSettingsWrapped then
        origApplySettings=pv.applySettings
        pv.twSettingsWrapped=true
        pv.applySettings=function(...)
            local r=origApplySettings(...)
            if not restoringPvadsSettings then V.syncPvads() end
            return r
        end
    end
    return true
end

local function callGlobal(name,...)
    local fn=rawget(_G,name)
    if type(fn)=='function' then pcall(fn,...) end
end

function V.syncPvads()
    local pv=rawget(_G,'PVADS')
    if type(pv)~='table' and not V.pvads() and not pvadsSuppressed then return false end
    if type(pv)=='table' then V.installPvads() end
    local suppress=(not V.qaBypassPvads) and V.ownsPvads(localPrimaryWeapon())
    local native=rawget(_G,'TWPvadsCompat')
    local nativeDone=false
    if type(native)=='table' and type(native.sync)=='function' then
        local ok,res=pcall(native.sync,suppress)
        nativeDone=ok and res==true
    end
    local C=type(pv)=='table' and pv.Controller or nil
    if suppress then
        local dirty=(not pvadsSuppressed)
            or (type(C)=='table' and (C.profile~=nil or C.lastWant==true or C.toggled==true or C.aimAllowed==true))
        if dirty then
            if type(C)=='table' then
                C.profile=nil
                C.lastWant=false
                C.toggled=false
                C.steadyDown=false
                C.aimAllowed=false
                C.aimWhy='EscapeFromZomboidFirearms'
                C.sig='efz-excluded'
            end
            if type(pv)=='table' and type(pv.Scope)=='table' and type(pv.Scope.onProfile)=='function' then
                pcall(pv.Scope.onProfile,nil)
            end
            if type(pv)=='table' and type(pv.Bipod)=='table' then
                pv.Bipod.lastSent=false
                pv.Bipod.kind=nil
                pv.Bipod.deployed=false
            end
            callGlobal('PVADS_setClickAim',false)
            callGlobal('PVADS_clearAimLock')
            callGlobal('PVADS_setAimAllowed',false,'EscapeFromZomboidFirearms')
            callGlobal('PVADS_setWant',false)
            callGlobal('PVADS_setSteady',false)
            callGlobal('PVADS_setBipod',false)
            callGlobal('PVADS_setSuspended',false)
            callGlobal('PVADS_clearProfile')
            if not nativeDone and type(rawget(_G,'PVADS_setSettings'))=='function' then
                local s=type(pv)=='table' and type(pv.Settings)=='table' and pv.Settings or {}
                callGlobal('PVADS_setSettings',{
                    enabled=false,
                    hideCrosshair=s.hideCrosshair~=false,
                    adsSharp=s.adsSharp~=false,
                    thirdAds=s.thirdAds~=false,
                    closeClip=s.closeClip~=false,
                    sway=s.sway~=false,
                    cameraRecoil=s.cameraRecoil~=false,
                    eyeBox=s.eyeBox~=false,
                    inertia=s.inertia~=false,
                    speedMul=tonumber(s.speedMul) or 1.0,
                    adsSens=tonumber(s.adsSens) or 0.85,
                    steady=false,
                    steadyZoom=tonumber(s.steadyZoom) or 1.2,
                    rest=false,
                    scopeSens=tonumber(s.scopeSens) or 1.0,
                    swayAmount=tonumber(s.swayAmount) or 1.0,
                    recoilAmount=tonumber(s.recoilAmount) or 1.0,
                    lensSize=tonumber(s.lensSize) or 0.84,
                    ironDistance=tonumber(s.ironDistance) or 1.0,
                    scopeZoom=tonumber(s.scopeZoom) or 1.5,
                    pip=false,
                    hipSpread=false,
                    pipQuality=3-(tonumber(s.pipQuality) or 2),
                    presence=false,
                    presenceStart=(tonumber(s.presenceStart) or 8)/100,
                    presenceStrength=tonumber(s.presenceStrength) or 1.0,
                    presenceSmoothing=tonumber(s.presenceSmoothing) or 1.0,
                    lowReady=false,
                    lowReadyAmount=tonumber(s.lowReadyAmount) or 0.5,
                    presenceDebug=false,
                    presenceOthers=s.presenceOthers~=false,
                })
            end
        end
        pvadsSuppressed=true
    elseif pvadsSuppressed then
        pvadsSuppressed=false
        if type(origApplySettings)=='function' then
            restoringPvadsSettings=true
            pcall(origApplySettings)
            restoringPvadsSettings=false
        elseif type(pv)=='table' and type(pv.applySettings)=='function' then
            restoringPvadsSettings=true
            pcall(pv.applySettings)
            restoringPvadsSettings=false
        end
        if type(C)=='table' then
            C.sig=nil
            C.aimAllowed=nil
            if C.ready and type(C.refresh)=='function' then
                pcall(C.refresh,true)
            end
        end
    end
    return pvadsSuppressed
end

function V.setQaBypassPvads(bypass)
    V.qaBypassPvads=bypass==true
    local native=rawget(_G,'TWPvadsCompat')
    if type(native)=='table' and type(native.qaSetBypass)=='function' then
        pcall(native.qaSetBypass,V.qaBypassPvads)
    end
    if V.qaBypassPvads then
        pvadsSuppressed=false
        local pv=rawget(_G,'PVADS')
        if type(origApplySettings)=='function' then
            restoringPvadsSettings=true
            pcall(origApplySettings)
            restoringPvadsSettings=false
        elseif type(pv)=='table' and type(pv.applySettings)=='function' then
            restoringPvadsSettings=true
            pcall(pv.applySettings)
            restoringPvadsSettings=false
        end
        if type(pv)=='table' and type(pv.Controller)=='table' then
            pv.Controller.sig=nil
            pv.Controller.aimAllowed=nil
            if type(pv.Controller.refresh)=='function' then
                pcall(pv.Controller.refresh,true)
            end
        end
    else
        V.syncPvads()
    end
end

function V.apply(weapon)
    if not weapon or not fullTypes[weapon:getFullType()] or not instanceof(weapon,'HandWeapon') then return end
    seen[weapon]=true
    local md=weapon:getModData()
    if not V.enabled() or not V.stt() then
        -- Remove a saved exclusion we set when support or the add-on is absent.
        -- A pre-existing manual exclusion is not ours to remove here.
        if md.TWViewpointSttDisabled then
            md.ISeeThem_DisabledComponent=nil
            md.TWViewpointSttDisabled=nil
        end
    elseif V.giveToStt() then
        md.ISeeThem_DisabledComponent=nil
        md.TWViewpointSttDisabled=nil
    elseif md.ISeeThem_DisabledComponent~=true then
        md.ISeeThem_DisabledComponent=true
        md.TWViewpointSttDisabled=true
    end
end

local function inventory(container,visited)
    if not container or visited[container] then return end
    visited[container]=true
    local items=container:getItems()
    for i=0,items:size()-1 do
        local item=items:get(i)
        V.apply(item)
        if instanceof(item,'InventoryContainer') then inventory(item:getInventory(),visited) end
    end
end

local function playerInventory(player)
    if not player or not player:isLocalPlayer() then return end
    V.apply(player:getPrimaryHandItem())
    V.apply(player:getSecondaryHandItem())
    inventory(player:getInventory(),{})
end

function V.refresh()
    for weapon in pairs(seen) do V.apply(weapon) end
    for i=0,getNumActivePlayers()-1 do playerInventory(getSpecificPlayer(i)) end
    V.syncPvads()
end

function V.bindOptions(settings)
    options=settings
end

-- Item scripts call this member by name. Keep the assembly and launcher
-- initializers intact, including wrappers installed later by TW/Launchers.
local create=R.createDefault
R.createDefault=function(weapon)
    V.apply(weapon)
    return create(weapon)
end

local function hasStt()
    return V.stt()
end

local function hasPvads()
    return V.pvads() or rawget(_G,'PVADS')~=nil or pvadsSuppressed
end

local function hasActiveAddon()
    return hasStt() or hasPvads()
end

local lastPrimary,lastSecondary
local lastSupport,lastGive
local nextContainerRefresh=0
-- Container updates come in bursts (every transfer, every looted item): one refresh on the next tick for all of
-- them, not a walk of every seen weapon and the whole inventory per event.
local containersChanged=false
local addonHooksAttached=false
local sttHooksAttached=false

local function onTick()
    if not hasActiveAddon() then return end
    local sttOn=hasStt()
    if sttOn then
        local support,give=option('ViewpointSupport',true),V.giveToStt()
        if support~=lastSupport or give~=lastGive then
            lastSupport,lastGive=support,give
            containersChanged=false
            V.refresh()
            return
        elseif containersChanged then
            local now=getTimestampMs()
            if now>=nextContainerRefresh then
                nextContainerRefresh=now+500
                containersChanged=false
                V.refresh()
                return
            end
        end
    elseif containersChanged then
        containersChanged=false
    end
    if hasPvads() then V.syncPvads() end
end

local function onPlayerUpdate(player)
    if not hasActiveAddon() or not player or not player:isLocalPlayer() then return end
    local primary=player:getPrimaryHandItem()
    local secondary=player:getSecondaryHandItem()
    if hasStt() then
        if primary~=lastPrimary then lastPrimary=primary;V.apply(primary) end
        if secondary~=lastSecondary then lastSecondary=secondary;V.apply(secondary) end
    end
    if hasPvads() then V.syncPvads() end
end

local function onContainerUpdate()
    if hasStt() then containersChanged=true end
end

local function onLoadGridsquare(square)
    if not hasStt() then return end
    local objects=square and square:getWorldObjects()
    if not objects or objects:size()==0 then return end
    for i=0,objects:size()-1 do V.apply(objects:get(i):getItem()) end
end

-- Its square unloads: the item is discarded (Kahlua tables keep their keys alive, seen held every one).
local function onReuseGridsquare(square)
    if not hasStt() then return end
    local objects=square and square:getWorldObjects()
    if not objects or objects:size()==0 then return end
    for i=0,objects:size()-1 do
        local item=objects:get(i):getItem()
        if item then seen[item]=nil end
    end
end

local function addHook(ev,fn)
    if ev and ev.Add then ev.Add(fn) end
end

local function removeHook(ev,fn)
    if ev and ev.Remove then ev.Remove(fn) end
end

-- Dynamically register high-frequency event handlers only when the optional add-ons that need them are active.
local function syncHooks(enable)
    local wantAddon=enable==true and hasActiveAddon() or false
    local wantStt=enable==true and hasStt() or false
    if wantAddon~=addonHooksAttached then
        if wantAddon then
            addHook(Events.OnTick,onTick)
            addHook(Events.OnPlayerUpdate,onPlayerUpdate)
        else
            removeHook(Events.OnTick,onTick)
            removeHook(Events.OnPlayerUpdate,onPlayerUpdate)
        end
        addonHooksAttached=wantAddon
    end
    if wantStt~=sttHooksAttached then
        if wantStt then
            addHook(Events.OnContainerUpdate,onContainerUpdate)
            addHook(Events.LoadGridsquare,onLoadGridsquare)
            addHook(Events.ReuseGridsquare,onReuseGridsquare)
        else
            removeHook(Events.OnContainerUpdate,onContainerUpdate)
            removeHook(Events.LoadGridsquare,onLoadGridsquare)
            removeHook(Events.ReuseGridsquare,onReuseGridsquare)
        end
        sttHooksAttached=wantStt
    end
end

local mapPrepared=false

local function preMapLoad()
    active=nil
    if not mapPrepared then
        mapPrepared=true
        seen=setmetatable({},{__mode='k'})
        lastPrimary,lastSecondary=nil,nil
    end
    V.installPvads()
    syncHooks(true)
end

local function start()
    active=nil
    if not mapPrepared then
        seen=setmetatable({},{__mode='k'})
        lastPrimary,lastSecondary=nil,nil
    end
    mapPrepared=false
    local mods=detected()
    V.installPvads()
    syncHooks(true)
    if not reported then
        reported=true
        local policy=V.enabled() and V.stt() and (V.giveToStt() and 'allow TW' or 'exclude TW') or 'inactive'
        print('[TW-VP] Viewpoint='..tostring(mods.Viewpoint==true)..
            ' ShootToThrill='..tostring(mods.ShootToThrill==true)..
            ' ShootToThrillMultiplayer='..tostring(mods.ShootToThrillMultiplayer==true)..
            ' ProjectViewpointADS='..tostring(V.pvads())..' ViewpointTrueBallistics='..tostring(V.vtb())..
            '; support='..tostring(V.enabled())..'; STT policy='..policy)
        if V.pvads() then
            print('[TW-VP] ProjectViewpointADS active: EFZ firearms excluded from PVADS ADS, presence and click-aim; non-EFZ firearms stay PVADS-owned.')
        end
        if V.vtb() then
            print('[TW-VP] WARNING: Until TW ballistics is ready, VTB handles TW bullet flight. TW grenade launchers with VTB are untested; TW registers no VTB profiles.')
        end
    end
    if hasActiveAddon() then V.refresh() end
end

V.installPvads()
if Events.OnPreMapLoad then Events.OnPreMapLoad.Add(preMapLoad) end
if Events.OnInitGlobalModData then Events.OnInitGlobalModData.Add(preMapLoad) end
Events.OnGameStart.Add(start)
if Events.OnMainMenuEnter then
    Events.OnMainMenuEnter.Add(function()
        syncHooks(false)
        active=nil
        mapPrepared=false
        seen=setmetatable({},{__mode='k'})
        lastPrimary,lastSecondary=nil,nil
        containersChanged=false
    end)
end
Events.OnCreatePlayer.Add(function(playerNum,player)
    if hasStt() then playerInventory(player)
    elseif player and player:isLocalPlayer() then
        V.apply(player:getPrimaryHandItem())
        V.apply(player:getSecondaryHandItem())
    end
    if hasPvads() then V.syncPvads() end
end)
-- Equip events also come for NPCs of other mods (Project A-Life shells are IsoZombies without isLocalPlayer): players only.
local function localPlayer(player) return player~=nil and instanceof(player,'IsoPlayer') and player:isLocalPlayer() end
Events.OnEquipPrimary.Add(function(player,weapon)
    if localPlayer(player) then
        V.apply(weapon)
        lastPrimary=weapon
        if hasPvads() then V.syncPvads() end
    end
end)
Events.OnEquipSecondary.Add(function(player,weapon)
    if localPlayer(player) then
        V.apply(weapon)
        lastSecondary=weapon
    end
end)
return V
