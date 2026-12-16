local W={}

-- Floor inventory shares the engine's general object list with doors and furniture.
function W.structural(square)
    local native=TWGroundItemsNative
    if native and native.structuralObjects and type(square)~='table' then return native.structuralObjects(square) end
    return square:getObjects()
end

return W
