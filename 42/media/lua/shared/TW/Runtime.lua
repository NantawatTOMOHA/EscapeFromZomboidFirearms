-- Native item side of the assembly: installed WeaponPart instances, state copy,
-- stats layer and rendering. Rules stay in TW/Core.
local C=require('TW/Core')
local Sort=require('TW/Sort')
local Assembly=require('TW/AttachmentAssembly')
local Render=require('TW/Render')
local GeometryState=require('TW/GeometryState')
local Tactical=require('TW/Tactical')
local Stats=require('WeaponSystems/Utils/StatsFactory')
local Magazine=require('WeaponSystems/Utils/Magazine')
local D=C.data
local R={cache=setmetatable({},{__mode='k'}),reported={}}
TWRuntime=R
Render.onEvicted=function(weapon) R.cache[weapon]=nil end

-- QA A/B: true skips the per-tick memos of that pass (R.key, R.sights, TW_ZoomRings,
-- TW_LensGlass, TW_FirstPersonPose's assembly string), as before.
R.tickMemoOff=false

-- The last item asked about (some 40 calls per tick, nearly all for the held item, each two
-- reflective calls). An item's class and fullType never change, and D.byType is fixed once the data has loaded.
local lastKeyItem,lastKey
function R.key(item)
    if not item then return nil end
    if item==lastKeyItem and not R.tickMemoOff then return lastKey end
    local key=instanceof(item,'HandWeapon') and D.byType[item:getFullType()] or nil
    lastKeyItem,lastKey=item,key
    return key
end

function R.isWeapon(item)
    return R.key(item)~=nil
end

-- A deployed underbarrel renders/toggles devices as its host; it must never use
-- the host's assembly stat layer or editor, which would overwrite launcher ammo.
function R.visualKey(item)
    return R.key(item) or (TWLaunchers and TWLaunchers.hostKey(item))
end

-- Vanilla attach/detach UI never handles Tarkov parts; the assembly window does.
function R.blockNativeAttach() return false end
function R.blockNativeDetach() return false end

function R.meta(item)
    return item and D.types[item:getFullType()] or nil
end

function R.isMagazine(tpl)
    return C.isClip(tpl)
end

function R.installedPath(part)
    local meta=R.meta(part)
    if not meta then return nil end
    if R.isMagazine(meta.tpl) then return 'mod_magazine' end
    local md=part:getModData()
    return type(md.TWPath)=='string' and md.TWPath or nil
end

-- Installed parts of a weapon: tree path -> template, plus native entries.
function R.read(weapon)
    local tree,entries,parts,problem={},{},{},nil
    local list=weapon:getAllWeaponParts()
    for i=0,list:size()-1 do
        local part=list:get(i)
        local meta=R.meta(part)
        local path=R.installedPath(part)
        if meta and path then
            if tree[path] then problem='duplicatePath' end
            tree[path]=meta.tpl
            parts[path]=part
            entries[#entries+1]={path=path,tpl=meta.tpl,copy=meta.copy,fullType=part:getFullType(),part=part}
        elseif meta then
            problem=problem or 'missingPath'
        end
    end
    table.sort(entries,function(a,b) return a.path<b.path end)
    return tree,entries,parts,problem
end

-- Snapshot cache: R.read rebuilt the assembly from the Java part list, about five reflective
-- calls per part, a dozen times every frame (lights, lasers, sights, poses, cartridges...). R.view returns the same read,
-- SHARED AND READ-ONLY, while TWZB.partsVersion is unchanged: Java PartsVersion compares what R.read reads (the part
-- objects in order, their IDs, mod data tables and TWPath), so an equal version is an equal read. R.read keeps building
-- fresh tables for callers that change them. R.snapshotOff (QA A/B) or no Java part: every view is a fresh read.
R.snapshots=setmetatable({},{__mode='k'})
R.snapshotOff=false
local function snapshot(weapon)
    if R.snapshotOff or not weapon then return nil end
    local zb=rawget(_G,'TWZB')
    local version=zb and zb.partsVersion and zb.partsVersion(weapon)
    if not version or version<=0 then return nil end
    local s=R.snapshots[weapon]
    if s and s.version==version then return s end
    local tree,entries,parts,problem=R.read(weapon)
    -- R.fingerprint's parts: each part's key, and the part itself where a sight mode or range adds a state signature.
    local list=weapon:getAllWeaponParts()
    local base,states={},{}
    for i=0,list:size()-1 do
        local part=list:get(i)
        local full=part:getFullType()
        base[i+1]=tostring(part:getID())..':'..full..':'..tostring(part:getModData().TWPath)
        states[i+1]=GeometryState.hasStates(full) and part or false
    end
    s={version=version,tree=tree,entries=entries,parts=parts,problem=problem,base=base,states=states,fingerprints={}}
    R.snapshots[weapon]=s
    return s
end

-- The fifth value: true for the shared snapshot (a cache keyed on its tables holds), nil for a fresh read.
function R.view(weapon)
    local s=snapshot(weapon)
    if not s then return R.read(weapon) end
    return s.tree,s.entries,s.parts,s.problem,true
end

-- An item that left the world (TW_RenderWatch, its square unloaded): every cache keyed by it is dropped.
function R.forget(weapon)
    R.cache[weapon]=nil;R.snapshots[weapon]=nil
    if R.stateless then R.stateless[weapon]=nil end
    if R.swapWaits then R.swapWaits[weapon]=nil end
    if R.handResetAt then R.handResetAt[weapon]=nil end
    if R.handRepaired then R.handRepaired[weapon]=nil end
    if Sight then
        if Sight.seen then Sight.seen[weapon]=nil end
        if Sight.ironCache then Sight.ironCache[weapon]=nil end
        if Sight.currentMemo then
            for player,m in pairs(Sight.currentMemo) do
                if m.weapon==weapon then Sight.currentMemo[player]=nil end
            end
        end
    end
    if Tactical then
        if Tactical.nvg then Tactical.nvg[weapon]=nil end
        if Tactical.torch then Tactical.torch[weapon]=nil end
    end
    local shotId=rawget(_G,'TWShotIdentity')
    if shotId and shotId.memo then shotId.memo[weapon]=nil end
    local gripTargets=rawget(_G,'TWGripTargets')
    if gripTargets and gripTargets.cache then gripTargets.cache[weapon]=nil end
    local mechanics=rawget(_G,'TWMechanics')
    if mechanics and mechanics.seen then mechanics.seen[weapon]=nil end
    if R.handWatch then
        for player,watch in pairs(R.handWatch) do
            if watch.weapon==weapon then
                R.handWatch[player]=nil
                if R.handSettling then R.handSettling[player]=nil end
            end
        end
    end
    if R.handSettling then
        for player in pairs(R.handSettling) do
            if player:getPrimaryHandItem()==weapon or player:getSecondaryHandItem()==weapon then
                R.handSettling[player]=nil
            end
        end
    end
    Render.forget(weapon)
end

-- Read-only tree of R.view.
function R.viewTree(weapon)
    return (R.view(weapon))
end

function R.tree(weapon)
    return (R.read(weapon))
end

function R.parts(weapon)
    local _,_,parts=R.read(weapon)
    return parts
end

function R.copyItem(source,target)
    target:copyModData(source:getModData())
    target:setID(source:getID())
    target:setConditionWhileLoading(source:getCondition())
    target:setFavorite(source:isFavorite())
    if source:isCustomName() then target:setName(source:getDisplayName()); target:setCustomName(true) end
    target:copyTimesRepairedFrom(source)
    target:copyConditionStatesFrom(source)
    if source.getCurrentUsesFloat and target.setCurrentUsesFloat then
        target:setCurrentUsesFloat(source:getCurrentUsesFloat())
    end
    if source.isCustomWeight and source:isCustomWeight() then
        target:setActualWeight(source:getActualWeight())
        target:setCustomWeight(true)
    end
    return target
end

-- Lowest native copy type of a template that is not installed yet.
function R.freeCopy(tree,entries,tpl)
    local used={}
    for _,e in ipairs(entries) do if e.tpl==tpl then used[e.copy]=true end end
    for copy=0,(D.items[tpl].copies or 1)-1 do
        if not used[copy] then return copy end
    end
end

function R.typeFor(tpl,copy)
    return copy==0 and D.items[tpl].pz or D.items[tpl].pz..'_'..copy
end

function R.modifiers(weapon,tree,s)
    local key=R.key(weapon)
    if not key then return nil end
    local p=C.pzStats(key,tree or R.tree(weapon),s)
    -- In Gunworks RealAuto/RealBurst the cadence comes from the Tarkov RPM
    -- (RateOfFire.canFire) alone. Gunworks' layer sets RecoilDelay 1 so that
    -- holding the trigger keeps firing; this layer runs after it and sets 0: the
    -- engine truncates 1 x (1-Aiming/40) x (1-(2*Strength-10)/40) to 0 for most
    -- characters anyway, and a 1 left the rest a whole extra update per shot
    -- (Glock 18C, MP9N and Vector short of their RPM at 60 updates/s).
    local mode=weapon:getFireMode()
    -- The fired round's Tarkov extras (TW/Data/Ammo): applied to this layer's own
    -- values from the assembly, so they never accumulate.
    local extra=D.ammo.extras[weapon:getModData().ActiveAmmoProfile or ''] or {}
    local recoil=p.recoilDelay
    if mode=='RealAuto' or mode=='RealBurst' then recoil=0
    elseif extra.recoil then recoil=math.max(1,math.floor(recoil*extra.recoil+0.5)) end
    local sound,volume=p.soundRadius,p.soundVolume
    if extra.sound then
        sound=math.max(1,math.floor(sound*extra.sound+0.5))
        volume=math.max(1,math.floor(volume*extra.sound+0.5))
    end
    local hit=extra.hit and math.max(1,math.floor(p.hitChance*extra.hit+0.5)) or p.hitChance
    local result={Stats.Set('AimingTime',p.aimingTime),Stats.Set('RecoilDelay',recoil),Stats.Set('SoundRadius',sound),
        Stats.Set('SoundVolume',volume),Stats.Set('MaxRange',p.maxRange),Stats.Set('MaxAmmo',p.maxAmmo),Stats.Set('HitChance',hit)}
    -- The suppressed shot is a separate Tarkov sound event (TW_Sounds).
    if p.swingSound then result[#result+1]=Stats.Set('SwingSound',p.swingSound) end
    return result
end

-- Where an item is, for the screens and the actions that read or change it (the
-- inspect window closed at once for a weapon in a bag or in a container). PZ's reach is wider than the
-- main inventory: the player's inventory and every bag in it (ItemContainer:containsRecursive), and, on a
-- client, the containers the loot window shows - the floor and the world, bag and vehicle containers of
-- the reachable squares (ISInventoryPaneContextMenu.getContainers is the game's own list of them).
function R.inInventory(player,item)
    return player~=nil and item~=nil and player:getInventory():containsRecursive(item)==true
end

-- Depth of the bag scan (main inventory -> bag -> bag -> bag), as R.looseParts.
local REACH_DEPTH=3

-- Every item the player carries, main inventory first and then each bag inside it; the callback
-- returning true stops the walk.
function R.eachItem(player,fn)
    local function scan(container,depth)
        local items=container:getItems()
        for i=0,items:size()-1 do
            local item=items:get(i)
            if fn(item) then return true end
            if depth<REACH_DEPTH and instanceof(item,'InventoryContainer') and scan(item:getInventory(),depth+1) then return true end
        end
        return false
    end
    return player~=nil and scan(player:getInventory(),0) or false
end

-- The item with an ID in the player's inventory or a bag in it (the multiplayer action's liveness check:
-- the item's own copy reaches the server, the ID does not change with the container).
function R.inInventoryID(player,id)
    return R.eachItem(player,function(item) return item:getID()==id end)==true
end

-- Containers the loot window shows: the floor, world containers of the reachable squares and the bags and
-- vehicle part containers in them (the game's own list: ISInventoryPage:refreshBackpacks fills these buttons).
-- Client only (the server has no loot window): empty there.
function R.lootContainers(player)
    local set={}
    if player==nil or type(getPlayerLoot)~='function' then return set end
    local page=getPlayerLoot(player:getPlayerNum())
    if not page then return set end
    local ok=pcall(function()
        local pane=page.inventoryPane
        local shown=pane and pane.inventoryPage
        for _,button in ipairs(shown and shown.backpacks or {}) do
            if button.inventory then set[button.inventory]=true end
        end
    end)
    if not ok then set={} end
    return set
end

-- Whether the player can currently see and handle an item: carried, or in a container the loot window
-- shows (a crate on a reachable square, the floor, a car trunk, a bag in them). Walking away or closing
-- the container takes the item out of reach; nothing else does.
local LOOT_DEPTH=4
function R.reachable(player,item)
    if player==nil or item==nil then return false end
    if R.inInventory(player,item) then return true end
    local loot=R.lootContainers(player)
    local container=item:getContainer()
    for _=1,LOOT_DEPTH do
        if not container then return false end
        if loot[container] then return true end
        local holder=container:getContainingItem()
        container=holder and holder:getContainer() or nil
    end
    return false
end

-- Loose (not installed) Tarkov parts the player carries, by template: items
-- in the main inventory and items in bags inside it, each sorted by ID.
-- A copy-lane item (`P_<tpl>_1` …) is the same part and counts as its template.
function R.looseParts(player,emptyOnly)
    local main,nested={},{}
    local function collect(container,target,depth)
        local items=container:getItems()
        for i=0,items:size()-1 do
            local item=items:get(i)
            local meta=R.meta(item)
            if meta and not item:getModData().TWPath and not (emptyOnly and Assembly.children(item)) then
                target[meta.tpl]=target[meta.tpl] or {}
                table.insert(target[meta.tpl],item)
            elseif depth<3 and instanceof(item,'InventoryContainer') then
                collect(item:getInventory(),nested,depth+1)
            end
        end
    end
    collect(player:getInventory(),main,0)
    for _,list in pairs(main) do table.sort(list,function(a,b) return a:getID()<b:getID() end) end
    for _,list in pairs(nested) do table.sort(list,function(a,b) return a:getID()<b:getID() end) end
    return main,nested
end

-- First loose part of a template the player carries (the main inventory first, then its bags): actions
-- resolve their part lazily, because earlier steps of a build may return it.
function R.findLoose(player,tpl,emptyOnly)
    local best
    R.eachItem(player,function(item)
        local meta=R.meta(item)
        if meta and meta.tpl==tpl and not item:getModData().TWPath
            and not (emptyOnly and Assembly.children(item))
            and (not best or item:getID()<best:getID()) then best=item end
    end)
    return best
end

local Sight=require('TW/SightState')

-- C.sights of the weapon's shared snapshot is kept with the snapshot (S.current walked every
-- slot of every part each call, several times per tick). Only for the snapshot's own tree, which nobody changes; any
-- other tree (a fresh read a caller may edit) is enumerated anew. No caller changes the channel tables.
function R.sights(weapon,tree,key)
    local s=weapon and not R.tickMemoOff and R.snapshots[weapon]
    if not (s and s.tree==tree) then return C.sights(tree,key) end
    if s.sights==nil or s.sightsKey~=key then s.sights,s.sightsKey=C.sights(tree,key),key end
    return s.sights
end

-- Keep the old highest-magnification default until the user selects a channel.
-- Enumeration itself follows the original assembly/scope order.
function R.updateSight(weapon,tree,parts)
    local sights=R.sights(weapon,tree,R.key(weapon))
    local md=weapon:getModData()
    local wanted,first
    if md.TW and md.TW.sight then
        for _,s in ipairs(sights) do
            if s.path==md.TW.sight then
                first=first or s
                if s.channel==(md.TW.sightChannel or 0) then wanted=s;break end
            end
        end
    end
    wanted=wanted or (md.TW and C.sightAlias(sights,md.TW.sight,md.TW.sightChannel)) or first
    if not wanted then
        for _,s in ipairs(sights) do
            if s.kind~='iron' and (not wanted or (s.sight and s.sight.zoomMax or 1)>(wanted.sight and wanted.sight.zoomMax or 1)) then wanted=s end
        end
    end
    wanted=wanted or sights[1]
    local part=wanted and wanted.kind~='iron' and parts[wanted.path] or nil
    local view
    if wanted then
        view=Sight.bind(weapon,wanted,parts)
        if part and part.setMinSightRange and part.setMaxSightRange then
            local minimum,maximum=C.sightBand(view.magnification)
            if not part.getMinSightRange or part:getMinSightRange()~=minimum then part:setMinSightRange(minimum) end
            if not part.getMaxSightRange or part:getMaxSightRange()~=maximum then part:setMaxSightRange(maximum) end
        end
    end
    if weapon:getActiveSight()~=part then weapon:setActiveSight(part) end
    md.TW=md.TW or {}
    md.TW.activeSight=wanted and wanted.path or nil
    md.TW.activeSightChannel=wanted and wanted.channel or nil
    -- The bound view too (TW/SightState S.current returned a second bind of the same channel and parts: the same view).
    return wanted,view
end

-- Make an installed sight the active one: the choice (sight), the sight in use (activeSight, read
-- by TW/OpticView) and the native active optics part.
function R.selectSight(weapon,path,index)
    local key=R.key(weapon)
    if not key then return end
    local tree,_,parts=R.read(weapon)
    local sights=R.sights(weapon,tree,key)
    local selected=C.sightAlias(sights,path,index)
    for _,s in ipairs(sights) do
        if s.path==path and (index==nil or s.channel==index) then
            selected=s
            break
        end
    end
    if not selected then return end
    local md=weapon:getModData()
    md.TW=md.TW or {}
    md.TW.sight=selected.path
    md.TW.sightChannel=selected.channel
    R.updateSight(weapon,tree,parts)
    return selected
end

function R.cycleSight(weapon)
    local key=R.key(weapon)
    if not key then return end
    local tree,_,parts=R.read(weapon)
    local sights=C.sights(tree,key)
    if #sights<2 then return end
    local current=R.updateSight(weapon,tree,parts)
    local index=1
    for i,s in ipairs(sights) do if current and s.path==current.path and s.channel==current.channel then index=i end end
    local selected=sights[index%#sights+1]
    return R.selectSight(weapon,selected.path,selected.channel)
end

local function report(weapon,reason)
    local id=tostring(weapon:getID())..':'..tostring(reason)
    if R.reported[id] then return end
    R.reported[id]=true
    print('[TW] Assembly needs attention: '..tostring(weapon:getFullType())..' '..tostring(reason))
end

-- ground: the weapon lies on the ground (TW_RenderWatch); its copy is not taken from a held one (TW/Render). False when
-- no copy was free for it.
function R.applyRender(weapon,ground)
    local key=R.key(weapon)
    if not key then return false end
    local tree,entries,parts=R.read(weapon)
    -- Through Render.groundRequest as well: a wrapper of Render.apply (TW/ReloadVisual) passes four arguments.
    Render.groundRequest=ground and true or nil
    local applied=Render.apply(weapon,key,tree,entries,ground)
    Render.groundRequest=nil
    Tactical.prepare(weapon,key,tree,parts)
    return applied~=false
end

-- The reload follows the installed magazine where Tarkov offers both kinds in one
-- slot (SKS, Mosin): the built-in box is loaded round by round (Brita B42 port's
-- boltactionnomag scheme), a detachable magazine through Gunworks.
function R.applyMagazineMode(weapon,key,tree)
    local w=D.weapons[key]
    if not w.mixedMagazine then return end
    local installed=tree.mod_magazine
    local internal=installed~=nil and not C.isClip(installed)
    local wanted=WeaponReloadType[internal and w.reloadInternal or w.reloadClip]
    if wanted and weapon:getWeaponReloadType()~=wanted then weapon:setWeaponReloadType(wanted) end
    if internal then
        if weapon:getMagazineType() then weapon:setMagazineType(nil) end
    elseif not weapon:getMagazineType() and w.magazines[1] then
        weapon:setMagazineType(w.magazines[1])
    end
end

-- A built-in magazine in the weapon: Gunworks has no magazine profile for it, so a
-- reload loads loose rounds (vanilla reload or the Gunworks AmmoList path).
function R.hasBuiltInMagazine(weapon)
    local key=R.key(weapon)
    if not key or not D.weapons[key].mixedMagazine then return false end
    local tpl=R.tree(weapon).mod_magazine
    return tpl~=nil and not C.isClip(tpl)
end
local getProfileForGun=Magazine.GetProfileForGun
function Magazine.GetProfileForGun(gun)
    if gun and R.hasBuiltInMagazine(gun) then return nil end
    return getProfileForGun(gun)
end

local function clearSavedMagazine(weapon)
    if Magazine.ClearMagazineType then Magazine.ClearMagazineType(weapon)
    else weapon:getModData().MagazineType=nil end
end

local function validClipFor(key,full)
    if type(full)~='string' or full=='' then return nil end
    local meta=D.types[full]
    if not meta or not C.isClip(meta.tpl) then return nil end
    local w=D.weapons[key]
    local clip=C.clipType(key,meta.tpl)
    for _,allowed in ipairs(w and w.magazines or {}) do
        if allowed==clip then return clip,meta.tpl end
    end
    return nil
end

-- Native HandWeapon serialization (save/load, EquipPacket) and SyncHandWeaponFieldsPacket
-- omit magazineType and maxAmmo, leaving a deserialized or client weapon with its script
-- default MagazineType (nil on mixed-magazine rifles, which also clears containsClip).
-- Reconcile logical magazineType and maxAmmo from the replicated/saved MagazineType modData
-- and attached Clip part before Gunworks' attachment sync or a refresh reads them.
function R.syncMagazine(weapon,magTypeOverride)
    local key=R.key(weapon)
    if not key then return magTypeOverride end
    local w=D.weapons[key]
    local clipPart=weapon:getWeaponPart('Clip') or (weapon.getWeaponPart and weapon:getWeaponPart('Magazine'))
    if w.mixedMagazine then
        local list=weapon:getAllWeaponParts()
        for i=0,list:size()-1 do
            local part=list:get(i)
            local meta=R.meta(part)
            if meta and not R.isMagazine(meta.tpl) and R.installedPath(part)=='mod_magazine' then
                if clipPart then weapon:detachWeaponPart(clipPart) end
                clearSavedMagazine(weapon)
                if weapon:getMagazineType() then weapon:setMagazineType(nil) end
                if weapon:isContainsClip() then weapon:setContainsClip(false) end
                local wantedReload=WeaponReloadType[w.reloadInternal]
                if wantedReload and weapon:getWeaponReloadType()~=wantedReload then weapon:setWeaponReloadType(wantedReload) end
                return nil
            end
        end
    end
    if #w.magazines==0 then return nil end
    local rawCurrent=weapon:getMagazineType()
    local wasNullMag=(rawCurrent==nil or rawCurrent=='')
    local md=weapon:getModData()
    local savedMag,savedTpl=validClipFor(key,Magazine.GetMagazineType and Magazine.GetMagazineType(weapon) or md.MagazineType)
    local partMag,partTpl=validClipFor(key,clipPart and clipPart:getFullType())
    local currentMag,currentTpl=validClipFor(key,rawCurrent)
    local overrideMag,overrideTpl=validClipFor(key,magTypeOverride)
    if not weapon:isContainsClip() and wasNullMag and savedMag then
        weapon:setMagazineType(savedMag)
        weapon:setContainsClip(true)
        currentMag,currentTpl=savedMag,savedTpl
    end
    if w.mixedMagazine then
        local wantedReload=WeaponReloadType[w.reloadClip]
        if wantedReload and weapon:getWeaponReloadType()~=wantedReload then weapon:setWeaponReloadType(wantedReload) end
    end
    if weapon:isContainsClip() then
        local wanted,tpl
        if overrideMag and (not savedMag or savedMag==overrideMag or currentMag==overrideMag) then
            wanted,tpl=overrideMag,overrideTpl
        else
            wanted=savedMag or partMag or currentMag or w.magazines[1]
            tpl=savedTpl or partTpl or currentTpl or (wanted and D.types[wanted] and D.types[wanted].tpl)
        end
        if wanted and weapon:getMagazineType()~=wanted then weapon:setMagazineType(wanted) end
        if tpl and D.items[tpl] and D.items[tpl].capacity and weapon:getMaxAmmo()~=D.items[tpl].capacity then
            weapon:setMaxAmmo(D.items[tpl].capacity)
        end
        return wanted
    end
    if savedMag or md.MagazineType~=nil then clearSavedMagazine(weapon) end
    local fallback=overrideMag or currentMag or w.magazines[1]
    if fallback and weapon:getMagazineType()~=fallback then weapon:setMagazineType(fallback) end
    return fallback
end

local manageMagazineAttachment=Magazine.manageMagazineAttachment
if manageMagazineAttachment then
    function Magazine.manageMagazineAttachment(weapon,magTypeOverride)
        if weapon and R.key(weapon) then
            magTypeOverride=R.syncMagazine(weapon,magTypeOverride)
        end
        return manageMagazineAttachment(weapon,magTypeOverride)
    end
end

local restoreMagazineType=Magazine.RestoreMagazineType
if restoreMagazineType then
    function Magazine.RestoreMagazineType(weapon)
        if weapon and R.key(weapon) then
            R.syncMagazine(weapon)
            return
        end
        return restoreMagazineType(weapon)
    end
end

local function reconcileMagazineAttachment(weapon,forceSync)
    local md=weapon:getModData()
    local clip=weapon:getWeaponPart('Clip')
    local saved=Magazine.GetMagazineType and Magazine.GetMagazineType(weapon) or md.MagazineType
    if forceSync
        or (saved~=nil and saved~='' and (weapon:getMagazineType()~=saved or not clip or clip:getFullType()~=saved))
        or ((clip~=nil)~=(weapon:isContainsClip()==true)) then
        local wanted=R.syncMagazine(weapon)
        clip=weapon:getWeaponPart('Clip')
        if Magazine.manageMagazineAttachment and ((clip~=nil)~=(weapon:isContainsClip()==true)
            or (weapon:isContainsClip() and wanted and clip:getFullType()~=wanted)) then
            Magazine.manageMagazineAttachment(weapon,wanted)
        end
    end
end

function R.refresh(weapon,player)
    R.refreshed=(R.refreshed or 0)+1
    local key=R.key(weapon)
    if not key then return end
    Magazine.manageMagazineAttachment(weapon)
    local tree,entries,parts,problem=R.read(weapon)
    R.applyMagazineMode(weapon,key,tree)
    local valid,reason=C.validate(key,tree,true)
    local s=C.stats(key,tree)
    if problem or not valid then
        s.ready=false
        report(weapon,problem or reason)
    end
    for _,modifier in ipairs(R.modifiers(weapon,tree,s)) do modifier(weapon,nil) end
    -- Unseen weapons built inside closed loot containers defer 3D pool allocation until
    -- equipped, dropped, or opened in UI (where R.update / R.ensureVisible / Render.preview run).
    if not (R._deferLootRender and not player) then
        Render.apply(weapon,key,tree,entries)
    end
    local sight=R.updateSight(weapon,tree,parts)
    Tactical.prepare(weapon,key,tree,parts)
    local md=weapon:getModData()
    local previous=md.TW or {}
    md.TW={schema=2,key=key,ready=s.ready,ergonomics=s.ergonomics,recoilUp=s.recoilUp,recoilBack=s.recoilBack,weight=s.weight,
        sight=previous.sight,activeSight=sight and sight.path or nil,
        sightChannel=previous.sightChannel,activeSightChannel=sight and sight.channel or nil}
    if player and not s.ready then
        if player:getPrimaryHandItem()==weapon then player:setPrimaryHandItem(nil) end
        if player:getSecondaryHandItem()==weapon then player:setSecondaryHandItem(nil) end
    end
    if player then
        if R.handSettling then R.handSettling[player]=math.max(R.handSettling[player] or 0,2) end
        player:resetEquippedHandsModels()
    end
    return s
end

local function compareDepthPath(a,b)
    local da,db=C.depth(a),C.depth(b)
    if da~=db then return da<db end
    return a<b
end

function R.createDefault(weapon,overrideTree)
    -- No Gunworks reapply here: its shadow copies also call OnCreate.
    local key=R.key(weapon)
    if not key then return end
    local customTree=overrideTree
    if not customTree and R._pendingCreateTree and R._pendingCreateKey==key then
        customTree=R._pendingCreateTree
        R._pendingCreateTree=nil
        R._pendingCreateKey=nil
    end
    if customTree and C.validate(key,customTree) then
        local paths={}
        for path,tpl in pairs(customTree) do if not R.isMagazine(tpl) then paths[#paths+1]=path end end
        Sort.by(paths,compareDepthPath)
        local used={}
        local okParts=true
        for i=1,#paths do
            local path=paths[i]
            local tpl=customTree[path]
            local copy=used[tpl] or 0
            used[tpl]=copy+1
            local part=instanceItem(R.typeFor(tpl,copy))
            if not part then okParts=false; break end
            part:getModData().TWPath=path
            weapon:attachWeaponPart(part,false)
        end
        if okParts then
            R._pendingCreateConsumed=true
            weapon:setCurrentAmmoCount(0)
            weapon:setRoundChambered(false)
            weapon:getModData().AmmoList=nil
            if C.isClip(customTree.mod_magazine) then
                local full=C.clipType(key,customTree.mod_magazine)
                weapon:setMagazineType(full)
                Magazine.SaveMagazineType(weapon,full)
                weapon:setMaxAmmo(D.items[customTree.mod_magazine].capacity)
                weapon:setContainsClip(true)
                Magazine.manageMagazineAttachment(weapon,full)
            else
                clearSavedMagazine(weapon)
                weapon:setContainsClip(false)
                Magazine.manageMagazineAttachment(weapon)
            end
            R.refresh(weapon,nil)
            return
        end
        local list=weapon:getAllWeaponParts()
        local installed={}
        for i=0,list:size()-1 do installed[#installed+1]=list:get(i) end
        for i=1,#installed do weapon:detachWeaponPart(installed[i]) end
    end
    local preset=C.presetTree(key)
    assert(C.validate(key,preset))
    local paths={}
    for path in pairs(preset) do paths[#paths+1]=path end
    Sort.by(paths,compareDepthPath)
    local used={}
    for i=1,#paths do
        local path=paths[i]
        local tpl=preset[path]
        local copy=used[tpl] or 0
        used[tpl]=copy+1
        local full=R.isMagazine(tpl) and C.clipType(key,tpl) or R.typeFor(tpl,copy)
        local part=assert(instanceItem(full),'[TW] Missing default item '..full)
        if not R.isMagazine(tpl) then part:getModData().TWPath=path end
        weapon:attachWeaponPart(part,false)
    end
    weapon:setContainsClip(C.isClip(preset.mod_magazine))
    weapon:setCurrentAmmoCount(0)
    R.refresh(weapon,nil)
end

-- partTransfer is a client preview only: the normal install/replace actions never pass it.
-- The item must finish its vanilla transfer before shared/server mutation can use it.
local function loose(player,weapon,part,partTransfer,world)
    local carried=R.inInventory(player,part)
    local preview=partTransfer and (world and R.sourceAccessible(player,part) or not world and not isServer() and R.reachable(player,part))
    if not part or not (carried or preview) then return false,'notInInventory' end
    local meta=R.meta(part)
    if not meta then return false,'unknownPart' end
    if R.isMagazine(meta.tpl) then return false,'useMagazineReload' end
    -- A loose engine alias of a part (`P_<tpl>_1`, `_2` … the copy lanes of one template) is that same part and
    -- installs as its template; only a part that sits on a weapon carries TWPath (the alias
    -- types looked like duplicates of the part, and only the first one worked).
    if part:getModData().TWPath then return false,'installedAlias' end
    return true,nil,meta
end

-- transfer: the weapon is in a container the player can reach but does not carry (a crate, the floor, a car
-- trunk), and the caller brings it into the inventory with a transfer action before the change (the client's
-- context menu does). The server of a multiplayer game has no loot window, so it never takes this path and
-- still refuses a weapon the player does not carry.
local function awaited(player,weapon,transfer)
    return R.inInventory(player,weapon) or (transfer and R.sourceAccessible(player,weapon)) or false
end

-- NetTimedAction resolves an InventoryItem from its native ContainerID and item ID.
-- Authorize that resolved instance again when the action starts and completes.
function R.sourceAccessible(player,item)
    if not player or not item then return false end
    if R.inInventory(player,item) then return true end
    local holder=item:getContainer()
    if not holder or not holder:contains(item) or not holder:isExistYet() or not holder:isRemoveItemAllowed(item) then return false end
    if holder.isLockedToCharacter and holder:isLockedToCharacter(player) then return false end
    if not isServer() then
        local options=rawget(_G,'TWAssemblyInventoryOptions')
        return (not options or options.enabled()) and R.reachable(player,item)
    end
    local parent=holder:getParent()
    local bag=holder:getContainingItem()
    local world=bag and bag:getWorldItem()
    local vehiclePart=holder:getVehiclePart()
    local square=world and world:getSquare() or holder:getSourceGrid()
    local here=player:getCurrentSquare()
    if not here or not square or here:getZ()~=square:getZ() or math.abs(here:getX()-square:getX())>1
        or math.abs(here:getY()-square:getY())>1 or here~=square and not here:canReachTo(square) then return false end
    if not SafeHouse.isSafehouseAllowLoot(square,player) then return false end
    if bag then return world and world:getObjectIndex()>=0 and bag:getInventory()==holder or false end
    if vehiclePart then
        local vehicle=vehiclePart:getVehicle()
        return vehicle and vehiclePart:getItemContainer()==holder and vehicle:canAccessContainer(vehiclePart:getIndex(),player)
    end
    if instanceof(parent,'IsoDeadBody') then
        return parent:getStaticMovingObjectIndex()>=0 and not parent:isAnimal() and parent:getContainer()==holder
    end
    return parent~=nil and not instanceof(parent,'IsoGameCharacter') and parent:getObjectIndex()>=0
        and parent:getSquare()==square and parent:getContainerIndex(holder)>=0
end

function R.syncSource(player,item)
    local holder=item:getContainer()
    if isServer() and holder and not R.inInventory(player,item) then
        -- The player-field packets address carried items. A changed world item must
        -- also reach peers that had this container open before the transfer.
        sendRemoveItemFromContainer(holder,item)
        sendAddItemToContainer(holder,item)
    elseif R.key(item) then
        if syncHandWeaponFields then syncHandWeaponFields(player,item) end
    else
        if syncItemModData then syncItemModData(player,item) end
        if syncItemFields then syncItemFields(player,item) end
    end
    if holder and holder.setDrawDirty then holder:setDrawDirty(true) end
end

function R.fitsInPlace(player,base,part,removedWeight)
    local holder=base:getContainer()
    if not holder then return false end
    if holder==player:getInventory() then return true end
    local growth=part:getActualWeight()-(removedWeight or 0)
    if growth<=0 then return true end
    local bag=holder:getContainingItem()
    local limit=bag and bag.getMaxItemSize and bag:getMaxItemSize() or 0
    if limit>0 and base:getActualWeight()+growth>limit then return false end
    return part:getContainer()==holder or not holder.hasRoomFor or holder:hasRoomFor(player,growth)
end

function R.canInstall(player,weapon,part,path,transfer,partTransfer)
    local key=R.key(weapon)
    if not key or not part then return false,'invalidItem' end
    if not awaited(player,weapon,transfer) then return false,'notInInventory' end
    local ok,reason,meta=loose(player,weapon,part,partTransfer)
    if not ok then return false,reason end
    local tree,entries=R.read(weapon)
    local nextTree
    nextTree,reason=C.install(key,tree,path,meta.tpl)
    if not nextTree then return false,reason end
    if not R.freeCopy(tree,entries,meta.tpl) then return false,'maxCopies' end
    local children=Assembly.children(part)
    if children then
        for relative,row in pairs(children) do nextTree[path..'/'..relative]=row.tpl end
        ok,reason=C.validate(key,nextTree)
        if not ok then return false,reason end
    end
    return true,nil,nextTree
end

local function attach(player,weapon,installed,path)
    if path then installed:getModData().TWPath=path end
    weapon:attachWeaponPart(player,installed,false)
end

local function inHands(player,weapon)
    return player:getPrimaryHandItem()==weapon or player:getSecondaryHandItem()==weapon
end

-- held: the weapon was in the hands before the change (refresh unequips a weapon that lost a vital part).
local function sync(player,weapon,held)
    if syncHandWeaponFields then syncHandWeaponFields(player,weapon) end
    -- SyncHandWeaponFields reaches the owner only; other clients keep their own copy of a weapon in
    -- the hands from the last Equip packet (B42), so a part put on or taken off (or the weapon taken
    -- out of the hands) showed on the other players only after the next equip. The server sends the
    -- hands again.
    if isServer() and sendEquip and held then sendEquip(player) end
end

local function installParts(part,path,entries)
    local tpl=R.meta(part).tpl
    local copy=R.freeCopy(nil,entries,tpl)
    local root=copy and instanceItem(R.typeFor(tpl,copy))
    if not root then return nil end
    R.copyItem(part,root)
    local children=Assembly.children(part)
    if children then Assembly.write(root,nil) end
    local installed={{part=root,path=path}}
    entries[#entries+1]={tpl=tpl,copy=copy}
    for _,entry in ipairs(C.entries(Assembly.tree(children))) do
        copy=R.freeCopy(nil,entries,entry.tpl)
        local child=copy and Assembly.materialize(children[entry.path],R.typeFor(entry.tpl,copy))
        if not child then return nil end
        installed[#installed+1]={part=child,path=path..'/'..entry.path}
        entries[#entries+1]={tpl=entry.tpl,copy=copy}
    end
    return installed
end

local function attachParts(player,weapon,installed)
    for _,entry in ipairs(installed) do
        attach(player,weapon,entry.part,entry.path)
        if not weapon:getAllWeaponParts():contains(entry.part) then error('native attachment rejected') end
    end
end

local function detachParts(player,weapon,installed)
    for i=#installed,1,-1 do
        local part=installed[i].part
        if weapon:getAllWeaponParts():contains(part) then weapon:detachWeaponPart(player,part,false) end
    end
end

function R.install(player,weapon,part,path)
    local valid,reason=R.canInstall(player,weapon,part,path)
    if not valid then return false,reason end
    local held=inHands(player,weapon)
    local _,entries=R.read(weapon)
    local installed=installParts(part,path,entries)
    if not installed then return false,'missingNativeAlias' end
    local applied,err=pcall(function()
        attachParts(player,weapon,installed)
        R.refresh(weapon,player)
    end)
    if not applied then
        detachParts(player,weapon,installed)
        pcall(R.refresh,weapon,player)
        print('[TW] Install rolled back: '..tostring(err))
        return false,'nativeApplyFailed'
    end
    -- The part leaves the container it is in: the main inventory, or the bag it was carried in.
    local holder=part:getContainer() or player:getInventory()
    holder:Remove(part)
    if sendRemoveItemFromContainer then sendRemoveItemFromContainer(holder,part) end
    sync(player,weapon,held)
    return true
end

local function attachmentSource(player,base,fromPath,expectedID)
    local key=R.key(base)
    local looseRoot=not key and fromPath=='' and Assembly.record(base,true)
    if not key and (not (looseRoot or Assembly.template(base)) or R.installedPath(base)) then return nil end
    if not R.sourceAccessible(player,base) then return nil end
    if not key and fromPath=='' then
        if looseRoot and base:getID()==expectedID then return looseRoot,Assembly.children(base) or {},nil,nil,false end
        return nil
    end
    if key then
        local allowed=R.canRemove(player,base,fromPath,true,true)
        if not allowed then return nil end
        local tree,_,parts=R.read(base)
        local root=parts[fromPath]
        if not root or root:getID()~=expectedID then return nil end
        local row,branch,removed=Assembly.record(root),{},{}
        if not row then return nil end
        for _,path in ipairs(C.children(tree,fromPath)) do
            local child=Assembly.record(parts[path])
            if not child then return nil end
            branch[path:sub(#fromPath+2)]=child
            removed[#removed+1]=parts[path]
        end
        removed[#removed+1]=root
        local nextTree=C.removeBranch(key,tree,fromPath)
        return row,branch,nil,removed,C.stats(key,tree).ready and not C.stats(key,nextTree).ready
    end
    local row,branch,remaining=Assembly.split(Assembly.children(base),fromPath)
    if row and row.id==expectedID then return row,branch,remaining end
end

local function sourceSignature(row,branch)
    local paths={}
    for relative,part in pairs(branch) do paths[#paths+1]=relative..':'..part.id end
    table.sort(paths)
    return row.id..'|'..table.concat(paths,'|'),#paths
end

function R.describeAttachmentSource(player,base,path,id)
    local row,branch,_,removed,incomplete=attachmentSource(player,base,path,id)
    if not row then return nil end
    local signature,count=sourceSignature(row,branch)
    return row,branch,{signature=signature,children=count,donor=removed~=nil,incomplete=incomplete}
end

local function weaponBranch(weapon,path)
    local tree,entries,parts=R.read(weapon)
    local root=parts[path]
    local branch={}
    for _,p in ipairs(C.children(tree,path)) do
        local row=Assembly.record(parts[p],true)
        if not row then return nil end
        branch[p:sub(#path+2)]=row
    end
    return {root=root,row=root and Assembly.record(root,true),branch=branch,tree=tree,entries=entries,parts=parts}
end

function R.attachmentSignature(weapon,path)
    if not R.key(weapon) or type(path)~='string' or path=='' then return nil end
    local state=weaponBranch(weapon,path)
    if not state or state.root and not state.row then return nil end
    if not state.root then return '' end
    return (sourceSignature(state.row,state.branch))
end

local function selectPaths(branch,text)
    if text==nil then return C.copy(branch) end
    if type(text)~='string' then return nil end
    local selected={}
    for path in text:gmatch('[^\n]+') do
        if not branch[path] or selected[path] then return nil end
        selected[path]=branch[path]
    end
    for path in pairs(selected) do
        local parent=C.parent(path)
        if parent~='' and not selected[parent] then return nil end
    end
    return selected
end

local function makeModule(row,branch)
    local item=Assembly.materialize(row)
    if item then Assembly.write(item,branch) end
    return item
end

-- Return complete surplus branches to the source container. A child under
-- a discarded parent travels with that parent and never appears twice.
local function surplusModules(branch,kept)
    local result={}
    for path,row in pairs(branch) do
        local parent=C.parent(path)
        if not kept[path] and (parent=='' or kept[parent]) then
            local _,desc=Assembly.split(branch,path)
            local item=makeModule(row,desc)
            if not item then return nil end
            result[#result+1]=item
        end
    end
    return result
end

local function sourcePlan(player,base,sourcePath,id,expected,keep,priorAdded)
    local row,branch,remaining,removed,incomplete=attachmentSource(player,base,sourcePath,id)
    if not row then return nil,'notInInventory' end
    local signature,count=sourceSignature(row,branch)
    if expected and signature~=expected then return nil,'notInInventory' end
    local kept=selectPaths(branch,keep)
    if not kept then return nil,'invalidItem' end
    local extras=surplusModules(branch,kept)
    local holder=base:getContainer()
    if not extras or not holder then return nil,'notInInventory' end
    local bag=holder:getContainingItem()
    local maxSize=bag and bag.getMaxItemSize and bag:getMaxItemSize() or 0
    for _,item in ipairs(extras) do
        if holder.isItemAllowed and not holder:isItemAllowed(item) then return nil,'containerRejected' end
        if maxSize>0 and item:getUnequippedWeight()>maxSize then return nil,'containerRejected' end
    end
    local rootLoose=sourcePath==''
    local netRows=#extras-(rootLoose and 1 or 0)
    if #extras>0 and holder.getCapacityWeight and holder.getEffectiveCapacity then
        local freed=row.weight
        for _,child in pairs(kept) do freed=freed+child.weight end
        if holder:getCapacityWeight()-freed>holder:getEffectiveCapacity(player)+0.001 then return nil,'containerRejected' end
    end
    if (isClient() or isServer()) and #extras>0 and not R.inInventory(player,base) and getServerOptions then
        local limit=getServerOptions():getInteger('ItemNumbersLimitPerContainer')
        if limit>0 and holder:getItems():size()+netRows+(priorAdded or 0)>limit then return nil,'containerRejected' end
    end
    return {row=row,kept=kept,remaining=remaining,removed=removed,extras=extras,holder=holder,rootLoose=rootLoose,netRows=netRows,
        info={signature=signature,children=count,donor=removed~=nil,incomplete=incomplete}}
end

function R.canPresetReturn(player,base,sourcePath,id,expected,keep,priorAdded)
    local plan,reason=sourcePlan(player,base,sourcePath,id,expected,keep,priorAdded)
    return plan~=nil,reason,plan and plan.netRows
end

local function transferPlan(player,weapon,base,path,sourcePath,id,expected,keep,targetSignature,retain,worldTarget)
    if type(path)~='string' or path=='' or type(sourcePath)~='string' then return nil,'invalidItem' end
    local key=R.key(weapon)
    if not key or weapon==base or not awaited(player,weapon,worldTarget) then return nil,'notInInventory' end
    local plan,reason=sourcePlan(player,base,sourcePath,id,expected,keep)
    if not plan then return nil,reason end
    local old=weaponBranch(weapon,path)
    if not old or old.root and not old.row then return nil,'invalidItem' end
    local sig=old.row and sourceSignature(old.row,old.branch) or ''
    if sig~=(targetSignature or '') then return nil,'invalidItem' end
    local selected=selectPaths(old.branch,retain or '')
    if not selected then return nil,'invalidItem' end
    local tree=C.copy(old.tree)
    local freed={}
    plan.detach={}
    local displaced={}
    if old.root then
        local allowed
        allowed,reason=R.canRemove(player,weapon,path,true,worldTarget)
        if not allowed then return nil,reason end
        for _,child in ipairs(C.children(tree,path)) do
            local rel=child:sub(#path+2)
            if not selected[rel] then
                plan.detach[#plan.detach+1]=old.parts[child]
                freed[child],tree[child],displaced[rel]=true,nil,old.branch[rel]
            end
        end
        plan.detach[#plan.detach+1]=old.root
        freed[path]=true
        -- Descendants whose parent stayed on the target become separate modules.
        local below,roots={},{}
        for rel,row in pairs(displaced) do
            local ancestor=C.parent(rel)
            while ancestor~='' and displaced[ancestor] do ancestor=C.parent(ancestor) end
            if ancestor=='' then below[rel]=row else roots[rel]=row end
        end
        plan.returned={}
        -- A detached subtree below a retained parent has a nonempty relative prefix.
        for rel,row in pairs(roots) do
            if not roots[C.parent(rel)] then
                local _,desc=Assembly.split(roots,rel)
                local item=makeModule(row,desc)
                if not item then return nil,'missingLooseItem' end
                plan.returned[#plan.returned+1]=item
            end
        end
        local previous=makeModule(old.row,below)
        if not previous then return nil,'missingLooseItem' end
        plan.returned[#plan.returned+1]=previous
    else
        plan.returned={}
    end
    tree[path]=plan.row.tpl
    for relative,child in pairs(plan.kept) do
        local target=path..'/'..relative
        if tree[target] then return nil,'occupied' end
        tree[target]=child.tpl
    end
    local valid
    valid,reason=C.validate(key,tree)
    if not valid then return nil,reason end
    local inv=player:getInventory()
    for _,item in ipairs(plan.returned) do
        if inv.isItemAllowed and not inv:isItemAllowed(item) then return nil,'containerRejected' end
    end
    local remaining={}
    for _,entry in ipairs(old.entries) do if not freed[entry.path] then remaining[#remaining+1]=entry end end
    plan.available,plan.tree=remaining,tree
    return plan
end

function R.canPresetSource(player,weapon,base,path,sourcePath,id,expected,keep,target,retain,worldTarget)
    local plan,reason=transferPlan(player,weapon,base,path,sourcePath,id,expected,keep,target,retain,worldTarget)
    if not plan then return false,reason end
    return true,nil,plan.tree,plan.info
end

function R.canInstallFromSource(player,weapon,base,path,sourcePath,id,expected)
    return R.canPresetSource(player,weapon,base,path,sourcePath,id,expected,nil,'')
end

local function detachList(player,weapon,parts)
    for _,part in ipairs(parts) do
        weapon:detachWeaponPart(player,part,false)
        if weapon:getAllWeaponParts():contains(part) then error('detach rejected') end
    end
end

local function restoreList(player,weapon,parts)
    for i=#parts,1,-1 do
        local part=parts[i]
        if not weapon:getAllWeaponParts():contains(part) then weapon:attachWeaponPart(player,part,false) end
    end
end

local function restoreHeld(player,primary,secondary)
    if primary and not player:getPrimaryHandItem() then player:setPrimaryHandItem(primary) end
    if secondary and not player:getSecondaryHandItem() then player:setSecondaryHandItem(secondary) end
end

function R.presetSource(player,weapon,base,path,sourcePath,id,expected,keep,target,retain,worldTarget)
    local plan,reason=transferPlan(player,weapon,base,path,sourcePath,id,expected,keep,target,retain,worldTarget)
    if not plan then return false,reason end
    if worldTarget and not R.fitsInPlace(player,weapon,base,0) then return false,'containerRejected' end
    local part=makeModule(plan.row,plan.kept)
    local installed=part and installParts(part,path,plan.available)
    if not installed then return false,'missingNativeAlias' end
    local original=Assembly.children(base)
    local primary,secondary=player:getPrimaryHandItem(),player:getSecondaryHandItem()
    local held,donorHeld=inHands(player,weapon),plan.removed and inHands(player,base)
    local inv=player:getInventory()
    local added={}
    local function place(holder,item)
        added[#added+1]={holder=holder,item=item}
        holder:AddItem(item)
        if not holder:contains(item) then error('container rejected attachment') end
    end
    local ok,err=pcall(function()
        if plan.removed then detachList(player,base,plan.removed)
        elseif plan.rootLoose then
            plan.holder:Remove(base)
            if plan.holder:contains(base) then error('source removal rejected') end
        else Assembly.write(base,plan.remaining) end
        detachList(player,weapon,plan.detach)
        attachParts(player,weapon,installed)
        R.refresh(weapon,player)
        if plan.removed then R.refresh(base,player) end
        for _,item in ipairs(plan.extras) do
            if plan.holder.hasRoomFor and not plan.holder:hasRoomFor(player,item) then error('source container full') end
            place(plan.holder,item)
        end
        for _,item in ipairs(plan.returned) do place(inv,item) end
    end)
    if not ok then
        for i=#added,1,-1 do
            local entry=added[i]
            if entry.holder:contains(entry.item) then entry.holder:Remove(entry.item) end
        end
        detachParts(player,weapon,installed)
        restoreList(player,weapon,plan.detach)
        if plan.removed then
            restoreList(player,base,plan.removed)
            pcall(R.refresh,base,player)
        elseif plan.rootLoose then
            if not plan.holder:contains(base) then plan.holder:AddItem(base) end
        else Assembly.write(base,original) end
        pcall(R.refresh,weapon,player)
        restoreHeld(player,primary,secondary)
        print('[TW] Attachment transfer rolled back: '..tostring(err))
        return false,'nativeApplyFailed'
    end
    if plan.rootLoose then
        if sendRemoveItemFromContainer then sendRemoveItemFromContainer(plan.holder,base) end
    elseif plan.removed and R.inInventory(player,base) then sync(player,base,donorHeld)
    else R.syncSource(player,base) end
    for _,entry in ipairs(added) do
        if sendAddItemToContainer then sendAddItemToContainer(entry.holder,entry.item) end
    end
    if worldTarget and not R.inInventory(player,weapon) then R.syncSource(player,weapon) else sync(player,weapon,held) end
    return true
end

function R.installFromSource(player,weapon,base,path,sourcePath,id,expected)
    return R.presetSource(player,weapon,base,path,sourcePath,id,expected,nil,'')
end

function R.canRemove(player,weapon,path,branch,transfer)
    local key=R.key(weapon)
    if not key or not awaited(player,weapon,transfer) then return false,'notInInventory' end
    local tree=R.tree(weapon)
    if not tree[path] then return false,'empty' end
    if R.isMagazine(tree[path]) then return false,'useMagazineReload' end
    -- A built-in magazine (cylinder, tube cap, internal box) leaves only when empty.
    if path=='mod_magazine' and D.items[tree[path]].internalMagazine and (weapon:getCurrentAmmoCount()>0 or (weapon:haveChamber() and weapon:isRoundChambered())) then
        return false,'unloadFirst'
    end
    local nextTree,reason
    if branch then
        local order
        nextTree,order=C.removeBranch(key,tree,path)
        if not nextTree then return false,order end
        for _,p in ipairs(order) do if R.isMagazine(tree[p]) then return false,'useMagazineReload' end end
    else
        nextTree,reason=C.remove(key,tree,path)
        if not nextTree then return false,reason end
    end
    return true,nil,nextTree
end

local function looseCopy(part)
    local meta=R.meta(part)
    local result=instanceItem(D.items[meta.tpl].pz)
    if not result then return nil end
    R.copyItem(part,result)
    local md=result:getModData()
    md.TWPath=nil
    if type(md.TWDevice)=='table' then md.TWDevice.on=false end
    return result
end

function R.remove(player,weapon,path,branch,preserve,fromContainer)
    local valid,reason=R.canRemove(player,weapon,path,branch,fromContainer)
    if not valid then return false,reason end
    local held=inHands(player,weapon)
    local primary,secondary=player:getPrimaryHandItem(),player:getSecondaryHandItem()
    local tree,_,parts=R.read(weapon)
    local order={path}
    if branch then order=select(2,C.removeBranch(R.key(weapon),tree,path)) end
    local removed,returned,children={}, {}, {}
    for _,p in ipairs(order) do
        if preserve and p~=path then
            local row=Assembly.record(parts[p])
            if not row then return false,'unknownPart' end
            children[p:sub(#path+2)]=row
        else
            local copy=looseCopy(parts[p])
            if not copy then return false,'missingLooseItem' end
            returned[#returned+1]=copy
        end
        removed[#removed+1]=parts[p]
    end
    if preserve then Assembly.write(returned[1],children) end
    local inv=player:getInventory()
    for _,item in ipairs(returned) do
        if inv.isItemAllowed and not inv:isItemAllowed(item) then return false,'containerRejected' end
    end
    local applied,err=pcall(function()
        detachList(player,weapon,removed)
        R.refresh(weapon,player)
        for _,item in ipairs(returned) do
            inv:AddItem(item)
            if not inv:contains(item) then error('return rejected') end
        end
    end)
    if not applied then
        for _,item in ipairs(returned) do if inv:contains(item) then inv:Remove(item) end end
        restoreList(player,weapon,removed)
        pcall(R.refresh,weapon,player)
        restoreHeld(player,primary,secondary)
        print('[TW] Removal rolled back: '..tostring(err))
        return false,'nativeApplyFailed'
    end
    for _,item in ipairs(returned) do
        if sendAddItemToContainer then sendAddItemToContainer(inv,item) end
    end
    if fromContainer and not R.inInventory(player,weapon) then R.syncSource(player,weapon) else sync(player,weapon,held) end
    return true
end

-- A weapon used up as the spare of a repair (TW/Fixing): every installed part leaves it as the loose part R.remove
-- returns, whatever the assembly rules say, since the receiver itself is consumed. The inserted magazine has left it
-- through the eject before; what is still shown of it (Gunworks' visual Clip) is only detached. Returns the parts given.
function R.takeApart(player,weapon)
    local list=weapon:getAllWeaponParts()
    local removed,returned={},{}
    for i=0,list:size()-1 do
        local part=list:get(i)
        local meta=R.meta(part)
        if meta and R.isMagazine(meta.tpl) then
            removed[#removed+1]=part
        elseif meta then
            local copy=looseCopy(part)
            if copy then
                removed[#removed+1]=part
                returned[#returned+1]=copy
            end
        end
    end
    for _,part in ipairs(removed) do weapon:detachWeaponPart(player,part,false) end
    local inv=player:getInventory()
    for _,item in ipairs(returned) do
        inv:AddItem(item)
        if sendAddItemToContainer then sendAddItemToContainer(inv,item) end
    end
    if syncHandWeaponFields then syncHandWeaponFields(player,weapon) end
    R.forget(weapon)
    return #returned
end

function R.canReplace(player,weapon,part,path,transfer,partTransfer)
    local key=R.key(weapon)
    if not key or not part then return false,'invalidItem' end
    if not awaited(player,weapon,transfer) then return false,'notInInventory' end
    local ok,reason,meta=loose(player,weapon,part,partTransfer)
    if not ok then return false,reason end
    local tree,entries=R.read(weapon)
    local nextTree
    nextTree,reason=C.replace(key,tree,path,meta.tpl)
    if not nextTree then return false,reason end
    local remaining={}
    for _,e in ipairs(entries) do if e.path~=path then remaining[#remaining+1]=e end end
    if not R.freeCopy(nextTree,remaining,meta.tpl) then return false,'maxCopies' end
    return true,nil,nextTree
end

function R.replace(player,weapon,part,path)
    local valid,reason=R.canReplace(player,weapon,part,path)
    if not valid then return false,reason end
    local held=inHands(player,weapon)
    local _,entries,parts=R.read(weapon)
    local previous=parts[path]
    local remaining={}
    for _,e in ipairs(entries) do if e.path~=path then remaining[#remaining+1]=e end end
    local meta=R.meta(part)
    local returned=looseCopy(previous)
    local installed=instanceItem(R.typeFor(meta.tpl,R.freeCopy(nil,remaining,meta.tpl)))
    if not returned or not installed then return false,'missingNativeAlias' end
    R.copyItem(part,installed)
    local applied,err=pcall(function()
        weapon:detachWeaponPart(player,previous,false)
        attach(player,weapon,installed,path)
        R.refresh(weapon,player)
    end)
    if not applied then
        weapon:detachWeaponPart(player,installed,false)
        weapon:attachWeaponPart(player,previous,false)
        pcall(R.refresh,weapon,player)
        print('[TW] Replacement rolled back: '..tostring(err))
        return false,'nativeApplyFailed'
    end
    -- The replaced part leaves its own container (the main inventory or the bag it was carried in); the
    -- previous one goes to the main inventory, where the player looks for it.
    local holder=part:getContainer() or player:getInventory()
    holder:Remove(part)
    local inv=player:getInventory()
    inv:AddItem(returned)
    if sendRemoveItemFromContainer then sendRemoveItemFromContainer(holder,part) end
    if sendAddItemToContainer then sendAddItemToContainer(inv,returned) end
    sync(player,weapon,held)
    return true
end

function R.canReplaceAssembly(player,weapon,part,path,weaponTransfer,partTransfer,world)
    local valid,reason=R.canRemove(player,weapon,path,true,weaponTransfer)
    if not valid then return false,reason end
    local ok,meta
    ok,reason,meta=loose(player,weapon,part,partTransfer,world)
    if not ok then return false,reason end
    if not Assembly.template(part) then return false,'unknownPart' end
    local key=R.key(weapon)
    local tree=R.tree(weapon)
    local children=Assembly.children(part)
    local target
    if children then
        target=C.removeBranch(key,tree,path)
        target[path]=meta.tpl
        for relative,row in pairs(children) do target[path..'/'..relative]=row.tpl end
        ok,reason=C.validate(key,target)
        if not ok then return false,reason end
    elseif tree[path]==meta.tpl then
        target=tree
    else
        target,reason=C.swap(key,tree,path,meta.tpl)
        if not target then return false,reason end
    end
    return true,nil,target
end

-- Manual replacement uses the selected instance. An empty replacement inherits
-- compatible children, while a packed replacement keeps its own children.
function R.replaceAssembly(player,weapon,part,path,expectedID,world)
    local valid,reason,target=R.canReplaceAssembly(player,weapon,part,path,world,world,world)
    if not valid then return false,reason end
    local tree,entries,parts=R.read(weapon)
    if not (parts[path] and parts[path]:getID()==expectedID) then return false,'invalidItem' end
    local order=C.children(tree,path)
    order[#order+1]=path
    local packed=Assembly.children(part)
    local removed,removedAt,remaining,returned={},{},{},{}
    local previous=looseCopy(parts[path])
    if not previous then return false,'missingLooseItem' end
    local previousChildren={}
    for _,child in ipairs(order) do
        if child==path or packed or target[child]~=tree[child] then
            removed[#removed+1]=parts[child]
            removedAt[child]=true
            if child~=path then
                if packed then
                    local row=Assembly.record(parts[child])
                    if not row then return false,'unknownPart' end
                    previousChildren[child:sub(#path+2)]=row
                else
                    local looseChild=looseCopy(parts[child])
                    if not looseChild then return false,'missingLooseItem' end
                    returned[#returned+1]=looseChild
                end
            end
        end
    end
    Assembly.write(previous,previousChildren)
    returned[#returned+1]=previous
    for _,entry in ipairs(entries) do
        if not removedAt[entry.path] then remaining[#remaining+1]=entry end
    end
    local installed=installParts(part,path,remaining)
    if not installed then return false,'missingNativeAlias' end
    if world then
        local freed=0
        for _,old in ipairs(removed) do freed=freed+old:getActualWeight() end
        if not R.fitsInPlace(player,weapon,part,freed) then return false,'containerRejected' end
    end
    local holder=part:getContainer()
    local inv=player:getInventory()
    if not holder or not holder:contains(part) then return false,'notInInventory' end
    for _,item in ipairs(returned) do
        if inv.isItemAllowed and not inv:isItemAllowed(item) then return false,'notInInventory' end
    end
    local held=inHands(player,weapon)
    local primary,secondary=player:getPrimaryHandItem(),player:getSecondaryHandItem()
    local applied,err=pcall(function()
        detachList(player,weapon,removed)
        attachParts(player,weapon,installed)
        R.refresh(weapon,player)
        holder:Remove(part)
        if holder:contains(part) then error('source removal rejected') end
        for _,item in ipairs(returned) do
            inv:AddItem(item)
            if not inv:contains(item) then error('return rejected') end
        end
    end)
    if not applied then
        for _,item in ipairs(returned) do if inv:contains(item) then inv:Remove(item) end end
        if not holder:contains(part) then holder:AddItem(part) end
        detachParts(player,weapon,installed)
        for i=#removed,1,-1 do
            local item=removed[i]
            if not weapon:getAllWeaponParts():contains(item) then weapon:attachWeaponPart(player,item,false) end
        end
        pcall(R.refresh,weapon,player)
        restoreHeld(player,primary,secondary)
        print('[TW] Assembly replacement rolled back: '..tostring(err))
        return false,'nativeApplyFailed'
    end
    if sendRemoveItemFromContainer then sendRemoveItemFromContainer(holder,part) end
    if sendAddItemToContainer then
        for _,item in ipairs(returned) do sendAddItemToContainer(inv,item) end
    end
    if world and not R.inInventory(player,weapon) then R.syncSource(player,weapon) else sync(player,weapon,held) end
    return true
end

-- Debug/QA only: change the inserted magazine type the way a reload would.
-- Gunworks keeps an inserted magazine as type + rounds; rounds above the new
-- capacity are dropped.
function R.debugSetMagazine(weapon,tpl)
    local item=D.items[tpl]
    if not item or not item.clip then return false,'invalidItem' end
    local full=C.clipType(R.key(weapon),tpl)
    weapon:setMagazineType(full)
    Magazine.SaveMagazineType(weapon,full)
    weapon:setMaxAmmo(item.capacity)
    weapon:setCurrentAmmoCount(math.min(weapon:getCurrentAmmoCount(),item.capacity))
    weapon:setContainsClip(true)
    Magazine.manageMagazineAttachment(weapon,full)
    return true
end

-- Debug/QA only: replace the whole assembly by a vanilla preset with new parts.
-- Removed parts return to the inventory; the preset magazine type is inserted
-- (vanilla M700 chassis conflict with some magazines).
function R.debugApplyPreset(player,weapon,name)
    local key=R.key(weapon)
    if not key or not D.weapons[key].presets[name] then return false,'unknownPreset' end
    local tree=R.tree(weapon)
    local roots={}
    for path in pairs(tree) do
        local root=path:match('^[^/]+')
        if not (root=='mod_magazine' and C.isClip(tree[root])) then roots[root]=true end
    end
    for root in pairs(roots) do
        if tree[root] then
            local ok,reason=R.remove(player,weapon,root,true)
            if not ok then return false,reason end
        end
    end
    local preset=C.presetTree(key,name)
    local current=R.tree(weapon).mod_magazine
    if C.isClip(preset.mod_magazine) and preset.mod_magazine~=current then R.debugSetMagazine(weapon,preset.mod_magazine)
    elseif not C.isClip(preset.mod_magazine) and C.isClip(current) then
        -- A built-in magazine (SKS/Mosin box) replaces the inserted one: unload it first.
        clearSavedMagazine(weapon)
        weapon:setContainsClip(false)
        weapon:setCurrentAmmoCount(0)
        Magazine.manageMagazineAttachment(weapon)
    end
    local paths={}
    for path,tpl in pairs(preset) do if not C.isClip(tpl) then paths[#paths+1]=path end end
    table.sort(paths,function(a,b) if C.depth(a)==C.depth(b) then return a<b end return C.depth(a)<C.depth(b) end)
    local inv=player:getInventory()
    for _,path in ipairs(paths) do
        local part=inv:AddItem(instanceItem(D.items[preset[path]].pz))
        local ok,reason=R.install(player,weapon,part,path)
        if not ok then return false,reason end
    end
    return true
end

-- Server side, no player (plan 0.9.x: loot, zombie drops, world replacer): the weapon's
-- assembly becomes `tree` with new parts. Removed parts are destroyed (a found weapon never
-- had them in anyone's hands); a detachable magazine of the tree is inserted empty.
function R.applyTree(weapon,tree)
    local key=R.key(weapon)
    if not key then return false,'invalidItem' end
    local valid,reason=C.validate(key,tree)
    if not valid then return false,reason end
    local list=weapon:getAllWeaponParts()
    local installed={}
    for i=0,list:size()-1 do installed[#installed+1]=list:get(i) end
    for _,part in ipairs(installed) do
        local meta=R.meta(part)
        if meta then weapon:detachWeaponPart(part) end
    end
    local paths={}
    for path,tpl in pairs(tree) do if not R.isMagazine(tpl) then paths[#paths+1]=path end end
    Sort.by(paths,compareDepthPath)
    local used={}
    for _,path in ipairs(paths) do
        local tpl=tree[path]
        local copy=used[tpl] or 0
        used[tpl]=copy+1
        local part=instanceItem(R.typeFor(tpl,copy))
        if not part then return false,'missingNativeAlias' end
        part:getModData().TWPath=path
        weapon:attachWeaponPart(part,false)
    end
    weapon:setCurrentAmmoCount(0)
    weapon:setRoundChambered(false)
    weapon:getModData().AmmoList=nil
    if C.isClip(tree.mod_magazine) then
        local full=C.clipType(key,tree.mod_magazine)
        weapon:setMagazineType(full)
        Magazine.SaveMagazineType(weapon,full)
        weapon:setMaxAmmo(D.items[tree.mod_magazine].capacity)
        weapon:setContainsClip(true)
        Magazine.manageMagazineAttachment(weapon,full)
    else
        clearSavedMagazine(weapon)
        weapon:setContainsClip(false)
        Magazine.manageMagazineAttachment(weapon)
    end
    R.refresh(weapon,nil)
    return true
end

function R.fingerprint(weapon,withoutModes)
    -- From the snapshot: the same string as below, rebuilt only when the parts or a sight's state signature change.
    local s=snapshot(weapon)
    if s then
        local signature
        for i,part in ipairs(s.states) do
            if part then signature=(signature or '')..i..'='..GeometryState.partSignature(part,withoutModes)..';' end
        end
        local slot=withoutModes and 2 or 1
        local cached=s.fingerprints[slot]
        if cached and cached.signature==signature then return cached.value end
        local keys={}
        for i,key in ipairs(s.base) do
            local part=s.states[i]
            keys[i]=key..(part and GeometryState.partSignature(part,withoutModes) or '')
        end
        table.sort(keys)
        local value=table.concat(keys,'|')
        s.fingerprints[slot]={signature=signature,value=value}
        return value
    end
    local list=weapon:getAllWeaponParts()
    local keys={}
    for i=0,list:size()-1 do
        local part=list:get(i)
        keys[#keys+1]=tostring(part:getID())..':'..part:getFullType()..':'..tostring(part:getModData().TWPath)
            ..GeometryState.partSignature(part,withoutModes)
    end
    table.sort(keys)
    return table.concat(keys,'|')
end

-- Render-only path for weapons the local client just sees (other players,
-- slung or world items). Stats and hands are left to the owner.
-- Ground is set for a weapon on the ground (TW_RenderWatch); true is returned when
-- the drawn assembly was rebuilt (the caller drops the engine's cached ground render of the earlier look). A ground
-- weapon without a free copy stays uncached and is asked again by the next ground pass.
function R.ensureVisible(weapon,ground)
    if TWLaunchers and TWLaunchers.hostKey(weapon) then
        local stale=not Render.current(weapon)
        TWLaunchers.refreshAppearance(weapon,nil,false)
        return stale
    end
    if isServer() or not R.isWeapon(weapon) then return false end
    reconcileMagazineAttachment(weapon,false)
    local fingerprint=R.fingerprint(weapon)
    if R.cache[weapon]~=fingerprint or not Render.current(weapon) then
        if not R.applyRender(weapon,ground) then return false end
        R.cache[weapon]=R.fingerprint(weapon)
        return true
    end
    Render.touch(weapon)
    return false
end

-- A sight mode with its own mesh state (FLIR RS-32, REAP-IR...) changed the
-- fingerprint, and the full refresh re-created the hand models (resetEquippedHandsModels): the hands' pose restarted,
-- for a frame the sight's housing was gone and the scope picture lost its pairing. A change of mode states only
-- (parts, routes and range states unchanged) of the weapon in the hands replaces just the changed part models in the
-- drawn weapon (TW/Render.swapStates, TWZB.swapPartModel); the rest of the refresh that depends on the mode is the
-- sight's range band. A mesh still loading is waited for (a few frames; the rows are preloaded on refresh).
R.stateless=setmetatable({},{__mode='k'})
R.swapWaits=setmetatable({},{__mode='k'})
function R.swapStates(player,weapon)
    if not player or isServer() or player:getPrimaryHandItem()~=weapon or not R.stateless[weapon]
        or not (rawget(_G,'TWZB') and TWZB.swapPartModel) or R.stateless[weapon]~=R.fingerprint(weapon,true) then return nil end
    local key=R.key(weapon)
    local tree,entries,parts,problem=R.read(weapon)
    if problem then return nil end
    local root=weapon:getWeaponSprite()
    local result=Render.swapStates(weapon,key,tree,entries,function(from,to) return TWZB.swapPartModel(player,root,from,to) end)
    if result=='wait' then
        local waits=(R.swapWaits[weapon] or 0)+1
        R.swapWaits[weapon]=waits<=120 and waits or nil
        return waits<=120 and 'wait' or nil
    end
    R.swapWaits[weapon]=nil
    if result=='done' then R.updateSight(weapon,tree,parts) end
    return result
end

function R.preloadStates(weapon)
    if isServer() or not (rawget(_G,'TWZB') and TWZB.preloadPartModel) then return end
    local _,entries=R.read(weapon)
    Render.preloadStates(entries,TWZB.preloadPartModel)
end

-- Cheap hand-model anchor / stale-copy check for the weapon held in hands.
-- Runs TWZB.handModelState only when the held item, sprite, fingerprint or pool slot changed,
-- or once per HAND_CHECK_TICKS (~1 s at 60 FPS); never rebuilds hands on a timer or on 'foreign'.
local HAND_CHECK_TICKS=60
local HAND_RESET_COOLDOWN_MS=3000
R.handResetAt=setmetatable({},{__mode='k'})
R.handRepaired=setmetatable({},{__mode='k'})
R.handWatch=setmetatable({},{__mode='k'})
R.handSettling=setmetatable({},{__mode='k'})

-- IsoGameCharacter.setPrimaryHandItem fires OnEquipPrimary before resetEquippedHandsModels,
-- and resetEquippedHandsModels() defers rebuilding primaryHandModel via ModelManager.ResetEquippedNextFrame
-- until ModelManager.update() after OnPlayerUpdate. Skip checkHandModel on the equip event and while settling.
local function canCheckHandModel(player,equipEvent)
    if equipEvent then return false end
    local s=R.handSettling[player]
    if s and s>0 then
        R.handSettling[player]=s>1 and (s-1) or nil
        return false
    end
    return true
end

local function logHandRepair(weapon,reason,sprite,detail)
    local seen=R.handRepaired[weapon]
    if seen and seen[reason] then return end
    if not seen then seen={};R.handRepaired[weapon]=seen end
    seen[reason]=true
    local wname=tostring(weapon:getFullType() or weapon)
    local text=detail~=nil and tostring(detail) or ''
    if text:find('root=',1,true) and text:find('sprite=',1,true) and text:find('missing=',1,true) then
        if not text:find('weapon=',1,true) then text=text..' weapon='..wname end
        print('[TW] hand model repaired: reason='..reason..' '..text)
    else
        print('[TW] hand model repaired: reason='..reason..' root='..(text~='' and text or '?')
            ..' sprite='..tostring(sprite)..' missing=? weapon='..wname)
    end
end

local function checkHandModel(player,weapon,fingerprint)
    local zb=rawget(_G,'TWZB')
    if not (zb and zb.handModelState) then return end
    local owner=Render.owner[weapon]
    if not owner or not Render.current(weapon) then return end
    local sprite=weapon:getWeaponSprite()
    local index=owner.index
    local watch=R.handWatch[player]
    if not watch then watch={ticks=0};R.handWatch[player]=watch end
    watch.ticks=watch.ticks+1
    if not R.tickMemoOff and not watch.staleWeapon and watch.weapon==weapon and watch.sprite==sprite
        and watch.fp==fingerprint and watch.index==index and watch.ticks<HAND_CHECK_TICKS then
        return
    end
    local elapsed=watch.ticks
    watch.weapon,watch.sprite,watch.fp,watch.index,watch.ticks=weapon,sprite,fingerprint,index,0
    local state=zb.handModelState(player)
    if state=='own-missing' then
        watch.staleWeapon,watch.staleRoot=nil,nil
        local detail=zb.handModelDetail and zb.handModelDetail(player) or nil
        if Render.reconfigure(weapon) then
            watch.sprite=weapon:getWeaponSprite()
            logHandRepair(weapon,'own-missing',sprite,detail)
        end
    elseif state=='stale' then
        -- Confirm 'stale' for the same weapon and root on two checks >= 1 tick apart;
        -- watch.staleWeapon schedules the confirmation check on the next tick instead of waiting 60 ticks.
        local detail=zb.handModelDetail and zb.handModelDetail(player) or nil
        local text=detail~=nil and tostring(detail) or ''
        local root=text:match('root=([^%s]+)') or (text~='' and text or '?')
        if watch.staleWeapon~=weapon or watch.staleRoot~=root or elapsed<1 then
            watch.staleWeapon,watch.staleRoot=weapon,root
            return
        end
        watch.staleWeapon,watch.staleRoot=nil,nil
        local now=getTimestampMs and getTimestampMs() or 0
        local last=R.handResetAt[weapon]
        if not last or now<last or now-last>=HAND_RESET_COOLDOWN_MS then
            local expected=Render.modelName(owner.key,owner.index)
            if sprite~=expected then
                if Render.snowPrepare then Render.snowPrepare(weapon,owner.key,owner.index) end
                weapon:setWeaponSprite(expected)
                if TWLaunchers and TWLaunchers.hostKey(weapon) then
                    weapon:getModData().GW_UBHostSprite=expected
                end
            end
            R.handResetAt[weapon]=now
            R.handSettling[player]=math.max(R.handSettling[player] or 0,1)
            player:resetEquippedHandsModels()
            watch.sprite=weapon:getWeaponSprite()
            logHandRepair(weapon,'stale',sprite,detail)
        end
    else
        watch.staleWeapon,watch.staleRoot=nil,nil
    end
end

function R.update(player,weapon,equipEvent)
    local primary=player and player:getPrimaryHandItem()
    local primaryOurs=R.isWeapon(primary) or (primary~=nil and TWLaunchers~=nil and TWLaunchers.hostKey(primary)~=nil)
    if not weapon and player then
        if primaryOurs then weapon=primary
        else weapon=player:getSecondaryHandItem() end
    end
    if not R.isWeapon(weapon) then
        if weapon and TWLaunchers and TWLaunchers.hostKey(weapon) then
            if player and not isServer() then
                -- The host's appearance is kept by TW/Launchers (OnPlayerUpdate); only the anchor check runs here.
                local held=(weapon==primary) or (not primaryOurs and player:getSecondaryHandItem()==weapon)
                if held and canCheckHandModel(player,equipEvent) then checkHandModel(player,weapon,R.fingerprint(weapon)) end
            end
            return
        end
        if player and (R.handWatch[player] or R.handSettling[player]) and not primaryOurs then
            local sec=player:getSecondaryHandItem()
            if not (R.isWeapon(sec) or (sec~=nil and TWLaunchers~=nil and TWLaunchers.hostKey(sec)~=nil)) then
                R.handWatch[player]=nil
                R.handSettling[player]=nil
            end
        end
        return
    end
    local reloading=player and player.getVariableString
        and (player:getVariableString('isLoading')=='true' or player:getVariableString('isUnloading')=='true')
    if not reloading or equipEvent then
        reconcileMagazineAttachment(weapon,equipEvent or not R.stateless[weapon] or not weapon:getModData().TW)
    end
    local fingerprint=R.fingerprint(weapon)
    if R.cache[weapon]~=fingerprint or not Render.current(weapon) or not R.stateless[weapon] or not weapon:getModData().TW then
        local swapped=Render.current(weapon) and R.swapStates(player,weapon)
        if swapped=='wait' then Render.touch(weapon);return end
        if swapped~='done' then
            R.refresh(weapon,player)
            fingerprint=R.fingerprint(weapon)
            R.stateless[weapon]=R.fingerprint(weapon,true)
            R.preloadStates(weapon)
        end
        R.cache[weapon]=fingerprint
    else
        Render.touch(weapon)
    end
    if weapon:getModData().TW and not weapon:getModData().TW.ready then
        if player and player:getPrimaryHandItem()==weapon then player:setPrimaryHandItem(nil);primary=nil;primaryOurs=false end
        if player and player:getSecondaryHandItem()==weapon then player:setSecondaryHandItem(nil) end
    end
    if player and not isServer() then
        local held=(weapon==primary) or (not primaryOurs and player:getSecondaryHandItem()==weapon)
        if held and canCheckHandModel(player,equipEvent) then checkHandModel(player,weapon,fingerprint) end
    end
end

Stats.RegisterModifierLayer('TarkovVanillaAssembly',R.modifiers,{AimingTime=true,RecoilDelay=true,SoundRadius=true,SoundVolume=true,SwingSound=true,
    MaxRange=true,MaxAmmo=true,HitChance=true},R.isWeapon)
if Stats.RegisterRestoreHandler then
    Stats.RegisterRestoreHandler('TarkovVanillaMagazine',function(weapon)
        if weapon and R.key(weapon) then R.syncMagazine(weapon) end
    end)
end
-- Arm equip settling on OnEquipPrimary/Secondary and skip synchronous checkHandModel.
-- (MP: frame drops while someone shoots): on a client another player's equip (EquipPacket:
-- a new copy of the weapon with all its parts) ran the owner's full refresh - stats, validation, the hands rebuilt once
-- more. It gets the render-only path its other appearances get (TW_RenderWatch): stats and hands are the owner's.
local function onEquip(player,weapon)
    if isClient() and instanceof(player,'IsoPlayer') and not player:isLocalPlayer() then
        if weapon and R.visualKey(weapon) then R.ensureVisible(weapon) end
        return
    end
    if player then R.handSettling[player]=2 end
    R.update(player,weapon,true)
end
Events.OnEquipPrimary.Add(onEquip)
Events.OnEquipSecondary.Add(onEquip)
Events.OnPlayerUpdate.Add(R.update)
return R
