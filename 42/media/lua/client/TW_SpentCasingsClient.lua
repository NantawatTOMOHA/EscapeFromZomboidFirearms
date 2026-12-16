-- Client spent-casing sampling, zero-delay local prediction, surface-aware throttled audio,
-- native Java motion/render wiring, cluster tracking, and SP floor-cluster unpacking.
local M=require('TW/SpentCasings')
local C=require('TW/Core')
local R=require('TW/Runtime')
local ports=require('TW/Data/SpentCasings')
local chambersData=require('TW/Data/CartridgeNodes')
local chambers=chambersData and chambersData.weapons or {}
local okOpt,CasingOptions=pcall(require,'TW_CasingOptions')
if not okOpt then CasingOptions=nil end

-- Pre-allocated scratch buffers for zero-GC live weapon frame sampling.
local frameOut={}
local dirTmp={0,0,0}
local vecTmp={0,0,0}

local function transformVec3(m,v,out)
    out[1]=m[1][1]*v[1]+m[1][2]*v[2]+m[1][3]*v[3]
    out[2]=m[2][1]*v[1]+m[2][2]*v[2]+m[2][3]*v[3]
    out[3]=m[3][1]*v[1]+m[3][2]*v[2]+m[3][3]*v[3]
    return out
end

local function resolveLocalPortAndDir(key,ubTpl,gun,index)
    local ref=key and C.referenceKey(key) or nil
    local prof=M.profile(key,ubTpl)
    local dir=prof and prof.dir or {-0.88,-0.16,0.45}
    local mode=prof and prof.mode or 'port'
    local point=nil
    local fromChamber=(mode=='chamber' or mode=='breakopen')

    if TWLaunchers and TWLaunchers.isUnderbarrel and TWLaunchers.isUnderbarrel(gun) then
        local tree=R.viewTree and R.viewTree(gun)
        if tree and key then
            for path,tpl in pairs(tree) do
                if ports.mounted and ports.mounted[tpl] then
                    local frame=C.placement(key,tree,path)
                    if frame then
                        point=C.transformPoint(frame,ports.mounted[tpl])
                        local mProf=ports.mountedProfiles and ports.mountedProfiles[tpl]
                        local md=mProf and mProf.dir or dir
                        dir=transformVec3(frame,md,vecTmp)
                        fromChamber=false
                    end
                    break
                end
            end
        end
    else
        if fromChamber then
            local row=ref and chambers[ref]
            if row and #row>0 then
                local node=row[1+((index or 1)-1)%#row]
                point={node[4],node[8],node[12]}
            end
        end
        if not point then
            point=(key and ports.ports and ports.ports[key]) or (ref and ports.ports and ports.ports[ref])
            if not point and ref then
                local row=chambers[ref]
                if row and #row>0 then
                    local node=row[1+((index or 1)-1)%#row]
                    point={node[4],node[8],node[12]}
                    fromChamber=true
                end
            end
        end
    end
    return point,dir,fromChamber
end

-- Sample full 3D world port position, normalized world ejection vector, and actor velocity.
function M.sampleFrame(player,gun,key,ubTpl,index)
    local zb=rawget(_G,'TWZB')
    if not zb or not gun or not player or player:getPrimaryHandItem()~=gun then return nil end
    local visualKey=R.visualKey and R.visualKey(gun) or key
    if not visualKey then return nil end
    local point,dir,fromChamber=resolveLocalPortAndDir(visualKey,ubTpl,gun,index)
    if not point then return nil end
    local lp=C.toRender(visualKey,point)
    local ld=C.toRender(visualKey,dir)
    if zb.casingFrame then
        local ok=zb.casingFrame(player,gun,lp[1],lp[2],lp[3],ld[1],ld[2],ld[3],fromChamber==true,frameOut)
        if ok and M.validOriginRelative(player,frameOut[1],frameOut[2],frameOut[3]) then return frameOut end
    end
    if zb.casingOrigin then
        local pt=zb.casingOrigin(player,gun,lp[1],lp[2],lp[3],fromChamber==true)
        if pt and M.validOriginRelative(player,pt[1],pt[2],pt[3]) then
            local fdir=player:getForwardDirection()
            local ux,uy,uz=M.weaponDirToWorld(dir[1],dir[2],dir[3],fdir:getX(),fdir:getY())
            frameOut[1],frameOut[2],frameOut[3]=pt[1],pt[2],pt[3]
            frameOut[4],frameOut[5],frameOut[6]=ux,uy,uz
            frameOut[7],frameOut[8]=0,0
            frameOut[9],frameOut[10],frameOut[11]=fdir:getX(),fdir:getY(),0
            return frameOut
        end
    end
    return nil
end

function M.modelOrigin(player,gun,index)
    local frame=M.sampleFrame(player,gun,nil,nil,index)
    if frame then return {frame[1],frame[2],frame[3]} end
    return nil
end

-- Zero-delay MP local prediction ring (prevents double-spawning when server echoes the same seed).
local PRED_CAP=32
local predSeeds={}
local predTimes={}
local predCursor=0

local function recordPredictedSeed(seed,now)
    predCursor=(predCursor%PRED_CAP)+1
    predSeeds[predCursor]=seed
    predTimes[predCursor]=now
end

function M.wasPredictedSeed(seed,now)
    if not seed then return false end
    if M.hasActiveSeed(seed) then return true end
    local t=now or (getTimestampMs and getTimestampMs() or 0)
    for i=1,PRED_CAP do
        if predSeeds[i]==seed and predTimes[i] and (t-predTimes[i])<=1500 then
            predSeeds[i]=nil
            predTimes[i]=nil
            return true
        end
    end
    return false
end

local samples=setmetatable({},{__mode='k'})
local pushing=setmetatable({},{__mode='k'})

function M.rememberOrigin(player,gun,index,cal,key,manual,sound,ubTpl)
    if not player or not player:isLocalPlayer() then return nil end
    local vehicle=player.getVehicle and player:getVehicle()
    if vehicle and not M.vehicleWindowOpen(vehicle,player) then return nil end
    local itemKey=key or (C.data and C.data.byType and C.data.byType[gun:getFullType()])
    local px,py,pz=player:getX(),player:getY(),player:getZ()
    local wx,wy,wz,ux,uy,uz,avx,avy
    local frame=M.sampleFrame(player,gun,itemKey,ubTpl,index)
    if frame then
        wx,wy,wz=frame[1],frame[2],frame[3]
        ux,uy,uz=frame[4],frame[5],frame[6]
        avx,avy=frame[7] or 0,frame[8] or 0
    else
        wx,wy,wz,ux,uy,uz=M.fallbackHandOrigin(player,itemKey,ubTpl,manual)
        avx,avy=0,0
    end
    M.sequence=(M.sequence or 0)+1
    local seed=M.makeSeed(gun:getID(),M.sequence)
    local sample={
        gun=gun:getID(),
        dx=wx-px,dy=wy-py,dz=wz-pz,
        ux=ux,uy=uy,uz=uz,
        avx=avx,avy=avy,
        seq=M.sequence,seed=seed,
    }
    if itemKey and (not ports.ports or not ports.ports[itemKey]) then
        sample.slot=1+((index or 1)-1)%math.max(1,gun.getMaxAmmo and gun:getMaxAmmo() or 1)
    end
    sendClientCommand(player,'TWSpentCasings','sample',sample)

    local now=getTimestampMs and getTimestampMs() or 0
    if not pushing[player] then
        local queue=samples[player] or {}
        while queue[1] and (queue[1].at<now-500 or #queue>=32) do table.remove(queue,1) end
        sample.at=now
        queue[#queue+1]=sample
        samples[player]=queue
    end

    -- Start zero-delay local predicted flight in MP immediately; server echoes seed to reconcile.
    if isClient() and cal and M.enabled() and M.physicsEnabled~=false and (cal~='40x46' or manual) then
        local sq=player.getCurrentSquare and player:getCurrentSquare()
        local level=sq and sq:getZ() or math.floor(pz)
        if M.clearOrigin({x=px,y=py,level=level},wx,wy) then
            local launch=M.computeLaunch(cal,itemKey,ubTpl,manual,ux,uy,uz,avx,avy,seed)
            recordPredictedSeed(seed,now)
            M.start({
                cal=cal,key=itemKey,ubTpl=ubTpl,manual=manual==true,
                x=wx,y=wy,z=wz,level=level,
                gun=gun:getID(),chamber=index or 1,
                vx=launch.vx,vy=launch.vy,vz=launch.vz,
                yaw=launch.yaw,pitch=launch.pitch,roll=launch.roll,
                wyaw=launch.wyaw,wpitch=launch.wpitch,wroll=launch.wroll,
                angle=launch.angle,spin=launch.spin,
                seed=seed,sound=sound,
            })
        end
    end
    return sample
end

-- Client polyphony throttle & cooldown ring (zero-alloc fixed slots).
local VOICE_CAP=12
local voiceAt={}
local voiceX={}
local voiceY={}
local voiceCursor=0
local pitchStep=0

function M.resetAudioThrottle()
    for i=1,VOICE_CAP do
        voiceAt[i]=nil;voiceX[i]=nil;voiceY[i]=nil
    end
    voiceCursor=0
end

local function allowVoice(x,y,lite,now)
    local cooldown=lite and 100 or 35
    local maxNear=lite and 3 or 6
    local nearWindow=450
    local nearCount=0
    for i=1,VOICE_CAP do
        local t=voiceAt[i]
        if t then
            local age=now-t
            if age<nearWindow then
                local dx=x-voiceX[i]
                local dy=y-voiceY[i]
                if dx*dx+dy*dy<=9 then
                    if age<cooldown then return false end
                    nearCount=nearCount+1
                    if nearCount>=maxNear then return false end
                end
            end
        end
    end
    voiceCursor=(voiceCursor%VOICE_CAP)+1
    voiceAt[voiceCursor]=now
    voiceX[voiceCursor]=x
    voiceY[voiceCursor]=y
    return true
end

function M.playCasingSound(x,y,z,cal,surfaceId,intensity,kind,fallbackSound)
    local lite=M.liteMode==true
    local k=kind or 0
    -- Primary surface clips are already compound multi-bounce recordings; skip secondary floor bounces.
    if k==1 then return 0 end
    if k==2 and lite then return 0 end
    local soundName=M.surfaceSound(cal,surfaceId,fallbackSound)
    if not soundName then return 0 end
    local now=getTimestampMs and getTimestampMs() or 0
    if not allowVoice(x,y,lite,now) then return 0 end

    local world=getWorld and getWorld()
    local emitter=world and world.getFreeEmitter and world:getFreeEmitter(x,y,z)
    if not emitter then return 0 end
    local cell=getCell and getCell()
    local sq=cell and cell:getGridSquare(math.floor(x),math.floor(y),math.floor(z))
    local handle=emitter:playSoundImpl(soundName,sq)
    if handle and handle~=0 then
        local vol=math.max(0.20,math.min(1.0,(tonumber(intensity) or 0.72)*(k==2 and 0.35 or 1.0)))
        if surfaceId==5 then vol=vol*0.30 end
        if emitter.setVolume then emitter:setVolume(handle,vol) end
        if emitter.setPitch then
            pitchStep=(pitchStep+1)%11
            local pitch=0.94+pitchStep*0.012
            emitter:setPitch(handle,pitch)
        end
    end
    return handle or 0
end

-- Bridge both native Java sound events and pure Lua physics fallback impacts to one audio pipeline.
function M.onSoundEvent(x,y,z,cal,surfaceId,intensity,kind)
    return M.playCasingSound(x,y,z,cal,surfaceId,intensity,kind,nil)
end

function M.impact(s,damp,surfaceId,intensity,kind)
    local sid=surfaceId
    if sid==nil then
        sid=damp and 3 or 0
    end
    return M.playCasingSound(s.x,s.y,s.z,s.cal,sid,intensity or (damp and 0.35 or 0.75),kind or 0,s.sound)
end

function M.removeVisual(s)
    if s.object then
        if s.direct and TWCasingRender and TWCasingRender.forget then TWCasingRender.forget(s.object)
        elseif TWGroundItemsNative and TWGroundItemsNative.removeGrenadeVisual then
            TWGroundItemsNative.removeGrenadeVisual(s.object,s.drawSquare)
        end
        if s.item and s.item.setWorldItem then s.item:setWorldItem(nil) end
        s.object=nil;s.drawSquare=nil;s.direct=nil
    end
end

function M.viewMode()
    return TWZB and TWZB.vpState and TWZB.vpState()~=0 or false
end

-- Pure Lua fallback visual path (used only when native Java TWCasingMotion/TWCasingRender is absent).
function M.visual(s,vp)
    if vp==nil then vp=M.viewMode() end
    s.vp=vp
    local x,y,z=s.x,s.y,s.z
    if s.viewOffset then
        local weight=math.max(0,1-s.age/0.14)
        if s.hits>0 then weight=0 end
        x=x+weight*s.viewOffset[1];y=y+weight*s.viewOffset[2];z=z+weight*s.viewOffset[3]
        if weight==0 then s.viewOffset=nil end
    end
    s.viewX,s.viewY,s.viewZ=x,y,z
    s.viewSq=s.sq
    if s.viewOffset and (math.floor(x)~=s.tx or math.floor(y)~=s.ty) then
        s.viewSq=getCell():getGridSquare(math.floor(x),math.floor(y),s.level) or s.sq
    end
    if not s.item then s.item=instanceItem('EscapeFromZomboidFirearms.Case_'..s.cal) end
    if s.item then
        if s.item.setWorldXRotation then s.item:setWorldXRotation(s.pitch or 0) end
        if s.item.setWorldYRotation then s.item:setWorldYRotation(s.roll or 0) end
        if s.item.setWorldZRotation then s.item:setWorldZRotation(s.angle or 0) end
    end
end

-- Isometric rendering hook: delegates to zero-GC Java CasingRender (active + satellites) when present.
Events.RenderOpaqueObjectsInWorld.Add(function()
    local render=rawget(_G,'TWCasingRender')
    if render and render.drawIso then
        if not render.hasIsoWork or render.hasIsoWork() then
            render.drawIso()
        end
        return
    end
    if #M.flights==0 then return end
    if TWZB and TWZB.vpState and TWZB.vpState()~=0 then return end
    for i=1,#M.flights do
        local s=M.flights[i]
        if s.item then Render3DItem(s.item,s.viewSq,s.viewX,s.viewY,s.viewZ,s.angle or 0) end
    end
end)

local function registerNativeCalibres()
    local motion=rawget(_G,'TWCasingMotion')
    if not motion or not motion.registerCaliber then return end
    local map=ports.calibres or ports.power or {}
    for cal in pairs(map) do
        local rad,lenM,taper=M.dimensions(cal)
        motion.registerCaliber(cal,rad,lenM,taper)
    end
end

local readyAcked,readyRetryAt,readyRetries=false,0,0
local READY_RETRY_DELAY_MS,READY_MAX_RETRIES=4000,2

local function sendReady(player)
    if isClient() and player then
        sendClientCommand(player,'TWSpentCasings','ready',{protocol=2,lite=M.liteMode==true})
    end
end

local function scheduleReadyRetry()
    if not isClient() or readyAcked then return end
    readyRetries=0
    readyRetryAt=(getTimestampMs and getTimestampMs() or 0)+READY_RETRY_DELAY_MS
end

local function applyDetailMode(lite,phys)
    M.liteMode=lite==true
    if phys~=nil then M.physicsEnabled=phys==true end
    local motion=rawget(_G,'TWCasingMotion')
    if motion and motion.configure then motion.configure(M.liteMode,M.physicsEnabled~=false) end
    local render=rawget(_G,'TWCasingRender')
    if render and render.configure then render.configure(M.liteMode) end
    if M.physicsEnabled==false and M.flushActiveFlights then
        M.flushActiveFlights()
    end
    if isClient() then
        local num=getNumActivePlayers and getNumActivePlayers() or 0
        for i=0,num-1 do sendReady(getSpecificPlayer(i)) end
    end
end

if CasingOptions and CasingOptions.onChanged then
    CasingOptions.onChanged(applyDetailMode)
end

-- Track pre-existing clustered casings when squares stream in (O(1) fast-exit for empty squares).
local function onLoadSquare(sq)
    local render=rawget(_G,'TWCasingRender')
    if not render or not render.trackCluster or not sq or not sq.getWorldObjects then return end
    local wos=sq:getWorldObjects()
    local n=wos and wos.size and wos:size() or 0
    if n==0 then return end
    for i=0,n-1 do
        local wobj=wos:get(i)
        local item=wobj and wobj.getItem and wobj:getItem()
        if item and item.getFullType and M.isCaseType(item:getFullType()) then
            if not item.hasModData or item:hasModData() then
                local md=item.getModData and item:getModData()
                if md and tonumber(md.TWCount) and tonumber(md.TWCount)>1 then
                    render.trackCluster(wobj)
                end
            end
        end
    end
end
if Events.LoadGridsquare then Events.LoadGridsquare.Add(onLoadSquare) end

-- Authoritative MP cluster updates streamed from server when floor casings consolidate.
local pendingClusters={}
local MAX_PENDING_CLUSTERS=16
local PENDING_CLUSTER_TTL_MS=1500

local function applyClusterSync(args)
    if type(args)~='table' or not args.cal or type(args.x)~='number' or type(args.y)~='number' or type(args.z)~='number' then
        return true
    end
    local count=math.floor(tonumber(args.count) or 0)
    if count<2 then return true end
    local cell=getCell and getCell()
    local sq=cell and cell:getGridSquare(math.floor(args.x),math.floor(args.y),math.floor(args.z))
    if not sq or not sq.getWorldObjects then return false end
    local wos=sq:getWorldObjects()
    local n=wos and wos.size and wos:size() or 0
    if n==0 then return false end
    local full='EscapeFromZomboidFirearms.Case_'..tostring(args.cal)
    local targetId=tonumber(args.id)
    local targetObj=nil
    local bestDistSq=1e9
    local wx=tonumber(args.wx)
    local wy=tonumber(args.wy)
    for i=0,n-1 do
        local wobj=wos:get(i)
        local item=wobj and wobj.getItem and wobj:getItem()
        if item and item.getFullType and item:getFullType()==full then
            if targetId and targetId~=0 and item.getID and item:getID()==targetId then
                targetObj=wobj
                break
            end
            if wx and wy then
                local ox=(wobj.getWorldPosX and wobj:getWorldPosX()) or (args.x+((wobj.getOffX and wobj:getOffX()) or 0.5))
                local oy=(wobj.getWorldPosY and wobj:getWorldPosY()) or (args.y+((wobj.getOffY and wobj:getOffY()) or 0.5))
                local dx,dy=ox-wx,oy-wy
                local d2=dx*dx+dy*dy
                if d2<bestDistSq then bestDistSq=d2;targetObj=wobj end
            elseif not targetObj then
                targetObj=wobj
            end
        end
    end
    if not targetObj then return false end
    local item=targetObj:getItem()
    local md=item:getModData()
    local cur=tonumber(md.TWCount) or 1
    if count>=cur then
        md.TWCount=count
        if type(args.seed)=='number' and args.seed==args.seed and args.seed~=0 then
            md.TWSeed=math.floor(args.seed)
        end
        if M.applyClusterDisplay then M.applyClusterDisplay(item,args.cal,count) end
    end
    local render=rawget(_G,'TWCasingRender')
    if render and render.trackCluster then pcall(render.trackCluster,targetObj) end
    local motion=rawget(_G,'TWCasingMotion')
    if motion and motion.notifyClusterUpdated then
        local ax=(targetObj.getWorldPosX and targetObj:getWorldPosX()) or wx or (args.x+0.5)
        local ay=(targetObj.getWorldPosY and targetObj:getWorldPosY()) or wy or (args.y+0.5)
        local az=(targetObj.getWorldPosZ and targetObj:getWorldPosZ()) or tonumber(args.wz) or args.z
        pcall(motion.notifyClusterUpdated,ax,ay,az,args.cal)
    end
    return true
end
M.applyClusterSync=applyClusterSync

local function queueClusterSync(args)
    if applyClusterSync(args) then return end
    local now=getTimestampMs and getTimestampMs() or 0
    if #pendingClusters>=MAX_PENDING_CLUSTERS then table.remove(pendingClusters,1) end
    pendingClusters[#pendingClusters+1]={args=args,untilMs=now+PENDING_CLUSTER_TTL_MS}
end

-- Periodic lightweight cluster refresh when the player moves across tiles or after MP remote settles.
local clusterTick,lastClusterX,lastClusterY,lastClusterZ=0,nil,nil,nil
local remoteSweepDue,remoteSweepX,remoteSweepY,remoteSweepZ=0,0,0,0

function M.onRemoteSettle(sx,sy,sz)
    remoteSweepX=math.floor(sx)
    remoteSweepY=math.floor(sy)
    remoteSweepZ=math.floor(sz)
    remoteSweepDue=(getTimestampMs and getTimestampMs() or 0)+300
end

local function sweepLocalClusters(cell,render,cx,cy,cz)
    for dy=-1,1 do
        for dx=-1,1 do
            local sq=cell:getGridSquare(cx+dx,cy+dy,cz)
            if sq then onLoadSquare(sq) end
        end
    end
end

Events.OnTick.Add(function()
    if readyRetryAt>0 then
        if readyAcked or not isClient() then
            readyRetryAt=0
        else
            local now=getTimestampMs and getTimestampMs() or 0
            if now>=readyRetryAt then
                readyRetries=readyRetries+1
                local num=getNumActivePlayers and getNumActivePlayers() or 0
                for i=0,num-1 do sendReady(getSpecificPlayer and getSpecificPlayer(i)) end
                if readyRetries>=READY_MAX_RETRIES then
                    readyRetryAt=0
                else
                    readyRetryAt=now+READY_RETRY_DELAY_MS
                end
            end
        end
    end
    if #pendingClusters>0 then
        local now=getTimestampMs and getTimestampMs() or 0
        local i=1
        while i<=#pendingClusters do
            local row=pendingClusters[i]
            if applyClusterSync(row.args) or now>=row.untilMs then
                table.remove(pendingClusters,i)
            else
                i=i+1
            end
        end
    end
    local render=rawget(_G,'TWCasingRender')
    if not render then return end
    if remoteSweepDue>0 then
        local now=getTimestampMs and getTimestampMs() or 0
        if now>=remoteSweepDue then
            remoteSweepDue=0
            local cell=getCell and getCell()
            if cell then sweepLocalClusters(cell,render,remoteSweepX,remoteSweepY,remoteSweepZ) end
        end
    end
    if not render.refreshClusters then return end
    clusterTick=clusterTick+1
    if clusterTick<60 then return end
    clusterTick=0
    local player=getSpecificPlayer and getSpecificPlayer(0)
    local sq=player and player.getCurrentSquare and player:getCurrentSquare()
    if not sq then return end
    local x,y,z=sq:getX(),sq:getY(),sq:getZ()
    if lastClusterX and math.abs(x-lastClusterX)<4 and math.abs(y-lastClusterY)<4 and z==lastClusterZ then
        return
    end
    lastClusterX,lastClusterY,lastClusterZ=x,y,z
    render.refreshClusters(sq)
end)

-- SP floor cluster unpack hooks (MP server unpacks authoritatively in ServerCasingUnpack.java).
local unpackInstalled=false
function M.installUnpackHooks()
    if unpackInstalled then return end
    pcall(require,'TimedActions/ISGrabItemAction')
    pcall(require,'TimedActions/ISTransferAction')
    local grab=rawget(_G,'ISGrabItemAction')
    if grab and type(grab.transferItem)=='function' and not grab.twCasingUnpackHooked then
        grab.twCasingUnpackHooked=true
        local origGrab=grab.transferItem
        grab.transferItem=function(self,item,...)
            local wobj=self and self.item
            local invItem=wobj and wobj.getItem and wobj:getItem()
            local dest=self and self.destContainer
            local res=origGrab(self,item,...)
            if not isClient() and invItem and dest then
                M.unpackCluster(invItem,dest)
            end
            return res
        end
    end
    local xfer=rawget(_G,'ISTransferAction')
    if xfer and type(xfer.transferItem)=='function' and not xfer.twCasingUnpackHooked then
        xfer.twCasingUnpackHooked=true
        local origXfer=xfer.transferItem
        xfer.transferItem=function(self,character,item,srcContainer,destContainer,dropSquare,...)
            local fromFloor=srcContainer and srcContainer.getType and srcContainer:getType()=='floor'
            local toFloor=destContainer and destContainer.getType and destContainer:getType()=='floor'
            local res=origXfer(self,character,item,srcContainer,destContainer,dropSquare,...)
            if not isClient() and fromFloor and not toFloor and destContainer then
                M.unpackCluster(res or item,destContainer)
            end
            return res
        end
    end
    unpackInstalled=true
end
Events.OnGameBoot.Add(M.installUnpackHooks)

local function handleRemoteEject(args)
    if not args then return end
    if M.physicsEnabled==false then
        if args.x and args.y and args.cal then
            local cell=getCell and getCell()
            local level=math.max(-32,math.min(31,math.floor(tonumber(args.level) or tonumber(args.z) or 0)))
            local sq=cell and cell:getGridSquare(math.floor(args.x),math.floor(args.y),level)
            local surfId=sq and M.surfaceOf and M.surfaceOf(sq) or 0
            M.playCasingSound(args.x,args.y,args.z or level,args.cal,surfId,0.68,0,args.sound)
            M.onRemoteSettle(args.x,args.y,args.z or level)
        end
        return
    end
    local player=args.shooter and getPlayerByOnlineID and getPlayerByOnlineID(args.shooter)
    if not args.floorOnly and player and player:isLocalPlayer() and args.seed and M.wasPredictedSeed(args.seed) then
        return
    end
    local gun=player and player:getPrimaryHandItem()
    local pt=not args.floorOnly and gun and gun:getID()==args.gun and M.modelOrigin(player,gun,args.chamber) or nil
    M.start(args,pt)
end

Events.OnCreatePlayer.Add(function(_,player)
    sendReady(player)
    scheduleReadyRetry()
end)
if Events.OnDisconnect then
    Events.OnDisconnect.Add(function()
        samples={};pushing={};M.sequence=0
        readyAcked,readyRetryAt,readyRetries=false,0,0
        for i=1,PRED_CAP do predSeeds[i]=nil;predTimes[i]=nil end
        M.resetAudioThrottle()
        lastClusterX,lastClusterY,lastClusterZ=nil,nil,nil
        remoteSweepDue=0
        pendingClusters={}
    end)
end

Events.OnGameStart.Add(function()
    M.installUnpackHooks()
    pendingClusters={}
    readyAcked,readyRetryAt,readyRetries=false,0,0
    local render=rawget(_G,'TWCasingRender')
    local motion=rawget(_G,'TWCasingMotion')
    if render and render.reset then render.reset() end
    if motion and motion.clear then motion.clear() end
    registerNativeCalibres()
    M.liteMode=CasingOptions and CasingOptions.isLite and CasingOptions.isLite()==true or false
    M.physicsEnabled=(not CasingOptions or not CasingOptions.physicsEnabled or CasingOptions.physicsEnabled()==true)
    if motion and motion.configure then motion.configure(M.liteMode,M.physicsEnabled) end
    if render and render.configure then render.configure(M.liteMode) end
    M.nativeMotion=motion and motion.spawn and (not Viewpoint or (render and render.airAvailable and render.airAvailable())) and motion or nil
    if isClient() then
        for i=0,getNumActivePlayers()-1 do sendReady(getSpecificPlayer(i)) end
        scheduleReadyRetry()
    end
    local player=getSpecificPlayer and getSpecificPlayer(0)
    local sq=player and player.getCurrentSquare and player:getCurrentSquare()
    if sq and render and render.refreshClusters then
        lastClusterX,lastClusterY,lastClusterZ=sq:getX(),sq:getY(),sq:getZ()
        render.refreshClusters(sq)
    end
end)

Events.OnServerCommand.Add(function(module,command,args)
    if module~='TWSpentCasings' then return end
    if command=='eject' then handleRemoteEject(args);return end
    if command=='batch' then
        for _,row in ipairs(args.items or {}) do handleRemoteEject(row) end
        return
    end
    if command=='cluster' then queueClusterSync(args);return end
    local player=args and args.shooter and getPlayerByOnlineID(args.shooter)
    if command=='hello' then
        if player and player:isLocalPlayer() then
            sendReady(player)
        elseif (not args or not args.shooter) and isClient() then
            local num=getNumActivePlayers and getNumActivePlayers() or 0
            for i=0,num-1 do sendReady(getSpecificPlayer and getSpecificPlayer(i)) end
        end
        return
    end
    if command=='ready' and player and player:isLocalPlayer() then
        readyAcked=true;readyRetryAt=0
        pushing[player]=true;samples[player]=nil
    elseif command=='origin' and player and player:isLocalPlayer() then
        if args.fresh and not pushing[player] then sendReady(player) end
        local reply={id=args.id}
        local queue=samples[player] or {}
        local now=getTimestampMs()
        while queue[1] and queue[1].at<now-500 do table.remove(queue,1) end
        local shot
        for i,row in ipairs(queue) do
            if not args.fresh and row.gun==args.gun then shot=table.remove(queue,i);break end
        end
        if shot then
            reply.dx,reply.dy,reply.dz=shot.dx,shot.dy,shot.dz
            reply.ux,reply.uy,reply.uz=shot.ux,shot.uy,shot.uz
            reply.avx,reply.avy=shot.avx,shot.avy
            reply.seq,reply.seed=shot.seq,shot.seed
        else
            -- Prevent an active deferred manual eject from firing a duplicate local prediction
            -- once the server falls back to an explicit origin request.
            if M.consumePendingForGun then M.consumePendingForGun(player,args.gun) end
            local gun=player:getPrimaryHandItem()
            local frame=gun and gun:getID()==args.gun and M.sampleFrame(player,gun,nil,nil,args.chamber)
            if frame then
                reply.dx=frame[1]-player:getX()
                reply.dy=frame[2]-player:getY()
                reply.dz=frame[3]-player:getZ()
                reply.ux,reply.uy,reply.uz=frame[4],frame[5],frame[6]
                reply.avx,reply.avy=frame[7] or 0,frame[8] or 0
            elseif gun and gun:getID()==args.gun then
                local _,gKey,gUb=M.calibre(gun)
                local _,_,_,ux,uy,uz,dx,dy,dz=M.fallbackHandOrigin(player,gKey,gUb,true)
                reply.dx,reply.dy,reply.dz=dx,dy,dz
                reply.ux,reply.uy,reply.uz=ux,uy,uz
                reply.avx,reply.avy=0,0
            end
        end
        sendClientCommand(player,'TWSpentCasings','origin',reply)
    end
end)

return M
