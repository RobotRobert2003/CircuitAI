-- T3 laser engagement arena (owner 2026-12-07, test only). Lines [T3Laser] ...
-- All That Glitters 12-07: AI 8's Juggernauts (corkorg) hit Daedalus with rockets only and never closed
-- to their beam laser. Owner: Juggernauts and Titans (armbanth) engage at their second-longest weapon
-- (beam laser), stand-off 98% of its true reach.
-- The host plays its own ally team; its commander is removed and it gets, by cheat give, the targets of
-- the scenario (hold position, fire at will) plus a base far behind them. The AI (team 0) gets the T3
-- heavies at its "gantry" and global LOS. Every 5 frames per AI heavy: shots of each weapon (reload
-- frame jumps), distance to the nearest live host unit at each shot, and stall time = still (< 6 elmo/s)
-- while the nearest host unit is inside rocket reach but outside laser reach. SUMMARY per unit, RESULT, DONE.
function widget:GetInfo()
    return {name="T3 laser arena fixture",desc="Juggernaut/Titan engagement range",layer=123,enabled=true}
end
local cfg=VFS.Include("LuaUI/Config/t3_laser_arena.lua")
local A=0
local queue={}
local myTeam, aiAlly
local tracked={}   -- unitID -> state
local targets={}   -- host target unitIDs
local targetDeaths={}
local done=false
-- weapon slots (BAR.sdd units, checked 12-07): corkorg 1 heat cannon 590, 2 beam laser 900, 3 rockets 950;
-- armbanth 1 laser cannon 465, 2 beam laser 800, 3 rockets 860
local LASER={corkorg=2, armbanth=2}
local ROCKET={corkorg=3, armbanth=3}

local function echo(s) Spring.Echo("[T3Laser] "..s) end
local function cmd(s) queue[#queue+1]=s end
local function give(name,team,x,z)
    cmd("give 1 "..name.." "..team.." @"..math.floor(x)..","..math.floor(Spring.GetGroundHeight(x,z))..","..math.floor(z))
end
local function wrange(u,w)
    local d=UnitDefs[Spring.GetUnitDefID(u) or -1]
    local wd=d and d.weapons[w] and WeaponDefs[d.weapons[w].weaponDef]
    return wd and wd.range or 0
end

function widget:Initialize()
    local _,_,_,team=Spring.GetPlayerInfo(Spring.GetMyPlayerID(),false)
    myTeam=team
    local _,_,_,_,_,ally=Spring.GetTeamInfo(A,false)
    aiAlly=ally
    echo(string.format("host team=%s ai ally=%s scenario=%s",tostring(myTeam),tostring(aiAlly),cfg.scenario))
end

local function nearestHost(x,z)
    local best,bd,bn
    for t in pairs(targets) do
        local tx,_,tz=Spring.GetUnitPosition(t)
        if tx then
            local d=math.sqrt((tx-x)^2+(tz-z)^2)
            if not bd or d<bd then best,bd=t,d; bn=UnitDefs[Spring.GetUnitDefID(t)].name end
        end
    end
    return best,bd,bn
end

local function pickUp(f)
    for _,u in ipairs(Spring.GetAllUnits() or {}) do
        local team=Spring.GetUnitTeam(u)
        local d=UnitDefs[Spring.GetUnitDefID(u)]
        if d then
            if team==A and LASER[d.name] and not tracked[u] then
                tracked[u]={def=d.name,given=f,shots={0,0,0},last={},atShot={{},{},{}},stall=0,laserR=wrange(u,LASER[d.name]),rocketR=wrange(u,ROCKET[d.name]),minD=1e9}
                local x,_,z=Spring.GetUnitPosition(u)
                echo(string.format("unit id=%d def=%s pos=(%.0f,%.0f) laser=%.0f rocket=%.0f",u,d.name,x,z,tracked[u].laserR,tracked[u].rocketR))
            elseif team==myTeam and cfg.targetDefs[d.name] and not targets[u] then
                targets[u]=true
            end
        end
    end
end

function widget:UnitDestroyed(u,ud,team,attacker,attackerDef)
    local by=attackerDef and UnitDefs[attackerDef] and UnitDefs[attackerDef].name or "-"
    local f=Spring.GetGameFrame()
    if tracked[u] then
        tracked[u].dead=f
        echo(string.format("death f=%d id=%d def=%s by=%s",f,u,tracked[u].def,by))
    elseif targets[u] then
        targets[u]=nil
        targetDeaths[#targetDeaths+1]=f
        echo(string.format("target death f=%d id=%d def=%s by=%s",f,u,UnitDefs[ud] and UnitDefs[ud].name or "?",by))
    end
end

local function median(t)
    if #t==0 then return -1 end
    local c={} for i,v in ipairs(t) do c[i]=v end
    table.sort(c)
    return c[math.floor((#c+1)/2)]
end

-- weaponDefID -> slot, per watched unit def (enemy weapon states are not readable from a player's widget,
-- so shots are seen as new projectiles of the unit, like the Daedalus fixture)
local SLOT={}
for name in pairs(LASER) do
    local d=UnitDefNames[name]
    SLOT[name]={}
    if d then for i,w in ipairs(d.weapons) do SLOT[name][w.weaponDef]=i end end
end
local seenProj={}
local function scanShots(f)
    local fired={}
    for _,pid in ipairs(Spring.GetProjectilesInRectangle(0,0,Game.mapSizeX,Game.mapSizeZ,false,false) or {}) do
        if not seenProj[pid] then
            seenProj[pid]=f
            local o=Spring.GetProjectileOwnerID(pid)
            local t=o and tracked[o]
            if t then
                local w=SLOT[t.def][Spring.GetProjectileDefID(pid) or -1]
                if w then fired[o]=fired[o] or {}; fired[o][w]=true end
            end
        end
    end
    if f%300==0 then for pid,at in pairs(seenProj) do if f-at>900 then seenProj[pid]=nil end end end
    return fired
end

local function measure(f)
    local fired=scanShots(f)
    for u,t in pairs(tracked) do
        if not t.dead and Spring.ValidUnitID(u) then
            local x,_,z=Spring.GetUnitPosition(u)
            local _,d,name=nearestHost(x,z)
            if d then t.minD=math.min(t.minD,d) end
            for w=1,3 do
                -- one volley per weapon per 15 frames (a beam makes a projectile every frame of its beam time)
                if fired[u] and fired[u][w] and f-(t.last[w] or -1000)>=15 then
                    t.last[w]=f
                    t.shots[w]=t.shots[w]+1
                    if d then local a=t.atShot[w]; a[#a+1]=d end
                    if w==LASER[t.def] and not t.firstLaser then
                        t.firstLaser=f
                        echo(string.format("first laser f=%d id=%d %s d=%.0f after=%.1fs",f,u,t.def,d or -1,(f-t.given)/30))
                    end
                    if w==ROCKET[t.def] and not t.firstRocket then
                        t.firstRocket=f
                        echo(string.format("first rocket f=%d id=%d %s d=%.0f after=%.1fs",f,u,t.def,d or -1,(f-t.given)/30))
                    end
                end
            end
            local vx,_,vz=Spring.GetUnitVelocity(u)
            local v=math.sqrt((vx or 0)^2+(vz or 0)^2)*30
            if d and v<6 and d>t.laserR+10 and d<=t.rocketR+40 then t.stall=t.stall+5 end
            if f%300==0 then
                echo(string.format("pos f=%d id=%d %s at=%.0f,%.0f v=%.0f nearest=%s@%.0f shots=%d/%d/%d stall=%.1fs",f,u,t.def,x,z,v,
                    tostring(name),d or -1,t.shots[1],t.shots[2],t.shots[3],t.stall/30))
            end
        end
    end
end

local function result()
    local n,laserUnits,stallTotal=0,0,0
    for u,t in pairs(tracked) do
        n=n+1
        if t.shots[LASER[t.def]]>0 then laserUnits=laserUnits+1 end
        stallTotal=stallTotal+t.stall
        echo(string.format("SUMMARY id=%d %s shots w1=%d w2(laser)=%d w3(rocket)=%d dLaserMedian=%.0f dRocketMedian=%.0f closest=%.0f laser98=%.0f stall=%.1fs firstLaser=%s dead=%s",
            u,t.def,t.shots[1],t.shots[2],t.shots[3],median(t.atShot[2]),median(t.atShot[3]),t.minD,t.laserR*0.98,t.stall/30,
            t.firstLaser and string.format("%.1fs",(t.firstLaser-t.given)/30) or "never",tostring(t.dead or "no")))
    end
    local alive=0 for _ in pairs(targets) do alive=alive+1 end
    echo(string.format("RESULT scenario=%s units=%d laserUnits=%d stallTotal=%.1fs targetsKilled=%d targetsAlive=%d lastKill=%s",
        cfg.scenario,n,laserUnits,stallTotal/30,#targetDeaths,alive,#targetDeaths>0 and string.format("%.1fs",(targetDeaths[#targetDeaths]-cfg.unitsAt)/30) or "-"))
    echo("DONE")
end

function widget:GameFrame(f)
    if f==30 then cmd("cheat 1") end
    if f==50 then
        Spring.SelectUnitArray(Spring.GetTeamUnits(myTeam) or {})
        cmd("selfd")
        for _,u in ipairs(Spring.GetTeamUnits(myTeam) or {}) do Spring.SendLuaRulesMsg(string.format("$dev$:destroyunits %d",u)) end
        local _,_,_,_,_,ally=Spring.GetTeamInfo(myTeam,false)
        cmd("globallos "..ally)   -- the host sees the AI's units (measurement only)
    end
    if f==cfg.placeAt then
        for _,e in ipairs(cfg.targets) do give(e[1],myTeam,e[2],e[3]) end
        for _,e in ipairs(cfg.base) do give(e[1],myTeam,e[2],e[3]) end
        echo(string.format("host targets %d, base %d",#cfg.targets,#cfg.base))
    end
    if f==cfg.losOnAt then cmd("globallos "..aiAlly); echo("global LOS on for ally "..aiAlly) end
    if f==cfg.unitsAt then
        for _,e in ipairs(cfg.units) do give(e[1],A,e[2],e[3]) end
        echo(string.format("AI units at the gantry: %d",#cfg.units))
    end
    if f==cfg.placeAt+20 or f==cfg.unitsAt+20 then pickUp(f) end
    if f==cfg.placeAt+40 then
        -- host targets stay put: hold position, fire at will
        local n=0
        for _,u in ipairs(Spring.GetTeamUnits(myTeam) or {}) do
            local d=UnitDefs[Spring.GetUnitDefID(u)]
            if d and d.canMove and not d.isImmobile then
                Spring.GiveOrderToUnit(u,CMD.MOVE_STATE,{0},0); Spring.GiveOrderToUnit(u,CMD.FIRE_STATE,{2},0); n=n+1
            end
        end
        echo("host mobiles on hold position: "..n)
    end
    if f>cfg.unitsAt+20 and f%5==0 then measure(f) end
    if #queue>0 then Spring.SendCommands(table.remove(queue,1)) end
    if not done and (f>=cfg.unitsAt+cfg.watchSec*30 or (f>cfg.unitsAt+600 and next(targets)==nil)) then
        done=true
        result()
    end
end
