require('TimedActions/ISBaseTimedAction')
local A=require('TW/AttachmentAssembly')
local R=require('TW/Runtime')

ISTWAttachmentAction=ISBaseTimedAction:derive('ISTWAttachmentAction')

function ISTWAttachmentAction:resolve(materialize)
    local base,part=self.base,self.part
    if not A.template(base) or base:getModData().TWPath then return nil end
    if self.sourceContainer and base:getContainer()~=self.sourceContainer then return nil end
    if not R.sourceAccessible(self.character,base) then return nil end
    local old=A.children(base)
    local remaining,returned=old,nil
    if self.expectedID then
        local row,branch
        row,branch,remaining=A.split(old,self.path)
        if not row or row.id~=self.expectedID then return nil end
        if materialize then
            returned=A.materialize(row)
            if not returned then return nil end
            A.write(returned,branch)
            local inv=self.character:getInventory()
            if inv.isItemAllowed and not inv:isItemAllowed(returned) then return nil end
        end
    end
    if part then
        if part:getContainer()~=self.partContainer or not R.sourceAccessible(self.character,part) or part:getModData().TWPath then return nil end
        if materialize and not R.fitsInPlace(self.character,base,part,returned and returned:getActualWeight() or 0) then return nil end
        remaining=A.withChild(base,part,self.path,remaining or {})
        if not remaining then return nil end
    elseif not self.expectedID then
        return nil
    end
    return remaining,returned,old
end

function ISTWAttachmentAction:isValid()
    if isClient() and self.started then
        local item=self.base and self.sourceContainer and self.sourceContainer:getItemWithID(self.base:getID())
        return item and R.sourceAccessible(self.character,item) or false
    end
    return self:resolve()~=nil
end

function ISTWAttachmentAction:start() self.started=true end

function ISTWAttachmentAction:complete()
    local remaining,returned,old=self:resolve(true)
    if not remaining then return false end
    local inv=self.character:getInventory()
    local holder=self.part and self.part:getContainer()
    if self.part and (not holder or not holder:contains(self.part)) then return false end
    local applied=pcall(function()
        A.write(self.base,remaining)
        if self.part then
            holder:Remove(self.part)
            if holder:contains(self.part) then error('source removal rejected') end
        end
        if returned then
            inv:AddItem(returned)
            if not inv:contains(returned) then error('return rejected') end
        end
    end)
    if not applied then
        if returned and inv:contains(returned) then inv:Remove(returned) end
        if holder and not holder:contains(self.part) then holder:AddItem(self.part) end
        A.write(self.base,old)
        return false
    end
    if self.part and sendRemoveItemFromContainer then sendRemoveItemFromContainer(holder,self.part) end
    if returned and sendAddItemToContainer then sendAddItemToContainer(inv,returned) end
    R.syncSource(self.character,self.base)
    return true
end

function ISTWAttachmentAction:getDuration()
    return self.character:isTimedActionInstant() and 1 or 60
end

function ISTWAttachmentAction:new(character,base,part,path,expectedID,sourceContainer,partContainer)
    local action=ISBaseTimedAction.new(self,character)
    action.base,action.part,action.path,action.expectedID=base,part,path,expectedID
    action.sourceContainer=sourceContainer or (base and base:getContainer())
    action.partContainer=partContainer or (part and part:getContainer())
    action.maxTime=action:getDuration()
    return action
end
