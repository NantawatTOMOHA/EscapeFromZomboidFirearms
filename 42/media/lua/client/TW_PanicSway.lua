-- The local shooter's one frame of visible and physical aim; no random spread.
require('TW_Tactical')
local R=require('TW/Runtime')
local MountEffects=require('TW/MountEffects')
local M={errors=0,active={}}
TWPanicSway=M
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local optPanic=options:addTickBox('PanicSway',getText('UI_TW_PanicSway'),true,getText('UI_TW_PanicSway_tooltip'))
local drift=options:addSlider('PanicSwayStrength',getText('UI_TW_PanicSwayStrength'),0,100,1,100)
local tremor=options:addSlider('PanicTremorPercent',getText('UI_TW_PanicTremorPercent'),0,100,1,100)
function M.snapshot(p)
    local api=rawget(_G,'PanicSway')
    return api and api.snapshot and api.snapshot(p) or {yaw=0,pitch=0,multiplier=0,stress=0,panic=0}
end
local function update(p)
    local api=rawget(_G,'PanicSway')
    if not (api and api.update and p and p:isLocalPlayer()) then return end
    local gun=p:getPrimaryHandItem()
    local enabledOpt=(optPanic or options:getOption('PanicSway'))
    local on=(enabledOpt~=nil and enabledOpt:getValue()==true) and not p:isDead() and R.isWeapon(gun)
    if not on then
        if not M.active[p] then return end
    else
        M.active[p]=true
    end
    local mult=on and MountEffects and MountEffects.panicSwayMultiplier and MountEffects.panicSwayMultiplier(p,gun) or 1
    local moods=p:getMoodles()
    local stress=moods:getMoodleLevel(MoodleType.STRESS)
    local panic=moods:getMoodleLevel(MoodleType.PANIC)
    local dt=getGameTime():getRealworldSecondsSinceLastUpdate()
    if api.updateHands then
        api.updateHands(p,stress,panic,mult,on,dt,drift:getValue(),tremor:getValue())
    else
        api.update(p,stress,panic,drift:getValue()/100*mult,on,dt)
    end
    if not on and api.snapshot then
        local snap=api.snapshot(p)
        if snap and math.abs(snap.yaw or 0)<1e-6 and math.abs(snap.pitch or 0)<1e-6 and (snap.multiplier or 0)<1e-6 then
            M.active[p]=nil
        end
    end
end
Events.OnPlayerUpdate.Add(function(p)
    local ok,why=pcall(update,p)
    if not ok then
        M.errors=M.errors+1
        local api=rawget(_G,'PanicSway');if api and api.off then api.off(p) end
        M.active[p]=nil
        if M.lastError~=tostring(why) then M.lastError=tostring(why);print('[TW-PANIC-SWAY] off '..M.lastError) end
    end
end)
local function reset() M.active={}; local api=rawget(_G,'PanicSway');if api and api.reset then api.reset() end end
Events.OnGameStart.Add(reset)
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(reset) end
return M
