function widget:GetInfo()
    return {name="Tactical preview checks", desc="Check the published Tactical lane records", author="CircuitAI", layer=110, enabled=true}
end

local reported = false
local function hasYard()
    for _, name in ipairs({"armsy","corsy","legsy","armasy","corasy","legadvshipyard"}) do
        local def = UnitDefNames[name]
        if def and Spring.GetTeamUnitDefCount(0, def.id) > 0 then return true end
    end
    return false
end

local hidden = false
function widget:GameFrame(frame)
    if frame % 30 ~= 0 or not WG.barbplans or not WG.barb then return end
    local line = WG.barb.Value(0, "frontlanes")
    if not line then return end
    local kinds, count = {}, 0
    for factory, kind, status, points in line:gmatch(";(-?%d+),(%d+),(-?%d+),([^;]+)") do
        count = count + 1
        kinds[tonumber(kind)] = tonumber(status)
        if not reported and kind == "4" then Spring.Echo("[PreviewCheck] shared "..factory.." "..status.." "..points) end
    end
    if count == 0 then return end
    if count == 1 and kinds[4] and hasYard() then
        if not hidden then Spring.Echo("[PreviewCheck] PASS yard hides naval partial") end
        hidden = true
        return
    end
    hidden = false
    if count ~= 2 or not kinds[4] or not kinds[7] then
        Spring.Echo("[PreviewCheck] FAIL expected exactly shared and naval")
        return
    end
    if reported or kinds[4] ~= -1 or kinds[7] == -3 then return end
    WG.barbplans.SetTheatres(0)
    reported = true
    Spring.Echo("[PreviewCheck] PASS shared and naval")
end
