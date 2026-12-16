-- Warm private meshes at hip; open only the selected part's completed ADS window.
local V=require('TW_ViewpointCompat')
local C=require('TW/Core')
local R=require('TW/Runtime')
local Sight=require('TW/SightState')
local Render=require('TW/Render')
local L={}
TWLensGlass=L
local previous,previousKey,previousWeapon
-- C.entries of the last shared snapshot tree (a fresh read and a sorted entry list every
-- aiming tick). Nobody changes the snapshot's tree: the same table, the same entries.
local entriesTree,entriesKey,entriesList

-- entries: C.entries(tree,key) when the caller already has them.
function L.selection(view,key,tree,entries)
    if not view or not view.modeProfile or (view.kind~='optic' and view.kind~='collimator'
        and view.kind~='thermal' and view.kind~='nv') then return end
    for _,entry in ipairs(entries or C.entries(tree,key)) do
        if entry.path==view.path and entry.tpl==view.tpl then
            return {key=view.weapon:getID()..':'..view.path..':'..view.tpl..':'..view.channel..':'..view.mode,
                tpl=view.tpl,profile=view.modeProfile.id,anchor=Render.anchorName(entry.tpl,entry.copy)}
        end
    end
end

local lastViewWeapon,lastViewTree,lastViewPath,lastViewTpl,lastViewChannel,lastViewMode,lastViewKind,lastViewProfile
function L.update()
    if not TWZB or not TWZB.lensGlassEnable then return end
    local enabled=V.enabled()==true
    if enabled~=previous then
        TWZB.lensGlassEnable(enabled)
        previous=enabled
    end
    if not TWZB.lensGlassSet then return end
    local player=getSpecificPlayer(0)
    local aimFn=(TWZB and (TWZB.pipAimOrExiting or TWZB.aimIntent)) or (player and player.isAiming)
    local view=enabled and player and not player:isDead() and aimFn(player) and Sight.current(player)
    local key=view and R.key(view.weapon)
    if not key then
        if previousKey~='' or previousWeapon~=nil then
            TWZB.lensGlassSet(player,nil,nil)
            previousKey,previousWeapon='',nil
            lastViewWeapon=nil
        end
        return
    end
    local tree,_,_,_,shared
    if R.tickMemoOff then tree=R.tree(view.weapon) else tree,_,_,_,shared=(R.view or R.read)(view.weapon) end -- QA A/B: as before
    if shared and not R.tickMemoOff and lastViewWeapon==view.weapon and lastViewTree==tree
        and lastViewPath==view.path and lastViewTpl==view.tpl and lastViewChannel==view.channel
        and lastViewMode==view.mode and lastViewKind==view.kind and lastViewProfile==view.modeProfile then
        return
    end
    local entries
    if shared then
        if tree~=entriesTree or key~=entriesKey then entriesTree,entriesKey,entriesList=tree,key,C.entries(tree,key) end
        entries=entriesList
    end
    local selection=L.selection(view,key,tree,entries)
    local weapon=selection and view.weapon or nil
    local signature=selection and (selection.key..':'..selection.anchor..':'..selection.profile) or ''
    if signature~=previousKey or weapon~=previousWeapon then
        TWZB.lensGlassSet(player,weapon,selection)
        previousKey,previousWeapon=signature,weapon
    end
    if shared and not R.tickMemoOff then
        lastViewWeapon,lastViewTree=view.weapon,tree
        lastViewPath,lastViewTpl,lastViewChannel,lastViewMode,lastViewKind,lastViewProfile=view.path,view.tpl,view.channel,view.mode,view.kind,view.modeProfile
    else
        lastViewWeapon=nil
    end
end
local function resetCache()
    previous,previousKey,previousWeapon=nil,nil,nil
    entriesTree,entriesKey,entriesList=nil,nil,nil
    lastViewWeapon=nil
end
Events.OnTickEvenPaused.Add(L.update)
Events.OnGameStart.Add(function() resetCache(); L.update() end)
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(resetCache) end
return L
