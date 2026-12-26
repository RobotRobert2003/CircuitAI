function widget:GetInfo()
    return {name = "SEA opening observer", desc = "Armada natural-start opening evidence",
        author = "CircuitAI", date = "2026", license = "GPL-2.0-or-later", layer = 0, enabled = true}
end

local GetUnitDefID = Spring.GetUnitDefID
local GetUnitPosition = Spring.GetUnitPosition
local GetTeamUnits = Spring.GetTeamUnits
local GetUnitHealth = Spring.GetUnitHealth
local assault = {armdecade=true, coresupp=true, legnavyscout=true}
local constructors = {armcs=true, corcs=true, legnavyconship=true}
local commander, completed, assisted, started, finished = nil, 0, 0, 0, 0
local helped, boats, resumed = {}, {}, false

function widget:GameFrame(frame)
    if frame%30==0 and next(boats) then
        for id,start in pairs(boats) do
            local x,_,z=GetUnitPosition(id)
            if not x then boats[id]=nil
            elseif (x-start.x)^2+(z-start.z)^2>=2000^2 then
                Spring.Echo("[SeaOpening] advanced hull="..id.." distance>=2000")
                boats[id]=nil
            end
        end
    end
    if frame%5~=0 then return end
    if not commander then
        for _,id in ipairs(GetTeamUnits(0) or {}) do
            local def=UnitDefs[GetUnitDefID(id)]
            if def and def.customParams and def.customParams.iscommander then commander=id; break end
        end
    end
    local target=commander and Spring.GetUnitIsBuilding(commander)
    local def=target and UnitDefs[GetUnitDefID(target)]
    if completed>=5 then
        if def and not assault[def.name] and not helped[target] then
            helped[target]=true
            Spring.Echo("[SeaOpening] commander resumed unit="..def.name.." assisting=true")
        end
        return
    end
    if def and assault[def.name] and not helped[target] then
        helped[target]=true
        assisted=assisted+1
        Spring.Echo("[SeaOpening] commander assisting hull="..target.." assisted="..assisted)
    end
end

function widget:Initialize()
    Spring.Echo("[SeaOpening] observer loaded")
end

function widget:UnitFinished(unitID, unitDefID, unitTeam)
    local name = UnitDefs[unitDefID].name
    if unitTeam==0 and completed<5 and assault[name] then
        completed=completed+1
        if not helped[unitID] then Spring.Echo("[SeaOpening] invalid unassisted hull") end
        if completed==5 then
            Spring.Echo("[SeaOpening] wave completed=5 assisted="..assisted.." constructors="..finished)
        end
        local x,_,z=GetUnitPosition(unitID)
        boats[unitID]={x=x,z=z}
    end
    if unitTeam==0 and constructors[name] then
        finished=finished+1
        Spring.Echo("[SeaOpening] constructor finished unit="..name)
    end
    if name == "armmex" or name == "armtide" or name == "armsy" or name == "armfrad"
        or name == "corsy" or name == "corfrad" or name == "legsy" or name == "legfrad" then
        Spring.Echo("[SeaOpening] finished team=" .. unitTeam .. " unit=" .. name .. " id=" .. unitID)
    end
end

function widget:UnitCreated(unitID, unitDefID, unitTeam, builderID)
    if unitTeam==0 and completed==5 and commander and builderID==commander then
        Spring.Echo("[SeaOpening] commander resumed unit="..UnitDefs[unitDefID].name)
    end
    local createdName = UnitDefs[unitDefID].name
    if unitTeam==0 and completed==5 and not resumed and builderID then
        local producer=UnitDefs[GetUnitDefID(builderID)]
        if producer and (producer.name=="armsy" or producer.name=="corsy" or producer.name=="legsy") then
            resumed=true
            Spring.Echo("[SeaOpening] yard resumed unit="..createdName)
        end
    end
    if unitTeam==0 and completed<5 then
        if constructors[createdName] then
            started=started+1
            if started>1 then Spring.Echo("[SeaOpening] invalid duplicate constructor") end
        elseif assault[createdName] and finished~=1 then
            Spring.Echo("[SeaOpening] invalid hull before constructor")
        end
    end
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
