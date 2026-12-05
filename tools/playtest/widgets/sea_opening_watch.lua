function widget:GetInfo()
    return {name = "SEA opening observer", desc = "Armada natural-start opening evidence",
        author = "CircuitAI", date = "2026", license = "GPL-2.0-or-later", layer = 0, enabled = true}
end

local GetUnitDefID = Spring.GetUnitDefID
local GetUnitPosition = Spring.GetUnitPosition
local GetTeamUnits = Spring.GetTeamUnits
local GetUnitHealth = Spring.GetUnitHealth

function widget:Initialize()
    Spring.Echo("[SeaOpening] observer loaded")
end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
    local name = UnitDefs[unitDefID].name
    if name == "armmex" or name == "armtide" or name == "armsy" or name == "armfrad"
        or name == "corsy" or name == "corfrad" or name == "legsy" or name == "legfrad" then
        Spring.Echo("[SeaOpening] finished team=" .. unitTeam .. " unit=" .. name .. " id=" .. unitID)
    end
end

function widget:UnitCreated(unitID, unitDefID, unitTeam, builderID)
    local createdName = UnitDefs[unitDefID].name
    if createdName == "armfrad" or createdName == "corfrad" or createdName == "legfrad" then
        local builderDef = builderID and GetUnitDefID(builderID)
        local builderName = builderDef and UnitDefs[builderDef].name or "unknown"
        Spring.Echo("[SeaOpening] radar-created team=" .. unitTeam .. " unit=" .. createdName
            .. " id=" .. unitID .. " builder=" .. builderName)
    end
    if UnitDefs[unitDefID].name ~= "armsy" then return end
    local mexes, tidals, commander, allMexes = 0, 0, nil, 0
    local sx, _, sz = Spring.GetTeamStartPosition(unitTeam)
    local positions = {}
    for _, id in ipairs(GetTeamUnits(unitTeam) or {}) do
        local defID = GetUnitDefID(id)
        if defID then
            local name = UnitDefs[defID].name
            local _, _, _, _, progress = GetUnitHealth(id)
            if progress and progress >= 1 then
                if name == "armmex" then
                    allMexes = allMexes + 1
                    local mx, _, mz = GetUnitPosition(id)
                    positions[#positions + 1] = string.format("%.0f:%.0f", mx, mz)
                    if (mx - sx)^2 + (mz - sz)^2 <= 900^2 then mexes = mexes + 1 end
                end
                if name == "armtide" then tidals = tidals + 1 end
                if name == "armcom" then commander = id end
            end
        end
    end
    local x, _, z = GetUnitPosition(unitID)
    local cx, _, cz
    if commander then cx, _, cz = GetUnitPosition(commander) end
    local distance = -1
    if x and cx then distance = math.sqrt((x - cx)^2 + (z - cz)^2) end
    Spring.Echo(string.format("[SeaOpening] yard team=%d mex=%d tidals=%d commanderDistance=%.0f totalMex=%d positions=%s",
        unitTeam, mexes, tidals, distance, allMexes, table.concat(positions, ";")))
end
