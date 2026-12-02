-- Bandits Creator previews a weapon before any player exists in the main menu.
local R = require('TW/Runtime')
local installedList, installedEditor

local function install()
    local list = rawget(_G, 'BanditItemsListTable')
    if type(list) == 'table' and list ~= installedList and type(list.addItem) == 'function' then
        local add = list.addItem
        list.addItem = function(self, item)
            if getPlayer() or not R.key(item) then
                return add(self, item)
            end
            -- The rack sample is positional. FMOD requires a player even through playUISound.
            self.dropbox:setStoredItem(item)
            return self.parent:onClothingChanged()
        end
        installedList = list
    end
    local editor = rawget(_G, 'BanditCreationMain')
    local native = rawget(_G, 'TWBanditsCreatorPreview')
    if type(editor) == 'table' and editor ~= installedEditor and native
        and type(editor.onClothingChanged) == 'function' then
        local refresh = editor.onClothingChanged
        editor.onClothingChanged = function(self, ...)
            local previous = native.setActive(true)
            local ok, result = pcall(refresh, self, ...)
            native.setActive(previous)
            if not ok then error(result, 0) end
            return result
        end
        installedEditor = editor
    end
end

Events.OnGameBoot.Add(install)
Events.OnMainMenuEnter.Add(install)
Events.OnGameStart.Add(install)
