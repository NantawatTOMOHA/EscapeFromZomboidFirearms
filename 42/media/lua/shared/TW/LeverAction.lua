local D=require('TW/Data')
local Manual=require('TW/Data/ManualActions')
local Anim=require('TW/AnimOptOut')
local M={installed=false,token=0,events={},observed=setmetatable({},{__mode='k'}),gestures=setmetatable({},{__mode='k'})}
TWLeverAction=M

local active=false
for _,weapon in pairs(D.weapons) do
    if weapon.kind=='lever' then active=true;break end
end
M.active=active
if not active then return M end

local function entry(gun)
    local key=gun and gun.getFullType and D.byType[gun:getFullType()]
    local weapon=key and D.weapons[key]
    if not weapon or weapon.kind~='lever' then return nil end
    local row=Manual.weapons[key]
    return row and row.rack or nil
end
M.entry=entry

local function count(name)
    M.events[name]=(M.events[name] or 0)+1
end

local function reloadSpeed(player)
    local value=player and player.getVariableFloat and tonumber(player:getVariableFloat('ReloadSpeed',1)) or 1
    return value>0 and value or 1
end

function M.install()
    if M.installed then return true end
    pcall(require,'TimedActions/ISRackFirearm')
    local class=rawget(_G,'ISRackFirearm')
    if not class then return false end
    M.installed=true
    local start,animEvent,serverStart,eject,stop,perform=class.start,class.animEvent,class.serverStart,class.ejectSpentRounds,class.stop,class.perform

    local function isAimedRack(player)
        if not player then return false end
        local fpView=TWZB and TWZB.vpState and TWZB.vpState()==1 and not Anim.blocks()
        if fpView then return false end
        if TWZB and TWZB.aimIntent and TWZB.aimIntent(player)==true then return true end
        return player.isAiming and player:isAiming()==true or false
    end

    local function route(self,row)
        self.twLever=row
        local player=self.character
        local aimed=isAimedRack(player)
        -- A dedicated server's action has no animation object (ISBaseTimedAction:setAnimVariable needs self.action).
        -- In 3P / isometric while aiming, keep RackAiming true so TWManualLever_TW_RackAim plays at eye level;
        -- in 1P (or unaimed), RackAiming false selects TWManualLever_TW_Rack while FpPose plays marlin_charge at the eye.
        if self.action then self:setAnimVariable('RackAiming',aimed) end
        if player then
            local api=rawget(_G,'TWRoundHandPropFixNative')
            if api and api.syncManualBindings then
                local mp=rawget(_G,'TWMovingWeaponParts')
                local cached=self.gun and mp and mp.cache and mp.cache[self.gun] or nil
                pcall(api.syncManualBindings,player,self.gun,cached and cached.rows or nil)
            end
            local spd=(aimed and row.aimSpeed) or row.speed
            player:setVariable('TWManualKind','lever')
            player:setVariable('TWManualAction',row.id)
            player:setVariable('TWManualSpeed',reloadSpeed(player)*spd)
            player:setVariable('TWManualFemale',player.isFemale and player:isFemale()==true or false)
        end
    end

    -- With the animation option on, or while another mod owns the character, the vanilla rack plays with its own ejection.
    function class:start(...)
        local row=entry(self.gun)
        if row and not Anim.poses(self.character) then row=nil end
        if row then self.twLever=row;count('starts') end
        local result=start(self,...)
        if row then route(self,row) end
        return result
    end

    function class:ejectSpentRounds(...)
        if self.twLever and not self.twLeverEjectNow then
            self.twLeverPendingEject=true
            return
        end
        return eject(self,...)
    end

    function class:animEvent(name,parameter)
        if name=='TWLEverEject' and self.twLever then
            self.twLeverPendingEject=nil
            self.twLeverEjectNow=true
            count('eject')
            local result=eject(self)
            self.twLeverEjectNow=nil
            return result
        end
        local result=animEvent(self,name,parameter)
        if name=='rackBullet' and self.twLever then count('chamber') end
        return result
    end

    function class:serverStart(...)
        local row=entry(self.gun)
        if not row then return serverStart(self,...) end
        route(self,row)
        self:initVars()
        local function at(fraction)
            return ISReloadWeaponAction.getReloadTime(self.character,row.seconds*1000*fraction)
        end
        emulateAnimEventOnce(self.netAction,at(row.eject),'TWLEverEject',nil)
        emulateAnimEventOnce(self.netAction,at(row.chamber),'rackBullet',nil)
        emulateAnimEventOnce(self.netAction,at(1),'rackingFinished',nil)
        count('server')
    end

    local function finished(self)
        if not self.twLever then return end
        local player=self.character
        if player then
            player:clearVariable('TWManualKind')
            player:clearVariable('TWManualAction')
            player:clearVariable('TWManualSpeed')
            player:clearVariable('TWManualFemale')
        end
        self.twLever=nil
        self.twLeverPendingEject=nil
        self.twLeverEjectNow=nil
    end
    function class:stop(...) finished(self);return stop(self,...) end
    function class:perform(...) finished(self);return perform(self,...) end
    return true
end

function M.observe(player)
    local gun=player:getPrimaryHandItem()
    local row=entry(gun)
    if row and player:getVariableBoolean('isRacking') and Anim.poses(player) then
        -- Preserve RackAiming from the replicated action so aimed remote lever racks play TWManualLever_TW_RackAim
        -- at the shoulder/eye line while unaimed remote racks play TWManualLever_TW_Rack.
        local rackAiming=player:getVariableBoolean('RackAiming')
        if not M.observed[player] then
            M.observed[player]={rackAiming=rackAiming}
            count('remote')
        end
        local spd=(rackAiming and row.aimSpeed) or row.speed
        player:setVariable('TWManualKind','lever')
        player:setVariable('TWManualAction',row.id)
        player:setVariable('TWManualSpeed',reloadSpeed(player)*spd)
        player:setVariable('TWManualFemale',player.isFemale and player:isFemale()==true or false)
        return
    end
    local seen=M.observed[player]
    if seen then
        M.observed[player]=nil
        player:clearVariable('TWManualKind')
        player:clearVariable('TWManualAction')
        player:clearVariable('TWManualSpeed')
        player:clearVariable('TWManualFemale')
        if seen.rackAiming then player:setVariable('RackAiming',true) end
    end
end

local function clearGesture(player)
    local state=M.gestures[player]
    if not state then return end
    M.gestures[player]=nil
    if TWZB and TWZB.fpPoseGesture then TWZB.fpPoseGesture(player,nil,0,state.token) end
end
M.clearGesture=clearGesture

local function idle(player)
    local Q=rawget(_G,'ISTimedActionQueue')
    local queue=Q and Q.queues and Q.queues[player]
    if queue and queue.queue and queue.queue[1] then return false end
    return player:getVariableString('TWWeaponUtility')==''
end

local emptyAttacks=setmetatable({},{__mode='k'})

function M.attack(player,gun)
    if not entry(gun) or not player or (player.isLocalPlayer and not player:isLocalPlayer()) then return false end
    if gun:isRoundChambered() or gun:isSpentRoundChambered() then return false end
    if not tonumber(Manual.leverDrySeconds) then return false end
    local state=M.gestures[player]
    if state and state.mode=='dry' then return true end
    M.token=M.token+1
    M.gestures[player]={mode='dry',token=M.token,started=getTimestampMs()}
    count('dry')
    return true
end

local function gesture(player)
    if Anim.blocks() then clearGesture(player);return end
    local gun=player:getPrimaryHandItem()
    if not entry(gun) or gun:isRoundChambered() or not idle(player) then clearGesture(player);return end
    local state=M.gestures[player]
    if not state then
        M.token=M.token+1
        state={mode='disarmed',token=M.token}
        M.gestures[player]=state
        count('disarmed')
    end
    if not (TWZB and TWZB.fpPoseGesture) or state.mode~='dry' then return end
    local seconds=tonumber(Manual.leverDrySeconds)
    local u=seconds and (getTimestampMs()-state.started)/1000/seconds or 1
    if u<1 then
        if (TWZB.aimIntent or player.isAiming)(player) then
            if state.fp then
                state.fp=nil
                TWZB.fpPoseGesture(player,nil,0,state.token)
            end
        else
            state.fp=true
            TWZB.fpPoseGesture(player,'marlin_fire_dry',u,state.token)
        end
        return
    end
    state.mode='disarmed'
    state.token=state.token+1
    count('disarmed')
    if state.fp then
        state.fp=nil
        TWZB.fpPoseGesture(player,nil,0,state.token)
    end
end
M.gesture=gesture

local function tick()
    if isClient() then
        local players=getOnlinePlayers()
        if players then
            for i=0,players:size()-1 do
                local player=players:get(i)
                if not player:isLocalPlayer() then M.observe(player) end
            end
        end
    end
    local player=getSpecificPlayer(0)
    if player then
        local gun=player:getPrimaryHandItem()
        local empty=entry(gun) and not gun:isRoundChambered() and not gun:isSpentRoundChambered()
            and player:isRangedWeaponEmpty() and player:isAttackStarted()
        if empty and not emptyAttacks[player] then M.attack(player,gun) end
        emptyAttacks[player]=empty or nil
        gesture(player)
    end
end

function M.stats()
    local fields={'active='..tostring(M.active),'installed='..tostring(M.installed)}
    for _,name in ipairs({'starts','eject','chamber','server','remote','dry','disarmed'}) do
        fields[#fields+1]=name..'='..(M.events[name] or 0)
    end
    return table.concat(fields,' ')
end

Events.OnGameBoot.Add(M.install)
Events.OnGameStart.Add(M.install)
Events.OnPlayerAttackFinished.Add(M.attack)
Events.OnTick.Add(tick)
return M
