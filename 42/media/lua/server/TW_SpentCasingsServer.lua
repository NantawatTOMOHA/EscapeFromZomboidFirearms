-- Server authority for spent-casing origins, deterministic launch validation, per-peer
-- Lite/Full broadcast radius and batch intervals, and authoritative floor consolidation.
if not isServer() then return end
local M=require('TW/SpentCasings')

local pending,streams={},setmetatable({},{__mode='k'})
local serial,oldest=0,1
local ttl=500
local streamCount,cleanTicks=0,0

local FULL_RADIUS=28
local LITE_RADIUS=16
local CLUSTER_FULL_RADIUS=56
local CLUSTER_LITE_RADIUS=40
local FULL_INTERVAL_MS=35
local LITE_INTERVAL_MS=80
local BATCH_FLUSH_COUNT=16
local MANUAL_ASK_DELAY_MS=520
local MANUAL_WAIT_TTL_MS=950

local function stream(player)
    local s=streams[player]
    if not s then
        s={samples={},waiting={},seq=0,batch=false,lite=false,readyReceived=false,helloAt=0,outgoing={},lastSend=-1000}
        streams[player]=s
        streamCount=streamCount+1
    end
    return s
end

local function wirePayload(a)
    return {
        cal=a.cal,
        x=a.x,y=a.y,z=a.z,level=a.level,
        vx=a.vx,vy=a.vy,vz=a.vz,
        yaw=a.yaw,pitch=a.pitch,roll=a.roll,
        wyaw=a.wyaw,wpitch=a.wpitch,wroll=a.wroll,
        angle=a.angle,spin=a.spin,
        seed=a.seed,sound=a.sound,
        shooter=a.shooter,gun=a.gun,chamber=a.chamber,
        floorOnly=a.floorOnly,
    }
end

local function flushPeer(peer,s,now)
    local queue=s.outgoing
    local n=#queue
    if n==0 then return end
    s.outgoing={}
    if not s.readyReceived and not s.offered then
        s.offered=true
        s.helloAt=now+3000
        sendServerCommand(peer,'TWSpentCasings','hello',{shooter=peer:getOnlineID()})
    end
    if n>1 and s.batch then
        sendServerCommand(peer,'TWSpentCasings','batch',{items=queue})
    elseif n>1 then
        for i=1,n do sendServerCommand(peer,'TWSpentCasings','eject',queue[i]) end
    else
        sendServerCommand(peer,'TWSpentCasings','eject',queue[1])
    end
    s.lastSend=now
end

local function drainAll(force)
    local peers=getOnlinePlayers()
    if not peers or not peers.size then return end
    local now=getTimestampMs()
    for i=0,peers:size()-1 do
        local peer=peers:get(i)
        local s=streams[peer]
        if s and #s.outgoing>0 then
            local interval=s.lite and LITE_INTERVAL_MS or FULL_INTERVAL_MS
            -- Full peers flush promptly on tick; Lite peers coalesce over the wider 80 ms window.
            if force or not s.lite or #s.outgoing>=BATCH_FLUSH_COUNT or (now-s.lastSend)>=interval then
                flushPeer(peer,s,now)
            end
        end
    end
end

function M.notify(a)
    local payload=wirePayload(a)
    local now=getTimestampMs()
    local owner=a.shooter and getPlayerByOnlineID and getPlayerByOnlineID(a.shooter)
    if owner then
        sendServerCommand(owner,'TWSpentCasings','eject',payload)
    end
    local peers=getOnlinePlayers()
    if not peers or not peers.size then return end
    for i=0,peers:size()-1 do
        local peer=peers:get(i)
        if peer~=owner then
            local s=stream(peer)
            local r=s.lite and LITE_RADIUS or FULL_RADIUS
            local dx=peer:getX()-a.x
            local dy=peer:getY()-a.y
            if dx*dx+dy*dy<=r*r then
                local queue=s.outgoing
                queue[#queue+1]=payload
                local interval=s.lite and LITE_INTERVAL_MS or FULL_INTERVAL_MS
                if #queue>=BATCH_FLUSH_COUNT or (now-s.lastSend)>=interval then
                    flushPeer(peer,s,now)
                end
            end
        end
    end
end

function M.notifyCluster(sx,sy,sz,wx,wy,wz,id,cal,count,seed)
    local peers=getOnlinePlayers()
    if not peers or not peers.size then return end
    local payload={
        x=sx,y=sy,z=sz,
        wx=wx,wy=wy,wz=wz,
        id=id,cal=cal,count=count,seed=seed,
    }
    for i=0,peers:size()-1 do
        local peer=peers:get(i)
        local s=streams[peer]
        local r=(s and s.lite) and CLUSTER_LITE_RADIUS or CLUSTER_FULL_RADIUS
        local dx=peer:getX()-wx
        local dy=peer:getY()-wy
        if dx*dx+dy*dy<=r*r then
            sendServerCommand(peer,'TWSpentCasings','cluster',payload)
        end
    end
end

local function validOrigin(args)
    return args and type(args.dx)=='number' and type(args.dy)=='number' and type(args.dz)=='number'
        and args.dx==args.dx and args.dy==args.dy and args.dz==args.dz
        and args.dx*args.dx+args.dy*args.dy<=2.25 and args.dz>=-0.20 and args.dz<=1.10
end

local function validDir(args)
    if not args or type(args.ux)~='number' or type(args.uy)~='number' or type(args.uz)~='number' then
        return false
    end
    local l2=args.ux*args.ux+args.uy*args.uy+args.uz*args.uz
    return l2==l2 and l2>=0.25 and l2<=1.50
end

local function validSeed(v)
    return type(v)=='number' and v==v and v%1==0 and v>=1 and v<=2147483647
end

local function release(a,args)
    if validOrigin(args) then
        local x,y=a.x+args.dx,a.y+args.dy
        if M.clearOrigin(a,x,y) then
            a.x,a.y,a.z=x,y,a.z+args.dz
            if validSeed(args.seed) then a.seed=args.seed end
            if validDir(args) then
                local avx=type(args.avx)=='number' and math.max(-6,math.min(6,args.avx)) or 0
                local avy=type(args.avy)=='number' and math.max(-6,math.min(6,args.avy)) or 0
                local launch=M.computeLaunch(a.cal,a.key,a.ubTpl,a.manual,args.ux,args.uy,args.uz,avx,avy,a.seed)
                a.vx,a.vy,a.vz=launch.vx,launch.vy,launch.vz
                a.yaw,a.pitch,a.roll=launch.yaw,launch.pitch,launch.roll
                a.wyaw,a.wpitch,a.wroll=launch.wyaw,launch.wpitch,launch.wroll
                a.angle,a.spin=launch.angle,launch.spin
            end
            M.release(a)
            return
        end
    end
    a.floorOnly=true
    a.z=a.level
    M.release(a)
end

local function prune(s,now)
    while s.samples[1] and s.samples[1].untilMs<now do table.remove(s.samples,1) end
end

local function ask(id,e)
    e.asked=true
    sendServerCommand(e.actor,'TWSpentCasings','origin',{
        id=id,shooter=e.a.shooter,gun=e.a.gun,chamber=e.a.chamber,fresh=true,
    })
end

function M.requestOrigin(player,a,manual)
    local now=getTimestampMs()
    local s=stream(player)
    prune(s,now)
    for i,row in ipairs(s.samples) do
        if row.gun==a.gun and row.slot==a.slot then
            table.remove(s.samples,i)
            release(a,row)
            return
        end
    end
    serial=serial+1
    for i=#s.waiting,1,-1 do if not pending[s.waiting[i]] then table.remove(s.waiting,i) end end
    s.waiting[#s.waiting+1]=serial
    local askDelay=(manual and s.batch) and MANUAL_ASK_DELAY_MS or 75
    local waitTtl=(manual and s.batch) and MANUAL_WAIT_TTL_MS or ttl
    pending[serial]={actor=player,a=a,askAt=now+askDelay,deadline=now+waitTtl}
    if not s.batch then ask(serial,pending[serial]) end
end

Events.OnClientCommand.Add(function(module,command,player,args)
    if module~='TWSpentCasings' then return end
    if command=='ready' then
        local s=stream(player)
        s.batch=true
        s.readyReceived=true
        s.lite=(type(args)=='table' and args.lite==true) or false
        sendServerCommand(player,'TWSpentCasings','ready',{shooter=player:getOnlineID(),lite=s.lite})
        return
    end
    if type(args)~='table' then return end
    if command=='sample' then
        if not validOrigin(args) or type(args.seq)~='number' or args.seq%1~=0 or args.seq<1 or args.seq>9007199254740991 then
            return
        end
        local gun=player:getPrimaryHandItem()
        if not gun or gun:getID()~=args.gun or not M.calibre(gun) then return end
        local now=getTimestampMs()
        local s=stream(player)
        if not s.batch then s.batch=true end
        if not s.readyReceived and now>=(s.helloAt or 0) then
            s.helloAt=now+3000
            sendServerCommand(player,'TWSpentCasings','hello',{shooter=player:getOnlineID()})
        end
        if args.seq<=s.seq then return end
        s.seq=args.seq
        for i,id in ipairs(s.waiting) do
            local e=pending[id]
            if e and e.a.gun==args.gun and e.a.slot==args.slot and e.deadline>=now then
                table.remove(s.waiting,i);pending[id]=nil
                release(e.a,args)
                return
            end
        end
        prune(s,now)
        if #s.samples>=32 then table.remove(s.samples,1) end
        s.samples[#s.samples+1]={
            gun=args.gun,slot=args.slot,seq=args.seq,
            dx=args.dx,dy=args.dy,dz=args.dz,
            ux=args.ux,uy=args.uy,uz=args.uz,
            avx=args.avx,avy=args.avy,seed=args.seed,
            untilMs=now+ttl,
        }
    elseif command=='origin' then
        local e=pending[args.id]
        if not e or e.actor~=player or not e.asked then return end
        pending[args.id]=nil
        release(e.a,getTimestampMs()<=e.deadline and args or nil)
    end
end)

Events.OnTick.Add(function()
    if oldest<=serial then
        local now=getTimestampMs()
        for id=oldest,serial do
            local e=pending[id]
            if e then
                if now>=e.deadline then
                    pending[id]=nil;release(e.a)
                elseif now>=e.askAt and not e.asked then
                    ask(id,e)
                end
            end
        end
        while oldest<=serial and not pending[oldest] do oldest=oldest+1 end
    end
    drainAll(false)
    if streamCount>0 then
        cleanTicks=cleanTicks+1
        if cleanTicks>=300 then
            cleanTicks=0
            local peers=getOnlinePlayers()
            local gone={}
            for actor in pairs(streams) do
                if not peers or not peers:contains(actor) then gone[#gone+1]=actor end
            end
            for i=1,#gone do streams[gone[i]]=nil;streamCount=streamCount-1 end
        end
    end
end)

function M.finishPending()
    for id=oldest,serial do
        local e=pending[id]
        if e then pending[id]=nil;release(e.a) end
    end
    oldest=serial+1
    drainAll(true)
end
