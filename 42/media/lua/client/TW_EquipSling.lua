-- Two-handed shoulder-sling equip/stow routing for rifles, shotguns, SMGs, DMRs, snipers and LMGs.
-- Sets TWEquipSling ("rifle" | "heavy") before AttachItem / DetachItem enters AnimSets so both
-- stowing and drawing from empty hands use the weighted two-handed shoulder-sling clips.
local C=require('TW/Core')
local R=require('TW/Runtime')
local Anim=require('TW/AnimOptOut')
local M={installed=false,active=0}
TWEquipSling=M

local HEAVY_KEYS={
    PKM=true,PKP=true,M60E6=true,M60E6FDE=true,MK43=true,RPD=true,RPDN=true,
    M82A1=true,AXMC=true,MK18MJOLNIR=true,TRGM10=true,AK50=true,
}

local function slingVariant(item)
    local key=item and R.key(item)
    if not key then return nil end
    local w=C.data and C.data.weapons and C.data.weapons[key]
    if not w or w.kind=='handgun' or w.kind=='revolver' then return nil end
    if HEAVY_KEYS[key] or w.kind=='belt' then return 'heavy' end
    return 'rifle'
end
M.variantFor=slingVariant

local function clearVar(player)
    if player and player.clearVariable then player:clearVariable('TWEquipSling') end
end

local function wrap(class,itemField)
    if not class or class.twEquipSlingWrapped then return end
    class.twEquipSlingWrapped=true
    local start,stop,perform=class.start,class.stop,class.perform
    function class:start()
        local player=self.character
        local item=self[itemField]
        local v=player and item and Anim.poses(player)
            and not (player.getVehicle and player:getVehicle())
            and slingVariant(item) or nil
        if v and player.setVariable then
            player:setVariable('TWEquipSling',v)
            self.twEquipSling=v
            M.active=M.active+1
        end
        return start(self)
    end
    function class:stop()
        if self.twEquipSling then clearVar(self.character);self.twEquipSling=nil end
        return stop(self)
    end
    function class:perform()
        if self.twEquipSling then clearVar(self.character);self.twEquipSling=nil end
        return perform(self)
    end
end

local function install()
    if M.installed then return end
    pcall(require,'TimedActions/ISEquipWeaponAction')
    pcall(require,'TimedActions/ISAttachItemHotbar')
    pcall(require,'TimedActions/ISDetachItemHotbar')
    pcall(require,'TimedActions/ISUnequipAction')
    wrap(rawget(_G,'ISEquipWeaponAction'),'item')
    wrap(rawget(_G,'ISAttachItemHotbar'),'item')
    wrap(rawget(_G,'ISDetachItemHotbar'),'item')
    wrap(rawget(_G,'ISUnequipAction'),'item')
    M.installed=true
end

Events.OnGameBoot.Add(install)
Events.OnGameStart.Add(install)
install()
return M
