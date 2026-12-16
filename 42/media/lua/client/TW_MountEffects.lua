-- Client wiring for weapon-mounting and bipod options, transient recoil/sway/stamina sync, and HUD hint.
require('ISUI/ISPanel')
require('TW_Tactical')
require('TW_FirstPersonRecoil')

local Mount = require('TW/Mount')
local MountOptions = require('TW/MountOptions')
local MountEffects = require('TW/MountEffects')

local options = PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms') or PZAPI.ModOptions:create('EscapeFromZomboidFirearms', 'Escape From Zomboid Firearms')
local optMounting = options:addTickBox('WeaponMounting', getText('UI_TW_WeaponMounting'), true, getText('UI_TW_WeaponMounting_tooltip'))
local optBipods = options:addTickBox('WeaponBipods', getText('UI_TW_WeaponBipods'), true, getText('UI_TW_WeaponBipods_tooltip'))
local optAuto = options:addTickBox('AutoMount', getText('UI_TW_AutoMount'), false, getText('UI_TW_AutoMount_tooltip'))
MountOptions.syncOption(optMounting, 'WeaponMounting')
MountOptions.syncOption(optBipods, 'WeaponBipods')
MountOptions.syncOption(optAuto, 'AutoMount')

local M = {
    panels = {},
    stateByPlayer = setmetatable({}, {__mode = 'k'}),
    hintCache = setmetatable({}, {__mode = 'k'}),
    supportCalls = 0,
    errors = 0,
    lastError = '',
}
TWMountEffectsClient = M

local HintPanel = ISPanel:derive('TWMountHintPanel')
M.HintPanel = HintPanel

local MOUNT_KEY_ID = 'MountWeapon'
local MOUNT_KEY_PAGES = {
    'EscapeFromZomboidFirearms',
    'EscapeFromZomboidFirearmsControls',
    'EscapeFromZomboidFirearmsCarry',
}

local function overlaps(a, b)
    return a.x < b.x + b.w and a.x + a.w > b.x and a.y < b.y + b.h and a.y + a.h > b.y
end

local function placeRect(anchor, blockers, screen, w, h, gap)
    local arm = rawget(_G, 'TWArmStamina')
    if type(arm) == 'table' and type(arm.place) == 'function' then
        return arm.place(anchor, blockers, screen, w, h, gap)
    end
    local candidates = {}
    local x = anchor.x + (anchor.w - w) / 2
    for i = 0, 8 do
        candidates[#candidates + 1] = {x = x, y = anchor.y - gap - h - i * (h + gap), w = w, h = h}
    end
    candidates[#candidates + 1] = {x = anchor.x - w - gap, y = anchor.y, w = w, h = h}
    candidates[#candidates + 1] = {x = anchor.x + anchor.w + gap, y = anchor.y, w = w, h = h}
    for _, rect in ipairs(candidates) do
        local free = rect.x >= screen.x and rect.y >= screen.y
            and rect.x + w <= screen.x + screen.w and rect.y + h <= screen.y + screen.h
        for _, other in ipairs(blockers) do
            if overlaps(rect, other) then free = false; break end
        end
        if free then return rect end
    end
    return nil
end

local function findMountKeyOption()
    local combo = rawget(_G, 'TWKeyCombo')
    if type(combo) == 'table' and type(combo.option) == 'function' then
        local ok, opt = pcall(combo.option, MOUNT_KEY_ID)
        if ok and type(opt) == 'table' then return opt end
    end
    local api = rawget(_G, 'PZAPI')
    local modOpts = api and api.ModOptions
    if type(modOpts) ~= 'table' then return nil end
    local dict = type(modOpts.Dict) == 'table' and modOpts.Dict or nil
    for _, pageId in ipairs(MOUNT_KEY_PAGES) do
        local page = dict and dict[pageId]
        if not page and type(modOpts.getOptions) == 'function' then
            local ok, found = pcall(modOpts.getOptions, modOpts, pageId)
            if ok then page = found end
        end
        if type(page) == 'table' then
            local opt = (type(page.getOption) == 'function' and page:getOption(MOUNT_KEY_ID))
                or (type(page.dict) == 'table' and page.dict[MOUNT_KEY_ID])
            if type(opt) == 'table' then return opt end
        end
    end
    return nil
end

function M.mountKeyLabel()
    local opt = findMountKeyOption()
    if not opt then return nil end
    local code = nil
    if type(opt.getValue) == 'function' then
        local ok, val = pcall(opt.getValue, opt)
        if ok and tonumber(val) ~= nil then code = tonumber(val) end
    end
    if code == nil then
        code = tonumber(opt.key)
    end
    if not code or code <= 0 or type(getKeyName) ~= 'function' then
        return nil
    end
    local ok, rawName = pcall(getKeyName, code)
    if not ok or type(rawName) ~= 'string' then return nil end
    local name = rawName:match('^%s*(.-)%s*$')
    if name == '' or name:upper() == 'NONE' or name:upper() == 'UNKNOWN' then
        return nil
    end
    local prefix = ''
    if opt.shift == true then prefix = prefix .. 'SHIFT + ' end
    if opt.ctrl == true then prefix = prefix .. 'CTRL + ' end
    if opt.alt == true then prefix = prefix .. 'ALT + ' end
    return prefix .. name
end

function M.formatHint(hint)
    if type(hint) ~= 'table' or type(hint.key) ~= 'string' then return nil, nil end
    local ok, label = pcall(getText, hint.key)
    local body = (ok and type(label) == 'string' and label ~= '') and label or hint.key
    local keyBadge = hint.showKey and M.mountKeyLabel() or nil
    if keyBadge and keyBadge ~= '' then
        return '[' .. keyBadge .. '] ' .. body, keyBadge, body
    end
    return body, nil, body
end

function HintPanel:prerender() end

function HintPanel:render()
    self.draws = (self.draws or 0) + 1
    self.shown = false
    local p = getSpecificPlayer(self.playerNum)
    if not p or p:isDead() or not self.hint then return end
    local fullText, keyBadge, bodyText = M.formatHint(self.hint)
    if not fullText then return end

    local index = self.playerNum
    local screen = {
        x = getPlayerScreenLeft(index),
        y = getPlayerScreenTop(index),
        w = getPlayerScreenWidth(index),
        h = getPlayerScreenHeight(index),
    }
    local tm = getTextManager()
    local fontH = math.max(12, tm:getFontHeight(UIFont.Small))
    local s = math.max(1, fontH / 14)
    local padX = math.floor(10 * s + 0.5)
    local padY = math.floor(4 * s + 0.5)
    local accentW = math.max(3, math.floor(3 * s + 0.5))
    local textW = tm:MeasureStringX(UIFont.Small, fullText)
    local boxW = math.max(math.floor(116 * s + 0.5), accentW + padX * 2 + textW)
    local boxH = fontH + padY * 2

    local hotbar = getPlayerHotbar and getPlayerHotbar(index)
    local hVis = hotbar ~= nil and hotbar:getIsVisible()
    local hx = hVis and hotbar:getAbsoluteX() or 0
    local hy = hVis and hotbar:getAbsoluteY() or 0
    local hw = hVis and hotbar:getWidth() or 0
    local hh = hVis and hotbar:getHeight() or 0
    local nowMs = getTimestampMs and getTimestampMs() or 0
    local elements = UIManager.getUI()
    local uiCount = elements and elements:size() or 0
    local rect = self._layoutRect
    if not rect or self._layoutAt == nil or nowMs - self._layoutAt >= 250 or nowMs < self._layoutAt
            or self._lSx ~= screen.x or self._lSy ~= screen.y or self._lSw ~= screen.w or self._lSh ~= screen.h
            or self._lW ~= boxW or self._lH ~= boxH or self._lHv ~= hVis
            or self._lHx ~= hx or self._lHy ~= hy or self._lHw ~= hw or self._lHh ~= hh
            or self._lUiCount ~= uiCount then
        local anchor = hVis
            and {x = hx, y = hy, w = hw, h = hh}
            or {x = screen.x + screen.w * 0.5 - 100 * s, y = screen.y + screen.h - 48 * s, w = 200 * s, h = 40 * s}
        local blockers = {anchor}
        for i = 0, uiCount - 1 do
            local el = elements:get(i)
            if el ~= self.javaObject and el:getTable() ~= self and el:isVisible() then
                local tbl = el:getTable()
                local skip = type(tbl) == 'table' and tbl.Type == 'TWArmStaminaBar' and not tbl.shown
                if not skip then
                    local r = {x = el:getX(), y = el:getY(), w = el:getWidth(), h = el:getHeight()}
                    if r.w > 0 and r.h > 0 and r.w * r.h < screen.w * screen.h * 0.7 then
                        blockers[#blockers + 1] = r
                    end
                end
            end
        end
        rect = placeRect(anchor, blockers, screen, boxW, boxH, math.floor(6 * s + 0.5))
        self._layoutRect = rect
        self._layoutAt = nowMs
        self._lSx, self._lSy, self._lSw, self._lSh = screen.x, screen.y, screen.w, screen.h
        self._lW, self._lH, self._lHv = boxW, boxH, hVis
        self._lHx, self._lHy, self._lHw, self._lHh = hx, hy, hw, hh
        self._lUiCount = uiCount
    end
    if not rect then return end
    self:setX(rect.x); self:setY(rect.y); self:setWidth(rect.w); self:setHeight(rect.h)

    local mounted = self.hint.mode == 'mounted'
    self:drawRect(0, 0, rect.w, rect.h, 0.82, 0.04, 0.05, 0.05)
    if mounted then
        self:drawRect(1, 1, accentW, rect.h - 2, 0.95, 0.43, 0.72, 0.52)
        self:drawRectBorder(0, 0, rect.w, rect.h, 0.88, 0.43, 0.66, 0.52)
    else
        self:drawRect(1, 1, accentW, rect.h - 2, 0.90, 0.78, 0.68, 0.38)
        self:drawRectBorder(0, 0, rect.w, rect.h, 0.80, 0.55, 0.58, 0.56)
    end

    local tx = accentW + math.floor((rect.w - accentW - textW) * 0.5 + 0.5)
    local ty = math.floor((rect.h - fontH) * 0.5 + 0.5)
    if keyBadge then
        local badgeStr = '[' .. keyBadge .. '] '
        local badgeW = tm:MeasureStringX(UIFont.Small, badgeStr)
        self:drawText(badgeStr, tx, ty, 0.96, 0.86, 0.55, 0.95, UIFont.Small)
        self:drawText(bodyText, tx + badgeW, ty, 0.90, 0.92, 0.90, 0.95, UIFont.Small)
    else
        self:drawText(fullText, tx, ty, 0.90, 0.92, 0.90, 0.95, UIFont.Small)
    end

    self.shown = true
    self.lastText = fullText
    self.lastKeyLabel = keyBadge
    self.lastMode = self.hint.mode
    self.lastKind = self.hint.kind
    self.lastRect = rect
end

local function pushRecoilSupport(player, gun, res)
    local zb = rawget(_G, 'TWZB')
    if type(zb) ~= 'table' or type(zb.recoilSupport) ~= 'function' then return end
    local rec = M.stateByPlayer[player]
    if not rec then
        rec = {sent = '', confirmed = true, item = nil}
        M.stateByPlayer[player] = rec
    end
    if rec.item ~= gun then
        rec.item = gun
        rec.confirmed = false
    end
    local want = (res and res.active and res.recoilSupportArg) or ''
    if want == '' then
        if rec.sent ~= '' or not rec.confirmed then
            zb.recoilSupport(player, '')
            M.supportCalls = M.supportCalls + 1
            rec.sent = ''
            local desc = type(zb.recoilOf) == 'function' and zb.recoilOf(player) or nil
            rec.confirmed = (desc == nil) or (string.find(desc, 'support=none', 1, true) ~= nil)
        end
    else
        if rec.sent ~= want or not rec.confirmed then
            zb.recoilSupport(player, want)
            M.supportCalls = M.supportCalls + 1
            rec.sent = want
            if type(zb.recoilOf) == 'function' then
                local desc = zb.recoilOf(player)
                rec.confirmed = type(desc) == 'string' and string.find(desc, 'support=' .. want, 1, true) ~= nil
            else
                rec.confirmed = true
            end
        end
    end
end

-- The game hides its UI (the toggle-UI key, ISUIHandler.toggleUI) by turning every visible element off once; a hint
-- that turned itself back on each tick stayed on screen. The wrap records the state the game asked for; it is put
-- back on top when another mod wraps the same function later.
local function watchUI()
    local handler = rawget(_G, 'ISUIHandler')
    if type(handler) ~= 'table' or type(handler.setVisibleAllUI) ~= 'function' or handler.setVisibleAllUI == M.uiWrapper then
        return
    end
    local base = handler.setVisibleAllUI
    M.uiWrapper = function(visible, ...)
        M.uiHidden = visible == false
        return base(visible, ...)
    end
    handler.setVisibleAllUI = M.uiWrapper
end

local function uiHidden()
    watchUI()
    local handler = rawget(_G, 'ISUIHandler')
    return M.uiHidden == true or (type(handler) == 'table' and handler.allUIVisible == false)
end

local function clearPlayer(index, p, forceReset)
    if forceReset or M.stateByPlayer[p] ~= nil then
        local zb = rawget(_G, 'TWZB')
        if type(zb) == 'table' and type(zb.recoilSupport) == 'function' then
            zb.recoilSupport(p, '')
        end
    end
    M.stateByPlayer[p] = nil
    M.hintCache[p] = nil
    local panel = M.panels[index]
    if panel then
        panel.hint = nil
        panel.shown = false
        panel:setVisible(false)
    end
end

local function updateHint(p, gun, state, now)
    if not now then return MountEffects.hintFor(p, gun) end
    local cache = M.hintCache[p]
    if not cache or cache.gun ~= gun then
        cache = {gun=gun, eligible=MountEffects.allowedForWeapon(gun)}
        M.hintCache[p] = cache
    end
    if not cache.eligible then return nil end
    local phase = state and state.phase
    local aiming = Mount.isAiming(p)
    local stance = Mount.stance(p)
    local mountOn, bipodsOn = MountOptions.enabled(), MountOptions.bipods()
    local free = not phase
    if not (mountOn or bipodsOn)
            or (free and stance ~= 'prone' and (not aiming or (stance ~= 'stand' and stance ~= 'crouch')))
            or (free and (stance == 'prone' or not mountOn) and (not bipodsOn or not Mount.installedBipod(gun))) then
        cache.scene, cache.hint, cache.at = nil, nil, nil
        return nil
    end
    local x = p.getX and p:getX() or 0
    local y = p.getY and p:getY() or 0
    local z = math.floor((p.getZ and p:getZ() or 0) + 0.01)
    local yaw = p.getLookAngleRadians and p:getLookAngleRadians() or 0
    local oldScene = cache.scene
    if not phase then
        cache.scene = Mount.advanceHintScene(oldScene, p, x, y, z, now)
        if cache.scene and not cache.scene.ready then
            cache.hint, cache.at = nil, nil
            return nil
        end
    else
        cache.scene = nil
    end
    local readySnap = cache.scene and cache.scene.ready
    local sceneCompleted = cache.scene and cache.scene.completed
    local emptyScene = readySnap ~= nil and (readySnap.tileCount or 0) == 0 and (not readySnap.vehicles or #readySnap.vehicles == 0)
    if cache.at and now >= cache.at and cache.phase == phase
            and cache.stance == stance and cache.aiming == aiming and cache.scene == oldScene
            and cache.mountOn == mountOn and cache.bipodsOn == bipodsOn then
        if emptyScene and cache.hint == nil and cache.sceneCompleted == sceneCompleted then
            return nil
        end
        if now - cache.at < 90 then
            -- Hide an obviously obsolete prompt immediately. A moving cursor cannot defeat the query interval.
            if math.abs(x-cache.x) > 0.25 or math.abs(y-cache.y) > 0.25 or z ~= cache.z
                    or math.cos(yaw-cache.yaw) < 0.7 then cache.hint = nil end
            return cache.hint
        end
    end
    cache.hint = MountEffects.hintFor(p, gun, cache.scene)
    cache.at, cache.phase, cache.stance, cache.aiming = now, phase, stance, aiming
    cache.x, cache.y, cache.z, cache.yaw = x, y, z, yaw
    cache.mountOn, cache.bipodsOn = mountOn, bipodsOn
    cache.sceneCompleted = sceneCompleted
    return cache.hint
end

-- Advisory only. tryMount validates the current world synchronously before committing the automatic mount.
function M.canAutoMount(p)
    local cache = M.hintCache[p]
    if type(getTimestampMs) ~= 'function' then return Mount.can(p) end
    return cache and cache.gun == p:getPrimaryHandItem() and cache.hint and cache.hint.mode == 'can'
end

local function syncPlayer(index, p)
    if not p or not p:isLocalPlayer() then return end
    if p:isDead() then
        clearPlayer(index, p, true)
        return
    end
    local gun = p:getPrimaryHandItem()
    if not gun or not instanceof(gun, 'HandWeapon') or not gun:isRanged() then
        clearPlayer(index, p)
        return
    end
    local state = MountEffects.rawState(p)
    local res = state and state.phase == 'mounted' and MountEffects.resolve(p, gun)
    pushRecoilSupport(p, gun, res)

    local hidden = uiHidden()
    local paused = isGamePaused and isGamePaused() == true
    local hint = nil
    if not paused and (not hidden or MountOptions.auto()) then
        hint = updateHint(p, gun, state, getTimestampMs and getTimestampMs())
        if hidden then hint = nil end
    else
        M.hintCache[p] = nil
    end
    local panel = M.panels[index]
    if hint then
        if not panel then
            panel = HintPanel:new(0, 0, 140, 22)
            panel.playerNum = index
            panel:initialise()
            panel:instantiate()
            panel.background = false
            panel:setWantMouseEvents(false)
            panel:addToUIManager()
            M.panels[index] = panel
        end
        panel.hint = hint
        if not panel:isVisible() then panel:setVisible(true) end
    elseif panel then
        panel.hint = nil
        panel.shown = false
        if panel:isVisible() then panel:setVisible(false) end
    end
end

function M.update()
    for i = 0, getNumActivePlayers() - 1 do
        syncPlayer(i, getSpecificPlayer(i))
    end
end

function M.reset()
    local zb = rawget(_G, 'TWZB')
    if type(zb) == 'table' and type(zb.recoilSupport) == 'function' then
        for p in pairs(M.stateByPlayer) do
            pcall(zb.recoilSupport, p, '')
        end
    end
    for _, panel in pairs(M.panels) do
        panel:removeFromUIManager()
    end
    M.panels = {}
    M.stateByPlayer = setmetatable({}, {__mode = 'k'})
    M.hintCache = setmetatable({}, {__mode = 'k'})
end

if type(Mount) == 'table' and type(Mount.on) == 'function' then
    Mount.on('mounted', function(p)
        if p and type(p.isLocalPlayer) == 'function' and p:isLocalPlayer() then
            local idx = type(p.getPlayerNum) == 'function' and p:getPlayerNum() or 0
            pcall(syncPlayer, idx, p)
        end
    end)
    Mount.on('exit', function(p)
        if p and type(p.isLocalPlayer) == 'function' and p:isLocalPlayer() then
            local idx = type(p.getPlayerNum) == 'function' and p:getPlayerNum() or 0
            pcall(syncPlayer, idx, p)
        end
    end)
end

Events.OnTick.Add(function()
    local ok, why = pcall(M.update)
    if not ok and M.lastError ~= tostring(why) then
        M.errors = M.errors + 1
        M.lastError = tostring(why)
        print('[TW-MOUNT-EFFECTS] ' .. M.lastError)
    end
end)
Events.OnGameStart.Add(M.reset)
Events.OnPlayerDeath.Add(function(p)
    local zb = rawget(_G, 'TWZB')
    if p and type(zb) == 'table' and type(zb.recoilSupport) == 'function' then
        pcall(zb.recoilSupport, p, '')
    end
    M.stateByPlayer[p] = nil
    M.hintCache[p] = nil
    local index = p and type(p.getPlayerNum) == 'function' and p:getPlayerNum() or nil
    local panel = index and M.panels[index] or nil
    if panel then
        panel:removeFromUIManager()
        M.panels[index] = nil
    end
end)
if Events.OnMainMenuEnter then Events.OnMainMenuEnter.Add(M.reset) end

return M
