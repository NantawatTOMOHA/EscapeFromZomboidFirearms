-- A loose attachment stays a WeaponPart. Its children travel in its item ModData,
-- indexed by their relative slot paths. Weapon assemblies still use native parts.
local C=require('TW/Core')
local D=C.data
local A={}

function A.template(item,internal)
    local meta=item and D.types[item:getFullType()]
    local definition=meta and D.items[meta.tpl]
    if definition and not (definition.isRoot or definition.clip) and (internal or not definition.internalMagazine) then
        return meta.tpl
    end
end

function A.children(item)
    return item:getModData().TWAttachmentAssembly
end

function A.tree(children)
    local tree={}
    for path,row in pairs(children or {}) do
        tree[path]=row.tpl
    end
    return tree
end

function A.record(item,internal)
    local tpl=A.template(item,internal)
    if not tpl then return nil end
    local md={}
    for key,value in pairs(item:getModData()) do
        if key~='TWPath' and key~='TWAttachmentAssembly' and key~='TWAttachmentBaseWeight' then
            md[key]=value
        end
    end
    local baseWeight=item:getModData().TWAttachmentBaseWeight
    return {
        tpl=tpl, id=item:getID(), condition=item:getCondition(),
        name=item:isCustomName() and item:getDisplayName() or nil, favorite=item:isFavorite(),
        repaired=item:getTimesRepaired(), uses=item:getCurrentUsesFloat(),
        weight=baseWeight and baseWeight.actual or item:getActualWeight(),
        customWeight=(baseWeight and baseWeight.custom==true) or (not baseWeight and item:isCustomWeight()),
        modData=md,
    }
end

function A.materialize(row,fullType)
    local def=D.items[row.tpl]
    local item=def and instanceItem(fullType or def.pz)
    if not item then return nil end
    item:setID(row.id)
    item:setConditionWhileLoading(row.condition)
    item:setFavorite(row.favorite)
    item:setTimesRepaired(row.repaired)
    item:setCurrentUsesFloat(row.uses)
    if row.name then
        item:setName(row.name)
        item:setCustomName(true)
    end
    if row.customWeight then
        item:setActualWeight(row.weight)
        item:setCustomWeight(true)
    end
    item:copyModData(row.modData)
    return item
end

function A.write(item,children)
    local md=item:getModData()
    local base=md.TWAttachmentBaseWeight
    local total,hasChildren=0,false
    for _,row in pairs(children or {}) do
        total=total+row.weight
        hasChildren=true
    end
    if hasChildren then
        base=base or {actual=item:getActualWeight(),custom=item:isCustomWeight()}
        md.TWAttachmentBaseWeight=base
        md.TWAttachmentAssembly=children
        item:setActualWeight(base.actual+total)
        item:setCustomWeight(true)
    elseif base then
        md.TWAttachmentBaseWeight=nil
        md.TWAttachmentAssembly=nil
        item:setActualWeight(base.actual)
        item:setCustomWeight(base.custom)
    end
end

function A.withChild(base,part,path,current)
    if base==part then return nil,'invalidItem' end
    local baseTpl,partTpl=A.template(base),A.template(part)
    if not (baseTpl and partTpl) then return nil,'unknownPart' end
    local children=C.copy(current or A.children(base))
    if children[path] then return nil,'occupied' end
    children[path]=A.record(part)
    for relative,row in pairs(A.children(part) or {}) do children[path..'/'..relative]=row end
    local valid,reason=C.validatePart(baseTpl,A.tree(children))
    if valid then return children end
    return nil,reason
end

function A.split(children,path)
    local root=children and children[path]
    if not root then return nil end
    local remaining,branch={},{}
    local prefix=path..'/'
    for relative,row in pairs(children) do
        if relative:sub(1,#prefix)==prefix then
            branch[relative:sub(#prefix+1)]=row
        elseif relative~=path then
            remaining[relative]=row
        end
    end
    return root,branch,remaining
end

return A
