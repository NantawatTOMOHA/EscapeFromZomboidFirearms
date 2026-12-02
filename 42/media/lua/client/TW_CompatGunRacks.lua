-- 3D Gun Racks by Tuna Terps and 3D Military Armory by Deadworks Collective
-- draw container items directly. EFZ's held/ground watchers do not rebuild
-- the transient ModelWeaponPart list for these weapons.
local R=require('TW/Runtime')
local TICKS=15
local RANGE=30
local PREFIX='tuna_weaponrack_01_'
local squares,visible={},{}
local tuna,slots,deadworks
local installed=false

local function tunaBay(object)
    return tuna.containerOfType(object,tuna.BAY_TYPE) or object:getContainer()
end

local function deadworksBay(object) return object:getContainer() end

local function containerOf(object)
    if deadworks and deadworks.isRack(object) then return deadworksBay end
    if not tuna then return end
    local sprite=object:getSprite()
    local name=sprite and sprite:getName()
    if not name or name:sub(1,#PREFIX)~=PREFIX then return end
    local piece=tuna.pieceOf(object)
    if piece and not slots.isSatellitePiece(piece) then return tunaBay end
end

local function remember(object,square)
    if not object then return end
    square=square or object:getSquare()
    if not square then return end
    local objects=squares[square]
    if objects and objects[object] then return end
    local bay=containerOf(object)
    if not bay then return end
    if not objects then objects={};squares[square]=objects end
    objects[object]=bay
end

local function loaded(square)
    local objects=square:getObjects()
    for i=0,objects:size()-1 do remember(objects:get(i),square) end
end

local function near(square,players)
    local x,y,z=square:getX(),square:getY(),square:getZ()
    for _,player in ipairs(players) do
        if math.abs(player:getX()-x)<=RANGE and math.abs(player:getY()-y)<=RANGE
            and math.abs(player:getZ()-z)<=1 then return true end
    end
    return false
end

local function release(item,container)
    local current=item:getContainer()
    if current==container or (not current and not item:getWorldItem()) then R.forget(item) end
end

local function refresh()
    local players={}
    for i=0,getNumActivePlayers()-1 do
        local player=getSpecificPlayer(i)
        if player then players[#players+1]=player end
    end
    local current={}
    for square,objects in pairs(squares) do
        if near(square,players) then
            for object,bay in pairs(objects) do
                if object:getSquare()==square and object:getObjectIndex()>=0 then
                    local container=bay(object)
                    local items=container and container:getItems()
                    if items then
                        for i=0,items:size()-1 do
                            local item=items:get(i)
                            if R.visualKey(item) then current[item]=container end
                        end
                    end
                end
            end
        end
    end
    for item,container in pairs(visible) do
        if not current[item] then release(item,container) end
    end
    visible=current
    local native=rawget(_G,'TWGroundItemsNative')
    local invalidated=deadworks and {}
    for item,container in pairs(visible) do
        -- Share the low-priority world render pool. A rack cannot evict a hand
        -- or preview. Clear any atlas entry from before the render copy existed.
        if R.ensureVisible(item,true) then
            if native and native.redraw then native.redraw(item) end
            if deadworks then
                local owner=container:getParent()
                local square=deadworks.isRack(owner) and owner:getSquare()
                -- Military Armory also draws into the isometric chunk cache.
                if square and not invalidated[square] then
                    square:invalidateRenderChunkLevel(-1)
                    invalidated[square]=true
                end
            end
        end
    end
end

local tick=0
local function install()
    if installed then return end
    local mods=getActivatedMods()
    local function active(id) return mods:contains(id) or mods:contains('\\'..id) end
    local api,pieces=TunaWRItem,TunaWRSlots
    if active('Tuna_GunRacks') and api and api.pieceOf and api.containerOfType
        and pieces and pieces.isSatellitePiece then tuna,slots=api,pieces end
    if active('DeadWorksGunRacks') and DeadWorksRacks and DeadWorksRacks.isRack then deadworks=DeadWorksRacks end
    if not tuna and not deadworks then return end
    installed=true
    Events.LoadGridsquare.Add(loaded)
    Events.ReuseGridsquare.Add(function(square) squares[square]=nil end)
    Events.OnObjectAdded.Add(function(object) remember(object) end)
    Events.OnObjectAboutToBeRemoved.Add(function(object)
        local square=object:getSquare()
        local objects=square and squares[square]
        if objects then objects[object]=nil end
    end)
    -- The rack's own sweep also sees newly built or transmitted furniture on
    -- versions where the engine does not raise OnObjectAdded for that path.
    local installPredicates=tuna and tuna.installPredicates
    if installPredicates then
        function tuna.installPredicates(object,...)
            remember(object)
            return installPredicates(object,...)
        end
    end
    -- The rack owner is assigned during the vendor's restore callback.
    -- A restored or newly placed cabinet can be registered without a new
    -- OnObjectAdded event and after the square has already been streamed.
    local restore=deadworks and deadworks.restore
    if type(restore)=='function' then
        function deadworks.restore(object,...)
            local result=restore(object,...)
            remember(object)
            return result
        end
    end
    Events.OnTick.Add(function()
        tick=tick+1
        if tick%TICKS==0 then refresh() end
    end)
end

if not isServer() then
    Events.OnGameBoot.Add(install)
    Events.OnGameStart.Add(install)
end
