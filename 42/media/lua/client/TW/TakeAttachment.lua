local R=require('TW/Runtime')
local I=require('TW/AssemblyInventory')
require('TW/Action')
require('TW/AttachmentAction')

return function(player,base,path,id,name,container,enqueue)
    if base:getContainer()~=container or not I.available(player,base) then return end
    local _,_,info=R.describeAttachmentSource(player,base,path,id)
    if not info then return end
    local queue=enqueue or ISTimedActionQueue.add
    if not info.donor then
        queue(ISTWAttachmentAction:new(player,base,nil,path,id,container))
        return
    end
    local text=getText('ContextMenu_TW_TakeFromWeapon',name,base:getName())
    if info.incomplete then text=text..' '..getText('ContextMenu_TW_AttachmentDonorIncomplete') end
    if info.children>0 then text=text..' '..getText('ContextMenu_TW_AttachmentDonorChildren',info.children) end
    require('ISUI/ISModalDialog')
    local modal=ISModalDialog:new(0,0,480,165,text,true,player,function(p,button)
        if button.internal=='YES' and base:getContainer()==container and I.available(p,base) then
            queue(ISTWAssemblyAction:new(p,base,'takeSource',path,nil,nil,id,nil,info.signature,nil,nil,nil,container))
        end
    end,player:getPlayerNum())
    modal:initialise()
    modal:addToUIManager()
end
