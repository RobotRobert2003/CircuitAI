-- Sneaky enemy coast fixture (owner 2026-12-14).
-- A NullAI team on the enemy ally team (staged by the kit) gets hidden
-- structures on the coasts of ally team 0's seas, out of ally team 0's sight
-- when placed, and three raid fleets that sail at an ally-team-0 harbour from
-- different directions. NullAI gives no orders; the raids are ordered here
-- (godmode 3 = order permission only). Every spawn is reported, then:
--   first radar, first sight, first hit (and what hit it), death (and what
--   killed it) for each structure; for each raid also first sight of any
--   member, the first ally-0 combat ship within 900 of it (intercept) and how
--   far from the harbour that happened, and arrival at the harbour.
-- Unit names checked against BAR language/en/units.json (2026-12-14):
--   armsy/corsy Shipyard, armfhp/corfhp Naval Hovercraft Platform,
--   armtl Harpoon (offshore torpedo launcher), armdl Anemone / cordl Jellyfish /
--   legctl Euryale (coastal torpedo launchers, land), armguard Gauntlet /
--   corpun Agitator (land guns), armpship Ellysaw, armroy Corsair,
--   corroy Oppressor, armcrus Paladin.
function widget:GetInfo()
    return {name="SEA sneaky coast fixture",layer=126,enabled=true}
end

local OUR=0
local CELL=64
local SPAWNS={
    {min=4,  def="armsy",    kind="water"},
    {min=6,  def="cordl",    kind="shore"},
    {min=8,  def="armfhp",   kind="water"},
    {min=10, def="armguard", kind="shore"},
    {min=12, def="corsy",    kind="water"},
    {min=14, def="armdl",    kind="shore"},
    {min=16, def="corfhp",   kind="water"},
    {min=18, def="corpun",   kind="shore"},
    {min=19, def="legctl",   kind="shore"},
    {min=20, def="armtl",    kind="water"},
}
local RAIDS={
    {min=9,  units={"armpship","armpship","armpship","armroy"}},
    {min=15, units={"armroy","armroy","corroy","corroy","armpship"}},
    {min=21, units={"armcrus","armcrus","armroy","armroy","armroy"}},
}
local nullTeam, ready = nil, false
local water, comp, compSize = {}, {}, {}
local nx, nz = 0, 0
local ourComps = {}
local harbours = {}
local allStarts, ourStarts = {}, {}
local queue = {}
local structs = {}     -- id -> record
local pendingStruct = {} -- def -> record waiting for UnitCreated
local raids = {}
local raidOf = {}      -- unit id -> raid index
local chosen = {}
local nextRaid = 1
local seed = 12345

local function echo(s) Spring.Echo("[Sneaky] "..s) end
local function rnd() return math.random() end
local function key(i,k) return k*nx+i end
local function h(i,k) return Spring.GetGroundHeight(i*CELL+CELL/2,k*CELL+CELL/2) end
local function sq(ax,az,bx,bz) return (ax-bx)^2+(az-bz)^2 end
local function minStart(x,z,list) local m=math.huge for _,s in ipairs(list) do m=math.min(m,sq(x,z,s[1],s[2])) end return math.sqrt(m) end
local function valid(id) return id and Spring.ValidUnitID(id) and not Spring.GetUnitIsDead(id) end
local function mm(f) return string.format("%.1f",f/1800) end

local function classify(def)
    if not def then return "unknown" end
    local ud=UnitDefs[def]; if not ud then return "unknown" end
    if ud.canFly then return "air" end
    if ud.isImmobile or ud.isBuilding then return "static" end
    if (ud.minWaterDepth or 0)>0 then return "ship" end
    if ud.canSubmerge then return "sub" end
    if ud.moveDef and ud.moveDef.name and ud.moveDef.name:find("hover") then return "hover" end
    return "land"
end

local function setup()
    for _,t in ipairs(Spring.GetTeamList()) do
        local _,_,_,isAI,_,ally=Spring.GetTeamInfo(t,false)
        if isAI then
            local _,_,_,short=Spring.GetAIInfo(t)
            if short=="NullAI" then nullTeam=t end
        end
    end
    if not nullTeam then echo("no NullAI team: fixture idle"); return end
    for _,t in ipairs(Spring.GetTeamList()) do
        local _,_,_,_,_,ally=Spring.GetTeamInfo(t,false)
        local x,_,z=Spring.GetTeamStartPosition(t)
        if x and x>0 and t~=nullTeam and t~=Spring.GetGaiaTeamID() then
            allStarts[#allStarts+1]={x,z}
            if ally==OUR then ourStarts[#ourStarts+1]={x,z,t} end
        end
    end
    nx,nz=math.floor(Game.mapSizeX/CELL),math.floor(Game.mapSizeZ/CELL)
    for k=0,nz-1 do for i=0,nx-1 do if h(i,k)<-12 then water[key(i,k)]=true end end end
    local c=0
    for k=0,nz-1 do for i=0,nx-1 do
        local kk=key(i,k)
        if water[kk] and not comp[kk] then
            c=c+1; local stack={{i,k}}; comp[kk]=c; local n=0
            while #stack>0 do
                local p=table.remove(stack); n=n+1
                for _,d in ipairs({{1,0},{-1,0},{0,1},{0,-1}}) do
                    local a,b=p[1]+d[1],p[2]+d[2]
                    if a>=0 and b>=0 and a<nx and b<nz then
                        local q=key(a,b)
                        if water[q] and not comp[q] then comp[q]=c; stack[#stack+1]={a,b} end
                    end
                end
            end
            compSize[c]=n
        end
    end end
    -- Ally-0 harbours: a start with sizeable water within 900 elmos.
    for _,s in ipairs(ourStarts) do
        local best,bx,bz,bc=math.huge
        for k=math.max(0,math.floor((s[2]-900)/CELL)),math.min(nz-1,math.floor((s[2]+900)/CELL)) do
            for i=math.max(0,math.floor((s[1]-900)/CELL)),math.min(nx-1,math.floor((s[1]+900)/CELL)) do
                local cc=comp[key(i,k)]
                if cc and compSize[cc]>=150 then
                    local x,z=i*CELL+CELL/2,k*CELL+CELL/2
                    local d=sq(x,z,s[1],s[2]); if d<best then best,bx,bz,bc=d,x,z,cc end
                end
            end
        end
        if bc and best<=900*900 then
            ourComps[bc]=true; harbours[#harbours+1]={x=bx,z=bz,comp=bc,team=s[3]}
        end
    end
    local list={}
    for cc in pairs(ourComps) do list[#list+1]=cc.."("..compSize[cc]..")" end
    echo("setup null_team="..nullTeam.." harbours="..#harbours.." water_bodies="..table.concat(list," "))
    ready=true
end

-- Tiers relax the hiding rules when the strict ones find nothing: distance
-- from every start / from ally-0 starts, and whether radar cover is allowed.
local TIERS={{2000,2200,false},{1500,1700,false},{1200,1400,true}}
local why={}
local function candidate(kind,defName)
    local ud=UnitDefNames[defName]; if not ud then return nil end
    for tier,t in ipairs(TIERS) do
        why={terrain=0,start=0,los=0,radar=0,build=0}
        local best,bx,bz=-1
        for tries=1,1500 do
            local i,k=math.floor(rnd()*nx),math.floor(rnd()*nz)
            local x,z=i*CELL+CELL/2,k*CELL+CELL/2
            local ok=false
            if kind=="water" then
                local cc=comp[key(i,k)]
                local y=h(i,k)
                ok=cc and ourComps[cc] and y<-30 and y>-160
                if ok then
                    local land=false
                    for r=128,448,64 do for a=0,7 do
                        if Spring.GetGroundHeight(x+r*math.cos(a*math.pi/4),z+r*math.sin(a*math.pi/4))>2 then land=true end
                    end end
                    ok=land
                end
            else
                local y=h(i,k)
                ok=y>3 and y<160
                if ok then
                    local wet=false
                    for r=64,256,64 do for a=0,7 do
                        local wx,wz=x+r*math.cos(a*math.pi/4),z+r*math.sin(a*math.pi/4)
                        local wi,wk=math.floor(wx/CELL),math.floor(wz/CELL)
                        local cc=comp[key(wi,wk)]
                        if cc and ourComps[cc] and Spring.GetGroundHeight(wx,wz)<-20 then wet=true end
                    end end
                    ok=wet
                end
            end
            local y=Spring.GetGroundHeight(x,z)
            if not ok then why.terrain=why.terrain+1
            elseif minStart(x,z,allStarts)<t[1] or minStart(x,z,ourStarts)<t[2] then why.start=why.start+1
            elseif Spring.IsPosInLos(x,y,z,OUR) then why.los=why.los+1
            elseif not t[3] and Spring.IsPosInRadar(x,y,z,OUR) then why.radar=why.radar+1
            elseif Spring.TestBuildOrder(ud.id,x,y,z,0)==0 then why.build=why.build+1
            else
                local spread=math.huge
                for _,c in ipairs(chosen) do spread=math.min(spread,sq(x,z,c[1],c[2])) end
                if spread>best then best,bx,bz=spread,x,z end
            end
        end
        if bx then chosen[#chosen+1]={bx,bz}; return bx,bz,tier end
    end
    return nil
end

local function spawnStruct(s,f)
    local x,z,tier=candidate(s.kind,s.def)
    if not x then echo(string.format("structure_skip def=%s reason=no_site terrain=%d start=%d los=%d radar=%d build=%d",
        s.def,why.terrain,why.start,why.los,why.radar,why.build)); return end
    local rec={def=s.def,kind=s.kind,x=x,z=z,spawn=f,tier=tier}
    pendingStruct[#pendingStruct+1]=rec
    queue[#queue+1]="give 1 "..s.def.." "..nullTeam.." @"..math.floor(x)..","..math.floor(Spring.GetGroundHeight(x,z))..","..math.floor(z)
end

local function raidStart(target,index)
    -- A water cell 3000-6500 elmos from the target harbour on its water body,
    -- in a sector 120 degrees apart for each raid, hidden from ally team 0.
    local base=math.atan2(Game.mapSizeZ/2-target.z,Game.mapSizeX/2-target.x)
    local want=base+(index-1)*2.0944
    for tier,t in ipairs({{3000,6500,2500,false},{2400,7500,1800,false},{2000,8000,1500,true}}) do
        local best,bx,bz=math.huge
        for tries=1,2000 do
            local i,k=math.floor(rnd()*nx),math.floor(rnd()*nz)
            if comp[key(i,k)]==target.comp and h(i,k)<-25 then
                local x,z=i*CELL+CELL/2,k*CELL+CELL/2
                local d=math.sqrt(sq(x,z,target.x,target.z))
                if d>=t[1] and d<=t[2] and minStart(x,z,ourStarts)>=t[3]
                    and not Spring.IsPosInLos(x,0,z,OUR) and (t[4] or not Spring.IsPosInRadar(x,0,z,OUR)) then
                    local a=math.atan2(z-target.z,x-target.x)
                    local da=math.abs(((a-want+math.pi)%(2*math.pi))-math.pi)
                    if da<best then best,bx,bz=da,x,z end
                end
            end
        end
        if bx then return bx,bz end
    end
    return nil
end

local function spawnRaid(r,f)
    if #harbours==0 then return end
    -- Raid only harbours on a real sea (a pond can't take a 6000-elmo approach).
    local big={}
    for _,hb in ipairs(harbours) do if compSize[hb.comp]>=1000 then big[#big+1]=hb end end
    if #big==0 then big=harbours end
    local target=big[((nextRaid-1)%#big)+1]
    local x,z=raidStart(target,nextRaid)
    if not x then echo("raid_skip index="..nextRaid.." reason=no_hidden_start"); nextRaid=nextRaid+1; return end
    local raid={index=nextRaid,target=target,spawn=f,sx=x,sz=z,ids={},want=#r.units,members=0}
    raids[nextRaid]=raid
    for j,u in ipairs(r.units) do
        local ox,oz=x+((j-1)%3)*70,z+math.floor((j-1)/3)*70
        queue[#queue+1]="give 1 "..u.." "..nullTeam.." @"..math.floor(ox)..",0,"..math.floor(oz)
    end
    echo(string.format("raid_spawn index=%d frame=%d min=%s target_team=%d harbour=%d,%d start=%d,%d dist=%d units=%s",
        nextRaid,f,mm(f),target.team,target.x,target.z,x,z,math.sqrt(sq(x,z,target.x,target.z)),table.concat(r.units,",")))
    nextRaid=nextRaid+1
end

function widget:UnitCreated(id,def,team)
    if team~=nullTeam then return end
    local name=UnitDefs[def].name
    local x,_,z=Spring.GetUnitPosition(id)
    for i,rec in ipairs(pendingStruct) do
        if rec.def==name and sq(x,z,rec.x,rec.z)<200*200 then
            table.remove(pendingStruct,i); structs[id]=rec; rec.id=id
            local _,maxHp=Spring.GetUnitHealth(id); rec.maxHp=maxHp
            echo(string.format("structure_spawn id=%d def=%s kind=%s frame=%d min=%s x=%d z=%d nearest_our_start=%d hide_tier=%d",
                id,name,rec.kind,rec.spawn,mm(rec.spawn),x,z,minStart(x,z,ourStarts),rec.tier or 0))
            return
        end
    end
    for _,raid in pairs(raids) do
        if raid.members<raid.want and sq(x,z,raid.sx,raid.sz)<400*400 then
            raid.members=raid.members+1; raid.ids[#raid.ids+1]=id; raidOf[id]=raid.index
            if raid.members==raid.want then
                -- Two legs: a side waypoint (route variety), then FIGHT into the harbour.
                local tx,tz=raid.target.x,raid.target.z
                local mx,mz=(raid.sx+tx)/2,(raid.sz+tz)/2
                local px,pz=-(tz-raid.sz),(tx-raid.sx); local pl=math.sqrt(px*px+pz*pz)
                local side=(raid.index%2==0) and 1 or -1
                local wx,wz=mx+side*px/pl*900,mz+side*pz/pl*900
                if Spring.GetGroundHeight(wx,wz)>-15 then wx,wz=mx,mz end
                for _,u in ipairs(raid.ids) do
                    Spring.GiveOrderToUnit(u,CMD.MOVE_STATE,{2},{})
                    Spring.GiveOrderToUnit(u,CMD.FIRE_STATE,{2},{})
                    Spring.GiveOrderToUnit(u,CMD.FIGHT,{wx,0,wz},{})
                    Spring.GiveOrderToUnit(u,CMD.FIGHT,{tx,0,tz},{"shift"})
                end
                echo(string.format("raid_orders index=%d waypoint=%d,%d harbour=%d,%d",raid.index,wx,wz,tx,tz))
            end
            return
        end
    end
end

local function nearestOurCombat(x,z,radius)
    local units=Spring.GetUnitsInCylinder(x,z,radius)
    local ships,others,best,bdef=0,0,math.huge,nil
    for _,u in ipairs(units) do
        local t=Spring.GetUnitTeam(u)
        local _,_,_,_,_,ally=Spring.GetTeamInfo(t,false)
        if ally==OUR then
            local d=UnitDefs[Spring.GetUnitDefID(u)]
            if d and #d.weapons>0 and not d.isBuilder then
                if not d.isImmobile and ((d.minWaterDepth or 0)>0 or d.canSubmerge) then ships=ships+1 else others=others+1 end
                local ux,_,uz=Spring.GetUnitPosition(u); local dd=sq(ux,uz,x,z)
                if dd<best then best,bdef=dd,d.name end
            end
        end
    end
    return ships,others,bdef
end

function widget:UnitDamaged(id,def,team,damage)
    local rec=structs[id]
    if rec and not rec.hit then
        local a=Spring.GetUnitLastAttacker and Spring.GetUnitLastAttacker(id)
        local adef=a and valid(a) and Spring.GetUnitDefID(a)
        rec.hit=Spring.GetGameFrame(); rec.hitBy=classify(adef)
        echo(string.format("structure_hit id=%d def=%s after=%ds by=%s attacker=%s",id,rec.def,(rec.hit-rec.spawn)/30,rec.hitBy,adef and UnitDefs[adef].name or "?"))
    end
    local ri=raidOf[id]
    if ri and raids[ri] and not raids[ri].hit then
        local raid=raids[ri]; raid.hit=Spring.GetGameFrame()
        local x,_,z=Spring.GetUnitPosition(id)
        local a=Spring.GetUnitLastAttacker and Spring.GetUnitLastAttacker(id)
        local adef=a and valid(a) and Spring.GetUnitDefID(a)
        echo(string.format("raid_hit index=%d after=%ds harbour_dist=%d by=%s attacker=%s",ri,(raid.hit-raid.spawn)/30,
            math.sqrt(sq(x,z,raid.target.x,raid.target.z)),classify(adef),adef and UnitDefs[adef].name or "?"))
    end
end

function widget:UnitDestroyed(id,def,team)
    local rec=structs[id]
    if rec then
        local f=Spring.GetGameFrame()
        local ships,others,bdef=nearestOurCombat(rec.x,rec.z,1500)
        echo(string.format("structure_dead id=%d def=%s kind=%s alive=%ds seen_after=%s hit_after=%s our_ships_near=%d our_other_near=%d nearest=%s",
            id,rec.def,rec.kind,(f-rec.spawn)/30,rec.seen and tostring(math.floor((rec.seen-rec.spawn)/30)) or "never",
            rec.hit and tostring(math.floor((rec.hit-rec.spawn)/30)) or "never",ships,others,bdef or "-"))
        rec.dead=f; structs[id]=nil; rec.final=true
        structs["dead"..id]=rec
    end
    local ri=raidOf[id]
    if ri then
        raidOf[id]=nil; local raid=raids[ri]; raid.lost=(raid.lost or 0)+1
        if raid.lost>=raid.members and not raid.wiped then
            raid.wiped=Spring.GetGameFrame()
            echo(string.format("raid_wiped index=%d after=%ds",ri,(raid.wiped-raid.spawn)/30))
        end
    end
end

local function report(final)
    local f=Spring.GetGameFrame()
    local spawned,seen,hit,dead,hidden=0,0,0,0,0
    for k,rec in pairs(structs) do
        spawned=spawned+1
        if rec.seen then seen=seen+1 else hidden=hidden+1 end
        if rec.hit then hit=hit+1 end
        if rec.dead then dead=dead+1 end
        if final and not rec.dead then
            echo(string.format("structure_alive_end def=%s kind=%s age=%ds seen=%s hit=%s x=%d z=%d",rec.def,rec.kind,(f-rec.spawn)/30,
                rec.seen and "yes" or "no",rec.hit and "yes" or "no",rec.x,rec.z))
        end
    end
    echo(string.format("summary frame=%d min=%s structures=%d seen=%d hit=%d destroyed=%d never_seen=%d",f,mm(f),spawned,seen,hit,dead,hidden))
    for i,raid in pairs(raids) do
        if final then
            local alive=0; for _,u in ipairs(raid.ids) do if valid(u) then alive=alive+1 end end
            echo(string.format("raid_end index=%d members=%d alive=%d radar_after=%s seen_after=%s intercept_after=%s intercept_harbour_dist=%s arrived_after=%s wiped_after=%s",
                i,raid.members,alive,raid.radar and tostring(math.floor((raid.radar-raid.spawn)/30)) or "never",
                raid.seen and tostring(math.floor((raid.seen-raid.spawn)/30)) or "never",
                raid.intercept and tostring(math.floor((raid.intercept-raid.spawn)/30)) or "never",
                raid.interceptDist and tostring(raid.interceptDist) or "-",
                raid.arrived and tostring(math.floor((raid.arrived-raid.spawn)/30)) or "never",
                raid.wiped and tostring(math.floor((raid.wiped-raid.spawn)/30)) or "never"))
        end
    end
end

function widget:GameFrame(f)
    if f==60 then Spring.SendCommands("cheat 1") end
    if f==90 then Spring.SendCommands("godmode 3") end
    if f==120 then setup() end
    if not ready then return end
    if f%10==0 and #queue>0 then Spring.SendCommands(table.remove(queue,1)) end
    for _,s in ipairs(SPAWNS) do if not s.done and f>=s.min*1800 then s.done=true; spawnStruct(s,f) end end
    for _,r in ipairs(RAIDS) do if not r.done and f>=r.min*1800 then r.done=true; spawnRaid(r,f) end end
    if f%15==0 then
        for id,rec in pairs(structs) do
            if type(id)=="number" and valid(id) then
                local los=Spring.GetUnitLosState(id,OUR)
                if los and los.radar and not rec.radar then rec.radar=f end
                if los and los.los and not rec.seen then
                    rec.seen=f
                    echo(string.format("structure_seen id=%d def=%s after=%ds",id,rec.def,(f-rec.spawn)/30))
                end
            end
        end
        for i,raid in pairs(raids) do
            if raid.members>0 and not raid.wiped then
                local cx,cz,n=0,0,0
                for _,u in ipairs(raid.ids) do if valid(u) then
                    local x,_,z=Spring.GetUnitPosition(u); cx,cz,n=cx+x,cz+z,n+1
                    local los=Spring.GetUnitLosState(u,OUR)
                    if los and los.radar and not raid.radar then raid.radar=f; echo(string.format("raid_radar index=%d after=%ds harbour_dist=%d",i,(f-raid.spawn)/30,math.sqrt(sq(x,z,raid.target.x,raid.target.z)))) end
                    if los and los.los and not raid.seen then raid.seen=f; echo(string.format("raid_seen index=%d after=%ds harbour_dist=%d",i,(f-raid.spawn)/30,math.sqrt(sq(x,z,raid.target.x,raid.target.z)))) end
                end end
                if n>0 then
                    cx,cz=cx/n,cz/n
                    local hd=math.sqrt(sq(cx,cz,raid.target.x,raid.target.z))
                    if not raid.intercept then
                        local ships=nearestOurCombat(cx,cz,900)
                        if ships>0 then raid.intercept=f; raid.interceptDist=math.floor(hd)
                            echo(string.format("raid_intercept index=%d after=%ds harbour_dist=%d our_ships=%d",i,(f-raid.spawn)/30,hd,ships)) end
                    end
                    if not raid.arrived and hd<1200 then raid.arrived=f; echo(string.format("raid_arrived index=%d after=%ds",i,(f-raid.spawn)/30)) end
                end
            end
        end
    end
    if f%(240*30)==0 then report(false) end
end

function widget:GameOver() report(true) end
function widget:Shutdown() if ready then report(true) end end
