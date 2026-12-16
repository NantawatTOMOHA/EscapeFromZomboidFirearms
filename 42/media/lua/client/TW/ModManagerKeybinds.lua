local M={}

-- The manager uses a button as option.element and rebuilds it on sort or resize.
-- Its unmodified key handler only compares base codes, including across mod pages.
local function conflicting(K,option,key,shift,ctrl,alt)
    for _,row in ipairs(MainOptions.keyText or {}) do
        if not row.value and not row.isModBind and (row.keyCode==key or row.altCode==key)
            and (row.shift==true)==shift and (row.ctrl==true)==ctrl and (row.alt==true)==alt then
            local name=row.txt:getName()
            return getTextOrNull('UI_optionscreen_binding_'..name) or name
        end
    end
    for _,page in ipairs(PZAPI.ModOptions.Data) do
        for _,other in ipairs(page.data) do
            if other~=option and other.type=='keybind' then
                local k,s,c,a=K.rowBinding(other)
                if key==k and s==shift and c==ctrl and a==alt then return getText(other.name) end
            end
        end
    end
end

local function openBinding(K,screen,control,option)
    MainOptions.onKeyBindingBtnPress(screen,control)
    local dialog=MainOptions.setKeybindDialog
    if not dialog then return end
    local function choose(key,shift,ctrl,alt)
        shift,ctrl,alt=shift==true,ctrl==true,alt==true
        local current,s,c,a=K.rowBinding(option)
        dialog:destroy()
        if key==current and shift==s and ctrl==c and alt==a then return end
        local other=key~=0 and conflicting(K,option,key,shift,ctrl,alt)
        if other then
            local confirm=ISModalDialog:new(0,0,430,130,getText('UI_TW_BindingKeepBoth',K.text(key,shift,ctrl,alt),other),true,screen,
                function(_,button)
                    if button.internal=='YES' and ModOptionsScreen.instance==screen then K.stageRow(option,key,shift,ctrl,alt) end
                end)
            confirm:initialise()
            confirm:setX(math.max(0,(getCore():getScreenWidth()-confirm:getWidth())/2))
            confirm:setY(math.max(0,(getCore():getScreenHeight()-confirm:getHeight())/2))
            confirm:addToUIManager()
            confirm:setAlwaysOnTop(true)
        else
            K.stageRow(option,key,shift,ctrl,alt)
        end
    end
    dialog.twChooseKey=function(key,shift,ctrl,alt)
        if key<=0 then return end
        if K.WHEEL_BINDINGS[option.id] and option.id~='SightZoomWheel' then
            if not (shift or ctrl or alt) then return end
            key=K.WHEEL_CODE
        end
        choose(key,shift,ctrl,alt)
    end
    dialog.onMouseButtonDown=function(_,index)
        if not K.WHEEL_BINDINGS[option.id] or option.id=='SightZoomWheel' then
            choose(Mouse.BTN_OFFSET+index,K.modifiers())
        end
    end
    if K.WHEEL_BINDINGS[option.id] then
        dialog.onMouseWheel=function()
            local shift,ctrl,alt=K.modifiers()
            if shift or ctrl or alt then choose(K.WHEEL_CODE,shift,ctrl,alt) end
            return true
        end
    end
    dialog.clear:setOnClick(function() choose(0,false,false,false) end)
    dialog.default:setOnClick(function()
        local row=TWKeyboardLayout and TWKeyboardLayout.defaultBinding(option.id)
        if row then choose(row[1],row[2],row[3],row[4]);return end
        local wheel=K.isWheel(option.defaultkey) and K.WHEEL_BINDINGS[option.id]
        choose(option.defaultkey,wheel and wheel.shift,option.defaultCtrl or wheel and wheel.ctrl,wheel and wheel.alt)
    end)
end

function M.install(K,screen)
    if screen.twComboControls or not (screen.createOptionControls and screen.keyPressHandler and screen.toUI and screen.close) then return end
    local create,press,toUI,close=screen.createOptionControls,screen.keyPressHandler,screen.toUI,screen.close
    function screen:createOptionControls(option,...)
        local label,control=create(self,option,...)
        if control and control.isModBind and control.keyCode~=nil and option.type=='keybind' and K.option(option.id)==option then
            self.twKeyEdits=self.twKeyEdits or {}
            control.twKeyScreen=self
            local draft=self.twKeyEdits[option]
            if draft then
                K.stageRow(option,draft[1],draft[2],draft[3],draft[4])
            else
                K.syncRow(option)
            end
            control:setOnClick(function() openBinding(K,self,control,option) end)
        end
        return label,control
    end
    function screen:keyPressHandler(key,...)
        local dialog=MainOptions.setKeybindDialog
        if dialog and dialog.twChooseKey then return dialog.twChooseKey(key,...) end
        return press(self,key,...)
    end
    function screen:toUI(...)
        local result=toUI(self,...)
        for _,binding in ipairs(K.keybinds()) do
            local row=binding.option.element
            if row and row.twKeyScreen==self then K.syncRow(binding.option) end
        end
        return result
    end
    function screen:close(...)
        for option in pairs(self.twKeyEdits or {}) do K.syncRow(option) end
        return close(self,...)
    end
    screen.twComboControls=true
end

return M
