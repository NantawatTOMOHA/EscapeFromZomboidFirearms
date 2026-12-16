-- Container fill: OnFillContainer fires after the engine filled a room container, a zombie's
-- inventory or bag, a vehicle part or a bag spawned inside a container. Loot tickets of TW/Loot
-- are drawn here: every representative item is replaced by an item drawn from the distribution of
-- its kind and place. Weapons apply their assembly build before container capacity accounting so
-- heavier donor builds are measured honestly, kits are placed across all weapons in a strict
-- four-step priority order (1st mag/pack, remaining mags/packs, kit parts, post-kit shelf bonus)
-- bounded only by container capacity, tight nested cases overflow to their outer stationary
-- container, and Assemblies.pack runs last across all parts in the container.
local Loot=require('TW/Loot')
local Sort=require('TW/Sort')
local LI=require('TW/LootItems')
local LB=require('TW/LootBuild')
local Assemblies=require('TW_LootAssemblies')
local R=require('TW/Runtime')
local D=require('TW/Data')

local TICKETS=Loot.data and Loot.data.tickets or {}
local liveOptions=Loot.liveOptions or Loot.options
local lootZombieMod
local function lootZombie()
    if not lootZombieMod then lootZombieMod=require('TW/LootZombie') end
    return lootZombieMod
end
local roomCtxCache={}
local roomFallbacksRef

local TWLootFill={stats={containers=0,tickets=0,weapons=0,companions=0,normalized=0,unloaded=0,builds={},kitMags=0,kitPacks=0,kitParts=0,
    loaded=0,noRoom=0,parts=0,overflow=0,shelfBonusParts=0,zombieMags=0}}
TWLootFillAPI=TWLootFill

local function resolveOuter(container,outerContainer,people)
    if outerContainer and outerContainer~=container then return outerContainer end
    if people then return nil end
    local holder=container and container.getContainingItem and container:getContainingItem()
    local parent=holder and holder.getContainer and holder:getContainer()
    if parent and parent~=container then return parent end
    return nil
end

local function addIfRoom(container,item,report,outerContainer)
    if not item then return nil,nil end
    if not container.hasRoomFor or container:hasRoomFor(nil,item) then
        container:AddItem(item)
        return item,container
    end
    if outerContainer and outerContainer~=container then
        if not outerContainer.hasRoomFor or outerContainer:hasRoomFor(nil,item) then
            outerContainer:AddItem(item)
            report.overflow=(report.overflow or 0)+1
            return item,outerContainer
        end
    end
    report.noRoom=report.noRoom+1
    return nil,nil
end

local function isStandardMag(entry)
    if entry.tier then return entry.tier=='std' end
    local row=Loot.data.magazines and Loot.data.magazines[entry.type]
    if row and row.tier then return row.tier=='std' end
    local def=entry.tpl and D.items[entry.tpl]
    local cap=def and def.capacity or 0
    return cap>0 and cap<35
end

local function pickCompanionMag(key,weapon,tree,rng,mags,mtotal)
    if not mags then mags,mtotal=LB.magazineChoices(key,tree) end
    if not mags or mtotal<=0 then return nil end
    local current=LI.weaponMagazine(weapon)
    if current then
        for i=1,#mags do
            if mags[i].type==current then return current end
        end
    end
    local chosen=Loot.pick(mags,mtotal,rng)
    return chosen and chosen.type or nil
end

local function buildKitEntry(key,ctx,kit)
    local mags,packs,parts={},{},{}
    for _,m in ipairs(kit.mags or {}) do
        mags[#mags+1]={type=m.type,loaded=m.loaded or 0,isCompanion=false}
    end
    for _,pack in ipairs(kit.packs or {}) do
        packs[#packs+1]={type=pack,isCompanion=false}
    end
    for idx,part in ipairs(kit.parts or {}) do
        parts[#parts+1]={
            type=part,
            rank=kit.partRanks and kit.partRanks[idx] or nil,
            group=kit.partGroups and kit.partGroups[idx] or 'kit',
        }
    end
    return {key=key,cal=D.weapons[key].ammoKey,ctx=ctx,mags=mags,packs=packs,parts=parts}
end

-- Place collected weapon kits across all weapons in the container in priority order:
-- 1st spare mag & 1st ammo pack per weapon -> remaining mags & packs -> all kit parts.
local function placeWeaponKits(container,weaponKits,o,report,partRolls,outer,outerPartRolls)
    if #weaponKits==0 then return end
    local function placeMag(wk,m)
        local mag=LI.mark(instanceItem(m.type))
        if not mag then return end
        LI.loadMagazine(mag,wk.cal,m.loaded or 0,o)
        if addIfRoom(container,mag,report,outer) and not m.isCompanion then
            report.kitMags=report.kitMags+1
        end
    end
    local function placePack(wk,p)
        local pack=LI.mark(instanceItem(p.type))
        if addIfRoom(container,pack,report,outer) and not p.isCompanion then
            report.kitPacks=report.kitPacks+1
        end
    end
    local function placePart(wk,entry)
        local item=LI.mark(instanceItem(entry.type))
        local placed,dest=addIfRoom(container,item,report,outer)
        if placed then
            report.kitParts=report.kitParts+1
            if partRolls and entry.rank then
                partRolls.seen=partRolls.seen or {}
                partRolls.seen[entry.rank.role]=entry.rank.rank
            end
            local targetRolls=dest==container and partRolls or outerPartRolls
            if targetRolls then
                Assemblies.record(targetRolls,{group=entry.group or 'kit',kind='kit',ctx=wk.ctx},placed)
            end
        end
    end

    local maxExtra=1
    for _,wk in ipairs(weaponKits) do
        if wk.mags[1] then placeMag(wk,wk.mags[1]) end
        if wk.packs[1] then placePack(wk,wk.packs[1]) end
        if #wk.mags>maxExtra then maxExtra=#wk.mags end
        if #wk.packs>maxExtra then maxExtra=#wk.packs end
    end
    for idx=2,maxExtra do
        for _,wk in ipairs(weaponKits) do
            if wk.mags[idx] then placeMag(wk,wk.mags[idx]) end
            if wk.packs[idx] then placePack(wk,wk.packs[idx]) end
        end
    end
    for _,wk in ipairs(weaponKits) do
        for _,entry in ipairs(wk.parts) do
            placePart(wk,entry)
        end
    end
end

-- A new loot weapon (container fill, zombie drop, world replacer): its build by Presets, its
-- rounds (what the engine loaded for the representative, else Loaded), and in a container the kit
-- next to it where there is room. Once per weapon (ModData TWLootKit). info: the choice (ctx,
-- people: the NATO / Warsaw Pact scope of a zombie's inventory, TW/Loot.pactScope; deferKit: let
-- TWLootFill.fill place kits across all weapons in the container together).
function TWLootFill.prepareWeapon(weapon,container,info,o,rng,partRolls,outerContainer)
    local md=weapon:getModData()
    if md.TWLootKit then return nil end
    md.TWLootKit=1
    local key=D.byType[weapon:getFullType()]
    if not key then return nil end
    o=o or liveOptions()
    rng=rng or Loot.rng
    local report=TWLootFill.stats
    local ctx=info and info.ctx or 'civil'
    local people=info and info.people
    local tree,source
    if info and info.tree~=nil then
        tree,source=info.tree,info.source or 'default'
    else
        tree,source=LB.treeFor(key,Loot.botGroup(ctx),o,rng,ctx,people)
    end
    local appliedTree=tree
    if source~='default' and not (info and info.treeApplied) then
        local prevDefer=R._deferLootRender
        if info and info.deferRender then R._deferLootRender=true end
        local okCall,ok=pcall(R.applyTree,weapon,tree)
        R._deferLootRender=prevDefer
        if not okCall then error(ok) end
        if not ok then source='default'; appliedTree=nil end
    end
    md.TWLootBuild=source
    local kind=source:match('^(%a+)') or source
    report.builds[kind]=(report.builds[kind] or 0)+1
    local engine=md.TWLootEngine or {mags=0,boxes=0,loaded=0}
    local treeForKit=appliedTree
    if not treeForKit or (source=='default' and not (info and info.freshTree)) then
        treeForKit=R.tree(weapon)
    end
    local kit=LB.kit(key,treeForKit,o,rng,engine,ctx,people,partRolls and partRolls.seen,info and info.magCache)
    if key=='RSHG2' then
        -- OnCreate owns the single rocket. Loot must never refill a used disposable.
        if weapon:getCurrentAmmoCount()>0 then report.loaded=report.loaded+1 end
    elseif kit.loaded and kit.loaded>0 and LI.loadWeapon(weapon,kit.loaded,o)>0 then report.loaded=report.loaded+1 end
    if container and not (info and (info.noKit or info.deferKit)) then
        local outer=resolveOuter(container,outerContainer,people)
        local outerPartRolls=outer and {} or nil
        local wk=buildKitEntry(key,ctx,kit)
        placeWeaponKits(container,{wk},o,report,partRolls,outer,outerPartRolls)
        if outer and outerPartRolls and #outerPartRolls>0 then
            Assemblies.pack(outer,outerPartRolls,rng,o,people)
        end
    end
    return kit
end

local function add(container,item)
    container:AddItem(item)
    return item
end

local function remove(container,item)
    container:Remove(item)
end

local function loadedFraction(weapon)
    local max=weapon:getMaxAmmo()
    if not max or max<=0 then return 0 end
    return math.min(1,weapon:getCurrentAmmoCount()/max)
end

local function replaceWeapon(container,list,i,o,rng,report,people,partRolls,weaponKits)
    local rep=list[i]
    local magType,boxType=rep:getMagazineType(),rep:getAmmoBox()
    local mags,boxes={},{}
    local j=i
    -- doGunStorageContainer adds 1-3 magazines, then 0-2 packs; randomizeFirearmAsLoot one magazine.
    while j+1<=#list do
        local nt=list[j+1]:getFullType()
        if magType and nt==magType and #boxes==0 and #mags<3 and not LI.isMarked(list[j+1]) then mags[#mags+1]=list[j+1]
        elseif boxType and nt==boxType and #boxes<2 and not LI.isMarked(list[j+1]) then boxes[#boxes+1]=list[j+1]
        else break end
        j=j+1
    end
    local choice=Loot.choose(rep:getFullType(),o,rng,people)
    local loaded=(rep:isContainsClip() or rep:getCurrentAmmoCount()>0) and loadedFraction(rep) or 0
    local engineMagFills={}
    for _,m in ipairs(mags) do
        local max=m:getMaxAmmo()
        engineMagFills[#engineMagFills+1]=(max and max>0) and (m:getCurrentAmmoCount()/max) or 0
        remove(container,m)
    end
    for _,b in ipairs(boxes) do remove(container,b) end
    remove(container,rep)
    local key=choice and choice.weapon
    local tree,source
    if key then
        local ctx=choice.ctx or 'civil'
        tree,source=LB.treeFor(key,Loot.botGroup(ctx),o,rng,ctx,choice.people)
    end
    local weapon
    local treeApplied=false
    if choice then
        local prevDefer=R._deferLootRender
        R._deferLootRender=true
        if key and source and source~='default' then
            R._pendingCreateKey=key
            R._pendingCreateTree=tree
            R._pendingCreateConsumed=false
        end
        local okCreate,created=pcall(LI.create,choice)
        treeApplied=R._pendingCreateConsumed==true
        R._pendingCreateKey=nil
        R._pendingCreateTree=nil
        R._pendingCreateConsumed=nil
        R._deferLootRender=prevDefer
        if not okCreate then error(created) end
        weapon=created and created[1] or nil
    end
    if weapon then
        LI.condition(rep,weapon)
        local md=weapon:getModData()
        md.TWLootEngine={mags=#mags,boxes=#boxes,loaded=loaded}
        local magCache=#engineMagFills>0 and {} or nil
        -- Apply the donor assembly build before inserting the weapon into the container so
        -- capacity accounting uses its final weight and companion mags match the applied tree.
        local kit=TWLootFill.prepareWeapon(weapon,container,{
            ctx=choice.ctx,people=choice.people,deferKit=true,deferRender=true,
            tree=tree,source=source,treeApplied=treeApplied,freshTree=true,magCache=magCache,
        },o,rng,partRolls)
        add(container,weapon)
        report.weapons=report.weapons+1
        if kit then
            local ctx=choice.ctx or 'civil'
            local wk=buildKitEntry(key,ctx,kit)
            if #engineMagFills>0 then
                local compMag=pickCompanionMag(key,weapon,tree,rng,magCache and magCache.mags,magCache and magCache.total)
                local merged={}
                for _,fill in ipairs(engineMagFills) do
                    if compMag then merged[#merged+1]={type=compMag,loaded=fill,isCompanion=true} end
                    report.companions=report.companions+1
                end
                for _,m in ipairs(wk.mags) do merged[#merged+1]=m end
                wk.mags=merged
            end
            if #boxes>0 then
                local compBox=key~='RSHG2' and (kit.packs and kit.packs[1] or LB.packChoice(key,o,rng,ctx) or LI.weaponBox(weapon,o)) or nil
                local merged={}
                for _=1,#boxes do
                    if compBox then merged[#merged+1]={type=compBox,isCompanion=true} end
                    report.companions=report.companions+1
                end
                for _,p in ipairs(wk.packs) do merged[#merged+1]=p end
                wk.packs=merged
            end
            weaponKits[#weaponKits+1]=wk
        end
    end
    return j+1,choice
end

-- Ammunition and other single tickets; loose rounds of one roll come in a row of one type.
local function replaceItems(container,list,i,o,rng,people,partRolls)
    local item=list[i]
    local ft=item:getFullType()
    local info=Loot.kindInfo(Loot.data.tickets[ft].kind)
    local j=i
    if info.family=='ammo' and info.form=='loose' then
        while j+1<=#list and list[j+1]:getFullType()==ft and not LI.isMarked(list[j+1]) do j=j+1 end
    end
    local choice=Loot.choose(ft,o,rng,people,partRolls.seen)
    for k=i,j do remove(container,list[k]) end
    if choice then
        choice.count=(choice.count or 1)*(j-i+1)
        for _,new in ipairs(LI.create(choice)) do
            add(container,new)
            Assemblies.record(partRolls,choice,new)
        end
    end
    return j+1,choice,info
end

-- Post-kit shelf attachment boost on eligible stationary containers, bounded strictly by
-- container room and sandbox multipliers (o.Loot, o.Parts, placeFactor).
local function applyShelfPartBonus(container,shelfPartTickets,primaryCtx,o,rng,report,people,partRolls)
    local bonus=Loot.data.shelfPartBonus
    if not (bonus and Loot.pickShelfPart) or people then return end
    if not (o.Loot>0 and o.Parts>0) then return end
    local ctxs={}
    if bonus.contexts then
        for ctx,count in pairs(shelfPartTickets) do
            if count>0 and bonus.contexts[ctx] and bonus.contexts[ctx]>0 then ctxs[#ctxs+1]=ctx end
        end
        Sort.values(ctxs)
    end
    local function spawnExtra(ctx,expected)
        if not (expected>0) then return end
        local extra=LB.count(expected,rng)
        for _=1,extra do
            local choice=Loot.pickShelfPart(ctx,o,rng,partRolls.seen,people)
            if choice then
                for _,new in ipairs(LI.create(choice)) do
                    if addIfRoom(container,new,report) then
                        Assemblies.record(partRolls,choice,new)
                        report.shelfBonusParts=(report.shelfBonusParts or 0)+1
                    end
                end
            end
        end
    end
    if #ctxs>0 then
        for _,ctx in ipairs(ctxs) do
            if Loot.placeFactor(ctx,o)>0 then
                spawnExtra(ctx,shelfPartTickets[ctx]*bonus.contexts[ctx])
            end
        end
    elseif primaryCtx and bonus.zeroTicketFloor and bonus.zeroTicketFloor[primaryCtx] then
        local pf=Loot.placeFactor(primaryCtx,o)
        if pf>0 then
            spawnExtra(primaryCtx,bonus.zeroTicketFloor[primaryCtx]*o.Loot*o.Parts*pf)
        end
    end
end

-- VanillaAmmo 3: ammunition the engine made for vanilla weapons (packs and magazines next to
-- them, their rounds) never reaches the world.
local function normalizeVanillaAmmo(container,list,o,rng,report,people)
    for _,item in ipairs(list) do
        local name=item:getFullType()
        local set=Loot.vanillaSet(name)
        -- Only these vanilla sets can change; keep the container's own membership test for them.
        if (set=='ammo' or set=='firearms' or set=='magazines') and container:contains(item) then
            if set=='ammo' then
                local choice=Loot.replacement(name,'civil',o,rng,nil,people)
                remove(container,item)
                for _,new in ipairs(LI.create(choice)) do add(container,new) end
                report.normalized=report.normalized+1
            elseif (set=='firearms' or set=='magazines') and item:getCurrentAmmoCount()>0 then
                item:setCurrentAmmoCount(0)
                if instanceof(item,'HandWeapon') then item:setRoundChambered(false) end
                report.unloaded=report.unloaded+1
            end
        end
    end
end

-- "Only plain rounds": a freshly filled container never keeps a special round,
-- whatever made it. The engine's own ammunition for a loot weapon carries the calibre's primary
-- round, and for .50 AE, 4.6x30, .338 Lapua, 9x39 and .357 that primary round is a special one
-- (Hawk JSP, JSP SX, UCW, PAB-9, HP): it becomes the plain round or pack of its calibre with the
-- same form and count (a launcher shot is not a cartridge and is left alone).
local function normalizeSpecialRounds(container,list,o,report)
    for _,item in ipairs(list) do
        local e=Loot.roundOf(item:getFullType())
        if e and not (e.row.plain or e.row.launcher) and container:contains(item) then
            local plain=Loot.stdRow(e.cal,o)
            if plain then
                local count=item.getCount and item:getCount() or 1
                remove(container,item)
                local type=Loot.roundItem(plain,e.form,o)
                for _=1,math.max(1,count) do add(container,LI.mark(instanceItem(type))) end
                report.plain=(report.plain or 0)+1
            end
        end
    end
end

-- "Rarer": the tables already halved these vanilla items; the world replacer leaves them. The set's own
-- option decides (weapon parts by VanillaParts, ammunition by VanillaAmmo, the rest by
-- VanillaFirearms), so a part kept at full weight with "Vanilla attachments" = Spawn is not marked.
function TWLootFill.keepVanilla(list,o)
    for _,item in ipairs(list) do
        local set=Loot.vanillaSet(item:getFullType())
        if set and Loot.vanillaValue(set,o)==2 then item:getModData().TWLootKeep=1 end
    end
end

-- people: nil for loot; 'state' or 'other' for the inventory of a zombie of the state forces or not
-- (the NATO / Warsaw Pact sliders of people, TW/Loot.pactScope). outerContainer: enclosing
-- stationary container for tight portable-case overflow; auto-resolved from getContainingItem when nil.
local function fillContainer(container,o,rng,people,partRolls,outerContainer,roomCtx)
    if not container then return nil,false end
    local items=container:getItems()
    local n=items:size()
    if n==0 then return nil,false end
    local tickets,vanilla,hasBag=false,false,false
    local oResolved=o or liveOptions()
    local checkPlain=oResolved.PlainAmmo==true
    local specials=false
    for i=0,n-1 do
        local item=items:get(i)
        local ft=item:getFullType()
        if not tickets and TICKETS[ft]~=nil and not LI.isMarked(item) then tickets=true end
        if not vanilla and Loot.vanillaSet(ft) then vanilla=true end
        if checkPlain and not specials then
            local e=Loot.roundOf(ft)
            if e and not (e.row.plain or e.row.launcher) then specials=true end
        end
        if not hasBag and instanceof(item,'InventoryContainer') then hasBag=true end
    end
    o=oResolved
    if not tickets and not vanilla and not specials then return nil,hasBag end
    local list={}
    for i=0,n-1 do list[i+1]=items:get(i) end
    -- "Rarer": the tables already halved these vanilla items; the world replacer leaves them.
    if vanilla then TWLootFill.keepVanilla(list,o) end
    -- 2/3 takes off what the engine attached to a vanilla firearm
    -- (ItemPickerJava.DoWeaponUpgrade), which no list entry can replace; the fill runs even when this is
    -- the only work a container has.
    local strip=o.VanillaParts==2 or o.VanillaParts==3
    if not tickets and not (vanilla and o.VanillaAmmo==3) and not specials and not (strip and vanilla) then return nil,hasBag end
    rng=rng or Loot.rng
    local ownPartRolls=not partRolls
    partRolls=partRolls or {}
    partRolls.seen=partRolls.seen or {}
    local report=TWLootFill.stats
    report.containers=report.containers+1
    local outer=resolveOuter(container,outerContainer,people)
    local isNested=outer~=nil or (container.getContainingItem and container:getContainingItem()~=nil)
    local outerPartRolls=outer and {} or nil
    local weaponKits={}
    local shelfPartTickets={}
    local bonus=Loot.data.shelfPartBonus
    local primaryCtx=nil
    local resolvedTickets=0
    local i=1
    while i<=#list do
        local item=list[i]
        local ft=item:getFullType()
        if TICKETS[ft]~=nil and not LI.isMarked(item) then
            report.tickets=report.tickets+1
            local t=TICKETS[ft]
            if not primaryCtx and t and bonus and bonus.zeroTicketFloor and bonus.zeroTicketFloor[t.ctx] then
                primaryCtx=t.ctx
            end
            if instanceof(item,'HandWeapon') and D.byType[ft] then
                local choice
                i,choice=replaceWeapon(container,list,i,o,rng,report,people,partRolls,weaponKits)
                if choice then resolvedTickets=resolvedTickets+1 end
            else
                local choice,info
                i,choice,info=replaceItems(container,list,i,o,rng,people,partRolls)
                if choice then resolvedTickets=resolvedTickets+1 end
                if info and info.family=='part' and choice and choice.group~='handGrenades' then
                    local pctx=choice.ctx
                    if not (bonus and bonus.contexts and bonus.contexts[pctx]) and roomCtx and bonus and bonus.contexts and bonus.contexts[roomCtx] then
                        pctx=roomCtx
                    end
                    if pctx then shelfPartTickets[pctx]=(shelfPartTickets[pctx] or 0)+1 end
                end
            end
        else
            i=i+1
        end
    end
    if not primaryCtx and roomCtx and bonus and bonus.zeroTicketFloor and bonus.zeroTicketFloor[roomCtx] then
        primaryCtx=roomCtx
    end
    if vanilla and o.VanillaAmmo==3 then normalizeVanillaAmmo(container,list,o,rng,report,people) end
    if strip and vanilla then
        for _,item in ipairs(list) do
            if Loot.vanillaSet(item:getFullType())=='firearms' and container:contains(item) then
                report.parts=report.parts+Loot.stripVanillaParts(item,o,rng)
            end
        end
    end
    if o.PlainAmmo then normalizeSpecialRounds(container,list,o,report) end
    placeWeaponKits(container,weaponKits,o,report,partRolls,outer,outerPartRolls)
    if not isNested and resolvedTickets>0 then
        applyShelfPartBonus(container,shelfPartTickets,primaryCtx,o,rng,report,people,partRolls)
    end
    if ownPartRolls then Assemblies.pack(container,partRolls,rng,o,people) end
    if outer and outerPartRolls and #outerPartRolls>0 then
        Assemblies.pack(outer,outerPartRolls,rng,o,people)
    end
    return report,hasBag
end

function TWLootFill.fill(container,o,rng,people,partRolls,outerContainer,roomCtx)
    local report=fillContainer(container,o,rng,people,partRolls,outerContainer,roomCtx)
    return report
end

-- A nested container the engine left empty. The engine fills a bag item a
-- container roll produced through ItemSpawner -> ItemPickerJava.rollContainerItem, but a bag that
-- comes out empty (the player's military crate: a bulky protective case and an ammo box with
-- nothing inside) is rolled here from the same list the engine would have used - the bag's own
-- SuburbsDistributions entry - and the tickets of that roll are resolved by the same fill pass.
-- Depth first, a filled bag is never touched again, so every nested level of a filled container is
-- reached on every path (event, ZB sweep, world replacer) and a second pass changes nothing.
local function nestedRolls(def)
    -- The build's rolls multiplier is not exposed to Lua (SandboxOptions.instance.rollsMultiplier
    -- is null there and the Java error escapes pcall), so the list's own rolls are used.
    return math.max(1,math.floor(tonumber(def and def.rolls) or 1))
end

local function nestedPick(items)
    local total=0
    for i=2,#items,2 do total=total+(tonumber(items[i]) or 0) end
    if total<=0 then return nil end
    local roll=Loot.rng()*total
    for i=1,#items-1,2 do
        roll=roll-(tonumber(items[i+1]) or 0)
        if roll<=0 then return items[i] end
    end
    return items[#items-1]
end

function TWLootFill.nested(container,o,rng,depth)
    if not container or (depth or 0)>4 then return 0 end
    local items=container:getItems()
    local n=items:size()
    if n==0 then return 0 end
    local bags
    for i=0,n-1 do
        local item=items:get(i)
        if instanceof(item,'InventoryContainer') then
            if not bags then bags={} end
            bags[#bags+1]=item
        end
    end
    if not bags then return 0 end
    rng=rng or Loot.rng
    local filled=0
    for _,item in ipairs(bags) do
        -- One options snapshot for this walk, only when there is a bag to visit.
        o=o or liveOptions()
        local inv=item:getInventory()
        if inv and inv:getItems():size()==0 then
            local def=SuburbsDistributions and SuburbsDistributions[item:getType()]
            if def and type(def.items)=='table' and #def.items>=2 then
                local made=0
                for _=1,nestedRolls(def) do
                    local name=nestedPick(def.items)
                    local rep=name and instanceItem(name)
                    if rep then inv:AddItem(rep); made=made+1 end
                end
                if made>0 then TWLootFill.fill(inv,o,rng,nil,nil,container) end
                filled=filled+made
            end
        elseif inv and inv:getItems():size()>0 then
            TWLootFill.tickets(inv,o,rng,nil,nil,container)
        end
        filled=filled+TWLootFill.nested(inv,o,rng,(depth or 0)+1)
    end
    return filled
end

-- Representatives a fill never reached. The engine fills a container through
-- OnFillContainer only from ItemPickerJava.fillContainerInternal; the map stashes (StashSystem),
-- the story buildings (RBBasic, RBSafehouse, RDSSpecificProfession, the vehicle and zone stories)
-- and every other caller of fillContainerType / rollItem / rollContainerItem fill without that
-- event, so the representatives of the loot tickets stay in the container for good. The world
-- replacer sweeps the containers it passes anyway and calls this; the place is the
-- representative's own (TW/Data/Loot tickets[rep].ctx), never the room's, so a ticket taken from
-- a military pool still draws military loot. Returns how many representatives became loot.
function TWLootFill.tickets(container,o,rng,people,partRolls,outerContainer)
    if not container then return 0 end
    local items=container:getItems()
    local found=false
    for i=0,items:size()-1 do
        local item=items:get(i)
        if Loot.isTicket(item:getFullType()) and not LI.isMarked(item) then found=true;break end
    end
    if not found then return 0 end
    local before=TWLootFill.stats.tickets
    TWLootFill.fill(container,o,rng,people,partRolls,outerContainer)
    return TWLootFill.stats.tickets-before
end

-- A representative outside a container (an item on the floor): what its ticket
-- draws, with the weapon's build and rounds but no kit and no engine companions. nil when the
-- item is no representative; an empty list when the options exclude everything of its kind.
function TWLootFill.representative(item,o,rng,people)
    if not item then return nil end
    local ft=item:getFullType()
    if not Loot.isTicket(ft) or LI.isMarked(item) then return nil end
    local choice=Loot.choose(ft,o,rng,people)
    if not choice then return {} end
    local items=LI.create(choice)
    if instanceof(item,'HandWeapon') then
        local weapon=items[1]
        if weapon and instanceof(weapon,'HandWeapon') then
            LI.condition(item,weapon)
            local max=item:getMaxAmmo() or 0
            local loaded=(max>0 and item:getCurrentAmmoCount()>0) and math.min(1,item:getCurrentAmmoCount()/max) or 0
            weapon:getModData().TWLootEngine={mags=0,boxes=0,loaded=loaded}
            TWLootFill.prepareWeapon(weapon,nil,{ctx=choice.ctx,people=choice.people,noKit=true},o,rng)
        end
    end
    return items
end

-- Native randomizeBullets can turn MaxAmmo=1 into zero after OnCreate. Only
-- recover that fresh attached-item state: its original exact rocket AmmoList is
-- still intact. A fired/emptied tube has no such round and is never refilled.
local function recoverFreshZombieOrdnance(item)
    local weapon=D.weapons.RSHG2
    if not weapon or item:getFullType()~=weapon.pz then return false end
    local md=item:getModData()
    local state=md.TWDisposable
    if md.TWLoot or md.TWLootEngine or md.TWLootKit or not state or
       state.initialized~=true or state.spent~=false or state.zombieRecovered then return false end
    if type(md.AmmoList)~='table' or #md.AmmoList~=1 or md.AmmoList[1]~=weapon.ammo then return false end
    if item:getCurrentAmmoCount()>=1 then return false end
    item:setCurrentAmmoCount(1)
    state.zombieRecovered=true
    return true
end

local function addZombieSpareMag(zombie,weapon,o,rng)
    local md=weapon:getModData()
    if md.TWLootZombieMag then return false end
    md.TWLootZombieMag=1
    if not (o.ZombiePockets>0 and o.SpareMagazines>0) then return false end
    local inv=zombie.getInventory and zombie:getInventory() or nil
    if not inv then return false end
    local key=D.byType[weapon:getFullType()]
    local w=key and D.weapons[key]
    if not w or key=='RSHG2' then return false end
    local mags,mtotal=LB.magazineChoices(key,R.tree(weapon))
    if not mags or #mags==0 or mtotal<=0 then return false end
    local stdMags,stdTotal={},0
    for _,m in ipairs(mags) do
        if isStandardMag(m) then
            stdMags[#stdMags+1]=m
            stdTotal=stdTotal+m.w
        end
    end
    local chosen=stdTotal>0 and Loot.pick(stdMags,stdTotal,rng) or Loot.pick(mags,mtotal,rng)
    if not chosen then return false end
    local mag=LI.mark(instanceItem(chosen.type))
    if not mag then return false end
    local kits=Loot.data.kits
    local fill=(rng()*100<o.Loaded) and (kits.loadedMin+rng()*(kits.loadedMax-kits.loadedMin)) or 0
    LI.loadMagazine(mag,w.ammoKey,fill,o)
    if addIfRoom(inv,mag,TWLootFill.stats) then
        TWLootFill.stats.zombieMags=(TWLootFill.stats.zombieMags or 0)+1
        return true
    end
    return false
end

-- A zombie's weapon on its body gets its build by Presets when the zombie dies; the rounds
-- the engine loaded (HandWeapon.randomizeBullets) keep their count and become the ordinary
-- round of the calibre by VanillaAmmo. Detachable-magazine weapons also add one compatible
-- standard spare magazine to the corpse inventory (guarded once per weapon via ModData).
function TWLootFill.zombieDead(zombie,o,rng)
    if not zombie or not zombie.getAttachedItems then return 0 end
    local attached=zombie:getAttachedItems()
    if not attached then return 0 end
    local Z=lootZombie()
    local outfit=zombie.getOutfitName and zombie:getOutfitName() or nil
    local ctx=Z.groupCtx[Z.outfitGroup(outfit or '')]
    local n=0
    o=o or liveOptions()
    rng=rng or Loot.rng
    for i=0,attached:size()-1 do
        local item=attached:get(i):getItem()
        if item then TWLootFill.keepVanilla({item},o) end
        if item and D.byType[item:getFullType()] and not item:getModData().TWLootKit then
            recoverFreshZombieOrdnance(item)
            local max=item:getMaxAmmo() or 0
            local loaded=(max>0 and item:getCurrentAmmoCount()>0) and math.min(1,item:getCurrentAmmoCount()/max) or 0
            item:getModData().TWLoot=1
            item:getModData().TWLootEngine={mags=0,boxes=0,loaded=loaded}
            TWLootFill.prepareWeapon(item,nil,{ctx=ctx,noKit=true},o,rng)
            addZombieSpareMag(zombie,item,o,rng)
            n=n+1
        end
    end
    TWLootFill.stats.zombieWeapons=(TWLootFill.stats.zombieWeapons or 0)+n
    return n
end

Events.OnZombieDead.Add(function(zombie)
    if isClient() then return end
    local ok,err=pcall(TWLootFill.zombieDead,zombie)
    if not ok then print('[TW] loot zombie drop failed: '..tostring(err)) end
end)

-- The NATO / Warsaw Pact scope of a zombie's inventory: fillContainerInternal fires "Zombie"
-- with the outfit name of the corpse (IsoDeadBody.getOutfitName, else the container type
-- inventorymale/female); the police and army outfit groups are the state forces.
function TWLootFill.zombiePeople(outfit)
    local Z=lootZombie()
    return Z.outfitGroup(tostring(outfit or ''))~='survivor' and 'state' or 'other'
end

local function cachedRoomCtx(roomName,containerType)
    if roomFallbacksRef~=Loot.roomFallbacks then
        roomFallbacksRef=Loot.roomFallbacks
        roomCtxCache={}
    end
    local key=tostring(roomName)..'\0'..tostring(containerType or '')
    local ctx=roomCtxCache[key]
    if ctx==nil then
        ctx=Loot.placeOf('rooms/'..tostring(roomName)..'/'..tostring(containerType or ''))
        roomCtxCache[key]=ctx
    end
    return ctx
end

-- The engine passes an ItemContainer, except for the outfit bags of a zombie:
-- ItemPickerJava.fillContainerInternal fires "Zombie Bag" with the bag's ItemPickerContainer
-- instead of its ItemContainer. Such bags are reached through the "Zombie" event of the
-- inventory that holds them, fired right after.
function TWLootFill.onFill(roomName,containerType,container)
    if isClient() or not container or not instanceof(container,'ItemContainer') then return end
    local items=container:getItems()
    if items:size()==0 then return end
    local people=roomName=='Zombie' and TWLootFill.zombiePeople(containerType) or nil
    local roomCtx=(not people and roomName) and cachedRoomCtx(roomName,containerType) or nil
    local o=liveOptions()
    local _,hasBag=fillContainer(container,o,nil,people,nil,nil,roomCtx)
    -- A nested bag the engine left empty inside this container is filled at every level by
    -- the mod's own pass. Skip the nested scan when the single container scan found no bag.
    if hasBag then
        TWLootFill.nested(container)
        if roomName=='Zombie' then
            items=container:getItems()
            for i=0,items:size()-1 do
                local item=items:get(i)
                if instanceof(item,'InventoryContainer') then fillContainer(item:getInventory(),o,nil,people) end
            end
        end
    end
end
Events.OnFillContainer.Add(TWLootFill.onFill)

-- Java side (ZB PatchLootPaths): a container the engine filled through
-- fillContainerType / rollItem / rollContainerItem - never through OnFillContainer - is swept as
-- soon as the engine returns, so a story building or a map stash placed after the world replacer
-- passed still gets its loot. The same sweep as the world replacer's; a container whose fill did
-- fire OnFillContainer has no representative left and nothing happens. nil-safe and server only:
-- a client's Lua has no authority over a container and the server fills it.
TWLootPaths={off=false}
function TWLootPaths.qaOff(off) TWLootPaths.off=off and true or false end
function TWLootPaths.fill(container)
    if TWLootPaths.off or isClient() then return 0 end
    if not container or not instanceof(container,'ItemContainer') then return 0 end
    local n=TWLootFill.tickets(container)
    -- The nested level of a container filled without the event (a map stash,
    -- a story building) as well: its empty bags are filled and resolved like the event path's.
    TWLootFill.nested(container)
    TWLootFill.stats.javaTickets=(TWLootFill.stats.javaTickets or 0)+n
    return n
end

return TWLootFill
