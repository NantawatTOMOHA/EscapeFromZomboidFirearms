-- Shared lazy cache for reading saved entries from ModOptions.ini once per boot/save cycle.
-- Avoids redundant full-file reads across startup option modules while invalidating whenever
-- PZAPI.ModOptions:save runs or the file reader changes.
local S={}
TWSavedModOptions=S

local cache=nil
local saveHooked=false

local function hookSave()
    if saveHooked then return end
    local api=rawget(_G,'PZAPI') and PZAPI.ModOptions
    if api and type(api.save)=='function' then
        local orig=api.save
        api.save=function(self,...)
            local res=orig(self,...)
            S.invalidate()
            return res
        end
        saveHooked=true
    end
end

function S.invalidate()
    cache=nil
end

function S.read()
    hookSave()
    local readerFn=rawget(_G,'getFileReader')
    if cache and cache.readerFn==readerFn then
        return cache,true
    end
    if type(readerFn)~='function' then
        return nil,false
    end
    local byPage,tagsByPage,byId,sliders,keybinds,pages={},{},{},{},{},{}
    local entries={}
    local file
    local ok=pcall(function()
        file=readerFn('ModOptions.ini',false)
        if not file then return end
        while true do
            local line=file:readLine()
            if line==nil then break end
            local kind,pageId,id,value,tag=string.match(line,'^([^|]*)|([^|]*)|([^|]*)|([^|\r\n]*)|?([^\r\n]*)$')
            if pageId and id then
                pages[pageId]=true
                local pTable=byPage[pageId]
                if not pTable then pTable={};byPage[pageId]=pTable end
                pTable[id]=value
                if tag and tag~='' then
                    local tTable=tagsByPage[pageId]
                    if not tTable then tTable={};tagsByPage[pageId]=tTable end
                    tTable[id]=tag
                end
                byId[id]=value
                if kind=='slider' then
                    local num=tonumber(value)
                    if num then sliders[id]=num end
                elseif kind=='keybind' then
                    keybinds[#keybinds+1]={page=pageId,id=id,value=tonumber(value)}
                end
                entries[#entries+1]={kind=kind,page=pageId,id=id,value=value,tag=tag}
            end
        end
    end)
    if file then pcall(function() file:close() end) end
    if not ok then
        return nil,false
    end
    cache={
        readerFn=readerFn,
        byPage=byPage,
        tagsByPage=tagsByPage,
        byId=byId,
        sliders=sliders,
        keybinds=keybinds,
        pages=pages,
        entries=entries,
    }
    return cache,true
end

function S.rawValue(id,allowedPages,wantKind)
    local data,ok=S.read()
    if not ok or not data then return nil end
    if not allowedPages and not wantKind then
        return data.byId[id]
    end
    local found
    local entries=data.entries
    for i=1,#entries do
        local e=entries[i]
        if e.id==id and (not wantKind or e.kind==wantKind) and (not allowedPages or allowedPages[e.page]) then
            found=e.value
        end
    end
    return found
end

function S.bool(id,allowedPages)
    local v=S.rawValue(id,allowedPages)
    if v=='true' then return true end
    if v=='false' then return false end
    return nil
end

function S.number(id,allowedPages,wantKind)
    local v=S.rawValue(id,allowedPages,wantKind)
    if v==nil then return nil end
    local n=tonumber(v)
    if n~=nil and n==n then return n end
    return nil
end

function S.allSliders()
    local data,ok=S.read()
    if not ok or not data then return {} end
    local out={}
    for id,num in pairs(data.sliders) do out[id]=num end
    return out
end

function S.pagesAndTags(minePages)
    local data,ok=S.read()
    if not ok or not data then return {},false,{} end
    local withLayout=false
    if minePages then
        for p in pairs(minePages) do
            if data.pages[p] then withLayout=true;break end
        end
    end
    return data.byPage,withLayout,data.tagsByPage
end

function S.legacyKeys(ownsPage)
    local data,ok=S.read()
    if not ok or not data then return nil,nil,false end
    local found=false
    for p in pairs(data.pages) do
        if ownsPage(p) then found=true;break end
    end
    local optionKeys={}
    local keybinds=data.keybinds
    for i=1,#keybinds do
        local row=keybinds[i]
        if ownsPage(row.page) then optionKeys[row.id]=row.value end
    end
    return found,optionKeys,true
end

hookSave()
return S
