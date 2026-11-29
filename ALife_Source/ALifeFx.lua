-- A-Life NPC Overhaul pre-1.0: FANCY UI KIT (docs/PLAN-UI-FANCY.md). Shared bits for the fancy UI pieces:
--   * settings: K.setting(key, default, label, options) puts the default in M.settings and the key in M.fileKeys at LOAD
--     (so it survives a restart) and the row on the Settings page ("Interface and immersion") at OnGameStart.
--   * easing, world -> screen (the same maths as the hover cue), icon textures (cached, nil-safe), UI sounds (throttled).
--   * kinds of letters: K.kindOf(text, r, g, b) guesses danger / death / hurt / trade / radio / bond / food / camp / ai /
--     news from the words and colour, so old callers get icons without changing.
-- Client only. No game logic here.
require "ALifeNPCOverhaul/AA_Side"
require "ALifeLLMTalk/ALifeLLMTalk_Main"
local M = ALifeLLMTalk
ALifeFx = ALifeFx or {}
local K = ALifeFx
K.VERSION = "pre-1.0"
K.rows = K.rows or {}
K.defaults = K.defaults or {}

local function nowMs() return (type(getTimestampMs) == "function" and getTimestampMs()) or 0 end
K.nowMs = nowMs

----------------------------------------------------------------------------------------------------------------
-- settings
----------------------------------------------------------------------------------------------------------------
function K.setting(key, default, label, options, names)
    K.defaults[key] = default
    if type(M) == "table" and type(M.settings) == "table" then
        if M.settings[key] == nil then M.settings[key] = default end
        M.fileKeys = M.fileKeys or {}
        local have = false
        for _, x in ipairs(M.fileKeys) do if x == key then have = true end end
        if not have then M.fileKeys[#M.fileKeys + 1] = key end
        M.settingCatOf = M.settingCatOf or {}
        if M.settingCatOf[key] == nil then M.settingCatOf[key] = "Interface and immersion" end
    end
    if label then
        local have = false
        for _, r in ipairs(K.rows) do if r[1] == key then have = true end end
        if not have then K.rows[#K.rows + 1] = { key, label, options, names } end
    end
end
function K.get(key)
    local v = nil
    if type(M) == "table" and type(M.settings) == "table" then v = M.settings[key] end
    if v == nil then return K.defaults[key] end
    return v
end
function K.on(key) return K.get(key) ~= false end
function K.num(key, def) return tonumber(K.get(key)) or tonumber(K.defaults[key]) or def or 0 end
function K.addRows()
    if type(M) ~= "table" or type(M.settingRows) ~= "table" then return 0 end
    local have, n = {}, 0
    for _, r in ipairs(M.settingRows) do have[r[1]] = true end
    for _, r in ipairs(K.rows) do
        if not have[r[1]] then
            local row = { r[1], r[2] }
            if r[3] ~= nil then row[3] = r[3] end
            if r[4] ~= nil then row[4] = r[4] end
            M.settingRows[#M.settingRows + 1] = row
            n = n + 1
        end
    end
    return n
end

----------------------------------------------------------------------------------------------------------------
-- maths
----------------------------------------------------------------------------------------------------------------
function K.clamp(v, a, b) if v < a then return a end if v > b then return b end return v end
function K.easeOut(p) p = K.clamp(p, 0, 1); local q = 1 - p; return 1 - q * q * q end
-- move cur toward target, frame-rate independent (ms = time to cover ~63%)
function K.approach(cur, target, dtMs, ms)
    if cur == nil then return target end
    local k = 1 - math.exp(-(dtMs or 16) / math.max(1, ms or 90))
    local v = cur + (target - cur) * k
    if math.abs(target - v) < 0.5 then return target end
    return v
end
-- world -> screen (UI pixels) for player pn; nil when the game can't say
function K.toScreen(x, y, z, pn)
    local ok, sx, sy, zoom = pcall(function()
        local zm = getCore():getZoom(pn or 0)
        local wx = IsoUtils.XToScreen(x, y, z, 0) - IsoCamera.getOffX()
        local wy = IsoUtils.YToScreen(x, y, z, 0) - IsoCamera.getOffY()
        return wx / zm, wy / zm, zm
    end)
    if ok and sx and sy then return sx, sy, zoom end
    return nil
end

----------------------------------------------------------------------------------------------------------------
-- textures + sounds
----------------------------------------------------------------------------------------------------------------
K.texCache = K.texCache or {}
function K.tex(path)
    if path == nil then return nil end
    local c = K.texCache[path]
    if c ~= nil then return c or nil end
    local t = nil
    if type(getTexture) == "function" then pcall(function() t = getTexture(path) end) end
    K.texCache[path] = t or false
    return t
end
-- first texture of a list that loads
function K.texAny(list)
    for _, p in ipairs(list or {}) do local t = K.tex(p); if t then return t end end
    return nil
end
K.soundAt = K.soundAt or 0
function K.sound(name, gapMs)
    if name == nil then return false end
    local t = nowMs()
    if t - K.soundAt < (gapMs or 1200) then return false end
    K.soundAt = t
    local ok = pcall(function() getSoundManager():playUISound(name) end)
    return ok
end

----------------------------------------------------------------------------------------------------------------
-- kinds of letters
----------------------------------------------------------------------------------------------------------------
local OWN, MOOD = "media/ui/ALifeTalk/", "media/ui/Moodles/32/"
K.KINDS = {
    death  = { icons = { MOOD .. "Mood_Dead.png", OWN .. "heart.png" }, sound = "UIPauseMenuEnter" },
    hurt   = { icons = { MOOD .. "Status_InjuredMajor.png", OWN .. "heart.png" }, sound = "UIToggleComboBox" },
    danger = { icons = { MOOD .. "Mood_Panicked.png", OWN .. "radio.png" }, sound = "UIToggleComboBox" },
    trade  = { icons = { OWN .. "gift.png" }, sound = "UISelectListItem" },
    radio  = { icons = { OWN .. "radio.png" }, sound = "UISelectListItem" },
    bond   = { icons = { OWN .. "heart.png" }, sound = "UISelectListItem" },
    food   = { icons = { MOOD .. "Status_Hunger.png", OWN .. "gear.png" }, sound = "UISelectListItem" },
    camp   = { icons = { OWN .. "gear.png" }, sound = "UISelectListItem" },
    ai     = { icons = { OWN .. "talk.png" }, sound = "UIToggleTickBox" },
    news   = { icons = { OWN .. "talk.png" }, sound = "UIToggleTickBox" },
}
local WORDS = {
    { "death", { " died", "was killed", "were killed", "is dead", "are dead", "funeral", "has turned", "they turned", "buried", "last words" } },
    { "hurt", { "bitten", "bleeding", "wounded", " hurt", "injured", "downed", "scratched", "infected" } },
    { "danger", { "horde", "zombies", "alarm", "attack", "armed", "raid", "ambush", "shooting", "gunfire", "hostile", "bandit", "turned on you", "out for you" } },
    { "trade", { "trade", "caravan", "deal", "market", "trader", "barter", "haggle", "pay ", "paid" } },
    { "radio", { "radio", "on the air", "broadcast", "walkie" } },
    { "bond", { "partner", "love", "friend", "married", "kiss", "together now", "grudge", "forgive" } },
    { "food", { "food", "ration", "hungry", "starving", "dinner", "meal", "water", "thirst" } },
    { "camp", { "camp", "base", "build", "wall", "gate", "work", "guard", "watch", "settler", "resident", "lieutenant", "stockpile" } },
    { "ai", { " ai ", "the ai", "bridge", "helper", "ollama", "model" } },
}
function K.kindOf(text, r, g, b)
    local s = " " .. string.lower(tostring(text or "")) .. " "
    for _, row in ipairs(WORDS) do
        for _, w in ipairs(row[2]) do if string.find(s, w, 1, true) then return row[1] end end
    end
    if (r or 0) >= 0.85 and (g or 1) <= 0.55 and (b or 1) <= 0.5 then return "danger" end
    return "news"
end
function K.kindIcon(kind)
    local k = K.KINDS[kind] or K.KINDS.news
    return K.texAny(k.icons)
end
function K.kindSound(kind)
    local k = K.KINDS[kind] or K.KINDS.news
    return k.sound
end

----------------------------------------------------------------------------------------------------------------
-- one click-through screen layer for everything drawn over the world (fight strip, edge arrows, head glyphs).
-- Same setup as vanilla's ISSleepingUI: javaObject:setConsumeMouseEvents(false), so clicks go to the world.
-- K.paint(name, fn(layer, now, dt)) adds a painter; each runs in its own pcall (one failing never stops the others).
----------------------------------------------------------------------------------------------------------------
K.painters = K.painters or {}
K.paintOrder = K.paintOrder or {}
K.paintErr = K.paintErr or {}
function K.paint(name, f)
    if K.painters[name] == nil then K.paintOrder[#K.paintOrder + 1] = name end
    K.painters[name] = f
end
function K.runPainters(layer, now, dt)
    for _, name in ipairs(K.paintOrder) do
        local f = K.painters[name]
        if type(f) == "function" and not K.paintErr[name] then
            local ok, e = pcall(f, layer, now, dt)
            if not ok then K.paintErr[name] = true; print("[ALifeFx] painter " .. tostring(name) .. " off for this session: " .. tostring(e)) end
        end
    end
end
function K.layer()
    if K._layer then return K._layer end
    if type(ISPanel) ~= "table" then return nil end
    if ALifeFxLayer == nil then
        ALifeFxLayer = ISPanel:derive("ALifeFxLayer")
        function ALifeFxLayer:prerender()
            local w, h = self.width, self.height
            pcall(function() w, h = getCore():getScreenWidth(), getCore():getScreenHeight() end)
            if self.width ~= w then self:setWidth(w) end
            if self.height ~= h then self:setHeight(h) end
            local now = nowMs()
            local dt = now - (self.lastMs or now)
            self.lastMs = now
            K.runPainters(self, now, dt)
        end
        -- every button handler must return false explicitly: Java (UIElement.onRightMouseUp) treats a nil return as
        -- "consumed" no matter what setConsumeMouseEvents says, and the inherited ISUIElement:onRightMouseUp returns
        -- nil, so a full-screen layer ate every right-click release and the world context menu never opened
        -- (vanilla opens it from OnObjectRightMouseButtonUp, which only fires when right-up is not consumed).
        function ALifeFxLayer:onMouseDown() return false end
        function ALifeFxLayer:onMouseUp() return false end
        function ALifeFxLayer:onRightMouseDown() return false end
        function ALifeFxLayer:onRightMouseUp() return false end
        function ALifeFxLayer:onMouseWheel() return false end
    end
    local w, h = 1920, 1080
    pcall(function() w, h = getCore():getScreenWidth(), getCore():getScreenHeight() end)
    local o = ALifeFxLayer:new(0, 0, w, h)
    o.background = false
    o:initialise()
    o:instantiate()
    pcall(function() o.javaObject:setConsumeMouseEvents(false) end)
    o:addToUIManager()
    pcall(function() o:backMost() end)
    K._layer = o
    return o
end

----------------------------------------------------------------------------------------------------------------
-- portraits (U8): a head-and-shoulders 3D figure (vanilla ISUI3DModel, framed like vanilla's make-up screen:
-- setZoom / setYOffset) for popups and letters about one person. Live body when this client has it, else the
-- remembered look (M.winDescOf, the Relationships window's own fallback).
----------------------------------------------------------------------------------------------------------------
-- who one text is about: the uid whose full name is in it (only when exactly one person matches; strangers'
-- names are already hidden from letters, so a hidden name never gives a face away)
function K.uidIn(text)
    if type(text) ~= "string" or text == "" or type(M) ~= "table" or type(M.buildNameIndex) ~= "function" then return nil end
    local ok, idx = pcall(M.buildNameIndex)
    if not ok or type(idx) ~= "table" or type(idx.parts) ~= "table" then return nil end
    local found, n = nil, 0
    for uid, p in pairs(idx.parts) do
        if type(p) == "table" then
            local full = p.full
            if (full == nil or #full < 5) and p.first and p.last then full = p.first .. " " .. p.last end
            if type(full) == "string" and #full >= 5 and string.find(text, full, 1, true) then
                if found ~= tostring(uid) then found = tostring(uid); n = n + 1 end
            end
        end
    end
    if n == 1 then return found end
    return nil
end
function K.makePortrait(parent, x, y, w, h)
    if type(ISUI3DModel) ~= "table" or parent == nil then return nil end
    local ok, m = pcall(function()
        local mm = ISUI3DModel:new(x, y, w, h)
        mm:initialise()
        parent:addChild(mm)
        mm:setIsometric(false)
        mm:setDirection(IsoDirections.S)
        mm:setDoRandomExtAnimations(false)
        mm:setState("idle")
        return mm
    end)
    if ok then return m end
    return nil
end
-- frame + dress it; true when there's someone to show
function K.bindPortrait(m, uid)
    if m == nil or uid == nil then return false end
    uid = tostring(uid)
    local shown = false
    local sh = nil
    pcall(function() sh = ProjectALife.Talk.shellFor(uid) end)
    if sh ~= nil then shown = pcall(function() m:setCharacter(sh) end) end
    if not shown and type(M) == "table" and type(M.winDescOf) == "function" then
        pcall(function() m:setCharacter(nil) end)
        local okD, desc = pcall(M.winDescOf, uid)
        if okD and desc ~= nil then shown = pcall(function() m:setSurvivorDesc(desc) end) end
    end
    pcall(function() m:setZoom(K.num("portraitZoom", 14)); m:setYOffset(K.num("portraitY", -0.8)) end)
    m.uid = uid
    m.shown = shown
    pcall(function() m:setVisible(shown) end)
    return shown
end
function K.dropPortrait(m)
    if m == nil then return end
    pcall(function() m:setCharacter(nil) end)
    pcall(function() m:setVisible(false) end)
    m.uid, m.shown = nil, false
end
K.setting("portraits", true, "Faces: a head-and-shoulders picture on popups and letters about one person")
K.setting("portraitZoom", 14, "Faces: how close the picture is", { 10, 14, 20 }, { "Upper body", "Head and shoulders", "Face" })
K.setting("portraitY", -0.8, "Faces: picture height", { -0.6, -0.8, -0.87 }, { "Lower", "Normal", "Higher" })

-- letters (U10)
K.setting("toastSlide", true, "Letters slide in from the right and the stack slides when one goes")
K.setting("toastIcons", true, "Letters: a small icon for the kind of news (danger, trade, camp...)")
K.setting("toastSound", true, "Letters: a soft sound when a new one comes in")
K.setting("toastSoundNews", false, "Letters: sound for plain news too (off: only danger, deaths, hurt)")
K.setting("toastSlideMs", 220, "Letters: how long the slide takes (ms)", { 120, 220, 400 })

if Events and Events.OnGameStart and not K._hooked then
    K._hooked = true
    Events.OnGameStart.Add(function()
        local n = K.addRows()
        pcall(K.layer)
        print("[ALifeFx] ready " .. K.VERSION .. ": fancy UI kit (" .. #K.rows .. " settings, " .. n .. " new rows)")
    end)
end
return K
