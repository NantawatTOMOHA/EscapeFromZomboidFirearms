-- Cartridges where Tarkov shows them: the chambered round on the weapon's patron_in_weapon node(s), a
-- magazine's rounds on its patron_NNN nodes from the lips down, by the real count and the real round types (Gunworks
-- AmmoList: the last one fires next, the chambered one last), on the drawn weapon, on its installed magazine and on
-- the magazine in the support hand (a reload, a top-off) - one model tree, so isometric and Viewpoint alike.
-- Tarkov's prefabs carry nodes only for the rounds that can be seen (an opaque STANAG its top 3, a windowed PMAG all
-- 30, no shotgun tube any): min(rounds, nodes) is Tarkov's own display. Display only (Java CartridgeVisual): no item,
-- ammunition or part changes. Frames: TW/Data/CartridgeNodes (tools/cartridge_nodes.py); round models: the
-- delivered Tarkov rounds (MLA_<item>), mounted on a node as a part on its slot (self attachment 'origin').
local C=require('TW/Core')
local R=require('TW/Runtime')
local D=C.data
local N=require('TW/Data/CartridgeNodes')
local F=require('TW/Data/BeltFeed')
local M={sent=setmetatable({},{__mode='k'}),seated=setmetatable({},{__mode='k'}),seatedCount=0,scripts={},names={},errors=0,updates=0}
TWCartridgeVisual=M
-- Loaded on first use (a require inside the per-tick code scanned the game's list of loaded files every call).
local Render,ReloadVisual
local function render() Render=Render or require('TW/Render');return Render end
local function reloadVisual() ReloadVisual=ReloadVisual or require('TW/ReloadVisual');return ReloadVisual end
-- Other players' rounds within this many tiles of the viewer, renewed every othersEvery ticks.
M.radius=20
M.othersEvery=10

local function rows(m)
    return {{m[1],m[2],m[3],m[4]},{m[5],m[6],m[7],m[8]},{m[9],m[10],m[11],m[12]}}
end

local variantFrames={}
local function magazineFrames(tpl)
    if not tpl then return nil end
    local frames=N.magazines[tpl] or variantFrames[tpl]
    if frames then return frames end
    local item=D.items[tpl]
    local reference=item and item.cartridgeReference
    local source=reference and N.magazines[reference]
    if not source then return nil end
    -- Keep the reference cartridge stagger, with the top round at the authored feed lips.
    local shift=item.bounds.max[3]-D.items[reference].bounds.max[3]
    frames={}
    for i,frame in ipairs(source) do
        local moved={}
        for j,v in ipairs(frame) do moved[j]=v end
        moved[12]=moved[12]+shift
        frames[i]=moved
    end
    variantFrames[tpl]=frames
    return frames
end

-- An attachment of a model script with a frame (3x4 rows), added once (the scripts stay as generated).
local function attach(script,id,frame)
    local a=script:getAttachmentById(id)
    if not a then a=ModelAttachment.new(id);script:addAttachment(a) end
    local offset,rotate,scale=C.attachmentValues(frame)
    a:getOffset():set(offset[1],offset[2],offset[3])
    a:getRotate():set(rotate[1],rotate[2],rotate[3])
    a:setScale(scale)
end

-- A host model script with its node attachments (prefix_1..n), once per script; false without it.
local function host(name,prefix,frames,key)
    local known=M.scripts[name]
    if known~=nil then return known end
    local script=getScriptManager():getModelScript(name)
    if script then
        for i,f in ipairs(frames) do attach(script,prefix..i,key and C.renderMatrix(key,rows(f)) or rows(f)) end
    end
    M.scripts[name]=script~=nil
    return script~=nil
end

-- A round of another mod or of the
-- vanilla game that the calibre accepts (ammo.json aliases: SWMG 5.45, Base.545x39Bullets...) has no Tarkov round of
-- its own - it shows its calibre's standard round instead of nothing.
local standard
local function aliasRound(full)
    if not standard then
        standard={}
        for _,calibre in pairs(D.ammo and D.ammo.calibres or {}) do
            local std
            for _,round in ipairs(calibre.rounds or {}) do
                if round.role=='STD' then std=tostring(round.type) end
            end
            if std then for _,alias in ipairs(calibre.aliases or {}) do standard[alias]=std end end
        end
    end
    return standard[full]
end

-- The round model of an ammunition item (the delivered Tarkov round of the MLA_ aliases), or nil.
function M.roundModel(full)
    local tpl=type(full)=='string' and N.items[full]
    if not tpl then
        local std=type(full)=='string' and aliasRound(full)
        return std and std~=full and N.items[std] and M.roundModel(std) or nil
    end
    if not N.rounds[tpl] then return nil end
    local name=M.names[full]
    if not name then name='EscapeFromZomboidFirearms.MLA_'..full:gsub('%.','_');M.names[full]=name end
    local known=M.scripts[name]
    if known==nil then
        local script=getScriptManager():getModelScript(name)
        known=script~=nil and script:getAttachmentById('origin')~=nil
        M.scripts[name]=known
    end
    return known and name or nil
end

local EMPTY_LIST={}
local function ammoList(item)
    local list=item and item:getModData().AmmoList
    return type(list)=='table' and list or EMPTY_LIST
end

local function ammoKey(item)
    local t=item and item.getAmmoType and item:getAmmoType()
    return t and t.getItemKey and t:getItemKey() or nil
end

local function copyList(src)
    local out={}
    for i=1,#src do out[i]=src[i] end
    return out
end

-- Pending seated magazine during ISInsertMagazine (TWMagSeat -> loadFinished / MP receipt):
-- the temporary magazine child is already mounted on the weapon while R.view(gun) has no
-- installed mod_magazine and gun:getCurrentAmmoCount() is still 0, so preserve its real rounds.
function M.setSeated(gun,action,tpl,model,anchor)
    local mag=action and action.magazine
    if not (gun and action and tpl and mag) then return end
    if not M.seated[gun] then M.seatedCount=M.seatedCount+1 end
    M.seated[gun]={
        owner=action,
        player=action.character,
        tpl=tpl,
        model=model or reloadVisual().modelName(tpl),
        anchor=anchor or render().anchorName(tpl,0),
        count=mag:getCurrentAmmoCount(),
        list=copyList(ammoList(mag)),
        default=ammoKey(mag),
    }
end

function M.clearSeated(gun,action)
    local s=gun and M.seated[gun]
    if not s or (action and s.owner~=action) then return end
    M.seated[gun]=nil
    if M.seatedCount>0 then M.seatedCount=M.seatedCount-1 end
end

function M.completeSeated(gun,action)
    local s=gun and M.seated[gun]
    if not s or (action and s.owner~=action) then return end
    if R.tree(gun).mod_magazine==s.tpl and (s.count==0 or gun:getCurrentAmmoCount()>0) then
        M.clearSeated(gun,action)
    else
        s.pendingUntil=(getTimestampMs and getTimestampMs() or 0)+10000
    end
end

-- count rounds from the top: the item types of list from index top downwards (the default type past its start).
local roundCache=setmetatable({},{__mode='k'})
local function sameTypes(previous,list,top,default)
    for i=1,#previous.rows do
        if previous.types[i]~=(list[top-i+1] or default) then return false end
    end
    return true
end

local function matchesVisibleRounds(gun,list,default)
    local cached=roundCache[gun]
    if not cached then return true end
    local weapon,magazine=cached.weapon,cached.magazine
    return (not weapon or sameTypes(weapon,list,weapon.top,default))
        and (not magazine or sameTypes(magazine,list,magazine.top,default))
end

local function rounds(item,kind,count,list,top,default,nodes,prefix)
    local n=math.max(0,math.min(count,nodes))
    local byKind=roundCache[item]
    if not byKind then byKind={};roundCache[item]=byKind end
    local previous=byKind[kind]
    if previous and #previous.rows==n and sameTypes(previous,list,top,default) then
        previous.top=top
        return previous.rows
    end
    local types,rows={},{}
    for i=1,n do
        types[i]=list[top-i+1] or default
        rows[i]={M.roundModel(types[i]),prefix..i}
    end
    byKind[kind]={types=types,rows=rows,top=top}
    return rows
end

-- Single-shot non-magazine weapons (MP18, FN40GL, RSHG2) have HaveChamber=false and no
-- mod_magazine slot, so their loaded round sits directly in currentAmmoCount on tw_chamber_1.
local magSlot={}
local function hasMagazineSlot(key)
    local v=magSlot[key]
    if v==nil then
        v=false
        local w=D.weapons and D.weapons[key]
        local item=w and D.items and D.items[w.tpl]
        for _,s in ipairs(item and item.slots or {}) do if s.name=='mod_magazine' then v=true;break end end
        magSlot[key]=v
    end
    return v
end

-- The desired rounds of a character: {weapon={model,anchor,rounds}, magazine=..., hand=...}.
function M.desired(player,local_)
    local gun=player:getPrimaryHandItem()
    local key=gun and R.key(gun)
    local out={}
    if not key then return out end
    local list=ammoList(gun)
    local chambered=gun:isRoundChambered()
    local loaded=gun:getCurrentAmmoCount()
    local default=ammoKey(gun)
    local sprite=gun:getWeaponSprite()
    -- Immersive Snow compatibility (TW_SnowCompat): the snow mod draws its copy of our root model instead of the
    -- item's own (its Lua getter hides that), so the chamber nodes must go on the script that is really drawn.
    local snow=rawget(_G,'TWSnow')
    if snow and snow.drawnName then sprite=snow.drawnName(gun) or sprite end
    local chamber=N.weapons[C.referenceKey(key)]
    -- one chamber (a magazine weapon): its magazine holds the loaded rounds; a cylinder or barrels hold them all
    local single=(chamber==nil or #chamber==1) and hasMagazineSlot(key)
    if chamber and sprite and host(sprite,'tw_chamber_',chamber,key) then
        -- One chamber: the round in it. A cylinder or barrels: as many as are loaded (Gunworks counts them as ammo).
        local count=single and (chambered and 1 or 0) or loaded+(chambered and 1 or 0)
        out.weapon={sprite,nil,rounds(gun,'weapon',count,list,#list,default,#chamber,'tw_chamber_')}
    end
    -- The weapon's magazine rounds: the loaded ones from the list's top below the chambered round.
    local top=#list-(chambered and single and 1 or 0)
    local _,entries=(R.view or R.read)(gun)
    for _,e in ipairs(entries) do
        local frames=e.path=='mod_magazine' and magazineFrames(e.tpl)
        if frames then
            local model='EscapeFromZomboidFirearms.M_'..e.tpl
            -- Immersive Snow compatibility (TW_SnowCompat): the installed magazine is drawn from the snow copy of its
            -- model while the weapon is snowed; the round nodes go on that script.
            local snow=rawget(_G,'TWSnow')
            if snow and snow.partModel then model=snow.partModel(gun,model) end
            -- A belt box drawn fed (its TW/GeometryState row in the weapon's model list) carries the rounds
            -- on its links in that pose, patron_001 at the feed tray; a box drawn otherwise keeps its own frames.
            local feed=F.feed[e.tpl]
            local owner=feed and render().owner[gun]
            if owner and owner.states and owner.states[e.path]==feed.state and F.rounds[e.tpl] then
                model=model..'_'..feed.state
                frames=F.rounds[e.tpl]
            end
            if host(model,'tw_round_',frames) then
                out.magazine={model,render().anchorName(e.tpl,e.copy),rounds(gun,'magazine',single and loaded or 0,list,top,default,#frames,'tw_round_')}
            end
        end
    end
    -- A magazine seated by TWMagSeat sits on the weapon as a temporary native child until
    -- loadFinished (or MP receipt) installs mod_magazine and transfers its rounds to the gun.
    if local_ then
        local s=M.seated[gun]
        if s then
            local now=getTimestampMs and getTimestampMs() or 0
            if s.player~=player or (player.isDead and player:isDead()) or (s.pendingUntil and now>s.pendingUntil) then
                M.clearSeated(gun)
                s=nil
            elseif out.magazine then
                if loaded>0 or s.count==0 then
                    M.clearSeated(gun)
                    s=nil
                elseif s.pendingUntil and R.tree(gun).mod_magazine==s.tpl then
                    local frames=magazineFrames(s.tpl)
                    if frames then
                        out.magazine[3]=rounds(gun,'magazine',s.count,s.list,#s.list,s.default,#frames,'tw_round_')
                    end
                end
            elseif single then
                local mag=s.owner and s.owner.twMag and s.owner.twMag.seated and s.owner.magazine
                if mag then
                    local live=mag:getCurrentAmmoCount()
                    if live>0 then
                        s.count=live
                        s.list=copyList(ammoList(mag))
                        s.default=ammoKey(mag) or s.default
                    end
                end
                local frames=magazineFrames(s.tpl)
                if frames and host(s.model,'tw_round_',frames) then
                    out.magazine={s.model,s.anchor,rounds(gun,'magazine',s.count,s.list,#s.list,s.default,#frames,'tw_round_')}
                end
            end
        end
    end
    -- The magazine in the support hand: the local player's own reload or top-off.
    if local_ then
        local queue=ISTimedActionQueue.getTimedActionQueue(player)
        local action=queue and queue.queue and queue.queue[1]
        local mag=action and action.magazine
        local meta=mag and mag.getFullType and D.types[mag:getFullType()]
        local frames=meta and magazineFrames(meta.tpl)
        if frames then
            local model=action.twMagazineLoading and action.twMagazineLoading.model or 'EscapeFromZomboidFirearms.M_'..meta.tpl
            if host(model,'tw_round_',frames) then
                local magList=ammoList(mag)
                out.hand={model,nil,rounds(mag,'hand',mag:getCurrentAmmoCount(),magList,#magList,ammoKey(mag),#frames,'tw_round_')}
            end
        end
        -- An eject, a quick drop or a magazine check takes the weapon's own magazine into the
        -- hand (TW_ReloadVisual: twMag, from TWMagGrab the hand model shows it and the weapon is drawn without it);
        -- its rounds are still the weapon's until the eject's end - they go with it into the hand.
        local m=action and not mag and action.gun==gun and action.twMag
        frames=m and magazineFrames(m.tpl)
        if frames and single then
            local model=reloadVisual().modelName(m.tpl)
            if host(model,'tw_round_',frames) then
                out.hand={model,nil,rounds(gun,'hand',loaded,list,top,default,#frames,'tw_round_')}
            end
        end
    end
    return out
end

local KINDS={'weapon','magazine','hand'}
function M.update(player,local_)
    local native=rawget(_G,'TWCartridgesNative')
    if not native then return end
    local sent=M.sent[player]
    local gun=player:getPrimaryHandItem()
    local key=gun and R.key(gun) or nil
    if not key then
        if sent then native.clear(player);M.sent[player]=nil;M.updates=M.updates+1 end
        return
    end
    -- Scalar fast path: skip rebuilding the desired hosts when no weapon,
    -- assembly, ammo count, top round, timed action, snow variant or belt feed state has changed.
    local action
    if local_ then
        local queue=ISTimedActionQueue and ISTimedActionQueue.getTimedActionQueue and ISTimedActionQueue.getTimedActionQueue(player)
        action=queue and queue.queue and queue.queue[1] or nil
    end
    local seated=local_ and M.seated[gun] or nil
    local tree,_,_,_,shared=(R.view or R.read)(gun)
    if sent and shared and not action and not seated and not sent.seated and sent.gun==gun and sent.tree==tree then
        local chambered=gun:isRoundChambered()==true
        local loaded=gun:getCurrentAmmoCount()
        local default=ammoKey(gun)
        local list=ammoList(gun)
        local listLen=#list
        local listTop=listLen>0 and list[listLen] or nil
        local listPrev=listLen>1 and list[listLen-1] or nil
        local snow=rawget(_G,'TWSnow')
        local snowSprite=snow and snow.drawnName and snow.drawnName(gun) or nil
        local owner=render().owner[gun]
        local feedStates=owner and owner.states or nil
        if sent.chambered==chambered and sent.loaded==loaded and sent.default==default
            and sent.list==list and sent.listLen==listLen and sent.listTop==listTop and sent.listPrev==listPrev
            and sent.snowSprite==snowSprite and sent.feedStates==feedStates and not sent.hadAction
            and matchesVisibleRounds(gun,list,default) then
            return
        end
    end
    local want=M.desired(player,local_)
    if not sent then sent={};M.sent[player]=sent end
    for _,kind in ipairs(KINDS) do
        local h,old=want[kind],sent[kind]
        if h and (not old or h[1]~=old[1] or h[2]~=old[2] or h[3]~=old[3]) then
            native.set(player,kind,h[1],h[2],h[3])
            sent[kind]=h
            M.updates=M.updates+1
        elseif old and not h then
            native.set(player,kind,nil,nil,nil)
            sent[kind]=nil
            M.updates=M.updates+1
        end
    end
    if shared then
        local list=ammoList(gun)
        local listLen=#list
        local snow=rawget(_G,'TWSnow')
        local owner=render().owner[gun]
        sent.gun=gun;sent.tree=tree
        sent.chambered=gun:isRoundChambered()==true
        sent.loaded=gun:getCurrentAmmoCount()
        sent.default=ammoKey(gun)
        sent.list=list;sent.listLen=listLen
        sent.listTop=listLen>0 and list[listLen] or nil
        sent.listPrev=listLen>1 and list[listLen-1] or nil
        sent.snowSprite=snow and snow.drawnName and snow.drawnName(gun) or nil
        sent.feedStates=owner and owner.states or nil
        sent.hadAction=action~=nil
        sent.seated=(local_ and M.seated[gun]~=nil) or false
    else
        sent.gun=nil;sent.tree=nil;sent.seated=nil
    end
end

function M.syncSeated()
    if M.seatedCount==0 then return end
    local native=rawget(_G,'TWCartridgesNative')
    if not native then return end
    local now=getTimestampMs and getTimestampMs() or 0
    local guns={}
    for gun in pairs(M.seated) do guns[#guns+1]=gun end
    local active=false
    for _,gun in ipairs(guns) do
        local s=M.seated[gun]
        local p=s and s.player
        if not s or not p or (p.isDead and p:isDead()) or p:getPrimaryHandItem()~=gun or (s.pendingUntil and now>s.pendingUntil) then
            M.clearSeated(gun)
        else
            M.update(p,true)
            active=true
        end
    end
    if active then native.tick() end
end

local function resetSent()
    M.sent=setmetatable({},{__mode='k'})
    M.seated=setmetatable({},{__mode='k'})
    M.seatedCount=0
end
if Events.OnGameStart then Events.OnGameStart.Add(resetSent) end
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(resetSent) end

local ticks=0
local function tick(native)
    for i=0,getNumActivePlayers()-1 do
        local p=getSpecificPlayer(i)
        if p then M.update(p,true) end
    end
    if isClient() and ticks%M.othersEvery==0 then
        local viewer=getPlayer()
        local players=getOnlinePlayers()
        for i=0,(players and players:size() or 0)-1 do
            local p=players:get(i)
            if viewer and p~=viewer and not p:isLocalPlayer() and math.abs(p:getX()-viewer:getX())<=M.radius
                and math.abs(p:getY()-viewer:getY())<=M.radius then M.update(p,false) end
        end
    end
    native.tick()
end
Events.OnTick.Add(function()
    local native=rawget(_G,'TWCartridgesNative')
    if not native then return end
    ticks=ticks+1
    local ok,err=pcall(tick,native)
    if not ok then
        M.errors=M.errors+1
        if M.lastError~=tostring(err) then M.lastError=tostring(err);print('[TW] cartridge visual error: '..M.lastError) end
    end
end)
return M
