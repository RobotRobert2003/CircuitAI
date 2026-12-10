function widget:GetInfo()
    return {name="TACTICAL surface-fire probe",desc="Amphibious tanks hold fire while submerged",author="CircuitAI",layer=120,enabled=true}
end

local defs={"armcroc","corsala","corparrow"}
local tracked={}
local queued={}
local spawned=false
local reported=false
local stable={}
local enemy=1

local function echo(text) Spring.Echo("[SurfaceFire] "..text) end
local function give(name,team,x,z)
    queued[#queued+1]="give "..name.." "..team.." @"..x..","..Spring.GetGroundHeight(x,z)..","..z
end
local function point(def,water,minDistance)
    local startX,_,startZ=Spring.GetTeamStartPosition(0)
    for radius=minDistance,minDistance+3200,128 do
        for spoke=0,15 do
            local x=startX+radius*math.cos(spoke*math.pi/8)
            local z=startZ+radius*math.sin(spoke*math.pi/8)
            if x>96 and z>96 and x<Game.mapSizeX-96 and z<Game.mapSizeZ-96 then
                local h=Spring.GetGroundHeight(x,z)
                if (water and h < -80 or not water and h >= 0)
                    and Spring.TestMoveOrder(UnitDefNames[def].id,x,h,z,0,0,0,true,true,false) then
                    return x,z
                end
            end
        end
    end
    return nil
end

function widget:UnitCreated(id,unitDef,team)
    if team~=0 or not spawned then return end
    local name=UnitDefs[unitDef].name
    for _,wanted in ipairs(defs) do
        if name==wanted and not tracked[id] then
            tracked[id]={name=name,seen=false}
            stable[name]=0
        end
    end
end

function widget:GameFrame(frame)
    if frame==60 then Spring.SendCommands({"cheat 1","globallos"}) end
    if frame==300 and not spawned then
        spawned=true
        for _,unit in ipairs(defs) do
            local x,z=point(unit,true,600)
            if x then give(unit,0,x,z) else echo("INVALID no water site for "..unit) end
        end
        local x,z=point("armcroc",false,600)
        if x then give("armsolar",enemy,x,z) else echo("INVALID no land target") end
    end
    if frame%30==0 and spawned then
        local good=true
        local found=0
        for id,u in pairs(tracked) do
            if Spring.ValidUnitID(id) and not Spring.GetUnitIsDead(id) then
                found=found+1
                local x,y,z=Spring.GetUnitPosition(id)
                local h=Spring.GetGroundHeight(x,z)
                local state=Spring.GetUnitStates(id) or {}
                local submerged=h < -80 and y < -20
                if submerged then
                    u.seen=true
                    if state.firestate==0 then stable[u.name]=stable[u.name]+1
                    else
                        stable[u.name]=0
                        echo("BAD firing unit="..u.name.." fire="..tostring(state.firestate)
                            .." ground="..math.floor(h).." unit_y="..math.floor(y))
                    end
                end
            end
        end
        if found<#defs then good=false end
        for _,unit in ipairs(defs) do
            local seen=false
            for _,u in pairs(tracked) do if u.name==unit and u.seen then seen=true break end end
            if not seen or stable[unit]<3 then good=false end
        end
        if good and not reported then
            reported=true
            echo("PASS surface-only fire hold while submerged")
        end
    end
    if #queued>0 then Spring.SendCommands(queued);queued={} end
end
