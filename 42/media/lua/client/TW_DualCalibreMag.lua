-- Inventory context menu for switching an empty dual-calibre magazine shell to its partner
-- calibre. Runs locally in single player and sends an authoritative command to the server in MP.
local DualMag=require('TW/DualCalibreMag')
local R=require('TW/Runtime')
local M={}
TWDualCalibreMag=M

local function describeContainer(player,item)
    if not player or not item then return nil end
    if R.inInventory(player,item) then
        return {kind='inventory'}
    end
    local worldItem=item.getWorldItem and item:getWorldItem() or nil
    if worldItem then
        local sq=worldItem:getSquare()
        if sq then return {kind='floor',x=sq:getX(),y=sq:getY(),z=sq:getZ()} end
        return nil
    end
    local container=item.getContainer and item:getContainer() or nil
    if not container then return nil end
    local bag=container.getContainingItem and container:getContainingItem() or nil
    if bag then
        local bagWorld=bag.getWorldItem and bag:getWorldItem() or nil
        local sq=bagWorld and bagWorld:getSquare() or nil
        if sq then return {kind='worldBag',x=sq:getX(),y=sq:getY(),z=sq:getZ(),bagId=bag:getID()} end
        return nil
    end
    local vp=container.getVehiclePart and container:getVehiclePart() or nil
    if vp then
        local veh=vp:getVehicle()
        if veh then return {kind='vehicle',vehicleId=veh:getId(),partIndex=vp:getIndex()} end
        return nil
    end
    local parent=container.getParent and container:getParent() or nil
    if parent and instanceof(parent,'IsoDeadBody') then
        local sq=(container.getSourceGrid and container:getSourceGrid()) or (parent.getSquare and parent:getSquare()) or nil
        if sq then return {kind='corpse',x=sq:getX(),y=sq:getY(),z=sq:getZ()} end
        return nil
    end
    if parent and not instanceof(parent,'IsoGameCharacter') then
        local sq=container.getSourceGrid and container:getSourceGrid() or nil
        local objIndex=parent.getObjectIndex and parent:getObjectIndex() or -1
        local containerIndex=parent.getContainerIndex and parent:getContainerIndex(container) or -1
        if sq and objIndex>=0 and containerIndex>=0 then
            return {kind='object',x=sq:getX(),y=sq:getY(),z=sq:getZ(),objIndex=objIndex,containerIndex=containerIndex}
        end
    end
    return nil
end
M.describeContainer=describeContainer

local function switchItem(player,item)
    if not player or player:isDead() or not item then return false end
    if not DualMag.canSwitch(item) then return false end
    if not (R.inInventory(player,item) or R.reachable(player,item)) then return false end
    local desc=describeContainer(player,item)
    if not desc then return false end
    if isClient() then
        sendClientCommand(player,'TW','switchMagCalibre',{id=item:getID(),container=desc})
        return true
    end
    if desc.kind=='floor' then
        local wo=item:getWorldItem()
        local sq=wo and wo:getSquare() or nil
        if not sq then return false end
        local partner=DualMag.performWorldSwitch(sq,wo)
        if partner and ISInventoryPage and ISInventoryPage.dirtyUI then ISInventoryPage.dirtyUI() end
        return partner~=nil
    end
    local container=item:getContainer()
    if not container then return false end
    local primary=player:getPrimaryHandItem()==item
    local secondary=player:getSecondaryHandItem()==item
    local partner=DualMag.performSwitch(container,item)
    if not partner then return false end
    if primary then player:setPrimaryHandItem(partner) end
    if secondary then player:setSecondaryHandItem(partner) end
    if ISInventoryPage and ISInventoryPage.dirtyUI then ISInventoryPage.dirtyUI() end
    return true
end
M.switchItem=switchItem

local function onFillContextMenu(playerIndex,context,items)
    if not items or #items~=1 then return end
    local entry=items[1]
    if entry.items and (#entry.items>2 or #entry.items==2 and entry.items[1]~=entry.items[2]) then return end
    local item=entry.items and entry.items[1] or entry
    local ok,info=DualMag.canSwitch(item)
    if not ok then return end
    local player=getSpecificPlayer(playerIndex)
    if not player or player:isDead() then return end
    if not (R.inInventory(player,item) or R.reachable(player,item)) then return end
    local container=item.getContainer and item:getContainer() or nil
    if container and not (item.getWorldItem and item:getWorldItem()) then
        if container.isLockedToCharacter and container:isLockedToCharacter(player) then return end
        if container.isRemoveItemAllowed and not container:isRemoveItemAllowed(item) then return end
    end
    if not describeContainer(player,item) then return end
    local label=info.partnerLabel or info.partnerCal or ''
    context:addOption(getText('UI_TW_SwitchMagCalibre',label),player,switchItem,item)
end
M.onFillContextMenu=onFillContextMenu

Events.OnFillInventoryObjectContextMenu.Add(onFillContextMenu)

return M
