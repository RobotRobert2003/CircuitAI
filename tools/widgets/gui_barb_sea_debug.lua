function widget:GetInfo()
    return {
        name="BARb Sea Decision Debugger",
        desc="Actual naval decisions, gate math, all latest candidates and recent history",
        author="CircuitAI", layer=1, enabled=true,
    }
end

local OWNER="barbseadebug"
local panel, team, selectedKey, saved
local opened, subscribed=false,false
local snapshots, histories, errors={}, {}, {}
local view, scroll="Why",0
local fleetScroll=0
local overlays, allOverlays=true,false
local exportSerial=0
local HISTORY_LIMIT=256
local lastPoll
local renderedSnapshot, renderedKey, renderedView, renderedLines
local attachedHub
local geometrySnapshot,geometryKey,geometryAll,geometry

local function split(text, separator)
    local result, start={},1
    while true do
        local at=text:find(separator,start,true)
        if not at then result[#result+1]=text:sub(start); return result end
        result[#result+1]=text:sub(start,at-1)
        start=at+#separator
    end
end

local function number(text)
    local value=tonumber(text)
    if not value or value~=value or value==math.huge or value==-math.huge then return nil end
    return value
end

local function integer(text, minimum)
    local value=number(text)
    if not value or value%1~=0 or value<minimum then return nil end
    return value
end

local function numericEvidence(text)
    return number(text)~=nil or text=="nan" or text=="-nan"
        or text=="inf" or text=="-inf" or text=="not_evaluated"
end

local function ids(text)
    local result={}
    for value in text:gmatch("[^,]+") do
        local id=number(value)
        if not id or id<0 or id%1~=0 then return nil end
        result[#result+1]=id
    end
    return result
end

local function metrics(text)
    local result={}
    if text=="" then return result end
    for _, pair in ipairs(split(text,";")) do
        local key,value=pair:match("^([^=]+)=(.*)$")
        if not key or result[key]~=nil then return nil end
        result[key]=value
    end
    return result
end

local function decode(line, expectedTeam)
    if type(line)~="string" then return nil,"Capture stopped or state unavailable" end
    local prefix, payload=line:match("^(barb|seadebug|%d+|%d+|)(.*)$")
    if not prefix then return nil,"Malformed sea-debug envelope" end
    local envelope=split(prefix,"|")
    if number(envelope[3])~=expectedTeam then return nil,"Sea-debug team mismatch" end
    if payload=="unsupported" then return nil,"Requires experimental_balanced and the SEA role" end
    local rows=split(payload,"~")
    local header=split(rows[1],"|")
    if #header~=3 or header[1]~="1" then return nil,"Unsupported sea-debug schema" end
    local session, frame=integer(header[2],1),integer(header[3],0)
    if not session or not frame then return nil,"Invalid sea-debug capture identity" end
    local result={session=session,frame=frame,fleets={},byKey={},raw=payload,owners={}}
    for i=2,#rows do
        if rows[i]~="" then
            local p=split(rows[i],"|")
            if p[1]=="F" then
                if #p~=10 or p[2]=="" or result.byKey[p[2]] then return nil,"Invalid or duplicate fleet row" end
                local members, values=ids(p[9]),metrics(p[10])
                local at,x,z,target=integer(p[4],-1),number(p[6]),number(p[7]),integer(p[8],-1)
                if not members or not values or not at or not x or not z or not target then return nil,"Invalid fleet fields" end
                local fleet={key=p[2],source=p[3],frame=at,reason=p[5],x=x,z=z,
                    target=target,members=members,metrics=values,candidates={}}
                result.byKey[fleet.key]=fleet
                result.fleets[#result.fleets+1]=fleet
            elseif p[1]=="C" then
                if #p~=14 then return nil,"Invalid candidate field count" end
                local fleet=result.byKey[p[2]]
                if not fleet then return nil,"Candidate has no fleet" end
                local id,group,owner,at=integer(p[4],-1),integer(p[5],-1),integer(p[6],-1),integer(p[7],-1)
                local x,z,metal=number(p[9]),number(p[10]),number(p[11])
                local values,members=metrics(p[13]),ids(p[14])
                if not id or not group or not owner or not at or not x or not z or not numericEvidence(p[11])
                    or not numericEvidence(p[12])
                    or not values or not members then return nil,"Invalid candidate fields" end
                local candidate={kind=p[3],id=id,group=group,owner=owner,frame=at,reason=p[8],
                    x=x,z=z,metal=metal,metalText=p[11],power=p[12],metrics=values,members=members}
                fleet.candidates[#fleet.candidates+1]=candidate
                if owner>=0 and id>=0 and (candidate.kind=="unit" or candidate.kind=="enemy admission") then
                    result.owners[id]={team=owner,frame=at}
                end
            else
                return nil,"Unknown sea-debug record kind"
            end
        end
    end
    table.sort(result.fleets,function(a,b) return a.key<b.key end)
    return result
end

local function hub() return WG.barb end

local function historyFor(id)
    local history=histories[id]
    if not history then history={events={},lost=0};histories[id]=history end
    return history
end

local function appendEvent(history, frame, key, reason)
    if #history.events==HISTORY_LIMIT then
        table.remove(history.events,1);history.lost=history.lost+1
    end
    history.events[#history.events+1]={frame=frame,key=key,reason=reason}
end

local function onMessage(id, line, key)
    if key~="seadebug" and not (type(line)=="string" and line:find("^barb|seadebug|")) then return end
    local nextSnapshot,err=decode(line,id)
    if not nextSnapshot then
        errors[id]=err;snapshots[id]=nil
        return
    end
    local previous=snapshots[id]
    if previous and previous.session==nextSnapshot.session and nextSnapshot.frame<=previous.frame then return end
    if not previous or previous.session~=nextSnapshot.session then histories[id]={events={},lost=0} end
    local history=historyFor(id)
    for _, fleet in ipairs(nextSnapshot.fleets) do
        local old=previous and previous.session==nextSnapshot.session and previous.byKey[fleet.key]
        if not old or old.reason~=fleet.reason or old.target~=fleet.target then
            appendEvent(history,fleet.frame,fleet.key,fleet.reason.." (target "..fleet.target..")")
        end
    end
    if previous and previous.session==nextSnapshot.session then
        for _, fleet in ipairs(previous.fleets) do
            if not nextSnapshot.byKey[fleet.key] then appendEvent(history,nextSnapshot.frame,fleet.key,"removed") end
        end
    end
    snapshots[id],errors[id]=nextSnapshot,nil
end

local function seaTeams()
    local result={}
    local h=hub()
    if h then
        for _, entry in ipairs(h.Teams()) do
            if entry.hosted and entry.role=="SEA" and h.IsPermitted(entry.id) then result[#result+1]=entry end
        end
    end
    return result
end

local function setTeam(id)
    if id==team then return end
    local h=hub()
    if h and opened and team then h.Release(OWNER,team,"seadebug");snapshots[team]=nil end
    team=id;selectedKey=nil;scroll=0;fleetScroll=0
    if h and opened and team and not h.Lease(OWNER,team,"seadebug",15,true) then
        errors[team]="This machine cannot request diagnostics for this team"
    end
end

local function stepTeam(delta)
    local teams=seaTeams()
    if #teams==0 then setTeam(nil);return end
    local index=1
    for i,entry in ipairs(teams) do if entry.id==team then index=i;break end end
    setTeam(teams[((index-1+delta)%#teams)+1].id)
end

local function onOpen(value)
    opened=value
    local h=hub()
    if not h or not team then return end
    if value then
        snapshots[team]=nil;histories[team]=nil
        if not h.Lease(OWNER,team,"seadebug",15,true) then errors[team]="Diagnostic lease request denied" end
    else
        h.Release(OWNER,team,"seadebug");snapshots[team]=nil
        renderedSnapshot=nil;renderedLines=nil;geometrySnapshot=nil;geometry=nil
    end
end

local function currentFleet()
    local snapshot=team and snapshots[team]
    if not snapshot then return nil end
    if not selectedKey or not snapshot.byKey[selectedKey] then
        selectedKey=snapshot.fleets[1] and snapshot.fleets[1].key
        for _,fleet in ipairs(snapshot.fleets) do
            if fleet.source=="native wave admission" then selectedKey=fleet.key;break end
        end
    end
    return selectedKey and snapshot.byKey[selectedKey]
end

local function printable(value)
    if value=="not_evaluated" then return "NOT EVALUATED (short-circuited)" end
    if value=="nan" or value=="-nan" then return "NON-FINITE: "..value end
    if value=="inf" or value=="-inf" then return "NON-FINITE: "..value end
    return tostring(value)
end

local function sortedKeys(values)
    local keys={}
    for key in pairs(values) do keys[#keys+1]=key end
    table.sort(keys)
    return keys
end

local function linesFor(fleet,snapshot)
    local lines={}
    if view=="History" then
        local history=historyFor(team)
        lines[#lines+1]="Recent sampled transitions; overwritten: "..history.lost
        for i=#history.events,1,-1 do
            local event=history.events[i]
            lines[#lines+1]=string.format("%.1fs  %s  %s",event.frame/30,event.key,event.reason)
        end
    elseif view=="Candidates" then
        lines[#lines+1]=#fleet.candidates.." candidate/contributor records; no top-N cutoff"
        lines[#lines+1]="Grouped rejection means individual members were NOT evaluated."
        for _,row in ipairs(fleet.candidates) do
            local owner=row.owner
            local ownerObservation=owner<0 and snapshot.owners[row.id]
            local who=owner>=0 and ("T"..owner) or ownerObservation
                and ("T"..ownerObservation.team.." (census @"..ownerObservation.frame..")") or "unknown owner"
            lines[#lines+1]=string.format("%s %d [group %d, %s, frame %d]: %s",
                row.kind,row.id,row.group,who,row.frame,row.reason)
            lines[#lines+1]=string.format("  metal %s; power/influence %s; position %.0f,%.0f",
                row.metal and string.format("%.7g",row.metal) or printable(row.metalText),printable(row.power),row.x,row.z)
            if #row.members>0 then lines[#lines+1]="  group members: "..table.concat(row.members,",") end
            for _,key in ipairs(sortedKeys(row.metrics)) do
                lines[#lines+1]="  "..key.." = "..printable(row.metrics[key])
            end
        end
    else
        lines[#lines+1]=fleet.reason.."  (decision frame "..fleet.frame..")"
        lines[#lines+1]=fleet.source.." | target "..fleet.target.." | "..#fleet.members.." members"
        lines[#lines+1]="Nearby allies are NOT necessarily credited by this decision."
        local byOwner,groupOwners={},{}
        for _,row in ipairs(fleet.candidates) do
            if row.kind=="enemy admission" then
                local owner=row.owner>=0 and ("enemy T"..row.owner) or "enemy unknown owner"
                local entry=byOwner[owner]
                if not entry then entry={counted=0,excluded=0,count=0};byOwner[owner]=entry end
                entry.count=entry.count+1
                if not row.metal then entry.invalid=true
                elseif row.reason=="counted in sector enemy metal" then entry.counted=entry.counted+row.metal
                else entry.excluded=entry.excluded+row.metal end
            elseif row.kind=="group contribution" then
                local owner=snapshot.owners[row.id]
                local who=row.id<0 and "inferred contact (unknown owner)"
                    or owner and ("T"..owner.team.." (census @"..owner.frame..")") or "unknown owner"
                local key="Group "..row.group.." / "..who
                local entry=groupOwners[key]
                if not entry then entry={influence=0,metal=0,count=0};groupOwners[key]=entry end
                local influence=number(row.power)
                entry.count=entry.count+1
                if not influence or not row.metal then entry.invalid=true
                else entry.influence=entry.influence+influence;entry.metal=entry.metal+row.metal end
            end
        end
        for _,owner in ipairs(sortedKeys(groupOwners)) do
            local entry=groupOwners[owner]
            lines[#lines+1]=entry.invalid and (owner..": NON-FINITE contributions; totals unavailable")
                or string.format("%s: %.7g influence, %.7g counted metal (%d inputs)",
                    owner,entry.influence,entry.metal,entry.count)
        end
        for _,owner in ipairs(sortedKeys(byOwner)) do
            local entry=byOwner[owner]
            lines[#lines+1]=entry.invalid and (owner..": NON-FINITE/UNEVALUATED metal; totals unavailable")
                or string.format("%s: %.7g counted metal, %.7g excluded (%d contacts)",owner,entry.counted,entry.excluded,entry.count)
        end
        for _,key in ipairs(sortedKeys(fleet.metrics)) do
            lines[#lines+1]=key.." = "..printable(fleet.metrics[key])
        end
        if fleet.metrics.target_gate=="attack" then
            lines[#lines+1]="ATTACK group gate: power * modifier <= group influence * scale"
            lines[#lines+1]="and allied influence < INFL_SAFE; reachability is checked otherwise."
            lines[#lines+1]="Native scale is recorded as used; distance and distance_squared are distinct."
            lines[#lines+1]="Group influence is aggregate, not metal. Owner attribution can be unknown."
        end
        if fleet.source:find("native task",1,true) then
            lines[#lines+1]="Accepted fleet target is NOT proof of firing: see each hull outcome in Candidates."
        end
        lines[#lines+1]="Members: "..table.concat(fleet.members,",")
    end
    return lines
end

local function export()
    local snapshot=team and snapshots[team]
    if not snapshot then errors[team or -1]="No complete snapshot to export";return end
    if not (io and io.open and Spring.CreateDir) then errors[team]="Local export API unavailable";return end
    local path="LuaUI/Config/BARb/sea-debug"
    Spring.CreateDir(path)
    local filename
    while true do
        exportSerial=exportSerial+1
        filename=string.format("%s/team-%d-session-%d-frame-%d-%d.tsv",path,team,snapshot.session,snapshot.frame,exportSerial)
        local previous=io.open(filename,"r")
        if not previous then break end
        local closed,closeError=previous:close()
        if not closed then errors[team]="Export check failed: "..tostring(closeError);Spring.Echo("[Sea debugger] "..errors[team]);return end
    end
    local file,err=io.open(filename,"w")
    if not file then errors[team]="Export failed: "..tostring(err);Spring.Echo("[Sea debugger] "..errors[team]);return end
    local history=historyFor(team)
    local text="# sea-debug schema 1; tab-separated records\n"
        .."# map="..tostring(Game.mapName).."; capture_team="..team.."; schema=1\n"
        .."# build/data hashes unavailable in live widget; use the pinned run manifest for test provenance\n"
        .."# all latest evaluated candidates; recent transitions only; overwritten="..history.lost.."\n"
        ..snapshot.raw:gsub("|","\t"):gsub("~","\n")
    for _,event in ipairs(history.events) do text=text.."\nH\t"..event.frame.."\t"..event.key.."\t"..event.reason end
    local written,writeError=file:write(text.."\n")
    local closed,closeError=file:close()
    if not written or not closed then
        errors[team]="Export failed: "..tostring(writeError or closeError)
    else errors[team]="Export saved: "..filename end
    Spring.Echo("[Sea debugger] "..errors[team])
end

local function drawBody(P,left,right,top,bottom)
    local font=P.Fonts()
    local px=P.px
    local h=hub()
    local color=h.Colors.onSurface
    local muted=h.Colors.onSurfaceVariant
    local function text(value,x,y,width)
        P.text(font,P.fitText(font,value,px(9),width or right-x),x,y,px(9),"o",color)
    end
    P.iconButton(left,top-px(20),px(20),nil,"prevTeam",function() stepTeam(-1) end,"Previous SEA team",false,"<")
    P.iconButton(right-px(20),top-px(20),px(20),nil,"nextTeam",function() stepTeam(1) end,"Next SEA team",false,">")
    text(team and ("SEA team "..team) or "No hosted SEA team",left+px(26),top-px(14))
    local y=top-px(26)
    local bx=left
    for _,name in ipairs({"Why","Candidates","History"}) do
        local title=name
        bx=P.chip(bx,y-px(20),px(20),name,name,function() view=title;scroll=0 end,"Open "..name,view==name)+px(4)
    end
    P.labelButton(right-px(166),y-px(20),right-px(84),y,nil,"Map","map",
        function() overlays=not overlays end,"Selected fleet decision positions",overlays)
    P.labelButton(right-px(80),y-px(20),right,y,nil,"Export","export",export,"Save ALL latest candidate rows and recent history")
    y=y-px(28)
    local snapshot=team and snapshots[team]
    local fleet=currentFleet()
    if not snapshot or not fleet then
        text(team and (errors[team] or "Waiting for the AI's first diagnostic snapshot...") or "Open on the machine hosting the AI.",left,y-px(14))
        return
    end
    local listRight=left+px(220)
    local bodyTop=y
    local fleetCapacity=math.max(1,math.floor((bodyTop-bottom-px(68))/px(22)))
    fleetScroll=math.max(0,math.min(fleetScroll,math.max(0,#snapshot.fleets-fleetCapacity)))
    for i=1,fleetCapacity do
        local entry=snapshot.fleets[fleetScroll+i]
        local fy=bodyTop-(i-1)*px(22)
        if entry then
            local key=entry.key
            P.labelButton(left,fy-px(20),listRight-px(8),fy,nil,entry.key,"fleet-"..key,
                function() selectedKey=key;scroll=0 end,entry.source..": "..entry.reason,key==fleet.key)
        end
    end
    P.iconButton(left,bottom+px(44),px(18),nil,"fleetsUp",
        function() fleetScroll=math.max(0,fleetScroll-fleetCapacity) end,"Previous fleet page",false,"<")
    P.iconButton(left+px(24),bottom+px(44),px(18),nil,"fleetsDown",
        function() fleetScroll=fleetScroll+fleetCapacity end,"Next fleet page",false,">")
    local detailLeft=listRight+px(6)
    if renderedSnapshot~=snapshot or renderedKey~=fleet.key or renderedView~=view then
        renderedSnapshot,renderedKey,renderedView=snapshot,fleet.key,view
        renderedLines=linesFor(fleet,snapshot)
    end
    local lines=renderedLines
    local capacity=math.max(1,math.floor((bodyTop-bottom-px(50))/px(16)))
    scroll=math.max(0,math.min(scroll,math.max(0,#lines-capacity)))
    for i=1,capacity do
        local line=lines[scroll+i]
        if line then
            local ly=bodyTop-(i-1)*px(16)-px(12)
            text(line,detailLeft,ly)
            P.register(detailLeft,ly-px(3),right,ly+px(13),"detail-"..i,function() end,line)
        end
    end
    P.iconButton(detailLeft,bottom+px(22),px(18),nil,"up",function() scroll=math.max(0,scroll-capacity) end,"Previous detail page",false,"<")
    P.iconButton(detailLeft+px(24),bottom+px(22),px(18),nil,"down",function() scroll=scroll+capacity end,"Next detail page",false,">")
    text(string.format("Rows %d-%d of %d",math.min(scroll+1,#lines),math.min(scroll+capacity,#lines),#lines),
        detailLeft+px(48),bottom+px(28))
    P.labelButton(left,bottom+px(20),left+px(98),bottom+px(40),nil,"Select units","select",
        function() Spring.SelectUnitArray(fleet.members) end,"Local selection only")
    P.labelButton(left+px(104),bottom+px(20),listRight-px(8),bottom+px(40),nil,"Go to","goto",
        function() if fleet.x>=0 and fleet.z>=0 then Spring.SetCameraTarget(fleet.x,Spring.GetGroundHeight(fleet.x,fleet.z),fleet.z,0.5) end end,
        "Camera only")
    local age=(Spring.GetGameFrame()-snapshot.frame)/30
    P.text(font,P.fitText(font,errors[team] or string.format("Snapshot age %.1fs; %d fleets. Candidate age is shown separately.",age,#snapshot.fleets),
        px(8),right-left),left,bottom+px(4),px(8),"o",age>10 and h.Colors.warn or muted)
end

local function ensurePanel()
    local h=hub()
    if h~=attachedHub then
        if attachedHub then
            if opened and team then attachedHub.Release(OWNER,team,"seadebug") end
            attachedHub.Unsubscribe(OWNER)
        end
        if panel then saved=panel.GetConfig();panel.Remove() end
        panel=nil;subscribed=false;opened=false
        snapshots={};histories={};errors={}
        attachedHub=h
    end
    if not h then return nil end
    if not subscribed then
        subscribed=true
        h.OnMessage(OWNER,onMessage)
    end
    if panel then return panel end
    panel=h.NewPanel({
        id=OWNER,order=35,widget=widget,title="Sea Decision Debugger",fallback="S",
        width=1040,height=650,tooltipClosed="Open actual naval decisions (/barbseadebug)",
        tooltipOpen="Close Sea Decision Debugger",draw=drawBody,onOpen=onOpen,
    })
    if saved then panel.SetConfig(saved) end
    return panel
end

function widget:Update()
    ensurePanel()
    local now=Spring.GetGameFrame()
    if lastPoll and now-lastPoll<30 then return end
    lastPoll=now
    local teams=seaTeams()
    local found=false
    for _,entry in ipairs(teams) do if entry.id==team then found=true end end
    if not found then setTeam(teams[1] and teams[1].id) end
end

function widget:DrawScreen() local p=ensurePanel();if p then p.Draw() end end
function widget:MousePress(x,y,b) return panel and panel.MousePress(x,y,b) or false end
function widget:MouseMove(x,y) return panel and panel.MouseMove(x,y) or false end
function widget:MouseRelease(x,y,b) return panel and panel.MouseRelease(x,y,b) or false end
function widget:IsAbove(x,y) return panel and panel.IsAbove(x,y) or false end
function widget:GetTooltip(x,y) return panel and panel.GetTooltip(x,y) or "" end
function widget:MouseWheel(up)
    local x,y=Spring.GetMouseState()
    if not opened or not panel or not panel.IsAbove(x,y) then return false end
    scroll=math.max(0,scroll+(up and -3 or 3));return true
end
function widget:TextCommand(command)
    if command=="barbseadebug" then local p=ensurePanel();if p then p.Toggle() end;return true end
    if command=="barbseadebugall" then allOverlays=not allOverlays;return true end
    return false
end
function widget:DrawWorld()
    if not opened or not overlays then return end
    local snapshot=team and snapshots[team]
    if not snapshot then return end
    local chosen=currentFleet()
    local key=chosen and chosen.key
    if geometrySnapshot~=snapshot or geometryKey~=key or geometryAll~=allOverlays then
        geometrySnapshot,geometryKey,geometryAll=snapshot,key,allOverlays
        geometry={}
        local seen={}
        -- Snapshot-scoped geometry is shared by repeated per-hull candidates.
        -- O(C) once per snapshot/selection, O(G) drawing for G distinct circles.
        local function circle(x,z,radius,selected,fleet)
            if x<0 or z<0 then return end
            local id=x..":"..z..":"..radius
            local old=seen[id]
            if old then old.selected=old.selected or selected;return end
            local entry={x=x,y=Spring.GetGroundHeight(x,z),z=z,radius=radius,selected=selected,fleet=fleet}
            seen[id]=entry;geometry[#geometry+1]=entry
        end
        for _,fleet in ipairs(snapshot.fleets) do
            if allOverlays or fleet==chosen then
                if fleet.x>=0 and fleet.z>=0 then
                    circle(fleet.x,fleet.z,120,false,true)
                    local radius=number(fleet.metrics.focus_radius)
                    local fx,fz=number(fleet.metrics.focus_x),number(fleet.metrics.focus_z)
                    if radius and radius>0 and fx and fz then
                        circle(fx,fz,radius,false,true)
                    end
                end
                for _,row in ipairs(fleet.candidates) do
                    if row.x>=0 and row.z>=0 and row.reason~="missing or hidden" then
                        local selected=row.reason:find("^selected") or row.reason=="counted in sector enemy metal"
                        circle(row.x,row.z,row.kind=="group" and 160 or 40,selected,false)
                    end
                end
            end
        end
    end
    gl.DepthTest(false)
    for _,entry in ipairs(geometry) do
        if entry.fleet then gl.Color(0.3,0.8,1,0.7)
        else gl.Color(entry.selected and 1 or 0.6,entry.selected and 0.4 or 0.6,0.2,0.55) end
        gl.DrawGroundCircle(entry.x,entry.y,entry.z,entry.radius,32)
    end
    gl.Color(1,1,1,1)
    gl.DepthTest(true)
end
function widget:Initialize()
    WG.barbseadebug={version=1,Decode=decode,SetOpen=function(value) local p=ensurePanel();if p then p.SetOpen(value) end end}
end
function widget:Shutdown()
    local h=hub()
    if h then
        if opened and team then h.Release(OWNER,team,"seadebug") end
        h.Unsubscribe(OWNER)
    end
    if panel then panel.Remove() end
    WG.barbseadebug=nil
end
function widget:GetConfigData() return panel and panel.GetConfig() or saved end
function widget:SetConfigData(value) saved=value;if panel then panel.SetConfig(value) end end
