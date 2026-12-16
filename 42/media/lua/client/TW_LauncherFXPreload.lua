-- Lazily request the sixteen short-lived explosion effect models on first launcher or grenade equip/use.
-- Avoids eager world-load stall and VRAM upload when no explosive item is used.
local config=require('TW/Data/Launchers')
if isServer() or not config.enabled then return end

local okFlight,Flight=pcall(require,'TW/Data/GrenadeFlight')
local okHand,Hand=pcall(require,'TW/Data/HandGrenades')

local triggerTypes={}
for _,row in ipairs(config.underbarrels or {}) do
    if row.weapon then triggerTypes[row.weapon]=true end
end
if config.disposable and config.disposable.weapon then
    triggerTypes[config.disposable.weapon]=true
end
if okFlight and type(Flight)=='table' and type(Flight.launchers)=='table' then
    for full in pairs(Flight.launchers) do triggerTypes[full]=true end
end
if okHand and type(Hand)=='table' and type(Hand.byFull)=='table' then
    for full in pairs(Hand.byFull) do triggerTypes[full]=true end
elseif okHand and type(Hand)=='table' and type(Hand.items)=='table' then
    for _,row in pairs(Hand.items) do if row.full then triggerTypes[row.full]=true end end
end

local P={loaded=false}
TWLauncherFXPreload=P

function P.ensure()
    if P.loaded then return true end
    for frame=0,15 do
        loadStaticZomboidModel('TW_FXPreload_'..frame,'TW/explosion','TW/fx/frame_'..frame)
    end
    local fx=rawget(_G,'ExplosionFx')
    if fx and fx.readyImages then pcall(fx.readyImages) end
    P.loaded=true
    return true
end

local function onEquip(player,item)
    if P.loaded or not item or not player or not instanceof(player,'IsoPlayer') or not player:isLocalPlayer() then return end
    local full=item.getFullType and item:getFullType()
    if full and triggerTypes[full] then P.ensure() end
end

if Events.OnEquipPrimary then Events.OnEquipPrimary.Add(onEquip) end
if Events.OnEquipSecondary then Events.OnEquipSecondary.Add(onEquip) end
return P
