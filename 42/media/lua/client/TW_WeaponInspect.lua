require('TW_Tactical')
local M=require('TW_FireModeSwitch')
local H=require('TW/HoldMenu')
local Keys=require('TW/WeaponKeyOwnership')
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
-- These are the fallback rows for existing profiles. TW_KeyboardLayout supplies
-- the new defaults and preserves saved bindings, including an empty fire-mode key.
options:addKeyBind('WeaponInspect',getText('UI_TW_WeaponInspect'),Keyboard.KEY_PERIOD)
options:addKeyBind('CheckChamber',getText('UI_TW_CheckChamber'),Keyboard.KEY_SLASH)
options:addKeyBind('MagazineCheck',getText('UI_TW_MagazineCheck'),Keyboard.KEY_COMMA)
options:addKeyBind('FireModeSwitch',getText('UI_TW_FireModeSwitch'),0)
options:addKeyBind('FireModeCheck',getText('UI_TW_FireModeCheck'),0)
options:addDescription(getText('UI_TW_WeaponUtilityHelp'))

H.register({id='firemode',key=function()return options:getOption('FireModeSwitch'):getValue() end,
    matches=function(key)return Keys.matches('FireModeSwitch',key) end,
    valid=Keys.valid,
    ready=function(player)return player:getPrimaryHandItem()~=nil end,
    tap=M.switch,hold=M.checkMode})

function M.key(key)
    local player=getSpecificPlayer(0)
    if not H.free(player) then return end
    local gun=player:getPrimaryHandItem()
    if Keys.matches('WeaponInspect',key) then M.request(player,gun,'Inspect')
    elseif Keys.matches('CheckChamber',key) then M.request(player,gun,'Chamber')
    -- Empty hands or a non-firearm: the reload radial's own functions reject it (they did
    -- not, and the magazine-check key threw "isContainsClip of non-table: null").
    elseif Keys.matches('MagazineCheck',key) then if gun then require('TW_ReloadRadial').checkMagazine(player,gun) end
    elseif Keys.matches('FireModeCheck',key) then M.checkMode(player) end
end
Events.OnKeyPressed.Add(M.key)

local function ownsChord(key)
    return Keys.claims('WeaponInspect',key) or Keys.claims('MountWeapon',key)
end

Events.OnKeyStartPressed.Add(function(key)
    local bridge=rawget(_G,'TWZB')
    if not (bridge and bridge.weaponChordClaim and ownsChord(key)) then return end
    local player=getSpecificPlayer(0)
    if not player or player:getJoypadBind()~=-1 then return end
    local core=getCore()
    local function same(binding) return core:getKey(binding)==key or core:getAltKey(binding)==key end
    local reload,rack=same(KeybindId.RELOAD_WEAPON),same(KeybindId.RACK_FIREARM)
    if reload or rack then bridge.weaponChordClaim(player,key,reload,rack) end
end)

-- The vanilla reload radial has its own Lua key path in addition to the
-- native quick action. Its release must respect the same frozen press.
Events.OnGameStart.Add(function()
    require('ISUI/ISFirearmRadialMenu')
    local radial=ISFirearmRadialMenu
    if radial.twWeaponChordCheck then return end
    local check=radial.checkKey
    radial.twWeaponChordCheck=check
    radial.checkKey=function(key,...)
        if ownsChord(key) then return false end
        return check(key,...)
    end
end)

Events.OnPlayerUpdate.Add(function(player)
    local action=M.active[player]
    if not action or action.utility=='Switch' then return end
    local attack=player:getJoypadBind()~=-1 and player:isAttackButtonDown()
    if isMouseButtonDown(0) or attack then action:forceStop() end
end)
return M
