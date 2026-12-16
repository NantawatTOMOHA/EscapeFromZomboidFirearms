-- Knox's hidden-count menu checks the magazine's current round only. Use
-- Gunworks' calibre family and keep Knox's transfer and timed-action routes.
local Ammo=require('WeaponSystems/Utils/Ammo')
local Bulk=require('TW_BulkMagazineReload')

local function carriedKind(player,magazine)
    local family=Ammo.GetFamilyForItem(magazine)
    local inventory=player:getInventory()
    for _,kind in ipairs(family and Ammo.GetOrderedBulletTypesForFamily(player,family) or {}) do
        if inventory:getItemCountRecurse(kind)>0 then return kind end
    end
end

local function install()
    local load,known=KnoxLoad,KnoxMagKnown
    local menu=ISInventoryPaneContextMenu
    if not (load and known and menu and load.roundFor and load.queueLoad
        and load.toMain and load.bringRounds and menu.doMagazineMenu) then return end
    if load.twMagazineCompat then return end
    load.twMagazineCompat=true

    -- B42 sends the fields named by the outermost constructor's parameters.
    -- Knox forwards the Gunworks fields in varargs, which the server never sees.
    local new=ISLoadBulletsInMagazine.new
    function ISLoadBulletsInMagazine:new(character,magazine,ammoCount,ammoLimit,ammoTypeOverride,...)
        return new(self,character,magazine,ammoCount,ammoLimit,ammoTypeOverride,...)
    end

    if ISInsertMagazine and ISInsertMagazine.new then
        local insert=ISInsertMagazine.new
        function ISInsertMagazine:new(character,gun,magazine,gunworksReloadAiming,...)
            return insert(self,character,gun,magazine,gunworksReloadAiming,...)
        end
    end

    local roundFor=load.roundFor
    function load.roundFor(player,magazine)
        local kind=roundFor(player,magazine)
        if Bulk.ours(magazine) and (not kind or player:getInventory():getItemCountRecurse(kind)==0) then
            return carriedKind(player,magazine) or kind
        end
        return kind
    end

    local queueLoad=load.queueLoad
    function load.queueLoad(player,magazine,count,kind)
        if kind and Bulk.ours(magazine)
            and Ammo.FindBulletIndexInFamily(Ammo.GetFamilyForItem(magazine),kind) then
            ISTimedActionQueue.add(ISLoadBulletsInMagazine:new(player,magazine,count,count,kind))
            return
        end
        return queueLoad(player,magazine,count,kind)
    end

    local function loadFromMenu(player,magazine)
        local kind=load.roundFor(player,magazine)
        if not kind then return end
        local current,capacity=magazine:getCurrentAmmoCount(),magazine:getMaxAmmo()
        -- Knox lets a player try one round in a full magazine they have not checked.
        local blind=current>=capacity and not known.is(magazine)
        if not blind and current>=capacity then return end
        if player:getInventory():getItemCountRecurse(kind)<=0 then return end
        load.toMain(player,magazine)
        local count=load.bringRounds(player,kind,blind and 0 or current,blind and 1 or capacity)
        if count>0 then load.queueLoad(player,magazine,count,kind) end
    end

    local doMagazineMenu=menu.doMagazineMenu
    function menu.doMagazineMenu(player,magazine,context)
        doMagazineMenu(player,magazine,context)
        if not known.hide or not Bulk.ours(magazine) then return end
        local kind=load.roundFor(player,magazine)
        local enum=magazine:getAmmoType()
        if not kind or (enum and kind==enum:getItemKey())
            or player:getInventory():getItemCountRecurse(kind)==0 then return end
        local option=context:getOptionFromName(getText('IGUI_Knox_RMenu_LoadMagazine'))
            or context:getOptionFromName(getText('ContextMenu_NoBullets',0))
        if option then
            option.name=getText('IGUI_Knox_RMenu_LoadMagazine')
            option.target,option.onSelect=player,loadFromMenu
            option.param1,option.param2=magazine,nil
            option.notAvailable=false
        end
    end
end

Events.OnGameStart.Add(install)
