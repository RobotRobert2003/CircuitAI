-- BARb SEA monitor
--
-- SEA-only diagnostic panel. It reads the team link's "seastats" state:
-- army/fleet metal, currently observed enemy naval metal, submarine counts and
-- one row per surface squad with the exact release gate that is holding it.
--
-- Install with gui_barb_team_link.lua. Open with /barbsea.

function widget:GetInfo()
    return {
        name    = "BARb SEA monitor",
        desc    = "SEA-only army comparison, squad release gates and naval lanes",
        author  = "s3k-CircuitAI",
        date    = "2026-11-18",
        layer   = 1,
        enabled = true,
    }
end

local OWNER = "barbseamonitor"
local WIN_W, WIN_H = 760, 500
local ROW_H = 30
local vsx, vsy = Spring.GetViewGeometry()
local open = false
local subscribed = false
local teams = {}
local selected = nil
local statsByTeam = {}
local lanesByTeam = {}
local hit = {}
local lastRefresh = -100000
local x1, y1, x2, y2 = 20, 180, 490, 540
local showLanes = true
local showRallies = true
local drawingLane = nil
local drawingR, drawingG, drawingB = 1, 1, 1
local hitCount = 0
local dragging = false
local dragDX, dragDY = 0, 0

local C = {
    bg={0.035,0.045,0.06,0.95}, panel={1,1,1,0.06}, line={1,1,1,0.15},
    text={0.94,0.95,0.96,1}, muted={0.67,0.73,0.78,1},
    ok={0.45,0.85,0.55,1}, warn={1,0.72,0.35,1}, error={1,0.45,0.42,1},
    selected={0.22,0.55,0.85,0.28},
}

local function split(s, sep)
    local out = {}
    for piece in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = piece end
    return out
end

local function hub()
    local h = WG.barb
    if h and (h.version or 0) >= 1 then return h end
    return nil
end

local function compactMetal(value)
    value = tonumber(value) or 0
    if value >= 1000 then return string.format("%.1fk", value / 1000) end
    return string.format("%d", value)
end

local function parseSquads(value)
    local out = {}
    for row in (value or ""):gmatch("[^;]+") do
        local n = {}
        for v in row:gmatch("[^,]+") do n[#n + 1] = tonumber(v) or 0 end
        if #n >= 13 then
            out[#out + 1] = {
                body=n[1], state=n[2], reason=n[3], progress=n[4],
                ships=n[5], requiredShips=n[6], power=n[7], requiredPower=n[8],
                metal=n[9], requiredMetal=n[10], rallyX=n[11], rallyZ=n[12],
                rearm=n[13], alliedShips=n[14] or 0, alliedPower=n[15] or 0,
                alliedMetal=n[16] or 0, liveShips=n[17] or n[5],
                repairingShips=n[18] or 0, pressureX=n[19] or -1,
                pressureZ=n[20] or -1, pressureCooldown=n[21] or 0,
                movementX=n[22] or -1, movementZ=n[23] or -1,
            }
        end
    end
    return out
end

local function parseSeaStats(line)
    local p = split(line, "|")
    if p[2] ~= "seastats" or p[5] ~= "1" then return nil end
    local army, fleet, seen = tonumber(p[7]), tonumber(p[8]), tonumber(p[9])
    local ownSubs, enemySubs = tonumber(p[10]), tonumber(p[11])
    if not (army and fleet and seen and ownSubs and enemySubs) then return nil end
    return {
        frame=tonumber(p[6]) or 0, army=army, fleet=fleet, seen=seen,
        ownSubs=ownSubs, enemySubs=enemySubs, squads=parseSquads(p[12] or ""),
    }
end

local function parseSeaLanes(line)
    local p = split(line, "|")
    if p[2] ~= "sealanes" then return nil end
    local payload = p[5] or ""
    local parts = {}
    for part in (payload .. ";"):gmatch("(.-);") do parts[#parts + 1] = part end
    if parts[1] ~= "1" then return nil end
    local result = { frame=tonumber(parts[2]) or 0, lanes={} }
    for i=3,#parts do
        local values = {}
        for value in parts[i]:gmatch("[^,]+") do values[#values + 1] = tonumber(value) end
        if #values >= 7 then
            local lane={factory=values[1],kind=values[2],contact=values[3],points={}}
            for j=4,#values-1,2 do
                if values[j] and values[j+1] then
                    lane.points[#lane.points + 1] = { values[j], values[j+1] }
                end
            end
            result.lanes[#result.lanes + 1] = lane
        end
    end
    return result
end

local function onMessage(team, line)
    if type(line) ~= "string" then return end
    local stats = parseSeaStats(line)
    if stats then statsByTeam[team] = stats; return end
    local lanes = parseSeaLanes(line)
    if lanes then lanesByTeam[team] = lanes end
end

local function refreshTeams(preferred)
    local h = hub()
    if not h then teams = {}; return end
    local next = {}
    local liveSea = {}
    for _, t in ipairs(h.Teams()) do
        if t.role == "SEA" then next[#next + 1] = t; liveSea[t.id] = true end
    end
    teams = next
    for id in pairs(statsByTeam) do if not liveSea[id] then statsByTeam[id] = nil end end
    for id in pairs(lanesByTeam) do if not liveSea[id] then lanesByTeam[id] = nil end end
    if preferred and liveSea[preferred] then
        selected = preferred
        return
    end
    local found = false
    for _, t in ipairs(teams) do if t.id == selected then found = true; break end end
    if not found then selected = teams[1] and teams[1].id or nil end
end

local function ensureSubscribed()
    if subscribed then return end
    local h = hub()
    if not h then return end
    subscribed = true
    h.OnMessage(OWNER, onMessage)
    h.OnSelect(OWNER, refreshTeams)
    refreshTeams(h.Selected())
end

local STATE_TEXT = { [0]="GATHER", [1]="ATTACK", [2]="REGROUP", [3]="PRESSURE", [4]="MUSTER" }
local REASON_TEXT = {
    [0]="Ready to release",
    [1]="Rearm / 30-second hold",
    [2]="Waiting for ships",
    [3]="Waiting for combat power",
    [4]="Waiting for 105% enemy metal value",
    [5]="Attacking",
    [6]="Regrouping",
    [7]="Holding/stepping under pressure",
    [8]="Waiting for a metal-proportional native wave",
}

local function releaseText(s)
    local label = REASON_TEXT[s.reason] or "Unknown gate"
    if s.reason == 1 then return string.format("%s: %ds", label, s.rearm) end
    if s.reason == 2 then return string.format("%s: %d / %d", label, s.ships, s.requiredShips) end
    if s.reason == 3 then return string.format("%s: %d / %d", label, s.power, s.requiredPower) end
    if s.reason == 4 then return string.format("%s: %s / %s", label, compactMetal(s.metal), compactMetal(s.requiredMetal)) end
    if s.reason == 7 and s.pressureCooldown > 0 then return string.format("%s: next step %ds", label, s.pressureCooldown) end
    if s.reason == 8 then return string.format("%s: %d/%d ships, %s/%s metal",
        label,s.ships,s.requiredShips,compactMetal(s.metal),compactMetal(s.requiredMetal)) end
    return label
end

local function displayedPoint(s)
    if s.state==3 and s.pressureX>=0 and s.pressureZ>=0 then
        return s.pressureX,s.pressureZ
    end
    if s.state==1 and s.movementX>=0 and s.movementZ>=0 then
        return s.movementX,s.movementZ
    end
    return s.rallyX,s.rallyZ
end

local function drawDash(a, b, r, g, c, alpha)
    local ax, az, bx, bz = a[1], a[2], b[1], b[2]
    local dx, dz = bx - ax, bz - az
    local length = math.sqrt(dx * dx + dz * dz)
    if length <= 0 then return end
    local period, on = 160, 96
    local steps = math.ceil(length / period)
    for i=0,steps do
        local d0=i*period
        if d0>=length then break end
        local d1=math.min(length,d0+on)
        local xA=ax+dx*d0/length; local zA=az+dz*d0/length
        local xB=ax+dx*d1/length; local zB=az+dz*d1/length
        gl.Color(r,g,c,alpha)
        gl.Vertex(xA,math.max(0,Spring.GetGroundHeight(xA,zA) or 0)+14,zA)
        gl.Vertex(xB,math.max(0,Spring.GetGroundHeight(xB,zB) or 0)+14,zB)
    end
end

local function drawCurrentLane()
    if not drawingLane then return end
    for i=2,#drawingLane.points do
        drawDash(drawingLane.points[i-1],drawingLane.points[i],drawingR,drawingG,drawingB,0.9)
    end
end

local function addHit(a,b,c,d,action,team)
    hitCount=hitCount+1
    local item=hit[hitCount]
    if not item then item={};hit[hitCount]=item end
    item[1],item[2],item[3],item[4],item[5],item[6]=a,b,c,d,action,team
end

function widget:DrawWorld()
    if not open or not selected or (not showLanes and not showRallies) then return end
    local r,g,b = Spring.GetTeamColor(selected)
    r,g,b = r or 0.2,g or 0.7,b or 1
    gl.DepthTest(false)
    local lanes = lanesByTeam[selected]
    if showLanes and lanes then
        drawingR,drawingG,drawingB=r,g,b
        gl.LineWidth(3)
        for _, lane in ipairs(lanes.lanes) do
            drawingLane=lane
            gl.BeginEnd(GL.LINES, drawCurrentLane)
            local first,last=lane.points[1],lane.points[#lane.points]
            if first then gl.Color(r,g,b,0.9); gl.DrawGroundCircle(first[1],Spring.GetGroundHeight(first[1],first[2]) or 0,first[2],90,24) end
            if last then gl.Color(r,g,b,0.9); gl.DrawGroundCircle(last[1],Spring.GetGroundHeight(last[1],last[2]) or 0,last[2],55,20) end
        end
        drawingLane=nil
    end
    local stats = statsByTeam[selected]
    if showRallies and stats then
        gl.LineWidth(4)
        for _, squad in ipairs(stats.squads) do
            local x,z=displayedPoint(squad)
            if x>=0 and z>=0 then
                local y=Spring.GetGroundHeight(x,z) or 0
                if squad.state==3 then gl.Color(1,0.62,0.2,0.95) else gl.Color(r,g,b,0.95) end
                gl.DrawGroundCircle(x,y,z,135,24)
                gl.DrawGroundCircle(x,y,z,46,16)
                gl.BeginEnd(GL.LINES,function()
                    gl.Vertex(x-125,y+10,z); gl.Vertex(x+125,y+10,z)
                    gl.Vertex(x,y+10,z-125); gl.Vertex(x,y+10,z+125)
                end)
            end
        end
    end
    gl.DepthTest(true)
    gl.Color(1,1,1,1)
    gl.LineWidth(1)
end

local function drawText(value,x,y,size,align,color)
    gl.Color(unpack(color))
    gl.Text(value,x,y,size,align)
end

function widget:DrawScreen()
    if not open then return end
    vsx, vsy = Spring.GetViewGeometry()
    x1 = math.max(20, math.min(x1, vsx-WIN_W-20))
    y1 = math.max(20, math.min(y1, vsy-WIN_H-20))
    x2, y2 = x1+WIN_W, y1+WIN_H
    gl.Color(unpack(C.bg)); gl.Rect(x1,y1,x2,y2)
    gl.Color(unpack(C.line)); gl.LineWidth(1); gl.Rect(x1,y2-44,x2,y2)
    drawText("SEA DIAGNOSTICS",x1+16,y2-31,24,"o",C.text)
    drawText(showRallies and "RALLY ON" or "RALLY OFF",x2-108,y2-30,18,"or",showRallies and C.ok or C.warn)
    drawText(showLanes and "LANES ON" or "LANES OFF",x2-198,y2-30,18,"or",showLanes and C.ok or C.warn)
    drawText("X",x2-16,y2-32,22,"or",C.muted)

    hitCount=0
    addHit(x2-214,y2-40,x2-142,y2-6,"lanes")
    addHit(x2-126,y2-40,x2-42,y2-6,"rallies")
    addHit(x2-38,y2-40,x2-4,y2-4,"close")
    local cy=y2-62
    for _, t in ipairs(teams) do
        local stats=statsByTeam[t.id]
        local selectedRow=t.id==selected
        if selectedRow then gl.Color(unpack(C.selected)); gl.Rect(x1+6,cy-ROW_H+2,x2-6,cy+2) end
        local r,g,b=unpack(t.color or {0.2,0.7,1,1})
        gl.Color(r,g,b,1); gl.Rect(x1+10,cy-13,x1+17,cy-6)
        local comparison=stats and string.format("%s army vs %s remembered  |  fleet %s  |  subs %d/%d",
            compactMetal(stats.army),compactMetal(stats.seen),compactMetal(stats.fleet),stats.ownSubs,stats.enemySubs)
            or "waiting for SEA diagnostics"
        drawText(string.format("T%d %-10s  %s",t.id,t.side or "?",comparison),x1+30,cy-18,18,"o",selectedRow and C.text or C.muted)
        addHit(x1+4,cy-ROW_H+2,x2-4,cy+2,"team",t.id)
        cy=cy-ROW_H
    end
    cy=cy-12
    gl.Color(unpack(C.line)); gl.Rect(x1+10,cy,x2-10,cy+1)
    cy=cy-24
    local stats=selected and statsByTeam[selected]
    if not stats or #stats.squads==0 then
        drawText(selected and "No active surface squad reported yet." or "Select an allied SEA AI.",x1+16,cy,19,"o",C.muted)
        return
    end
    drawText("RELEASE GATES",x1+16,cy,19,"o",C.text)
    cy=cy-30
    for _, squad in ipairs(stats.squads) do
        local reason=squad.reason
        local pointX,pointZ=displayedPoint(squad)
        local color=(reason==0 or reason==5) and C.ok or reason==6 and C.warn or C.warn
        drawText(string.format("Body %d  %s  %d%% route",squad.body,STATE_TEXT[squad.state] or "?",squad.progress),
            x1+16,cy,18,"o",color)
        cy=cy-22
        drawText(releaseText(squad),x1+28,cy,18,"o",C.muted)
        cy=cy-20
        drawText(string.format("ships %d/%d live %d repair %d   power %d/%d   metal %s/%s   rally %d,%d",
            squad.ships,squad.requiredShips,squad.liveShips,squad.repairingShips,
            squad.power,squad.requiredPower,
            compactMetal(squad.metal),compactMetal(squad.requiredMetal),
            pointX,pointZ),x1+28,cy,17,"o",C.muted)
        cy=cy-26
        if squad.alliedShips>0 then
            drawText(string.format("shared +%d ships   +%d power   +%s metal",
                squad.alliedShips,squad.alliedPower,compactMetal(squad.alliedMetal)),x1+28,cy,16,"o",C.ok)
            cy=cy-22
        end
    end
end

function widget:MousePress(mx,my,button)
    if button~=1 or not open then return false end
    for i=1,hitCount do
        local item=hit[i]
        if mx>=item[1] and mx<=item[3] and my>=item[2] and my<=item[4] then
            if item[5]=="lanes" then showLanes=not showLanes
            elseif item[5]=="rallies" then showRallies=not showRallies
            elseif item[5]=="close" then open=false
            elseif item[5]=="team" then selected=item[6] end
            return true
        end
    end
    if mx>=x1 and mx<=x2 and my>=y2-44 and my<=y2 then
        dragging = true
        dragDX, dragDY = mx-x1, my-y1
        return true
    end
    return false
end

function widget:MouseMove(mx,my,dx,dy,button)
    if not dragging then return false end
    x1 = math.max(20, math.min(mx-dragDX, vsx-WIN_W-20))
    y1 = math.max(20, math.min(my-dragDY, vsy-WIN_H-20))
    return true
end

function widget:MouseRelease(mx,my,button)
    if button~=1 or not dragging then return false end
    dragging = false
    return true
end

function widget:IsAbove(mx,my)
    return open and mx>=x1 and mx<=x2 and my>=y1 and my<=y2
end

function widget:Update()
    ensureSubscribed()
    local frame=Spring.GetGameFrame()
    if frame-lastRefresh>=30 then lastRefresh=frame; refreshTeams() end
end

function widget:TextCommand(command)
    if command=="barbsea" or command=="barbseamonitor" then open=not open; return true end
    if command=="barbsealines" then showLanes=not showLanes; open=true; return true end
    if command=="barbsearally" or command=="barbsearallies" then showRallies=not showRallies; open=true; return true end
    return false
end

function widget:Initialize()
    Spring.Echo("[BARb SEA monitor] /barbsea /barbsealines /barbsearally")
    widgetHandler:AddAction("barb_sea_toggle",function() open=not open end,nil,"p")
end

function widget:Shutdown()
    local h=hub()
    if h then h.Unsubscribe(OWNER) end
end
