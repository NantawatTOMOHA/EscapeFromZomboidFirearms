-- Client selection and transfer only. The shared assembly actions still require carried items,
-- and the vanilla transfer action owns the move and its multiplayer transaction.
local R=require('TW/Runtime')
local Assembly=require('TW/AttachmentAssembly')
require('TimedActions/ISInventoryTransferUtil')
local I={}

function I.enabled()
    local options=rawget(_G,'TWAssemblyInventoryOptions')
    return options==nil or options.enabled()
end

local function containers(player)
    local menu=rawget(_G,'ISInventoryPaneContextMenu')
    if not (I.enabled() and player and menu and menu.getContainers) then return nil end
    -- Unlike the raw loot buttons, vanilla filters containers locked to this character.
    return menu.getContainers(player)
end

local function available(player,item,list)
    if not (player and item) then return false end
    if R.inInventory(player,item) then return true end
    local source=item:getContainer()
    return source~=nil and list~=nil and list:contains(source) and source:contains(item)
        and source:isExistYet() and source:isRemoveItemAllowed(item)
end
function I.available(player,item) return available(player,item,containers(player)) end

-- Carried inventory keeps its existing traversal and ordering. World bags are scanned only if
-- vanilla lists their own container; do not recurse through closed world containers or bag chains.
function I.eachItem(player,fn)
    local seen={}
    local function visit(item)
        if seen[item] then return false end
        seen[item]=true
        return fn(item)==true
    end
    if R.eachItem(player,visit) then return true end
    local list=containers(player)
    for i=0,(list and list:size() or 0)-1 do
        local items=list:get(i):getItems()
        for j=0,items:size()-1 do
            local item=items:get(j)
            if not seen[item] and available(player,item,list) and visit(item) then return true end
        end
    end
    return false
end

-- The second bucket means a transfer is needed (carried bag or nearby container).
function I.looseParts(player,emptyOnly)
    local main,nested=R.looseParts(player,emptyOnly)
    if not I.enabled() then return main,nested end
    I.eachItem(player,function(item)
        if not R.inInventory(player,item) then
            local meta=R.meta(item)
            if meta and not item:getModData().TWPath and not (emptyOnly and Assembly.children(item)) then
                nested[meta.tpl]=nested[meta.tpl] or {}
                table.insert(nested[meta.tpl],item)
            end
        end
    end)
    for _,items in pairs(nested) do table.sort(items,function(a,b) return a:getID()<b:getID() end) end
    return main,nested
end

function I.attachmentSources(player,target,inspect)
    local byTpl={}
    local function add(base,path,tpl,id,donor)
        local rows=byTpl[tpl] or {}
        byTpl[tpl]=rows
        rows[#rows+1]={base=base,path=path,id=id,donor=donor,container=base:getContainer()}
        inspect(base,path,id)
    end
    I.eachItem(player,function(base)
        if Assembly.template(base) then
            local children=Assembly.children(base)
            for path,row in pairs(children or {}) do
                add(base,path,row.tpl,row.id,false)
            end
        elseif base~=target and R.key(base) then
            local _,entries=R.view(base)
            for _,entry in ipairs(entries) do
                if Assembly.template(entry.part) then
                    add(base,entry.path,entry.tpl,entry.part:getID(),true)
                end
            end
        end
    end)
    for _,rows in pairs(byTpl) do
        table.sort(rows,function(a,b)
            if a.donor~=b.donor then return not a.donor end
            return a.id<b.id
        end)
    end
    return byTpl
end

function I.canInstall(player,weapon,part,path,weaponTransfer)
    if not I.available(player,part) then return false,'notInInventory' end
    return R.canInstall(player,weapon,part,path,weaponTransfer,not R.inInventory(player,part))
end
function I.canReplace(player,weapon,part,path)
    if not I.available(player,part) then return false,'notInInventory' end
    return R.canReplace(player,weapon,part,path,false,not R.inInventory(player,part))
end

function I.transfer(player,item)
    if not I.available(player,item) then return false end
    if R.inInventory(player,item) then
        ISInventoryPaneContextMenu.transferIfNeeded(player,item)
        return true
    end
    local source=item:getContainer()
    local action=ISInventoryTransferUtil.newInventoryTransferAction(player,item,source,player:getInventory())
    local valid=action.isValid
    -- Recheck when this queued transfer starts, not only when the menu was built. A disappeared,
    -- moved, locked or now distant source cancels the queue before any assembly step can remove parts.
    -- After a successful MP transaction the item is already carried while the client action finishes.
    action.isValid=function(a)
        -- Vanilla merges adjacent transfers and changes a.item for each later part. Checking the
        -- originally captured item would accept a missing later part once the first one is carried.
        local current=a.item
        return current~=nil and (R.inInventory(player,current)
            or current:getContainer()==a.srcContainer and I.available(player,current)) and valid(a)
    end
    ISTimedActionQueue.add(action)
    return true
end

return I
