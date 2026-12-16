-- Kahlua2-safe sorting helpers with an O(N) already-sorted fast path and
-- iterative O(N log N) heapsort fallback (no recursion, no extra tables).
-- Avoids worst-case quadratic behavior in stdlib.lua Lomuto quicksort on
-- alphabetically ordered data and distribution tables.
local Sort={}

function Sort.values(a,n)
    n=n or #a
    if n<2 then return a end
    local sorted=true
    for i=2,n do
        if a[i]<a[i-1] then sorted=false; break end
    end
    if sorted then return a end
    for start=math.floor(n/2),1,-1 do
        local rv=a[start]
        local root=start
        while true do
            local child=root*2
            if child>n then break end
            local cv=a[child]
            if child+1<=n then
                local cv2=a[child+1]
                if cv<cv2 then child=child+1; cv=cv2 end
            end
            if rv<cv then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    for last=n,2,-1 do
        local rv=a[last]
        a[last]=a[1]
        local lim=last-1
        local root=1
        while true do
            local child=root*2
            if child>lim then break end
            local cv=a[child]
            if child+1<=lim then
                local cv2=a[child+1]
                if cv<cv2 then child=child+1; cv=cv2 end
            end
            if rv<cv then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    return a
end

function Sort.byField(a,field,n)
    n=n or #a
    if n<2 then return a end
    local sorted=true
    local prev=a[1][field]
    for i=2,n do
        local cur=a[i][field]
        if cur<prev then sorted=false; break end
        prev=cur
    end
    if sorted then return a end
    for start=math.floor(n/2),1,-1 do
        local rv=a[start]
        local rk=rv[field]
        local root=start
        while true do
            local child=root*2
            if child>n then break end
            local cv=a[child]
            local ck=cv[field]
            if child+1<=n then
                local cv2=a[child+1]
                local ck2=cv2[field]
                if ck<ck2 then child=child+1; cv=cv2; ck=ck2 end
            end
            if rk<ck then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    for last=n,2,-1 do
        local rv=a[last]
        local rk=rv[field]
        a[last]=a[1]
        local lim=last-1
        local root=1
        while true do
            local child=root*2
            if child>lim then break end
            local cv=a[child]
            local ck=cv[field]
            if child+1<=lim then
                local cv2=a[child+1]
                local ck2=cv2[field]
                if ck<ck2 then child=child+1; cv=cv2; ck=ck2 end
            end
            if rk<ck then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    return a
end

function Sort.by(a,cmp,n)
    n=n or #a
    if n<2 then return a end
    local sorted=true
    for i=2,n do
        if cmp(a[i],a[i-1]) then sorted=false; break end
    end
    if sorted then return a end
    for start=math.floor(n/2),1,-1 do
        local rv=a[start]
        local root=start
        while true do
            local child=root*2
            if child>n then break end
            local cv=a[child]
            if child+1<=n then
                local cv2=a[child+1]
                if cmp(cv,cv2) then child=child+1; cv=cv2 end
            end
            if cmp(rv,cv) then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    for last=n,2,-1 do
        local rv=a[last]
        a[last]=a[1]
        local lim=last-1
        local root=1
        while true do
            local child=root*2
            if child>lim then break end
            local cv=a[child]
            if child+1<=lim then
                local cv2=a[child+1]
                if cmp(cv,cv2) then child=child+1; cv=cv2 end
            end
            if cmp(rv,cv) then
                a[root]=cv
                root=child
            else
                break
            end
        end
        a[root]=rv
    end
    return a
end

return Sort
