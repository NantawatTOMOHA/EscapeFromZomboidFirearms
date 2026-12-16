-- Device and sight gestures share the weapon key owner and the radial hold timer.
require 'PZAPI/ModOptions'
local T=require('TW/Tactical')
local R=require('TW/Runtime')
require('TW/LaserSync')
require('TW/LaserRender')
require('TW/LightRender')
local Optic=require('TW/OpticView')
local Sight=require('TW/SightState')
local H=require('TW/HoldMenu')
local Menus=require('TW/RadialMenus')
local Keys=require('TW/WeaponKeyOwnership')
local options=PZAPI.ModOptions:create('EscapeFromZomboidFirearms','Escape From Zomboid Firearms')
options:addKeyBind('ToggleDevice',getText('UI_TW_ToggleDevice'),Keyboard.KEY_Z)
options:addKeyBind('CycleDeviceMode',getText('UI_TW_CycleDeviceMode'),0)
options:addKeyBind('SightMenu',getText('UI_TW_SightMenu'),Keyboard.KEY_9)
local cycleSight=options:addKeyBind('CycleSight',getText('UI_TW_CycleSight'),10001) -- Right mouse button
cycleSight.defaultCtrl=true
options:addKeyBind('CycleOpticMode',getText('UI_TW_CycleOpticMode'),0)
options:addDescription(getText('UI_TW_DeviceHelp'))
options:addTickBox('LaserIdle',getText('UI_TW_LaserIdle'),true,getText('UI_TW_LaserIdle_tooltip'))
options:addSlider('LaserBrightness',getText('UI_TW_LaserBrightness'),0.5,3,0.1,1)
options:addTickBox('LightEffects',getText('UI_TW_LightEffects'),true,getText('UI_TW_LightEffects_tooltip'))
options:addSlider('LightBrightness',getText('UI_TW_LightBrightness'),0.5,3,0.1,1)
options:addTickBox('LightFollowsWeapon',getText('UI_TW_LightFollowsWeapon'),true,getText('UI_TW_LightFollowsWeapon_tooltip'))
options:addTickBox('OpticEffects',getText('UI_TW_OpticEffects'),true,getText('UI_TW_OpticEffects_tooltip'))
-- Optional Viewpoint support and add-on ownership are local viewer settings.
local Viewpoint=require('TW_ViewpointCompat')
options:addTickBox('ViewpointSupport',getText('UI_TW_ViewpointSupport'),true,getText('UI_TW_ViewpointSupport_tooltip'))
options:addTickBox('ViewpointGiveToStt',getText('UI_TW_ViewpointGiveToStt'),false,getText('UI_TW_ViewpointGiveToStt_tooltip'))
Viewpoint.bindOptions(options)
-- Read by TW/LaserRender and TW/LightRender every frame (viewer settings, never synchronised).
function T.laserOptions()
    return options:getOption('LaserIdle'):getValue(),options:getOption('LaserBrightness'):getValue()
end
function T.lightOptions()
    return options:getOption('LightEffects'):getValue(),options:getOption('LightBrightness'):getValue(),options:getOption('LightFollowsWeapon'):getValue()
end
-- Read by TW/OpticView every update.
function T.opticOptions()
    return options:getOption('OpticEffects'):getValue()
end

local function value(name)
    return options:getOption(name):getValue()
end
-- The assembly window takes its own keys (Ctrl+Z undo): no device or sight action under it.
local function windowOpen(player)
    local window=rawget(_G,'TWAssemblyWindow')
    local open=window and window.instances and window.instances[player:getPlayerNum()]
    return open~=nil and open.getIsVisible~=nil and open:getIsVisible()==true
end

local function playSwitchAnim(player,weapon)
    if not (player and weapon and player.isLocalPlayer and player:isLocalPlayer()
            and not (player.isAiming and player:isAiming())
            and not (player.getVehicle and player:getVehicle())
            and not (player.isClimbing and player:isClimbing())
            and not (player.isSprinting and player:isSprinting())) then return end
    local okA,Anim=pcall(require,'TW/AnimOptOut')
    if okA and Anim and Anim.poses and not Anim.poses(player) then return end
    if ISTimedActionQueue and ISTimedActionQueue.isPlayerDoingAction and ISTimedActionQueue.isPlayerDoingAction(player) then return end
    if not rawget(_G,'TWTacticalSwitchAction') and rawget(_G,'ISBaseTimedAction') then
        TWTacticalSwitchAction=ISBaseTimedAction:derive('TWTacticalSwitchAction')
        function TWTacticalSwitchAction:isValid()
            return self.character and self.gun and self.character:getPrimaryHandItem()==self.gun
        end
        function TWTacticalSwitchAction:start()
            local okC,C=pcall(require,'TW/Core')
            local key=R.key(self.gun)
            local w=okC and C and key and C.data and C.data.weapons and C.data.weapons[key]
            local isHg=w and (w.kind=='handgun' or w.kind=='revolver') or false
            self:setOverrideHandModels(self.gun,nil)
            self.character:setVariable('TWTacticalSwitching',true)
            self.character:setVariable('TWUtilityHG',isHg)
            self:setActionAnim('TWTacticalSwitch')
        end
        function TWTacticalSwitchAction:update() end
        local function clr(ch)
            if not ch then return end
            ch:clearVariable('TWTacticalSwitching')
            ch:clearVariable('TWUtilityHG')
        end
        function TWTacticalSwitchAction:stop() clr(self.character);ISBaseTimedAction.stop(self) end
        function TWTacticalSwitchAction:perform() clr(self.character);ISBaseTimedAction.perform(self) end
        function TWTacticalSwitchAction:animEvent(ev)
            if ev=='TWTacticalSwitchDone' then self:forceComplete() end
        end
        function TWTacticalSwitchAction:new(ch,gun)
            local o=ISBaseTimedAction.new(self,ch)
            o.gun=gun;o.stopOnWalk=false;o.stopOnRun=true;o.stopOnAim=true;o.maxTime=22
            return o
        end
    end
    local cls=rawget(_G,'TWTacticalSwitchAction')
    if cls and ISTimedActionQueue and ISTimedActionQueue.add then
        ISTimedActionQueue.add(cls:new(player,weapon))
    end
end
T.playSwitchAnim=playSwitchAnim

H.register({id='devices',key=function() return value('ToggleDevice') end,
    matches=function(key) return Keys.matches('ToggleDevice',key,H.visible('devices')) end,
    valid=Keys.valid,
    ready=function(player)
        -- In a vehicle the key is vanilla's (Z switches the seat).
        if player:getVehicle() or windowOpen(player) then return false end
        return #Menus.devices(player:getPrimaryHandItem())>0
    end,
    tap=function(player)
        local w=player:getPrimaryHandItem()
        if T.toggle(player,w) then playSwitchAnim(player,w) end
    end,
    fill=Menus.fillDevices})
H.register({id='sights',instant=function()
        local layout=rawget(_G,'TWKeyboardLayout')
        return not (layout and layout.isNew())
    end,key=function() return value('SightMenu') end,
    matches=function(key) return Keys.matches('SightMenu',key,H.visible('sights')) end,
    valid=Keys.valid,
    ready=function(player) return R.key(player:getPrimaryHandItem())~=nil end,
    tap=function(player) Sight.cycle(player) end,
    fill=Menus.fillSights})

local function tacticalPlayer()
    if isGamePaused() then return end
    local player=getSpecificPlayer(0)
    if not player or player:isDead() then return end
    local weapon=player:getPrimaryHandItem()
    if not R.visualKey(weapon) or player:getVehicle() or windowOpen(player) then return end
    return player,weapon
end

local function tacticalAction(matches)
    local player,weapon=tacticalPlayer()
    if not player then return end
    if matches('CycleOpticMode') then Sight.cycleMode(player)
    elseif matches('CycleDeviceMode') then
        if T.cycle(player,weapon) then playSwitchAnim(player,weapon) end
    elseif matches('CycleSight') then Sight.cycle(player) end
end

Events.OnKeyPressed.Add(function(key)
    tacticalAction(function(id) return Keys.matches(id,key) end)
    -- A plain device key press is TW/HoldMenu's (the 'devices' menu above).
end)

local function mouseAction(id)
    local index=Keys.mousePressed(id)
    if not index then return false end
    local stance=TWStanceMouse
    if stance and (stance.freeLookButton(index) or stance.actionButton(index)) then return false end
    if index==1 and ISObjectClickHandler then ISObjectClickHandler.rdownObject=nil end
    return true
end

Events.OnTick.Add(function()
    tacticalAction(mouseAction)
end)
return options
