-- Loot rules of plan 0.9.x without side effects (docs/PLAN_LOOT_RU.md, section 3.3).
-- Numbers live in TW/Data/Loot (tools/loot_options.py, assets/loot.json); this file holds rules.
--
-- Loot tickets (docs/REPORT_RU.md 0.9.x): B42 rolls every entry of a loot list on its own with
-- chance = (weight * 100 * rarity + zombie density) * loot multiplier against Rand.Next(10000)
-- (ItemPickerJava.getActualSpawnChance). The density term is added to every entry, so the
-- plan's "every Tarkov item in every list" would multiply finds where zombies are dense, and
-- weights under 0.01 round up. Instead every vanilla anchor entry gets one ticket entry: a
-- representative mod item with the anchor's weight times the options. When the container is
-- filled the representative is replaced by an item drawn from the whole Tarkov distribution
-- of that kind and place (Loot.choose). Weight, density and resolution stay exactly vanilla.
local D=require('TW/Data')
local LD=require('TW/Data/Loot')
local Companions=require('TW/LootCompanions')
local Loot={data=LD}

-- Options (D12) ----------------------------------------------------------------------------
local OPTION={}
for _,o in ipairs(LD.options) do OPTION[o.id]=o end

local function sandbox()
    local vars=SandboxVars
    if type(vars)=='table' and type(vars[LD.namespace])=='table' then return vars[LD.namespace] end
    return nil
end

-- SandboxVars[LD.namespace][name]; missing, NaN or out of range -> the default clamped to min..max.
-- A boolean option is true or false; anything else is its default.
function Loot.option(name,vars)
    local o=OPTION[name]
    if not o then return nil end
    if vars==nil then vars=sandbox() end
    if o.type=='boolean' then
        local v=vars and vars[name]
        if type(v)=='boolean' then return v end
        return o.default
    end
    local v=vars and tonumber(vars[name]) or nil
    if v==nil or v~=v then v=o.default end
    if v<o.min then v=o.min elseif v>o.max then v=o.max end
    if o.type=='enum' then v=math.floor(v+0.5) end
    return v
end

function Loot.options(vars)
    if vars==nil then vars=sandbox() end
    local t={}
    for _,o in ipairs(LD.options) do t[o.id]=Loot.option(o.id,vars) end
    t._cache={}
    return t
end

local function cached(o,key,fn)
    local c=o._cache
    if not c then c={}; o._cache=c end
    local v=c[key]
    if v==nil then v=fn(); c[key]=v end
    return v
end

-- Places (section 5) -------------------------------------------------------------------------
function Loot.segments(path)
    local list={}
    for s in string.gmatch(path,'[^/]+') do list[#list+1]=s end
    return list
end

local CACHE_RULE
for _,rule in ipairs(LD.places.rules) do if rule.ctx=='caches' then CACHE_RULE=rule end end

local function matches(s,patterns)
    for _,p in ipairs(patterns) do
        if string.find(s,p) then return true end
    end
    return false
end

-- Context of a loot list path: civil, shops, gunstore, police, swat, army, caches, cachesLate.
-- Segments are read from the most specific one; the first segment a rule matches decides.
function Loot.placeOf(path)
    local segs=Loot.segments(path)
    -- Only an actually installed missing-room alias inherits its source's place policy.
    -- More-specific later segments still win; procedural, vehicle and outfit paths are untouched.
    if segs[1]=='rooms' and Loot.roomFallbacks and Loot.roomFallbacks[segs[2]] then
        segs[2]=Loot.roomFallbacks[segs[2]]
    end
    for i=#segs,1,-1 do
        local s=string.lower(segs[i])
        for _,rule in ipairs(LD.places.rules) do
            if matches(s,rule.patterns) and (rule.ctx~='cachesLate' or matches(s,CACHE_RULE.patterns)) then
                return rule.ctx
            end
        end
    end
    return 'civil'
end

function Loot.isPocket(path)
    for _,s in ipairs(Loot.segments(path)) do
        if matches(string.lower(s),LD.places.pockets) then return true end
    end
    return false
end

function Loot.isVehicle(path)
    return string.find(path,'^vehicles/')~=nil
end

function Loot.placeFactor(ctx,o)
    return o[LD.places.option[ctx]] or 1
end

function Loot.botGroup(ctx)
    return LD.places.botGroup[ctx] or 'survivor'
end

-- Weights ------------------------------------------------------------------------------------
local function calibreFactor(cal,o)
    local v=o['Cal_'..tostring(cal)]
    if v==nil then return 1 end
    return v
end
Loot.calibreFactor=calibreFactor

-- Military weapons outside military and SWAT places, the KS-23M outside police places too.
function Loot.militaryFactor(key,ctx,o)
    local w=LD.weapons[key]
    if LD.places.military[ctx] then return 1 end
    local mo=o and o.MilitaryOutside
    if mo==nil then mo=OPTION.MilitaryOutside and OPTION.MilitaryOutside.default or 1 end
    if w.military then return mo end
    if w.policeOnly and ctx~='police' then return mo end
    return 1
end

-- Scope of a draw for the NATO / Warsaw Pact sliders (they replace
-- the old PactBalance and NatoOfficial): 'loot' (general loot), 'stateLoot' (loot at the places of state
-- forces: police, SWAT, army), 'statePeople' (zombies of the police and army groups, A-Life police,
-- military and special units), 'people' (every other zombie and A-Life NPC). people: nil for loot;
-- true for what a person carries, state forces when the person's place ctx is theirs; 'state' or
-- 'other' when the person is known apart from the list's place (a zombie's inventory: its outfit).
function Loot.pactScope(ctx,people)
    local official
    if people=='state' then official=true
    elseif people=='other' then official=false
    else official=ctx~=nil and LD.places.official[ctx]==true end
    if people then return official and 'statePeople' or 'people' end
    return official and 'stateLoot' or 'loot'
end

-- The slider of a draw's scope: -pactExtreme NATO and Western weapons only ... +pactExtreme Warsaw
-- Pact weapons only, 0 half and half.
function Loot.pactBalance(ctx,o,people)
    return o[LD.pactOption[Loot.pactScope(ctx,people)]] or 0
end

-- The Warsaw Pact share of a draw's scope: 1/2 + b * pactStep, so -5
-- gives NATO 75 / Warsaw Pact 25 and -9 NATO 95 / Warsaw Pact 5; 0 at -pactExtreme, 1 at +pactExtreme.
function Loot.pactShare(ctx,o,people)
    local b=Loot.pactBalance(ctx,o,people)
    if b<=-LD.pactExtreme then return 0 end
    if b>=LD.pactExtreme then return 1 end
    return math.max(0,math.min(1,0.5+b*LD.pactStep))
end

-- Multipliers of the Warsaw Pact weight wp and the other side's weight wo of a pool: the Warsaw Pact
-- gets the share p and the pool keeps its total. A side missing from the pool: between the extremes
-- the pool stays as it is (no share to hold); at the extreme of the missing side the pool is emptied.
function Loot.sideMultipliers(p,wp,wo)
    local total=wp+wo
    if p<=0 then
        if wo>0 then return 0,total/wo end
        return 0,0
    end
    if p>=1 then
        if wp>0 then return total/wp,0 end
        return 0,0
    end
    if wp>0 and wo>0 then return p*total/wp,(1-p)*total/wo end
    return 1,1
end

-- Gives the Warsaw Pact the share p of the sided entries of a list of fresh {w=...} rows (side(e): true
-- the Warsaw Pact, false the other side, nil no side; Loot.sideMultipliers). Returns the rows left with
-- a weight and their total.
function Loot.applySides(list,p,side)
    local wp,wo=0,0
    for _,e in ipairs(list) do
        local s=side(e)
        if s==true then wp=wp+e.w elseif s==false then wo=wo+e.w end
    end
    local kp,ko=Loot.sideMultipliers(p,wp,wo)
    local out,total={},0
    for _,e in ipairs(list) do
        local s=side(e)
        if s==true then e.w=e.w*kp elseif s==false then e.w=e.w*ko end
        if e.w>0 then out[#out+1]=e; total=total+e.w end
    end
    return out,total
end

-- D10 (1.0.1): a category multiplier, like the calibre slider. A missing option
-- before that stage is neutral; the rule never admits a root absent from LD.classes.
function Loot.noTraderFactor(key,o)
    if LD.weapons[key].noTrader then return o['NoTraderWeapons'] or 1 end
    return 1
end

-- Launcher parts and shots outside military places, independently of the host (their side is shared
-- like the weapons': Loot.applySides).
function Loot.launcherOutside(ctx,o)
    if LD.places.military[ctx or 'civil'] then return 1 end
    local mo=o and o.MilitaryOutside
    if mo==nil then mo=OPTION.MilitaryOutside and OPTION.MilitaryOutside.default or 1 end
    return mo
end

local function pactRow(e) return LD.weapons[e.key].pact==true end
Loot.pactRow=pactRow

-- Weapons of a class at a place: list of {key, weight} (weight = w * military * calibre * NoTrader, the
-- NATO / Warsaw Pact share of the draw's scope given within the class: Loot.applySides) and the class
-- factor F = total / sum(m*w) (section 4.2: the calibre slider multiplies; the share keeps the total).
-- side: 0 when the slider at its extreme leaves out every weapon the class has at the place, else 1;
-- between the classes an anchor class splits into. people: weapons people carry (Loot.pactScope).
function Loot.classWeights(cls,ctx,o,people)
    return cached(o,'class:'..cls..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        local p=Loot.pactShare(ctx,o,people)
        local rows,sumM,mp,mo={},0,0,0
        for _,key in ipairs(LD.classes[cls]) do
            local m=LD.weapons[key].w*Loot.militaryFactor(key,ctx,o)
            sumM=sumM+m
            if LD.weapons[key].pact then mp=mp+m else mo=mo+m end
            rows[#rows+1]={key=key,w=m*calibreFactor(D.weapons[key].ammoKey,o)*Loot.noTraderFactor(key,o)}
        end
        local list,total=Loot.applySides(rows,p,pactRow)
        local side=(sumM<=0 or (p<=0 and mo<=0) or (p>=1 and mp<=0)) and 0 or 1
        return {list=list,total=total,F=sumM>0 and total/sumM or 0,side=side}
    end)
end

-- Classes an anchor class becomes at a place (section 4.1), shares normalized to 1.
function Loot.classShares(base,ctx)
    local split=LD.splits[base] and LD.splits[base][ctx]
    if not split then return {{cls=base,share=1}} end
    local total,list=0,{}
    for cls,v in pairs(split) do total=total+v; list[#list+1]={cls=cls,share=v} end
    for _,e in ipairs(list) do e.share=e.share/total end
    table.sort(list,function(a,b) return a.cls<b.cls end)
    return list
end

-- What a weapon ticket of anchor class `base` draws from: classes with weight share*Class*F.
-- A slider at its extreme moves the share of a class it empties to the other classes of the anchor
-- (army rifles: machine guns are all Soviet/Russian), renormalized, so the anchor's total stays the same.
-- people: the weapon a person carries (zombies, A-Life NPCs; Loot.pactScope), not loot.
function Loot.weaponDraw(base,ctx,o,people)
    return cached(o,'weapon:'..base..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        local shares,sum={},0
        for _,cs in ipairs(Loot.classShares(base,ctx)) do
            local cw=Loot.classWeights(cs.cls,ctx,o,people)
            shares[#shares+1]={cls=cs.cls,share=cs.share*cw.side,cw=cw}
            sum=sum+cs.share*cw.side
        end
        local list,total={},0
        for _,e in ipairs(shares) do
            local w=sum>0 and e.share/sum*o[LD.classOption[e.cls]]*e.cw.F or 0
            if e.cls=='launcher' and not LD.places.military[ctx] then w=w*o.MilitaryOutside end
            if w>0 and #e.cw.list>0 then list[#list+1]={cls=e.cls,w=w,items=e.cw.list,total=e.cw.total}; total=total+w end
        end
        return {list=list,total=total}
    end)
end

-- Parts and magazines from the item data (lw: loot share, assets/loot.json) ------------------
local PARTS,MAGS
local function calibresOf(item,tpl)
    local launcher=LD.launcherParts and LD.launcherParts[tpl]
    if launcher then return {launcher.calibre} end
    local set,list={},{}
    for _,key in ipairs(item.weapons or {}) do
        local cal=D.weapons[key] and D.weapons[key].ammoKey
        if cal and not set[cal] then set[cal]=true; list[#list+1]=cal end
    end
    table.sort(list)
    return list
end

local function weaponPactFraction(weapons)
    local wp,total=0,0
    for _,key in ipairs(weapons or {}) do
        local w=LD.weapons[key]
        if w then
            total=total+1
            if w.pact then wp=wp+1 end
        end
    end
    if total<=0 then return nil end
    return wp/total
end

local function buildParts()
    if PARTS then return end
    PARTS,MAGS={},{magPistol={},magRifle={}}
    if LD.magazines then
        local magTypes={}
        for full in pairs(LD.magazines) do magTypes[#magTypes+1]=full end
        table.sort(magTypes)
        for _,full in ipairs(magTypes) do
            local m=LD.magazines[full]
            local kind=m.kind or (D.ammo.calibres[m.cal] and D.ammo.calibres[m.cal].class=='pistol' and 'magPistol' or 'magRifle')
            table.insert(MAGS[kind],{type=full,tpl=m.tpl,cal=m.cal,w=m.w,pact=m.pact,tier=m.tier})
        end
    end
    local tpls={}
    for tpl,item in pairs(D.items) do if not item.isRoot and item.lw then tpls[#tpls+1]=tpl end end
    table.sort(tpls)
    for _,tpl in ipairs(tpls) do
        local item=D.items[tpl]
        if item.clip then
            if not LD.magazines then
                -- Legacy fallback when calibrated LD.magazines is absent.
                local variantCal={}
                for cal in pairs(item.variants or {}) do variantCal[cal]=true end
                local types={}
                for _,cal in ipairs(calibresOf(item)) do
                    if not variantCal[cal] then types[#types+1]={type=item.pz,cal=cal} end
                end
                for cal,full in pairs(item.variants or {}) do types[#types+1]={type=full,cal=cal} end
                table.sort(types,function(a,b) return a.type<b.type end)
                local pact=weaponPactFraction(item.weapons)
                for _,t in ipairs(types) do
                    local class=D.ammo.calibres[t.cal] and D.ammo.calibres[t.cal].class
                    local kind=class=='pistol' and 'magPistol' or 'magRifle'
                    table.insert(MAGS[kind],{type=t.type,tpl=tpl,cal=t.cal,w=item.lw/#types,pact=pact})
                end
            end
        else
            local meta=LD.partMeta and LD.partMeta[tpl]
            local group=(meta and meta.group) or (item.internalMagazine and 'other') or LD.partGroups[item.category]
            PARTS[group]=PARTS[group] or {}
            table.insert(PARTS[group],{tpl=tpl,type=item.pz,w=item.lw,cals=LD.calibreParts[item.category] and calibresOf(item,tpl) or nil})
        end
    end
    for tpl,row in pairs(LD.extraParts or {}) do
        PARTS[row.group]=PARTS[row.group] or {}
        table.insert(PARTS[row.group],{tpl=tpl,type=row.type,w=row.w,policy=row})
    end
    for _,list in pairs(PARTS) do table.sort(list,function(a,b) return a.tpl<b.tpl end) end
end
function Loot.parts(group) buildParts(); return PARTS[group] or {} end
function Loot.magazines(kind) buildParts(); return MAGS[kind] or {} end

local function partCalibre(entry,o)
    if not entry.cals or #entry.cals==0 then return 1 end
    local sum=0
    for _,cal in ipairs(entry.cals) do sum=sum+calibreFactor(cal,o) end
    return sum/#entry.cals
end

local function partModelKey(tpl)
    local mapped=LD.partModels and LD.partModels[tpl]
    if mapped then return mapped end
    local meta=LD.partMeta and LD.partMeta[tpl]
    if meta and meta.model then return meta.model end
    return tpl
end

local function partModelSqrtW(modelKey,entry)
    local partMeta=LD.partMeta
    local meta=partMeta and (partMeta[modelKey] or (entry and partMeta[entry.tpl]))
    if meta and meta.sqrtW then return meta.sqrtW end
    if entry and entry.sqrtW then return entry.sqrtW end
    local mw=LD.partModelWeights and LD.partModelWeights[modelKey]
    if mw and mw>0 then return math.sqrt(mw) end
    return math.sqrt(math.max(0,(entry and entry.w) or 0))
end

-- Build 3-step Role -> sqrt(Model) -> 1/K Colour tables.
-- Each role carries weight from LD.roleWeights (scaled by surviving sqrt mass on shelves,
-- or by average sandbox multiplier in weapon kits); within a role, models are weighted by
-- sqrtW * avgScale (with mass-preserving mountModelFactors transfer inside Mount) and
-- normalized so sum(model.w) == role.w; colour finishes share model.w equally at draw time.
local function partRoles(group,list,nominalRoleSqrt)
    local roles,byRole={},{}
    local partMeta=LD.partMeta
    for _,entry in ipairs(list) do
        local item=D.items[entry.tpl]
        local meta=partMeta and partMeta[entry.tpl]
        local name=entry.role or (meta and meta.role) or (item and item.category) or group
        local role=byRole[name]
        if not role then
            role={name=name,models={},byModel={},w=0}
            byRole[name]=role
            roles[#roles+1]=role
        end
        local modelKey=entry.model or partModelKey(entry.tpl)
        local model=role.byModel[modelKey]
        if not model then
            model={key=modelKey,variants={},w=0,sqrtW=partModelSqrtW(modelKey,entry),scaleSum=0}
            role.byModel[modelKey]=model
            role.models[#role.models+1]=model
        end
        model.variants[#model.variants+1]=entry
        local sc=entry.scale
        if sc==nil then sc=(entry.w and entry.w>0) and 1 or 0 end
        model.scaleSum=model.scaleSum+sc
    end
    table.sort(roles,function(a,b) return a.name<b.name end)
    local roleWeights=LD.roleWeights
    local mountFactors=LD.mountModelFactors
    local total=0
    for _,role in ipairs(roles) do
        table.sort(role.models,function(a,b) return a.key<b.key end)
        local rawSum,baseSqrtSum,wanted,available=0,0,0,0
        for _,model in ipairs(role.models) do
            local avgScale=#model.variants>0 and (model.scaleSum/#model.variants) or 0
            model.w=model.sqrtW*avgScale
            baseSqrtSum=baseSqrtSum+model.sqrtW
            rawSum=rawSum+model.w
            if role.name=='Mount' and mountFactors then
                local change=model.w*((mountFactors[model.key] or 1)-1)
                wanted=wanted+math.max(0,change)
                available=available+math.max(0,-change)
            end
        end
        local transfer=math.min(wanted,available)
        if transfer>0 and mountFactors then
            for _,model in ipairs(role.models) do
                local change=model.w*((mountFactors[model.key] or 1)-1)
                if change~=0 then model.w=model.w+change*transfer/(change>0 and wanted or available) end
            end
        end
        if rawSum>0 then
            local targetRoleW
            local rw=roleWeights and roleWeights[role.name]
            if rw and rw>0 then
                if nominalRoleSqrt and nominalRoleSqrt[role.name] and nominalRoleSqrt[role.name]>0 then
                    targetRoleW=rw*(rawSum/nominalRoleSqrt[role.name])
                else
                    local avgRoleScale=baseSqrtSum>0 and (rawSum/baseSqrtSum) or 1
                    targetRoleW=rw*avgRoleScale
                end
            else
                local avgRoleScale=baseSqrtSum>0 and (rawSum/baseSqrtSum) or 1
                targetRoleW=math.sqrt(#role.models)*avgRoleScale
            end
            local norm=targetRoleW/rawSum
            local start=0
            for _,model in ipairs(role.models) do
                model.w=model.w*norm
                model.start=start
                start=start+model.w
            end
            role.w=start
            total=total+role.w
        end
    end
    return roles,total
end

-- Parts of a group at a place; underbarrel launchers and hand grenades have a side, shared by the
-- slider of the draw's scope among themselves (Loot.applySides).
function Loot.groupWeights(group,o,ctx,people)
    ctx=ctx or 'civil'
    return cached(o,'group:'..group..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        if group=='handGrenades' then
            local rows,baseWeight={},0
            for _,e in ipairs(Loot.parts(group)) do
                local w=e.w
                local p=e.policy
                local pact
                if p then
                    pact=p.pact==true
                    if not LD.places.military[ctx] and (p.military or p.police and ctx~='police') then w=w*o.MilitaryOutside end
                end
                baseWeight=baseWeight+e.w
                if w>0 then rows[#rows+1]={type=e.type,tpl=e.tpl,w=w,pact=pact} end
            end
            local list,sumCW=Loot.applySides(rows,Loot.pactShare(ctx,o,people),function(e) return e.pact end)
            return {list=list,total=sumCW,F=baseWeight>0 and sumCW/baseWeight or 0,roles={},roleWeight=sumCW}
        end
        local rows,nominalModels={},{}
        local partMeta=LD.partMeta
        for _,e in ipairs(Loot.parts(group)) do
            local item=D.items[e.tpl]
            local meta=partMeta and partMeta[e.tpl]
            local roleName=(meta and meta.role) or (item and item.category) or group
            local modelKey=partModelKey(e.tpl)
            local sqrtW=partModelSqrtW(modelKey,e)
            nominalModels[roleName]=nominalModels[roleName] or {}
            if not nominalModels[roleName][modelKey] then
                nominalModels[roleName][modelKey]=sqrtW
            end
            local scale=partCalibre(e,o)
            local launcher=LD.launcherParts and LD.launcherParts[e.tpl]
            local pact
            if launcher then
                pact=launcher.pact==true
                scale=scale*Loot.launcherOutside(ctx,o)
            elseif e.policy then
                local p=e.policy
                pact=p.pact==true
                if not LD.places.military[ctx] and (p.military or p.police and ctx~='police') then scale=scale*o.MilitaryOutside end
            end
            local w=sqrtW*scale
            if w>0 then
                rows[#rows+1]={type=e.type,tpl=e.tpl,w=w,scale=scale,sqrtW=sqrtW,role=roleName,model=modelKey,pact=pact}
            end
        end
        local nominalRoleSqrt,baseWeight={},0
        local roleWeights=LD.roleWeights
        for roleName,models in pairs(nominalModels) do
            local sumSqrt,count=0,0
            for _,sw in pairs(models) do sumSqrt=sumSqrt+sw; count=count+1 end
            nominalRoleSqrt[roleName]=sumSqrt
            local rw=roleWeights and roleWeights[roleName]
            baseWeight=baseWeight+((rw and rw>0) and rw or math.sqrt(count))
        end
        local list,sumCW=Loot.applySides(rows,Loot.pactShare(ctx,o,people),function(e) return e.pact end)
        for _,e in ipairs(list) do
            if e.pact~=nil and e.sqrtW and e.sqrtW>0 then e.scale=e.w/e.sqrtW end
        end
        local roles,roleWeight=partRoles(group,list,nominalRoleSqrt)
        return {list=list,total=sumCW,F=baseWeight>0 and roleWeight/baseWeight or 0,roles=roles,roleWeight=roleWeight}
    end)
end

function Loot.partDraw(kind,o,ctx,people)
    ctx=ctx or 'civil'
    return cached(o,'part:'..kind..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        local split,sum=LD.partSplits[kind],0
        for _,v in pairs(split) do sum=sum+v end
        local groups={}
        for group in pairs(split) do groups[#groups+1]=group end
        table.sort(groups)
        local list,total={},0
        for _,group in ipairs(groups) do
            local gw=Loot.groupWeights(group,o,ctx,people)
            local w=split[group]/sum*o[LD.partOption[group]]*gw.F
            if w>0 and #gw.list>0 then
                list[#list+1]={group=group,w=w,items=gw.list,total=gw.total,roles=gw.roles,roleWeight=gw.roleWeight}
                total=total+w
            end
        end
        return {list=list,total=total}
    end)
end

-- Detachable magazines on shelves: applies calibre sliders and NATO / Warsaw Pact balance
-- (p * share + (1 - p) * (1 - share)) while preserving total anchor budget when non-empty.
function Loot.magazineDraw(kind,o,ctx,people)
    ctx=ctx or 'civil'
    return cached(o,'mag:'..kind..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        local share=Loot.pactShare(ctx,o,people)
        local list,sumW,sumBefore,sumAfter={},0,0,0
        for _,e in ipairs(Loot.magazines(kind)) do
            local base=e.w*calibreFactor(e.cal,o)
            sumW=sumW+e.w
            sumBefore=sumBefore+base
            local p=e.pact
            local pf=p~=nil and (p*share+(1-p)*(1-share)) or 1
            local w=base*pf
            if w>0 then
                list[#list+1]={type=e.type,tpl=e.tpl,cal=e.cal,tier=e.tier,pact=e.pact,w=w}
                sumAfter=sumAfter+w
            end
        end
        if sumAfter>0 then
            local scale=sumBefore/sumAfter
            for _,e in ipairs(list) do e.w=e.w*scale end
            return {list=list,total=sumBefore,F=sumW>0 and sumBefore/sumW or 0}
        end
        return {list={},total=0,F=0}
    end)
end

-- Rounds ---------------------------------------------------------------------------------------
-- Rounds of a calibre that may spawn: context-weighted (civil vs state places via
-- LD.ammoRoleCtx, dividing role weight by roleCount and normalizing present special roles
-- to S_total; world weights when ctx is nil), and strictly plain rows when PlainAmmo is on.
function Loot.rows(cal,o,ctx)
    local cfg=LD.ammoRoleCtx
    local bucket
    if ctx~=nil and cfg and cfg.civil and cfg.state then
        bucket=(cfg.statePlaces and cfg.statePlaces[ctx]) and 'state' or 'civil'
    end
    local cacheKey=bucket and ('rows:'..cal..':'..bucket) or ('rows:'..cal)
    return cached(o,cacheKey,function()
        local list=LD.rounds[cal]
        if not list then return nil end
        local weighted=list
        if bucket then
            local isLauncher=false
            for _,r in ipairs(list) do if r.launcher then isLauncher=true; break end end
            if not isLauncher then
                local profile=cfg[bucket]
                local roleMap=profile.roles or profile.bullet
                local ordinary=cfg.ordinary or {STD=true,BUCK=true}
                local counts,specialSeen,rawS={},{},0
                for _,r in ipairs(list) do
                    local role=r.role
                    counts[role]=(counts[role] or 0)+1
                    if not ordinary[role] and not specialSeen[role] then
                        specialSeen[role]=true
                        local rw=roleMap and roleMap[role]
                        if rw and rw>0 then rawS=rawS+rw end
                    end
                end
                local sTotal=profile.sTotal or 0
                weighted={}
                for _,r in ipairs(list) do
                    local row={}
                    for k,v in pairs(r) do row[k]=v end
                    local role=r.role
                    local rc=r.roleCount or counts[role] or 1
                    local rw=roleMap and roleMap[role]
                    if rw and rw>0 then
                        if ordinary[role] then row.w=rw/rc
                        elseif rawS>0 then row.w=(rw*sTotal/rawS)/rc end
                    end
                    weighted[#weighted+1]=row
                end
            end
        end
        if o.PlainAmmo~=true then return weighted end
        local out={}
        for _,r in ipairs(weighted) do if r.launcher or r.plain then out[#out+1]=r end end
        return #out>0 and out or weighted
    end)
end

-- The ordinary round of a calibre whose vanilla item is the mod's ordinary round: the
-- vanilla item with VanillaAmmo 1-2, the mod's own copy with 3.
local function ordinary(row,o,form)
    if row.vanilla and o.VanillaAmmo==3 then return form=='loose' and row.own.type or row.own.box end
    return form=='loose' and row.type or row.box
end

function Loot.stdRow(cal,o)
    local rows=Loot.rows(cal,o)
    return rows and rows[1] or nil
end

-- Round item type -> {cal=..., row=..., form='loose'|'box'} for loose rounds, packs and the mod's
-- own copies of a vanilla ordinary round. Used by the container sweep of "Only plain rounds"
-- (TW_LootFill): ammunition the engine makes for a loot weapon carries the calibre's primary
-- round, which for a few calibres is not the plain one.
local ROUND_OF
function Loot.roundOf(ft)
    if not ROUND_OF then
        ROUND_OF={}
        for cal,rows in pairs(LD.rounds) do
            for _,r in ipairs(rows) do
                ROUND_OF[r.type]={cal=cal,row=r,form='loose'}
                ROUND_OF[r.box]={cal=cal,row=r,form='box'}
                if r.own then
                    ROUND_OF[r.own.type]={cal=cal,row=r,form='loose'}
                    ROUND_OF[r.own.box]={cal=cal,row=r,form='box'}
                end
            end
        end
    end
    return ROUND_OF[ft]
end

function Loot.stdRound(cal,o)
    local row=Loot.stdRow(cal,o)
    return row and ordinary(row,o,'loose') or nil
end

function Loot.stdBox(cal,o)
    local row=Loot.stdRow(cal,o)
    return row and ordinary(row,o,'box') or nil
end

-- Item of a round row in a form (loose, box, carton).
function Loot.roundItem(row,form,o)
    return ordinary(row,o,form=='loose' and 'loose' or 'box')
end

-- Rounds an anchor of vanilla calibre vc draws from: {cal,row,w} with context-aware role
-- shares (Loot.rows), calibre multipliers and NATO / Warsaw Pact scaling (LD.calibrePact).
-- With vanilla ammunition on, the anchor itself is the ordinary round of its own calibre, so
-- that pair is left out. Launcher shots share their sides via Loot.applySides.
function Loot.ammoDraw(vc,o,ctx,people)
    ctx=ctx or 'civil'
    return cached(o,'ammo:'..vc..':'..ctx..':'..Loot.pactScope(ctx,people),function()
        local rule=LD.vanillaCalibre[vc]
        if not rule then return {list={},total=0} end
        local exclude=rule.own~=nil and o.VanillaAmmo~=3
        local cals,sum={},0
        for cal,s in pairs(rule.shares) do
            if LD.rounds[cal] then cals[#cals+1]=cal; sum=sum+s end
        end
        table.sort(cals)
        if sum<=0 then return {list={},total=0} end
        local share=Loot.pactShare(ctx,o,people)
        local calPact=LD.calibrePact
        local normalRows,launcherRows={},{}
        local normalBefore,normalAfter=0,0
        for _,cal in ipairs(cals) do
            local list=Loot.rows(cal,o,ctx)
            if list and #list>0 then
                local rw=0
                for _,r in ipairs(list) do rw=rw+r.w end
                local cf=calibreFactor(cal,o)
                local p=calPact and calPact[cal]
                local pf=p~=nil and (p*share+(1-p)*(1-share)) or 1
                for _,r in ipairs(list) do
                    local baseW=rw>0 and (rule.shares[cal]/sum*cf*r.w/rw) or 0
                    if r.launcher then
                        local w=baseW*(o['ClassLauncher'] or 1)*Loot.launcherOutside(ctx,o)
                        if w>0 then launcherRows[#launcherRows+1]={cal=cal,row=r,w=w} end
                    elseif baseW>0 and not (exclude and cal==rule.own and r.vanilla) then
                        normalBefore=normalBefore+baseW
                        local w=baseW*pf
                        if w>0 then
                            normalRows[#normalRows+1]={cal=cal,row=r,w=w}
                            normalAfter=normalAfter+w
                        end
                    end
                end
            end
        end
        local list,total={},0
        if normalAfter>0 then
            local scale=normalBefore/normalAfter
            for _,e in ipairs(normalRows) do
                e.w=e.w*scale
                list[#list+1]=e
                total=total+e.w
            end
        end
        if #launcherRows>0 then
            local lList,lTotal=Loot.applySides(launcherRows,share,function(e) return e.row.pact==true end)
            for _,e in ipairs(lList) do
                list[#list+1]=e
                total=total+e.w
            end
        end
        return {list=list,total=total}
    end)
end

-- Tickets ------------------------------------------------------------------------------------
-- Ticket of one vanilla anchor entry: representative type and weight, or nil. The pockets of a
-- zombie (flags.pocket) are drawn as what people carry (Loot.pactScope).
function Loot.ticket(name,weight,ctx,flags,o)
    local a=LD.anchors[name]
    if not a then return nil end
    local people=flags.pocket and true or nil
    local f
    if a.family=='weapon' then f=o.Guns*Loot.weaponDraw(a.kind,ctx,o,people).total
    elseif a.family=='part' then f=o.Parts*Loot.partDraw(a.kind,o,ctx,people).total
    elseif a.family=='magazine' then f=o.Magazines*Loot.magazineDraw(a.kind,o,ctx,people).F
    else f=o.Ammo*Loot.ammoDraw(a.vc,o,ctx,people).total end
    local w=weight*f*o.Loot*Loot.placeFactor(ctx,o)*(flags.vehicle and o.Vehicles or 1)*(flags.pocket and o.ZombiePockets or 1)
    if not (w>0) then return nil end
    return LD.reps[a.kind][ctx],w,a
end

local function baseName(name)
    if type(name)~='string' then return nil end
    local s=string.gsub(name,'^Base%.','')
    return s
end
Loot.baseName=baseName

-- Tickets of one loot list (items = {type, weight, ...}) at a path: {{type, weight}, ...}.
function Loot.plan(items,path,o)
    local ctx=Loot.placeOf(path)
    local flags={vehicle=Loot.isVehicle(path),pocket=Loot.isPocket(path)}
    local out={}
    for i=1,#items-1,2 do
        local name,w=baseName(items[i]),tonumber(items[i+1])
        if name and w and w>0 then
            local rep,tw=Loot.ticket(name,w,ctx,flags,o)
            if rep then out[#out+1]={rep,tw} end
        end
    end
    return out,ctx
end

-- Anchor entries of a list by kind: {kind = weight sum}.
function Loot.anchors(items)
    local sums={}
    for i=1,#items-1,2 do
        local a=LD.anchors[baseName(items[i]) or '']
        local w=tonumber(items[i+1])
        if a and w then sums[a.kind]=(sums[a.kind] or 0)+w end
    end
    return sums
end

-- Kind -> {family, vc, form} (one anchor of the kind carries them all).
local KINDS={}
for _,anchor in pairs(LD.anchors) do KINDS[anchor.kind]=anchor end
function Loot.kindInfo(kind) return KINDS[kind] end

-- Order of a loot list (AmmoFirst, AttachmentsFirst): the engine rolls the entries in
-- order and adds an item only while the container has room for it. Rank of an entry: 1
-- ammunition first, 2 parts and magazines first, 3 everything else, 4 a category after the
-- weapons. Tickets and vanilla anchors of the same family share the rank.
function Loot.family(name)
    local t=LD.tickets[name]
    if t then return KINDS[t.kind] and KINDS[t.kind].family end
    local a=LD.anchors[baseName(name) or '']
    return a and a.family
end

function Loot.rank(name,o)
    local f=Loot.family(name)
    if f=='ammo' then return o.AmmoFirst and 1 or 4 end
    if f=='part' or f=='magazine' then return o.AttachmentsFirst and 2 or 4 end
    return 3
end

-- Stable reorder of a well-formed list by rank; returns how many entries changed place.
function Loot.order(items,o)
    local buckets={{},{},{},{}}
    for i=1,#items-1,2 do
        local bucket=buckets[Loot.rank(items[i],o)]
        bucket[#bucket+1]=items[i]
        bucket[#bucket+1]=items[i+1]
    end
    local moved,n=0,0
    for _,bucket in ipairs(buckets) do
        for j=1,#bucket,2 do
            n=n+2
            if items[n-1]~=bucket[j] or items[n]~=bucket[j+1] then moved=moved+1 end
            items[n-1]=bucket[j]
            items[n]=bucket[j+1]
        end
    end
    return moved
end

-- Draws ----------------------------------------------------------------------------------------
local function pick(list,total,rng)
    local r=rng()*total
    for _,e in ipairs(list) do
        r=r-e.w
        if r<0 then return e end
    end
    return list[#list]
end
Loot.pick=pick

local function partModel(role,rng,seen)
    -- A rotated uniform rank stays uniform. Successive rolls visit distant
    -- model intervals without changing rare-model probabilities. Fresh ranks
    -- keep duplicates possible; different colours occupy the same interval.
    local prior=seen and seen[role.name]
    local rank=prior and rng()<0.90 and (prior+0.618033988749895)%1 or rng()
    local draw=rank*role.w
    for _,model in ipairs(role.models) do
        if draw<model.start+model.w then return model,rank end
    end
    return role.models[#role.models],rank
end

local function ordinaryPart(roles,total,rng,seen)
    local role=pick(roles,total,rng)
    local model,rank=partModel(role,rng,seen)
    local n=#model.variants
    local entry=model.variants[n>1 and math.min(n,math.floor(rng()*n)+1) or 1]
    if seen then seen[role.name]=rank end
    return role,model,entry,rank
end

-- Kit parts already passed this gun's own allowed-slot and support policy.
-- Group into 3-step Role -> sqrt(Model) -> 1/K Colour tables without raw-sum group skew.
function Loot.kitPartRoles(list)
    return partRoles('kit',list,nil)
end
function Loot.pickKitPart(roles,total,rng,seen)
    local role,_,entry,rank=ordinaryPart(roles,total,rng,seen)
    return entry,role.name,rank
end

local SHELF_PART_GROUPS={'optics','light','suppressor','other','launcher'}

-- Cross-group shelf attachment draw using 3-step Role -> sqrt(Model) -> 1/K Colour
-- across all non-grenade attachment groups, respecting Parts*, MilitaryOutside and Pact*.
function Loot.shelfPartDraw(ctx,o,people)
    ctx=ctx or 'civil'
    return cached(o,'shelfPart:'..ctx..':'..Loot.pactScope(ctx,people),function()
        if (o.Parts or 0)<=0 then return {list={},total=0} end
        local list,total={},0
        for _,group in ipairs(SHELF_PART_GROUPS) do
            local optMult=o[LD.partOption[group]] or 0
            if optMult>0 then
                local gw=Loot.groupWeights(group,o,ctx,people)
                local w=gw.roleWeight*optMult
                if w>0 and #gw.roles>0 then
                    list[#list+1]={group=group,w=w,items=gw.list,total=gw.total,roles=gw.roles,roleWeight=gw.roleWeight}
                    total=total+w
                end
            end
        end
        return {list=list,total=total}
    end)
end

-- Draw one shelf attachment for post-kit container boosts, coupled through Companions.pick
-- and anti-repeat seen. Returns a choice table compatible with LootItems.create and
-- TW_LootAssemblies.record, or nil when Parts or all groups are disabled.
function Loot.pickShelfPart(ctx,o,rng,seen,people)
    ctx=ctx or 'civil'
    o=o or Loot.options()
    rng=rng or Loot.rng
    local draw=Loot.shelfPartDraw(ctx,o,people)
    if draw.total<=0 then return nil end
    local g=pick(draw.list,draw.total,rng)
    local role,model,e,pending,loose,rank=Companions.pick(seen,g,o,ctx..':'..Loot.pactScope(ctx,people),rng)
    if not e then
        role,model,e=ordinaryPart(g.roles,g.roleWeight,rng,seen)
        local reserve=seen and LD.looseMountReserve[e.tpl]
        loose=reserve and rng()<reserve or false
    elseif seen then
        seen[role.name]=rank
    end
    if pending then pending[g.group]={group=g,tpl=e.tpl,loose=loose} end
    return {type=e.type,tpl=e.tpl,role=role.name,model=model.key,keepLoose=loose,count=1,kind=g.group,ctx=ctx,group=g.group}
end

function Loot.isTicket(fullType)
    return LD.tickets[fullType]~=nil
end

-- What a representative becomes: {type=..., count=n, weapon=key, cal=..., kind=..., ctx=...}
-- or nil when the options now exclude everything of its kind. people: drawn into the inventory of a
-- person (the pockets and bags of a zombie; Loot.pactScope), else loot.
function Loot.choose(rep,o,rng,people,seen)
    local t=LD.tickets[rep]
    if not t then return nil end
    return Loot.chooseKind(t.kind,t.ctx,o,rng,nil,people,seen)
end

-- Replacement of a vanilla item of an anchor kind (engine-made ammunition, world stories).
-- noVanilla: never a vanilla item (VanillaAmmo 2 keeps the vanilla ordinary round as it is).
function Loot.replacement(name,ctx,o,rng,noVanilla,people,seen)
    local a=LD.anchors[baseName(name) or '']
    if not a then return nil end
    return Loot.chooseKind(a.kind,ctx or 'civil',o,rng,noVanilla,people,seen)
end

function Loot.chooseKind(kind,ctx,o,rng,noVanilla,people,seen)
    local a=Loot.kindInfo(kind)
    if a.family=='weapon' then
        local draw=Loot.weaponDraw(kind,ctx,o,people)
        if draw.total<=0 then return nil end
        local cls=pick(draw.list,draw.total,rng)
        local e=pick(cls.items,cls.total,rng)
        return {type=D.weapons[e.key].pz,weapon=e.key,count=1,kind=kind,ctx=ctx,class=cls.cls,people=people}
    elseif a.family=='part' then
        local draw=Loot.partDraw(kind,o,ctx,people)
        if draw.total<=0 then return nil end
        local g=pick(draw.list,draw.total,rng)
        if g.group=='handGrenades' then
            local e=pick(g.items,g.total,rng)
            return {type=e.type,tpl=e.tpl,count=1,kind=kind,ctx=ctx,group=g.group}
        end
        local role,model,e,pending,loose,rank=Companions.pick(seen,g,o,(ctx or 'civil')..':'..Loot.pactScope(ctx,people),rng)
        if not e then
            role,model,e=ordinaryPart(g.roles,g.roleWeight,rng,seen)
            local reserve=seen and LD.looseMountReserve[e.tpl]
            loose=reserve and rng()<reserve or false
        elseif seen then
            seen[role.name]=rank
        end
        if pending then pending[g.group]={group=g,tpl=e.tpl,loose=loose} end
        return {type=e.type,tpl=e.tpl,role=role.name,model=model.key,keepLoose=loose,count=1,kind=kind,ctx=ctx,group=g.group}
    elseif a.family=='magazine' then
        local draw=Loot.magazineDraw(kind,o,ctx,people)
        if draw.total<=0 then return nil end
        local e=pick(draw.list,draw.total,rng)
        return {type=e.type,tpl=e.tpl,cal=e.cal,tier=e.tier,count=1,kind=kind,ctx=ctx}
    end
    local draw=Loot.ammoDraw(a.vc,o,ctx,people)
    if noVanilla and o.VanillaAmmo~=3 then
        local list,total={},0
        for _,e in ipairs(draw.list) do
            if not e.row.vanilla then list[#list+1]=e; total=total+e.w end
        end
        draw={list=list,total=total}
    end
    if draw.total<=0 then return nil end
    local e=pick(draw.list,draw.total,rng)
    return {type=Loot.roundItem(e.row,a.form,o),cal=e.cal,role=e.row.role,count=a.form=='carton' and LD.cartonBoxes or 1,kind=kind,ctx=ctx,form=a.form}
end

-- Vanilla firearms and ammunition (D10) -----------------------------------------------------------
local VANILLA={}
for set,names in pairs(LD.vanilla) do
    if set~='toys' then for _,n in ipairs(names) do VANILLA[n]=set end end
end
function Loot.vanillaSet(name)
    return VANILLA[baseName(name) or '']
end

-- The vanilla option value that governs a vanilla item set: ammunition by VanillaAmmo,
-- weapon parts by VanillaParts (the "Like vanilla firearms" value - LD.vanillaPartsLike - means
-- VanillaFirearms, the behaviour before the option existed), firearms and magazines by VanillaFirearms.
function Loot.vanillaValue(set,o)
    if set=='ammo' then return o.VanillaAmmo end
    if set=='parts' then
        local v=o.VanillaParts
        if v==nil or v==LD.vanillaPartsLike then return o.VanillaFirearms end
        return v
    end
    return o.VanillaFirearms
end

-- 1 / 0.5 / 0 for a vanilla item by its set's option (Loot.vanillaValue); nil for other items.
function Loot.vanillaFactor(name,o)
    local set=VANILLA[baseName(name) or '']
    if not set then return nil end
    local v=Loot.vanillaValue(set,o)
    if v==1 then return 1 elseif v==2 then return 0.5 end
    return 0
end

-- Vanilla attachments the game put on a vanilla firearm: 2 removes
-- each with probability 0.5, 3 removes all, 1 and "Like vanilla firearms" leave the weapon as it is
-- (the behaviour before the option). The engine attaches them at loot time from SuburbsDistributions.
-- WeaponUpgrades and the story upgrades of RandomizedBuildingBase (ItemPickerJava.DoWeaponUpgrade,
-- addWeapon and rollWeaponUpgrades), so they are not loot list entries and no ticket can replace them.
-- Called on a freshly filled container (TW_LootFill) and by the world replacer (TW_LootWorld); the
-- ModData mark keeps a weapon from being rolled twice by the two passes. Returns how many were removed.
function Loot.stripVanillaParts(item,o,rng)
    local v=o.VanillaParts
    if v~=2 and v~=3 then return 0 end
    if not item or not instanceof(item,'HandWeapon') then return 0 end
    if Loot.vanillaSet(item:getFullType())~='firearms' then return 0 end
    local md=item:getModData()
    if md.TWVanillaParts==v then return 0 end
    md.TWVanillaParts=v
    local parts=item.getAllWeaponParts and item:getAllWeaponParts()
    if not parts then return 0 end
    local list={}
    for i=0,parts:size()-1 do list[#list+1]=parts:get(i) end
    if #list==0 then return 0 end
    rng=rng or Loot.rng
    local n=0
    for _,part in ipairs(list) do
        if v==3 or rng()<0.5 then
            item:detachWeaponPart(part)
            n=n+1
        end
    end
    return n
end

function Loot.rng()
    return ZombRand(1000000)/1000000
end

return Loot
