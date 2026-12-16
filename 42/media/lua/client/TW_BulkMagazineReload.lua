-- Common Sense and ReloadAllMagazines inspect only a magazine's current AmmoType.
-- A new magazine still names the calibre's default round, even when Gunworks has
-- registered other compatible rounds. Choose from that family without changing
-- the magazine's enum or its existing round list just to make a menu appear.
require('ISUI/ISInventoryPaneContextMenu')
require('TimedActions/ISLoadBulletsInMagazine')
local Ammo=require('WeaponSystems/Utils/Ammo')
local Kind=require('TW/AmmoKind')
local D=require('TW/Data')
local B=rawget(_G,'TWBulkMagazineReload')
if B then return B end
B={}
TWBulkMagazineReload=B

function B.ours(item)
    local meta=item and D.types[item:getFullType()]
    return meta and D.items[meta.tpl] and D.items[meta.tpl].clip and Kind.ours(item) or false
end

local function kinds(player,magazine)
    local family=Ammo.GetFamilyForItem(magazine)
    return family and Ammo.GetOrderedBulletTypesForFamily(player,family) or {}
end

local function accepts(magazine,kind)
    return Ammo.FindBulletIndexInFamily(Ammo.GetFamilyForItem(magazine),kind)~=nil
end

-- Reserve actual item instances once for the entire batch, including nested bags.
-- Each action gets its own limit: Gunworks otherwise keeps loading the first kind
-- until the magazine is full, consuming rounds reserved for the next magazine.
function B.plan(player,magazines,chosenKind)
    local plan,pools,seen={},{},{}
    local inventory=player:getInventory()
    for _,magazine in ipairs(magazines) do
        if B.ours(magazine) and not seen[magazine] and (not chosenKind or accepts(magazine,chosenKind)) then
            seen[magazine]=true
            local space=magazine:getMaxAmmo()-magazine:getCurrentAmmoCount()
            for _,kind in ipairs(chosenKind and {chosenKind} or kinds(player,magazine)) do
                if space<=0 then break end
                local pool=pools[kind]
                if not pool then
                    pool={items=inventory:getAllTypeRecurse(kind),next=0}
                    pools[kind]=pool
                end
                local count=math.min(space,pool.items:size()-pool.next)
                if count>0 then
                    local bullets=ArrayList.new()
                    for i=pool.next,pool.next+count-1 do bullets:add(pool.items:get(i)) end
                    plan[#plan+1]={magazine=magazine,kind=kind,count=count,bullets=bullets}
                    pool.next=pool.next+count
                    space=space-count
                end
            end
        end
    end
    return plan
end

function B.queue(player,magazines,returnToContainer,chosenKind)
    local plan=B.plan(player,magazines,chosenKind)
    for i,step in ipairs(plan) do
        local magazine=step.magazine
        local original=magazine:getContainer()
        if not plan[i-1] or plan[i-1].magazine~=magazine then
            ISInventoryPaneContextMenu.transferIfNeeded(player,magazine)
        end
        ISInventoryPaneContextMenu.transferIfNeeded(player,step.bullets)
        ISTimedActionQueue.add(ISLoadBulletsInMagazine:new(player,magazine,step.count,step.count,step.kind))
        if returnToContainer and original and original~=player:getInventory()
            and (not plan[i+1] or plan[i+1].magazine~=magazine) then
            ISTimedActionQueue.add(ISInventoryTransferUtil.newInventoryTransferAction(
                player,magazine,player:getInventory(),original))
        end
    end
    return #plan
end

local function loadSelected(player,magazine,kind,blind)
    if blind and magazine:getCurrentAmmoCount()>=magazine:getMaxAmmo() then
        local menu=ISInventoryPaneContextMenu
        if player:getInventory():getItemCountRecurse(kind)<=0 then return end
        menu.transferIfNeeded(player,magazine)
        menu.transferBullets(player,kind,0,1)
        ISTimedActionQueue.add(ISLoadBulletsInMagazine:new(player,magazine,1,1,kind))
    else
        B.queue(player,{magazine},false,kind)
    end
end

local function loadSelectedGroup(player,magType,kind)
    B.queue(player,ReloadAllAmmo.findMagazines(player,magType),false,kind)
end

-- ReloadAllAmmo finds compatible groups from the clicked round but its callback
-- chooses ammo again, usually the magazine's default. Keep its grouping and
-- unload entries while binding EFZ load groups to the selected round.
local function pinGroups(player,context,first,kind)
    local ram=ReloadAllAmmo
    local covered={}
    if not (ram and ram.onLoadAll and ram.findMagazines) then return covered end
    for i=first,#context.options do
        local option=context.options[i]
        if option.onSelect==ram.onLoadAll and D.types[option.param1] then
            local magazines=ram.findMagazines(player,option.param1)
            local plan=B.plan(player,magazines,kind)
            local allOurs=#plan>0
            for _,magazine in ipairs(magazines) do
                if not B.ours(magazine) then allOurs=false;break end
            end
            if allOurs then
                local count=0
                for _,step in ipairs(plan) do count=count+step.count end
                local name=getText(plan[1].magazine:getDisplayName())
                local key=#plan==1 and 'ContextMenu_ReloadAll_LoadOneOfType'
                    or 'ContextMenu_ReloadAll_LoadAllOfType'
                option.name=#plan==1 and getText(key,count,name) or getText(key,count,#plan,name)
                option.onSelect,option.param2=loadSelectedGroup,kind
                if option.toolTip then option.toolTip.description=name end
                for _,magazine in ipairs(magazines) do covered[magazine]=true end
            end
        end
    end
    return covered
end

local roundsMenuInstalled
local function installRoundsMenu()
    if roundsMenuInstalled then return end
    local menu=ISInventoryPaneContextMenu
    local previous=menu.doReloadMenuForBullets
    if not previous then return end
    roundsMenuInstalled=true
    function menu.doReloadMenuForBullets(player,bullet,context)
        local first=#context.options+1
        previous(player,bullet,context)
        local kind=bullet:getFullType()
        local inventory=player:getInventory()
        local have=inventory:getItemCountRecurse(kind)
        if have<=0 then return end
        local covered=pinGroups(player,context,first,kind)
        local known=KnoxMagKnown
        local hidden=known and known.hide
        local items=inventory:getItems()
        for i=0,items:size()-1 do
            local magazine=items:get(i)
            if not covered[magazine] and B.ours(magazine) and accepts(magazine,kind) then
                local enum=magazine:getAmmoType()
                local room=magazine:getMaxAmmo()-magazine:getCurrentAmmoCount()
                local blind=hidden and not known.is(magazine)
                -- Both stock menus already offer the magazine's current round.
                if (not enum or enum:getItemKey()~=kind) and (room>0 or blind) then
                    local key=hidden and 'IGUI_Knox_RMenu_LoadMagazine' or 'ContextMenu_InsertBulletsInMagazine'
                    local title=getText(key,math.min(have,room))
                    local option=context:addOption(title,player,loadSelected,magazine,kind,blind)
                    local tip=menu.addToolTip()
                    tip.description=getText(magazine:getDisplayName())
                    option.toolTip=tip
                end
            end
        end
    end
end

local function active(id) return getActivatedMods():contains(id) end
local ramWrapper
function B.install()
    local menu=ISInventoryPaneContextMenu
    local previous=menu.onLoadBulletsInAllMagazines
    if type(previous)=='function' and previous~=ramWrapper then
        ramWrapper=function(player,magazine,...)
            if not B.ours(magazine) then return previous(player,magazine,...) end
            local items=player:getInventory():getAllTypeRecurse(magazine:getFullType())
            local magazines={}
            for i=0,items:size()-1 do magazines[#magazines+1]=items:get(i) end
            return B.queue(player,magazines,false)
        end
        menu.onLoadBulletsInAllMagazines=ramWrapper
    end
    -- Common Sense owns a private callback. Run after its menu handler, preserving
    -- the callback for any selected magazines belonging to another mod.
    Events.OnFillInventoryObjectContextMenu.Remove(B.commonSenseMenu)
    Events.OnFillInventoryObjectContextMenu.Add(B.commonSenseMenu)
end

local function selectedMagazines(objects)
    local magazines,seen,selected={},{},0
    local function add(item)
        if item and not seen[item] then
            seen[item]=true
            selected=selected+1
            if not item:IsWeapon() and item.getMaxAmmo and item:getAmmoType()
                and item:getCurrentAmmoCount()<item:getMaxAmmo() then
                magazines[#magazines+1]=item
            end
        end
    end
    for _,object in ipairs(objects) do
        if instanceof(object,'InventoryItem') then
            add(object)
        else
            -- Context stacks repeat their first actual item at index 1.
            for i=2,#(object.items or {}) do add(object.items[i]) end
        end
    end
    return magazines,selected
end

function B.commonSenseMenu(playerNum,context,objects,test)
    if test or not active('VB_CommonSense') or active('ReloadAllMagazines')
        or not (SandboxVars.CommonSense and SandboxVars.CommonSense.ReloadAllMags) then return end
    local player=getSpecificPlayer(playerNum)
    if not player then return end
    local magazines,selected=selectedMagazines(objects)
    if selected<2 or #magazines==0 then return end
    local ours,others={},{}
    for _,magazine in ipairs(magazines) do
        local list=B.ours(magazine) and ours or others
        list[#list+1]=magazine
    end
    if #ours==0 or #B.plan(player,ours)==0 then return end
    local name=getText('ContextMenu_CS_ReloadAllMags')
    local option=context:getOptionFromName(name)
    local previous=option and option.onSelect
    local counts=option and option.param2
    local function loadAll(p)
        B.queue(p,ours,true)
        if previous and #others>0 then previous(p,others,counts) end
    end
    if option then
        option.target=player
        option.onSelect=loadAll
    else
        context:insertOptionAfter(getText('ContextMenu_Drop'),name,player,loadAll)
    end
end

Events.OnGameBoot.Add(B.install)
Events.OnInitGlobalModData.Add(B.install)
Events.OnGameStart.Add(B.install)
Events.OnGameStart.Add(installRoundsMenu)
return B
