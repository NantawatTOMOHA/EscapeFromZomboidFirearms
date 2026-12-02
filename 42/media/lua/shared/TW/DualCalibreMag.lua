-- Dual-calibre empty magazine shell switcher: swaps an empty magazine shell between its
-- two compatible calibres (5.56x45 <-> .300 BLK, 7.62x39 <-> .366 TKM, 6.8x51 <-> 7.62x51)
-- while preserving condition, custom name, favorite status and non-ammo ModData.
local LD=require('TW/Data/Loot')
local M={}

local function fullTypeOf(itemOrType)
    if type(itemOrType)=='string' then return itemOrType end
    if itemOrType and itemOrType.getFullType then return itemOrType:getFullType() end
    return nil
end

local function copyValue(value,seen)
    if type(value)~='table' then return value end
    seen=seen or {}
    if seen[value] then return seen[value] end
    local out={}
    seen[value]=out
    for k,v in pairs(value) do out[k]=copyValue(v,seen) end
    return out
end

-- Calibre-specific and weapon-slot keys must not carry over onto the partner magazine shell.
local SKIP_MODDATA={
    AmmoList=true,
    ActiveAmmoProfile=true,
    MagazineType=true,
    TWPath=true,
}

function M.info(itemOrType)
    local map=LD.dualCalibreMags
    if not map then return nil end
    local ft=fullTypeOf(itemOrType)
    return ft and map[ft] or nil
end

function M.partner(fullType)
    local row=M.info(fullType)
    if not row or type(row.partner)~='string' then return nil end
    return row.partner,row
end

function M.canSwitch(item)
    if not item or not item.getFullType then return false,'invalidItem' end
    local row=M.info(item)
    if not row or type(row.partner)~='string' then return false,'notDualCalibre' end
    local md=item.getModData and item:getModData() or nil
    if md and md.TWPath then return false,'installed' end
    if not item.getCurrentAmmoCount or item:getCurrentAmmoCount()~=0 then return false,'notEmpty' end
    if md and type(md.AmmoList)=='table' and #md.AmmoList>0 then return false,'notEmpty' end
    return true,row
end

function M.copyState(source,target)
    if source.getCondition and target.setCondition then
        local cond=source:getCondition()
        local maxCond=target.getConditionMax and target:getConditionMax()
        if maxCond and cond>maxCond then cond=maxCond end
        target:setCondition(cond)
    end
    if target.copyConditionStatesFrom then
        target:copyConditionStatesFrom(source)
    end
    if target.copyTimesRepairedFrom then
        target:copyTimesRepairedFrom(source)
    elseif source.getTimesRepaired and target.setTimesRepaired then
        target:setTimesRepaired(source:getTimesRepaired())
    end
    if source.isFavorite and target.setFavorite then
        target:setFavorite(source:isFavorite())
    end
    if source.isCustomName and source:isCustomName() and target.setName then
        local name=source.getDisplayName and source:getDisplayName() or source:getName()
        target:setName(name)
        if target.setCustomName then target:setCustomName(true) end
    end
    local srcMd=source.getModData and source:getModData()
    local dstMd=target.getModData and target:getModData()
    if type(srcMd)=='table' and type(dstMd)=='table' then
        for k,v in pairs(srcMd) do
            if not SKIP_MODDATA[k] then dstMd[k]=copyValue(v) end
        end
        dstMd.AmmoList=nil
        dstMd.ActiveAmmoProfile=nil
    end
    if target.setCurrentAmmoCount then target:setCurrentAmmoCount(0) end
    return target
end

function M.performSwitch(container,item)
    local ok,row=M.canSwitch(item)
    if not ok then return nil,row end
    container=container or (item.getContainer and item:getContainer())
    if not container or not container.contains or not container:contains(item) then
        return nil,'notInContainer'
    end
    if container.isRemoveItemAllowed and not container:isRemoveItemAllowed(item) then
        return nil,'notAllowed'
    end
    local partner=instanceItem(row.partner)
    if not partner then return nil,'missingPartner' end
    M.copyState(item,partner)
    if container.isItemAllowed and not container:isItemAllowed(partner) then
        return nil,'containerRejected'
    end
    local swapped=pcall(function()
        container:Remove(item)
        if container:contains(item) then error('remove rejected') end
        container:AddItem(partner)
        if not container:contains(partner) then error('add rejected') end
    end)
    if not swapped then
        if container:contains(partner) then container:Remove(partner) end
        if not container:contains(item) then container:AddItem(item) end
        return nil,'swapFailed'
    end
    if isServer and isServer() then
        if sendRemoveItemFromContainer then sendRemoveItemFromContainer(container,item) end
        if sendAddItemToContainer then sendAddItemToContainer(container,partner) end
    end
    if container.setDrawDirty then container:setDrawDirty(true) end
    return partner
end

function M.performWorldSwitch(square,worldItem)
    if not square or not worldItem or not worldItem.getItem then return nil,'invalidItem' end
    local item=worldItem:getItem()
    local ok,row=M.canSwitch(item)
    if not ok then return nil,row end
    local partner=instanceItem(row.partner)
    if not partner then return nil,'missingPartner' end
    M.copyState(item,partner)
    local wx=worldItem.getOffX and worldItem:getOffX() or 0.5
    local wy=worldItem.getOffY and worldItem:getOffY() or 0.5
    local wz=worldItem.getOffZ and worldItem:getOffZ() or 0
    if square.transmitRemoveItemFromSquare then square:transmitRemoveItemFromSquare(worldItem) end
    if worldItem.removeFromWorld then worldItem:removeFromWorld() end
    if worldItem.removeFromSquare then worldItem:removeFromSquare() end
    local added=square:AddWorldInventoryItem(partner,wx,wy,wz,false)
    if isServer and isServer() then
        local spawned=added and added.getWorldItem and added:getWorldItem() or (partner.getWorldItem and partner:getWorldItem())
        if spawned and spawned.transmitCompleteItemToClients then spawned:transmitCompleteItemToClients() end
    end
    return partner
end

return M
