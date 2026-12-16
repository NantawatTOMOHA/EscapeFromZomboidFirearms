-- Weapon mounting and bipod pose layer (MountPose.java + BipodModels.java).
-- Consumes TWMount.state(player) and TWMountOptions (enabled / bipods / auto), resolves the
-- weapon assembly's surface contact point in Bip01_Prop1 space (handguard underside or
-- source-triangle contour for "surface"; deployed bipod footContact for "bipod_surface" and
-- "bipod_ground"), grip targets from TW/GripTargets, and Viewpoint mounted camera limits,
-- and drives TWZB.mountPose / TWZB.mountPoseOff.
-- Non-mountable Tarkov weapon classes (_props.IsMountable == false: all 25 pistols, 3 handgun
-- revolvers CR50DS/CR200DS/RSH12, and disposable rocket launcher RSHG-2) and non-mod weapons
-- explicitly refuse mounting and record the refusal reason in TWMountPose.reason(player).
local C=require('TW/Core')
local R=require('TW/Runtime')
local Targets=require('TW/GripTargets')
local Options=require('TW/MountOptions')
local Data=require('TW/MountPoseData')
local Contact=require('TW/MountContactData')
local Launchers=require('TW/Data/Launchers')
local Render=require('TW/Render')

local M={
    data=Data,
    sent=setmetatable({},{__mode='k'}),
    weights=setmetatable({},{__mode='k'}),
    reasons=setmetatable({},{__mode='k'}),
    lastParams=setmetatable({},{__mode='k'}),
    naturalArmed=setmetatable({},{__mode='k'}),
    reachKnown=nil,
    count=0,
    errors=0,
    lastError='',
}
TWMountPose=M

local EMPTY={}
local LEVEL_METRES=2.8252479815455596

local function flat(m)
    return {m[1][1],m[1][2],m[1][3],m[1][4],m[2][1],m[2][2],m[2][3],m[2][4],m[3][1],m[3][2],m[3][3],m[3][4]}
end

local function transformPoint(m,p)
    return {
        m[1]*p[1]+m[2]*p[2]+m[3]*p[3]+m[4],
        m[5]*p[1]+m[6]*p[2]+m[7]*p[3]+m[8],
        m[9]*p[1]+m[10]*p[2]+m[11]*p[3]+m[12],
    }
end

local function isSpentTube(gun)
    if not (gun and Launchers and Launchers.enabled and Launchers.disposable) then return false end
    local ok,ft=pcall(gun.getFullType,gun)
    return ok and ft==Launchers.disposable.spent or false
end

local function resolveWeaponKey(gun)
    if not gun then return nil end
    if type(gun)=='string' then return gun end
    if isSpentTube(gun) then return 'RSHG2' end
    if R and R.key then
        local ok,k=pcall(R.key,gun)
        if ok and k then return k end
    end
    if R and R.visualKey then
        local ok,k=pcall(R.visualKey,gun)
        if ok and k then return k end
    end
    if C and C.weaponKey then
        local ok,k=pcall(C.weaponKey,gun)
        if ok and k then return k end
    end
    if type(gun)=='table' and type(gun.weaponKey)=='string' then return gun.weaponKey end
    return nil
end

-- Check whether a weapon is eligible for mounting in Tarkov 1.x (_props.IsMountable).
-- Returns: mountable (boolean), reason (string), weaponData (table or nil), key (string or nil).
function M.canMount(gun)
    if not gun then return false,'no_weapon',nil,nil end
    local key=resolveWeaponKey(gun)
    if not key then return false,'foreign_weapon',nil,nil end
    local w=Data.weapons and Data.weapons[key]
    if not w then return false,'unknown_weapon:'..tostring(key),nil,key end
    if not w.mountable then
        return false,'unmountable_weapon_class:'..tostring(w.tarkovClass or w.kind),w,key
    end
    return true,'ok',w,key
end

local function tokenPart(value)
    if type(value)~='string' then return nil end
    return tostring(#value)..':'..value
end

-- A deterministic semantic assembly token, not a new clock. Lua lengths count UTF-8 bytes.
function M.naturalAssemblyToken(key,tree,fingerprint)
    if type(key)~='string' or type(tree)~='table' or type(fingerprint)~='string' then return nil end
    local okRoot,root=pcall(C.root,key)
    if not okRoot or type(root)~='string' then return nil end
    local paths={}
    for path,tpl in pairs(tree) do
        if type(path)~='string' or type(tpl)~='string' then return nil end
        paths[#paths+1]=path
    end
    table.sort(paths)
    local parts={tokenPart(key),tokenPart(root),tostring(#paths)..':'}
    for _,path in ipairs(paths) do
        parts[#parts+1]=tokenPart(path);parts[#parts+1]=tokenPart(tree[path])
    end
    parts[#parts+1]=tokenPart(fingerprint)
    return table.concat(parts)
end

-- Read only. The runtime's existing part/state fingerprint and actual render owner must agree.
local naturalTokens=setmetatable({},{__mode='k'})
function M.naturalBinding(p,gun)
    local can,_,_,key=M.canMount(gun)
    local Mnt=rawget(_G,'TWMount')
    if not can or not p or not (Options.enabled and Options.enabled()) or not Mnt
        or type(Mnt.state)~='function' or type(Mnt.stance)~='function' then return nil end
    local okState,state=pcall(Mnt.state,p)
    local okStance,stance=pcall(Mnt.stance,p)
    if not okState or state~=nil or not okStance
        or (stance~='stand' and stance~='crouch' and stance~='prone') then return nil end
    local tree,fingerprint,modelScript,shared
    if type(gun)=='table' then
        tree=gun.tree;fingerprint=gun.fingerprint or '';modelScript=gun.modelScript
    elseif type(gun)=='userdata' and R and R.view and R.fingerprint then
        local ok,t,_,_,problem,isSnapshot=pcall(R.view,gun)
        local okPrint,fp=pcall(R.fingerprint,gun)
        if not ok or problem~=nil or not okPrint or type(fp)~='string'
            or R.cache[gun]~=fp or not Render.current(gun) then return nil end
        local owner=Render.owner[gun]
        if not owner or owner.key~=key then return nil end
        tree=t;fingerprint=fp;modelScript=Render.modelName(key,owner.index);shared=isSnapshot
    else return nil end
    if type(modelScript)~='string' or modelScript=='' then return nil end
    -- Only the runtime's immutable tree may share a token. Sight mode can change on that same tree.
    local cached=shared and naturalTokens[tree]
    local token
    if cached and cached.key==key and cached.fingerprint==fingerprint then
        token=cached.token
    else
        token=M.naturalAssemblyToken(key,tree,fingerprint)
        if not token then return nil end
        if shared then naturalTokens[tree]={key=key,fingerprint=fingerprint,token=token} end
    end
    return {tree=token,stance=stance,modelScript=modelScript}
end

local naturalCount=0

function M.naturalOff(p)
    if not p then return end
    if TWZB and TWZB.mountNaturalOff then pcall(TWZB.mountNaturalOff,p) end
    if M.naturalArmed[p] then
        M.naturalArmed[p]=nil
        naturalCount=math.max(0,naturalCount-1)
    end
end

-- Explicit arming is separate from the getter. ANY Lua state, including zero-weight entry/exit, withdraws it.
function M.syncNatural(p,gun,st,remote)
    if remote or st~=nil or not (TWZB and TWZB.mountNaturalArm) then
        if M.naturalArmed[p] then M.naturalOff(p) end
        return
    end
    local ok,b=pcall(M.naturalBinding,p,gun)
    if not ok or not b then
        if M.naturalArmed[p] then M.naturalOff(p) end
        return
    end
    local sent=pcall(TWZB.mountNaturalArm,p,gun,b.tree,b.stance,b.modelScript)
    if sent then
        if not M.naturalArmed[p] then
            M.naturalArmed[p]=true
            naturalCount=naturalCount+1
        end
    elseif M.naturalArmed[p] then
        M.naturalOff(p)
    end
end

-- Pure nullable physical WORLD_PZ query. No arming, neutral/carry fallback, retained height, or producer restamp.
function M.naturalFrame(p,gun)
    if not (p and TWZB and TWZB.mountNaturalFrame) then return nil end
    if gun==nil and type(p.getPrimaryHandItem)=='function' then gun=p:getPrimaryHandItem() end
    local ok,b=pcall(M.naturalBinding,p,gun)
    if not ok or not b then return nil end
    local read,frame=pcall(TWZB.mountNaturalFrame,p,gun,b.tree,b.stance,b.modelScript)
    return read and frame or nil
end

-- Locate an installed bipod part in the assembly tree, returning (tpl, path, bipodData).
function M.installedBipod(key,tree)
    if not (key and tree and Data.bipods) then return nil,nil,nil end
    local bestPath,bestTpl
    for path,tpl in pairs(tree) do
        if Data.bipods[tpl] and (not bestPath or path<bestPath) then
            bestPath,bestTpl=path,tpl
        end
    end
    if not bestTpl then return nil,nil,nil end
    return bestTpl,bestPath,Data.bipods[bestTpl]
end

-- Compute the union bounding box in Prop1 space of installed handguard parts.
local function handguardBoundsProp1(key,tree)
    if not (key and tree and C and C.placement and C.data and C.data.items) then return nil,nil end
    local T=Targets and Targets.data
    local lo,hi
    for path,tpl in pairs(tree) do
        if Targets and Targets.handguardPart and Targets.handguardPart(tree,path) then
            local item=C.data.items[tpl]
            local b=item and ((T and T.grips and T.grips[tpl]) or item.bounds)
            local pl=C.placement(key,tree,path)
            if b and pl then
                local m=flat(pl)
                for corner=0,7 do
                    local p={
                        math.floor(corner/1)%2==0 and b.min[1] or b.max[1],
                        math.floor(corner/2)%2==0 and b.min[2] or b.max[2],
                        math.floor(corner/4)%2==0 and b.min[3] or b.max[3],
                    }
                    local v=transformPoint(m,p)
                    if not lo then
                        lo,hi={v[1],v[2],v[3]},{v[1],v[2],v[3]}
                    else
                        for a=1,3 do
                            if v[a]<lo[a] then lo[a]=v[a] end
                            if v[a]>hi[a] then hi[a]=v[a] end
                        end
                    end
                end
            end
        end
    end
    return lo,hi
end

-- A retained contour vertex belongs to a source triangle, within the declared quantization error.
-- Transform the CURRENT parts. Never use the reference/default assembly's contact for another tree.
local function meshContact(key,tree,sideCode)
    local weapon=Contact.weapons[key]
    local datum=Data.weapons[key] and Data.weapons[key].mountBone
    if not (weapon and datum and Contact.items[weapon.tpl]) or C.root(key)~=weapon.tpl then return nil,{kind='unavailable',reason='root_geometry'} end
    local best,bestSource,minimumDY
    local candidates={}
    local q=Contact.quant
    local epsilon=q*math.sqrt(3) -- combined quantization uncertainty of two candidate points
    local function consider(tpl,path,m,offsetY)
        local points=Contact.items[tpl]
        if not points then return end
        for i=1,#points,3 do
            local p=transformPoint(m,{points[i]*q,points[i+1]*q+(offsetY or 0),points[i+2]*q})
            local dy=math.abs(p[2]-datum[2])
            minimumDY=minimumDY and math.min(minimumDY,dy) or dy
            candidates[#candidates+1]={point=p,dy=dy,tpl=tpl,path=path,pointIndex=(i+2)/3}
        end
    end
    consider(weapon.tpl,'__root__',flat(C.renderMatrix(key,C.identity)),weapon.rootYOffset)
    local paths={}
    for path,tpl in pairs(tree) do
        local slot=path:match('([^/]+)$') or path
        local excluded=false
        for component in path:gmatch('[^/]+') do
            if component=='mod_magazine' or component=='mod_pistol_grip' or component=='mod_pistolgrip' or component=='mod_charge'
                    or component:match('^mod_foregrip') or component:match('^mod_scope') or component:match('^mod_sight')
                    or component:match('^mod_muzzle') or component:match('^mod_tactical') then excluded=true;break end
        end
        if not excluded then
            local item=C.data and C.data.items and C.data.items[tpl]
            local category=item and item.category
            local required=(Contact.required and Contact.required[tpl]) or (Targets.handguardPart and Targets.handguardPart(tree,path))
                or (category and Contact.categories and Contact.categories[category])
            -- A known non-contact category (e.g. an AUG optic in a receiver slot) remains excluded.
            -- An unknown item in a structural slot cannot silently become a valid substitute surface.
            if not category then required=required or slot:match('^mod_barrel') or slot:match('^mod_bipod') or slot:match('^mod_stock')
                or slot:match('^mod_reciever') or slot:match('^mod_receiver') or slot:match('^mod_gas_block') or slot:match('^mod_gas_tube') end
            if required and not Contact.items[tpl] then return nil,{kind='unavailable',reason='part_geometry',path=path,tpl=tpl} end
            if Contact.items[tpl] then paths[#paths+1]=path end
        end
    end
    table.sort(paths)
    for _,path in ipairs(paths) do
        local placement=C.placement(key,tree,path)
        if not placement then return nil,{kind='unavailable',reason='part_placement',path=path} end
        consider(tree[path],path,flat(C.renderMatrix(key,placement)),0)
    end
    -- The fixed nearest-station band cannot drift as successively lower points are considered.
    for _,candidate in ipairs(candidates) do
        if candidate.dy<=minimumDY+Contact.step*0.5+epsilon then
            local p=candidate.point
            local preferred=not best
            if best and sideCode==0 then
                preferred=p[3]<best[3]-epsilon or (math.abs(p[3]-best[3])<=epsilon and math.abs(p[1]-datum[1])<math.abs(best[1]-datum[1]))
            elseif best then
                -- right open braces the weapon's +X left face; left open braces its -X right face.
                preferred=sideCode*p[1]>sideCode*best[1]+epsilon or (math.abs(p[1]-best[1])<=epsilon and math.abs(p[3]-datum[3])<math.abs(best[3]-datum[3]))
            end
            if preferred then
                best=p
                bestSource={kind='mesh_contour',tpl=candidate.tpl,path=candidate.path,pointIndex=candidate.pointIndex}
            end
        end
    end
    return best,bestSource or {kind='unavailable',reason='empty_geometry'}
end

-- Normalize TWMount.state.side ('top' | 'ground' | 'left' | 'right') and return (sideStr, sideCode)
-- where sideCode is 1 for 'right' (rightOpen: peek right, wall on left), -1 for 'left' (leftOpen: peek left, wall on right), 0 otherwise.
function M.normalizeSide(side,kind)
    local s=tostring(side or (kind=='bipod_ground' and 'ground' or 'top'))
    if s=='right' then return 'right',1 end
    if s=='left' then return 'left',-1 end
    if s=='ground' or kind=='bipod_ground' then return 'ground',0 end
    return 'top',0
end

-- Compute the weapon assembly's contact point in Bip01_Prop1 space and bipod state:
--   * "bipod_surface" / "bipod_ground": deployed bipod footContact transformed into Prop1 space
--     (falls back to weapon mountBone + bipod offset if no bipod part is in tree).
--   * "surface" (top): an actual source-triangle contour point near the authored mount station.
--   * "surface" (left/right vertical corner): lateral side of the forend/barrel facing the corner post.
function M.contactPoint(key,tree,kind,explicitBipodTpl,side)
    local w=Data.weapons and Data.weapons[key]
    if not w then return nil,'',false,{kind='unavailable',reason='weapon_geometry'} end
    tree=tree or EMPTY
    local sideStr,sideCode=M.normalizeSide(side,kind)
    local bipodTpl,bipodPath,bipod=M.installedBipod(key,tree)
    local isBipodKind=(kind=='bipod_surface' or kind=='bipod_ground') and sideCode==0
    if isBipodKind then
        if not (bipod and bipodTpl and bipodPath) then return nil,bipodTpl or '',false,{kind='unavailable',reason='bipod_not_installed'} end
        if bipodPath and C and C.placement then
            local pl=C.placement(key,tree,bipodPath)
            if pl then
                local m=flat(C.renderMatrix and C.renderMatrix(key,pl) or pl)
                local fc=transformPoint(m,bipod.footContact)
                return fc,bipodTpl,true,{kind='bipod_foot',tpl=bipodTpl,path=bipodPath}
            end
        end
        return nil,bipodTpl,false,{kind='unavailable',reason='bipod_placement',path=bipodPath}
    end
    local point,proof=meshContact(key,tree,sideCode)
    return point,bipodTpl or '',false,proof
end

local function boolVar(p,name)
    if not (p and type(p.getVariableBoolean)=='function') then return false end
    local ok,v=pcall(p.getVariableBoolean,p,name)
    return ok and v==true or false
end

local function isSteadyProne(p,st,kind)
    if st and st.prone~=nil then return st.prone==true end
    if st and st.stance=='prone' then return true end
    if kind=='bipod_ground' then
        if not (p and type(p.getVariableBoolean)=='function') then return true end
    end
    if not boolVar(p,'VPAM_Prone') then
        return kind=='bipod_ground' and st and st.forceProne==true or false
    end
    return not (boolVar(p,'VPAM_ProneRise') or boolVar(p,'VPAM_RollToBack')
        or boolVar(p,'VPAM_RollToFront') or boolVar(p,'VPAM_SideRollLeft') or boolVar(p,'VPAM_SideRollRight'))
end

local function wrapSignedRad(a)
    while a>math.pi do a=a-2*math.pi end
    while a<-math.pi do a=a+2*math.pi end
    return a
end

local function readLimits(lim,loKey,hiKey,defLo,defHi,st)
    if type(lim)=='table' then
        local lo=tonumber(lim.min or lim[1])
        local hi=tonumber(lim.max or lim[2])
        if lo and hi then return lo,hi end
    end
    local lo=st and tonumber(st[loKey])
    local hi=st and tonumber(st[hiKey])
    return lo or defLo,hi or defHi
end

-- Blend weight rule from mount_BRIEF.md: w = u on "enter", 1 on "mounted", 1 - u on "exit".
function M.blendWeight(phase,u)
    local uu=math.max(0.0,math.min(1.0,tonumber(u) or 1.0))
    if phase=='enter' then return uu end
    if phase=='exit' then return 1.0-uu end
    return 1.0
end

-- Build the parameter table for MountPose.java from player, gun, and TWMount.state(player).
-- Returns (params, "ok") when active and permitted, or (nil, reason) when refused/inactive.
-- remote: another player's state as the server passed it on. The server already refuses a mount the sandbox
-- forbids, and this client's own options decide only its own mounting, so they do not hide another player's pose.
local function detectManip(p,gun)
    if not p then return 0 end
    local active=false
    if type(p.getVariableBoolean)=='function' then
        for _,v in ipairs({'isLoading','isReloadingWeapon','isRacking','isUnloading','TWMagCheck','TWMagDrop'}) do
            local ok,b=pcall(p.getVariableBoolean,p,v)
            if ok and b==true then active=true;break end
        end
    end
    local manualKind=''
    if type(p.getVariableString)=='function' then
        local okM,mk=pcall(p.getVariableString,p,'TWManualKind')
        if okM and type(mk)=='string' then manualKind=mk end
        if manualKind~='' then active=true end
        if not active then
            local okPa,pa=pcall(p.getVariableString,p,'PerformingAction')
            if okPa and pa=='Reload' then active=true end
        end
        if not active then
            for _,v in ipairs({'TWWeaponUtility','TWRoundKind'}) do
                local okS,s=pcall(p.getVariableString,p,v)
                if okS and type(s)=='string' and s~='' then active=true;break end
            end
        end
    end
    if not active then
        local Q=rawget(_G,'ISTimedActionQueue')
        local q=Q and Q.queues and Q.queues[p]
        local act=q and q.queue and q.queue[1]
        if type(act)=='table' and gun~=nil and (act.gun==gun or act.weapon==gun or act.item==gun) then
            active=true
        end
    end
    if not active then return 0 end
    if manualKind=='lever' then return 2 end
    return 3
end

function M.buildParams(p,gun,st,remote)
    if not remote and not (Options and Options.enabled and Options.enabled()) then
        return nil,'option_disabled'
    end
    local okMount,reason,w,key=M.canMount(gun)
    if not okMount then
        return nil,reason
    end
    if st==nil and p then
        local Mnt=rawget(_G,'TWMount')
        if Mnt and type(Mnt.state)=='function' then
            local ok,s=pcall(Mnt.state,p)
            if ok then st=s end
        end
    end
    if not st or st.active==false then
        return nil,'inactive'
    end
    local kind=tostring(st.kind or 'surface')
    if (kind=='bipod_surface' or kind=='bipod_ground') and not remote and not (Options.bipods and Options.bipods()) then
        return nil,'bipod_option_disabled'
    end
    local phase=tostring(st.phase or 'mounted')
    local u=tonumber(st.u)
    if u==nil then u=1.0 end
    local weight=M.blendWeight(phase,u)

    local female=false
    if p and type(p.isFemale)=='function' then
        local ok,f=pcall(p.isFemale,p)
        female=ok and f==true or false
    elseif st.female~=nil then
        female=st.female==true
    end

    local tree=EMPTY
    if type(gun)=='table' and type(gun.tree)=='table' then
        tree=gun.tree
    elseif R and (R.viewTree or R.tree) and type(gun)=='userdata' then
        local ok,t=pcall(R.viewTree or R.tree,gun)
        if ok and type(t)=='table' then tree=t end
    end

    local sideStr=M.normalizeSide(st.side,kind)
    local contactProp1,bipodTpl,deployBipod,contactProof=M.contactPoint(key,tree,kind,st.bipod or st.bipodTpl,sideStr)
    if not contactProp1 then return nil,'contact_geometry_unavailable' end
    local bipodInfo=bipodTpl~='' and Data.bipods[bipodTpl] or nil

    local v=nil
    if type(gun)=='userdata' and Targets and Targets.forGun then
        local ok,res=pcall(Targets.forGun,gun,female)
        if ok then v=res end
    elseif Targets and Targets.compute then
        local ok,res=pcall(Targets.compute,key,tree,female)
        if ok then v=res end
    end

    local dR={0.0,0.0,0.0}
    local right=v and v.right or {-0.017519,-0.075512,-0.065405}
    local left=v and v.left or {1,0,0,-0.03,0,1,0,0.18,0,0,1,-0.03}
    local butt=v and v.butt or nil
    local pocket=nil
    if v and v.params then
        dR={v.params[1] or 0.0,v.params[2] or 0.0,v.params[3] or 0.0}
        if v.params[19]==1 then
            butt=butt or {v.params[20],v.params[21],v.params[22]}
            pocket={v.params[26],v.params[27],v.params[28]}
        end
    end

    local px,py,pz=0.0,0.0,0.0
    if p and type(p.getX)=='function' then
        px,py,pz=p:getX(),p:getY(),p:getZ()
    end
    local pt=st.point
    if type(pt)=='table' then
        px=tonumber(pt.x or pt[1]) or px
        py=tonumber(pt.y or pt[2]) or py
        pz=tonumber(pt.z or pt[3]) or pz
    end
    local height=tonumber(st.height) or 0.0
    local floorZ=p and type(p.getZ)=='function' and math.floor(p:getZ()) or math.floor(pz)
    if st.height~=nil and (height>1e-4 or kind=='bipod_ground') then
        pz=floorZ+height/LEVEL_METRES
    elseif math.abs(pz-floorZ)<1e-4 and height>1e-4 then
        pz=floorZ+height/LEVEL_METRES
    end

    local nx,ny,nz=0.0,0.0,1.0
    local nrm=st.normal
    if type(nrm)=='table' then
        nx=tonumber(nrm.x or nrm[1]) or 0.0
        ny=tonumber(nrm.y or nrm[2]) or 0.0
        nz=tonumber(nrm.z or nrm[3]) or 1.0
    end

    local charYawRad=0.0
    if p and type(p.getLookAngleRadians)=='function' then
        local ok,a=pcall(p.getLookAngleRadians,p)
        if ok and tonumber(a) then charYawRad=tonumber(a) end
    end
    local yawDeg=tonumber(st.yaw) or math.deg(charYawRad)

    local defYawLo,defYawHi=-20.0,20.0
    local defPitchLo,defPitchHi=-15.0,15.0
    if deployBipod and bipodInfo then
        defYawLo,defYawHi=bipodInfo.yawLimitDeg[1],bipodInfo.yawLimitDeg[2]
        defPitchLo,defPitchHi=bipodInfo.pitchLimitDeg[1],bipodInfo.pitchLimitDeg[2]
    elseif Data.settings then
        if deployBipod and Data.settings.pitchLimitHorizontalBipodDeg then
            defPitchLo,defPitchHi=Data.settings.pitchLimitHorizontalBipodDeg[1],Data.settings.pitchLimitHorizontalBipodDeg[2]
        elseif Data.settings.pitchLimitHorizontalDeg then
            defPitchLo,defPitchHi=Data.settings.pitchLimitHorizontalDeg[1],Data.settings.pitchLimitHorizontalDeg[2]
        end
    end
    local yawMin,yawMax=readLimits(st.yawLimits,'yawMin','yawMax',defYawLo,defYawHi,st)
    local pitchMin,pitchMax=readLimits(st.pitchLimits,'pitchMin','pitchMax',defPitchLo,defPitchHi,st)

    local mountYawRad=math.rad(yawDeg)
    local vpPerspective=false
    if TWZB and TWZB.vpState then
        local okS,vs=pcall(TWZB.vpState)
        vpPerspective=okS and (vs==1 or vs==2) or false
    end
    local lookYawRad=tonumber(st.lookYawRad) or (st.lookYawDeg and math.rad(st.lookYawDeg))
        or (not vpPerspective and st.clampedYaw and math.rad(st.clampedYaw)) or mountYawRad
    local lookPitchRad=tonumber(st.lookPitchRad) or (st.lookPitchDeg and math.rad(st.lookPitchDeg))
        or (not vpPerspective and st.clampedPitchDeg and math.rad(st.clampedPitchDeg)) or 0.0
    -- The Viewpoint look is this client's own: another player's weapon stays on the yaw its state carries.
    if vpPerspective and not remote and st.lookYawRad==nil and st.lookYawDeg==nil and TWZB and TWZB.vpLookYaw then
        local okY,vy=pcall(TWZB.vpLookYaw)
        if okY and type(vy)=='number' and vy==vy then lookYawRad=vy end
        local okP,vp=pcall(TWZB.vpLookPitch)
        if okP and type(vp)=='number' and vp==vp then lookPitchRad=vp end
    end
    local dYawDeg=math.deg(wrapSignedRad(lookYawRad-mountYawRad))
    local clampedDYaw=math.max(yawMin,math.min(yawMax,dYawDeg))
    local clampedYawRad=wrapSignedRad(mountYawRad+math.rad(clampedDYaw))
    local pitchDeg=math.deg(lookPitchRad)
    local clampedPitchDeg=math.max(pitchMin,math.min(pitchMax,pitchDeg))
    local clampedPitchRad=math.rad(clampedPitchDeg)

    if vpPerspective and not remote and weight>0.5 and st.clampedYaw==nil and TWZB and TWZB.vpSetLookYaw then
        if math.abs(clampedDYaw-dYawDeg)>1e-3 then pcall(TWZB.vpSetLookYaw,clampedYawRad) end
        if math.abs(clampedPitchDeg-pitchDeg)>1e-3 then pcall(TWZB.vpSetLookPitch,clampedPitchRad) end
    end

    local params={
        weapon=key,
        kind=kind,
        phase=phase,
        u=u,
        weight=weight,
        point={px,py,pz},
        height=height,
        normal={nx,ny,nz},
        yaw=yawDeg,
        yawMin=yawMin,
        yawMax=yawMax,
        pitchMin=pitchMin,
        pitchMax=pitchMax,
        lookYawRad=clampedYawRad,
        lookPitchRad=clampedPitchRad,
        cameraSpeed=Data.settings and Data.settings.cameraSpeed or 250.0,
        contactProp1=contactProp1,
        contactProof=contactProof,
        right=right,
        left=left,
        butt=butt,
        pocket=pocket,
        dR=dR,
        bipodTpl=bipodTpl,
        deployBipod=deployBipod,
        surfaceKind=type(st.surfaceKind)=='string' and st.surfaceKind or '',
        edgeSide=type(st.edgeSide)=='string' and st.edgeSide
            or (type(st.supportBox)=='table' and type(st.supportBox.edgeSide)=='string' and st.supportBox.edgeSide) or '',
        steadyProne=isSteadyProne(p,st,kind),
        raiseToStand=(st.raisedFrom~=nil and st.stance=='stand') or false,
        manip=tonumber(st.manip) or detectManip(p,gun),
    }
    -- A flat top the rest point travels over (TWMount supportTop); absent, the contact point stays fixed.
    local top=st.top
    if type(top)=='table' then
        local rect={}
        for i=1,6 do
            local v=top[i]
            if type(v)~='number' or v~=v or v==math.huge or v==-math.huge then rect=nil;break end
            rect[i]=v
        end
        params.top=rect
    end
    return params,'ok'
end

-- ---------------------------------------------------------------------------
-- Natural reach (MountReach.java): the mounted pose solved on the pose the player holds, before any mount
-- ---------------------------------------------------------------------------
-- TWZB.mountPose with a `reach` field starts nothing: `reach=true` keeps the actor's unmounted pose at hand for
-- one more frame, a table takes the answer for the mount the other fields describe. A patch layer that does not
-- know the field would take either for a mount; it is asked once, with an empty mount, and never again.
local REACH_ARM={reach=true,phase='enter',u=0.0,weight=0.0}
local reachParams=setmetatable({},{__mode='k'})

local function reachCapable(p,gun)
    if M.reachKnown==nil then
        if not (TWZB and TWZB.mountPose and p and gun) then return false end
        local out={}
        local ok=pcall(TWZB.mountPose,p,gun,{reach=out,phase='enter',u=0.0,weight=0.0})
        M.reachKnown=ok and out.state~=nil
        if not M.reachKnown and TWZB.mountPoseOff then pcall(TWZB.mountPoseOff,p) end
    end
    return M.reachKnown
end

-- Every tick an unmounted local player aims a weapon it could mount, standing or crouched.
local function armReach(p,gun)
    local Mnt=rawget(_G,'TWMount')
    if not (Mnt and gun and type(p.isLocalPlayer)=='function' and p:isLocalPlayer()) then return end
    local okAim,aiming=pcall(Mnt.isAiming,p)
    local okStance,stance=pcall(Mnt.stance,p)
    if not okAim or aiming~=true or not okStance or (stance~='stand' and stance~='crouch') then return end
    if reachCapable(p,gun) then pcall(TWZB.mountPose,p,gun,REACH_ARM) end
end

-- The answer for a candidate of TWMount.can with the weapon pointing at lookYawDeg/lookPitchDeg (default: along
-- the candidate, level) after the body has turned turnDeg from where it stands. Returns the table MountReach
-- fills (state = off | wait | upper | whole, verdict = ok | close | far | aside | high | low, and the numbers of
-- the planted body), or nil when the patch layer cannot answer and the caller keeps its earlier rule.
function M.reach(p,cand,lookYawDeg,lookPitchDeg,turnDeg)
    if not p or type(cand)~='table' or type(p.getPrimaryHandItem)~='function' then return nil end
    local gun=p:getPrimaryHandItem()
    if not reachCapable(p,gun) then return nil end
    local params=reachParams[cand]
    if params==nil then
        local yaw=tonumber(cand.yaw) or 0.0
        local built,why=M.buildParams(p,gun,{
            kind=cand.kind,phase='mounted',u=1.0,point=cand.point,normal=cand.normal,height=cand.height,
            yaw=yaw,yawLimits={-180.0,180.0},pitchLimits={-90.0,90.0},lookYawDeg=yaw,lookPitchDeg=0.0,clampedYaw=yaw,
            bipod=cand.bipod,bipodTpl=cand.bipodTpl,side=cand.side,surfaceKind=cand.surfaceKind,
            edgeSide=cand.edgeSide or (cand.supportBox and cand.supportBox.edgeSide),top=cand.top,
            stance=cand.posture,raisedFrom=cand.raisedFrom,
        },false)
        if not built then return {state='off',reason=why} end
        params=built
        reachParams[cand]=params
    end
    local ly; if lookYawDeg~=nil then ly=tonumber(lookYawDeg) else ly=tonumber(cand.yaw) or 0.0 end
    local lp; if lookPitchDeg~=nil then lp=tonumber(lookPitchDeg) else lp=0.0 end
    local td; if turnDeg~=nil then td=tonumber(turnDeg) else td=0.0 end
    if not (ly and ly==ly and math.abs(ly)<math.huge and lp and lp==lp and math.abs(lp)<math.huge
            and td and td==td and math.abs(td)<math.huge) then
        return {state='wait'}
    end
    params.lookYawRad=wrapSignedRad(math.rad(ly))
    params.lookPitchRad=math.rad(lp)
    local out={turnDeg=td}
    params.reach=out
    TWZB.mountPose(p,gun,params)
    params.reach=nil
    return out
end

function M.weight(p)
    return (p and M.weights[p]) or 0.0
end

function M.reason(p)
    return p and M.reasons[p] or 'none'
end

function M.paramsOf(p)
    return p and M.lastParams[p] or nil
end

local function quickHasOwnGun(gun)
    if not gun then return false end
    if type(gun)=='userdata' then
        if R and R.key and R.key(gun) then return true end
        if R and R.visualKey and R.visualKey(gun) then return true end
        return isSpentTube(gun)
    end
    return true
end

function M.updatePlayer(p,gun,st,remote)
    if not p then return nil,'no_player' end
    if gun==nil and type(p.getPrimaryHandItem)=='function' then
        gun=p:getPrimaryHandItem()
    end
    if not quickHasOwnGun(gun) then
        if M.naturalArmed[p] then M.naturalOff(p) end
        local reason=gun and 'foreign_weapon' or 'no_weapon'
        if not remote and not (Options and Options.enabled and Options.enabled()) then reason='option_disabled' end
        M.reasons[p]=reason
        M.weights[p]=0.0
        M.lastParams[p]=nil
        if M.sent[p] then
            if TWZB and TWZB.mountPoseOff then TWZB.mountPoseOff(p) end
            M.sent[p]=nil
            M.count=math.max(0,M.count-1)
        end
        return nil,reason
    end
    M.syncNatural(p,gun,st,remote)
    local ok,params,reason=pcall(M.buildParams,p,gun,st,remote)
    if not ok then
        M.errors=M.errors+1
        M.lastError=tostring(params)
        M.reasons[p]='error:'..M.lastError
        M.weights[p]=0.0
        M.lastParams[p]=nil
        if M.sent[p] then
            if TWZB and TWZB.mountPoseOff then pcall(TWZB.mountPoseOff,p) end
            M.sent[p]=nil
            M.count=math.max(0,M.count-1)
        end
        return nil,M.reasons[p]
    end
    M.reasons[p]=reason
    if params and params.weight>1e-4 then
        M.weights[p]=params.weight
        M.lastParams[p]=params
        if TWZB and TWZB.mountPose then
            TWZB.mountPose(p,gun,params)
        end
        if not M.sent[p] then
            M.sent[p]=true
            M.count=M.count+1
        end
        return params,reason
    end
    M.weights[p]=0.0
    M.lastParams[p]=nil
    if M.sent[p] then
        if TWZB and TWZB.mountPoseOff then
            TWZB.mountPoseOff(p)
        end
        M.sent[p]=nil
        M.count=math.max(0,M.count-1)
    end
    if reason=='inactive' and not remote then armReach(p,gun) end
    return nil,reason
end

if Events and Events.OnEquipPrimary and Events.OnEquipPrimary.Add then
    Events.OnEquipPrimary.Add(function(p)
        if TWZB and TWZB.mountPose and p and instanceof and instanceof(p,'IsoPlayer') and p:isLocalPlayer() and not p:isDead() then
            M.updatePlayer(p)
        end
    end)
end

if Events and Events.OnTick and Events.OnTick.Add then
    local seen={}
    Events.OnTick.Add(function()
        if not (TWZB and TWZB.mountPose and type(getNumActivePlayers)=='function') then return end
        for k in pairs(seen) do seen[k]=nil end
        for i=0,getNumActivePlayers()-1 do
            local p=getSpecificPlayer(i)
            if p and not p:isDead() then
                seen[p]=true
                M.updatePlayer(p)
            end
        end
        -- Other players (the state reached client B, the pose and the unfolded bipod did not):
        -- the ones with a mount state, or still posed from one, get the same 3P pose and bipod model.
        if type(isClient)=='function' and isClient() and type(getOnlinePlayers)=='function' then
            local Mnt=rawget(_G,'TWMount')
            local list=getOnlinePlayers()
            local n=list and list:size() or 0
            for i=0,n-1 do
                local p=list:get(i)
                if p and not seen[p] and not (type(p.isLocalPlayer)=='function' and p:isLocalPlayer()) and not p:isDead() then
                    local st=nil
                    if Mnt and type(Mnt.state)=='function' then
                        local ok,s=pcall(Mnt.state,p)
                        if ok then st=s end
                    end
                    if (st and st.active~=false) or M.sent[p] then
                        seen[p]=true
                        M.updatePlayer(p,nil,st,true)
                    end
                end
            end
        end
        if M.count>0 then
            for p in pairs(M.sent) do
                if not seen[p] then
                    TWZB.mountPoseOff(p)
                    M.sent[p]=nil
                    M.weights[p]=nil
                    M.lastParams[p]=nil
                    M.count=math.max(0,M.count-1)
                end
            end
        end
        if naturalCount>0 then
            for p in pairs(M.naturalArmed) do
                if not seen[p] then M.naturalOff(p) end
            end
        end
    end)
end

return M
