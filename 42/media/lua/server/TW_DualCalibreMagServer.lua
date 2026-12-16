-- Server-side handler for TW/switchMagCalibre: resolves the target magazine strictly on the
-- server, verifies player ownership or container reachability and zero rounds, swaps atomically
-- and replicates removal/addition to clients with zero duplication.
local DualMag=require('TW/DualCalibreMag')
local R=require('TW/Runtime')
local S={}
TWDualCalibreMagServer=S

local function isInt(v)
    return type(v)=='number' and v==v and v==math.floor(v)
end

local function findItemById(container,id)
    if not container then return nil end
    if container.getItemWithID then
        local found=container:getItemWithID(id)
        if found then return found end
    end
    local items=container.getItems and container:getItems() or nil
    if not items then return nil end
    for i=0,items:size()-1 do
        local item=items:get(i)
        if item and item:getID()==id then return item end
    end
    return nil
end

local function canReachSquare(player,sq)
    local here=player and player:getCurrentSquare() or nil
    if not here or not sq then return false end
    if here:getZ()~=sq:getZ() or math.abs(here:getX()-sq:getX())>1 or math.abs(here:getY()-sq:getY())>1 then
        return false
    end
    if here~=sq and here.canReachTo and not here:canReachTo(sq) then return false end
    if SafeHouse and SafeHouse.isSafehouseAllowLoot and not SafeHouse.isSafehouseAllowLoot(sq,player) then
        return false
    end
    return true
end

local function resolveTarget(player,id,desc)
    local kind=type(desc)=='table' and desc.kind or 'inventory'
    if kind=='inventory' then
        local inv=player:getInventory()
        local item=inv and inv:getItemWithIDRecursiv(id) or nil
        if not item or not R.inInventory(player,item) then return nil end
        return item,item:getContainer()
    end
    if kind=='object' then
        if not (isInt(desc.x) and isInt(desc.y) and isInt(desc.z) and isInt(desc.objIndex) and isInt(desc.containerIndex)) then
            return nil
        end
        local cell=getCell and getCell() or nil
        local sq=cell and cell:getGridSquare(desc.x,desc.y,desc.z) or nil
        local objs=sq and sq:getObjects() or nil
        if not objs or desc.objIndex<0 or desc.objIndex>=objs:size() then return nil end
        local obj=objs:get(desc.objIndex)
        if not obj or not obj.getContainerCount or desc.containerIndex<0 or desc.containerIndex>=obj:getContainerCount() then
            return nil
        end
        local container=obj:getContainerByIndex(desc.containerIndex)
        local item=findItemById(container,id)
        if not item or not R.sourceAccessible(player,item) then return nil end
        return item,container
    end
    if kind=='worldBag' then
        if not (isInt(desc.x) and isInt(desc.y) and isInt(desc.z) and isInt(desc.bagId)) then return nil end
        local cell=getCell and getCell() or nil
        local sq=cell and cell:getGridSquare(desc.x,desc.y,desc.z) or nil
        local world=sq and sq:getWorldObjects() or nil
        if not world then return nil end
        for i=0,world:size()-1 do
            local wo=world:get(i)
            local bag=wo and wo:getItem() or nil
            if bag and bag:getID()==desc.bagId and instanceof(bag,'InventoryContainer') then
                local container=bag:getInventory()
                local item=findItemById(container,id)
                if item and R.sourceAccessible(player,item) then return item,container end
                return nil
            end
        end
        return nil
    end
    if kind=='vehicle' then
        if not (isInt(desc.vehicleId) and isInt(desc.partIndex)) then return nil end
        local veh=getVehicleById and getVehicleById(desc.vehicleId) or nil
        if not veh or not veh.getPartCount or desc.partIndex<0 or desc.partIndex>=veh:getPartCount() then return nil end
        local vp=veh:getPartByIndex(desc.partIndex)
        local container=vp and vp:getItemContainer() or nil
        local item=findItemById(container,id)
        if not item or not R.sourceAccessible(player,item) then return nil end
        return item,container
    end
    if kind=='corpse' then
        if not (isInt(desc.x) and isInt(desc.y) and isInt(desc.z)) then return nil end
        local cell=getCell and getCell() or nil
        local sq=cell and cell:getGridSquare(desc.x,desc.y,desc.z) or nil
        local bodies=sq and sq:getDeadBodys() or nil
        if not bodies then return nil end
        for i=0,bodies:size()-1 do
            local body=bodies:get(i)
            local container=body and body.getContainer and body:getContainer() or nil
            local item=findItemById(container,id)
            if item and R.sourceAccessible(player,item) then return item,container end
        end
        return nil
    end
    if kind=='floor' then
        if not (isInt(desc.x) and isInt(desc.y) and isInt(desc.z)) then return nil end
        local cell=getCell and getCell() or nil
        local sq=cell and cell:getGridSquare(desc.x,desc.y,desc.z) or nil
        if not canReachSquare(player,sq) then return nil end
        local world=sq:getWorldObjects()
        if not world then return nil end
        for i=0,world:size()-1 do
            local wo=world:get(i)
            local item=wo and wo:getItem() or nil
            if item and item:getID()==id then return item,nil,wo,sq end
        end
        return nil
    end
    return nil
end

function S.onClientCommand(module,command,player,args)
    if isClient() then return false end
    if module~='TW' or command~='switchMagCalibre' then return false end
    if not player or player:isDead() or type(args)~='table' or not isInt(args.id) then return false end
    local item,container,worldItem,square=resolveTarget(player,args.id,args.container)
    if not item or not DualMag.canSwitch(item) then return false end
    if worldItem and square then
        return DualMag.performWorldSwitch(square,worldItem)~=nil
    end
    if not container then return false end
    local primary=player:getPrimaryHandItem()==item
    local secondary=player:getSecondaryHandItem()==item
    local partner=DualMag.performSwitch(container,item)
    if not partner then return false end
    if primary then player:setPrimaryHandItem(partner) end
    if secondary then player:setSecondaryHandItem(partner) end
    if isServer and isServer() and sendEquip and (primary or secondary) then sendEquip(player) end
    return true
end

Events.OnClientCommand.Add(S.onClientCommand)

return S
