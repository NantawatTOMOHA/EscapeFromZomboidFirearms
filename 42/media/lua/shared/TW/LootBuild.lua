-- Builds and kits of found weapons, without PZ objects.
-- Presets: 1 base build, 2 vanilla Tarkov presets (default x3), 3 with
-- BotBuildShare % a donor/bot build. Bot builds use SPT pools as primary and a
-- validated graph pass over allowed D.items slots (with sqrt-smoothed weights and
-- rollback on unsatisfied required slots) so non-preset parts and exchangeable
-- internal magazines appear naturally on donor weapons.
local D=require('TW/Data')
local C=require('TW/Core')
local Loot=require('TW/Loot')
local Sort=require('TW/Sort')
local LD=Loot.data
local B={stats={botBuilds=0,botFallbacks=0}}

-- Bot data (TW/Data/LootBots_<group>: parent|slot|tpl,tpl;...), parsed once per group
-- using plain string.find to avoid Kahlua2 stdlib.lua double-scanning string.gmatch.
local BOTS={}
local function bots(group)
    if BOTS[group] then return BOTS[group] end
    local raw=require('TW/Data/LootBots_'..group)
    local mods={}
    local s=raw.mods
    local len=#s
    local pos=1
    local find,sub=string.find,string.sub
    while pos<=len do
        local semi=find(s,';',pos,true)
        local stop=semi and (semi-1) or len
        if stop>=pos then
            local p1=find(s,'|',pos,true)
            if p1 and p1<=stop and p1>pos then
                local p2=find(s,'|',p1+1,true)
                if p2 and p2<=stop and p2>p1+1 then
                    local parent=sub(s,pos,p1-1)
                    local slot=sub(s,p1+1,p2-1)
                    local pm=mods[parent]
                    if not pm then pm={}; mods[parent]=pm end
                    local tpls={}
                    local n=0
                    local lp=p2+1
                    while lp<=stop do
                        local comma=find(s,',',lp,true)
                        if not comma or comma>stop then
                            n=n+1; tpls[n]=sub(s,lp,stop)
                            break
                        end
                        if comma>lp then
                            n=n+1; tpls[n]=sub(s,lp,comma-1)
                        end
                        lp=comma+1
                    end
                    pm[slot]=tpls
                end
            end
        end
        if not semi then break end
        pos=semi+1
    end
    BOTS[group]={mods=mods,chances=raw.chances}
    return BOTS[group]
end
B.bots=bots

-- Weapons absent from one bot group fall back to the merged SPT bot pool ('any').
local function merged()
    return bots('any')
end

local function slotChance(chances,name)
    local v=chances[name]
    if v==nil then v=chances[(string.gsub(name,'_%d+$',''))] end
    return v or 0
end

local function partSqrtWeight(tpl,item)
    local meta=LD.partMeta and LD.partMeta[tpl]
    local model=(LD.partModels and LD.partModels[tpl]) or (meta and meta.model) or tpl
    local sqrtW=(meta and meta.sqrtW)
        or (LD.partMeta and LD.partMeta[model] and LD.partMeta[model].sqrtW)
        or math.sqrt(math.max(1,(LD.partModelWeights and LD.partModelWeights[model]) or (item and item.lw) or 1))
    local colours=(meta and meta.colourCount) or 1
    return sqrtW/math.max(1,colours)
end

local function buildCandidateWeight(key,tpl,o,ctx,share)
    local item=D.items[tpl]
    if not item or item.isRoot then return 0 end
    if item.clip then
        local full=C.clipType(key,tpl)
        local row=LD.magazines and LD.magazines[full]
        local w=(row and row.w) or item.lw or 1
        return math.sqrt(math.max(1,w))
    end
    local meta=LD.partMeta and LD.partMeta[tpl]
    local group=(meta and meta.group) or (item.internalMagazine and 'other') or LD.partGroups[item.category] or 'other'
    local optMult=o[LD.partOption[group] or 'PartsOther']
    if optMult==nil then optMult=1 end
    if optMult<=0 then return 0 end
    local launcher=LD.launcherParts and LD.launcherParts[tpl]
    if launcher then
        optMult=optMult*(o['Cal_'..launcher.calibre] or 1)*Loot.launcherOutside(ctx,o)
        local p=launcher.pact and 1 or 0
        optMult=optMult*(p*share+(1-p)*(1-share))
        if optMult<=0 then return 0 end
    end
    return partSqrtWeight(tpl,item)*optMult
end

-- Sample up to `limit` distinct templates without replacement, weighted by `entry.w`.
local function weightedOrder(entries,rng,limit)
    local n=#entries
    if n==0 then return {} end
    local pool,total={},0
    for i=1,n do
        local e=entries[i]
        pool[i]={tpl=e.tpl,w=e.w}
        total=total+e.w
    end
    local out={}
    local take=math.min(n,limit or n)
    for _=1,take do
        if total<=0 then break end
        local r=rng()*total
        local chosen=#pool
        for i=1,#pool do
            r=r-pool[i].w
            if r<0 then chosen=i; break end
        end
        local picked=pool[chosen]
        out[#out+1]=picked.tpl
        total=total-picked.w
        pool[chosen]=pool[#pool]
        pool[#pool]=nil
    end
    return out
end

local function donorSlotChance(parentItem,slot,chances,o,ctx)
    if slot.required or slot.name=='mod_magazine' then return 100 end
    if slot.name=='mod_launcher' then
        local base=slotChance(chances,'mod_launcher')
        if base<=0 and (ctx=='army' or ctx=='swat' or ctx=='cachesLate') then base=5 end
        return math.min(100,base*(o.ClassLauncher or 1)*Loot.launcherOutside(ctx,o))
    end
    if parentItem.category=='Mount' and string.sub(slot.name,1,9)=='mod_scope' then
        return (o.PartsOptics or 1)>0 and 85 or 0
    end
    local ch=slotChance(chances,slot.name)
    if ch<=0 then ch=25 end
    return ch
end

-- A donor/bot build of a weapon, or nil and a reason. Keeps SPT bot pools primary and
-- layers a validated graph pass over allowed D.items slots using sqrt-smoothed weights
-- (respecting Parts*, MilitaryOutside and Pact*, with rollback on unsatisfied required slots).
function B.botBuild(key,group,rng,o,ctx,people)
    if key=='RSHG2' or not D.weapons[key] then return nil,'noBotData' end
    local root=D.weapons[key].tpl
    local data=bots(group)
    if not data.mods[root] then data=merged() end
    o=o or Loot.options()
    ctx=ctx or (group=='army' and 'army' or group=='police' and 'police' or 'civil')
    local share=Loot.pactShare(ctx,o,people)
    local presetDefault=C.presetTree(key)
    local tree={}

    local function fill(tpl,prefix,depth)
        if depth>8 then return true end
        local item=D.items[tpl]
        -- Fill required slots before mod_magazine and optional slots so an optional
        -- accessory cannot block a later required slot with a conflict.
        local ordered={}
        for _,slot in ipairs(item.slots or {}) do
            if slot.required then ordered[#ordered+1]=slot end
        end
        for _,slot in ipairs(item.slots or {}) do
            if not slot.required and slot.name=='mod_magazine' then ordered[#ordered+1]=slot end
        end
        for _,slot in ipairs(item.slots or {}) do
            if not slot.required and slot.name~='mod_magazine' then ordered[#ordered+1]=slot end
        end
        for _,slot in ipairs(ordered) do
            local path=prefix=='' and slot.name or prefix..'/'..slot.name
            if item.frames and item.frames[slot.name] and #slot.allowed>0 then
                local allowedSet,graphPool={},{}
                for _,t in ipairs(slot.allowed) do
                    if D.items[t] then
                        allowedSet[t]=true
                        local w=buildCandidateWeight(key,t,o,ctx,share)
                        if w>0 then graphPool[#graphPool+1]={tpl=t,w=w} end
                    end
                end
                local botPool={}
                local pool=data.mods[tpl] and data.mods[tpl][slot.name]
                if pool then
                    local seenBot={}
                    for _,t in ipairs(pool) do
                        if allowedSet[t] and not seenBot[t] then
                            seenBot[t]=true
                            local w=buildCandidateWeight(key,t,o,ctx,share)
                            if w>0 then botPool[#botPool+1]={tpl=t,w=w} end
                        end
                    end
                end
                local isMag=slot.name=='mod_magazine'
                local ch=donorSlotChance(item,slot,data.chances,o,ctx)
                local wanted=slot.required or isMag or (#graphPool>0 and ch>0 and rng()*100<ch)
                if wanted and not tree[path] then
                    local useBot=#botPool>0 and rng()<0.60
                    local primary=useBot and botPool or graphPool
                    local limit=(slot.required or isMag) and 8 or 4
                    local tried={}
                    local function tryPool(entries,maxTries)
                        for _,t in ipairs(weightedOrder(entries,rng,maxTries)) do
                            if not tried[t] then
                                tried[t]=true
                                local nextTree=C.install(key,tree,path,t)
                                if nextTree then
                                    local saved=tree
                                    tree=nextTree
                                    if fill(t,path,depth+1) then return true end
                                    tree=saved
                                end
                            end
                        end
                        return false
                    end
                    local ok=tryPool(primary,limit)
                    if not ok and (slot.required or isMag) and useBot and #graphPool>#botPool then
                        tryPool(graphPool,limit)
                    end
                end
                if (slot.required or isMag) and not tree[path] then
                    -- Deterministic fallback when random candidates conflicted with installed parts
                    -- (e.g. G36 magwell, M700/Mosin stock) or optional sliders emptied a required slot.
                    local fallback={}
                    local defTpl=presetDefault[path]
                    if defTpl and allowedSet[defTpl] then fallback[#fallback+1]=defTpl end
                    local rest,restW={},{}
                    for _,t in ipairs(slot.allowed) do
                        if t~=defTpl and allowedSet[t] then
                            rest[#rest+1]=t
                            restW[t]=partSqrtWeight(t,D.items[t])
                        end
                    end
                    Sort.by(rest,function(a,b)
                        local wa,wb=restW[a],restW[b]
                        if wa~=wb then return wa>wb end
                        return a<b
                    end)
                    for _,t in ipairs(rest) do fallback[#fallback+1]=t end
                    for _,t in ipairs(fallback) do
                        local nextTree=C.install(key,tree,path,t)
                        if nextTree then
                            local saved=tree
                            tree=nextTree
                            if fill(t,path,depth+1) then break end
                            tree=saved
                        end
                    end
                end
                if slot.required and not tree[path] then return false end
            elseif slot.required and not tree[path] then
                return false
            end
        end
        return true
    end

    if not fill(root,'',0) then return nil,'requiredSlot' end
    local ok,reason=C.validate(key,tree)
    if not ok then return nil,reason end
    if #C.requiredMissing(key,tree)>0 then return nil,'requiredMissing' end
    return tree
end

-- A vanilla preset by weight (default 3, others 1).
function B.preset(key,rng)
    local weights=LD.presets[key]
    local names,total={},0
    for name,w in pairs(weights) do names[#names+1]=name; total=total+w end
    Sort.values(names)
    local r=rng()*total
    for i=1,#names do
        local name=names[i]
        r=r-weights[name]
        if r<0 then return name end
    end
    return names[#names]
end

-- The build of a found weapon: tree, source ('default', 'preset:<name>', 'bot:<group>').
function B.treeFor(key,group,o,rng,ctx,people)
    local weapon=D.weapons[key]
    if o.Presets<=1 then return C.presetTree(key),'default' end
    if o.Presets>=3 and rng()*100<o.BotBuildShare then
        local tree=B.botBuild(key,group,rng,o,ctx,people)
        if tree then
            B.stats.botBuilds=B.stats.botBuilds+1
            return tree,'bot:'..group
        end
        B.stats.botFallbacks=B.stats.botFallbacks+1
    end
    local name=B.preset(key,rng)
    if name==weapon.defaultPreset then return C.presetTree(key),'default' end
    return C.presetTree(key,name),'preset:'..name
end

-- Expected number n -> floor(n) + 1 with probability n - floor(n).
function B.count(n,rng)
    local whole=math.floor(n)
    if rng()<n-whole then whole=whole+1 end
    return whole
end

local function magazineTier(full,item)
    local row=LD.magazines and LD.magazines[full]
    if row and row.tier then return row.tier end
    local cap=item and item.capacity or 0
    if cap>=65 then return 'drum' elseif cap>=35 then return 'ext' end
    return 'std'
end

local function magazineWeight(full,item)
    local row=LD.magazines and LD.magazines[full]
    if row and row.w then return row.w end
    return item and item.lw or 0
end

-- Detachable magazines of a weapon compatible with the weapon's current assembly tree.
-- When tree is given, validates the base assembly once and checks slot membership, copy limits
-- and mutual ConflictingItems directly (returning empty when a built-in internalMagazine
-- occupies mod_magazine, as on default SKS/Mosin). Preserves backward compatibility when tree is omitted.
function B.magazineChoices(key,tree)
    local weapon=D.weapons[key]
    if not weapon or not weapon.magazines or #weapon.magazines==0 then return {},0 end
    local allowedSet,installedSet,installedCount,blockedByInstalled
    local items=D.items
    if tree~=nil then
        local rootTpl=weapon.tpl
        local magPath,magDef
        local function scanMagSlot(parentTpl,parentPath)
            local def=items[parentTpl]
            local frames=def and def.frames
            local slots=def and def.slots
            if not (frames and slots) then return end
            for i=1,#slots do
                local sl=slots[i]
                if sl.name=='mod_magazine' and #sl.allowed>0 and frames.mod_magazine then
                    local p=parentPath=='' and 'mod_magazine' or (parentPath..'/mod_magazine')
                    if not magPath or p<magPath then magPath,magDef=p,sl end
                end
            end
        end
        scanMagSlot(rootTpl,'')
        for path,tpl in pairs(tree) do scanMagSlot(tpl,path) end
        if not magPath then return {},0 end
        local installed=tree[magPath]
        if installed and not C.isClip(installed) then return {},0 end
        local baseTree={}
        for path,tpl in pairs(tree) do
            if path~=magPath then baseTree[path]=tpl end
        end
        if not C.validate(key,baseTree) then return {},0 end
        allowedSet={}
        local allowed=magDef.allowed
        for i=1,#allowed do allowedSet[allowed[i]]=true end
        installedSet={[rootTpl]=true}
        installedCount={}
        for _,tpl in pairs(baseTree) do
            installedSet[tpl]=true
            installedCount[tpl]=(installedCount[tpl] or 0)+1
        end
        blockedByInstalled={}
        for instTpl in pairs(installedSet) do
            local ci=items[instTpl] and items[instTpl].ConflictingItems
            if ci then
                for i=1,#ci do
                    local c=ci[i]
                    if c~=instTpl then blockedByInstalled[c]=true end
                end
            end
        end
    end
    local list,total={},0
    local mags=weapon.magazines
    local types=D.types
    for i=1,#mags do
        local full=mags[i]
        local meta=types[full]
        local tpl=meta and meta.tpl
        local item=tpl and items[tpl]
        if item and item.clip then
            local compatible=true
            if tree~=nil then
                if not allowedSet[tpl] or blockedByInstalled[tpl]
                    or ((installedCount[tpl] or 0)+1)>(item.copies or 1) then
                    compatible=false
                else
                    local ci=item.ConflictingItems
                    if ci then
                        for j=1,#ci do
                            local c=ci[j]
                            if c~=tpl and installedSet[c] then compatible=false; break end
                        end
                    end
                end
            end
            if compatible then
                local w=magazineWeight(full,item)
                if w>0 then
                    list[#list+1]={type=full,tpl=tpl,w=w,tier=magazineTier(full,item),capacity=item.capacity}
                    total=total+w
                end
            end
        end
    end
    return list,total
end

-- Packs of the weapon's calibre by context-aware round weight (ordinary round by
-- VanillaAmmo; with "Only plain rounds" only plain rounds).
function B.packChoice(key,o,rng,ctx)
    local rows=Loot.rows(D.weapons[key].ammoKey,o,ctx)
    if not rows or #rows==0 then return nil end
    local total=0
    for _,r in ipairs(rows) do total=total+r.w end
    if total<=0 then return nil end
    local r=rng()*total
    for _,row in ipairs(rows) do
        r=r-row.w
        if r<0 then return Loot.roundItem(row,'box',o) end
    end
    return Loot.roundItem(rows[#rows],'box',o)
end

local function pactField(e) return e.pact end

-- Parts that fit a free or occupied slot of the assembly (including exchangeable
-- internalMagazine parts), emitting 3-step Role -> sqrt(Model) -> 1/K Colour fields.
-- people: the NATO / Warsaw Pact scope of a person's inventory (TW/Loot.pactScope), nil for loot.
function B.partChoices(key,tree,o,ctx,people)
    local seen,list,total={}, {}, 0
    local nList=0
    local hasPact=false
    local items=D.items
    local partMeta=LD.partMeta
    local partModels=LD.partModels
    local partModelWeights=LD.partModelWeights
    local partGroups=LD.partGroups
    local partOption=LD.partOption
    local launcherParts=LD.launcherParts
    local partsMult=o.Parts or 1
    local function scanParent(parentTpl)
        local pItem=items[parentTpl]
        local frames=pItem and pItem.frames
        local slots=pItem and pItem.slots
        if not (frames and slots) then return end
        for si=1,#slots do
            local slot=slots[si]
            local allowed=slot.allowed
            if #allowed>0 and frames[slot.name] then
                for ai=1,#allowed do
                    local tpl=allowed[ai]
                    if not seen[tpl] then
                        local item=items[tpl]
                        if item and not item.isRoot and not item.clip and item.lw then
                            seen[tpl]=true
                            local meta=partMeta and partMeta[tpl]
                            local group=(meta and meta.group) or (item.internalMagazine and 'other') or partGroups[item.category] or 'other'
                            local scale=(o[partOption[group] or 'PartsOther'] or 1)*partsMult
                            local launcher=launcherParts and launcherParts[tpl]
                            local pact
                            if launcher then
                                scale=scale*(o['Cal_'..launcher.calibre] or 1)*Loot.launcherOutside(ctx,o)
                                pact=launcher.pact==true
                                hasPact=true
                            end
                            if scale>0 then
                                local role=(meta and meta.role) or item.category
                                local model=(partModels and partModels[tpl]) or (meta and meta.model) or tpl
                                local sqrtW=(meta and meta.sqrtW)
                                    or (partMeta and partMeta[model] and partMeta[model].sqrtW)
                                    or math.sqrt(math.max(0,(partModelWeights and partModelWeights[model]) or item.lw))
                                local colourCount=(meta and meta.colourCount) or 1
                                local w=sqrtW*scale
                                nList=nList+1
                                list[nList]={
                                    type=item.pz,tpl=tpl,w=w,scale=scale,group=group,
                                    role=role,model=model,sqrtW=sqrtW,colourCount=colourCount,pact=pact,
                                }
                                total=total+w
                            end
                        end
                    end
                end
            end
        end
    end
    scanParent(C.root(key))
    for _,tpl in pairs(tree) do scanParent(tpl) end
    Sort.byField(list,'tpl',nList)
    if hasPact then
        -- Underbarrel launchers share their sides by the slider of the scope (TW/Loot.applySides).
        list,total=Loot.applySides(list,Loot.pactShare(ctx,o,people),pactField)
        for i=1,#list do
            local e=list[i]
            if e.pact~=nil and e.sqrtW and e.sqrtW>0 then e.scale=e.w/e.sqrtW end
        end
    end
    return list,total
end

-- Kit of a found weapon: what to add next to it. engine = what the game already made for it
-- ({mags, boxes, loaded}); it counts against the expected numbers. Optional magCache receives
-- {mags, total} so container fill avoids recomputing magazineChoices for companion magazines.
function B.kit(key,tree,o,rng,engine,ctx,people,seen,magCache)
    engine=engine or {mags=0,boxes=0,loaded=0}
    local kit={mags={},packs={},parts={},partTpls={},partGroups={}}
    -- A fresh disposable is initialized by TWLaunchers.onCreate. The rocket is
    -- never a loose companion and the Loaded slider cannot create an empty tube.
    if key=='RSHG2' then kit.loaded=1; return kit end
    if engine.loaded and engine.loaded>0 then kit.loaded=engine.loaded
    elseif rng()*100<o.Loaded then kit.loaded=LD.kits.loadedMin+rng()*(LD.kits.loadedMax-LD.kits.loadedMin) end
    local mags,mtotal=B.magazineChoices(key,tree)
    if magCache then magCache.mags,magCache.total=mags,mtotal end
    if mtotal>0 then
        for _=1,math.max(0,B.count(o.SpareMagazines,rng)-(engine.mags or 0)) do
            local m=Loot.pick(mags,mtotal,rng)
            kit.mags[#kit.mags+1]={
                type=m.type,tpl=m.tpl,tier=m.tier,
                loaded=rng()*100<o.Loaded and LD.kits.loadedMin+rng()*(LD.kits.loadedMax-LD.kits.loadedMin) or 0,
            }
        end
    end
    local packCount=math.max(0,B.count(o.AmmoWithWeapon,rng)-(engine.boxes or 0))
    if packCount>0 then
        local pack=B.packChoice(key,o,rng,ctx)
        if pack then
            for _=1,packCount do kit.packs[#kit.packs+1]=pack end
        end
    end
    local count=B.count(o.KitParts,rng)
    if count>0 then
        local parts,ptotal=B.partChoices(key,tree,o,ctx,people)
        if ptotal<=0 then return kit end
        local roles,total=Loot.kitPartRoles(parts)
        if total<=0 then return kit end
        local prior={}
        if seen then
            for role,rank in pairs(seen) do if type(rank)=='number' then prior[role]=rank end end
            kit.partRanks={}
        end
        for _=1,count do
            local p,role,rank=Loot.pickKitPart(roles,total,rng,prior)
            kit.parts[#kit.parts+1]=p.type
            kit.partTpls[#kit.partTpls+1]=p.tpl
            kit.partGroups[#kit.partGroups+1]=p.group
            if kit.partRanks then kit.partRanks[#kit.parts]={role=role,rank=rank} end
        end
    end
    return kit
end

return B
