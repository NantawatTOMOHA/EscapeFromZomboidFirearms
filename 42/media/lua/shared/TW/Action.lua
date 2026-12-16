require('TimedActions/ISBaseTimedAction')
local R=require('TW/Runtime')
ISTWAssemblyAction=ISBaseTimedAction:derive('ISTWAssemblyAction')
-- Steps of a planned build name a template instead of an item: the part is
-- picked from the inventory or a bag in it when the step starts, because
-- earlier steps may return it.
function ISTWAssemblyAction:resolvePart()
    if self.tpl and (not self.part or not R.inInventory(self.character,self.part)) then
        self.part=R.findLoose(self.character,self.tpl,true)
    end
    return self.part
end
function ISTWAssemblyAction:isValid()
    if not self.character or not self.weapon then return false end
    -- Multiplayer (B42): the server checks the step again and completes it (complete), and its
    -- result reaches this client before the action ends - the part leaves the inventory, the
    -- weapon's parts change - so the rules turned false here: the client stopped the action, which
    -- skips perform and resets the whole queue (a build ended after its first step). Once started,
    -- the client keeps only the weapon in the player's inventory (main or a bag), as vanilla
    -- ISRemoveWeaponUpgrade does.
    if isClient() and self.twStarted then
        if self.mode=='takeSource' or self.targetContainer then
            local holder=self.targetContainer or self.sourceContainer
            local current=holder and holder:getItemWithID(self.weapon:getID())
            return current and R.sourceAccessible(self.character,current)
        end
        return R.inInventoryID(self.character,self.weapon:getID())
    end
    if self.mode=='dropInstall' or self.mode=='dropReplace' then
        if not self.part or not self.weapon or self.part:getContainer()~=self.sourceContainer
            or self.weapon:getContainer()~=self.targetContainer or not R.sourceAccessible(self.character,self.part)
            or not R.sourceAccessible(self.character,self.weapon) or R.attachmentSignature(self.weapon,self.path)~=self.presetTarget then
            return false
        end
        if self.mode=='dropReplace' then
            local _,_,info=R.describeAttachmentSource(self.character,self.part,'',self.part:getID())
            return info and info.signature==self.expectedBranch
                and R.canReplaceAssembly(self.character,self.weapon,self.part,self.path,true,true,true)
        end
        return R.canPresetSource(self.character,self.weapon,self.part,self.path,'',self.part:getID(),self.expectedBranch,nil,'',nil,true)
    end
    if self.mode=='takeSource' then
        return self.weapon and self.weapon:getContainer()==self.sourceContainer and R.sourceAccessible(self.character,self.weapon)
            and R.attachmentSignature(self.weapon,self.path)==self.expectedBranch and R.canRemove(self.character,self.weapon,self.path,true,true)
    end
    if self.mode=='presetSource' then
        if type(self.expectedBranch)~='string' or type(self.presetTarget)~='string' then return false end
        if not self.part and self.sourcePath=='' and self.expectedID and not self.sourceContainer then
            self.part=self.character:getInventory():getItemWithIDRecursiv(self.expectedID)
        end
        if not self.part or self.sourceContainer and self.part:getContainer()~=self.sourceContainer then return false end
        return R.canPresetSource(self.character,self.weapon,self.part,self.path,self.sourcePath,self.expectedID,
            self.expectedBranch,self.presetKeep,self.presetTarget,self.presetRetain)
    end
    if self.sourceContainer and (not self.part or self.part:getContainer()~=self.sourceContainer) then return false end
    if (self.mode=='remove' or self.mode=='removeAssembly' or self.mode=='removeBranch') and self.expectedBranch
        and R.attachmentSignature(self.weapon,self.path)~=self.expectedBranch then return false end
    if self.mode=='install' or self.mode=='replace' then self:resolvePart() end
    if self.mode=='install' then return R.canInstall(self.character,self.weapon,self.part,self.path) end
    if self.mode=='installFromSource' then
        return R.canInstallFromSource(self.character,self.weapon,self.part,self.path,self.sourcePath,self.expectedID,self.expectedBranch)
    end
    if self.mode=='replace' then return R.canReplace(self.character,self.weapon,self.part,self.path) end
    if self.mode=='replaceAssembly' then
        local current=R.parts(self.weapon)[self.path]
        return current and current:getID()==self.expectedID
            and R.canReplaceAssembly(self.character,self.weapon,self.part,self.path)
    end
    if self.mode=='remove' or self.mode=='removeBranch' or self.mode=='removeAssembly' then
        return R.canRemove(self.character,self.weapon,self.path,self.mode~='remove')
    end
    return false
end
function ISTWAssemblyAction:start() self.twStarted=true end
function ISTWAssemblyAction:update() self.character:setMetabolicTarget(Metabolics.LightDomestic) end
function ISTWAssemblyAction:stop() ISBaseTimedAction.stop(self) end
-- Tarkov inventory sound of a weapon mod (TW_Sounds): attached or taken off.
function ISTWAssemblyAction:perform()
    if self.character.playSound then
        local attaching=self.mode=='install' or self.mode=='installFromSource' or self.mode=='presetSource'
            or self.mode=='dropInstall' or self.mode=='dropReplace'
            or self.mode=='replace' or self.mode=='replaceAssembly'
        self.character:playSound(attaching and 'TW_PartAttach' or 'TW_PartDetach')
    end
    ISBaseTimedAction.perform(self)
end
function ISTWAssemblyAction:complete()
    if not self:isValid() then return false end
    if self.mode=='dropInstall' then
        return R.presetSource(self.character,self.weapon,self.part,self.path,'',self.part:getID(),self.expectedBranch,nil,'',nil,true)
    end
    if self.mode=='dropReplace' then
        return R.replaceAssembly(self.character,self.weapon,self.part,self.path,self.expectedID,true)
    end
    if self.mode=='takeSource' then return R.remove(self.character,self.weapon,self.path,true,true,true) end
    if self.mode=='presetSource' then
        return R.presetSource(self.character,self.weapon,self.part,self.path,self.sourcePath,self.expectedID,
            self.expectedBranch,self.presetKeep,self.presetTarget,self.presetRetain)
    end
    if self.mode=='install' then return R.install(self.character,self.weapon,self.part,self.path) end
    if self.mode=='installFromSource' then
        return R.installFromSource(self.character,self.weapon,self.part,self.path,self.sourcePath,self.expectedID,self.expectedBranch)
    end
    if self.mode=='replace' then return R.replace(self.character,self.weapon,self.part,self.path) end
    if self.mode=='replaceAssembly' then return R.replaceAssembly(self.character,self.weapon,self.part,self.path,self.expectedID) end
    if self.mode=='remove' or self.mode=='removeBranch' or self.mode=='removeAssembly' then
        return R.remove(self.character,self.weapon,self.path,self.mode~='remove',self.mode=='removeAssembly')
    end
    return false
end
function ISTWAssemblyAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    -- A whole branch takes the time of each removed part.
    if (self.mode=='removeBranch' or self.mode=='removeAssembly') and R.key(self.weapon) and type(self.path)=='string' then
        local tree=R.tree(self.weapon)
        local count=1
        for path in pairs(tree) do if path:sub(1,#self.path+1)==self.path..'/' then count=count+1 end end
        return 60*math.min(count,8)
    end
    return 60
end
function ISTWAssemblyAction:new(character,weapon,mode,path,part,tpl,expectedID,sourcePath,expectedBranch,presetKeep,presetTarget,presetRetain,sourceContainer,targetContainer)
    local o=ISBaseTimedAction.new(self,character)
    o.weapon,o.mode,o.path,o.part,o.tpl=weapon,mode,path,part,tpl
    o.expectedID,o.sourcePath,o.expectedBranch=expectedID,sourcePath,expectedBranch
    o.presetKeep,o.presetTarget,o.presetRetain=presetKeep,presetTarget,presetRetain
    if mode=='installFromSource' or mode=='presetSource' then o.sourceContainer=sourceContainer or (part and part:getContainer()) end
    if mode=='takeSource' then o.sourceContainer=sourceContainer or (weapon and weapon:getContainer()) end
    if mode=='dropInstall' or mode=='dropReplace' then
        o.sourceContainer=sourceContainer or (part and part:getContainer())
        o.targetContainer=targetContainer or (weapon and weapon:getContainer())
    end
    o.maxTime=o:getDuration()
    return o
end
