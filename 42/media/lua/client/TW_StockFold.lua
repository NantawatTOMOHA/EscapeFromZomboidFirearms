-- Client timed action and inventory menu for folding and unfolding weapon stocks.
-- Synchronises the Tarkov 3P/FP hand animation with MovingWeaponParts.setStockFold.
require 'TimedActions/ISBaseTimedAction'
local SF=require('TW/StockFold')
local Anim=require('TW/AnimOptOut')
local M={toggled=0,active=setmetatable({},{__mode='k'})}
TWStockFold=M

function M.progress(player,gun)
    local st=player and M.active[player]
    if st and st.gun==gun then return st.prog end
    return nil
end

TWFoldStockAction=ISBaseTimedAction:derive('TWFoldStockAction')

function TWFoldStockAction:isValid()
    return self.character and self.gun and self.character:getPrimaryHandItem()==self.gun and SF.canFold(self.gun)
end

function TWFoldStockAction:start()
    self.startFold=SF.isFolded(self.gun) and 1.0 or 0.0
    self.targetFold=self.fold and 1.0 or 0.0
    M.active[self.character]={gun=self.gun,prog=self.startFold}
    if Anim.poses(self.character) and not (self.character.getVehicle and self.character:getVehicle()) then
        self:setOverrideHandModels(self.gun,nil)
        self.character:setVariable('TWStockFolding',true)
        self.character:setVariable('TWStockFoldDir',self.fold and 'fold' or 'unfold')
        self:setActionAnim('TWStockFold')
    end
    if self.character.playSound then self.character:playSound('TW_DeviceMode') end
end

function TWFoldStockAction:update()
    local d=self:getJobDelta()
    local prog=self.startFold+(self.targetFold-self.startFold)*d
    local st=M.active[self.character]
    if st and st.gun==self.gun then st.prog=prog end
    local api=rawget(_G,'TWMovingWeaponPartsNative')
    if api and api.setStockFold then pcall(api.setStockFold,self.character,self.gun,prog) end
end

local function clearFoldVars(player)
    if not player then return end
    M.active[player]=nil
    player:clearVariable('TWStockFolding')
    player:clearVariable('TWStockFoldDir')
end

function TWFoldStockAction:stop()
    clearFoldVars(self.character)
    local api=rawget(_G,'TWMovingWeaponPartsNative')
    if api and api.setStockFold then pcall(api.setStockFold,self.character,self.gun,self.startFold) end
    ISBaseTimedAction.stop(self)
end

function TWFoldStockAction:perform()
    clearFoldVars(self.character)
    SF.setFolded(self.character,self.gun,self.fold)
    M.toggled=M.toggled+1
    ISBaseTimedAction.perform(self)
end

function TWFoldStockAction:animEvent(event,parameter)
    if event=='TWStockFoldDone' then self:forceComplete() end
end

function TWFoldStockAction:new(character,gun,fold)
    local o=ISBaseTimedAction.new(self,character)
    o.gun=gun
    o.fold=fold==true
    o.stopOnWalk=false
    o.stopOnRun=true
    o.stopOnAim=true
    o.maxTime=50
    return o
end

function M.canFold(gun) return SF.canFold(gun) end
function M.isFolded(gun) return SF.isFolded(gun) end

function M.toggle(player,gun)
    gun=gun or (player and player:getPrimaryHandItem())
    if not (player and gun and SF.canFold(gun)) then return false end
    local want=not SF.isFolded(gun)
    if player:getPrimaryHandItem()==gun and ISTimedActionQueue and ISTimedActionQueue.add then
        ISTimedActionQueue.add(TWFoldStockAction:new(player,gun,want))
    else
        SF.setFolded(player,gun,want)
        M.toggled=M.toggled+1
    end
    return true
end

local function onFillMenu(playerNum,context,items)
    local player=getSpecificPlayer(playerNum)
    if not player or not context or not items then return end
    local list=ISInventoryPane and ISInventoryPane.getActualItems and ISInventoryPane.getActualItems(items) or items
    local seen={}
    for i=1,#list do
        local it=list[i]
        if it and not seen[it] and SF.canFold(it) then
            seen[it]=true
            local label=SF.isFolded(it) and 'Unfold Stock' or 'Fold Stock'
            context:addOption(label,player,M.toggle,it)
            break
        end
    end
end

Events.OnFillInventoryObjectContextMenu.Add(onFillMenu)
return M
