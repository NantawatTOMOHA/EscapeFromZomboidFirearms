-- Consume only our aiming-wheel gesture through the native UI wheel contract.
-- UIManager skips doZoomScroll when onMouseWheel returns true. The global
-- OnMouseWheel notification has no cancellation result and must not be used.
require('ISUI/ISUIElement')
require('ISUI/ISInventoryPane')
require('TW_Tactical')
local Sight=require('TW/SightState')
local R=require('TW/Runtime')
local Combo=require('TW_KeyCombo')
local Keys=require('TW/WeaponKeyOwnership')
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
-- The zoom modifier is held with the mouse wheel; zeroing is a key press. Both are combinations like every
-- binding of the mod: TW_KeyCombo keeps the modifier and matches it with vanilla's rules.
options:addKeyBind('SightZoomModifier',getText('UI_TW_SightZoomModifier'),Keyboard.KEY_LMENU)
options:getOption('SightZoomModifier').twHidden=true
options:addKeyBind('SightZoomWheel',getText('UI_TW_SightZoomWheel'),0)
options:addKeyBind('SightZeroWheel',getText('UI_TW_SightZeroWheel'),0)
options:addSlider('SightZoomSensitivity',getText('UI_TW_SightZoomSensitivity'),.1,3,.1,1)
options:addDescription(getText('UI_TW_SightZoomHelp'))
options:addKeyBind('SightZeroIncrease',getText('UI_TW_SightZeroIncrease'),Keyboard.KEY_PRIOR)
options:addKeyBind('SightZeroDecrease',getText('UI_TW_SightZeroDecrease'),Keyboard.KEY_NEXT)
options:addDescription(getText('UI_TW_SightZeroHelp'))
-- The mouse wheel adjusts reticle brightness with the configured modifiers.
-- TW_KeyCombo uses WHEEL_CODE for wheel bindings. Left Alt + Left Shift
-- is the default brightness chord and does not zoom the scope.
options:addKeyBind('ReticleBrightness',getText('UI_TW_ReticleBrightness'),20000)

local Input=rawget(_G,'TWSightInput') or {}
TWSightInput=Input
local Wheel=ISUIElement:derive('TWSightWheel')

function Input.blocked(player)
    if isGamePaused() or not player or player:isDead() or not player:isLocalPlayer() then return true end
    if GameWindow and GameWindow.isActive and not GameWindow.isActive() then return true end
    if UIManager.getSpeedControls and UIManager.getSpeedControls() and UIManager.getSpeedControls():getCurrentGameSpeed()==0 then return true end
    if getCore():isDoingTextEntry() then return true end
    if MainOptions and MainOptions.setKeybindDialog then return true end
    if ISMouseDrag and ISMouseDrag.dragging then return true end
    if getCell() and getCell():getDrag(0) then return true end
    local radial=getPlayerRadialMenu(0)
    if radial and radial:isReallyVisible() then return true end
    local list=UIManager.getUI()
    for i=0,list:size()-1 do
        local ui=list:get(i)
        local visible
        if ui.isReallyVisible then visible=ui:isReallyVisible() elseif ui.isVisible then visible=ui:isVisible() end
        if (not Input.layer or ui~=Input.layer.javaObject) and visible then
            local t=ui.getTable and ui:getTable()
            if ui.isCapture and ui:isCapture() then return true end
            if t and (t.Type=='ISContextMenu' or t.Type=='TWAssemblyWindow' or t.Type=='TWInspectWindow') then return true end
            if ui.isConsumeMouseEvents and ui:isConsumeMouseEvents() and ui:isMouseOver() then return true end
        end
    end
    return false
end

-- Input.blocked once per frame for the per-frame callers (hip fire in first person, a held grenade, hold breath):
-- the UI list scan cost hundreds of reflective calls each time. The UI does not
-- change inside one frame's updates; key and wheel handlers keep asking Input.blocked itself.
local frame,blockedFrame,blockedPlayer,blockedValue=0
Events.OnTickEvenPaused.Add(function() frame=frame+1 end)
function Input.blockedNow(player)
    -- A drag can begin after another caller cached this frame's UI state.
    if ISMouseDrag and ISMouseDrag.dragging then return true end
    if blockedFrame==frame and blockedPlayer==player then return blockedValue end
    blockedValue=Input.blocked(player)
    blockedFrame,blockedPlayer=frame,player
    return blockedValue
end

function Input.ready(player)
    if not Combo.held('SightZoomWheel') or Input.blocked(player) then return false end
    if not (TWZB and TWZB.aimIntent or player.isAiming)(player) or not R.key(player:getPrimaryHandItem()) then return false end
    local view=Sight.current(player)
    return view and Sight.adjustable(view.channelProfile) or false
end

local function adjustZero(matches)
    local direction=matches('SightZeroIncrease') and 1 or matches('SightZeroDecrease') and -1
    if not direction then return false end
    local player=getSpecificPlayer(0)
    -- Our weapon, or a deployed TW underbarrel launcher (its range: Tarkov SightingRange).
    if Input.blocked(player) or not Sight.held(player) then return false end
    return Sight.adjustZero(player,direction)
end

function Input.key(key)
    return adjustZero(function(id) return Keys.matches(id,key) end)
end

local function mouseZero(id)
    local index=Keys.mousePressed(id)
    if not index then return false end
    local stance=TWStanceMouse
    return not stance or not (stance.freeLookButton(index) or stance.actionButton(index))
end

local function newLayout()
    local layout=rawget(_G,'TWKeyboardLayout')
    return layout and layout.isNew()
end

local function wheelRoute()
    if Combo.wheelHeld('ReticleBrightness') then return 'brightness' end
    if Combo.wheelHeld('SightZeroWheel') then return 'zero' end
    if Combo.wheelHeld('SightZoomWheel') then return 'zoom' end
    if Combo.held('SightZoomWheel') then return 'heldZoom' end
end

local shiftAt,shiftUsed
local function physicalShift()
    local down=isKeyDown(Keyboard.KEY_LSHIFT)
    if not down then shiftAt,shiftUsed=nil,nil
    elseif not shiftAt then shiftAt=getTimestampMs() end
    return down
end

local function useShift()
    if physicalShift() then shiftUsed=true end
end

-- A short grace period lets the same physical Shift start a wheel or key
-- chord. After a chord it cannot also hold breath until the next Shift press.
function Input.leftShiftBreath()
    if not physicalShift() then return false end
    local _,ctrl,alt=Combo.modifiers()
    return not (shiftUsed or ctrl or alt) and getTimestampMs()-shiftAt>=150
end

function Wheel:onMouseWheel(delta)
    local player=getSpecificPlayer(0)
    if not delta or delta==0 or Input.blocked(player) then return false end
    local route=wheelRoute()
    if not route then return false end
    local aiming=(TWZB and TWZB.aimIntent or player.isAiming)(player)
    local new=newLayout()
    if not aiming and (new or route~='brightness') then return false end
    local view=Sight.current(player)
    if not view then return false end

    local apply
    if route=='brightness' then
        if Sight.brightnessAdjustable(view) then apply=Sight.adjustBrightness
        elseif not new and Input.ready(player) then route='heldZoom' end
    elseif route=='zero' and view.zeroDistances and #view.zeroDistances>1 then
        apply=Sight.adjustZero
    end
    local zoom=route=='zoom' or route=='heldZoom'
    if zoom and Sight.adjustable(view.channelProfile) then apply=Sight.wheel end
    if not apply then return false end

    -- PZ UI direction: negative is wheel up. Coalesced notches keep one step per notch.
    local sensitivity=zoom and options:getOption('SightZoomSensitivity'):getValue()
    local direction=delta<0 and 1 or -1
    useShift()
    for _=1,math.max(1,math.floor(math.abs(delta))) do apply(player,direction,sensitivity) end
    return true
end
function Wheel:onMouseDown() return false end
function Wheel:onMouseUp() return false end
function Wheel:onRightMouseDown() return false end
function Wheel:onRightMouseUp() return false end
function Wheel:onMouseMove() return false end
function Wheel:render() end
function Wheel:prerender() end

local lastLayerW,lastLayerH,lastLayerVisible
function Input.start()
    -- B42's floor-drop path tests every native UIElement:isPointOver, even when
    -- consumeMouseEvents is false. Hide only our wheel layer before the real
    -- inventory update handles a released drag; this also covers a press and
    -- release between OnTick callbacks. Native item movement remains unchanged.
    if not Input.inventoryUpdate then
        Input.inventoryUpdate=ISInventoryPane.update
        ISInventoryPane.update=function(self,...)
            if Input.layer and ISMouseDrag and ISMouseDrag.dragging then
                Input.layer:setVisible(false)
                lastLayerVisible=false
            end
            return Input.inventoryUpdate(self,...)
        end
    end
    if Input.layer then Input.layer:removeFromUIManager() end
    local layer=Wheel:new(0,0,getCore():getScreenWidth(),getCore():getScreenHeight())
    layer:initialise();layer:instantiate()
    layer.javaObject:setConsumeMouseEvents(false)
    layer:setVisible(false)
    layer:addToUIManager();layer:backMost()
    Input.layer=layer
    lastLayerW,lastLayerH,lastLayerVisible=nil,nil,false
    Input.lastTime=nil
end

-- B42's Sprint and Run keys cancel latched aim. They also serve as the default sight gesture modifiers.
-- AimGestureInput keeps aim latched while a sight gesture is held. It reads the keys live and
-- receives the current bindings when they change. A zero key or absent row means unbound.
local pushed,pushTicks=nil,0
local wheelOptions={'ReticleBrightness','SightZeroWheel','SightZoomWheel'}
function Input.pushGestureKeys(now)
    -- A binding changes in the options screen: once a second is soon enough, and the option scan stays off each tick.
    pushTicks=pushTicks-1
    if pushTicks>0 and not now then return end
    pushTicks=60
    local z=rawget(_G,'TWZB')
    local f=z and (z.aimGestureRows or z.aimGestureKeys)
    if not f then return end
    local zoom=Combo.option('SightZoomWheel')
    local key=zoom and tonumber(zoom.key or (zoom.getValue and zoom:getValue())) or 0
    if Combo.isWheel(key) then key=0 end
    local row=Combo.option('ReticleBrightness')
    local wheel=row and Combo.isWheel(row.key or (row.getValue and row:getValue()))
    local shift,ctrl,alt=wheel and row.shift==true,wheel and row.ctrl==true,wheel and row.alt==true
    local masks,leftShiftBreath=0,false
    if z.aimGestureRows then
        local seen={}
        for _,id in ipairs(wheelOptions) do
            local option=Combo.option(id)
            if option and Combo.isWheel(option.key or (option.getValue and option:getValue())) then
                local mask=(option.shift and 1 or 0)+(option.ctrl and 2 or 0)+(option.alt and 4 or 0)
                if mask>0 and not seen[mask] then seen[mask]=true;masks=masks+2^mask end
            end
        end
        local breath=Combo.option('HoldBreath')
        leftShiftBreath=breath and breath.key==Keyboard.KEY_LSHIFT and not (breath.shift or breath.ctrl or breath.alt) or false
    end
    local text=key..':'..masks..':'..tostring(leftShiftBreath)..tostring(shift)..tostring(ctrl)..tostring(alt)
    if text==pushed then return end
    local ok
    if z.aimGestureRows then ok=pcall(f,key,masks,leftShiftBreath)
    else ok=pcall(f,key,shift==true,ctrl==true,alt==true) end
    if ok then pushed=text end
end

function Input.update()
    Input.pushGestureKeys()
    if shiftAt then physicalShift() end
    local player=getSpecificPlayer(0)
    local now=getTimestampMs()
    local seconds=Input.lastTime and math.min(.1,math.max(0,(now-Input.lastTime)/1000)) or 0
    Input.lastTime=now
    if isGamePaused() then
        if Input.layer and lastLayerVisible~=false then
            Input.layer:setVisible(false);lastLayerVisible=false
        end
        return
    end
    local held=player~=nil and not player:isDead() and (Sight.held(player) or R.key(player:getPrimaryHandItem())~=nil)
    if held then
        if (TWZB and TWZB.aimIntent or player.isAiming)(player) then Sight.advance(player,seconds) end
        Sight.flush(player)
        Sight.applyZero(player,Sight.current(player))
    else
        if player and Sight.pending and Sight.pending[player] and #Sight.pending[player]>0 then Sight.flush(player) end
        if player and Sight.vtbSeen and Sight.vtbSeen[player]~=nil then Sight.applyZero(player,nil) end
    end
    if not Input.layer then return end
    local core=getCore()
    local sw,sh=core:getScreenWidth(),core:getScreenHeight()
    if sw~=lastLayerW or sh~=lastLayerH then
        Input.layer:setWidth(sw);Input.layer:setHeight(sh)
        lastLayerW,lastLayerH=sw,sh
    end
    Input.refresh(player,held)
end

-- The layer is up only while a wheel gesture of the mod is held with a weapon of the mod: the zoom modifier (the
-- gesture still asks for ADS, Input.ready) or the brightness modifiers (which also work before the sight is
-- raised). Without a modifier onMouseWheel returns false anyway. A visible full-screen layer is "the cursor over
-- the UI" to every isMouseOver test - B42's UIElement.isPointOver ignores consumeMouseEvents: OldPoint 0.6.153 hid
-- its overhead aim marker and crosshair whenever our weapon was in hand, and the
-- floor drop needed its own exception. A key press refreshes it at once, so the first notch after
-- the modifier is not lost to the hotbar or the camera.
function Input.refresh(player,knownHeld)
    if not Input.layer then return end
    player=player or getSpecificPlayer(0)
    local held=knownHeld
    if held==nil then
        held=player~=nil and not player:isDead() and (Sight.held(player) or R.key(player:getPrimaryHandItem())~=nil)
    end
    local gesture=held and wheelRoute()~=nil
    if gesture and newLayout() then gesture=(TWZB and TWZB.aimIntent or player.isAiming)(player) end
    local want=gesture==true and not (ISMouseDrag and ISMouseDrag.dragging)
    if want~=lastLayerVisible then
        Input.layer:setVisible(want)
        lastLayerVisible=want
    end
end

Events.OnGameStart.Add(Input.start)
Events.OnTick.Add(function() adjustZero(mouseZero) end)
Events.OnTickEvenPaused.Add(Input.update)
Events.OnKeyPressed.Add(function(key)
    Input.key(key)
    if key==Keyboard.KEY_LSHIFT then shiftAt,shiftUsed=nil,nil end
    Input.refresh()
end)
if Events.OnKeyStartPressed then
    Events.OnKeyStartPressed.Add(function(key)
        if key==Keyboard.KEY_LSHIFT then physicalShift() end
        if isKeyDown(Keyboard.KEY_LSHIFT) and Keys.matches('CheckChamber',key) then useShift() end
        Input.pushGestureKeys(true)
        Input.refresh()
    end)
end
return Input
