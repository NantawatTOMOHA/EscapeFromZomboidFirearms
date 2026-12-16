-- Both SP and the MP server execute this file. Spend a disposable tube only
-- after the existing Gunworks projectile spawn succeeds. Keep the HandWeapon
-- equipped through the complete native attack callback and launch animation:
-- the native tracer lookup reads player:getAttackingWeapon() during the swing
-- callback, and swapping immediately on the next tick aborts the launch clip.
local L=require('TW/Launchers')
local installed=false
local pending={}
local SPEND_MAX_MS=800
local function launchActive(row,now)
    local p,w=row.player,row.weapon
    if not (p and w) then return false end
    if p.isDead and p:isDead() then return false end
    if p:getPrimaryHandItem()~=w then return false end
    if row.at and now-row.at>=SPEND_MAX_MS then return false end
    return p.getVariableBoolean and p:getVariableBoolean('AttackAnim')==true
end
local function finishPending()
    if isClient() then return end
    if #pending==0 then return end
    local now=getTimestampMs and getTimestampMs() or 0
    local ready=pending
    pending={}
    for _,row in ipairs(ready) do
        if launchActive(row,now) then
            pending[#pending+1]=row
        else
            -- This runs after the attack callback (and launch animation) finishes,
            -- in SP and on the server. L.spend keeps a newly equipped item untouched
            -- and uses the old tube's current container; only the authoritative side
            -- replaces inventory.
            L.spend(row.player,row.weapon)
        end
    end
end
Events.OnTick.Add(finishPending)
local function install()
    if installed or not L.config.enabled or not L.config.disposable then return end
    require('ExplosivesSystems/Server')
    local E=require('ExplosivesSystems/Physics')
    local spawn=E.doSpawnOrdnance
    E.doSpawnOrdnance=function(player,source,ox,oy,oz,dx,dy,dz,isAmmo)
        if source~=L.config.disposable.ammo or not isAmmo then
            return spawn(player,source,ox,oy,oz,dx,dy,dz,isAmmo)
        end
        local weapon=player and player:getPrimaryHandItem()
        if not L.isDisposable(weapon) then return end
        local state=weapon:getModData().TWDisposable
        if not state or not state.initialized or state.spent or state.pending then return end
        local before=E.nextOrdnanceId
        local result=spawn(player,source,ox,oy,oz,dx,dy,dz,isAmmo)
        if E.nextOrdnanceId~=before then
            -- Guard duplicate packets and prevent another shot immediately while the
            -- launch animation finishes, without changing the native attacking weapon
            -- or its AmmoType enum inside OnWeaponSwingHitPoint.
            state.pending=true
            weapon:setCurrentAmmoCount(0)
            weapon:setRoundChambered(false)
            pending[#pending+1]={player=player,weapon=weapon,at=getTimestampMs and getTimestampMs() or 0}
        end
        return result
    end
    installed=true
end
Events.OnGameBoot.Add(install)
Events.OnGameStart.Add(install)
