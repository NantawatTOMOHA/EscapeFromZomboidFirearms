local C=require('TW/Core')
local R=require('TW/Runtime')
local U=require('TW/UIHelpers')
local Theme=require('TW/TarkovUI/Theme')
local D=C.data
local Progress={}

-- Progress of the queued work in the middle of the screen: a bar of the action
-- in progress with a spinning wheel; a build shows its step.
function Progress.start(self,total,mode,tpl)
    self.progress={total=math.max(1,total),mode=mode,tpl=tpl,started=getTimestampMs()}
end
function Progress.state(self,onlyPending)
    local p=self.progress
    if not p or not self.pending then return nil end
    local queue=ISTimedActionQueue.getTimedActionQueue(self.player).queue
    local current=queue[1]
    if onlyPending and current~=self.pending then current=nil end
    local remaining=#queue
    local step=math.max(1,math.min(p.total,p.total-remaining+1))
    local delta=0
    if current and current.getJobDelta then
        local ok,value=pcall(current.getJobDelta,current)
        if ok and type(value)=='number' then delta=math.max(0,math.min(1,value)) end
    end
    -- What this step handles: the part it installs, the part it takes off, the item it moves.
    local tpl,name
    if current then
        tpl=current.tpl or current.part and R.meta(current.part) and R.meta(current.part).tpl
        if not tpl and current.weapon and current.path then tpl=R.tree(current.weapon)[current.path] end
        if not tpl and current.item and current.item.getName then name=current.item:getName() end
    end
    tpl=tpl or p.tpl
    local mode=current and current.mode or p.mode
    return {step=step,total=p.total,delta=delta,overall=math.min(1,((step-1)+delta)/p.total),tpl=tpl,name=name,mode=mode}
end
function Progress.draw(self)
    local s=self:progressState()
    if not s then return end
    local k=self.k
    local W,H=self.width,self.height
    local removing=s.mode=='remove' or s.mode=='removeBranch' or s.mode=='removeAssembly' or s.mode=='takeSource'
    local title=getText(removing and 'IGUI_TWK_ProgressRemove' or 'IGUI_TWK_ProgressInstall')
    if s.total>1 then title=getText('IGUI_TWK_ProgressBuild',tostring(s.step),tostring(s.total)) end
    local name=s.tpl and D.items[s.tpl] and U.partName(s.tpl) or s.name or ''
    local px,npx=math.floor(30*k),math.floor(26*k)
    local pad,r=math.floor(30*k),math.floor(46*k)
    local textX=pad+2*r+pad
    -- As wide as the title and the part's full name need, within the screen; a name longer than
    -- that takes a second line.
    local need=math.max(Theme.textWidth(title,px,Theme.FONT_BOLD),Theme.textWidth(name,npx))
    local w=math.ceil(math.min(W-48*k,math.max(860*k,math.min(W-80*k,textX+need+pad+1))))
    local lines=Theme.wrap(name,w-textX-pad,npx,2)
    local h=math.floor(170*k+(math.max(1,#lines)-1)*Theme.lineHeight(npx))
    local x,y=math.floor((W-w)/2),math.floor(H*0.5-h/2)
    Theme.fill(self,x,y,w,h,Theme.BLACK,0.82)
    Theme.frame(self,x,y,w,h,Theme.CELL_BORDER,0.9,math.max(1,math.floor(2*k)))
    -- Spinner: a ring with a turning arc (Tarkov's loading wheel).
    local cx,cy=x+pad+r,y+h/2
    local t=getTimestampMs()/1000
    Theme.ring(self,cx,cy,r,math.max(2,math.floor(7*k)),Theme.DIM,0.6)
    Theme.arc(self,cx,cy,r,math.max(2,math.floor(7*k)),t*5.2,t*5.2+math.pi*0.6+math.pi*0.9*s.delta,Theme.PROGRESS,1)
    local tx=x+textX
    Theme.text(self,title,tx,y+math.floor(22*k),px,Theme.WHITE,1,Theme.FONT_BOLD)
    for i,line in ipairs(lines) do
        Theme.text(self,line,tx,y+math.floor(22*k)+Theme.lineHeight(px)+(i-1)*Theme.lineHeight(npx),npx,Theme.MUTED)
    end
    local bw=x+w-tx-pad
    local by=y+h-math.floor(46*k)
    local bh=math.floor(16*k)
    Theme.fill(self,tx,by,bw,bh,Theme.BUTTON,1)
    Theme.fill(self,tx,by,math.floor(bw*s.overall),bh,Theme.PROGRESS,1)
    Theme.frame(self,tx,by,bw,bh,Theme.CELL_BORDER,0.9,1)
    local pct=string.format('%d%%',math.floor(s.overall*100+0.5))
    Theme.text(self,pct,x+w-math.floor(30*k)-Theme.textWidth(pct,math.floor(24*k)),by-Theme.lineHeight(math.floor(24*k))-math.floor(4*k),math.floor(24*k),Theme.WHITE)
end

return Progress
