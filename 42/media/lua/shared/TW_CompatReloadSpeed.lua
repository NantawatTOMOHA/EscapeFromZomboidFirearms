-- B42's magazine-fast gear can enter a loose-round strap branch with no AMMO_STRAP.
-- Keep the installed speed chain, including fixes in newer games and other mods.
require('TimedActions/ISReloadWeaponAction')
local M={}

local function pack(...)
    return {n=select('#',...),...}
end

local function missingStrapError(err)
    local text=tostring(err)
    -- Kahlua's error, followed by the equivalent Lua 5.1 error used by the offline gate.
    return (text:find('getClothingItemName',1,true) and text:find('non-table: null',1,true))
        or (text:find("local 'strap'",1,true) and text:find('nil value',1,true))
end

local function vulnerable(character)
    if not ItemBodyLocation or not ItemTag or not AmmoType or not Perks or not MoodleType then return false end
    local shells,bullets,magazines=ItemTag.RELOAD_FAST_SHELLS,ItemTag.RELOAD_FAST_BULLETS,ItemTag.RELOAD_FAST_MAGAZINES
    if not ItemBodyLocation.AMMO_STRAP or not shells or not bullets or not magazines
        or not AmmoType.SHOTGUN_SHELLS or not Perks.Reloading or not MoodleType.PANIC then return false end
    if not character or not character.getPrimaryHandItem or not character.getWornItem
        or not character.hasEquippedTag or not character.hasWornTag or not character.getPerkLevel
        or not character.getMoodles or not character.getVehicle or not character.setVariable then return false end
    local gun=character:getPrimaryHandItem()
    if not gun or not gun.getAmmoType or not gun.getMagazineType
        or character:getWornItem(ItemBodyLocation.AMMO_STRAP) then return false end
    local shell=gun:getAmmoType()==AmmoType.SHOTGUN_SHELLS
    if not shell and gun:getMagazineType() then return false end
    local moodles,vehicle=character:getMoodles(),character:getVehicle()
    if not moodles or not moodles.getMoodleLevel or (vehicle and not vehicle.getDriver) then return false end
    local fast=character:hasEquippedTag(shells) or character:hasEquippedTag(bullets) or character:hasEquippedTag(magazines)
    if not fast and not character:hasWornTag(magazines) then return false end
    local tag=shell and shells or bullets
    return not character:hasEquippedTag(tag) and not character:hasWornTag(tag)
end

function M.install()
    local class=ISReloadWeaponAction
    if not class or class.twMissingAmmoStrap then return end
    local prior=class.setReloadSpeed
    if type(prior)~='function' then return end
    class.twMissingAmmoStrap=true
    local warned=false
    class.setReloadSpeed=function(character,rack,...)
        -- A future enum/userdata API may reject the capability query itself. Delegate unchanged.
        local checked,risk=pcall(vulnerable,character)
        if not checked or not risk then return prior(character,rack,...) end
        local result=pack(pcall(prior,character,rack,...))
        if result[1] then return unpack(result,2,result.n) end
        local rechecked,stillRisk=pcall(vulnerable,character)
        if not missingStrapError(result[2]) or not rechecked or not stillRisk then error(result[2],0) end
        -- The failing branch reached the strap-name test only after all applicable tag bonuses
        -- were false. With no strap there is no 15% bonus; the remaining B42 formula is unchanged.
        -- A prior wrapper's code AFTER its failing delegate cannot resume. Do not retry its side
        -- effects, substitute a character proxy, or silently replace that wrapper at game boot.
        local speed=0.8
        if rack then
            speed=speed+character:getPerkLevel(Perks.Reloading)*0.04
        else
            speed=speed+character:getPerkLevel(Perks.Reloading)*0.10
            speed=speed-character:getMoodles():getMoodleLevel(MoodleType.PANIC)*0.05
        end
        local vehicle=character:getVehicle()
        if vehicle and vehicle:getDriver()==character then speed=speed*0.8 end
        character:setVariable('ReloadSpeed',speed)
        if not warned then
            warned=true
            print('[TW-ReloadSpeed] Recovered missing AMMO_STRAP; callbacks after the failed speed call cannot resume.')
        end
    end
end

Events.OnGameBoot.Add(M.install)
return M
