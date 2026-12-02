-- Couple two paid attachment slots without changing either slot's marginal distribution,
-- and supply compatible 1st-level mount bases for strict-mount optics and 2nd-level mounts.
local C=require('TW/Core')
local D=C.data
local LD=require('TW/Data/Loot')
local P={}
local optics={AssaultScope=true,OpticScope=true,Collimator=true,CompactCollimator=true,SpecialScope=true}
P.handguardParts={Foregrip=true,TacticalCombo=true,Flashlight=true}
local needsMount,needsBaseMount,links,eligible,mountBases

local function index()
    if links then return end
    needsMount,needsBaseMount,links,eligible,mountBases={},{},{},{},{}
    local mounted,direct,mountOnMount,mountDirect={},{},{},{}
    for _,item in pairs(D.items) do
        for _,slot in ipairs(item.slots or {}) do
            if item.frames and item.frames[slot.name] then
                local isMount=item.category=='Mount'
                for _,tpl in ipairs(slot.allowed) do
                    local child=D.items[tpl]
                    if child then
                        if optics[child.category] then
                            (isMount and mounted or direct)[tpl]=true
                        elseif child.category=='Mount' then
                            (isMount and mountOnMount or mountDirect)[tpl]=true
                        end
                    end
                end
            end
        end
    end
    for tpl in pairs(mounted) do needsMount[tpl]=not direct[tpl] end
    for tpl in pairs(mountOnMount) do needsBaseMount[tpl]=not mountDirect[tpl] end
    for tpl,item in pairs(D.items) do
        local category=item.category
        if category=='Mount' or category=='Receiver' or category=='Handguard' then
            local found,baseRecorded={},{}
            for _,slot in ipairs(item.slots or {}) do
                if item.frames and item.frames[slot.name] then
                    for _,child in ipairs(slot.allowed) do
                        local part=D.items[child]
                        local strictDependent=category=='Mount' and (needsMount[child] or needsBaseMount[child])
                        local relevant=part and (strictDependent
                            or category=='Receiver' and part.category=='Mount'
                            or category=='Handguard' and P.handguardParts[part.category])
                        if relevant and C.validatePart(tpl,{[slot.name]=child}) then
                            if not found[child] then
                                found[child]=true
                                eligible[tpl]=true
                                links[tpl]=links[tpl] or {}
                                links[child]=links[child] or {}
                                links[tpl][#links[tpl]+1]=child
                                links[child][#links[child]+1]=tpl
                            end
                            -- Record 1st-level mount bases for strict-mount optics and 2nd-level mounts.
                            if strictDependent and item.lw and not needsBaseMount[tpl] and not baseRecorded[child] then
                                baseRecorded[child]=true
                                mountBases[child]=mountBases[child] or {}
                                mountBases[child][#mountBases[child]+1]={tpl=tpl,slot=slot.name}
                            end
                        end
                    end
                end
            end
        end
    end
    for _,peers in pairs(links) do table.sort(peers) end
    for _,bases in pairs(mountBases) do
        table.sort(bases,function(a,b)
            if a.tpl~=b.tpl then return a.tpl<b.tpl end
            return a.slot<b.slot
        end)
    end
end

function P.requiresMount(tpl) index(); return needsMount[tpl]==true end
function P.requiresBaseMount(tpl) index(); return needsBaseMount[tpl]==true end
function P.requiresParentMount(tpl) index(); return needsMount[tpl]==true or needsBaseMount[tpl]==true end
function P.eligibleBase(tpl) index(); return eligible[tpl]==true end
function P.compatibleBases(childTpl) index(); return mountBases[childTpl] or {} end

-- Pick one compatible 1st-level Mount base for a strict-mount optic or 2nd-level mount,
-- weighted by sqrt-smoothed model weight and mount factors. Respects sandbox multipliers
-- and returns nil whenever Parts, PartsOther or the child's own category is disabled.
function P.pickCompanionBase(childTpl,o,rng,ctx,people)
    if not o or (o.Parts or 0)<=0 or (o.PartsOther or 0)<=0 then return nil end
    local childItem=D.items[childTpl]
    if not childItem then return nil end
    local childMeta=LD.partMeta and LD.partMeta[childTpl]
    local childGroup=(childMeta and childMeta.group) or (childItem.internalMagazine and 'other') or LD.partGroups[childItem.category] or 'other'
    if (o[LD.partOption[childGroup] or 'PartsOther'] or 0)<=0 then return nil end
    index()
    local bases=mountBases[childTpl]
    if not bases or #bases==0 then return nil end
    local list,total={},0
    local partMeta=LD.partMeta
    local partModels=LD.partModels
    local partModelWeights=LD.partModelWeights
    local mountFactors=LD.mountModelFactors
    for _,entry in ipairs(bases) do
        local item=D.items[entry.tpl]
        if item and item.lw and not item.isRoot and not item.clip then
            local meta=partMeta and partMeta[entry.tpl]
            local model=(partModels and partModels[entry.tpl]) or (meta and meta.model) or entry.tpl
            local sqrtW=(meta and meta.sqrtW)
                or (partMeta and partMeta[model] and partMeta[model].sqrtW)
                or math.sqrt(math.max(0,(partModelWeights and partModelWeights[model]) or item.lw))
            local colours=(meta and meta.colourCount) or 1
            local w=(sqrtW/math.max(1,colours))*(mountFactors and mountFactors[model] or 1)
            if w>0 then
                list[#list+1]={tpl=entry.tpl,type=item.pz,slot=entry.slot,category=item.category,group='other',w=w}
                total=total+w
            end
        end
    end
    if total<=0 then return nil end
    rng=rng or function() return ZombRand(1000000)/1000000 end
    local r=rng()*total
    for _,cand in ipairs(list) do
        r=r-cand.w
        if r<0 then return {tpl=cand.tpl,type=cand.type,slot=cand.slot,category=cand.category,group=cand.group} end
    end
    local last=list[#list]
    return {tpl=last.tpl,type=last.type,slot=last.slot,category=last.category,group=last.group}
end

function P.canPair(base,child)
    index()
    local peers=links[base]
    local lo,hi=1,peers and #peers or 0
    while lo<=hi do
        local mid=math.floor((lo+hi)/2)
        if peers[mid]==child then return true end
        if peers[mid]<child then lo=mid+1 else hi=mid-1 end
    end
    return false
end

-- Flatten the existing role -> model -> colour intervals in that same order.
local function probabilities(group)
    local list,byTpl={},{}
    if not group or not group.roleWeight or group.roleWeight<=0 then return list,byTpl end
    local function add(entry,role,model,p,loose)
        local cell={entry=entry,role=role,model=model,p=p,left=p,loose=loose}
        list[#list+1]=cell
        byTpl[(loose and 'loose:' or '')..entry.tpl]=cell
    end
    for _,role in ipairs(group.roles) do
        for _,model in ipairs(role.models) do
            local p=model.w/group.roleWeight/#model.variants
            for _,entry in ipairs(model.variants) do
                local reserve=LD.looseMountReserve[entry.tpl]
                add(entry,role,model,p*(1-(reserve or 0)),false)
                if reserve then add(entry,role,model,p*reserve,true) end
            end
        end
    end
    return list,byTpl
end

local function prefix(cells)
    local sum=0
    for _,cell in ipairs(cells) do
        cell.start=sum
        sum=sum+cell.left
        cell.finish=sum
    end
    return sum
end

function P.transport(first,second)
    index()
    local a,byA=probabilities(first)
    local b,byB=probabilities(second)
    local order={}
    for _,cell in ipairs(a) do
        if not cell.loose and links[cell.entry.tpl] then order[#order+1]=cell end
    end
    -- Give specialised parts first access to their few partners. Entries sharing
    -- a base distribute its remaining probability between them in proportion.
    table.sort(order,function(x,y)
        local nx,ny=#links[x.entry.tpl],#links[y.entry.tpl]
        return nx<ny or nx==ny and x.entry.tpl<y.entry.tpl
    end)
    for _,row in ipairs(order) do
        local peers=links[row.entry.tpl]
        local supply=0
        for _,tpl in ipairs(peers) do
            local col=byB[tpl]
            if col then supply=supply+col.left end
        end
        if supply>0 then
            local take=math.min(row.left/supply,1)
            local edges={}
            for _,tpl in ipairs(peers) do
                local col=byB[tpl]
                if col and col.left>0 then
                    local mass=col.left*take
                    edges[#edges+1]={col=col,mass=mass}
                    col.left=col.left-mass
                    row.left=row.left-mass
                end
            end
            row.left=math.max(0,row.left)
            row.edges=edges
        end
    end
    prefix(a)
    return {byA=byA,cols=b,residual=prefix(b)}
end

-- Fill callers normally build fresh option objects. The last identical sandbox
-- configuration may share plans; the place and pact scope remain distinct.
local previous,plans
local function plan(o,key,first,second)
    if not o._cache.attachmentPlans then
        local same=previous~=nil
        for _,option in ipairs(LD.options) do
            if not same or previous[option.id]~=o[option.id] then same=false; break end
        end
        if not same then
            previous,plans={},{}
            for _,option in ipairs(LD.options) do previous[option.id]=o[option.id] end
        end
        o._cache.attachmentPlans=plans
    end
    local cache=o._cache.attachmentPlans
    if not cache[key] then cache[key]=P.transport(first,second) end
    return cache[key]
end

local function partner(first,second,o,key,rng)
    local joint=plan(o,key..':'..first.group.group..':'..second.group,first.group,second)
    local row=joint.byA[(first.loose and 'loose:' or '')..first.tpl]
    if not row or #joint.cols==0 then return nil end
    local draw=rng()*row.p
    for _,edge in ipairs(row.edges or {}) do
        if draw<edge.mass then return edge.col,draw/edge.mass end
        draw=draw-edge.mass
    end
    if joint.residual<=0 then
        local edges=row.edges
        if edges and #edges>0 then return edges[#edges].col,0.5 end
        return nil
    end
    -- Rotating the remaining equal-width probability interval for same-group
    -- pairs discourages repeats. An independent component keeps repeats possible.
    local rank=rng()
    local target=rank*joint.residual
    if first.group.group==second.group and joint.residual>0 then
        if rank<0.90 then
            target=(row.start+draw+joint.residual*0.5)%joint.residual
        else
            target=(rank-0.90)/0.10*joint.residual
        end
    end
    local lo,hi=1,#joint.cols
    while lo<hi do
        local mid=math.floor((lo+hi)/2)
        if target<joint.cols[mid].finish then hi=mid else lo=mid+1 end
    end
    local col=joint.cols[lo]
    -- A weighted pick already contains a uniform position inside the chosen
    -- interval. Carry that position to the next model roll without advancing RNG.
    local within=col.left>0 and (target-col.start)/col.left or 0.5
    return col,within
end

-- Only the first unrestricted draw of each group can seed a pair. Later repeat-
-- adjusted draws keep the existing per-model policy. Eligibility to pair slots
-- depends on their source groups, never on which lucky item the first slot drew.
function P.pick(seen,group,o,scope,rng)
    if not seen or not (group.group=='optics' or group.group=='other' or group.group=='light') then return end
    seen._partners=seen._partners or {}
    local pending=seen._partners[scope]
    if not pending or pending.policy~=o._cache then
        pending={counts={},policy=o._cache}
        seen._partners[scope]=pending
    end
    local name=group.group
    pending.counts[name]=(pending.counts[name] or 0)+1
    local first
    if name=='other' then first=pending.optics or pending.light or pending.other
    else first=pending.other end
    if first and (pending.counts[name]==1 or first.group.group==name and pending.counts[name]==2) then
        pending[first.group.group]=nil
        local chosen,within=partner(first,group,o,scope,rng)
        if chosen and chosen.role.w>0 then
            local rank=(chosen.model.start+within*chosen.model.w)/chosen.role.w
            return chosen.role,chosen.model,chosen.entry,nil,chosen.loose,rank
        end
    end
    if pending.counts[name]==1 then return nil,nil,nil,pending end
end

return P
