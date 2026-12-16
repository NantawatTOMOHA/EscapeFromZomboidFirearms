-- Loot tables of plan 0.9.x (docs/PLAN_LOOT_RU.md 3.4, D1-D2, D10): one pass on
-- OnPostDistributionMerge over ProceduralDistributions, SuburbsDistributions (rooms, zombie
-- outfits, bags) and VehicleDistributions. Every vanilla anchor entry gets a ticket entry
-- (TW/Loot: representative mod item, the anchor's weight times the options); then the vanilla
-- firearms and ammunition are halved or removed by VanillaFirearms / VanillaAmmo. Ticket
-- weights are taken before the vanilla pass, so "Do not spawn" leaves the same Tarkov total.
-- Last, every list is ordered by AmmoFirst / AttachmentsFirst (0.9.7).
require('TW/Loot')
local Loot=require('TW/Loot')
local okSort,Sort=pcall(require,'TW/Sort')
local sortValues=okSort and Sort and Sort.values or function(a,n)
    n=n or #a
    if n<2 then return a end
    local sorted=true
    for i=2,n do if a[i]<a[i-1] then sorted=false; break end end
    if sorted then return a end
    table.sort(a)
    return a
end

local TWLootTables={}
TWLootTables.lastReport=nil

local function sortedKeys(t)
    local strings,numbers={},{}
    for k in pairs(t) do
        if type(k)=='string' then strings[#strings+1]=k elseif type(k)=='number' then numbers[#numbers+1]=k end
    end
    sortValues(strings)
    sortValues(numbers)
    for i=1,#numbers do strings[#strings+1]=numbers[i] end
    return strings
end

-- Loot lists in a fixed order (Kahlua and Lua 5.1 iterate hashes differently): string keys
-- before numeric ones, so VehicleDistributions.PoliceTruckBed is reached by its own name
-- before the vehicle table at index 1. A table or an items array shared by several paths
-- (vanilla bags share one items array between containers) is visited once.
function TWLootTables.collect(roots)
    local seen,out={},{}
    local function walk(t,path,depth)
        if type(t)~='table' or seen[t] or depth>12 then return end
        seen[t]=true
        if type(t.items)=='table' and not seen[t.items] then
            seen[t.items]=true
            out[#out+1]={path=path,items=t.items}
        end
        local singleKey,singleVal
        local strings,numbers
        local nStr,nNum=0,0
        for k,v in pairs(t) do
            if k~='items' and k~='procList' and type(v)=='table' then
                local kt=type(k)
                if kt=='string' then
                    if nStr==0 and nNum==0 and singleKey==nil then
                        singleKey,singleVal=k,v
                    else
                        if not strings then
                            strings={}
                            if singleKey~=nil then
                                if type(singleKey)=='string' then nStr=1;strings[1]=singleKey
                                else numbers={singleKey};nNum=1 end
                                singleKey,singleVal=nil,nil
                            end
                        end
                        nStr=nStr+1;strings[nStr]=k
                    end
                elseif kt=='number' then
                    if nStr==0 and nNum==0 and singleKey==nil then
                        singleKey,singleVal=k,v
                    else
                        if not numbers then
                            numbers={}
                            if singleKey~=nil then
                                if type(singleKey)=='string' then strings={singleKey};nStr=1
                                else nNum=1;numbers[1]=singleKey end
                                singleKey,singleVal=nil,nil
                            end
                        end
                        nNum=nNum+1;numbers[nNum]=k
                    end
                end
            end
        end
        if singleKey~=nil then
            walk(singleVal,path..'/'..tostring(singleKey),depth+1)
            return
        end
        if strings then
            if nStr>1 then sortValues(strings,nStr) end
            for i=1,nStr do local k=strings[i];walk(t[k],path..'/'..k,depth+1) end
        end
        if numbers then
            if nNum>1 then sortValues(numbers,nNum) end
            for i=1,nNum do local k=numbers[i];walk(t[k],path..'/'..tostring(k),depth+1) end
        end
    end
    for _,root in ipairs(roots) do walk(root[2],root[1],0) end
    return out
end

function TWLootTables.roots()
    local roots={}
    if ProceduralDistributions and ProceduralDistributions.list then roots[#roots+1]={'procedural',ProceduralDistributions.list} end
    if SuburbsDistributions then roots[#roots+1]={'rooms',SuburbsDistributions} end
    if VehicleDistributions then roots[#roots+1]={'vehicles',VehicleDistributions} end
    return roots
end

-- A list the engine can parse: name/weight pairs (BGWL met a vanilla list with a stray number).
local function wellFormed(items)
    if #items%2~=0 then return false end
    for i=1,#items-1,2 do
        if type(items[i])~='string' or tonumber(items[i+1])==nil then return false end
    end
    return true
end
TWLootTables.wellFormed=wellFormed

-- The Louisville surplus gun counter is authored as armysurplusguns in the map, but B42's
-- distributions omit that room. Its display cases therefore take the generic household fallback,
-- while military lockers can still find GarageFirearms through the global container definitions.
-- Give missing armed-store rooms the existing gun-store rules before ItemPickerJava parses them.
-- An explicit room supplied by the game or another mod takes precedence. Sharing the table keeps
-- all pool weights, container rules and loot options identical to the established gun store.
TWLootTables.ROOM_FALLBACKS={
    armysurplusguns='gunstore',
    -- These names are authored by the installed maps but absent from the room table.
    -- Reuse the established room of the same purpose; no new rolls or weights.
    armory='policegunstorage',
    prisonarmory='prisonstorage',
    firearmtraining='gunstorestorage',
    contraband='evidenceroom',
    armyhangar='armystorage', -- Kingsmouth challenge map; not a civilian hangar.
    office_ranger='rangeroffice',
    -- The shooting complex has two real display cases inside its gunstorage room.
    -- Storage keeps the existing ammo/armor rules; only the display cases use the
    -- existing gun-store display rules. Clone the room so gunstorestorage is untouched.
    gunstorage={source='gunstorestorage',containers={displaycase={'gunstore','displaycase'}}},
    -- Exact case/whitespace mistakes in the vanilla map, not inferred room types.
    Bathroom='bathroom',Breakroom='breakroom',Grocery='grocery',Office='office',
    ['bathroom ']='bathroom',
}
function TWLootTables.roomFallbacks()
    local report={added=0,missing={}}
    local rooms=SuburbsDistributions
    if type(rooms)~='table' then return report end
    for _,name in ipairs(sortedKeys(TWLootTables.ROOM_FALLBACKS)) do
        if rooms[name]==nil then
            local spec=TWLootTables.ROOM_FALLBACKS[name]
            local source=type(spec)=='table' and spec.source or spec
            if type(rooms[source])=='table' then
                local mapped=rooms[source]
                local ok=true
                if type(spec)=='table' and spec.containers then
                    mapped={}
                    for key,value in pairs(rooms[source]) do mapped[key]=value end
                    for _,key in ipairs(sortedKeys(spec.containers)) do
                        local ref=spec.containers[key]
                        local def=type(rooms[ref[1]])=='table' and rooms[ref[1]][ref[2]] or nil
                        if type(def)=='table' then mapped[key]=def
                        else ok=false;report.missing[#report.missing+1]=name..'/'..key..'/'..ref[1]..'/'..ref[2] end
                    end
                end
                if ok then
                    rooms[name]=mapped;report.added=report.added+1
                    Loot.roomFallbacks=Loot.roomFallbacks or {}
                    Loot.roomFallbacks[name]=source
                end
            else
                report.missing[#report.missing+1]=name..'/'..source
            end
        end
    end
    return report
end

-- Some map room rules still name an older spelling of an existing vanilla pool.
-- Only equivalent existing pools are aliased: missing unfinished content is not invented.
-- Authored definitions from the game or another mod always win.
TWLootTables.POOL_FALLBACKS={
    CrateLeather_Large='CrateLeatherLarge',
    MedievalDisplayWeaponsJapan='MedievalWeaponsJapan',
    MedievalDisplayWeapons='MedievalWeapons',
    MedievalDisplayBible='MedievalBible',
    MedievalDisplayAlchemy='MedievalAlchemy',
    MedievalDisplayCooking='MedievalCooking',
    MedievalDisplayTools='MedievalTools',
}
function TWLootTables.poolFallbacks()
    local report={added=0,missing={}}
    local pools=ProceduralDistributions and ProceduralDistributions.list
    if type(pools)~='table' then return report end
    for _,name in ipairs(sortedKeys(TWLootTables.POOL_FALLBACKS)) do
        if pools[name]==nil then
            local source=TWLootTables.POOL_FALLBACKS[name]
            if type(pools[source])=='table' then pools[name]=pools[source];report.added=report.added+1
            else report.missing[#report.missing+1]=name..'/'..source end
        end
    end
    return report
end

-- Milloot (the user's option B): the share of a fill that reaches a weapon
-- pool. The engine picks one entry of a container's procList by weightChance (an entry without one
-- counts as 1: ItemPickerJava.fillContainerTypeInternal/getDistribInHashMap), so a military crate
-- reached ArmyStorageGuns in 10 of its 230 fills (0.043) and a metal shelf in 5 of 215 (0.023), and
-- the army tent locker and the old bunker lockers had no weapon pool in the vanilla tables at all:
-- the "Military (x)" option multiplies the tickets inside a pool and cannot reach a fill that never
-- picked one. Raised here for every player, no new option. Keyed by room + container + pool name; a
-- table the game renames is reported (missing) and the gate fails, never a silent no-op. The pools
-- themselves are untouched: their tickets, weights and every option stay as they are.
TWLootTables.MILITARY_POOLS={
    {room='armystorage',container='militarycrate',pool='ArmyStorageGuns',weight=60},
    {room='armystorage',container='metal_shelves',pool='ArmyStorageGuns',weight=25},
    -- The only pool of the tent locker has no weightChance (counts 1): it gets 100, so the added
    -- pool sits at 5 of 105 instead of 1 of 2.
    {room='armytent',container='locker',pool='ArmyStorageGuns',weight=5,add=true,
     base={{'LockerArmyBedroom',100}}},
    {room='oldarmy',container='locker',pool='ArmyStorageGuns',weight=7,add=true},
}

local function militaryEntry(procList,name)
    for i=1,#procList do
        local e=procList[i]
        if type(e)=='table' and e.name==name then return e end
    end
    return nil
end

-- The value each entry had before the first change (or that it did not exist), for the QA A/B of
-- TWLootTables.qaMilitaryPools. Keyed by path|name; a second pass keeps the first record.
local function militaryRecord(key,make)
    local list=TWLootTables.militaryOriginal
    if not list then list={}; TWLootTables.militaryOriginal=list end
    if not list[key] and make then list[key]=make() end
    return list[key]
end

-- Applies the weights of TWLootTables.MILITARY_POOLS to the game's own room tables; idempotent.
-- Returns the report of this pass: changed (weights written), missing (room/container/pool the
-- game does not have), pools (path, pool, weights, share of a fill).
function TWLootTables.militaryPoolWeights()
    local report={changed=0,missing={},pools={}}
    TWLootTables.militaryPoolWeightsLast=report
    local rooms=SuburbsDistributions
    for _,spec in ipairs(TWLootTables.MILITARY_POOLS) do
        local path=spec.room..'/'..spec.container
        local room=type(rooms)=='table' and rooms[spec.room] or nil
        local def=type(room)=='table' and room[spec.container] or nil
        local procList=type(def)=='table' and def.procList or nil
        if type(procList)~='table' then
            report.missing[#report.missing+1]=path
        else
            -- The entries this container keeps next to the weapon pool (a missing one skips the
            -- whole container: the share would not be the one this table asks for).
            local ok=true
            for _,b in ipairs(spec.base or {}) do
                local e=militaryEntry(procList,b[1])
                if not e then
                    ok=false
                    report.missing[#report.missing+1]=path..'/'..b[1]
                else
                    militaryRecord(path..'|'..b[1],function() return {entry=e,had=e.weightChance~=nil,weight=e.weightChance} end)
                    if e.weightChance~=b[2] then e.weightChance=b[2]; report.changed=report.changed+1 end
                end
            end
            local e=militaryEntry(procList,spec.pool)
            if ok then
                if e then
                    militaryRecord(path..'|'..spec.pool,function() return {entry=e,had=e.weightChance~=nil,weight=e.weightChance} end)
                    if e.weightChance~=spec.weight then e.weightChance=spec.weight; report.changed=report.changed+1 end
                elseif spec.add then
                    e={name=spec.pool,min=0,max=99,weightChance=spec.weight}
                    procList[#procList+1]=e
                    militaryRecord(path..'|'..spec.pool,function() return {added=true,procList=procList} end)
                    report.changed=report.changed+1
                else
                    ok=false
                    report.missing[#report.missing+1]=path..'/'..spec.pool
                end
            end
            if ok then
                local names,sum,weapon={},0,0
                for i=1,#procList do
                    local p=procList[i]
                    if type(p)=='table' then
                        local w=tonumber(p.weightChance) or 0
                        if w<=0 then w=1 end
                        sum=sum+w
                        if p.name==spec.pool then weapon=weapon+w end
                        names[#names+1]=p.name..'='..w
                    end
                end
                report.pools[#report.pools+1]={path=path,pool=spec.pool,weights=table.concat(names,','),share=weapon/math.max(1,sum)}
            end
        end
    end
    return report
end

-- QA only: the previous distribution in the same run. off=true restores every
-- weight the mod changed and removes the pools it added; off=false applies them again.
function TWLootTables.qaMilitaryPools(off)
    local list=TWLootTables.militaryOriginal or {}
    if not off then TWLootTables.militaryPoolWeights(); return true end
    local keys={}
    for key in pairs(list) do keys[#keys+1]=key end
    sortValues(keys)
    for _,key in ipairs(keys) do
        local r=list[key]
        if r.added then
            local name=key:match('|([^|]+)$')
            for i=#r.procList,1,-1 do
                if type(r.procList[i])=='table' and r.procList[i].name==name then table.remove(r.procList,i) end
            end
        elseif r.had then
            r.entry.weightChance=r.weight
        else
            r.entry.weightChance=nil
        end
    end
    return false
end

local INTERESTING_CACHE
local function getInteresting()
    if INTERESTING_CACHE~=nil then return INTERESTING_CACHE or nil end
    local ld=Loot and Loot.data
    if not (ld and ld.anchors and ld.vanilla and ld.tickets and Loot.vanillaValue and Loot.placeOf and Loot.isPocket) then
        INTERESTING_CACHE=false
        return nil
    end
    local tbl={}
    local kinds={}
    for n,a in pairs(ld.anchors) do
        kinds[a.kind]=a
        local rec={anchor=a,family=a.family}
        tbl[n]=rec
        tbl['Base.'..n]=rec
    end
    for set,names in pairs(ld.vanilla) do
        if set~='toys' then
            for i=1,#names do
                local n=names[i]
                local rec=tbl[n]
                if not rec then rec={}; tbl[n]=rec end
                rec.vanillaSet=set
                local full='Base.'..n
                local rec2=tbl[full]
                if not rec2 then rec2=rec; tbl[full]=rec2
                else rec2.vanillaSet=set end
            end
        end
    end
    for rep,t in pairs(ld.tickets) do
        local a=kinds[t.kind]
        if a then
            local rec=tbl[rep]
            if not rec then rec={}; tbl[rep]=rec end
            rec.family=a.family
        end
    end
    INTERESTING_CACHE=tbl
    return tbl
end

local function applyFallbacks(report)
    report.pools=TWLootTables.poolFallbacks()
    if report.pools.added>0 or #report.pools.missing>0 then
        print(string.format('[TW] loot: %d missing procedural pools mapped, %d source pools missing (%s)',
            report.pools.added,#report.pools.missing,table.concat(report.pools.missing,', ')))
    end
    report.rooms=TWLootTables.roomFallbacks()
    if report.rooms.added>0 or #report.rooms.missing>0 then
        print(string.format('[TW] loot: %d missing store rooms mapped, %d source rooms missing (%s)',
            report.rooms.added,#report.rooms.missing,table.concat(report.rooms.missing,', ')))
    end
    local military=TWLootTables.militaryPoolWeights()
    report.military=military
    if military.changed>0 or #military.missing>0 then
        local shares={}
        for _,row in ipairs(military.pools) do shares[#shares+1]=string.format('%s %.3f',row.path,row.share) end
        print(string.format('[TW] loot: military pools: %d weights changed, %d missing (%s); share of a fill %s',
            military.changed,#military.missing,table.concat(military.missing,', '),table.concat(shares,', ')))
    end
end

local orderB1,orderB2,orderB3,orderB4={},{},{},{}

function TWLootTables.apply(o)
    if isClient() then return nil end
    if ProceduralDistributions and ProceduralDistributions.TWLootApplied then return TWLootTables.lastReport end
    -- A continued game: the save's options first (TW/WorldSandbox), not the main menu's.
    if not o then require('TW/WorldSandbox').load() end
    o=o or (Loot.liveOptions and Loot.liveOptions() or Loot.options())
    local report={lists=0,skipped={},tickets=0,ticketWeight=0,anchorWeight=0,removed=0,halved=0,byKind={},byPlace={},options=o,ordered=0,moved=0}
    local interesting=getInteresting()
    local doLoot=o.Loot>0

    if not interesting then
        -- Minimal stub fallback for isolated unit checks without full TW/Data/Loot tables.
        if doLoot then applyFallbacks(report) end
        local lists=TWLootTables.collect(TWLootTables.roots())
        local validLists={}
        for i=1,#lists do
            local list=lists[i]
            local items=list.items
            if not wellFormed(items) then
                report.skipped[#report.skipped+1]=list.path
            else
                validLists[#validLists+1]=items
                if doLoot then
                    local plan,ctx=Loot.plan(items,list.path,o)
                    if #plan>0 then
                        report.lists=report.lists+1
                        report.byPlace[ctx]=(report.byPlace[ctx] or 0)+#plan
                        for _,e in ipairs(plan) do
                            items[#items+1]=e[1]
                            items[#items+1]=e[2]
                            report.tickets=report.tickets+1
                            report.ticketWeight=report.ticketWeight+e[2]
                            local kind=Loot.data.tickets[e[1]].kind
                            report.byKind[kind]=(report.byKind[kind] or 0)+e[2]
                        end
                    end
                end
            end
        end
        for idx=1,#validLists do
            local items=validLists[idx]
            local n=#items
            local write=1
            for i=1,n-1,2 do
                local name,weight=items[i],items[i+1]
                local f=Loot.vanillaFactor(name,o)
                if f~=nil and f<1 then
                    if f<=0 then report.removed=report.removed+1
                    else items[write]=name; items[write+1]=tonumber(weight)*f; write=write+2; report.halved=report.halved+1 end
                else
                    if write~=i then items[write]=name; items[write+1]=weight end
                    write=write+2
                end
            end
            for i=write,n do items[i]=nil end
        end
        if doLoot then
            for idx=1,#validLists do
                local moved=Loot.order(validLists[idx],o)
                if moved>0 then report.ordered=report.ordered+1; report.moved=report.moved+moved end
            end
        end
    else
        local ld=Loot.data
        local vfBySet={}
        local anyVanillaModify=false
        local vanillaSets={'firearms','magazines','parts','ammo'}
        for i=1,4 do
            local set=vanillaSets[i]
            local v=Loot.vanillaValue(set,o)
            local f=(v==1 and 1) or (v==2 and 0.5) or 0
            vfBySet[set]=f
            if f<1 then anyVanillaModify=true end
        end
        local ammoRank=o.AmmoFirst and 1 or 4
        local attRank=o.AttachmentsFirst and 2 or 4
        local ticketCache={}
        local function getTicket(a,ctx,isVeh,isPocket)
            local ck=ctx..(isVeh and 'V' or '')..(isPocket and 'P' or '')
            local byKind=ticketCache[ck]
            if not byKind then byKind={}; ticketCache[ck]=byKind end
            local row=byKind[a.kind]
            if row~=nil then return row end
            local people=isPocket and true or nil
            local f
            if a.family=='weapon' then
                f=o.Guns>0 and o.Guns*Loot.weaponDraw(a.kind,ctx,o,people).total or 0
            elseif a.family=='part' then
                f=o.Parts>0 and o.Parts*Loot.partFactor(a.kind,o,ctx,people) or 0
            elseif a.family=='magazine' then
                f=o.Magazines>0 and o.Magazines*Loot.magazineFactor(a.kind,o,ctx,people) or 0
            else
                f=o.Ammo>0 and o.Ammo*Loot.ammoDraw(a.vc,o,ctx,people).total or 0
            end
            local mult=f*o.Loot*Loot.placeFactor(ctx,o)*(isVeh and o.Vehicles or 1)*(isPocket and o.ZombiePockets or 1)
            row=(mult>0) and {ld.reps[a.kind][ctx],mult,a.kind,a.family} or false
            byKind[a.kind]=row
            return row
        end

        -- Concealed pistols in zombie pockets (D9): tracked by target items table so the
        -- single-pass walk applies them inline before vanilla filtering and ordering.
        local all=SuburbsDistributions and SuburbsDistributions.all
        local ccwInv,ccwDone={},{}
        local ccwNames={'inventorymale','inventoryfemale'}
        if doLoot and all then
            for i=1,2 do
                local items=all[ccwNames[i]] and all[ccwNames[i]].items
                if type(items)=='table' then ccwInv[items]=(ccwInv[items] or 0)+1 end
            end
        end

        local pathStack={}
        local function processItems(items,depth)
            local n=#items
            if n%2~=0 then
                report.skipped[#report.skipped+1]=table.concat(pathStack,'/',1,depth)
                return
            end
            local hasAnchor,hasVanillaMod,hasNon3Rank=false,false,false
            for i=1,n-1,2 do
                local name,w=items[i],items[i+1]
                if type(name)~='string' or (type(w)~='number' and tonumber(w)==nil) then
                    report.skipped[#report.skipped+1]=table.concat(pathStack,'/',1,depth)
                    return
                end
                local info=interesting[name]
                if info then
                    if doLoot and info.anchor then hasAnchor=true end
                    if anyVanillaModify and info.vanillaSet and vfBySet[info.vanillaSet]<1 then hasVanillaMod=true end
                    if doLoot then
                        local fam=info.family
                        if fam=='ammo' or fam=='part' or fam=='magazine' then hasNon3Rank=true end
                    end
                end
            end
            local ccwCount=ccwInv[items]
            if not hasAnchor and not hasVanillaMod and not hasNon3Rank and not ccwCount then return end

            -- 1. Tickets (budgets from the vanilla anchors, before the vanilla pass).
            if hasAnchor then
                local path=table.concat(pathStack,'/',1,depth)
                local ctx=Loot.placeOf(path)
                local isVeh=pathStack[1]=='vehicles'
                local isPocket=Loot.isPocket(path)
                local addedHere=0
                for i=1,n-1,2 do
                    local info=interesting[items[i]]
                    local a=info and info.anchor
                    if a then
                        local w=items[i+1]
                        if type(w)~='number' then w=tonumber(w) end
                        if w and w>0 then
                            local t=getTicket(a,ctx,isVeh,isPocket)
                            if t then
                                local tw=w*t[2]
                                local len=#items
                                items[len+1]=t[1]
                                items[len+2]=tw
                                addedHere=addedHere+1
                                report.tickets=report.tickets+1
                                report.ticketWeight=report.ticketWeight+tw
                                local kind=t[3]
                                report.byKind[kind]=(report.byKind[kind] or 0)+tw
                                local tfam=t[4]
                                if tfam=='ammo' or tfam=='part' or tfam=='magazine' then hasNon3Rank=true end
                            end
                        end
                    end
                end
                if addedHere>0 then
                    report.lists=report.lists+1
                    report.byPlace[ctx]=(report.byPlace[ctx] or 0)+addedHere
                end
            end

            -- 1b. Concealed pistols in zombie pockets (D9).
            if ccwCount then
                ccwDone[items]=true
                local t=getTicket(ld.anchors.Pistol,'civil',false,true)
                if t then
                    local tw=ld.ccw*t[2]
                    for _=1,ccwCount do
                        local len=#items
                        items[len+1]=t[1]
                        items[len+2]=tw
                        report.tickets=report.tickets+1
                        report.ccw=(report.ccw or 0)+1
                    end
                end
            end

            -- 2. Vanilla firearms, their magazines and attachments, and vanilla ammunition (D10).
            if hasVanillaMod then
                local n2=#items
                local write=1
                for i=1,n2-1,2 do
                    local name,weight=items[i],items[i+1]
                    local info=interesting[name]
                    local vs=info and info.vanillaSet
                    local f=vs and vfBySet[vs] or nil
                    if f~=nil and f<1 then
                        if f<=0 then
                            report.removed=report.removed+1
                        else
                            items[write]=name
                            items[write+1]=(type(weight)=='number' and weight or tonumber(weight))*f
                            write=write+2
                            report.halved=report.halved+1
                        end
                    else
                        if write~=i then
                            items[write]=name
                            items[write+1]=weight
                        end
                        write=write+2
                    end
                end
                for i=write,n2 do items[i]=nil end
            end

            -- 3. Order (AmmoFirst, AttachmentsFirst).
            if doLoot and hasNon3Rank then
                local n3=#items
                if n3>=4 then
                    local c1,c2,c3,c4=0,0,0,0
                    for i=1,n3-1,2 do
                        local name,w=items[i],items[i+1]
                        local info=interesting[name]
                        local fam=info and info.family
                        local r=(fam=='ammo') and ammoRank or ((fam=='part' or fam=='magazine') and attRank or 3)
                        if r==1 then orderB1[c1+1]=name; orderB1[c1+2]=w; c1=c1+2
                        elseif r==2 then orderB2[c2+1]=name; orderB2[c2+2]=w; c2=c2+2
                        elseif r==3 then orderB3[c3+1]=name; orderB3[c3+2]=w; c3=c3+2
                        else orderB4[c4+1]=name; orderB4[c4+2]=w; c4=c4+2 end
                    end
                    if c1>0 or c2>0 or c4>0 then
                        local moved,pos=0,0
                        for j=1,c1,2 do
                            pos=pos+2
                            local a,v=orderB1[j],orderB1[j+1]
                            if items[pos-1]~=a or items[pos]~=v then moved=moved+1 end
                            items[pos-1]=a; items[pos]=v
                        end
                        for j=1,c2,2 do
                            pos=pos+2
                            local a,v=orderB2[j],orderB2[j+1]
                            if items[pos-1]~=a or items[pos]~=v then moved=moved+1 end
                            items[pos-1]=a; items[pos]=v
                        end
                        for j=1,c3,2 do
                            pos=pos+2
                            local a,v=orderB3[j],orderB3[j+1]
                            if items[pos-1]~=a or items[pos]~=v then moved=moved+1 end
                            items[pos-1]=a; items[pos]=v
                        end
                        for j=1,c4,2 do
                            pos=pos+2
                            local a,v=orderB4[j],orderB4[j+1]
                            if items[pos-1]~=a or items[pos]~=v then moved=moved+1 end
                            items[pos-1]=a; items[pos]=v
                        end
                        if moved>0 then
                            report.ordered=report.ordered+1
                            report.moved=report.moved+moved
                        end
                    end
                end
            end
        end

        -- Walk all distribution tables in deterministic sorted order before installing
        -- room/pool aliases so sorted vanilla roots hit the O(N) is-sorted fast path.
        -- Aliases reference the already-processed source tables; militaryPoolWeights only edits procList.
        local seen={}
        local function walk(t,depth)
            if type(t)~='table' or seen[t] or depth>13 then return end
            seen[t]=true
            local ti=t.items
            if type(ti)=='table' and not seen[ti] then
                seen[ti]=true
                processItems(ti,depth)
            end
            local singleKey,singleVal,strings,numbers
            local nStr,nNum=0,0
            for k,v in pairs(t) do
                if k~='items' and k~='procList' and type(v)=='table' then
                    local kt=type(k)
                    if kt=='string' then
                        if nStr==0 and nNum==0 and singleKey==nil then
                            singleKey,singleVal=k,v
                        else
                            if not strings then
                                strings={}
                                if singleKey~=nil then
                                    if type(singleKey)=='string' then nStr=1; strings[1]=singleKey
                                    else numbers={singleKey}; nNum=1 end
                                    singleKey,singleVal=nil,nil
                                end
                            end
                            nStr=nStr+1; strings[nStr]=k
                        end
                    elseif kt=='number' then
                        if nStr==0 and nNum==0 and singleKey==nil then
                            singleKey,singleVal=k,v
                        else
                            if not numbers then
                                numbers={}
                                if singleKey~=nil then
                                    if type(singleKey)=='string' then strings={singleKey}; nStr=1
                                    else nNum=1; numbers[1]=singleKey end
                                    singleKey,singleVal=nil,nil
                                end
                            end
                            nNum=nNum+1; numbers[nNum]=k
                        end
                    end
                end
            end
            if singleKey~=nil then
                pathStack[depth+1]=tostring(singleKey)
                walk(singleVal,depth+1)
                return
            end
            if strings then
                if nStr>1 then sortValues(strings,nStr) end
                for i=1,nStr do
                    local k=strings[i]
                    pathStack[depth+1]=k
                    walk(t[k],depth+1)
                end
            end
            if numbers then
                if nNum>1 then sortValues(numbers,nNum) end
                for i=1,nNum do
                    local k=numbers[i]
                    pathStack[depth+1]=tostring(k)
                    walk(t[k],depth+1)
                end
            end
        end

        local roots=TWLootTables.roots()
        for i=1,#roots do
            local root=roots[i]
            pathStack[1]=root[1]
            walk(root[2],1)
        end
        if doLoot and all then
            for i=1,2 do
                local items=all[ccwNames[i]] and all[ccwNames[i]].items
                if type(items)=='table' and not ccwDone[items] and wellFormed(items) then
                    local t=getTicket(ld.anchors.Pistol,'civil',false,true)
                    if t then
                        items[#items+1]=t[1]
                        items[#items+1]=ld.ccw*t[2]
                        report.tickets=report.tickets+1
                        report.ccw=(report.ccw or 0)+1
                    end
                end
            end
        end
        if doLoot then applyFallbacks(report) end
    end

    if ProceduralDistributions then ProceduralDistributions.TWLootApplied=true end
    TWLootTables.lastReport=report
    local kinds={}
    for kind,w in pairs(report.byKind) do kinds[#kinds+1]=kind..'='..string.format('%.2f',w) end
    sortValues(kinds)
    print(string.format('[TW] loot: %d lists, %d tickets (weight %.2f), %d vanilla entries removed, %d halved, %d malformed lists skipped; Loot=%s Guns=%s Ammo=%s Magazines=%s Parts=%s VanillaFirearms=%s VanillaAmmo=%s',
        report.lists,report.tickets,report.ticketWeight,report.removed,report.halved,#report.skipped,tostring(o.Loot),tostring(o.Guns),tostring(o.Ammo),
        tostring(o.Magazines),tostring(o.Parts),tostring(o.VanillaFirearms),tostring(o.VanillaAmmo)))
    print('[TW] loot tickets by kind: '..table.concat(kinds,', '))
    print(string.format('[TW] loot order: %d lists reordered, %d entries moved; AmmoFirst=%s AttachmentsFirst=%s',
        report.ordered,report.moved,tostring(o.AmmoFirst),tostring(o.AttachmentsFirst)))
    for _,path in ipairs(report.skipped) do print('[TW] loot: malformed list skipped: '..path) end
    return report
end

getInteresting()

TWLootTablesAPI=TWLootTables
Events.OnPostDistributionMerge.Add(function() TWLootTables.apply() end)
return TWLootTables
