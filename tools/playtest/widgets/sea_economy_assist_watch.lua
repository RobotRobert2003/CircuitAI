function widget:GetInfo()
    return {name="SEA shared economy observer",layer=127,enabled=true,handler=true}
end
local active,finished,shared={},{},{}
local cancelled=false
local cancellationTarget
local function log(s) Spring.Echo("[SeaEconomyAssist] "..s) end
function widget:Initialize() log("observer ready") end
function widget:GameFrame(frame)
    if frame==300 then
        Spring.SendCommands({"cheat 1","globallos","give 1 armsy 0 @2300,0,4400",
            "give 3 armcs 0 @2100,0,4400","give 1 armuwfus 0 @2100,0,4800"})
        Spring.SetCameraState({name="ta",px=2800,pz=4400,height=1500},0)
        log("supplied constructors and capital")
    end
    if frame%3~=0 then return end
    if cancellationTarget and not Spring.ValidUnitID(cancellationTarget) then
        log("PASS destroyed target="..cancellationTarget)
        active[cancellationTarget]=nil
        cancellationTarget=nil
    end
    local targets,builders={},{}
    for _,id in ipairs(Spring.GetTeamUnits(0)) do
        local def=UnitDefs[Spring.GetUnitDefID(id)]
        if def.name=="armcs" then
            local target=Spring.GetUnitIsBuilding(id)
            if target then builders[target]=(builders[target] or 0)+1 end
        elseif def.name=="armtide" or def.name=="armfmkr" then
            local _,_,_,_,progress=Spring.GetUnitHealth(id)
            if progress and progress<1 then
                targets[def.name]=(targets[def.name] or 0)+1
                if not active[id] then
                    active[id]={frame=frame,name=def.name}
                    log("start id="..id.." unit="..def.name.." frame="..frame)
                end
            elseif active[id] and not finished[id] then
                finished[id]=true
                log("finished id="..id.." unit="..def.name.." seconds="..((frame-active[id].frame)/30))
            end
        end
    end
    for name,n in pairs(targets) do
        if n>1 then log("FAIL duplicate project unit="..name.." count="..n) end
    end
    for target,n in pairs(builders) do
        if active[target] and n>=2 and not shared[target] then
            shared[target]=true
            log("PASS shared unit="..active[target].name.." target="..target.." builders="..n)
            if active[target].name=="armfmkr" and not cancelled then
                cancelled=true
                cancellationTarget=target
                log("cancel target="..target)
                Spring.SelectUnitArray({target},false)
                Spring.SendCommands("destroy")
                Spring.SelectUnitArray({},false)
            end
        end
    end
end
