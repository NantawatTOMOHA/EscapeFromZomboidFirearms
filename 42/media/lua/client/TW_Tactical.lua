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

H.register({id='devices',key=function() return value('ToggleDevice') end,
    matches=function(key) return Keys.matches('ToggleDevice',key,H.visible('devices')) end,
    valid=Keys.valid,
    ready=function(player)
        -- In a vehicle the key is vanilla's (Z switches the seat).
        if player:getVehicle() or windowOpen(player) then return false end
        return #Menus.devices(player:getPrimaryHandItem())>0
    end,
    tap=function(player) T.toggle(player,player:getPrimaryHandItem()) end,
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

Events.OnKeyPressed.Add(function(key)
    local player,weapon=tacticalPlayer()
    if not player then return end
    -- Legacy Z aliases, where applicable, are owned as the same actions.
    if Keys.matches('CycleOpticMode',key) then Sight.cycleMode(player)
    elseif Keys.matches('CycleDeviceMode',key) then T.cycle(player,weapon)
    elseif Keys.matches('CycleSight',key) then Sight.cycle(player)
    end
    -- A plain device key press is TW/HoldMenu's (the 'devices' menu above).
end)

Events.OnTick.Add(function()
    local index=Keys.mousePressed('CycleSight')
    if not index then return end
    local stance=TWStanceMouse
    if stance and (stance.freeLookButton(index) or stance.actionButton(index)) then return end
    local player=tacticalPlayer()
    if not player then return end
    Sight.cycle(player)
    if index==1 and ISObjectClickHandler then
        -- The world click handler opens its menu on release when the press picked the same object.
        ISObjectClickHandler.rdownObject=nil
    end
end)
return options
