local A=require('TW/AttachmentAssembly')
local C=require('TW/Core')
local R=require('TW/Runtime')
local I=require('TW/AssemblyInventory')
local S={}

local function mark(player)
    return player and player:getModData().TWAttachmentSearch
end

function S.active(player)
    return type(mark(player))=='table'
end

function S.toggle(player,key,tree,path,tpl)
    local current=mark(player)
    local remember=type(current)~='table' or current.key~=key or current.path~=path or current.tpl~=tpl
    player:getModData().TWAttachmentSearch=remember and {key=key,tree=C.copy(tree),path=path,tpl=tpl} or nil
    if isClient() and player.transmitModData then player:transmitModData() end
end

function S.clear(player)
    player:getModData().TWAttachmentSearch=nil
    if isClient() and player.transmitModData then player:transmitModData() end
end

local lastMark,allowed
local function matches(wanted,tpl)
    if wanted.tpl then return wanted.tpl==tpl end
    if not (wanted.key and C.weapon(wanted.key) and wanted.path and wanted.tree) then return false end
    if wanted~=lastMark then
        lastMark,allowed=wanted,{}
        local slot=C.slotDefinition(wanted.key,wanted.tree,wanted.path)
        for _,candidate in ipairs(slot and slot.allowed or {}) do
            allowed[candidate]=wanted.tree[wanted.path]==candidate or C.swap(wanted.key,wanted.tree,wanted.path,candidate)~=nil
        end
    end
    return allowed[tpl]==true
end

-- The marker reads the current item data, including items generated in older saves.
function S.matchesTemplate(player,tpl)
    local wanted=mark(player)
    return type(wanted)=='table' and matches(wanted,tpl)
end

function S.matches(player,item)
    local wanted=mark(player)
    if type(wanted)~='table' then return false end
    local meta=R.meta(item)
    if meta and matches(wanted,meta.tpl) then return I.available(player,item) end
    if meta then
        for _,row in pairs(A.children(item) or {}) do
            if matches(wanted,row.tpl) then return I.available(player,item) end
        end
    elseif R.key(item) then
        for _,tpl in pairs(R.viewTree(item)) do
            if matches(wanted,tpl) then return I.available(player,item) end
        end
    end
    return false
end

return S
