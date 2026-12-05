function widget:GetInfo() return {name="SEA recovery groups fixture",layer=127,enabled=true} end
local subs, cruiser, wreck = {}, nil, nil
local concurrent = false
local function log(s) Spring.Echo("[SeaRecoveryGroups] "..s) end
function widget:Initialize() log("loaded") end
function widget:UnitFinished(id,def,team)
    if team~=0 then return end
    local name=UnitDefs[def].name
    if name=="armrecl" then subs[#subs+1]=id end
    if name=="armcrus" then cruiser=id end
    if name=="armroy" then wreck=id end
end
function widget:GameFrame(f)
    if f==600 then
        if cruiser then Spring.SendLuaRulesMsg("$dev$:sethealth "..cruiser..":10") end
        if wreck then Spring.SendLuaRulesMsg("$dev$:wreckunits "..wreck) end
    end
    if f==2100 then
        Spring.SelectUnitArray({subs[1],subs[3]},false)
        Spring.SendCommands("remove")
        Spring.SelectUnitArray({},false)
        log("removed repair seats")
    end
    if f%15~=0 or f<930 or f>=1800 then return end
    local repairing,salvaging=0,0
    for i,id in ipairs(subs) do
        local cmd=Spring.GetUnitCurrentCommand(id)
        if cmd==CMD.REPAIR then
            if i%2==0 then log("FAIL salvage seat repaired") end
            repairing=repairing+1
        elseif cmd==CMD.RECLAIM or cmd==CMD.RESURRECT then
            if i%2==1 then log("FAIL repair seat salvaged") end
            salvaging=salvaging+1
        end
    end
    if not concurrent and repairing>0 and salvaging>0 then
        concurrent=true
        log("PASS concurrent repairing="..repairing.." salvaging="..salvaging)
    end
end
