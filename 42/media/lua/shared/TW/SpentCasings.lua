-- Shared spent-casing physics, launch profiles, deterministic PRNG, and floor cluster management.
-- Runs native TWCasingMotion on clients when available, and mirrors the same 120 Hz cylinder physics
-- in pure Lua for dedicated servers and non-Java runtimes.
local D=require('TW/Data')
local source=require('TW/Data/SpentCasings')
local launchers=require('TW/Data/Launchers')

local M={
    flights={},
    physicsEnabled=true,
    groundCapEvictions=0,
    clusterMerges=0,
    clusterSpawns=0,
    clusterUnpacks=0,
}

local calibreByRound,underbarrels,underbarrelTpl={},{},{}
for key,row in pairs(D.ammo and D.ammo.calibres or {}) do
    for _,round in ipairs(row.rounds or {}) do calibreByRound[round.type]=key end
    for _,alias in ipairs(row.aliases or {}) do calibreByRound[alias]=key end
end
for _,row in ipairs(launchers and launchers.underbarrels or {}) do
    underbarrels[row.weapon]=row.ammoKey
    local tpl=string.match(row.attachment or '','%.P_(%x+)$')
    if tpl then underbarrelTpl[row.weapon]=tpl end
end

local CASE_PREFIX='EscapeFromZomboidFirearms.Case_'
local DT=1/120
local LEVEL=2.44949
local GRAVITY=9.81/2.825
local K={
    METRES_PER_TILE=2.825/LEVEL,
    G_TILES=GRAVITY*LEVEL,
    AIR_DRAG=1.0-0.18*DT,
    ROLL_STOP_SPEED=0.04,
    MAX_AGE=3.5,
    MAX_CLUSTER=20,
    MERGE_NORMAL=0.35,
    MERGE_CROWDED=0.65,
    MOD32=4294967296,
    MASK31=2147483648,
    MAX_SEED=2147483647,
    DEFAULT_RNG=2654435769, -- 0x9E3779B9
}

M.DT=DT
M.LEVEL=LEVEL
M.GRAVITY=GRAVITY
M.MAX_CLUSTER=K.MAX_CLUSTER

-- Surface IDs aligned 1:1 with TWCasingMotion (0..5): {restitution, slideFriction, rollFriction, name}.
local SURFACES={
    [0]={e=0.42,muSlide=0.30,muRoll=0.05,name='Concrete'},
    [1]={e=0.44,muSlide=0.26,muRoll=0.04,name='Metal'},
    [2]={e=0.30,muSlide=0.34,muRoll=0.07,name='Wood'},
    [3]={e=0.12,muSlide=0.80,muRoll=0.35,name='Soil'},
    [4]={e=0.14,muSlide=0.72,muRoll=0.25,name='Plastic'},
    [5]={e=0.05,muSlide=0.92,muRoll=0.60,name='Water'},
}
local MATERIAL_TO_SURFACE={
    Concrete=0,Ceramic=0,Gravel=0,Tile=0,Stone=0,Asphalt=0,
    Metal=1,MetalGrate=1,Iron=1,
    Wood=2,WoodFloor=2,Planks=2,
    Grass=3,Dirt=3,Sand=3,Snow=3,Mud=3,
    Carpet=4,Fabric=4,Plastic=4,Linoleum=4,
    Water=5,
}
M.SURFACES=SURFACES

local function clamp(v,lo,hi)
    if v<lo then return lo end
    if v>hi then return hi end
    return v
end

local function wrap360(deg)
    local r=deg%360
    if r<0 then r=r+360 end
    return r
end

-- Pure Lua 5.1 / Kahlua2 exact 32-bit xorshift matching Java CasingMotion bit-for-bit.
local XOR4={}
for a=0,15 do
    local row={}
    for b=0,15 do
        local r,p,x,y=0,1,a,b
        for _=1,4 do
            local bx,by=x%2,y%2
            if bx~=by then r=r+p end
            x=(x-bx)/2;y=(y-by)/2;p=p*2
        end
        row[b]=r
    end
    XOR4[a]=row
end

local function xor32(a,b)
    a=a%K.MOD32;b=b%K.MOD32
    local r,p=0,1
    for _=1,8 do
        local na,nb=a%16,b%16
        r=r+XOR4[na][nb]*p
        a=(a-na)/16;b=(b-nb)/16;p=p*16
    end
    return r
end

function M.nextSeed(seed)
    local s=math.floor(tonumber(seed) or 0)%K.MOD32
    if s==0 then s=K.DEFAULT_RNG end
    s=xor32(s,(s*8192)%K.MOD32)
    s=xor32(s,math.floor(s/131072))
    s=xor32(s,(s*32)%K.MOD32)
    return s
end

function M.rand01(seed)
    return (seed%K.MASK31)/K.MASK31
end

local seedCounter=1337
function M.makeSeed(gunId,seq)
    seedCounter=seedCounter+1
    local raw
    if ZombRand then
        raw=ZombRand(1,K.MAX_SEED)
    else
        raw=M.nextSeed(seedCounter*2654435761+(tonumber(gunId) or 0)*97+(tonumber(seq) or 0)*31)%K.MAX_SEED
    end
    local s=math.floor(tonumber(raw) or 1)%K.MAX_SEED
    return s>=1 and s or 1
end

local function clampTileOffset(v)
    if v<0.001 then return 0.001 end
    if v>0.999 then return 0.999 end
    return v
end
M.clampTileOffset=clampTileOffset

function M.enabled()
    local vars=SandboxVars and SandboxVars.EscapeFromZomboidFirearms
    return not vars or vars.SpentCasings~=false
end

function M.groupingEnabled()
    local vars=SandboxVars and SandboxVars.EscapeFromZomboidFirearms
    return not vars or vars.SpentCasingsGrouping~=false
end

function M.maxGround()
    local vars=SandboxVars and SandboxVars.EscapeFromZomboidFirearms
    local v=tonumber(vars and vars.SpentCasingsMaxGround)
    if not v or v~=v then return 300 end
    v=math.floor(v)
    if v<20 then return 20 end
    if v>1000 then return 1000 end
    return v
end

function M.isCaseType(fullType)
    return type(fullType)=='string' and string.sub(fullType,1,#CASE_PREFIX)==CASE_PREFIX
end

function M.calibre(gun)
    if not gun or not gun.getFullType then return end
    local full=gun:getFullType()
    local key=D.byType and D.byType[full]
    local base=key and D.weapons[key] and D.weapons[key].ammoKey or underbarrels[full]
    if not base or not source.power or not source.power[base] then return end
    local ammo=gun.getAmmoType and gun:getAmmoType()
    local cal=ammo and ammo.getItemKey and calibreByRound[ammo:getItemKey()] or base
    if source.power[cal] then return cal,key,underbarrelTpl[full] end
end

local DEFAULT_PROFILE={
    mode='port',side='right',dir={-0.88,-0.16,0.45},
    speed=2.25,manualSpeed=1.05,spreadDeg=14,
    upMin=0.04,upMax=0.18,spinMin=420,spinMax=1080,
}

function M.profile(key,ubTpl)
    if ubTpl and source.mountedProfiles and source.mountedProfiles[ubTpl] then
        return source.mountedProfiles[ubTpl]
    end
    if key and source.weapons then
        local row=source.weapons[key]
        if row then return row end
        local ref=D.weapons and D.weapons[key] and D.weapons[key].reference
        if ref and source.weapons[ref] then return source.weapons[ref] end
    end
    if key=='P90' or key=='P90DRAGON' or key=='RPD' or key=='RPDN' then
        return {mode='port',side='bottom',dir={0,-0.08,-0.996},speed=0.85,manualSpeed=0.6,spreadDeg=22,upMin=-0.22,upMax=-0.04,spinMin=260,spinMax=680}
    elseif key=='RFB' then
        return {mode='port',side='forward',dir={-0.14,0.96,0.24},speed=1.35,manualSpeed=0.8,spreadDeg=16,upMin=0.02,upMax=0.14,spinMin=300,spinMax=760}
    elseif key=='PKM' or key=='PKP' then
        return {mode='port',side='left',dir={0.88,-0.18,0.44},speed=2.4,manualSpeed=1.1,spreadDeg=15,upMin=0.05,upMax=0.20,spinMin=420,spinMax=960}
    end
    return DEFAULT_PROFILE
end

function M.dimensions(cal)
    local row=source.calibres and source.calibres[cal]
    if row then
        return row.radius or 0.005,row.length or 0.045,row.taper or 0.0,row.mass or 0.006
    end
    return 0.005,0.045,0.08,0.006
end

function M.soundClass(cal)
    local row=source.calibres and source.calibres[cal]
    if row and row.soundClass then return row.soundClass end
    if cal=='12ga' or cal=='20ga' or cal=='23x75' then return '12cal' end
    if cal=='9mm' or cal=='9x18' or cal=='9x21' or cal=='45' or cal=='762x25' or cal=='46x30' or cal=='57x28' then return '9mm' end
    if cal=='308' or cal=='762x54R' or cal=='338' or cal=='127x55' or cal=='127x33' or cal=='127x99' or cal=='127x108'
        or cal=='93x64' or cal=='784x49' or cal=='68x51' or cal=='40x46' or cal=='30x29' then return 'heavy' end
    return '556mm'
end

local LEGACY_SHELL_SOUNDS={
    ['9mm']='TW_Shell_9mm',
    ['556mm']='TW_Shell_556mm',
    heavy='TW_Shell_heavy',
    ['12cal']='TW_Shell_12cal',
}

function M.surfaceSound(cal,surfaceId,fallbackSound)
    local cls=M.soundClass(cal)
    local order=source.surfaceOrder
    local surf=order and order[(surfaceId or 0)+1] or (SURFACES[surfaceId or 0] and SURFACES[surfaceId or 0].name) or 'Concrete'
    local byClass=source.surfaceSounds and source.surfaceSounds[cls]
    if byClass and byClass[surf] then return byClass[surf] end
    if fallbackSound then return fallbackSound end
    return LEGACY_SHELL_SOUNDS[cls] or 'TW_Shell_556mm'
end

function M.surfaceOf(sq)
    if not sq then return 0,'Concrete' end
    local floor=sq.getFloor and sq:getFloor()
    local props=floor and floor.getProperties and floor:getProperties()
    if props then
        local waterFlag=rawget(_G,'IsoFlagType') and IsoFlagType.water
        if waterFlag and props.has and props:has(waterFlag) then
            return 5,'Water'
        end
        local mat=props.get and props:get('FootstepMaterial')
        if mat and mat~='' then
            local id=MATERIAL_TO_SURFACE[mat]
            if id~=nil then return id,SURFACES[id].name end
            local low=string.lower(tostring(mat))
            if string.find(low,'metal',1,true) or string.find(low,'iron',1,true) then return 1,'Metal' end
            if string.find(low,'wood',1,true) or string.find(low,'plank',1,true) then return 2,'Wood' end
            if string.find(low,'water',1,true) then return 5,'Water' end
            if string.find(low,'carpet',1,true) or string.find(low,'plastic',1,true) then return 4,'Plastic' end
            if string.find(low,'grass',1,true) or string.find(low,'dirt',1,true)
                or string.find(low,'sand',1,true) or string.find(low,'snow',1,true) then
                return 3,'Soil'
            end
        end
    end
    return 0,'Concrete'
end

local function floorHeight(sq,x,y,level)
    if sq and sq.getApparentZ then
        local ox=clampTileOffset(x-sq:getX())
        local oy=clampTileOffset(y-sq:getY())
        local az=sq:getApparentZ(ox,oy)
        if az and az==az then return az end
    end
    return level
end

local function surfaceHeight(sq,x,y,refZ)
    if not sq then return math.floor(refZ or 0) end
    local baseZ=floorHeight(sq,x,y,sq:getZ())
    local objs=sq.getObjects and sq:getObjects()
    if not objs or not objs.size then return baseZ end
    local n=objs:size()
    if n==0 then return baseZ end
    local bestZ=baseZ
    local sqZ=sq:getZ()
    for k=0,n-1 do
        local obj=objs:get(k)
        if obj and obj.isTableSurface and obj:isTableSurface() and obj.getSurfaceOffsetNoTable then
            local offsetPx=obj:getSurfaceOffsetNoTable()
            if offsetPx and offsetPx>1.0 and offsetPx<88.0 then
                local tableZ=sqZ+offsetPx/96.0
                if tableZ>bestZ+0.02 and tableZ<=refZ+0.08 then
                    bestZ=tableZ
                end
            end
        end
    end
    return bestZ
end

local function hasTableSurfaceBelow(sq,refZ)
    if not sq or not sq.getObjects then return false end
    local objs=sq:getObjects()
    if not objs or not objs.size then return false end
    local sqZ=sq:getZ()
    for k=0,objs:size()-1 do
        local obj=objs:get(k)
        if obj and obj.isTableSurface and obj:isTableSurface() and obj.getSurfaceOffsetNoTable then
            local offsetPx=obj:getSurfaceOffsetNoTable()
            if offsetPx and offsetPx>1.0 and offsetPx<88.0 then
                local tableZ=sqZ+offsetPx/96.0
                if tableZ<=refZ+0.08 then return true end
            end
        end
    end
    return false
end

-- Transform unrolled weapon direction (-X right, +X left, +Y forward, +Z up) into world space
-- using character forward (fx, fy) when no full 3D WeaponFrame is available.
function M.weaponDirToWorld(dx,dy,dz,fx,fy)
    local flen=math.sqrt(fx*fx+fy*fy)
    if flen>1e-5 then fx,fy=fx/flen,fy/flen else fx,fy=0,-1 end
    -- Right vector in PZ world (+X East, +Y South) is (-fy, fx); unrolled weapon right is -X.
    local ux=dx*fy+dy*fx
    local uy=-dx*fx+dy*fy
    local uz=dz
    local len=math.sqrt(ux*ux+uy*uy+uz*uz)
    if len>1e-5 then return ux/len,uy/len,uz/len end
    return -fy,fx,0.35
end

-- Compute deterministic launch velocity and 3-axis tumble from a 3D world direction, weapon profile,
-- shooter horizontal velocity, and 31-bit seed (2-tap Gaussian-like cone scatter).
function M.computeLaunch(cal,key,ubTpl,manual,ux,uy,uz,avx,avy,seed)
    local prof=M.profile(key,ubTpl)
    local len=math.sqrt(ux*ux+uy*uy+uz*uz)
    if len>1e-5 then ux,uy,uz=ux/len,uy/len,uz/len else ux,uy,uz=1,0,0.35 end

    -- Orthonormal tangent basis (t1, t2) perpendicular to u.
    local hx,hy,hz=0,0,1
    if math.abs(uz)>0.92 then hx,hy,hz=1,0,0 end
    local t1x,t1y,t1z=uy*hz-uz*hy,uz*hx-ux*hz,ux*hy-uy*hx
    len=math.sqrt(t1x*t1x+t1y*t1y+t1z*t1z)
    if len>1e-5 then t1x,t1y,t1z=t1x/len,t1y/len,t1z/len else t1x,t1y,t1z=1,0,0 end
    hx,hy,hz=uy*t1z-uz*t1y,uz*t1x-ux*t1z,ux*t1y-uy*t1x

    local s=M.nextSeed(seed)
    local u1=M.rand01(s);s=M.nextSeed(s)
    local u2=M.rand01(s);s=M.nextSeed(s)
    local gEl=M.rand01(s);s=M.nextSeed(s)
    local u4=M.rand01(s);s=M.nextSeed(s)
    gEl=gEl+u4-1.0
    local gSpd=M.rand01(s);s=M.nextSeed(s)
    gSpd=gSpd+M.rand01(s)-1.0;s=M.nextSeed(s)
    local upExtra=(prof.upMin or 0.03)+M.rand01(s)*((prof.upMax or 0.16)-(prof.upMin or 0.03));s=M.nextSeed(s)
    local yaw=M.rand01(s)*360;s=M.nextSeed(s)
    local pitch=(M.rand01(s)*2-1)*38;s=M.nextSeed(s)
    local roll=(M.rand01(s)*2-1)*38;s=M.nextSeed(s)
    local spin=(prof.spinMin or 360)+M.rand01(s)*((prof.spinMax or 1080)-(prof.spinMin or 360));s=M.nextSeed(s)
    local sign1=M.rand01(s)<0.5 and 1 or -1

    -- 2-tap triangular (Gaussian-like) cone scatter in [-1, 1].
    len=math.rad(prof.spreadDeg or 14)
    local d1=(u1+u2-1.0)*len
    local d2=gEl*len*0.72
    ux,uy,uz=ux+t1x*d1+hx*d2,uy+t1y*d1+hy*d2,uz+t1z*d1+hz*d2+upExtra
    len=math.sqrt(ux*ux+uy*uy+uz*uz)
    if len>1e-5 then ux,uy,uz=ux/len,uy/len,uz/len end

    d1=manual and (prof.manualSpeed or (prof.speed or 2.0)*0.5) or (prof.speed or 2.0)
    d2=(source.power and source.power[cal]) or 1.0
    -- Normalize legacy binary 0/1 power cleanly if old data table is loaded.
    if d2<0.2 then d2=0.88 end
    -- Profile speeds are metres per second. The elevation bias changes direction only.
    len=math.max(0.24,d1*d2*(1.0+0.18*gSpd))/K.METRES_PER_TILE

    avx=math.max(-6,math.min(6,tonumber(avx) or 0))
    avy=math.max(-6,math.min(6,tonumber(avy) or 0))

    return {
        vx=ux*len+avx*0.75,vy=uy*len+avy*0.75,vz=(uz*len)/LEVEL,
        yaw=yaw,pitch=pitch,roll=roll,
        wyaw=spin*sign1,
        wpitch=spin*(0.45+0.45*u2)*((u1<0.5) and 1 or -1),
        wroll=spin*(0.30+0.40*u4)*(-sign1),
        angle=yaw,spin=spin,
    }
end

-- Check whether a seated vehicle passenger can eject outside (open/uninstalled door or open/broken/missing window).
function M.vehicleWindowOpen(vehicle,player)
    if not vehicle or not player or not vehicle.getSeat then return false end
    local seat=vehicle:getSeat(player)
    if not seat or seat<0 then return false end
    local doorPart=vehicle.getPassengerDoor and vehicle:getPassengerDoor(seat)
    if doorPart then
        if (doorPart.isInventoryItemUninstalled and doorPart:isInventoryItemUninstalled())
            or (doorPart.getInventoryItem and not doorPart:getInventoryItem()) then
            return true
        end
        local door=doorPart.getDoor and doorPart:getDoor()
        if door and door.isOpen and door:isOpen() then return true end
        local winPart=doorPart.getChildWindow and doorPart:getChildWindow()
        local win=winPart and winPart.getWindow and winPart:getWindow()
            or (doorPart.findWindow and doorPart:findWindow())
        if win then
            if (win.isOpen and win:isOpen()) or (win.isDestroyed and win:isDestroyed()) then return true end
            if winPart and winPart.getInventoryItem and not winPart:getInventoryItem() then return true end
        end
    end
    local seatPart=vehicle.getPartForSeatContainer and vehicle:getPartForSeatContainer(seat)
    if seatPart and seatPart.findWindow then
        local win=seatPart:findWindow()
        if win and ((win.isOpen and win:isOpen()) or (win.isDestroyed and win:isDestroyed())) then return true end
    end
    return false
end

-- Global FIFO ring buffer of settled ground anchors for SpentCasingsMaxGround cap.
local groundRing={items={},head=1,tail=0,count=0}

function M.resetGroundState()
    groundRing.items={}
    groundRing.head=1
    groundRing.tail=0
    groundRing.count=0
end

local function peekModData(item)
    if not item or not item.getModData then return nil end
    if item.hasModData and not item:hasModData() then return nil end
    return item:getModData()
end

local function worldObjectAlive(wobj)
    if not wobj then return false end
    local sq=wobj.getSquare and wobj:getSquare()
    if not sq then return false end
    if sq.getChunk and sq:getChunk()==nil then return false end
    if sq.getWorldObjects then
        local wos=sq:getWorldObjects()
        if wos and wos.contains and not wos:contains(wobj) then return false end
    end
    local item=wobj.getItem and wobj:getItem()
    if not item then return false end
    if item.getWorldItem and item:getWorldItem()~=wobj then return false end
    return true
end

local function removeWorldObject(wobj)
    if not wobj then return false end
    local sq=wobj.getSquare and wobj:getSquare()
    local item=wobj.getItem and wobj:getItem()
    local render=rawget(_G,'TWCasingRender')
    if render and render.forgetCluster then pcall(render.forgetCluster,wobj) end
    if sq then
        if sq.transmitRemoveItemFromSquare then sq:transmitRemoveItemFromSquare(wobj) end
        if wobj.removeFromWorld then wobj:removeFromWorld() end
        if wobj.removeFromSquare then wobj:removeFromSquare() end
        if sq.removeWorldObject then sq:removeWorldObject(wobj) end
    end
    if item and item.setWorldItem then item:setWorldItem(nil) end
    return true
end

local function nearAnyPlayer(wx,wy,radiusSq)
    local online=isServer and isServer() and rawget(_G,'getOnlinePlayers') and getOnlinePlayers()
    if online and online.size then
        for i=0,online:size()-1 do
            local p=online:get(i)
            if p and p.getX then
                local dx,dy=p:getX()-wx,p:getY()-wy
                if dx*dx+dy*dy<=radiusSq then return true end
            end
        end
        return false
    end
    local numFn=rawget(_G,'getNumActivePlayers')
    local getFn=rawget(_G,'getSpecificPlayer')
    if numFn and getFn then
        for i=0,numFn()-1 do
            local p=getFn(i)
            if p and p.getX then
                local dx,dy=p:getX()-wx,p:getY()-wy
                if dx*dx+dy*dy<=radiusSq then return true end
            end
        end
    end
    return false
end

local function compactRingHead()
    while groundRing.head<=groundRing.tail do
        local entry=groundRing.items[groundRing.head]
        if entry and worldObjectAlive(entry.wobj) then break end
        groundRing.items[groundRing.head]=nil
        groundRing.head=groundRing.head+1
        if entry then groundRing.count=math.max(0,groundRing.count-1) end
    end
end

local function pushGroundAnchor(wobj,wx,wy,wz,cal)
    groundRing.tail=groundRing.tail+1
    groundRing.items[groundRing.tail]={wobj=wobj,x=wx,y=wy,z=wz,cal=cal}
    groundRing.count=groundRing.count+1
    local limit=M.maxGround()
    compactRingHead()
    if groundRing.count<=limit then return end

    -- Prefer evicting oldest anchors farther than 12 tiles from active players; fall back to oldest overall.
    local scanEnd=math.min(groundRing.tail,groundRing.head+32)
    while groundRing.count>limit and groundRing.head<=groundRing.tail do
        compactRingHead()
        if groundRing.count<=limit then break end
        local pick=nil
        for idx=groundRing.head,math.min(groundRing.tail,scanEnd) do
            local e=groundRing.items[idx]
            if e and worldObjectAlive(e.wobj) then
                if not nearAnyPlayer(e.x,e.y,144) then pick=idx;break end
            elseif e then
                groundRing.items[idx]=nil
                groundRing.count=math.max(0,groundRing.count-1)
            end
        end
        if not pick then pick=groundRing.head end
        local victim=groundRing.items[pick]
        groundRing.items[pick]=nil
        if pick==groundRing.head then groundRing.head=groundRing.head+1 end
        if victim then
            groundRing.count=math.max(0,groundRing.count-1)
            if worldObjectAlive(victim.wobj) then
                removeWorldObject(victim.wobj)
                M.groundCapEvictions=M.groundCapEvictions+1
            end
        end
    end
end

function M.groundCount()
    compactRingHead()
    return groundRing.count
end

-- Update weight and display name on a clustered anchor without altering single-casing saves.
local function applyClusterDisplay(item,cal,count)
    local script=item.getScriptItem and item:getScriptItem()
    local baseWeight=(script and script.getActualWeight and script:getActualWeight())
        or (source.calibres and source.calibres[cal] and source.calibres[cal].mass)
        or (item.getWeight and item:getWeight()) or 0.005
    local baseName=(script and script.getDisplayName and script:getDisplayName())
        or (item.getDisplayName and item:getDisplayName())
        or (item.getName and item:getName()) or ('Case_'..tostring(cal))
    if count>1 then
        if item.setActualWeight then item:setActualWeight(baseWeight*count) end
        if item.setWeight then item:setWeight(baseWeight*count) end
        if item.setCustomWeight then item:setCustomWeight(true) end
        if item.setName then item:setName(baseName..' (x'..tostring(count)..')') end
        if item.setCustomName then item:setCustomName(true) end
    else
        if item.setName then item:setName(baseName) end
        if item.setCustomName then item:setCustomName(false) end
        local md=peekModData(item)
        if md then md.customName=nil end
        if item.setCustomWeight then item:setCustomWeight(false) end
        if item.setActualWeight then item:setActualWeight(baseWeight) end
        if item.setWeight then item:setWeight(baseWeight) end
    end
end
M.applyClusterDisplay=applyClusterDisplay

-- Authoritative floor consolidation: merges into nearby same-caliber anchor on sq (zero new
-- IsoWorldInventoryObject, zero ChunkCache rebuild), or spawns a clean single Case_* item.
function M.settleOnSquare(sq,wx,wy,wz,cal,yawDeg,seed,existingItem)
    if isClient() or not sq or not cal then return nil,false end
    local sx,sy,sz=sq:getX(),sq:getY(),sq:getZ()
    local ox=clampTileOffset(wx-sx)
    local oy=clampTileOffset(wy-sy)
    local floorZ=floorHeight(sq,sx+ox,sy+oy,sz)
    local targetZ=(type(wz)=='number' and wz==wz and wz>=floorZ and wz<sz+0.999) and wz or floorZ
    local oz=math.max(0,math.min(0.999,targetZ-sz))
    local full=CASE_PREFIX..cal

    if M.groupingEnabled() and sq.getWorldObjects then
        local wos=sq:getWorldObjects()
        local n=wos and wos.size and wos:size() or 0
        if n>0 then
            local sameCount=0
            local bestObj,bestDistSq=nil,1e9
            for i=0,n-1 do
                local wobj=wos:get(i)
                local it=wobj and wobj.getItem and wobj:getItem()
                if it and it.getFullType and it:getFullType()==full then
                    local woz=(wobj.getOffZ and wobj:getOffZ()) or wobj.zoff or 0
                    if math.abs(oz-woz)<=0.06 then
                        sameCount=sameCount+1
                        local md=peekModData(it)
                        local cur=tonumber(md and md.TWCount) or 1
                        if cur<K.MAX_CLUSTER then
                            local wox=(wobj.getOffX and wobj:getOffX()) or wobj.xoff or 0.5
                            local woy=(wobj.getOffY and wobj:getOffY()) or wobj.yoff or 0.5
                            local dx,dy=ox-wox,oy-woy
                            local d2=dx*dx+dy*dy
                            if d2<bestDistSq then
                                bestDistSq=d2
                                bestObj=wobj
                            end
                        end
                    end
                end
            end
            local maxR=sameCount>=2 and K.MERGE_CROWDED or K.MERGE_NORMAL
            if bestObj and bestDistSq<=maxR*maxR then
                local anchor=bestObj:getItem()
                local md=anchor:getModData()
                local nextCount=(tonumber(md.TWCount) or 1)+1
                md.TWCount=nextCount
                if not md.TWSeed then
                    local s=math.floor(tonumber(seed) or M.makeSeed(sx*73856093+sy*19349663,nextCount))%K.MAX_SEED
                    md.TWSeed=s>=1 and s or 1
                end
                applyClusterDisplay(anchor,cal,nextCount)
                local ax=(bestObj.getWorldPosX and bestObj:getWorldPosX()) or (sx+ox)
                local ay=(bestObj.getWorldPosY and bestObj:getWorldPosY()) or (sy+oy)
                local az=(bestObj.getWorldPosZ and bestObj:getWorldPosZ()) or (sz+oz)
                local render=rawget(_G,'TWCasingRender')
                if render and render.trackCluster then pcall(render.trackCluster,bestObj) end
                local motion=rawget(_G,'TWCasingMotion')
                if motion and motion.notifyClusterUpdated then
                    pcall(motion.notifyClusterUpdated,ax,ay,az,cal)
                end
                if isServer and isServer() and M.notifyCluster then
                    local aid=anchor.getID and anchor:getID() or 0
                    M.notifyCluster(sx,sy,sz,ax,ay,az,aid,cal,nextCount,md.TWSeed)
                end
                M.clusterMerges=M.clusterMerges+1
                return bestObj,true
            end
        end
    end

    local item=existingItem or instanceItem(full)
    if not item then return nil,false end
    if item.setWorldXRotation then item:setWorldXRotation(0) end
    if item.setWorldYRotation then item:setWorldYRotation(0) end
    if item.setWorldZRotation then item:setWorldZRotation(math.floor(tonumber(yawDeg) or 0)%360) end
    local added=sq:AddWorldInventoryItem(item,ox,oy,oz)
    local wobj=(item.getWorldItem and item:getWorldItem())
        or (added and added.getWorldItem and added:getWorldItem())
        or (added and added.getSquare and added)
        or nil
    if wobj then
        local gi=rawget(_G,'TWGroundItemsNative')
        if gi and gi.addCasingToVpChunk then pcall(gi.addCasingToVpChunk,wobj,sq) end
        pushGroundAnchor(wobj,sx+ox,sy+oy,sz+oz,cal)
    end
    M.clusterSpawns=M.clusterSpawns+1
    return wobj,false
end

-- Unpack a clustered floor casing into regular Case_* items when moved into a non-floor container.
function M.unpackCluster(item,destContainer)
    if not item or not destContainer then return 0 end
    if not item.getFullType or not M.isCaseType(item:getFullType()) then return 0 end
    if destContainer.getType and destContainer:getType()=='floor' then return 0 end
    local md=peekModData(item)
    local count=tonumber(md and md.TWCount)
    if not count or count<=1 then return 0 end
    count=math.floor(count)
    local full=item:getFullType()
    local cal=string.sub(full,#CASE_PREFIX+1)
    md.TWCount=nil
    md.TWSeed=nil
    applyClusterDisplay(item,cal,1)
    if isServer and isServer() then
        if sendItemStats then sendItemStats(item) end
        if item.syncItemFields then item:syncItemFields() end
    end
    local added=0
    for _=1,count-1 do
        local extra=destContainer:AddItem(full)
        if extra then
            added=added+1
            if isServer and isServer() and sendAddItemToContainer then
                sendAddItemToContainer(destContainer,extra)
            end
        end
    end
    M.clusterUnpacks=M.clusterUnpacks+added
    return added
end

local function land(s)
    if M.removeVisual then M.removeVisual(s) end
    if not isClient() then
        M.settleOnSquare(s.sq,s.x,s.y,s.z,s.cal,s.angle,s.seed,s.item)
    end
end

local function cross(s,x,y)
    local sq=getCell():getGridSquare(x,y,s.level)
    if not sq or s.sq:isBlockedTo(sq) then return false end
    s.sq=sq;s.tx=x;s.ty=y
    return true
end

local function emitImpact(s,surfId,intensity,kind)
    if not M.impact then return end
    local damp=(surfId>=3)
    M.impact(s,damp,surfId,intensity,kind)
end

local function bounceWallX(s,emitSoundAllowed)
    s.x=s.vx>0 and (s.sq:getX()+0.96) or (s.sq:getX()+0.04)
    local r=M.nextSeed(s.rng)
    local u1=M.rand01(r)
    r=M.nextSeed(r)
    local u2=M.rand01(r)*2.0-1.0
    s.rng=r
    local speed=math.sqrt(s.vx*s.vx+s.vy*s.vy)
    local ew=0.35+0.10*u1
    s.vx=-s.vx*ew
    s.vy=s.vy*0.68+u2*0.22*speed
    s.wyaw=s.wyaw*0.6+u2*420.0
    s.wpitch=s.wpitch*0.6+(u1-0.5)*360.0
    if emitSoundAllowed and not s.lite and (s.wallHits or 0)<2 and speed>0.35 then
        emitImpact(s,0,clamp(speed/3.0,0.15,0.85),2)
        s.wallHits=(s.wallHits or 0)+1
    end
end

local function bounceWallY(s,emitSoundAllowed)
    s.y=s.vy>0 and (s.sq:getY()+0.96) or (s.sq:getY()+0.04)
    local r=M.nextSeed(s.rng)
    local u1=M.rand01(r)
    r=M.nextSeed(r)
    local u2=M.rand01(r)*2.0-1.0
    s.rng=r
    local speed=math.sqrt(s.vx*s.vx+s.vy*s.vy)
    local ew=0.35+0.10*u1
    s.vy=-s.vy*ew
    s.vx=s.vx*0.68+u2*0.22*speed
    s.wyaw=s.wyaw*0.6+u2*420.0
    s.wpitch=s.wpitch*0.6+(u1-0.5)*360.0
    if emitSoundAllowed and not s.lite and (s.wallHits or 0)<2 and speed>0.35 then
        emitImpact(s,0,clamp(speed/3.0,0.15,0.85),2)
        s.wallHits=(s.wallHits or 0)+1
    end
end

local function applyBounceDeflection(s,surf,signedRand,u1,downSpeed)
    local attitude=math.sin(math.rad(2.0*s.pitch))
    local mix=clamp(0.65*signedRand+0.35*attitude,-1.0,1.0)
    local deflectRad=math.rad((15.0+30.0*u1)*mix)
    local cs,sn=math.cos(deflectRad),math.sin(deflectRad)
    -- Coulomb impulse, limited by the effective contact mass of a thin cylindrical shell.
    local speed=math.sqrt(s.vx*s.vx+s.vy*s.vy)
    local normalImpulse=(downSpeed+s.vz)*LEVEL
    local keep=speed>0 and 1.0-math.min(0.5,surf.muSlide*normalImpulse/speed) or 0.0
    s.vx,s.vy=(s.vx*cs-s.vy*sn)*keep,(s.vx*sn+s.vy*cs)*keep

    s.wyaw=s.wyaw*0.65+signedRand*340.0
    s.wpitch=s.wpitch*0.65+(u1-0.5)*480.0
    s.wroll=s.wroll*0.65+attitude*320.0
    s.spin=math.abs(s.wyaw)
end

-- Single 120 Hz deterministic cylinder physics step (mirrors CasingMotion.java 1:1).
local function advance(s)
    local step=DT
    if s.state==1 then
        local surfId=M.surfaceOf(s.sq)
        local surf=SURFACES[surfId] or SURFACES[0]

        if s.sq.HasStairs and s.sq:HasStairs() and s.sq.getStairsDirection then
            local dir=s.sq:getStairsDirection()
            if dir then
                local slopeAccel=K.G_TILES*0.32*step
                s.vx=s.vx-dir:dx()*slopeAccel
                s.vy=s.vy-dir:dy()*slopeAccel
            end
        end

        local yawRad=math.rad(s.angle)
        local ax,ay=math.cos(yawRad),math.sin(yawRad)
        local px,py=-ay,ax

        local vPar=s.vx*ax+s.vy*ay
        local vPerp=s.vx*px+s.vy*py

        local dSlide=surf.muSlide*K.G_TILES*step
        if math.abs(vPar)<=dSlide then vPar=0.0
        else vPar=vPar-(vPar>0 and 1.0 or -1.0)*dSlide end

        local dRoll=surf.muRoll*K.G_TILES*step
        if math.abs(vPerp)<=dRoll then vPerp=0.0
        else vPerp=vPerp-(vPerp>0 and 1.0 or -1.0)*dRoll end

        local taper=clamp(s.taper or 0.0,0.0,1.0)
        local lenTiles=math.max(0.012,clamp(s.lengthM or 0.035,0.010,0.140)/K.METRES_PER_TILE)
        if taper>0.0 and vPerp~=0.0 then
            s.angle=wrap360(s.angle+math.deg(1.35*taper*vPerp*step/lenTiles))
            yawRad=math.rad(s.angle)
            ax,ay=math.cos(yawRad),math.sin(yawRad)
            px,py=-ay,ax
        end

        s.vx=vPar*ax+vPerp*px
        s.vy=vPar*ay+vPerp*py

        local radTiles=math.max(0.0025,clamp(s.radiusM or 0.005,0.0025,0.025)/K.METRES_PER_TILE)
        s.wroll=math.deg(vPerp/radTiles)
        s.roll=wrap360(s.roll+s.wroll*step)
        s.pitch=0.0

        local ox,oy=s.x,s.y
        local nx=s.x+s.vx*step
        local ix=math.floor(nx)
        if ix==s.tx or cross(s,ix,s.ty) then
            s.x=nx
        else
            bounceWallX(s,false)
            s.angle=wrap360(s.angle+22.0)
        end

        local ny=s.y+s.vy*step
        local iy=math.floor(ny)
        if iy==s.ty or cross(s,s.tx,iy) then
            s.y=ny
        else
            bounceWallY(s,false)
            s.angle=wrap360(s.angle-22.0)
        end

        local dx,dy=s.x-ox,s.y-oy
        s.rollDist=(s.rollDist or 0.0)+math.sqrt(dx*dx+dy*dy)
        s.rollAge=(s.rollAge or 0.0)+step
        s.age=s.age+step

        local floorZ=surfaceHeight(s.sq,s.x,s.y,s.z)
        if floorZ<s.z-0.04 then
            s.state=0
            s.vz=-0.05
            s.wpitch=180.0
            return false
        end
        s.z=floorZ

        if math.sqrt(s.vx*s.vx+s.vy*s.vy)<K.ROLL_STOP_SPEED or s.age>K.MAX_AGE then
            s.pitch=0.0;s.roll=0.0
            return true
        end
        return false
    end

    -- Airborne integration.
    local refZ=s.z
    s.vx=s.vx*K.AIR_DRAG
    s.vy=s.vy*K.AIR_DRAG
    s.vz=s.vz-GRAVITY*step

    local nx=s.x+s.vx*step
    local ix=math.floor(nx)
    if ix==s.tx or cross(s,ix,s.ty) then
        s.x=nx
    else
        bounceWallX(s,true)
    end

    local ny=s.y+s.vy*step
    local iy=math.floor(ny)
    if iy==s.ty or cross(s,s.tx,iy) then
        s.y=ny
    else
        bounceWallY(s,true)
    end

    s.z=s.z+s.vz*step
    s.age=s.age+step
    s.angle=wrap360(s.angle+s.wyaw*step)
    s.pitch=wrap360(s.pitch+s.wpitch*step)
    s.roll=wrap360(s.roll+s.wroll*step)

    local floorZ=surfaceHeight(s.sq,s.x,s.y,refZ)
    if s.z>floorZ then
        return s.age>K.MAX_AGE
    end
    if floorZ<=s.sq:getZ()+0.01 and s.level>-32 and not s.sq:TreatAsSolidFloor()
        and not (s.sq.HasStairs and s.sq:HasStairs())
        and not (s.sq.hasSlopedSurface and s.sq:hasSlopedSurface())
        and not hasTableSurfaceBelow(s.sq,refZ) then
        local below=getCell():getGridSquare(s.tx,s.ty,s.level-1)
        if below then
            s.sq=below;s.level=s.level-1
            return false
        end
    end

    s.z=floorZ
    local surfId=M.surfaceOf(s.sq)
    local surf=SURFACES[surfId] or SURFACES[0]
    local impactV=math.abs(s.vz)*LEVEL+0.25*math.sqrt(s.vx*s.vx+s.vy*s.vy)
    local h=s.hits
    s.hits=h+1

    if h==0 then
        emitImpact(s,surfId,clamp(impactV/2.6,0.20,1.0),0)
    elseif h==1 and not s.lite and impactV>0.45 and surfId<=2 then
        emitImpact(s,surfId,clamp(impactV/3.2,0.10,0.55),1)
    end

    if s.lite or surfId==5 then
        s.pitch=0.0;s.roll=0.0
        return true
    end

    if surfId>=3 then
        if h>=1 or -s.vz<0.45 then
            s.pitch=0.0;s.roll=0.0
            return true
        end
        local r=M.nextSeed(s.rng)
        local u1=M.rand01(r)
        r=M.nextSeed(r)
        local u2=M.rand01(r)*2.0-1.0
        s.rng=r
        local downSpeed=-s.vz
        s.vz=downSpeed*surf.e*(0.85+0.30*u1)
        applyBounceDeflection(s,surf,u2,u1,downSpeed)
        return false
    end

    if -s.vz<0.18 or h>=3 then
        s.state=1
        s.vz=0.0
        s.pitch=0.0
        s.wpitch=0.0
        s.wyaw=0.0
        s.vx=s.vx*0.82
        s.vy=s.vy*0.82
        s.rollAge=0.0
        return false
    end

    local r=M.nextSeed(s.rng)
    local u1=M.rand01(r)
    r=M.nextSeed(r)
    local u2=M.rand01(r)*2.0-1.0
    s.rng=r
    local downSpeed=-s.vz
    s.vz=downSpeed*surf.e*(0.85+0.30*u1)
    applyBounceDeflection(s,surf,u2,u1,downSpeed)
    return false
end

local function travel(s,n)
    for _=1,n do
        if advance(s) then return true end
    end
    return false
end

-- Pure deterministic simulation entry point (mirrors CasingMotion.simulateDeterministic 1:1).
function M.simulateDeterministic(args,maxSteps)
    local level=clamp(args.level or math.floor(args.z or 0),-32,31)
    local sq=getCell():getGridSquare(math.floor(args.x),math.floor(args.y),level)
    if not sq then return nil end
    local rad,lenM,taper=M.dimensions(args.cal or '556')
    local seed=math.floor(tonumber(args.seed) or 1)%K.MOD32
    local rng=seed==0 and K.DEFAULT_RNG or seed
    local s={
        sq=sq,tx=math.floor(args.x),ty=math.floor(args.y),level=level,
        x=args.x,y=args.y,z=args.z,vx=args.vx,vy=args.vy,vz=args.vz,
        angle=wrap360(args.angle or args.yaw or 0),
        pitch=wrap360(args.pitch or 0),
        roll=wrap360(args.roll or 0),
        wyaw=args.wyaw or args.spin or 480,wpitch=args.wpitch or 260,wroll=args.wroll or 180,
        spin=args.spin or 480,cal=args.cal or '556',sound=args.sound,
        seed=seed,rng=rng,taper=args.taper~=nil and args.taper or taper,
        radiusM=args.radiusM or rad,lengthM=args.lengthM or lenM,
        hits=0,wallHits=0,state=0,elapsed=0,age=0,rollAge=0,rollDist=0,lite=args.lite==true,
    }
    local impacts={}
    local prevImpact=M.impact
    M.impact=function(st,damp,surfId,intensity,kind)
        impacts[#impacts+1]={x=st.x,y=st.y,z=st.z,damp=damp,surface=surfId,intensity=intensity,kind=kind}
    end
    local steps=0
    local limit=maxSteps or 600
    local rolled=false
    while steps<limit do
        steps=steps+1
        if s.state==1 then rolled=true end
        if advance(s) then break end
    end
    M.impact=prevImpact
    return {
        x=s.x,y=s.y,z=s.z,level=s.level,yaw=wrap360(s.angle),
        hits=s.hits,wallHits=s.wallHits,
        rolled=rolled,rollDist=s.rollDist,rollAge=s.rollAge,age=s.age,steps=steps,impacts=impacts,
    }
end

function M.hasActiveSeed(seed)
    if not seed then return false end
    local native=M.nativeMotion
    if native and native.hasActiveSeed then
        return native.hasActiveSeed(seed)==true
    end
    for i=1,#M.flights do
        if M.flights[i].seed==seed then return true end
    end
    return false
end

-- Instant non-linear scatter placement when CasingPhysics is disabled (0 airborne physics/render ticks).
local function settleInstant(args,sq,level,seed)
    local cell=getCell()
    local r=M.nextSeed(seed)
    local uDist=M.rand01(r)
    r=M.nextSeed(r)
    local uAng=M.rand01(r)*2.0-1.0
    r=M.nextSeed(r)
    local uYaw=M.rand01(r)
    local vx=tonumber(args.vx) or 0
    local vy=tonumber(args.vy) or 0
    local hSpeed=math.sqrt(vx*vx+vy*vy)
    local baseAng=hSpeed>0.15 and math.atan2(vy,vx) or (uAng*math.pi)
    local ang=baseAng+uAng*0.68
    local dist=(0.28+0.82*uDist)*clamp(hSpeed/2.2,0.35,1.35)
    local dx,dy=math.cos(ang)*dist,math.sin(ang)*dist
    local curSq=sq
    local lx,ly=args.x,args.y
    for step=1,4 do
        local nx=args.x+dx*(step/4)
        local ny=args.y+dy*(step/4)
        local nextSq=cell and cell:getGridSquare(math.floor(nx),math.floor(ny),level)
        if not nextSq or (nextSq~=curSq and curSq:isBlockedTo(nextSq)) then
            break
        end
        curSq=nextSq
        lx,ly=nx,ny
    end
    local curLevel=level
    while curSq and not curSq:TreatAsSolidFloor()
        and not (curSq.HasStairs and curSq:HasStairs())
        and not (curSq.hasSlopedSurface and curSq:hasSlopedSurface())
        and curLevel>-32 do
        local below=cell and cell:getGridSquare(curSq:getX(),curSq:getY(),curLevel-1)
        if not below then break end
        curSq=below
        curLevel=curLevel-1
    end
    if not curSq then curSq=sq;curLevel=level end
    local sx,sy=curSq:getX(),curSq:getY()
    local tx=sx+clampTileOffset(lx-sx)
    local ty=sy+clampTileOffset(ly-sy)
    local tz=floorHeight(curSq,tx,ty,curLevel)
    local yaw=wrap360(uYaw*360.0)
    local surfId=M.surfaceOf(curSq)
    local s={
        sq=curSq,tx=sx,ty=sy,level=curLevel,
        x=tx,y=ty,z=tz,angle=yaw,
        cal=args.cal,sound=args.sound,seed=seed,
    }
    emitImpact(s,surfId,0.68,0)
    land(s)
    return nil
end

function M.start(args,viewOrigin)
    if not args then return nil end
    if args.seed and args.dedup and M.hasActiveSeed(args.seed) then return nil end
    local level=clamp(args.level or math.floor(args.z or 0),-32,31)
    local sq=getCell():getGridSquare(math.floor(args.x),math.floor(args.y),level)
    if not sq then return nil end
    local seed=math.floor(tonumber(args.seed) or M.makeSeed(args.gun,args.chamber))
    if args.floorOnly then
        local surfId=M.surfaceOf(sq)
        local s={sq=sq,tx=sq:getX(),ty=sq:getY(),level=level,x=args.x,y=args.y,z=level,
            angle=args.angle or args.yaw or 0,cal=args.cal,sound=args.sound,seed=seed}
        emitImpact(s,surfId,0.45,0)
        land(s)
        return nil
    end
    if M.physicsEnabled==false and not (isServer and isServer()) then
        if isClient() then return nil end
        return settleInstant(args,sq,level,seed)
    end

    local ox,oy,oz=0,0,0
    if viewOrigin and (viewOrigin[1]~=args.x or viewOrigin[2]~=args.y or viewOrigin[3]~=args.z) then
        ox,oy,oz=viewOrigin[1]-args.x,viewOrigin[2]-args.y,viewOrigin[3]-args.z
    end

    -- Native zero-GC Java physics path on clients when available.
    local native=M.nativeMotion
    if native and native.spawn then
        local slot=native.spawn(
            args.cal,args.x,args.y,args.z,
            args.vx,args.vy,args.vz,
            args.yaw or args.angle or 0,args.pitch or 0,args.roll or 0,
            args.wyaw or args.spin or 540,args.wpitch or 280,args.wroll or 200,
            seed,ox,oy,oz,isClient()==true
        )
        return slot
    end

    local rad,lenM,taper=M.dimensions(args.cal)
    local rng=(seed%K.MOD32)==0 and K.DEFAULT_RNG or (seed%K.MOD32)
    local s={
        sq=sq,tx=math.floor(args.x),ty=math.floor(args.y),level=level,
        x=args.x,y=args.y,z=args.z,vx=args.vx,vy=args.vy,vz=args.vz,
        angle=wrap360(args.angle or args.yaw or 0),
        pitch=wrap360(args.pitch or 0),
        roll=wrap360(args.roll or 0),
        wyaw=args.wyaw or args.spin or 540,wpitch=args.wpitch or 280,wroll=args.wroll or 200,
        spin=args.spin or 540,cal=args.cal,sound=args.sound,
        seed=seed,rng=rng,taper=taper,radiusM=rad,lengthM=lenM,
        hits=0,wallHits=0,state=0,elapsed=0,age=0,rollAge=0,rollDist=0,
        lite=M.liteMode==true,
    }
    if ox~=0 or oy~=0 or oz~=0 then s.viewOffset={ox,oy,oz} end
    M.flights[#M.flights+1]=s
    if M.visual then M.visual(s) end
    return s
end

local function drainNativeEvents(native)
    local sc=native.soundEventCount and native.soundEventCount() or 0
    if sc>0 and M.onSoundEvent then
        for i=1,sc do
            M.onSoundEvent(
                native.soundEventX(i),native.soundEventY(i),native.soundEventZ(i),
                native.soundEventCal(i),native.soundEventSurface(i),
                native.soundEventIntensity(i),native.soundEventKind(i)
            )
        end
    end
    local lc=native.settleEventCount and native.settleEventCount() or 0
    if lc>0 then
        local cell=getCell()
        for i=1,lc do
            local slot=native.settleEventSlot(i)
            local sx=native.settleEventX(i)
            local sy=native.settleEventY(i)
            local sz=native.settleEventZ(i)
            local yaw=native.settleEventYaw(i)
            local cal=native.settleEventCal(i)
            local seed=native.settleEventSeed(i)
            local remote=native.settleEventRemote(i)
            if not remote and not isClient() and cell then
                local sq=cell:getGridSquare(math.floor(sx),math.floor(sy),clamp(math.floor(sz),-32,31))
                if sq then
                    M.settleOnSquare(sq,sx,sy,sz,cal,yaw,seed)
                end
                if native.retireHandoff then native.retireHandoff(slot) end
            elseif remote and M.onRemoteSettle then
                M.onRemoteSettle(sx,sy,sz)
            end
        end
    end
    if native.clearEvents then native.clearEvents() end
end

local function nativeStep(dt,finishing)
    local native=M.nativeMotion
    if not native or not native.step then return false end
    native.step(dt,finishing==true)
    drainNativeEvents(native)
    return true
end

local function tick()
    local native=M.nativeMotion
    if native then
        if #M.flights==0 and native.needsStep and not native.needsStep() then return end
        local dt=math.min(0.25,getGameTime():getTimeDelta())
        nativeStep(dt,false)
        if #M.flights==0 then return end
        local vp=M.viewMode and M.viewMode() or false
        for i=#M.flights,1,-1 do
            local s=M.flights[i]
            s.elapsed=s.elapsed+dt
            local steps=math.floor(s.elapsed/DT)
            s.elapsed=s.elapsed-steps*DT
            if steps>0 and travel(s,steps) then
                land(s);table.remove(M.flights,i)
            elseif M.visual and (steps>0 or s.vp~=vp) then
                M.visual(s,vp)
            end
        end
        return
    end
    if #M.flights==0 then return end
    local dt=math.min(0.25,getGameTime():getTimeDelta())
    local vp=M.viewMode and M.viewMode() or false
    for i=#M.flights,1,-1 do
        local s=M.flights[i]
        s.elapsed=s.elapsed+dt
        local steps=math.floor(s.elapsed/DT)
        s.elapsed=s.elapsed-steps*DT
        if steps>0 and travel(s,steps) then
            land(s);table.remove(M.flights,i)
        elseif M.visual and (steps>0 or s.vp~=vp) then
            M.visual(s,vp)
        end
    end
end
Events.OnTick.Add(tick)

function M.flushActiveFlights()
    if M.nativeMotion then
        if not isClient() then
            drainNativeEvents(M.nativeMotion)
            nativeStep(0,true)
        elseif M.nativeMotion.clear then
            M.nativeMotion.clear()
        end
    end
    for i=#M.flights,1,-1 do
        local s=M.flights[i]
        if not isClient() then
            travel(s,1800)
            land(s)
        elseif M.removeVisual then
            M.removeVisual(s)
        end
        M.flights[i]=nil
    end
end

local function flush()
    -- Flush deferred manual/staggered ejects BEFORE settling airborne flights so none stay mid-air on save.
    if M.flushScheduledEjects then M.flushScheduledEjects() end
    if M.finishPending then M.finishPending() end
    M.flushActiveFlights()
end
if Events.OnSave then Events.OnSave.Add(flush) end
if Events.OnDisconnect then Events.OnDisconnect.Add(function() flush();M.resetGroundState() end) end
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(function() flush();M.resetGroundState() end) end

-- Reject transient WeaponFrame bone outliers far outside plausible held-weapon reach.
function M.validOriginRelative(player,wx,wy,wz)
    if not player or type(wx)~='number' or type(wy)~='number' or type(wz)~='number' then return false end
    if wx~=wx or wy~=wy or wz~=wz then return false end
    local dx=wx-player:getX()
    local dy=wy-player:getY()
    local dz=math.abs(wz-player:getZ())
    return dx*dx+dy*dy<=3.24 and dz<=1.2
end

function M.clearOrigin(a,x,y)
    local cell=getCell()
    local base=cell:getGridSquare(math.floor(a.x),math.floor(a.y),a.level)
    local port=cell:getGridSquare(math.floor(x),math.floor(y),a.level)
    return base and port and (base==port or not base:isBlockedTo(port))
end

function M.release(a)
    M.start(a)
    if isServer and isServer() and M.notify then M.notify(a) end
end

-- Approximate chest/hand airborne origin relative to actor when no live drawn weapon frame exists
-- (e.g. un-aimed revolver/break-action reload, offscreen actor, or non-Java runtime).
function M.fallbackHandOrigin(player,key,ubTpl,manual)
    local px=player and player.getX and player:getX() or 0
    local py=player and player.getY and player:getY() or 0
    local pz=player and player.getZ and player:getZ() or 0
    local fdir=player and player.getForwardDirection and player:getForwardDirection()
    local fx=fdir and fdir:getX() or 0
    local fy=fdir and fdir:getY() or -1
    local flen=math.sqrt(fx*fx+fy*fy)
    if flen>1e-5 then fx,fy=fx/flen,fy/flen else fx,fy=0,-1 end
    local rx,ry=-fy,fx
    local inVehicle=player and player.getVehicle and player:getVehicle()~=nil
    local crouching=player and player.isSneaking and player:isSneaking()==true
    local dz=inVehicle and 0.42 or (crouching and 0.34 or (manual and 0.46 or 0.52))
    local dx=fx*0.24+rx*0.06
    local dy=fy*0.24+ry*0.06
    local sq=player and player.getCurrentSquare and player:getCurrentSquare()
    local level=sq and sq:getZ() or math.floor(pz)
    if not M.clearOrigin({x=px,y=py,level=level},px+dx,py+dy) then
        dx,dy=0,0
    end
    local prof=M.profile(key,ubTpl)
    local dir=prof and prof.dir or DEFAULT_PROFILE.dir
    local ux,uy,uz=M.weaponDirToWorld(dir[1],dir[2],dir[3],fx,fy)
    return px+dx,py+dy,pz+dz,ux,uy,uz,dx,dy,dz
end

function M.eject(player,gun,cal,key,manual,sound,index,ubTpl)
    if isClient() or not M.enabled() then return end
    local sq=player and player:getCurrentSquare()
    if not sq then return end

    local vehicle=player.getVehicle and player:getVehicle()
    if vehicle and not M.vehicleWindowOpen(vehicle,player) then
        local seat=vehicle:getPartForSeatContainer(vehicle:getSeat(player))
        local container=seat and seat:getItemContainer()
        if container then
            local item=container:AddItem(CASE_PREFIX..cal)
            if isServer and isServer() and sendAddItemToContainer and item then
                sendAddItemToContainer(container,item)
            end
            return
        end
    end

    local direction=player:getForwardDirection()
    local fx,fy=direction:getX(),direction:getY()
    local x,y,level=player:getX(),player:getY(),sq:getZ()
    local chamber=(gun.getCurrentAmmoCount and gun:getCurrentAmmoCount() or 0)+(index or 1)
    local seed=M.makeSeed(gun.getID and gun:getID() or 0,chamber)
    local prof=M.profile(key,ubTpl)
    local dir=prof.dir or DEFAULT_PROFILE.dir
    local ux,uy,uz=M.weaponDirToWorld(dir[1],dir[2],dir[3],fx,fy)
    local avx,avy=0,0

    local frame=not (isServer and isServer()) and M.sampleFrame and M.sampleFrame(player,gun,key,ubTpl,chamber)
    local blockedOrigin=false
    local ox,oy,oz=x,y,player:getZ()
    if frame and M.validOriginRelative(player,frame[1],frame[2],frame[3]) then
        if M.clearOrigin({x=x,y=y,level=level},frame[1],frame[2]) then
            ox,oy,oz=frame[1],frame[2],frame[3]
            ux,uy,uz=frame[4],frame[5],frame[6]
            avx,avy=frame[7] or 0,frame[8] or 0
        else
            blockedOrigin=true
        end
    elseif not (isServer and isServer()) and M.modelOrigin then
        local point=M.modelOrigin(player,gun,chamber)
        if point and M.validOriginRelative(player,point[1],point[2],point[3]) then
            if M.clearOrigin({x=x,y=y,level=level},point[1],point[2]) then
                ox,oy,oz=point[1],point[2],point[3]
            else
                blockedOrigin=true
            end
        else
            ox,oy,oz,ux,uy,uz=M.fallbackHandOrigin(player,key,ubTpl,manual)
        end
    elseif not (isServer and isServer()) then
        ox,oy,oz,ux,uy,uz=M.fallbackHandOrigin(player,key,ubTpl,manual)
    end

    local launch=M.computeLaunch(cal,key,ubTpl,manual,ux,uy,uz,avx,avy,seed)
    local a={
        cal=cal,key=key,ubTpl=ubTpl,manual=manual==true,
        x=ox,y=oy,z=oz,level=level,
        gun=gun.getID and gun:getID() or 0,chamber=chamber,
        vx=launch.vx,vy=launch.vy,vz=launch.vz,
        yaw=launch.yaw,pitch=launch.pitch,roll=launch.roll,
        wyaw=launch.wyaw,wpitch=launch.wpitch,wroll=launch.wroll,
        angle=launch.angle,spin=launch.spin,
        seed=seed,sound=sound,
    }

    if isServer and isServer() then
        if key and (not source.ports or not source.ports[key]) then
            a.slot=1+(a.chamber-1)%math.max(1,gun.getMaxAmmo and gun:getMaxAmmo() or 1)
        end
        a.shooter=player:getOnlineID()
        M.requestOrigin(player,a,manual)
    else
        if blockedOrigin then a.floorOnly=true end
        M.release(a)
    end
end

return M
