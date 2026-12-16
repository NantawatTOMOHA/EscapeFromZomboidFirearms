-- Gunworks dispatches on the key's release and uses only the physical code.
-- Save the exact EFZ binding and context on press, independent of release order.
if TWWeaponKeyOwnership then return TWWeaponKeyOwnership end
local R=require('TW/Runtime')
local Combo=require('TW_KeyCombo')
local M={}
TWWeaponKeyOwnership=M
local presses={}
local mousePresses={}

local FIRE_MODE='Gunworks_SwitchFirerate'
local gunworksHotkeys={[FIRE_MODE]=true,Gunworks_UnderbarrelUse=true,Gunworks_OpenLoaderUI=true,
    Gunworks_BipodMode=true,Gunworks_BipodPlace=true}
local bindings={'CheckChamber','MagazineCheck','FireModeSwitch','FireModeCheck','WeaponInspect',
    'ToggleDevice','CycleDeviceMode','SightMenu','CycleSight','CycleOpticMode','ReadyToggle',
    'StanceLeave','StanceEnter','StanceToggle','MountWeapon','SightZeroIncrease','SightZeroDecrease'}
local mouseBindings={'CycleSight','CycleOpticMode','CycleDeviceMode','SightZeroIncrease','SightZeroDecrease','StanceToggle'}
local radialOwners={ToggleDevice='devices',SightMenu='sights',ReadyToggle='stance'}
local launcherBindings={ToggleDevice=true,CycleDeviceMode=true,CycleSight=true,CycleOpticMode=true,
    SightZeroIncrease=true,SightZeroDecrease=true}

local function keyOf(option)
    return tonumber(option and (option.key or (option.getValue and option:getValue()))) or 0
end

local function currentPlayer() return getSpecificPlayer(0) end

local function visible(window)
    return window and window.isReallyVisible and window:isReallyVisible()
end

function M.blocked(player,allowRadial)
    if not player or player:isDead() or isGamePaused() then return true end
    local native=rawget(_G,'TWZB')
    if native and native.weaponInputFocused and not native.weaponInputFocused() then return true end
    local core=getCore()
    if core and core.isDoingTextEntry and core:isDoingTextEntry() then return true end
    if MainOptions and (MainOptions.setKeybindDialog or visible(MainOptions.instance)) then return true end
    local chat=ISChat and ISChat.instance and ISChat.instance.textEntry
    if chat and chat:isFocused() then return true end
    local speed=UIManager and UIManager.getSpeedControls and UIManager.getSpeedControls()
    if speed and speed:getCurrentGameSpeed()==0 then return true end
    local cell=getCell and getCell()
    if cell and cell:getDrag(0) then return true end
    local i=player:getPlayerNum()
    local assembly=TWAssemblyWindow and TWAssemblyWindow.instances and TWAssemblyWindow.instances[i]
    if visible(assembly) or (getPlayerContextMenu and visible(getPlayerContextMenu(i))) then return true end
    local craft=ISEntityUI and ISEntityUI.GetWindowInstance and ISEntityUI.GetWindowInstance(i,'HandcraftWindow')
    if visible(craft) then return true end
    return not allowRadial and getPlayerRadialMenu and visible(getPlayerRadialMenu(i)) or false
end

local function matchesOption(option,key,shift,ctrl,alt)
    return keyOf(option)==key and (option.shift==true)==shift
        and (option.ctrl==true)==ctrl and (option.alt==true)==alt
end

local function legacyDevice(key,shift,ctrl,alt)
    if key~=Keyboard.KEY_Z or alt or shift==ctrl then return end
    if TWKeyboardLayout and TWKeyboardLayout.isNew() then return end
    if not matchesOption(Combo.option('ToggleDevice'),key,false,false,false) then return end
    local id=shift and 'CycleDeviceMode' or 'CycleOpticMode'
    if keyOf(Combo.option(id))==0 then return id end
end

local function ownerOnPress(key,isEFZ,isLauncher,choices)
    local shift,ctrl,alt=Combo.modifiers()
    -- A modifier bound as a standalone action is itself the physical key.
    if key==Keyboard.KEY_LSHIFT or key==Keyboard.KEY_RSHIFT then shift=false end
    if key==Keyboard.KEY_LCONTROL or key==Keyboard.KEY_RCONTROL then ctrl=false end
    if key==Keyboard.KEY_LMENU or key==Keyboard.KEY_RMENU then alt=false end
    for _,id in ipairs(choices or bindings) do
        if (isEFZ or (isLauncher and launcherBindings[id])) and matchesOption(Combo.option(id),key,shift,ctrl,alt) then
            return id,shift or ctrl or alt
        end
    end
    if not choices then return legacyDevice(key,shift,ctrl,alt),shift or ctrl or alt end
end

-- Mouse bindings use the mouse press owner even when a mod emits a keyboard event.
function M.mouseOwner(index)
    if not Mouse then return end
    local player=currentPlayer()
    local weapon=player and player:getPrimaryHandItem()
    local isEFZ=R.key(weapon)~=nil
    local isLauncher=not isEFZ and R.visualKey and R.visualKey(weapon)~=nil
    if isEFZ or isLauncher then
        return ownerOnPress(Mouse.BTN_OFFSET+index,isEFZ,isLauncher,mouseBindings)
    end
end

local function mouseHeld(index)
    -- Viewpoint can clear the game-visible button while it is physically held.
    local native=rawget(_G,'TWZB')
    local physical=native and native.weaponMousePhysicalDown
    local down=Mouse.isButtonDown or Mouse.isButtonDownUICheck
    return (physical and physical(index)) or down(index)==true
end

local function mousePress(index)
    if not Mouse then return end
    if not mouseHeld(index) then mousePresses[index]=nil; return end
    local press=mousePresses[index]
    if not press and Mouse.isButtonPressed(index) then
        press={}
        mousePresses[index]=press
        local native=rawget(_G,'TWZB')
        local captured=native and native.weaponMouseCaptured
        if not M.blocked(currentPlayer())
            and ((captured and not captured(index)) or (not captured and Mouse.isButtonDownUICheck(index))) then
            press.action=M.mouseOwner(index)
        end
    end
    return press
end

function M.mouseClaims(id,index)
    local press=mousePress(index)
    return press~=nil and press.action==id
end

function M.mousePressed(id)
    if not Mouse then return end
    local key=keyOf(Combo.option(id))
    if key<Mouse.BTN_OFFSET or key>Mouse.BTN_7 then return end
    local index=key-Mouse.BTN_OFFSET
    local press=mousePress(index)
    if press and press.action==id and not press.used and not M.blocked(currentPlayer()) then
        press.used=true
        return index
    end
end

local function explicitSwitch()
    return keyOf(Combo.option('FireModeSwitch'))~=0
end

local function ownsRadial(action)
    local owner=radialOwners[action]
    local hold=TWHoldMenu
    return owner and hold and hold.visible and hold.visible(owner)
end

local function capture(key)
    local player=currentPlayer()
    local weapon=player and player:getPrimaryHandItem()
    local isEFZ=R.key(weapon)~=nil
    local isLauncher=not isEFZ and R.visualKey and R.visualKey(weapon)~=nil
    local action,modified
    if isEFZ or isLauncher then action,modified=ownerOnPress(key,isEFZ,isLauncher) end
    local ui=M.blocked(player,ownsRadial(action))
    if ui then action=nil end
    local press={player=player,weapon=weapon,action=action,modified=modified,ui=ui,ownMode=isEFZ and explicitSwitch()}
    presses[key]=press
    return press
end

local function rawKeys(key)
    local keyboard=GameKeyboard
    -- B42's raw keyboard cache has 256 slots. Mouse bindings use separate codes.
    if keyboard and keyboard.isKeyDownRaw and keyboard.wasKeyDownRaw and type(key)=='number'
        and key>0 and key<256 then return keyboard end
end

local function releasing(key,press)
    local keyboard=rawKeys(key)
    if keyboard then return keyboard.wasKeyDownRaw(key) and not keyboard.isKeyDownRaw(key) end
    return press~=nil
end

local function activePress(key)
    local press=presses[key]
    if press then return press end
    local keyboard=rawKeys(key)
    -- An EFZ start callback can run before our start callback in the same native event.
    if keyboard and keyboard.isKeyDownRaw(key) and not keyboard.wasKeyDownRaw(key) then
        press=capture(key)
        press.early=true
        return press
    end
end

function M.claims(id,key)
    local press=activePress(key)
    return press~=nil and press.action==id
end

function M.valid(key,allowRadial)
    local press=activePress(key)
    if not press or not press.action or press.cancelled then return false end
    local player=currentPlayer()
    if player~=press.player or player:getPrimaryHandItem()~=press.weapon
        or M.blocked(player,allowRadial and ownsRadial(press.action)) then
        press.cancelled=true
        return false
    end
    return true
end

function M.matches(id,key,allowRadial)
    return M.claims(id,key) and M.valid(key,allowRadial)
end

function M.isPressed(id)
    for key,press in pairs(presses) do
        if press.action==id and not press.released then
            local keyboard=rawKeys(key)
            if not keyboard or keyboard.isKeyDownRaw(key) then return true end
        end
    end
    return false
end

local gunworksWrapper,installedGunworks
local function installGunworks()
    local ok,gunworks=pcall(require,'WeaponSystems/ISUI/GunworksKeybinds')
    local previous=ok and type(gunworks)=='table' and gunworks.GetBoundKey
    if type(previous)~='function' or previous==gunworksWrapper then return end
    gunworksWrapper=function(action,fallback,...)
        local key=previous(action,fallback,...)
        if not gunworksHotkeys[action] or not key or key==0 then return key end
        local press=presses[key]
        if not releasing(key,press) then return key end
        if press and (press.action or press.ui) then return 0 end
        if action==FIRE_MODE then
            local player=currentPlayer()
            local weapon=player and player:getPrimaryHandItem()
            if (press and press.ownMode) or (R.key(weapon) and explicitSwitch()) then return 0 end
        end
        return key
    end
    gunworks.GetBoundKey=gunworksWrapper
    installedGunworks=gunworks
end

local function ownedModifierRelease(key)
    local press=presses[key]
    return press and press.action and press.modified and releasing(key,press)
end

local function delegatedFireModeRelease(key)
    local press=presses[key]
    if not (press and not press.action and not press.ownMode and not press.ui
        and not press.cancelled and R.key(press.weapon) and releasing(key,press)) then return false end
    local player=currentPlayer()
    if player~=press.player or player:isDead() or player:getPrimaryHandItem()~=press.weapon then return false end
    if not installedGunworks or installedGunworks.GetBoundKey(FIRE_MODE,Keyboard.KEY_T)~=key then return false end
    local ok,modes=pcall(require,'WeaponSystems/ISUI/RateOfFire_ISUI')
    return ok and type(modes)=='table' and modes.HasMultipleFiremodes
        and modes.HasMultipleFiremodes(press.weapon)
end

-- Chat also rereads current modifiers on release. A plain T reaches it,
-- unless this press belongs to Gunworks' delegated selector.
local chatWrapper
local function installChat()
    local previous=ISChat and ISChat.onToggleChatBox
    if not previous or previous==chatWrapper then return end
    chatWrapper=function(key,...)
        if ownedModifierRelease(key) or delegatedFireModeRelease(key) then return end
        return previous(key,...)
    end
    ISChat.onToggleChatBox=chatWrapper
    if ISChat.instance then
        Events.OnKeyPressed.Remove(previous)
        Events.OnKeyPressed.Add(chatWrapper)
    end
end

-- Vanilla opens crafting from displayCharacterInfo and closes it from the
-- window's own key callback, both using the modifiers at release.
local craftWrapper
local craftWindow
local function craftRelease(key)
    return ownedModifierRelease(key) and getCore():isKey(KeybindId.CRAFTING_UI,key)
end
local function installCrafting()
    local previous=xpUpdate and xpUpdate.displayCharacterInfo
    if previous and previous~=craftWrapper then
        craftWrapper=function(key,...)
            if not craftRelease(key) then return previous(key,...) end
        end
        xpUpdate.displayCharacterInfo=craftWrapper
        Events.OnKeyPressed.Remove(previous)
        Events.OnKeyPressed.Add(craftWrapper)
    end
    local window=ISHandcraftWindow
    if window and window.onKeyRelease and window.isKeyConsumed and window~=craftWindow then
        craftWindow=window
        local release=window.onKeyRelease
        local consumed=window.isKeyConsumed
        function window:onKeyRelease(key,...)
            if not craftRelease(key) then return release(self,key,...) end
        end
        function window:isKeyConsumed(key,...)
            if not craftRelease(key) then return consumed(self,key,...) end
            return false
        end
    end
end
installGunworks()
installChat()
installCrafting()
Events.OnGameStart.Add(installGunworks)
Events.OnGameStart.Add(installChat)
Events.OnGameStart.Add(installCrafting)

Events.OnKeyStartPressed.Add(function(key)
    if not key or key<=0 or (Mouse and key>=Mouse.BTN_OFFSET) then return end
    local press=presses[key]
    if press and press.early then press.early=nil else capture(key) end
end)
Events.OnKeyPressed.Add(function(key)
    local press=presses[key]
    if press then press.released=true end
end)
Events.OnEquipPrimary.Add(function(player,weapon)
    for _,press in pairs(presses) do
        if press.player==player and press.weapon~=weapon then press.cancelled=true end
    end
end)

-- PZ updates GameKeyboard before OnTickEvenPaused. Keep the entry until the
-- release reached every Lua handler, and drop releases a text field consumed.
local tick=Events.OnTickEvenPaused or Events.OnTick
tick.Add(function()
    for index in pairs(mousePresses) do
        if not mouseHeld(index) then mousePresses[index]=nil end
    end
    for key,press in pairs(presses) do
        local keyboard=rawKeys(key)
        if press.released or (keyboard and not keyboard.isKeyDownRaw(key)) then
            presses[key]=nil
        else
            if M.blocked(press.player,ownsRadial(press.action)) then
                press.cancelled=true
                press.ui=true
            end
        end
    end
end)

return M
