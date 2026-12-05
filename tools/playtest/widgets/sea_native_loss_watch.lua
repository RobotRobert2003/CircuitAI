function widget:GetInfo()
    return {name="SEA native loss observer",layer=127,enabled=true}
end

local wounded={}
local function changeHealth(percent)
    for _,id in ipairs(wounded) do
        Spring.SendLuaRulesMsg("$dev$:sethealth "..id..":"..percent)
    end
end
local function verifyHealth(percent)
    for _,id in ipairs(wounded) do
        local health,maximum=Spring.GetUnitHealth(id)
        if not health or math.abs(health/maximum-percent/100)>.02 then
            Spring.Echo("[NativeLossTest] ERROR health or survival mismatch unit="..id)
            return
        end
    end
    Spring.Echo("[NativeLossTest] two surviving hulls health="..percent)
end
function widget:GameFrame(frame)
    if frame==90*30 then
        local ids=Spring.GetTeamUnitsByDefs(0,UnitDefNames.armroy.id) or {}
        table.sort(ids)
        if #ids<2 then
            Spring.Echo("[NativeLossTest] ERROR missing first-wave hulls")
            return
        end
        wounded={ids[1],ids[2]}
        changeHealth(70)
    elseif frame==91*30 and #wounded==2 then
        verifyHealth(70)
    elseif frame==130*30 and #wounded==2 then
        changeHealth(100)
    elseif frame==131*30 and #wounded==2 then
        verifyHealth(100)
    end
end
