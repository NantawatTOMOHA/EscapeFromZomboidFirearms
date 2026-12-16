-- Visual-only launcher routing. Ammo, queues, speed and event handling stay
-- with the ordinary PZ/Gunworks timed actions. No state is stored on items.
local L=require('TW/Launchers')
local Anim=require('TW/AnimOptOut') -- The two "vanilla animations" options
local M={}
local TYPES={
 ['EscapeFromZomboidFirearms.FN40GL']='fn40gl',
 ['EscapeFromZomboidFirearms.MSGL']='m32a1',
 ['EscapeFromZomboidFirearms.GL_62e7e7bbe6da9612f743f1e0']='gp25',
 ['EscapeFromZomboidFirearms.GL_5648b62b4bdc2d9d488b4585']='gp34',
 ['EscapeFromZomboidFirearms.GL_6357c98711fb55120211f7e1']='m203',
}
M.states=setmetatable({},{__mode='k'})
M.transient=setmetatable({},{__mode='k'})

local function isFemale(player)
 return player and player.isFemale and player:isFemale()==true or false
end

function M.triggerDiscard(player)
 if not player or not player.setVariable or not Anim.poses(player) then return end
 local now=getTimestampMs and getTimestampMs() or 0
 M.transient[player]={mode='discard',untilMs=now+1330}
 player:setVariable('TWLauncherKind','rshg2_discard')
 player:setVariable('TWManualFemale',isFemale(player))
 local api=rawget(_G,'TWRoundHandPropFixNative')
 if api and api.syncSpentTube then pcall(api.syncSpentTube,player) end
end

function M.triggerSwitch(player,kind,entering)
 if not player or not player.setVariable or not kind or not Anim.poses(player) then return end
 local now=getTimestampMs and getTimestampMs() or 0
 local tag=kind..'_'..(entering and 'in' or 'out')
 M.transient[player]={mode='switch',tag=tag,untilMs=now+480}
 player:setVariable('TWLauncherSwitch',tag)
 player:setVariable('TWManualFemale',isFemale(player))
end

function M.kind(gun)
 if not L.config.enabled or not gun then return nil end
 local kind=TYPES[gun:getFullType()]
 if kind=='gp25' or kind=='gp34' or kind=='m203' then
  return L.hostKey(gun) and kind or nil
 end
 return kind
end

function M.round(gun)
 return tostring(math.max(0,math.min(5,math.floor(gun:getCurrentAmmoCount()))))
end

local function set(player,state,key,value)
 if state[key]~=value then player:setVariable(key,value);state[key]=value end
end

local function clearState(player)
 if not player or not M.states[player] then return end
 local tr=M.transient[player]
 local keepDiscard=tr and tr.mode=='discard'
 if not keepDiscard then player:clearVariable('TWLauncherKind') end
 player:clearVariable('TWLauncherRound')
 player:clearVariable('TWLauncherFirst')
 M.states[player]=nil
end

local function syncNativeMainThread(player)
 local api=rawget(_G,'TWRoundHandPropFixNative')
 if not (api and player) then return end
 if api.syncM203Split then pcall(api.syncM203Split,player) end
 if api.syncManualBindings then
  local gun=player.getPrimaryHandItem and player:getPrimaryHandItem() or nil
  local hw=gun and instanceof and instanceof(gun,'HandWeapon') and gun or nil
  local mp=rawget(_G,'TWMovingWeaponParts')
  local cached=hw and mp and mp.cache and mp.cache[hw] or nil
  pcall(api.syncManualBindings,player,hw,cached and cached.rows or nil)
 end
end

function M.clear(player,keepTransient)
 if not player then return end
 syncNativeMainThread(player)
 if keepTransient then
  clearState(player)
  return
 end
 if M.states[player] then
  for _,name in ipairs({'TWLauncherKind','TWLauncherRound','TWLauncherFirst'}) do player:clearVariable(name) end
  M.states[player]=nil
 end
 if M.transient[player] then
  M.transient[player]=nil
  player:clearVariable('TWLauncherSwitch')
  if player:getVariableString('TWLauncherKind')=='rshg2_discard' then player:clearVariable('TWLauncherKind') end
 end
end

-- Called for local and remote characters. An observer derives the round from
-- authoritative gun ammo and the replicated action flags, never from a timer.
function M.update(player)
 if not player then return end
 syncNativeMainThread(player)
 -- With this view's animations given to vanilla, no launcher clip variables and no
 -- break-action selector of ours (a set from before the switch is cleared).
 if not Anim.poses(player) then M.clear(player,false);return end
 local tr=M.transient[player]
 if tr then
  local now=getTimestampMs and getTimestampMs() or tr.untilMs
  if now>=tr.untilMs then
   M.transient[player]=nil
   if tr.mode=='switch' then player:clearVariable('TWLauncherSwitch') end
   if tr.mode=='discard' and player:getVariableString('TWLauncherKind')=='rshg2_discard' then
    player:clearVariable('TWLauncherKind')
   end
  elseif tr.mode=='discard' then
   return
  end
 end
 local gun=player:getPrimaryHandItem()
 local kind=M.kind(gun)
 if not kind then clearState(player);return end
 local state=M.states[player]
 if not state or state.gun~=gun then
  clearState(player);state={gun=gun};M.states[player]=state
 end
 set(player,state,'TWLauncherKind',kind)
 local loading=player:getVariableBoolean('isLoading')
 if kind=='m32a1' then
  if not state.action then
   if loading and not state.loading then state.initial=gun:getCurrentAmmoCount() end
   set(player,state,'TWLauncherRound',M.round(gun))
   set(player,state,'TWLauncherFirst',loading and state.initial==gun:getCurrentAmmoCount())
  end
  state.loading=loading
 elseif player:getVariableBoolean('isUnloading') then
  -- Current Gunworks sets its custom breakaction selector for load/rack only.
  -- Route unload through the same existing breakaction contract too, keeping
  -- openWeapon rather than the vanilla shotgun sprite replacement event.
  if player:getVariableString('WeaponReloadType')~='breakaction' then
   player:setVariable('WeaponReloadType','breakaction')
  end
 end
end

function M.begin(action,which)
 local player,gun=action.character,action.gun
 -- The launcher's vanilla reload/unload clips play (no TWL nodes, no break-action override).
 if not Anim.poses(player) then return end
 local kind=M.kind(gun)
 if not kind then return end
 M.update(player)
 local state=M.states[player]
 state.action=action
 state.initial=gun:getCurrentAmmoCount()
 action.twLauncherKind=kind
 action.twLauncherWhich=which
 if kind=='m32a1' and which=='load' then
  set(player,state,'TWLauncherRound',M.round(gun))
  set(player,state,'TWLauncherFirst',true)
 elseif kind~='m32a1' then
  action:setAnimVariable('WeaponReloadType','breakaction')
 end
end

function M.afterRound(action)
 if action.twLauncherKind~='m32a1' or action.twLauncherWhich~='load' then return end
 local state=M.states[action.character]
 if not state or state.action~=action then return end
 -- On an MP client the event precedes the server's ammo replication. Advance
 -- only this visual index; reading the still-old native count would replay the
 -- same chamber forever while state.action deliberately freezes tick routing.
 local count=action.gun:getCurrentAmmoCount()
 local nextRound=math.max(count,(tonumber(state.TWLauncherRound) or count)+1)
 set(action.character,state,'TWLauncherRound',tostring(math.max(0,math.min(5,nextRound))))
 set(action.character,state,'TWLauncherFirst',false)
end

-- Dedicated server timings (ms at ReloadSpeed 1) matching standalone launcher clip durations.
local SERVER_TIMES={
 m32a1={firstMs=2460,roundMs=950},
 fn40gl={loadMs=1860,closeMs=1240},
}

local function hideProp(action)
 if not action or not action.twLauncherPropVisible then return end
 action.twLauncherPropVisible=nil
 if action.twLauncherNativeProp then
  action.twLauncherNativeProp=nil
  local native=rawget(_G,'TWRoundReloadPropNative')
  if native and native.clear then native.clear(action.character,action.gun) end
 else
  action:setOverrideHandModels(action.gun,nil)
 end
end

function M.serverStart(action)
 local kind=M.kind(action and action.gun)
 local timing=kind and SERVER_TIMES[kind]
 if not timing then return false end
 local gun=action.gun
 action:initVars()
 if isServer() then
  action:ejectSpentRounds()
  if not action.bullets then action.netAction:forceComplete() end
 end
 local function after(ms) return ISReloadWeaponAction.getReloadTime(action.character,ms) end
 if timing.loadMs then
  emulateAnimEventOnce(action.netAction,after(timing.loadMs+timing.closeMs),'loadFinished',nil)
 else
  for i=0,math.max(1,gun:getMaxAmmo())-1 do
   emulateAnimEventOnce(action.netAction,after(timing.firstMs+i*timing.roundMs),'loadFinished',nil)
  end
 end
 return true
end

function M.prop(action,show,tag)
 if not action.twLauncherKind then return end
 -- No shell/round in the hand while this view's animations are vanilla.
 if not Anim.poses(action.character) then hideProp(action);return end
 if tag then
  local kind,player=action.twLauncherKind,action.character
  local which
  if player:getVariableBoolean('isUnloading') then which=kind=='m32a1' and 'Dump' or 'Unload'
  elseif player:getVariableBoolean('isRacking') then which=kind=='m32a1' and 'Close' or 'Rack'
  elseif kind=='m32a1' then
   local state=M.states[player]
   which=(state and state.TWLauncherFirst and 'First' or 'Round')..(state and state.TWLauncherRound or M.round(action.gun))
  else which='Load' end
  -- A blended-out clip can deliver its hide after the next chamber's show.
  if tag~=kind..':'..which then return end
 end
 if not show then
  hideProp(action)
  return
 end
 if action.twLauncherWhich=='unload' and (action.twLauncherUnloaded or action.gun:getCurrentAmmoCount()<=0) then
  return
 end
 local ammo=action.gun:getAmmoType()
 local key=ammo and ammo:getItemKey()
 local tpl=key and key:match('%.A_(%x+)$')
 if tpl then
  local model=require('TW/ReloadVisual').handModel(tpl)
  if model then
   local native=rawget(_G,'TWRoundReloadPropNative')
   action.twLauncherPropVisible=true
   -- Attach loose 40mm rounds on Prop2 without rebuilding Prop1 so split receiver meshes stay intact.
   if native and native.show and native.show(action.character,action.gun,model) then
    action.twLauncherNativeProp=true
   else
    action:setOverrideHandModels(action.gun,model)
   end
  end
 end
end

function M.finish(action)
 if not action.twLauncherKind then return end
 M.prop(action,false)
 local state=M.states[action.character]
 if state and state.action==action then
  state.action=nil;state.initial=nil;state.loading=false
  set(action.character,state,'TWLauncherFirst',false)
 end
 action.twLauncherKind=nil;action.twLauncherWhich=nil;action.twLauncherUnloaded=nil
end

return M
