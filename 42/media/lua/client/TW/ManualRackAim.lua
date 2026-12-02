-- Only the current rack of the held manual-cycle firearm can keep ADS.
local R=require('TW/Runtime')
local Manual=require('TW/Data/ManualActions')
local M={}

function M.active(player,gun)
    local q=ISTimedActionQueue and ISTimedActionQueue.queues and ISTimedActionQueue.queues[player]
    local action=q and q.queue and q.queue[1]
    if not (gun and action and action.Type=='ISRackFirearm' and action.gun==gun) then return false end
    local data=Manual.weapons[R.key(gun)]
    if not (data and data.rack and gun:haveChamber() and gun:isRackAfterShoot()) then return false end
    local z=rawget(_G,'TWZB')
    return not (data.close and z and z.isBreakopenReloadOpen and z.isBreakopenReloadOpen(gun))
end

return M
