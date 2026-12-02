local A=require('TW/AttachmentAssembly')
local C=require('TW/Core')
local LI=require('TW/LootItems')
local D=C.data
local L={}
TWLootAssemblies=L

local Companions=require('TW/LootCompanions')
local LD=require('TW/Data/Loot')

-- Record loose parts eligible for container assembly tracking. Exchangeable internal
-- magazines are tracked here without making them packable into standalone modules.
function L.record(rolls,choice,item)
    local tpl=choice and choice.group and A.template(item,true)
    if tpl then
        rolls[#rolls+1]={
            item=item,
            tpl=tpl,
            category=D.items[tpl].category,
            ctx=choice.ctx,
            kind=choice.kind,
            group=choice.group,
            keepLoose=choice.keepLoose,
        }
    end
end

local function isDependentMount(tpl)
    return Companions.requiresBaseMount and Companions.requiresBaseMount(tpl)==true or false
end

local function packWithCompanionBase(container,rolls,child,used,o,rng,people)
    if not (o and Companions.pickCompanionBase) then return false end
    if used[child] or not container:contains(child.item) then return false end
    local baseChoice=Companions.pickCompanionBase(child.tpl,o,rng,child.ctx,people)
    if not baseChoice or not baseChoice.type then return false end
    local baseItem=LI.mark(instanceItem(baseChoice.type))
    if not baseItem then return false end
    -- Child is already in the container, so only the mount's own mass adds to capacity.
    if container.hasRoomFor and not container:hasRoomFor(nil,baseItem) then return false end
    local children
    if baseChoice.slot then
        children=A.withChild(baseItem,child.item,baseChoice.slot)
    end
    if not children then
        for _,slot in ipairs(C.partSlots(baseChoice.tpl,{})) do
            if not slot.tpl then
                children=A.withChild(baseItem,child.item,slot.path)
                if children then break end
            end
        end
    end
    if not children then return false end
    local prior=A.children(baseItem)
    A.write(baseItem,children)
    container:Remove(child.item)
    if container:contains(child.item) then
        A.write(baseItem,prior)
        return false
    end
    container:AddItem(baseItem)
    if not container:contains(baseItem) then
        A.write(baseItem,prior)
        container:AddItem(child.item)
        return false
    end
    used[child]=true
    rolls[#rolls+1]={
        item=baseItem,
        tpl=baseChoice.tpl,
        category=baseChoice.category or (D.items[baseChoice.tpl] and D.items[baseChoice.tpl].category) or 'Mount',
        ctx=child.ctx,
        kind=child.kind,
        group=baseChoice.group or 'other',
        keepLoose=false,
    }
    return true
end

-- Every candidate passed the ordinary roll and its source-specific sandbox filters.
-- Without options (o == nil), packing only rearranges already rolled items. When options
-- are supplied by container fill, remaining mount-dependent optics and second-level mounts
-- receive a compatible base mount if sandbox filters and container capacity allow.
function L.pack(container,rolls,rng,o,people)
    if not rolls or #rolls==0 then return 0 end
    if not o and #rolls<2 then return 0 end
    local reserve=LD.looseMountReserve or {}
    local used,packed={},0
    local loose={}
    local function keptLoose(row)
        if loose[row]==nil then
            loose[row]=row.keepLoose==true or row.keepLoose==nil and reserve[row.tpl]~=nil and rng()<reserve[row.tpl]
        end
        return loose[row]
    end
    local function placement(base,child)
        if base==child or used[base] or used[child] or loose[base] or loose[child] or base.ctx~=child.ctx
            or not (container:contains(base.item) and container:contains(child.item)) then return nil end
        local old=A.children(base.item)
        if not old and not Companions.canPair(base.tpl,child.tpl) then return nil end
        local tree=A.tree(old)
        for _,slot in ipairs(C.partSlots(base.tpl,tree)) do
            if not slot.tpl then
                local children=A.withChild(base.item,child.item,slot.path)
                if children then
                    if keptLoose(base) or keptLoose(child) then return nil end
                    return children
                end
            end
        end
    end
    local function combine(base,child,children)
        if not (container:contains(base.item) and container:contains(child.item)) then return false end
        local prior=A.children(base.item)
        A.write(base.item,children)
        container:Remove(child.item)
        if container:contains(child.item) then A.write(base.item,prior); return false end
        used[child]=true
        packed=packed+1
        return true
    end

    -- Pair mount-dependent optics with already rolled mounts first.
    for _,child in ipairs(rolls) do
        if not used[child] and Companions.requiresMount(child.tpl) then
            local chosen=false
            for _,base in ipairs(rolls) do
                if base.category=='Mount' and not A.children(base.item) then
                    local children=placement(base,child)
                    if children then
                        if not chosen and not o and rng()>=0.80 then break end
                        chosen=true
                        if combine(base,child,children) then break end
                    end
                end
            end
        end
    end
    -- Pair second-level mounts with already rolled first-level mounts.
    if Companions.requiresBaseMount then
        for _,child in ipairs(rolls) do
            if not used[child] and isDependentMount(child.tpl) then
                for _,base in ipairs(rolls) do
                    if base.category=='Mount' and not isDependentMount(base.tpl) and not A.children(base.item) then
                        local children=placement(base,child)
                        if children and combine(base,child,children) then break end
                    end
                end
            end
        end
    end
    -- Supply a compatible first-level base mount for any remaining mount-dependent optic
    -- or second-level mount when container fill options allow.
    if o and Companions.pickCompanionBase then
        local initialCount=#rolls
        for i=1,initialCount do
            local child=rolls[i]
            if not used[child] and Companions.requiresMount(child.tpl) and not keptLoose(child) then
                if packWithCompanionBase(container,rolls,child,used,o,rng,people) then packed=packed+1 end
            end
        end
        if Companions.requiresBaseMount then
            local afterOptics=#rolls
            for i=1,afterOptics do
                local child=rolls[i]
                if not used[child] and isDependentMount(child.tpl) and not keptLoose(child) then
                    if packWithCompanionBase(container,rolls,child,used,o,rng,people) then packed=packed+1 end
                end
            end
        end
    end
    for _,base in ipairs(rolls) do
        if not used[base] and (base.category=='Handguard' or base.category=='Receiver') then
            local isHandguard=base.category=='Handguard'
            local wanted
            for _,child in ipairs(rolls) do
                if wanted==0 then break end
                local eligible=isHandguard and Companions.handguardParts[child.category] or not isHandguard and child.category=='Mount'
                local children=eligible and placement(base,child)
                if children then
                    if not wanted then
                        local roll=rng()
                        wanted=isHandguard and (roll<0.10 and 2 or roll<0.60 and 1 or 0) or (roll<0.30 and 1 or 0)
                    end
                    if wanted>0 and combine(base,child,children) then wanted=wanted-1 end
                end
            end
        end
    end
    return packed
end

return L
