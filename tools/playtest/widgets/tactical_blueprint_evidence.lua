function widget:GetInfo()
    return { name = "Tactical blueprint evidence", desc = "Observe Tactical eco-pad blueprint publication",
        author = "CircuitAI", layer = 0, enabled = true }
end

function widget:GameFrame(frame)
    if frame == 1800 and WG.barbplans and WG.barbplans.SetBlueprints then
        WG.barbplans.SetBlueprints(0)
        Spring.Echo("[TacticalBlueprint] requested team=0")
    end
    if frame == 2700 and WG.barbplans and WG.barbplans.BlueprintSnapshot then
        local snapshot=WG.barbplans.BlueprintSnapshot(0)
        Spring.Echo("[TacticalBlueprint] ready="..tostring(snapshot.ready)
            .." slots="..tostring(snapshot.slots or 0)
            .." zones="..tostring(snapshot.zones or 0)
            .." frame="..tostring(snapshot.frame or -1))
        widgetHandler:RemoveWidget(self)
    end
end
