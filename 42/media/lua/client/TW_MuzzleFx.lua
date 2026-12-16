-- Tarkov muzzle effects (TW/MuzzleFx): loaded on the client.
require('TW/MuzzleFx')
-- The option "Smoke of shots": off, no shot seen by this
-- player emits smoke - the fumes at the muzzle, the smoke of muzzle devices and the barrel's smoke trail
-- (TWZB.muzzleSmoke). The flash, sparks, light and heat stay. A viewer setting, never synchronised.
require('TW_Tactical')
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
local optSmoke=options:addTickBox('ShotSmoke',getText('UI_TW_ShotSmoke'),true,getText('UI_TW_ShotSmoke_tooltip'))
local optHeat=options:addTickBox('BarrelHeat',getText('UI_TW_BarrelHeat'),true,getText('UI_TW_BarrelHeat_tooltip'))
local optFlash=options:addTickBox('ShotFlash',getText('UI_TW_ShotFlash'),true,getText('UI_TW_ShotFlash_tooltip'))
local optSparks=options:addTickBox('ShotSparks',getText('UI_TW_ShotSparks'),true,getText('UI_TW_ShotSparks_tooltip'))
local optLight=options:addTickBox('ShotLight',getText('UI_TW_ShotLight'),true,getText('UI_TW_ShotLight_tooltip'))
local optParticles=options:addTickBox('ImpactParticles',getText('UI_TW_ImpactParticles'),true,getText('UI_TW_ImpactParticles_tooltip'))
local optDecals=options:addTickBox('ImpactDecals',getText('UI_TW_ImpactDecals'),true,getText('UI_TW_ImpactDecals_tooltip'))
local S={}
TWShotSmoke=S

function S.update()
    local zb=rawget(_G,'TWZB')
    local on=(optSmoke or options:getOption('ShotSmoke')):getValue()==true
    if type(zb)=='table' then
        if zb.muzzleSmoke and S.sent~=on then zb.muzzleSmoke(on);S.sent=on end
        if zb.muzzleEffects then
            local flash=(optFlash or options:getOption('ShotFlash')):getValue()==true
            local sparks=(optSparks or options:getOption('ShotSparks')):getValue()==true
            local light=(optLight or options:getOption('ShotLight')):getValue()==true
            local heat=(optHeat or options:getOption('BarrelHeat')):getValue()==true
            local mask=(flash and 1 or 0)+(sparks and 2 or 0)+(light and 4 or 0)+(heat and 8 or 0)
            if S.muzzleSent~=mask then zb.muzzleEffects(flash,sparks,light,heat);S.muzzleSent=mask end
        end
    end
    local impact=rawget(_G,'TWImpactFx')
    if type(impact)=='table' and impact.visualOptions then
        local particles=(optParticles or options:getOption('ImpactParticles')):getValue()==true
        local decals=(optDecals or options:getOption('ImpactDecals')):getValue()==true
        local mask=(particles and 1 or 0)+(decals and 2 or 0)
        if S.impactSent~=mask then impact.visualOptions(particles,decals);S.impactSent=mask end
    end
end

Events.OnTickEvenPaused.Add(S.update)
Events.OnGameStart.Add(S.update)
return S
