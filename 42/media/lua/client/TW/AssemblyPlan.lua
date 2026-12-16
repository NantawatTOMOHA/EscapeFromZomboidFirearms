local C=require('TW/Core')
local R=require('TW/Runtime')
local A=require('TW/AttachmentAssembly')
local I=require('TW/AssemblyInventory')
local P={}

local function byDepth(a,b)
    local da,db=C.depth(a),C.depth(b)
    if da~=db then return da<db end
    return a<b
end

local function paths(t)
    local out={}
    for path in pairs(t or {}) do out[#out+1]=path end
    table.sort(out,byDepth)
    return out
end

local function listsConflict(tpl,other)
    for _,blocked in ipairs(C.data.items[tpl].ConflictingItems or {}) do
        if blocked==other then return true end
    end
    return false
end

local function signature(rows,path)
    local root=rows[path]
    if not root then return '' end
    local children={}
    for _,child in ipairs(C.children(rows,path)) do
        children[#children+1]=child:sub(#path+2)..':'..rows[child].id
    end
    table.sort(children)
    return root.id..'|'..table.concat(children,'|')
end

local function listText(set)
    local list={}
    for path in pairs(set) do list[#list+1]=path end
    table.sort(list)
    return table.concat(list,'\n')
end

local function snapshot(state)
    return {tree=C.copy(state.tree),rows=C.copy(state.rows),used=C.copy(state.used),returned=C.copy(state.returned),
        steps=C.copy(state.steps),choices=C.copy(state.choices),reasons=C.copy(state.reasons),skipped=C.copy(state.skipped),
        added=C.copy(state.added),magazineConflict=state.magazineConflict}
end

-- Install a source's exact descendants when they already match the draft.
-- Keep compatible old descendants at the same slot until their replacement is ready.
local function replacement(key,state,path,source,draft)
    local tree=state.tree[path] and C.removeBranch(key,state.tree,path) or state.tree
    local nextTree,reason=C.install(key,tree,path,source.row.tpl)
    if not nextTree then return nil,reason end

    local keep,retain,placed,removed={},{},{},{}
    for _,relative in ipairs(paths(source.branch)) do
        local target=path..'/'..relative
        local child=source.branch[relative]
        local parent=C.parent(relative)
        if child.tpl==draft[target] and (parent=='' or keep[parent]) then
            local nextChild=C.install(key,nextTree,target,child.tpl)
            if nextChild then nextTree=nextChild;keep[relative]=true;placed[target]=child end
        end
        if not keep[relative] then removed[#removed+1]=child end
    end
    local previous=C.children(state.rows,path)
    table.sort(previous,byDepth)
    for _,child in ipairs(previous) do
        local old=state.rows[child]
        if draft[child] and not (nextTree[child] or C.isClip(old.tpl)) then
            local nextChild=C.install(key,nextTree,child,old.tpl)
            if nextChild then
                nextTree=nextChild
                retain[child:sub(#path+2)]=true
                placed[child]=old
            end
        end
    end
    return {tree=nextTree,keep=listText(keep),retain=listText(retain),placed=placed,removed=removed}
end

local function candidateList(tpl,main,nested,attached,state)
    local out={}
    for _,list in ipairs({main[tpl] or {},nested[tpl] or {}}) do
        for _,item in ipairs(list) do
            out[#out+1]={base=item,path='',id=item:getID(),container=item:getContainer(),priority=1}
        end
    end
    local returned={}
    for id,row in pairs(state.returned) do
        if row.tpl==tpl then returned[#returned+1]={path='',id=id,priority=1,row=row,branch={},info={signature=id..'|'}} end
    end
    table.sort(returned,function(a,b) return a.id<b.id end)
    for _,row in ipairs(returned) do out[#out+1]=row end
    for _,row in ipairs(attached[tpl] or {}) do
        out[#out+1]={base=row.base,path=row.path,id=row.id,container=row.container,priority=row.donor and 3 or 2}
    end
    return out
end

local function describe(player,source)
    if source.row then return true end
    if not (source.base:getContainer()==source.container and I.available(player,source.base)) then return false end
    source.row,source.branch,source.info=R.describeAttachmentSource(player,source.base,source.path,source.id)
    return source.row~=nil
end

local function available(state,source)
    if state.used[source.id] then return false end
    for _,row in pairs(source.branch) do if state.used[row.id] then return false end end
    return true
end

local function apply(state,path,source,nextStep)
    local old=state.rows[path]
    local before=signature(state.rows,path)
    for _,child in ipairs(C.children(state.rows,path)) do state.rows[child]=nil end
    state.tree,state.rows[path]=nextStep.tree,source.row
    for child,row in pairs(nextStep.placed) do state.rows[child]=row end
    state.used[source.id]=true
    for _,row in pairs(source.branch) do state.used[row.id]=true end
    state.steps[#state.steps+1]={mode='presetSource',path=path,tpl=source.row.tpl,source=source,
        expectedTarget=before,keep=nextStep.keep,retain=nextStep.retain,discarded=nextStep.removed,
        previous=old}
end

local function run(player,weapon,key,draft,current,installed,main,nested,attached,picks,withoutClip,clear)
    local state={tree=C.copy(current),rows=C.copy(installed),used={},returned={},steps={},choices={},reasons={},skipped={},added={}}
    if withoutClip then state.tree.mod_magazine,state.rows.mod_magazine=nil,nil end

    local function remove(path,preserve)
        local old=state.rows[path]
        if not old then state.reasons[path]='notInInventory';return end
        local children=C.children(state.rows,path)
        local ok,reason=R.canRemove(player,weapon,path,#children>0)
        if not ok then state.reasons[path]=reason;return end
        state.steps[#state.steps+1]={mode=#children==0 and 'remove' or preserve and 'removeAssembly' or 'removeBranch',path=path,tpl=old.tpl,
            expectedTarget=signature(state.rows,path),expectedID=old.id}
        children[#children+1]=path
        for _,child in ipairs(children) do
            local row=state.rows[child]
            if not preserve then state.returned[row.id]=row end
            state.rows[child],state.tree[child]=nil,nil
        end
    end

    for _,path in ipairs(clear or {}) do
        if state.rows[path] then
            local preserve=true
            for _,child in ipairs(C.children(state.rows,path)) do
                if C.count(draft,state.tree[child])>0 then preserve=false;break end
            end
            remove(path,preserve)
        end
    end

    -- Empty slots under an unchanged parent need no source and can free exact
    -- instances for later steps. A replaced parent's whole branch is one step.
    for _,path in ipairs(paths(current)) do
        if not draft[path] and state.tree[path] and not C.isClip(current[path]) then
            local parent,unchanged=C.parent(path),true
            while parent~='' and unchanged do
                unchanged=current[parent]==draft[parent]
                parent=C.parent(parent)
            end
            if unchanged then remove(path) end
        end
    end

    local draftChildren={}
    for _,path in ipairs(paths(draft)) do
        if not C.isClip(draft[path]) then
            local parent=C.parent(path)
            local children=draftChildren[parent] or {}
            draftChildren[parent]=children
            children[#children+1]=path
        end
    end
    -- Consider branches that can arrive with their requested children before
    -- a sibling slot can reserve one of those same physical children.
    local bundleScore={}
    local function score(path)
        if bundleScore[path] then return bundleScore[path] end
        local wanted=draft[path]
        local result=0
        if current[path]~=wanted then
            for _,source in ipairs(candidateList(wanted,main,nested,attached,state)) do
                if describe(player,source) then
                    for relative,row in pairs(source.branch) do
                        if draft[path..'/'..relative]==row.tpl then result=1;break end
                    end
                    break
                end
            end
        end
        for _,child in ipairs(draftChildren[path] or {}) do result=result+score(child) end
        bundleScore[path]=result
        return result
    end
    for _,children in pairs(draftChildren) do
        table.sort(children,function(a,b)
            local sa,sb=score(a),score(b)
            if sa~=sb then return sa>sb end
            return a<b
        end)
    end

    local function losesOldChild(previous,path)
        local missingRoles={}
        for _,child in ipairs(C.children(draft,path)) do
            if state.tree[child]~=draft[child] then missingRoles[C.data.items[draft[child]].category]=true end
        end
        for _,child in ipairs(C.children(previous.rows,path)) do
            local old=previous.rows[child]
            if not state.rows[child] or state.rows[child].id~=old.id then
                if draft[child] and state.tree[child]~=draft[child] then return true end
                -- A new module may rename the slot. A missing item in the
                -- new slot must not discard the only old item of that role.
                if not draft[child] and not C.slotDefinition(key,draft,child)
                    and missingRoles[C.data.items[old.tpl].category] then return true end
            end
        end
        return false
    end

    local function try(path)
        local wanted=draft[path]
        if state.tree[path]==wanted then
            for _,child in ipairs(draftChildren[path] or {}) do try(child) end
            return
        end
        local previous=state
        local old=state.rows[path]
        if old and C.data.items[old.tpl].internalMagazine then
            local allowed,reason=R.canRemove(player,weapon,path,true)
            if not allowed then state.reasons[path]=reason;return end
        end
        local picked=picks and picks[path]
        local candidates=candidateList(wanted,main,nested,attached,state)
        local donors,selected
        local failed='missingParts'
        for _,source in ipairs(candidates) do
            if (not picked or (source.id==picked.id and source.base==picked.base and source.container==picked.container))
                and describe(player,source) and available(previous,source) then
                local step,reason=replacement(key,previous,path,source,draft)
                local netRows
                if step and source.base then
                    local ok
                    ok,reason,netRows=R.canPresetReturn(player,source.base,source.path,source.id,source.info.signature,step.keep,
                        previous.added[source.container] or 0)
                    if not ok then step=nil end
                end
                if step then
                    state=snapshot(previous)
                    if source.container then
                        state.added[source.container]=(state.added[source.container] or 0)+(netRows or 0)
                    end
                    apply(state,path,source,step)
                    for _,child in ipairs(draftChildren[path] or {}) do try(child) end
                    -- A missing exact child may leave the old compatible item.
                    -- When the old item cannot survive a new parent, leave the
                    -- entire original branch so a partial build cannot lose it.
                    if losesOldChild(previous,path) then step=nil;failed='presetKeepBranch' end
                    if step then
                        state.reasons[path],state.skipped[path]=nil,nil
                        if source.priority<3 or picked then return end
                        donors=donors or {}
                        donors[#donors+1]=source
                        selected=selected or state
                    end
                    state=previous
                elseif reason then
                    failed=reason
                    if reason=='magazineConflict' then previous.magazineConflict=true end
                end
            end
        end
        if selected then
            state=selected
            if #donors>1 then state.choices[path]=donors end
        else
            state.reasons[path]=picked and 'notInInventory' or failed
            if old and failed=='presetKeepBranch' then state.skipped[path]=true end
        end
    end
    local roots=draftChildren[''] or {}
    for _=1,#roots+1 do
        local before=#state.steps
        for _,root in ipairs(roots) do try(root) end
        if #state.steps==before then break end
    end

    state.missing={}
    local spare={}
    for _,path in ipairs(paths(draft)) do
        local tpl=draft[path]
        if not C.isClip(tpl) and state.tree[path]~=tpl then
            -- A blocked slot can already have its loose item. Only request actual shortages.
            if spare[tpl]==nil then
                spare[tpl]=0
                for _,list in ipairs({main[tpl] or {},nested[tpl] or {}}) do
                    for _,item in ipairs(list) do
                        if not state.used[item:getID()] and not A.children(item) then spare[tpl]=spare[tpl]+1 end
                    end
                end
            end
            local count=1
            if spare[tpl]>0 then spare[tpl]=spare[tpl]-1;count=0 end
            state.missing[#state.missing+1]={path=path,tpl=tpl,count=count,reason=state.reasons[path] or 'missingParent'}
        end
    end
    for _,path in ipairs(paths(state.reasons)) do
        if not draft[path] and state.tree[path] then
            state.missing[#state.missing+1]={path=path,tpl=state.tree[path],count=0,reason=state.reasons[path]}
        end
    end
    state.eject=withoutClip==true
    state.final,state.current,state.changes=state.tree,current,#state.steps
    return state
end

function P.build(player,weapon,key,draft,main,nested,attached,picks)
    local current,rows={},{}
    if weapon then
        current=R.tree(weapon)
        for path,item in pairs(R.parts(weapon)) do rows[path]=A.record(item) or {tpl=current[path],id=item:getID()} end
    end
    local function solve(withoutClip)
        local plan=run(player,weapon,key,draft,current,rows,main,nested,attached,picks,withoutClip)
        local blockers={}
        for _,missing in ipairs(plan.missing) do
            if missing.reason=='conflict' then
                for path,tpl in pairs(current) do
                    if tpl~=draft[path] and not C.isClip(tpl) and plan.final[path]==tpl then
                        if listsConflict(tpl,missing.tpl) or listsConflict(missing.tpl,tpl) then blockers[path]=true end
                    end
                end
            end
        end
        -- Trial removals are safe only when every requested replacement can follow.
        -- Try the deepest blocker first so an unrelated assembly can stay intact.
        local ordered=paths(blockers)
        local clear={}
        for i=#ordered,1,-1 do
            clear[#clear+1]=ordered[i]
            local trial=run(player,weapon,key,draft,current,rows,main,nested,attached,picks,withoutClip,clear)
            if #trial.missing==0 then return trial end
        end
        return plan
    end
    local plan=solve(false)
    if plan.magazineConflict and C.isClip(current.mod_magazine) then
        local withoutClip=solve(true)
        if #withoutClip.missing<#plan.missing and withoutClip.changes>0 then plan=withoutClip end
    end
    return plan
end

function P.token(plan)
    local token={tostring(plan.eject)}
    for _,step in ipairs(plan.steps) do
        local source=step.source
        token[#token+1]=table.concat({step.mode,step.path,step.expectedTarget,step.keep or '',step.retain or '',
            source and source.id or '',source and source.path or '',source and source.info.signature or '',
            tostring(source and source.container),tostring(source and source.base)},':')
    end
    for _,row in ipairs(plan.missing) do token[#token+1]=table.concat({row.path,row.tpl,row.reason},':') end
    return table.concat(token,'|')
end

return P
