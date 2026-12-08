function widget:GetInfo()
    return {name="SEA native reinforcement observer",layer=127,enabled=true}
end

local hulls,late,observed={},{},{}
local damaged
function widget:UnitFinished(id,def,team)
    if team~=0 then return end
    local name=UnitDefs[def].name
    if name=="armroy" then hulls[#hulls+1]=id end
    if name=="armcrus" or name=="armbats" then
        local x,_,z=Spring.GetUnitPosition(id)
        late[id]={name=name,x=x,z=z}
    end
end
function widget:GameFrame(frame)
    if frame==90*30 then
        local unit=hulls[1]
        if not unit or not Spring.GetUnitDefID(unit) then
            Spring.Echo("[NativeReinforceTest] ERROR missing first-wave hull")
            return
        end
        -- Exercise the wave's repair-health floor, not a full native repair trip.
        Spring.SendLuaRulesMsg("$dev$:sethealth "..unit..":70")
        damaged=unit
        Spring.Echo("[NativeReinforceTest] one repair departure unit="..unit)
    end
    if frame==91*30 and damaged then
        local health,maximum=Spring.GetUnitHealth(damaged)
        if not health or health/maximum>.75 then
            Spring.Echo("[NativeReinforceTest] ERROR health reduction not observed")
        else
            Spring.Echo("[NativeReinforceTest] repair health verified unit="..damaged)
        end
    end
    if frame%30~=0 then return end
    for id,start in pairs(late) do
        if not observed[id] then
            local x,_,z=Spring.GetUnitPosition(id)
            if x and (x-start.x)^2+(z-start.z)^2>=1500^2 then
                local nearest=math.huge
                for _,anchor in ipairs(hulls) do
                    if anchor~=damaged then
                        local ax,_,az=Spring.GetUnitPosition(anchor)
                        if ax then nearest=math.min(nearest,(x-ax)^2+(z-az)^2) end
                    end
                end
                -- Native reinforcement can anchor on a previously joined hull.
                -- Only independently observed arrivals become additional roots.
                for anchor in pairs(late) do
                    if anchor~=id and observed[anchor] then
                        local health,maximum=Spring.GetUnitHealth(anchor)
                        local ax,_,az=Spring.GetUnitPosition(anchor)
                        if ax and health and health/maximum>=.75 then
                            nearest=math.min(nearest,(x-ax)^2+(z-az)^2)
                        end
                    end
                end
                if nearest<=768^2 then
                    observed[id]=true
                    Spring.Echo("[NativeReinforceTest] physical rendezvous unit="..id
                        .." def="..start.name.." distance="..math.floor(math.sqrt(nearest)))
                end
            end
        end
    end
    local count=0
    for _ in pairs(observed) do count=count+1 end
    if count==3 and not observed.complete then
        observed.complete=true
        Spring.Echo("[NativeReinforceTest] all 3 late hulls rendezvoused")
    end
end
