function widget:GetInfo()
    return {name="SEA decision debugger check",desc="Read-only debugger transport and operand checks",
        author="CircuitAI",layer=100,enabled=true}
end

local OWNER="sea-debug-test"
local opened,seen,failed=false,false,false
local admission,contributions,hullOutcome=false,false,false
local maxObservedSpeed=1
local function fail(reason)
    if failed then return end
    failed=true
    Spring.Echo("[SeaDebugTest] ERROR "..reason)
end

local function inspect(team,line,key)
    if team~=0 or not opened then return end
    if key~="seadebug" and not (type(line)=="string" and line:find("^barb|seadebug|")) then return end
    local snapshot,err=WG.barbseadebug.Decode(line,team)
    if not snapshot then fail(tostring(err));return end
    local age=Spring.GetGameFrame()-snapshot.frame
    -- The hub polls once per wall second, not once per simulation second.
    -- Allow two polls plus the producer interval, including screenshot pauses.
    if age<0 or age>(2+2*maxObservedSpeed)*30 then fail("invalid/stale publication frame");return end
    local count=0
    for _,fleet in ipairs(snapshot.fleets) do
        count=count+#fleet.candidates
        if fleet.source=="native wave admission" then
            local total=0
            for _,row in ipairs(fleet.candidates) do
                if row.kind=="enemy admission" and (row.reason=="counted in sector enemy metal"
                    or row.reason=="counted in local enemy metal") then
                    if not row.metal then fail("non-finite admission input");return end
                    total=total+row.metal
                end
            end
            local used=tonumber(fleet.metrics.enemy_metal)
            if not used then fail("admission gate operand unavailable");return end
            if math.abs(total-used)>math.max(0.01,math.abs(used)*0.000001) then
                fail("candidate admission metal differs from actual gate");return
            end
            admission=true
        end
        for _,row in ipairs(fleet.candidates) do
            if row.kind=="group contribution" then contributions=true end
            if row.kind=="hull target" and row.metrics.phase=="hull outcome" then hullOutcome=true end
        end
    end
    if #snapshot.fleets>0 and count>0 then
        seen=true
        Spring.Echo("[SeaDebugTest] snapshot frame="..snapshot.frame.." fleets="..#snapshot.fleets
            .." records="..count.." payload_bytes="..#snapshot.raw.." admission="..tostring(admission)
            .." contributions="..tostring(contributions).." hull_outcome="..tostring(hullOutcome))
    end
end

function widget:Initialize()
    Spring.Echo("[SeaDebugTest] loaded")
end
function widget:Update()
    local frame=Spring.GetGameFrame()
    local speed=Spring.GetGameSpeed()
    maxObservedSpeed=math.max(maxObservedSpeed,speed)
    if not opened and frame>=21*30 and WG.barb and WG.barbseadebug then
        opened=true
        WG.barb.OnMessage(OWNER,inspect)
        WG.barbseadebug.SetOpen(true)
        for _,entry in ipairs(WG.barb.Teams()) do
            Spring.Echo("[SeaDebugTest] team="..entry.id.." hosted="..tostring(entry.hosted)
                .." role="..tostring(entry.role).." permitted="..tostring(WG.barb.IsPermitted(entry.id))
                .." state_seq="..tostring(WG.barb.Seq(entry.id)))
        end
    end
    if frame>=90*30 and not seen and not failed then
        local raw=VFS.LoadFile("LuaUI/Config/BARb/state/team0.txt",VFS.RAW)
        Spring.Echo("[SeaDebugTest] state_header="..tostring(raw and raw:match("^[^\n]+")))
        Spring.Echo("[SeaDebugTest] state_tail="..tostring(raw and raw:sub(-24):gsub("\n","\\n"))
            .." hub_seq="..tostring(WG.barb.Seq(0)))
        fail("no decoded decision snapshot by 90 seconds")
    end
    if frame>=330*30 and (not admission or not contributions or not hullOutcome) then
        fail("missing admission, group input or hull outcome coverage")
    end
end
function widget:Shutdown()
    if WG.barb then WG.barb.Unsubscribe(OWNER) end
    if seen and admission and contributions and hullOutcome and not failed then
        Spring.Echo("[SeaDebugTest] PASS")
    end
end
