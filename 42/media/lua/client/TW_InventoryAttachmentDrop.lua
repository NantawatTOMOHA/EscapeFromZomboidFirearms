require('ISUI/ISInventoryPane')
require('ISUI/ISModalDialog')
require('ISUI/ISToolTipInv')
local A=require('TW/AttachmentAssembly')
local C=require('TW/Core')
local R=require('TW/Runtime')
local I=require('TW/AssemblyInventory')
local U=require('TW/UIHelpers')
local Search=require('TW/AttachmentSearch')
local takeAttachment=require('TW/TakeAttachment')
require('TW/Action')
require('TW/AttachmentAction')

local function nativeTarget(pane,x,y)
    if pane.mode~='details' or not pane.items or not pane.inventory or not pane.inventoryPage or pane.inventoryPage.isCollapsed or x<0 or x>=pane:getWidth()
        or y+pane:getYScroll()<pane.headerHgt or y+pane:getYScroll()>=pane:getHeight() then return nil end
    if pane:isVScrollBarVisible() and x>=pane.vscroll:getX() then return nil end
    local index=pane:rowAt(x,y-pane.headerHgt)
    local entry=pane.items[index]
    if not entry then return nil end
    if instanceof(entry,'InventoryItem') then return entry,index end
    if entry.items and #entry.items==2 then return entry.items[1],index end
end

-- Keep installed children outside vanilla's draggable inventory list. They have
-- slot paths and physical IDs but no loose item in the container.
local function expandedRow(pane,x,y)
    local view=pane.twAttachmentDetails
    if not view or view.container~=pane.inventory or not view.top or x<view.left or x>=pane:getWidth() then return nil end
    local line=math.floor((y+pane:getYScroll()-view.top)/pane.itemHgt)
    if line<0 or line>=view.visible then return nil end
    return view,view.rows[view.first+line]
end

local function targetAt(pane,x,y)
    local view,row=expandedRow(pane,x,y)
    if row then return view.base,view.index,row.path,row.id end
    return nativeTarget(pane,x,y)
end

local function readDetails(base)
    local result={}
    if R.key(base) then
        local _,entries=R.view(base)
        for _,entry in ipairs(entries) do
            if A.template(entry.part) then
                result[#result+1]={path=entry.path,tpl=entry.tpl,id=entry.part:getID(),name=entry.part:getName()}
            end
        end
    elseif A.template(base) then
        for path,row in pairs(A.children(base) or {}) do
            result[#result+1]={path=path,tpl=row.tpl,id=row.id,name=row.name or U.partName(row.tpl)}
        end
    end
    table.sort(result,function(a,b) return a.path<b.path end)
    return result
end

local function fits(pane,x,y)
    local drag=ISMouseDrag.dragging
    local origin=ISMouseDrag.draggingFocus
    if not (drag and origin and origin.dragStarted) or pane.player~=0 or getCore():isTutorial() then return nil end
    local items=ISInventoryPane.getActualItems(drag)
    local part=#items==1 and items[1] or nil
    local partTpl=A.template(part)
    if not partTpl then return nil end
    local base,index,childPath,childID=targetAt(pane,x,y)
    if not base or base==part then return nil end
    local player=getSpecificPlayer(pane.player)
    if not (I.available(player,base) and I.available(player,part)) then return nil end
    local weapon=R.key(base)
    local tpl=not weapon and A.template(base)
    if not (weapon or tpl) then return nil end
    local children=not weapon and A.children(base)
    local tree=weapon and R.tree(base) or A.tree(children)
    local slots=weapon and C.allSlots(weapon,tree) or C.partSlots(tpl,tree)
    local installed=weapon and R.parts(base)
    local moveBase=not R.inInventory(player,base)
    local movePart=not R.inInventory(player,part)
    local free,occupied={},{}
    for _,slot in ipairs(slots) do
        for _,allowed in ipairs(slot.definition.allowed) do
            if allowed==partTpl and (not childPath or slot.path==childPath) then
                local ok,previous
                if weapon then
                    if slot.tpl then
                        ok=R.canReplaceAssembly(player,base,part,slot.path,moveBase,movePart)
                        previous=installed[slot.path]
                    else
                        ok=R.canInstall(player,base,part,slot.path,moveBase,movePart)
                    end
                elseif slot.tpl then
                    local row,_,remaining=A.split(children,slot.path)
                    ok=A.withChild(base,part,slot.path,remaining)
                    previous=row
                else
                    ok=A.withChild(base,part,slot.path)
                end
                if ok then
                    local list=previous and occupied or free
                    local id,name
                    if previous then
                        if weapon then id,name=previous:getID(),previous:getName()
                        else id,name=previous.id,previous.name or U.partName(previous.tpl) end
                    end
                    if not childPath or id==childID then list[#list+1]={path=slot.path,id=id,name=name} end
                end
                break
            end
        end
    end
    local choices=#free>0 and free or occupied
    if #choices>0 then return {player=player,base=base,part=part,weapon=weapon,tree=tree,choices=choices,index=index,childPath=childPath} end
end

local function queue(drop,choice)
    local player,base,part=drop.player,drop.base,drop.part
    if base:getContainer()~=drop.targetContainer or part:getContainer()~=drop.partContainer
        or not (I.available(player,base) and I.available(player,part)) then
        player:Say(U.reason('notInInventory'))
        return
    end
    if choice.id then
        local previous=drop.weapon and R.parts(base)[choice.path] or (A.children(base) or {})[choice.path]
        local id=previous and (drop.weapon and previous:getID() or previous.id)
        if id~=choice.id then player:Say(U.reason('invalidItem')); return end
    end
    local action
    if drop.weapon then
        action=ISTWAssemblyAction:new(player,base,choice.id and 'dropReplace' or 'dropInstall',choice.path,part,nil,choice.id,
            '',drop.signature,nil,choice.targetSignature,nil,drop.partContainer,drop.targetContainer)
    else
        action=ISTWAttachmentAction:new(player,base,part,choice.path,choice.id,drop.targetContainer,drop.partContainer)
    end
    ISTimedActionQueue.add(action)
end

local function take(pane,view,row)
    takeAttachment(getSpecificPlayer(pane.player),view.base,row.path,row.id,row.name,view.container)
    pane.twAttachmentDetails=nil
end

local mouseDown=ISInventoryPane.onMouseDown
function ISInventoryPane:onMouseDown(x,y)
    local view,row=expandedRow(self,x,y)
    if row then
        self.twPressedDetail=row
        return true
    end
    local base,index=nativeTarget(self,x,y)
    if base and x<self.column2 then
        local rows=readDetails(base)
        if #rows>0 then
            local previous=self.twAttachmentDetails
            self.twAttachmentDetails=nil
            if not previous or previous.base~=base then
                self.twAttachmentDetails={base=base,rows=rows,index=index,container=self.inventory,first=1}
            end
            self.twClickedDisclosure=true
            return true
        end
    end
    return mouseDown(self,x,y)
end

local wheel=ISInventoryPane.onMouseWheel
function ISInventoryPane:onMouseWheel(delta)
    local view=expandedRow(self,self:getMouseX(),self:getMouseY())
    if view and #view.rows>view.visible then
        view.first=math.max(1,math.min(#view.rows-view.visible+1,view.first+(delta>0 and 1 or -1)))
        return true
    end
    return wheel(self,delta)
end

local function choose(drop,choice)
    if not choice.id then queue(drop,choice); return end
    local message=getText('ContextMenu_TW_ConfirmAttachmentDrop',choice.name,drop.part:getName())
    local modal=ISModalDialog:new(0,0,440,150,message,true,drop,function(target,button)
        if button.internal=='YES' then queue(target,choice) end
    end,drop.player:getPlayerNum())
    modal:initialise()
    modal:addToUIManager()
end

local mouseUp=ISInventoryPane.onMouseUp
function ISInventoryPane:onMouseUp(x,y)
    if self.twClickedDisclosure then self.twClickedDisclosure=nil; return true end
    if self.twPressedDetail then
        local view,row=expandedRow(self,x,y)
        local pressed=self.twPressedDetail
        self.twPressedDetail=nil
        if row==pressed then
            local menu=ISContextMenu.get(self.player,getMouseX(),getMouseY())
            menu:addOption(getText('ContextMenu_TW_TakeAttachment',row.name,U.slotName(row.path)),self,take,view,row)
        end
        return true
    end
    local drop=fits(self,x,y)
    if not drop then return mouseUp(self,x,y) end
    local origin=ISMouseDrag.draggingFocus
    ISMouseDrag.dragging,ISMouseDrag.draggingFocus=nil,nil
    mouseUp(origin,0,0)
    drop.partContainer,drop.targetContainer=drop.part:getContainer(),drop.base:getContainer()
    if drop.weapon then
        local _,_,info=R.describeAttachmentSource(drop.player,drop.part,'',drop.part:getID())
        if not info then drop.player:Say(U.reason('notInInventory')); return true end
        drop.signature=info.signature
        for _,choice in ipairs(drop.choices) do choice.targetSignature=R.attachmentSignature(drop.base,choice.path) end
    end
    if #drop.choices==1 then
        choose(drop,drop.choices[1])
    else
        local menu=ISContextMenu.get(drop.player:getPlayerNum(),getMouseX(),getMouseY())
        local occurrences={}
        for _,choice in ipairs(drop.choices) do
            local name=U.slotName(choice.path,drop.weapon)
            occurrences[name]=(occurrences[name] or 0)+1
        end
        for _,choice in ipairs(drop.choices) do
            local name=U.slotName(choice.path,drop.weapon)
            if occurrences[name]>1 then
                local parent=C.parent(choice.path)
                while parent~='' do
                    local tpl=drop.tree[parent]
                    local label=U.slotName(parent,drop.weapon)
                    if tpl then label=label..' ('..U.shortName(tpl)..')' end
                    name=label..' / '..name
                    parent=C.parent(parent)
                end
            end
            if choice.name then name=name..' · '..choice.name end
            menu:addOption(name,drop,choose,choice)
        end
    end
    return true
end

local renderDetails=ISInventoryPane.renderdetails
function ISInventoryPane:renderdetails(doDragged)
    local player=not doDragged and getSpecificPlayer(self.player)
    if not player or not Search.active(player) then return renderDetails(self,doDragged) end

    local native,owner=self.itemsToHighlight,self.itemsToHighlightOwner
    if native and (not owner or not owner:isReallyVisible()) then native,owner=nil,nil end
    local originalDraw=rawget(self,'drawRect')
    local draw=self.drawRect
    local pending,cached=false,{}

    -- The native highlight lookup immediately precedes the highlight rectangle.
    -- Draw search results there, while the inventory row stencil is still active.
    self.itemsToHighlightOwner=self
    self.itemsToHighlight=setmetatable({}, {__index=function(_,item)
        local match=cached[item]
        if match==nil then
            match=Search.matches(player,item)==true
            cached[item]=match
        end
        pending=match
        return match or (native and native[item])
    end})
    self.drawRect=function(pane,x,y,w,h,a,r,g,blue)
        if pending then
            pending=false
            draw(pane,x,y,w,h,0.35,0.13,0.62,0.30)
            return draw(pane,x,y,5,h,0.95,0.40,0.96,0.56)
        end
        return draw(pane,x,y,w,h,a,r,g,blue)
    end
    local ok,err=pcall(renderDetails,self,doDragged)
    self.drawRect=originalDraw
    self.itemsToHighlight,self.itemsToHighlightOwner=native,owner
    if not ok then error(err,0) end
end

local render=ISInventoryPane.render
function ISInventoryPane:render()
    render(self)
    if self.mode~='details' or not self.inventory or not self.inventoryPage or self.inventoryPage.isCollapsed then return end
    local player=getSpecificPlayer(self.player)
    if not player then return end
    local scroll=self:getYScroll()
    local first=math.max(1,math.floor(-scroll/self.itemHgt)+1)
    local last=math.min(#self.items,math.ceil((self:getHeight()-scroll-self.headerHgt)/self.itemHgt))
    local view=self.twAttachmentDetails
    if view then view.top=nil end
    for index=first,last do
        local entry=self.items[index]
        local item=entry.items and entry.items[1] or entry
        local y=self.headerHgt+(index-1)*self.itemHgt
        local children=instanceof(item,'WeaponPart') and A.children(item)
        if (children or R.key(item)) and (not entry.items or #entry.items==2) then
            self:drawTextureScaled(view and view.base==item and self.treeexpicon or self.treecolicon,2,y+2,12,12,1,1,1,0.9)
        end
        if view and view.base==item and view.container==self.inventory then
            view.index=index
            view.visible=math.min(#view.rows,math.max(1,math.floor((self:getHeight()-self.headerHgt)/self.itemHgt)-1))
            view.left=self.column2
            local height=view.visible*self.itemHgt
            view.top=math.max(self.headerHgt,math.min(y+scroll+self.itemHgt,self:getHeight()-height))
            if view.top<=y+scroll and y+scroll>=self.headerHgt+height then view.top=y+scroll-height end
        end
    end
    if view and view.top then
        local width=self:getWidth()-view.left
        self:drawRectStatic(view.left,view.top,width,view.visible*self.itemHgt,1,0.11,0.12,0.13)
        for line=0,view.visible-1 do
            local row=view.rows[view.first+line]
            local y=view.top+line*self.itemHgt
            if Search.matchesTemplate(player,row.tpl) then self:drawRectStatic(view.left,y,width,self.itemHgt,0.5,0.16,0.55,0.24) end
            self:drawText(U.slotName(row.path)..' · '..row.name,view.left+5,y-scroll+1,0.93,0.94,0.95,1,self.font)
        end
    end
    if not self:isMouseOver() then return end
    local drop=fits(self,self:getMouseX(),self:getMouseY())
    if not drop then return end
    local y=self.headerHgt+(drop.index-1)*self.itemHgt
    if drop.childPath and view and view.top then
        for line=0,view.visible-1 do
            if view.rows[view.first+line].path==drop.childPath then y=view.top-scroll+line*self.itemHgt; break end
        end
    end
    self:drawRectStatic(0,y+self:getYScroll(),self:getWidth(),self.itemHgt,0.30,0.13,0.49,0.27)
    self:drawText(getText('ContextMenu_TW_DropAttachment'),self.column3+8,y+2,0.62,1,0.73,1,self.font)
end

local renderTooltip=ISToolTipInv.render
function ISToolTipInv:render()
    renderTooltip(self)
    if not self.followMouse or self.contextMenu or ISContextMenu.instance and ISContextMenu.instance.visibleCheck then return end
    local item=self.item
    if not item or not instanceof(item,'WeaponPart') or not A.children(item) then return end
    local rows=readDetails(item)
    if #rows==0 then return end
    local font,pad=UIFont.Small,6
    local tm=getTextManager()
    local rowHeight=tm:getFontHeight(font)
    local heading=getText('IGUI_TW_InstalledAttachments')
    local lines={heading}
    for _,row in ipairs(rows) do lines[#lines+1]=row.name end
    local width=self:getWidth()
    for _,line in ipairs(lines) do width=math.max(width,tm:MeasureStringX(font,line)+pad*2) end
    width=math.min(width,getCore():getScreenWidth())
    local height=#lines*rowHeight+pad*2
    local x=math.min(0,getCore():getScreenWidth()-self:getX()-width)
    local y=self:getHeight()
    if self:getY()+y+height>getCore():getScreenHeight() then y=-height end
    local color,border=self.backgroundColor,self.borderColor
    self:drawRect(x,y,width,height,math.max(color.a,0.9),color.r,color.g,color.b)
    self:drawRectBorder(x,y,width,height,border.a,border.r,border.g,border.b)
    for i,line in ipairs(lines) do
        self:drawText(line,x+pad,y+pad+(i-1)*rowHeight,0.93,0.94,0.95,1,font)
    end
end

local refreshContainer=ISInventoryPane.refreshContainer
function ISInventoryPane:refreshContainer()
    local selected=self.selected and self:saveSelection({})
    for _,key in ipairs(self.twAttachmentRows or {}) do self.collapsed[key]=nil end
    refreshContainer(self)
    local rows,keys={},{}
    for _,entry in ipairs(self.itemslist) do
        local ordinary={}
        for index=2,#entry.items do
            local item=entry.items[index]
            if instanceof(item,'WeaponPart') and A.children(item) then
                local row={}
                for k,v in pairs(entry) do row[k]=v end
                local name=entry.name..' [EFZ '..item:getID()..']'
                row.name,row.items,row.count,row.weight=name,{item,item},2,item:getUnequippedWeight()
                self.itemindex[name],self.collapsed[name]=row,true
                keys[#keys+1]=name
                rows[#rows+1]=row
            else
                ordinary[#ordinary+1]=item
            end
        end
        if #ordinary==#entry.items-1 then
            rows[#rows+1]=entry
        elseif #ordinary>0 then
            entry.weight=0
            for _,item in ipairs(ordinary) do entry.weight=entry.weight+item:getUnequippedWeight() end
            table.insert(ordinary,1,ordinary[1])
            entry.items,entry.count=ordinary,#ordinary
            rows[#rows+1]=entry
        else
            self.itemindex[entry.name]=nil
        end
    end
    if #keys>0 then
        self.itemslist=rows
        if selected then
            self.selected={}
            self:restoreSelection(selected)
        end
        self:updateScrollbars()
    end
    self.twAttachmentRows=keys
end
