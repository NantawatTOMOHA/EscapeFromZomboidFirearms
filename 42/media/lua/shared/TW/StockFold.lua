-- Shared folding-stock state and capability lookup across all 50 folding-stock weapons.
-- Drives md.TW.folded (read by TW/Grips.lua and TW_MovingWeaponParts.lua) and MovingWeaponParts.setStockFold.
local C=require('TW/Core')
local R=require('TW/Runtime')
local M={}
TWStockFoldShared=M

-- Direct-pivot folding stock slots (mounted stock pivots at its slot origin).
M.DIRECT_SLOTS={
    ['9A91']='mod_stock_000',
    AK101='mod_stock',AK102='mod_stock',AK103='mod_stock',AK104='mod_stock',AK105='mod_stock',
    AK12='mod_stock_001',AK308='mod_stock_001',AK74M='mod_stock',
    AKS74='mod_stock',AKS74N='mod_stock',AKS74U='mod_stock',AKS74UB='mod_stock',AKS74UN='mod_stock',
    ASVAL='mod_stock',DVL10='mod_stock',G36='mod_stock',
    MP9='mod_stock',MP9N='mod_stock',PP1901='mod_stock',SAIGA9='mod_stock',
    RPK16='mod_stock_001',SAIGA12CHAMP='mod_stock',SAIGA12K='mod_stock',SAIGA12KFA='mod_stock',
    SR2M='mod_stock',SR3M='mod_stock',SVDS='mod_stock',TKPD='mod_stock',
    UMP45='mod_stock',VALMOD4='mod_stock',VECTOR45='mod_stock',VECTOR9='mod_stock',
}

-- Integral receiver folding stocks (always foldable when weapon is assembled).
M.INTEGRAL={KEDR=true,KEDRB=true,PP9KLIN=true,FN40GL=true}

-- Multi-bone split folding/retracting stock part templates (stationary mount + moving arm).
M.SPLIT_STOCKS={
    ['61816734d8e3106d9806c1f3']=true, -- SCAR black
    ['61825d06d92c473c770215de']=true, -- SCAR FDE
    ['59ff3b6a86f77477562ff5ed']=true, -- AKMS
    ['5abcd472d8ce8700166032ae']=true, -- AKMSN
    ['5bcf0213d4351e0085327c17']=true, -- MP7A1
    ['5bd704e7209c4d00d7167c31']=true, -- MP7A2
    ['673cb212e695740be0047a46']=true, -- TRG M10
    ['6699249f3c4fda6471005cba']=true, -- UZI Type 5
    ['668032ba74b8f2050c0b917d']=true, -- UZI PRO Stabilizing Brace
    ['66867310f3734a938b077f79']=true, -- UZI PRO SBR buttstock
    ['6686717ffb75ee4a5e02eb19']=true, -- UZI PRO A3 Tactical Modular Folding Brace
}

-- Additional weapons whose stock folds when a folding/retracting stock attachment is installed.
M.SPLIT_WEAPONS={
    MK16='mod_stock',MK16FDE='mod_stock',MK17='mod_stock',SCARH='mod_stock',X17='mod_stock',
    AKMS='mod_stock_akms',AKMSN='mod_stock_akms',
    MP7A1='mod_stock',MP7A2='mod_stock',
    TRGM10='mod_stock',UZI='mod_stock',UZIPROSMG='mod_stock',UZIPROPISTOL='mod_stock',
}

function M.canFold(gun)
    local key=gun and R.key(gun)
    if not key then return false end
    key=C.referenceKey(key)
    if M.INTEGRAL[key] then return true end
    local tree=R.tree(gun)
    if not tree then return false end
    local dslot=M.DIRECT_SLOTS[key]
    if dslot and tree[dslot] then return true end
    local sslot=M.SPLIT_WEAPONS[key]
    if sslot then
        if tree[sslot] and M.SPLIT_STOCKS[tree[sslot]] then return true end
        local sub=tree[sslot..'/mod_stock_000']
        if sub and M.SPLIT_STOCKS[sub] then return true end
    end
    return false
end

function M.isFolded(gun)
    if not gun then return false end
    local md=gun:getModData()
    return (md and md.TW and md.TW.folded==true) or (md and md.TWFolded==true)
end

function M.setFolded(player,gun,folded)
    if not gun then return false end
    local md=gun:getModData()
    md.TW=md.TW or {}
    md.TW.folded=folded==true
    md.TWFolded=folded==true
    local api=rawget(_G,'TWMovingWeaponPartsNative')
    if api and api.setStockFold and player then
        pcall(api.setStockFold,player,gun,folded and 1.0 or 0.0)
    end
    local wl=rawget(_G,'TWWeaponLength')
    if wl and wl.invalidate then pcall(wl.invalidate,gun) end
    return true
end

return M
