-- Shared firearm fire/rack/reload hooks triggering spent-casing ejection at mechanical open/eject
-- animation moments, staggering multi-shell cylinder dumps, and coordinating Hot Brass ownership.
require('TimedActions/ISRackFirearm')
require('TimedActions/ISReloadWeaponAction')
local M=require('TW/SpentCasings')

local function hasMod(targetId)
    local getMods=rawget(_G,'getActivatedMods')
    if type(getMods)~='function' then return false end
    local ok,mods=pcall(getMods)
    if not ok or not mods then return false end
    if mods.size and mods.get then
        for i=0,mods:size()-1 do
            local id=tostring(mods:get(i) or '')
            while string.sub(id,1,1)=='\\' do id=string.sub(id,2) end
            if id==targetId then return true end
        end
        return false
    end
    if mods.contains then
        return mods:contains(targetId)==true or mods:contains('\\'..targetId)==true
    end
    return false
end

local hb=nil
if hasMod('HBVCEFb42') then
    local okHb,modHb=pcall(require,'SpentCasingPhysics/Init')
    if okHb and type(modHb)=='table' then hb=modHb end
end

local function native(fn,gun,sound,...)
    if not sound then return fn(...) end
    -- The impact clip belongs to the first surface contact. Restore the instance even if another hook fails.
    gun:setShellFallSound(nil)
    local ok,result=pcall(fn,...)
    gun:setShellFallSound(sound)
    if not ok then error(result) end
    return result
end

-- Delayed/staggered ejection queue (bolt/pump stroke alignment, break-open barrel stagger, revolver dump).
local scheduled={}
local waitingActions={}

local function nowMs()
    local fn=rawget(_G,'getTimestampMs')
    return type(fn)=='function' and fn() or 0
end

local function fireEntry(entry)
    if not entry or not M.enabled() then return end
    if isClient() then
        if M.rememberOrigin then
            M.rememberOrigin(entry.player,entry.gun,entry.chamber or entry.index,entry.cal,entry.key,true,entry.sound,entry.ubTpl)
        end
    else
        M.eject(entry.player,entry.gun,entry.cal,entry.key,true,entry.sound,entry.index,entry.ubTpl)
    end
end

local function enqueueEject(delayMs,player,gun,cal,key,ubTpl,sound,index,chamber)
    local entry={
        due=nowMs()+math.max(0,delayMs or 0),
        player=player,gun=gun,cal=cal,key=key,ubTpl=ubTpl,sound=sound,index=index,chamber=chamber or index,
    }
    if (delayMs or 0)<=0 then
        fireEntry(entry)
        return
    end
    scheduled[#scheduled+1]=entry
end

local emitPending

local function tickScheduled()
    local nw=#waitingActions
    local ns=#scheduled
    if nw==0 and ns==0 then return end
    local now=nowMs()
    if nw>0 then
        local w=1
        while w<=#waitingActions do
            local action=waitingActions[w]
            local pending=action and action.twPendingCasing
            if not pending or pending.emitted then
                table.remove(waitingActions,w)
            elseif now>=pending.fallbackAt then
                table.remove(waitingActions,w)
                action.twPendingCasing=nil
                emitPending(pending,false)
            else
                w=w+1
            end
        end
    end
    if ns>0 then
        local i=1
        while i<=#scheduled do
            local entry=scheduled[i]
            if now>=entry.due then
                table.remove(scheduled,i)
                fireEntry(entry)
            else
                i=i+1
            end
        end
    end
end
Events.OnTick.Add(tickScheduled)

local function flushScheduled()
    while #waitingActions>0 do
        local action=table.remove(waitingActions,1)
        local pending=action and action.twPendingCasing
        if pending and not pending.emitted then
            action.twPendingCasing=nil
            emitPending(pending,false)
        end
    end
    while #scheduled>0 do
        local entry=table.remove(scheduled,1)
        fireEntry(entry)
    end
end
if Events.OnSave then Events.OnSave.Add(flushScheduled) end
if Events.OnDisconnect then Events.OnDisconnect.Add(function() waitingActions={};scheduled={} end) end
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(function() waitingActions={};scheduled={} end) end
local function removeWaiting(action)
    for i=#waitingActions,1,-1 do
        if waitingActions[i]==action then table.remove(waitingActions,i) end
    end
end

local function consumePendingForGun(player,gunId)
    if not player or not gunId then return false end
    for i=1,#scheduled do
        local entry=scheduled[i]
        if entry and entry.player==player and entry.gun and entry.gun.getID and entry.gun:getID()==gunId then
            table.remove(scheduled,i)
            return true
        end
    end
    for i=1,#waitingActions do
        local action=waitingActions[i]
        local pending=action and action.twPendingCasing
        if pending and not pending.emitted and pending.player==player
            and pending.gun and pending.gun.getID and pending.gun:getID()==gunId then
            if (pending.count or 1)>1 then
                pending.count=pending.count-1
                pending.baseIndex=(pending.baseIndex or 0)+1
            else
                pending.emitted=true
                action.twPendingCasing=nil
                table.remove(waitingActions,i)
            end
            return true
        end
    end
    return false
end

M.flushScheduledEjects=flushScheduled
M.tickScheduledEjects=tickScheduled
M.consumePendingForGun=consumePendingForGun
M.pendingScheduledCount=function() return #scheduled+#waitingActions end

emitPending=function(pending,fromOpenEvent)
    if not pending or pending.emitted then return end
    pending.emitted=true
    local count=pending.count
    local kind=pending.kind
    if kind=='revolver' then
        -- Stagger revolver/cylinder multi-shell dumps 45-65 ms apart per chamber.
        local baseDelay=fromOpenEvent and 0 or 200
        local t=baseDelay
        for i=1,count do
            enqueueEject(t,pending.player,pending.gun,pending.cal,pending.key,pending.ubTpl,pending.sound,i,pending.baseIndex+i)
            t=t+45+((i*13)%21)
        end
    elseif kind=='breakopen' then
        -- Break-action shotguns/launchers eject barrel 1 on open, barrel 2 45 ms later.
        local baseDelay=fromOpenEvent and 0 or 180
        for i=1,count do
            enqueueEject(baseDelay+(i-1)*45,pending.player,pending.gun,pending.cal,pending.key,pending.ubTpl,pending.sound,i,pending.baseIndex+i)
        end
    else
        -- Manual rack (bolt-action / pump shotgun): align with bolt/pump rearward stroke.
        local elapsed=nowMs()-(pending.startedAt or 0)
        local delay=(fromOpenEvent and elapsed>=60) and 0 or math.max(0,180-elapsed)
        for i=1,count do
            enqueueEject(delay+(i-1)*40,pending.player,pending.gun,pending.cal,pending.key,pending.ubTpl,pending.sound,i,pending.baseIndex+i)
        end
    end
end

local function classifyManualEject(action,gun,cal,key,ubTpl,removed,isReload)
    local prof=M.profile(key,ubTpl)
    local mode=prof and prof.mode or 'port'
    local reloadType=gun.getWeaponReloadType and tostring(gun:getWeaponReloadType()) or ''
    if mode=='chamber' or reloadType=='revolver' then
        return 'revolver'
    end
    if mode=='breakopen' or mode=='mounted' or cal=='40x46' or string.find(reloadType,'doublebarrel',1,true) then
        return 'breakopen'
    end
    if isReload and removed>=2 then
        return 'revolver'
    end
    return 'rack'
end

local function hookManualClass(class,isReload)
    if not class or class.twCasingManualHooked then return end
    class.twCasingManualHooked=true
    local origEject=class.ejectSpentRounds
    local origAnim=class.animEvent
    local origStop=class.stop
    local origPerform=class.perform

    class.ejectSpentRounds=function(action,...)
        local gun=action and action.gun
        if not gun or not M.enabled() or (hb and not hb.AMMOMAKER) then
            return origEject(action,...)
        end
        local cal,key,ubTpl=M.calibre(gun)
        if not cal then return origEject(action,...) end
        local count=gun.getSpentRoundCount and gun:getSpentRoundCount() or 0
        local chamber=gun.isSpentRoundChambered and gun:isSpentRoundChambered() or false
        if count==0 and not chamber then return origEject(action,...) end

        local sound=gun.getShellFallSound and gun:getShellFallSound() or nil
        local baseAmmo=gun.getCurrentAmmoCount and gun:getCurrentAmmoCount() or 0
        local result=native(origEject,gun,sound,action,...)

        local removed
        if isClient() then
            removed=math.max(count,chamber and 1 or 0)
        else
            removed=count-(gun.getSpentRoundCount and gun:getSpentRoundCount() or 0)
            if count==0 and chamber and not (gun.isSpentRoundChambered and gun:isSpentRoundChambered()) then
                removed=1
            end
        end
        if removed<=0 then return result end

        -- Lever-action racks are already deferred to TWLEverEject by TW/LeverAction.lua.
        if action.twLever then
            for i=1,removed do
                enqueueEject(0,action.character,gun,cal,key,ubTpl,sound,i,baseAmmo+i)
            end
            return result
        end

        local kind=classifyManualEject(action,gun,cal,key,ubTpl,removed,isReload)
        local now=nowMs()
        local pending={
            kind=kind,player=action.character,gun=gun,cal=cal,key=key,ubTpl=ubTpl,
            sound=sound,count=removed,baseIndex=baseAmmo,startedAt=now,fallbackAt=now+450,emitted=false,
        }
        -- Revolvers schedule staggered dumps right away (cylinder open + 45-65 ms spacing).
        -- Break-actions and manual racks wait for the open/rack animEvent (or fallback at 450 ms / stop / perform).
        if kind=='revolver' then
            emitPending(pending,false)
        elseif type(origAnim)~='function' then
            emitPending(pending,false)
        else
            if isServer and isServer() then
                -- Dedicated server has no client AnimSet events for openWeapon/playReloadSound.
                emitPending(pending,false)
            else
                action.twPendingCasing=pending
                waitingActions[#waitingActions+1]=action
            end
        end
        return result
    end

    if type(origAnim)=='function' then
        class.animEvent=function(action,event,parameter,...)
            local pending=action and action.twPendingCasing
            if pending and not pending.emitted then
                local isOpen=(event=='openWeapon' and (parameter=='open' or parameter=='' or parameter==nil))
                    or (event=='changeWeaponSprite' and type(parameter)=='string' and string.find(parameter,'OPEN',1,true)~=nil)
                    or event=='ejectCasing' or event=='TWLEverEject'
                local isRackSound=(event=='playReloadSound' and parameter=='rack')
                local isFallback=(event=='loadFinished' or event=='rackingFinished' or event=='unloadFinished')
                if isOpen or (pending.kind=='rack' and isRackSound) then
                    action.twPendingCasing=nil
                    removeWaiting(action)
                    emitPending(pending,true)
                elseif isFallback then
                    action.twPendingCasing=nil
                    removeWaiting(action)
                    emitPending(pending,false)
                end
            end
            return origAnim(action,event,parameter,...)
        end
    end

    if type(origStop)=='function' then
        class.stop=function(action,...)
            local pending=action and action.twPendingCasing
            if pending and not pending.emitted then
                action.twPendingCasing=nil
                removeWaiting(action)
                emitPending(pending,false)
            end
            return origStop(action,...)
        end
    end

    if type(origPerform)=='function' then
        class.perform=function(action,...)
            local pending=action and action.twPendingCasing
            if pending and not pending.emitted then
                action.twPendingCasing=nil
                removeWaiting(action)
                emitPending(pending,false)
            end
            return origPerform(action,...)
        end
    end
end

hookManualClass(ISRackFirearm,false)
hookManualClass(ISReloadWeaponAction,true)

local function install()
    if M.shotHook then return end
    local original=ISReloadWeaponAction.onShoot
    M.shotHook=function(player,gun,...)
        if not M.enabled() or not gun or not gun:isRanged() or (player.isDoShove and player:isDoShove())
            or (getDebug and getDebug() and player.isUnlimitedAmmo and player:isUnlimitedAmmo()) then
            return original(player,gun,...)
        end
        local cal,key,ubTpl=M.calibre(gun)
        if not cal then return original(player,gun,...) end
        if (gun.isRackAfterShoot and gun:isRackAfterShoot())
            or (gun.isManuallyRemoveSpentRounds and gun:isManuallyRemoveSpentRounds()) then
            return original(player,gun,...)
        end
        local chamber=gun.isRoundChambered and gun:isRoundChambered() or false
        local ammo=gun.getCurrentAmmoCount and gun:getCurrentAmmoCount() or 0
        local sound=gun.getShellFallSound and gun:getShellFallSound() or nil
        if isClient() and M.rememberOrigin and cal~='40x46' and (chamber or ammo>0) then
            M.rememberOrigin(player,gun,1,cal,key,false,sound,ubTpl)
        end
        local result=native(original,gun,sound,player,gun,...)
        if not isClient() and ((gun.getCurrentAmmoCount and gun:getCurrentAmmoCount()<ammo)
            or (chamber and not (gun.isRoundChambered and gun:isRoundChambered()))) then
            if cal=='40x46' then
                -- Single-shot chamberless 40x46 launchers retain the spent hull until the breech opens.
                if gun.setSpentRoundCount then gun:setSpentRoundCount(1) end
                if syncHandWeaponFields then syncHandWeaponFields(player,gun) end
            else
                M.eject(player,gun,cal,key,false,sound,1,ubTpl)
            end
        end
        return result
    end
    if Events.OnWeaponSwingHitPoint and Events.OnWeaponSwingHitPoint.Remove then
        Events.OnWeaponSwingHitPoint.Remove(original)
    end
    ISReloadWeaponAction.onShoot=M.shotHook
    if Events.OnWeaponSwingHitPoint and Events.OnWeaponSwingHitPoint.Add then
        Events.OnWeaponSwingHitPoint.Add(M.shotHook)
    end
end
Events.OnGameBoot.Add(install)

local function hotBrass()
    if not hb or isClient() or not hb.spawnCasing or M.hbHook then return end
    local shoot,rack=hb.spawnCasing,hb.rackCasing
    local chamberIndex=setmetatable({},{__mode='k'})
    hb.spawnCasing=function(player,gun,...)
        if M.calibre(gun) then return end
        return shoot(player,gun,...)
    end
    hb.rackCasing=function(player,gun,live,...)
        local cal,key,ubTpl=M.calibre(gun)
        if live or not cal then return rack(player,gun,live,...) end
        if M.enabled() then
            -- Hot Brass invokes once per extracted hull before clearing the cylinder's spent count.
            local index=(chamberIndex[gun] or 0)+1
            local total=gun.getSpentRoundCount and gun:getSpentRoundCount() or 1
            chamberIndex[gun]=index<total and index or nil
            M.eject(player,gun,cal,key,true,gun:getShellFallSound(),index,ubTpl)
        end
    end
    M.hbHook=true
end
Events.OnInitGlobalModData.Add(hotBrass)
