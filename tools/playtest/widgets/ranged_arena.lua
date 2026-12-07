function widget:GetInfo() return {name="Ranged combat arena",layer=125,enabled=true,handler=true} end
local cfg=VFS.Include("LuaUI/Config/ranged_arena.lua")
-- Correctness-only opt-in: a one-second poll can miss the entire D-gun
-- reload. Keep existing fixtures/cost controls at their declared cadence.
local observationFrames=math.max(1,math.min(30,math.floor(tonumber(cfg.observation_frames) or 30)))
local tracked,queue,pending,seen,orders,lastReload={}, {}, nil, {}, {}, {}
local batchPending,batchCount,batchFrame={},0,0
local priorDamage,damageHook
local camera,photos=nil,{}
local commandTypes,unitCommands={},{}
local priorPreferred={}
local priorCommanderReach={}
local factorySamples,factoryIds={},{}
local openingFactory,openingProducts=nil,0
local completed=false
local fixtureReady=false
local commanderShooters,commanderShooterCount={},0
local survivalGifts,survivalHealthFrame={},{}
local survivalReleaseFrame
local combatInputs,combatInputCount={},0
local frontArrived,frontMexes=false,0
local function log(s) Spring.Echo("[RangedArena] frame="..Spring.GetGameFrame().." "..s) end
-- Correctness-only exposure audit. Test the opposing weapons against the
-- actual hull, independently of AI ranges, chosen targets and phase labels.
local function motionExposed(id,team)
    if not cfg.brush_motion_exposure then return -1 end
    for enemy,u in pairs(tracked) do
        if not Spring.AreTeamsAllied(team,u.team) and Spring.ValidUnitID(enemy) and not Spring.GetUnitIsDead(enemy) then
            for weapon in ipairs(UnitDefs[u.def].weapons or {}) do
                if Spring.GetUnitWeaponTestTarget(enemy,weapon,id) and Spring.GetUnitWeaponTestRange(enemy,weapon,id) then return 1 end
            end
        end
    end
    return 0
end
-- Supplied correctness precondition only. Keep the target alive long enough
-- to measure a terrain timeout or actual donated-bot arrival. Real damage,
-- AI orders and ownership remain observable; natural games leave this unset.
local function survivalTarget(def,team)
    local fixture=cfg.commander_survival_fixture
    return fixture and team==fixture.team and UnitDefs[def].name==fixture.unit
end
local function survivalHold(id,f)
    local fixture=cfg.commander_survival_fixture
    local deadline=fixture.until_seconds and fixture.until_seconds*30 or survivalReleaseFrame
    if deadline and f>=deadline then return end
    if survivalHealthFrame[id]==f then return end
    survivalHealthFrame[id]=f
    Spring.SendLuaRulesMsg("$dev$:sethealth "..id..":100")
end
-- KI-756 opt-in (jam_state_observation): the engine's own jam map against the
-- nominal disc for a commander. nominal = inside radarDistanceJam of an active
-- allied jammer; engine = GetPositionLosState's inJammer for its ally team.
-- Logs changes, every D-gun shot, and a stationary hold (2 s) that is inside
-- the disc but outside the engine's cells. Observation only, no orders.
local jamStates={}
local function jamProbe(id)
    local x,y,z=Spring.GetUnitPosition(id)
    if not x then return nil end
    local ally=Spring.GetUnitAllyTeam(id)
    local nominal=false
    for _,j in ipairs(Spring.GetUnitsInCylinder(x,z,1200) or {}) do
        local jd=UnitDefs[Spring.GetUnitDefID(j) or -1]
        local r=jd and (jd.jammerRadius or 0) or 0
        if r>0 and j~=id and Spring.GetUnitAllyTeam(j)==ally and Spring.GetUnitIsActive(j) then
            local jx,_,jz=Spring.GetUnitPosition(j)
            if jx and (x-jx)^2+(z-jz)^2<=r*r then nominal=true;break end
        end
    end
    local _,_,_,engine=Spring.GetPositionLosState(x,y,z,ally)
    return nominal,engine and true or false,x,z
end
local function jamObserve(id,f)
    local nominal,engine,x,z=jamProbe(id)
    if nominal==nil then return end
    local s=jamStates[id] or {}
    jamStates[id]=s
    if s.nominal~=nominal or s.engine~=engine then
        s.nominal,s.engine=nominal,engine
        log(string.format("jam_state id=%d event=change nominal=%d engine=%d x=%d z=%d",id,nominal and 1 or 0,engine and 1 or 0,x,z))
    end
    local vx,_,vz=Spring.GetUnitVelocity(id)
    local still=vx and vx*vx+vz*vz<0.09
    if nominal and not engine and still then
        s.since=s.since or f
        if f-s.since>=60 and not s.held then
            s.held=true
            log(string.format("jam_edge_hold id=%d x=%d z=%d",id,x,z))
        end
    else s.since=nil;s.held=false end
end
-- Opt-in census fixtures (D-294/D-295/D-296). Observation only, no orders.
-- caseUnits: cfg.units (list) or cfg.unit. Tallies are logged as one summary
-- line every 10 s so checks can match thresholds with a regex.
local caseUnits={}
local shotTally={scouts=0,other=0}
local killTally={econ=0,armed=0,losses=0,static_losses=0}
local econTargets={}
local function isScout(def)
    local c=UnitDefs[def] and UnitDefs[def].modCategories
    return c and c["groundscout"] and true or false
end
local occupied={}
local function site(g,x,z)
    local def=UnitDefNames[g.unit]
    if not def then log("ERROR missing_unit="..g.unit);return end
    -- BAR factories expose canMove for their command queue, but are immobile.
    -- A movement test always rejects them; validate their building footprint.
    local mobile=UnitDefs[def.id].canMove and not UnitDefs[def.id].isFactory and (UnitDefs[def.id].speed or 0)>0
    -- Relative waves belong on the anchor's ground level. Their nominal
    -- offset may land on a mesa, which must not exclude the nearby valley.
    local referencePosition=g.anchorPosition or g.position
    local reference=Spring.GetGroundHeight(referencePosition[1],referencePosition[2])
    -- Supplied units must not begin on isolated mountain tops. Validate the
    -- loaded movement footprint and same-height approach before spawning;
    -- record adjusted coordinates so baseline/candidate inputs are auditable.
    for ring=0,8 do
        for direction=0,(ring==0 and 0 or 15) do
            local angle=direction*math.pi/8
            local px,pz=x+math.cos(angle)*ring*64,z+math.sin(angle)*ring*64
            local y=Spring.GetGroundHeight(px,pz)
            -- Ships and floating units spawn on water; everything else on land.
            local naval=(UnitDefs[def.id].minWaterDepth or 0)>0 or UnitDefs[def.id].floatOnWater
            local free=(y>=0 or naval) and math.abs(y-reference)<=64
            if g.anchorPosition and (px-g.anchorPosition[1])^2+(pz-g.anchorPosition[2])^2>g.relative_to.max_distance^2 then free=false end
            if free and mobile and not UnitDefs[def.id].canFly then free=Spring.TestMoveOrder(def.id,px,y,pz,0,0,0,true,true,false) end
            if free and not mobile then free=Spring.TestBuildOrder(def.id,px,y,pz,0)>0 end
            for _,p in ipairs(occupied) do if (px-p[1])^2+(pz-p[2])^2<(cfg.min_spawn_spacing or 96)^2 then free=false;break end end
            if free then occupied[#occupied+1]={px,pz};return px,y+(UnitDefs[def.id].canFly and 160 or 0),pz end
        end
    end
    log("ERROR unbuildable_spawn="..g.unit.." x="..x.." z="..z)
end
-- Correctness fixtures only: resolve once when a declared wave becomes due.
-- Earlier construction can change a commander's resting point. A fixed world
-- coordinate does not establish an in-range shot or an actual WAIT handover.
local function anchorGroup(g)
    if not g.relative_to then return true end
    local spec,id=g.relative_to,nil
    for candidate,u in pairs(tracked) do
        if u.team==spec.team and UnitDefs[u.def].name==spec.unit then
            if id and spec.select~="lowest_id" then log("ERROR ambiguous_spawn_anchor="..spec.unit);return false end
            id=not id and candidate or math.min(id,candidate)
        end
    end
    if not id then log("ERROR missing_spawn_anchor="..spec.unit);return false end
    local x,_,z=Spring.GetUnitPosition(id)
    local cmd=Spring.GetUnitCurrentCommand(id)
    if not x or (spec.require_command and cmd~=spec.require_command) then
        log("ERROR spawn_anchor_command unit="..id.." command="..tostring(cmd));return false
    end
    g.anchorPosition={x,z}
    g.position={x+spec.offset[1],z+spec.offset[2]}
    log("spawn_anchor unit="..id.." command="..tostring(cmd).." x="..math.floor(x).." z="..math.floor(z))
    return true
end
local function child(id)
    if not id or tracked[id] then return end
    local host=Spring.GetUnitRulesParam(id,"carrier_host_unit_id")
    if host and tracked[host] then
        local def,team=Spring.GetUnitDefID(id),Spring.GetUnitTeam(id)
        if def and team then tracked[id]={def=def,team=team,child=true};log("child id="..id.." team="..team.." unit="..UnitDefs[def].name.." host="..host) end
    end
end
local function damage(id,def,team,amount,paralyzer,weapon,projectile,attacker,attackerDef,attackerTeam)
    -- BAR's barwidgets handler forwards only the first five UnitDamaged
    -- arguments to widgets. Recover the attacker from the engine; the weapon
    -- id is then unknown (weaponName=unknown) and attackerDef is logged instead.
    if attacker==nil then
        attacker=Spring.GetUnitLastAttacker(id)
        if attacker and attacker>=0 then attackerDef=Spring.GetUnitDefID(attacker);attackerTeam=Spring.GetUnitTeam(attacker) else attacker=nil end
    end
    child(id);child(attacker)
    if survivalTarget(def,team) and amount>0 then
        local f=Spring.GetGameFrame()
        if survivalGifts[attacker] and not survivalReleaseFrame then
            survivalReleaseFrame=f+(cfg.commander_survival_fixture.release_delay_seconds or 8)*30
            log("survival_fixture_bot_damage target="..id.." attacker="..attacker.." release="..survivalReleaseFrame)
        end
        survivalHold(id,f)
    end
    -- Opt-in supplied siege acceptance: observing fire is insufficient if the
    -- artillery walked into a scouted turret first. No orders or extra polling.
    if cfg.no_static_damage and team==0 and UnitDefs[def].name==cfg.unit
        and attackerTeam==1 and UnitDefs[attackerDef or -1]
        and (UnitDefs[attackerDef].speed or 0)==0 and amount>0 then
        log("ERROR artillery_hit_by_static id="..id.." attacker="..UnitDefs[attackerDef].name)
    end
    local enemyCommander=cfg.observe_enemy_commander_deaths and UnitDefs[def].customParams and UnitDefs[def].customParams.iscommander
    if (cfg.natural or enemyCommander) and tracked[attacker] and team~=0 and not tracked[id] then
        local x,_,z=Spring.GetUnitPosition(id)
        tracked[id]={team=team,def=def}
        log("spawn id="..id.." team="..team.." unit="..UnitDefs[def].name.." x="..math.floor(x or 0).." z="..math.floor(z or 0))
    end
    if tracked[id] or tracked[attacker] then
        log("damage id="..id.." team="..team.." amount="..math.floor(amount).." attacker="..tostring(attacker).." attackerTeam="..tostring(attackerTeam).." attackerDef="..tostring(attackerDef and UnitDefs[attackerDef] and UnitDefs[attackerDef].name or "unknown").." weapon="..tostring(weapon).." weaponName="..tostring(WeaponDefs[weapon or -1] and WeaponDefs[weapon].name or "unknown"))
    end
end
local function command(id,def,team,cmd,params,options,tag,player,fromSynced,fromLua)
    if cfg.factory_throughput and team==0 and UnitDefs[def].isFactory and cmd<0 then
        log("factory_order id="..id.." product="..(-cmd).." source="..tostring(fromLua))
    end
    if cfg.drone_ownership and team==0 and UnitDefs[def].customParams
        and tostring(UnitDefs[def].customParams.drone)=="1" then
        -- Correctness fixture only: distinguish attached gadget ownership from
        -- independent/released AI control at the actual command instant.
        local host=Spring.GetUnitRulesParam(id,"carrier_host_unit_id") or -1
        log("drone_order id="..id.." host="..host.." command="..cmd.." source="
            ..(fromLua==true and "lua" or fromLua==false and "nonlua" or "unknown"))
    end
    if not tracked[id] then return end
    local count=orders[team] or {all=0,lua=0,nonlua=0};orders[team]=count
    count.all=count.all+1
    if fromLua==true then count.lua=count.lua+1 elseif fromLua==false then count.nonlua=count.nonlua+1 end
    if team==0 and fromLua==false then
        commandTypes[cmd]=(commandTypes[cmd] or 0)+1
        local key=UnitDefs[def].name..":"..cmd;unitCommands[key]=(unitCommands[key] or 0)+1
    end
    if team==0 and cmd==34923 and cfg.trace_orders~=false then
        local x,_,z=Spring.GetUnitPosition(id)
        log("priority id="..id.." unit="..UnitDefs[def].name.." target="..tostring(params[1]).." x="..math.floor(x).." z="..math.floor(z))
        if cfg.defensive_motion_observation and #params==1 then
            local target=params[1]
            local td=UnitDefs[Spring.GetUnitDefID(target) or -1]
            if td and td.customParams and td.customParams.iscommander then
                local inRange=false
                for weapon in ipairs(UnitDefs[def].weapons or {}) do
                    if Spring.GetUnitWeaponTestRange(id,weapon,target) then inRange=true end
                end
                log(string.format("defensive_priority id=%d target=%d inrange=%d",id,target,inRange and 1 or 0))
            end
        end
    end
end
function widget:Initialize()
    -- Current BAR supplies a proxy: use real widget callins, never mutate that
    -- proxy. Older pinned games expose the actual handler and truncate damage
    -- arguments before dispatch. Only that verified table can preserve exact
    -- weapon attribution. The public callback skips duplicate delivery there.
    -- test_arena_observer.py exercises both contracts and restoration.
    if type(rawget(widgetHandler,"UnitDamagedList"))=="table"
        and type(rawget(widgetHandler,"UnitDamaged"))=="function" then
        priorDamage=widgetHandler.UnitDamaged
        damageHook=function(self,...) damage(...);return priorDamage(self,...) end
        widgetHandler.UnitDamaged=damageHook
        widgetHandler:UpdateCallIn("UnitDamaged")
    end
    for _,name in ipairs(cfg.units or {cfg.unit}) do caseUnits[name]=true end
    for _,name in ipairs(cfg.econ_targets or {}) do econTargets[name]=true end
    log("loaded case="..cfg.name.." variant="..cfg.variant)
    log("observer="..(damageHook and "full-damage" or "widget-callins"))
end
function widget:UnitDamaged(...) if not damageHook then damage(...) end end
function widget:UnitCommand(...) command(...) end
function widget:UnitGiven(id,def,newTeam,oldTeam)
    local fixture=cfg.commander_survival_fixture
    if fixture and oldTeam==fixture.donor_team and newTeam==fixture.receiver_team then survivalGifts[id]=true end
    if not cfg.transfer_observation then return end
    local u=tracked[id] or {def=def}
    tracked[id]=u;u.team=newTeam;u.child=false
    log("given id="..id.." from="..oldTeam.." to="..newTeam.." unit="..UnitDefs[def].name)
end
function widget:UnitCreated(id,def,team,builder)
    -- Explicit fixture transition, deferred to GameFrame rather than mutating
    -- units inside the creation callback. Natural cases leave this unset.
    if cfg.remove_units_on_created and team==(cfg.remove_unit_team or 0)
        and UnitDefs[def].name==cfg.remove_units_on_created then cfg.created_removal_pending=true end
    if cfg.jammer_overlap_observation and team==0 and builder and (UnitDefs[def].jammerRadius or 0)>0 then
        local x,_,z=Spring.GetUnitPosition(id)
        for _,ally in ipairs(Spring.GetTeamUnits(cfg.jammer_overlap_observation.ally_team) or {}) do
            local d=UnitDefs[Spring.GetUnitDefID(ally)]
            local ax,_,az=Spring.GetUnitPosition(ally)
            local _,_,_,_,built=Spring.GetUnitHealth(ally)
            local radius=d and (d.jammerRadius or 0) or 0
            if radius>100 and (built or 0)>=1 and Spring.GetUnitIsActive(ally)
                and (x-ax)^2+(z-az)^2<(radius-102)^2 then
                log("ERROR commander_group_jammer_deep_overlap unit="..id.." allied="..ally)
            end
        end
    end
    -- Opt-in opener proof uses actual factory products. Production debug logs
    -- may be suppressed; count only the selected producer's finite prefix.
    if cfg.factory_opening and team==0 and builder then
        local producer=UnitDefs[Spring.GetUnitDefID(builder)]
        local opening=cfg.factory_opening
        if producer and producer.name==opening.factory and openingProducts<#opening.products then
            openingFactory=openingFactory or builder
            if builder==openingFactory then
                openingProducts=openingProducts+1
                local name=UnitDefs[def].name
                if name~=opening.products[openingProducts] then
                    log("ERROR factory_opening_order step="..openingProducts.." unit="..name)
                end
                log("factory_opening_step="..openingProducts.." unit="..name)
                if openingProducts==#opening.products then log("factory_opening_complete count="..openingProducts) end
            end
        end
    end
    if cfg.factory_throughput and team==0 and UnitDefs[def].isFactory then factoryIds[id]=true end
    if cfg.natural and team==0 and UnitDefs[def].name==cfg.unit then
        local x,_,z=Spring.GetUnitPosition(id)
        tracked[id]={team=team,def=def}
        log("spawn id="..id.." team="..team.." unit="..UnitDefs[def].name.." x="..math.floor(x).." z="..math.floor(z))
        return
    end
    local batchKey=team..":"..UnitDefs[def].name
    local requests=batchPending[batchKey]
    if requests and #requests>0 and not builder then
        local x,_,z=Spring.GetUnitPosition(id)
        local best,distance=1,math.huge
        for i,p in ipairs(requests) do
            local d=(x-p.x)^2+(z-p.z)^2
            if d<distance then best,distance=i,d end
        end
        table.remove(requests,best);batchCount=batchCount-1
        tracked[id]={team=team,def=def}
        log("spawn id="..id.." team="..team.." unit="..UnitDefs[def].name.." x="..math.floor(x).." z="..math.floor(z))
    elseif pending and team==pending.g.team and UnitDefs[def].name==pending.g.unit then
        tracked[id]={team=team,def=def};log("spawn id="..id.." team="..team.." unit="..UnitDefs[def].name.." x="..math.floor(pending.x).." z="..math.floor(pending.z));pending=nil
    elseif builder and (tracked[builder] or (cfg.builders and team==0)) then
        tracked[id]={team=team,def=def,child=true,parent=builder};log("child id="..id.." parent="..builder.." unit="..UnitDefs[def].name)
        if cfg.placement_fixture and team==0 then
            local facing=Spring.GetUnitBuildFacing(id)
            local x,_,z=Spring.GetUnitPosition(id)
            log("placement_frame unit="..UnitDefs[def].name.." facing="..tostring(facing).." x="..math.floor(x).." z="..math.floor(z))
            if cfg.placement_fixture=="factory-facing" and UnitDefs[def].name=="armavp" and (facing~=0 or z<3500) then
                log("ERROR factory faced behind forward site")
            end
        end
    end
end
function widget:UnitDestroyed(id,def,team,attacker,attackerDef,attackerTeam)
    factoryIds[id]=nil
    -- D-356: coverage_loss_teams narrows the probe's commander-loss error to the
    -- listed teams (a 1v1 hold fixture tests its own commander; the enemy
    -- commander dying to the forward turret is not that fixture's failure).
    local lossCounted=true
    if cfg.coverage_loss_teams then
        lossCounted=false
        for _,t in ipairs(cfg.coverage_loss_teams) do if t==team then lossCounted=true end end
    end
    if cfg.coverage_probe and lossCounted and team>=0 and team<#(cfg.starts or {})
        and UnitDefs[def] and UnitDefs[def].customParams
        and UnitDefs[def].customParams.iscommander then
        log("ERROR coverage_commander_lost team="..team.." id="..id)
    end
    if cfg.kill_census and tracked[id] then
        local by=attackerDef and UnitDefs[attackerDef] and UnitDefs[attackerDef].name or "none"
        log("killed def="..UnitDefs[def].name.." team="..team.." by="..by.." byTeam="..tostring(attackerTeam))
        if team==1 and caseUnits[by] then
            if econTargets[UnitDefs[def].name] then killTally.econ=killTally.econ+1
            elseif UnitDefs[def].weapons and #UnitDefs[def].weapons>0 then killTally.armed=killTally.armed+1 end
        elseif team==0 and caseUnits[UnitDefs[def].name] then
            killTally.losses=killTally.losses+1
            if attackerDef and UnitDefs[attackerDef] and (UnitDefs[attackerDef].speed or 0)==0 then killTally.static_losses=killTally.static_losses+1 end
        end
    end
    if tracked[id] then
        log("death id="..id.." team="..team.." unit="..UnitDefs[def].name.." cost="..UnitDefs[def].metalCost);tracked[id]=nil
        -- D-507: the last fixture structure of the enemy (team 1) is gone; a
        -- check's complete_on can end a siege arena here. O(tracked) per death.
        if team==1 and (UnitDefs[def].speed or 0)==0 then
            local left=0
            for _,u in pairs(tracked) do if u.team==1 and (UnitDefs[u.def].speed or 0)==0 then left=left+1 end end
            if left==0 then log("enemy_statics_cleared") end
        end
        -- D-510: likewise the last enemy mobile other than its commander (a
        -- rush arena ends here; the commander stands at its start).
        local function fighter(d)
            local ud=UnitDefs[d]
            return ud and (ud.speed or 0)>0 and not (ud.customParams and ud.customParams.iscommander)
        end
        if team==1 and fighter(def) then
            local left=0
            for _,u in pairs(tracked) do if u.team==1 and fighter(u.def) then left=left+1 end end
            if left==0 then log("enemy_mobiles_cleared") end
        end
    end
    priorPreferred[id]=nil
end
function widget:UnitFinished(id,def,team)
    if (cfg.production or cfg.builders or cfg.natural or cfg.commander_front_work or cfg.expansion_mex_observation) and tracked[id] then
        log("finished id="..id.." team="..team.." unit="..UnitDefs[def].name.." cost="..UnitDefs[def].metalCost)
        if cfg.observe_factory_assist and tracked[id].parent then
            log("construction_completed unit="..tracked[id].parent.." target="..id.." team="..team.." def="..UnitDefs[def].name)
        end
        if cfg.front_arrival and team==0 and tracked[id].child and (UnitDefs[def].extractsMetal or 0)>0 then
            frontMexes=frontMexes+1;log("front_mexes="..frontMexes)
        end
    end
end
function widget:GameFrame(f)
    local survival=cfg.commander_survival_fixture
    if survival and f%15==0 then
        for id,u in pairs(tracked) do if survivalTarget(u.def,u.team) then
            local hp,maxhp=Spring.GetUnitHealth(id)
            if hp and hp<maxhp then survivalHold(id,f) end
        end end
        local deadline=survival.until_seconds and survival.until_seconds*30 or survivalReleaseFrame
        if deadline and f>=deadline and not survival.released then
            survival.released=true;log("survival_fixture_released")
        end
    end
    -- SET_TARGET can be consumed by a synced gadget before UnitCommand is
    -- emitted. Correctness fixtures observe preference changes every frame;
    -- ordinary one-second velocity samples cannot identify selection time.
    if cfg.defensive_priority_observation then
        local commanders={}
        if cfg.commander_selection_range_audit then
            for id,u in pairs(tracked) do
                local d=UnitDefs[u.def]
                if u.team~=0 and d and d.customParams and d.customParams.iscommander then commanders[#commanders+1]=id end
            end
        end
        for id,u in pairs(tracked) do if u.team==0 and caseUnits[UnitDefs[u.def].name] then
            if cfg.commander_selection_range_audit then
                local previous=priorCommanderReach[id] or {};priorCommanderReach[id]=previous
                for _,commander in ipairs(commanders) do
                    local reachable=false
                    for weapon in ipairs(UnitDefs[u.def].weapons or {}) do
                        if Spring.GetUnitWeaponTestRange(id,weapon,commander) then reachable=true end
                    end
                    if previous[commander]~=reachable then
                        log(string.format("defensive_reach id=%d target=%d inrange=%d",id,commander,reachable and 1 or 0))
                        previous[commander]=reachable
                    end
                end
            end
            local target=Spring.GetUnitRulesParam(id,"unitTargetID") or -1
            if target>=0 and priorPreferred[id]~=target then
                local td=UnitDefs[Spring.GetUnitDefID(target) or -1]
                if td and td.customParams and td.customParams.iscommander then
                    local inRange=false
                    for weapon in ipairs(UnitDefs[u.def].weapons or {}) do
                        if Spring.GetUnitWeaponTestRange(id,weapon,target) then inRange=true end
                    end
                    log(string.format("defensive_priority id=%d target=%d inrange=%d source=first-observation",id,target,inRange and 1 or 0))
                end
            end
            priorPreferred[id]=target
        end end
    end
    -- Correctness-only guard observation. Ask the engine's weapon geometry,
    -- independently of the AI's hazard predicate. Never enabled in cost runs.
    if cfg.heavy_guard_observation and f%30==0 and ((f>=300*30 and f<=380*30)
        or (cfg.heavy_guard_return_seconds and f>=cfg.heavy_guard_return_seconds*30
            and f<=(cfg.heavy_guard_return_seconds+60)*30)) then
        local units,covered=0,0
        for id,u in pairs(tracked) do
            local d=UnitDefs[u.def]
            if u.team==0 and d.name=="armstump" then
                local x,y,z=Spring.GetUnitPosition(id)
                if x then
                    units=units+1
                    local inside=false
                    for enemy,e in pairs(tracked) do
                        if e.team~=0 and UnitDefs[e.def].name=="armanni" and Spring.GetUnitPosition(enemy) then
                            for weapon in ipairs(UnitDefs[e.def].weapons or {}) do
                                local inRange=Spring.GetUnitWeaponTestRange(enemy,weapon,x,y,z)
                                if inRange==nil then log("ERROR heavy_guard_range_unavailable") end
                                inside=inside or inRange
                            end
                        end
                    end
                    if inside then covered=covered+1 end
                end
            end
        end
        log("heavy_guard units="..units.." in_range="..covered)
    end
    if cfg.placement_fixture=="gantry-corridor" and not cfg.gantryTransitSeen and f%30==0 then
        for id,u in pairs(tracked) do
            if u.team==0 and UnitDefs[u.def].name=="armthor" then
                local x,_,z=Spring.GetUnitPosition(id)
                if x and math.abs(x-4000)<150 and z>=3952 then
                    cfg.gantryTransitSeen=true
                    log("gantry_t3_arrived unit="..id)
                end
            end
        end
    end
    if cfg.expansion_mex_observation and f%90==0 then
        local sx,sz=cfg.starts[1][1],cfg.starts[1][2]
        local done=0
        if f%900==0 then
            local _,_,_,income=Spring.GetTeamResources(0,"metal")
            log("expansion_income="..tostring(income))
        end
        for _,id in ipairs(Spring.GetTeamUnits(0) or {}) do
            local d=UnitDefs[Spring.GetUnitDefID(id)]
            local x,_,z=Spring.GetUnitPosition(id)
            local _,_,_,_,built=Spring.GetUnitHealth(id)
            if d and (d.extractsMetal or 0)>0 and x and built==1 and (x-sx)^2+(z-sz)^2>900^2 then
                for _,tid in ipairs(Spring.GetUnitsInCylinder(x,z,320,0) or {}) do
                    local td=UnitDefs[Spring.GetUnitDefID(tid)]
                    local _,_,_,_,tb=Spring.GetUnitHealth(tid)
                    if td and td.name=="armllt" and tb==1 then
                        done=done+1
                        if tracked[tid] and tracked[tid].parent then
                            log("expansion_llt_finished turret="..tid.." builder="..tracked[tid].parent)
                        end
                        break
                    end
                end
            end
        end
        if done>0 then log("expansion_covered="..done) end
    end
    -- Explicit supplied health fixture, never enabled in natural games. Verify
    -- the synced developer action took effect before accepting movement proof.
    if cfg.commander_health_fixture and f%3==0 then
        local fixture=cfg.commander_health_fixture
        for id,u in pairs(tracked) do
            if u.team==0 and UnitDefs[u.def].name==cfg.unit then
                local x,_,z=Spring.GetUnitPosition(id)
                local hp,maxhp=Spring.GetUnitHealth(id)
                if fixture.visible_until and f>=fixture.visible_from*30 and f<fixture.visible_until*30 then
                    if Spring.GetUnitIsCloaked(id) or Spring.GetUnitRulesParam(id,"wantcloak")==1 then
                        log("ERROR bait_cloaked unit="..id)
                    elseif not fixture.visibleObserved then
                        fixture.visibleObserved=true;log("bait_visible unit="..id)
                    end
                end
                if fixture.sent and not fixture.applied and hp and maxhp
                    and math.abs(hp/maxhp-fixture.percent/100)<.01 then
                    fixture.applied=true
                    log("health_fixture_applied unit="..id.." percent="..fixture.percent)
                end
                if fixture.applied and fixture.hold_seconds and hp and maxhp then
                    if f<(fixture.after_seconds+fixture.hold_seconds)*30
                        and f>=(fixture.lastHealthSet or 0)+150 then
                        fixture.lastHealthSet=f
                        Spring.SendLuaRulesMsg("$dev$:sethealth "..id..":"..fixture.percent)
                    end
                    local command=Spring.GetUnitCurrentCommand(id)
                    if not fixture.buildObserved and hp/maxhp>=.4 and hp/maxhp<.8
                        and command and command<0 then
                        fixture.buildObserved=true
                        log("health_fixture_building_below_recovery unit="..id)
                    end
                end
                local ready=not fixture.wait_cloaked or Spring.GetUnitIsCloaked(id)
                if ready and fixture.enemy_range then
                    ready=false
                    for enemy,e in pairs(tracked) do
                        if e.team==1 and UnitDefs[e.def].name==fixture.enemy_unit then
                            local ex,_,ez=Spring.GetUnitPosition(enemy)
                            if ex and (x-ex)^2+(z-ez)^2<=fixture.enemy_range^2 then ready=true end
                        end
                    end
                end
                if not fixture.sent and ready and f>=fixture.after_seconds*30 then
                    fixture.sent=true;fixture.x=x;fixture.z=z;fixture.lastHealthSet=f
                    if fixture.wait_cloaked then log("health_fixture_actual_cloak") end
                    Spring.SendLuaRulesMsg("$dev$:sethealth "..id..":"..fixture.percent)
                elseif fixture.sent and hp and maxhp and hp/maxhp<(fixture.retreat_percent or 40)/100 then
                    if not fixture.observed then
                        fixture.observed=true;log("health_fixture_below_"..(fixture.retreat_percent or 40).." unit="..id)
                        local jammer=false
                        for _,ally in ipairs(Spring.GetTeamUnits(0) or {}) do
                            local d=UnitDefs[Spring.GetUnitDefID(ally)]
                            local ax,_,az=Spring.GetUnitPosition(ally)
                            local _,_,_,_,built=Spring.GetUnitHealth(ally)
                            if d and (d.radarDistanceJam or 0)>0 and (built or 0)>=1
                                and Spring.GetUnitIsActive(ally) and (x-ax)^2+(z-az)^2<d.radarDistanceJam^2 then jammer=true end
                        end
                        if jammer then log("health_fixture_inside_active_jammer") end
                    end
                    if not fixture.moved and (x-fixture.x)^2+(z-fixture.z)^2>128^2 then
                        fixture.moved=true;log("health_fixture_withdrew unit="..id)
                    end
                end
            end
        end
    end
    if f==150 then
        if not cfg.natural then Spring.SendCommands("cheat 1") end
        log("ready")
        -- Optional terrain probe for fixture design: ground height sampled
        -- along each segment {x0,z0,x1,z1,steps}; negative is under water.
        for _,p in ipairs(cfg.height_probe or {}) do
            local parts={}
            for i=0,p[5] do
                local x=p[1]+(p[3]-p[1])*i/p[5];local z=p[2]+(p[4]-p[2])*i/p[5]
                parts[#parts+1]=math.floor(x)..","..math.floor(z)..":"..math.floor(Spring.GetGroundHeight(x,z))
            end
            log("height_probe "..table.concat(parts," "))
        end
    end
    if f<300 then return end
    if f==300 and cfg.commander_initial then
        for _,id in ipairs(Spring.GetAllUnits()) do
            local def=Spring.GetUnitDefID(id)
            if UnitDefs[def].customParams and UnitDefs[def].customParams.iscommander then
                local x,_,z=Spring.GetUnitPosition(id)
                local team=Spring.GetUnitTeam(id)
                tracked[id]={team=team,def=def}
                log("spawn id="..id.." team="..team.." unit="..UnitDefs[def].name.." x="..math.floor(x).." z="..math.floor(z))
            end
        end
    end
    if cfg.rush_loss_steps then
        if not cfg.original_front and f>=cfg.rush_capture_seconds*30 then
            cfg.original_front={}
            for id,u in pairs(tracked) do
                if u.team==0 and UnitDefs[u.def].name==(cfg.rush_front_unit or "corthud") then cfg.original_front[#cfg.original_front+1]=id end
            end
            table.sort(cfg.original_front)
            log("rush_original count="..#cfg.original_front)
        end
        for _,step in ipairs(cfg.rush_loss_steps) do
            if not step.done and f>=step.seconds*30 then
                step.done=true
                local live={}
                for _,id in ipairs(cfg.original_front or {}) do if tracked[id] then live[#live+1]=id end end
                local remove={}
                for i=step.remaining+1,#live do remove[#remove+1]=live[i] end
                Spring.SelectUnitArray(remove,false); Spring.SendCommands("destroy"); Spring.SelectUnitArray({},false)
                log("rush_loss_step remaining="..step.remaining.." removed="..#remove)
            end
        end
    end
    -- Correctness observer only, O(supplied factories) per frame. Distinguish
    -- an empty engine build queue from physical launch/collision/energy time.
    -- Never issue orders or infer network/FPS gains from these counters.
    if cfg.factory_throughput and f>=90*30 then
        local metal=Spring.GetTeamResources(0,"metal") or 0
        local energy=Spring.GetTeamResources(0,"energy") or 0
        for id in pairs(factoryIds) do
                local s=factorySamples[id] or {samples=0,empty=0,building=0,fundedEmpty=0}
                factorySamples[id]=s;s.samples=s.samples+1
                local commands=Spring.GetFactoryCommands(id,-1) or {}
                local builds=0;for _,c in ipairs(commands) do if c.id<0 then builds=builds+1 end end
                if builds==0 then s.empty=s.empty+1;if metal>0 and energy>200 then s.fundedEmpty=s.fundedEmpty+1 end end
                if Spring.GetUnitIsBuilding(id) then s.building=s.building+1 end
                if f%900==0 then
                    log("throughput id="..id.." samples="..s.samples.." empty="..s.empty.." fundedEmpty="..s.fundedEmpty.." building="..s.building.." metal="..math.floor(metal).." energy="..math.floor(energy))
                end
        end
    end
    -- Explicit group lifecycle waves. Select only this fixture's named team
    -- units, including replacements; never enabled by natural/performance runs.
    for index,event in ipairs(cfg.group_loss_steps or {}) do
        if not event.done and f>=event.seconds*30 then
            event.done=true
            local names,ids={},{}
            for _,name in ipairs(event.units) do names[name]=true end
            for _,id in ipairs(Spring.GetTeamUnits(event.team or 0) or {}) do
                local def=UnitDefs[Spring.GetUnitDefID(id)]
                if def and names[def.name] then ids[#ids+1]=id end
            end
            table.sort(ids)
            Spring.SelectUnitArray(ids,false);Spring.SendCommands("destroy");Spring.SelectUnitArray({},false)
            log("group_loss step="..index.." count="..#ids)
        end
    end
    -- Optional lifecycle fixture: remove an entire screen after pairing. This
    -- is explicit supplied-force intervention, never enabled in natural games.
    if not cfg.fixture_units_removed and (cfg.created_removal_pending
        or (cfg.remove_units_after_seconds and f>=cfg.remove_units_after_seconds*30)) then
        cfg.fixture_units_removed=true
        local ids={}
        for id,u in pairs(tracked) do
            if u.team==(cfg.remove_unit_team or 0) and UnitDefs[u.def].name==cfg.remove_unit_name then
                local x,_,z=Spring.GetUnitPosition(id)
                local p=cfg.remove_unit_position
                if not p or (x-p[1])^2+(z-p[2])^2<100^2 then ids[#ids+1]=id end
            end
        end
        Spring.SelectUnitArray(ids,false);Spring.SendCommands("destroy");Spring.SelectUnitArray({},false)
        log("fixture_units_removed unit="..cfg.remove_unit_name.." count="..#ids)
    end
    -- Declared fixture: damage a noncombat ally, then let only the held
    -- commander provide repair. Synced health must be observed before PASS.
    if cfg.stationary_assist_fixture and not cfg.stationary_assist_fixture.construction and f%3==0 and f>=25*30 then
        local spec=cfg.stationary_assist_fixture
        for id,u in pairs(tracked) do
            if u.team==0 and UnitDefs[u.def].name==spec.target_unit then
                local hp,maxhp=Spring.GetUnitHealth(id)
                if not spec.sent then
                    spec.sent=true
                    Spring.SendLuaRulesMsg("$dev$:sethealth "..id..":40")
                elseif not spec.applied and hp and maxhp and hp/maxhp<.5 then
                    spec.applied=true;log("stationary_assist_damage_applied target="..id)
                end
            end
        end
    end
    -- Read-only repair evidence: health gain while command 40 holds a fixed
    -- builder position. Fixture only, never enabled by production AI data.
    if cfg.repair_observation and f%3==0 then
        cfg.repair_samples=cfg.repair_samples or {}
        for id,u in pairs(tracked) do
            if u.team==0 and UnitDefs[u.def].customParams and UnitDefs[u.def].customParams.iscommander then
                local commands=Spring.GetUnitCommands(id,1) or {}
                local c=commands[1]
                local prior=cfg.repair_samples[id]
                if c and c.id==40 and c.params and #c.params==5 and cfg.repair_observation then
                    local x,_,z=Spring.GetUnitPosition(id)
                    local hp=Spring.GetUnitHealth(c.params[1])
                    local _,_,_,_,progress=Spring.GetUnitHealth(c.params[1])
                    if prior and prior.target==c.params[1] then
                        if (x-prior.x)^2+(z-prior.z)^2>64 then log("ERROR stationary_repair_moved unit="..id) end
                        if hp and hp>prior.hp+20+(f-prior.frame)/3 and not prior.healed then
                            prior.healed=true;log("stationary_repair_healed unit="..id.." target="..prior.target)
                            if progress and progress<1 then log("stationary_construction_assisted unit="..id.." target="..prior.target) end
                        end
                    elseif hp then cfg.repair_samples[id]={x=x,z=z,hp=hp,frame=f,target=c.params[1]} end
                else cfg.repair_samples[id]=nil end
            end
        end
    end
    if cfg.energy_retreat_observation and f%3==0 then
        for id,u in pairs(tracked) do
            if u.team==0 and UnitDefs[u.def].name=="armjamt" and f>=690 and f<750
                and Spring.GetUnitIsActive(id) and not cfg.jam_observed then
                cfg.jam_observed=true;log("energy_retreat_jammer_active")
            end
            if u.team==0 and UnitDefs[u.def].name==cfg.unit and f>=2700 then
                local x,_,z=Spring.GetUnitPosition(id)
                local prior=cfg.energy_recovery_sample
                if not prior then cfg.energy_recovery_sample={x=x,z=z,frame=f}
                elseif not cfg.energy_recovery_checked and f>=prior.frame+300 then
                    cfg.energy_recovery_checked=true
                    local start=cfg.starts[1]
                    if (x-prior.x)^2+(z-prior.z)^2<=32^2
                        and (x-start[1])^2+(z-start[2])^2<900^2 then
                        log("energy_recovery_stationary")
                    else log("ERROR energy_recovery_wandering") end
                end
            end
            if u.team==0 and UnitDefs[u.def].name==cfg.unit and not cfg.withdrawal_observed then
                local x,_,z=Spring.GetUnitPosition(id)
                local start=cfg.starts[1]
                if f>=690 and (x-start[1])^2+(z-start[2])^2>256^2 then
                    cfg.withdrawal_observed=true;log("energy_retreat_moved unit="..id)
                end
            end
        end
    end
    if cfg.drop_energy_after_seconds and not cfg.energy_dropped and f>=cfg.drop_energy_after_seconds*30 then
        cfg.energy_dropped=true
        local ids={}
        for id,u in pairs(tracked) do
            if u.team==0 and (UnitDefs[u.def].name=="armafus" or UnitDefs[u.def].name=="armmmkr") then ids[#ids+1]=id end
        end
        Spring.SelectUnitArray(ids,false);Spring.SendCommands("destroy");Spring.SelectUnitArray({},false)
        log("fixture_energy_removed count="..#ids)
    end
    for _,g in ipairs(cfg.groups) do
        if not g.queued and f>=(g.after_seconds or 10)*30 then
            g.queued=true
            for i=1,(anchorGroup(g) and g.count or 0) do
                local columns=g.columns or 4;local spacing=g.spacing or 120
                local dx,dz=((i-1)%columns)*spacing,math.floor((i-1)/columns)*spacing
                -- Optional rigid fixture rotation preserves relative geometry
                -- when its attack axis is moved inside a non-square map.
                if g.rotate_grid_clockwise then dx,dz=dz,-dx end
                local x=g.position[1]+dx
                local z=g.position[2]+dz
                local px,y,pz=site(g,x,z)
                if px then queue[#queue+1]={g=g,x=px,y=y,z=pz} end
            end
        end
    end
    -- Opt-in population fixtures submit a whole wave together. Register every
    -- request before sending; asynchronous UnitCreated callbacks consume only
    -- matching given units. Other fixtures retain their single-spawn ordering.
    if cfg.batch_spawn and #queue>0 and batchCount==0 then
        local commands={}
        for _,p in ipairs(queue) do
            local key=p.g.team..":"..p.g.unit
            batchPending[key]=batchPending[key] or {}
            table.insert(batchPending[key],p);batchCount=batchCount+1
            commands[#commands+1]=string.format("give 1 %s %d @%d,%d,%d",p.g.unit,p.g.team,p.x,p.y,p.z)
        end
        queue={};batchFrame=f
        Spring.SendCommands(commands)
    elseif not cfg.batch_spawn and f%3==0 and not pending and #queue>0 then
        pending=table.remove(queue,1);pending.sent=f
        Spring.SendCommands(string.format("give 1 %s %d @%d,%d,%d",pending.g.unit,pending.g.team,pending.x,pending.y,pending.z))
    end
    if pending and f-pending.sent>300 then log("ERROR spawn_timeout="..pending.g.unit);pending=nil end
    if batchCount>0 and f-batchFrame>300 then
        log("ERROR batch_spawn_timeout remaining="..batchCount)
        batchPending={};batchCount=0
    end
    if not fixtureReady and not pending and batchCount==0 and #queue==0 then
        local ready=true
        for _,g in ipairs(cfg.groups) do if not g.queued then ready=false;break end end
        if ready then
            fixtureReady=true
            local supplied=0;for _,g in ipairs(cfg.groups) do supplied=supplied+g.count end
            log("fixture_ready supplied="..supplied)
        end
    end
    -- A fixture opts in explicitly. All waves must have been submitted before
    -- completion; the Python watcher owns the post-event survival interval.
    if not completed and (cfg.completion_targets or cfg.completion_after_seconds) and f%30==0 then
        local ready = not pending and batchCount==0 and #queue==0
        for _,g in ipairs(cfg.groups) do if not g.queued then ready=false end end
        if cfg.completion_after_seconds then ready=ready and f>=cfg.completion_after_seconds*30 end
        for _,name in ipairs(cfg.completion_targets or {}) do
            for _,u in pairs(tracked) do
                if u.team==(cfg.enemy_team or 1) and UnitDefs[u.def].name==name then ready=false end
            end
        end
        if ready then completed=true;log("scenario_complete") end
    end
    if f%observationFrames==0 then
        for id,u in pairs(tracked) do
            local d=UnitDefs[u.def]
            if u.team==1 and not seen[id] then
                local visibility=Spring.GetUnitLosState(id,0,false)
                if visibility and (visibility.los or visibility.radar) then seen[id]=f;log("detected id="..id.." unit="..d.name) end
            end
            if cfg.trace_spam and u.team==0 and d.isFactory then
                local states=Spring.GetUnitStates(id) or {}
                local commands=Spring.GetFactoryCommands(id,-1) or {}
                local builds=0
                for _,c in ipairs(commands) do if c.id<0 then builds=builds+1 end end
                log("factory id="..id.." unit="..d.name.." repeat="..tostring(states["repeat"] or false).." builds="..builds.." building="..tostring(Spring.GetUnitIsBuilding(id) or -1))
            end
            if (u.team==0 or (cfg.commander_all_teams and d.customParams and d.customParams.iscommander)) and d.canMove and (not u.child or cfg.observe_children) then
                if cfg.commander_observation and d.customParams and d.customParams.iscommander then
                    if cfg.commander_all_teams and not combatInputs[u.team] and Spring.GetUnitNearestEnemy(id,1000,false) then
                        combatInputs[u.team]=true;combatInputCount=combatInputCount+1
                        log("commander_combat_inputs="..combatInputCount.." team="..u.team)
                    end
                    local x,y,z=Spring.GetUnitPosition(id)
                    if cfg.front_arrival and not frontArrived and x then
                        local goal=cfg.front_arrival
                        if (x-goal[1])^2+(z-goal[2])^2<=goal[3]^2 then
                            frontArrived=true;log("front_arrived id="..id)
                        end
                    end
                    local hp=Spring.GetUnitHealth(id)
                    local state=Spring.GetUnitStates(id) or {}
                    if cfg.jam_state_observation then jamObserve(id,f) end
                    if cfg.commander_geometry then log("commander_geometry id="..id.." y="..tostring(y).." ground="..Spring.GetGroundHeight(x,z).." radius="..Spring.GetUnitRadius(id)) end
                    log("commander id="..id.." x="..math.floor(x).." z="..math.floor(z).." hp="..math.floor(hp or 0)
                        .." cloaked="..tostring(Spring.GetUnitIsCloaked(id)).." fire="..tostring(state.firestate))
                    -- Legacy Comet opening fixture: its nano arrives at 45 s
                    -- and its north-facing front is z=4350. Coverage fixtures
                    -- have explicit starts/nano schedules and their own probes.
                    if cfg.commander_front_work and not cfg.coverage_probe and f<45*30 and z>4350 then
                        log("ERROR commander_left_before_nano id="..id)
                    end
                end
                for index,w in ipairs(d.weapons or {}) do
                    local reload=Spring.GetUnitWeaponState(id,index,"reloadFrame")
                    local key=id..":"..index
                    if reload and lastReload[key] and reload>lastReload[key] and reload>f then
                        if cfg.commander_all_teams and d.customParams and d.customParams.iscommander
                            and WeaponDefs[w.weaponDef].type=="DGun" and not commanderShooters[u.team] then
                            commanderShooters[u.team]=true;commanderShooterCount=commanderShooterCount+1
                            log("commander_shooters="..commanderShooterCount.." team="..u.team)
                        end
                        if cfg.jam_state_observation and d.customParams and d.customParams.iscommander
                            and WeaponDefs[w.weaponDef].type=="DGun" then
                            local nominal,engine,x,z=jamProbe(id)
                            if nominal~=nil then
                                log(string.format("jam_state id=%d event=shot nominal=%d engine=%d x=%d z=%d",id,nominal and 1 or 0,engine and 1 or 0,x,z))
                            end
                        end
                        local kind,_,target=Spring.GetUnitWeaponTarget(id,index)
                        local distance=-1
                        if kind==1 and target then
                            local x,_,z=Spring.GetUnitPosition(id);local tx,_,tz=Spring.GetUnitPosition(target)
                            if tx then distance=math.floor(math.sqrt((x-tx)^2+(z-tz)^2)) end
                        end
                        log("shot id="..id.." unit="..d.name.." weapon="..index.." target="..tostring(kind==1 and target or -1).." distance="..distance.." intent="..tostring(Spring.GetUnitRulesParam(id,"unitTargetID") or -1)
                            .." weaponName="..tostring(WeaponDefs[w.weaponDef].name or "unknown"))
                        if cfg.shot_census and caseUnits[d.name] and kind==1 and target then
                            local targetDef=Spring.GetUnitDefID(target)
                            if targetDef then
                                local scout=isScout(targetDef)
                                if scout then shotTally.scouts=shotTally.scouts+1 else shotTally.other=shotTally.other+1 end
                                log("shot_census unit="..id.." shooter="..d.name.." target="..UnitDefs[targetDef].name.." category="..(scout and "GROUNDSCOUT" or "other"))
                            end
                        end
                    end
                    lastReload[key]=reload
                end
                if f%(cfg.defensive_motion_observation and 15 or cfg.formation_observation and 30 or 150)==0 then
                    local x,_,z=Spring.GetUnitPosition(id)
                    local health=Spring.GetUnitHealth(id)
                    local host=Spring.GetUnitRulesParam(id,"carrier_host_unit_id") or -1
                    if cfg.defensive_motion_observation and caseUnits[d.name] then
                        local vx,_,vz=Spring.GetUnitVelocity(id)
                        local speed=math.sqrt((vx or 0)^2+(vz or 0)^2)*30
                        local preferred=Spring.GetUnitRulesParam(id,"unitTargetID") or -1
                        local pd=preferred>=0 and UnitDefs[Spring.GetUnitDefID(preferred)] or nil
                        local commander=pd and pd.customParams and pd.customParams.iscommander
                        local inRange=false
                        if commander then
                            for weapon in ipairs(d.weapons or {}) do
                                if Spring.GetUnitWeaponTestRange(id,weapon,preferred) then inRange=true end
                            end
                        end
                        local states=Spring.GetUnitStates(id) or {}
                        local queuedMoves=0
                        local motionQueue=Spring.GetUnitCommands(id,2) or {}
                        for _,command in ipairs(motionQueue) do
                            if command.id==CMD.MOVE then queuedMoves=queuedMoves+1 end
                        end
                        local first,next=motionQueue[1],motionQueue[2]
                        log(string.format("defensive_motion id=%d speed=%.2f max=%.2f command=%d fire=%d preferred=%d commander=%d inrange=%d exposed=%d queued_moves=%d firstx=%.1f firstz=%.1f nextx=%.1f nextz=%.1f",
                            id,speed,d.speed or 0,Spring.GetUnitCurrentCommand(id) or -1,states.firestate or -1,preferred,commander and 1 or 0,inRange and 1 or 0,motionExposed(id,u.team),queuedMoves,
                            first and first.id==CMD.MOVE and first.params[1] or -1,first and first.id==CMD.MOVE and first.params[3] or -1,
                            next and next.id==CMD.MOVE and next.params[1] or -1,next and next.id==CMD.MOVE and next.params[3] or -1))
                    end
                    log("unit id="..id.." unit="..d.name.." x="..math.floor(x).." z="..math.floor(z).." hp="..math.floor(health).." cloak="..tostring(Spring.GetUnitIsCloaked(id) or false).." target="..tostring(Spring.GetUnitRulesParam(id,"unitTargetID") or -1).." command="..tostring(Spring.GetUnitCurrentCommand(id) or -1).." host="..host)
                    if cfg.trace_spam and u.parent then
                        local commands=Spring.GetUnitCommands(id,-1) or {}
                        local last=commands[#commands]
                        log("lane id="..id.." parent="..u.parent.." count="..#commands.." endcmd="..tostring(last and last.id or -1).." endx="..tostring(last and last.params[1] or -1).." endz="..tostring(last and last.params[3] or -1))
                    end
                end
            end
        end
    end
    if cfg.commander_defense_observation and f%150==0 then
        local name=cfg.commander_defense_observation
        local count,stock,queued,power=0,0,0,0
        for _,id in ipairs(Spring.GetTeamUnits(0) or {}) do
            local def=UnitDefs[Spring.GetUnitDefID(id)]
            local _,_,_,_,progress=Spring.GetUnitHealth(id)
            if def and def.name==name and (progress or 0)>=1 then
                count=count+1
                local loaded,pending=Spring.GetUnitStockpile(id)
                stock=stock+(loaded or 0);queued=queued+(pending or 0)
                local enabled,charge=Spring.GetUnitShieldState(id)
                if enabled then power=power+(charge or 0) end
            end
        end
        log(string.format("defense_ready def=%s count=%d stock=%d queued=%d power=%d",name,count,stock,queued,power))
    end
    -- D-372 supplied correctness census: count finished forward structures,
    -- not task offers. This observer never orders units or changes AI policy.
    if cfg.commander_group_observation and f%150==0 then
        local counts={nano=0,defence=0,radar=0,jammer=0}
        local sites={nano={},radar={},jammer={}}
        local names=cfg.commander_group_observation
        local start=cfg.starts[1]
        for _,id in ipairs(Spring.GetTeamUnits(0) or {}) do
            local def=UnitDefs[Spring.GetUnitDefID(id)]
            local x,_,z=Spring.GetUnitPosition(id)
            local _,_,_,_,progress=Spring.GetUnitHealth(id)
            if def and x and (progress or 0)>=1 and (x-start[1])^2+(z-start[2])^2>600^2 then
                for kind,name in pairs(names) do
                    if def.name==name then
                        counts[kind]=counts[kind]+1
                        if cfg.commander_radar_package_check and not cfg.radar_package_observed and sites[kind] then
                            sites[kind][#sites[kind]+1]={id=id,x=x,z=z,range=def.buildDistance or def.builddistance or 0}
                        end
                    end
                end
            end
        end
        log(string.format("commander_group_finished nano=%d defence=%d radar=%d jammer=%d",counts.nano,counts.defence,counts.radar,counts.jammer))
        -- A reused radar is valid: prove a finished OWN nano reaches it and
        -- an active finished jammer occupies its local package. Fixture-only
        -- O(R*(N+J)); reuse this census and stop after the first witnessed pair.
        if cfg.commander_radar_package_check and not cfg.radar_package_observed then
            for _,radar in ipairs(sites.radar) do
                local power,jamming
                for _,nano in ipairs(sites.nano) do
                    if (radar.x-nano.x)^2+(radar.z-nano.z)^2<=nano.range^2 then power=nano.id;break end
                end
                for _,jammer in ipairs(sites.jammer) do
                    if Spring.GetUnitIsActive(jammer.id) and (radar.x-jammer.x)^2+(radar.z-jammer.z)^2<=160^2 then jamming=jammer.id;break end
                end
                if power and jamming then
                    cfg.radar_package_observed=true
                    log("commander_group_radar_package radar="..radar.id.." nano="..power.." jammer="..jamming)
                    break
                end
            end
        end
        if cfg.jammer_overlap_observation and not cfg.jammer_overlap_observed then
            for _,radar in ipairs(Spring.GetTeamUnits(0) or {}) do
                local d=UnitDefs[Spring.GetUnitDefID(radar)]
                if d and d.name==names.radar then
                    local x,_,z=Spring.GetUnitPosition(radar)
                    for _,ally in ipairs(Spring.GetTeamUnits(cfg.jammer_overlap_observation.ally_team) or {}) do
                        local jam=UnitDefs[Spring.GetUnitDefID(ally)]
                        local ax,_,az=Spring.GetUnitPosition(ally)
                        local radius=jam and (jam.jammerRadius or 0) or 0
                        if radius>260 and Spring.GetUnitIsActive(ally) and (x-ax)^2+(z-az)^2<(radius-260)^2 then
                            cfg.jammer_overlap_observed=true;log("commander_group_allied_radar_coverage")
                        end
                    end
                end
            end
        end
    end
    -- D-375 opt-in correctness check of real frame positions, not task offers.
    -- Small supplied arenas only: O(T^2) for the observed forward turrets.
    if cfg.front_spacing_observation and f%150==0 then
        local names={armllt=true,corllt=true,leglht=true,armbeamer=true,corhllt=true,legmg=true}
        local turrets={}
        local start=cfg.starts[1]
        for _,id in ipairs(Spring.GetTeamUnits(0) or {}) do
            local def=UnitDefs[Spring.GetUnitDefID(id)]
            local x,_,z=Spring.GetUnitPosition(id)
            if def and names[def.name] and x and (x-start[1])^2+(z-start[2])^2>600^2 then
                local range=0
                for _,weapon in ipairs(def.weapons or {}) do
                    range=math.max(range,WeaponDefs[weapon.weaponDef].range or 0)
                end
                for _,other in ipairs(turrets) do
                    local minimum=.5*math.max(range,other.range)
                    if (x-other.x)^2+(z-other.z)^2<(minimum-.1)^2 then
                        log(string.format("front_spacing_violation units=%d,%d required=%.1f",id,other.id,minimum))
                    end
                end
                turrets[#turrets+1]={id=id,x=x,z=z,range=range}
            end
        end
        log(string.format("front_spacing_observed turrets=%d",#turrets))
    end
    -- Optional retirement regression: require an actual commander GUARD on a
    -- factory before accepting departure. Stop querying after the observation.
    if cfg.observe_factory_assist and not cfg.factory_assist_observed and f%30==0 then
        for id,u in pairs(tracked) do
            if u.team==0 and not u.child and UnitDefs[u.def].name==cfg.unit then
                local queue=Spring.GetUnitCommands(id,1) or {}
                local command=queue[1]
                local target=command and command.params and command.params[1]
                local definition=target and UnitDefs[Spring.GetUnitDefID(target)]
                if command and command.id==CMD.GUARD and definition and definition.isFactory then
                    cfg.factory_assist_observed=true
                    log("factory_assist unit="..id.." target="..target)
                end
            end
        end
    end
    if f%300==0 then
        if cfg.trace_spam then
            local m,ms,mp,mi,me=Spring.GetTeamResources(0,"metal")
            local e,es,ep,ei,ee=Spring.GetTeamResources(0,"energy")
            log(string.format("economy metal=%.1f storage=%.1f income=%.1f expense=%.1f energy=%.1f eincome=%.1f eexpense=%.1f",m,ms,mi,me,e,ei,ee))
        end
        for team,c in pairs(orders) do log("orders team="..team.." total="..c.all.." nonlua="..c.nonlua.." lua="..c.lua) end
        if cfg.shot_census then log("shots scouts="..shotTally.scouts.." other="..shotTally.other) end
        if cfg.kill_census then log("kill_census econ="..killTally.econ.." armed="..killTally.armed.." losses="..killTally.losses.." static_losses="..killTally.static_losses) end
        if cfg.command_breakdown then
            for cmd,count in pairs(commandTypes) do log("command_type command="..cmd.." count="..count) end
            for key,count in pairs(unitCommands) do log("unit_command key="..key.." count="..count) end
        end
        log("render fps="..Spring.GetFPS())
    end
    -- D-295/D-296 progress observers, O(tracked) every 2/5 s.
    if cfg.centroid_distance and f%60==0 then
        local cx,cz,n=0,0,0
        for id,u in pairs(tracked) do
            if u.team==1 and not u.child then
                local x,_,z=Spring.GetUnitPosition(id)
                if x and (UnitDefs[u.def].speed or 0)>0 then cx,cz,n=cx+x,cz+z,n+1 end
            end
        end
        if n>0 then
            cx,cz=cx/n,cz/n
            local sum,m=0,0
            for id,u in pairs(tracked) do
                if u.team==0 and caseUnits[UnitDefs[u.def].name] then
                    local x,_,z=Spring.GetUnitPosition(id)
                    if x then sum,m=sum+math.sqrt((x-cx)^2+(z-cz)^2),m+1 end
                end
            end
            if m>0 then log("centroid_distance mean="..math.floor(sum/m).." units="..m.." enemies="..n) end
        end
    end
    if cfg.depth_units and f%150==0 then
        local best,alive=-1,0
        for id,u in pairs(tracked) do
            if u.team==0 and caseUnits[UnitDefs[u.def].name] then
                local _,_,z=Spring.GetUnitPosition(id)
                if z then alive=alive+1;best=math.max(best,math.floor(z)) end
            end
        end
        log("scout_depth max_z="..best.." alive="..alive)
    end
    if not cfg.headless then
        for _,second in ipairs(cfg.photos or {45,120,210}) do
            if f>=second*30 and not photos[second] and not camera then
                photos[second]=true
                local p=cfg.camera or {4000,5000,2600}
                Spring.SendCommands({"setmaxspeed 0.25","setminspeed 0.25","setmaxspeed 0.25"})
                local state={mode=1,px=p[1],py=math.max(0,Spring.GetGroundHeight(p[1],p[2])),pz=p[2],height=p[3],angle=cfg.camera_angle or .9}
                Spring.SetCameraState(state,0)
                local ids={};for id,u in pairs(tracked) do if u.team==0 and caseUnits[UnitDefs[u.def].name] then ids[#ids+1]=id end end
                Spring.SelectUnitArray(ids,false)
                camera={frame=f,draws=0,time=Spring.GetTimer(),state=state}
            end
        end
    end
end
function widget:DrawScreen()
    if not camera then return end
    Spring.SetCameraState(camera.state,0)
    camera.draws=camera.draws+1
    if camera.draws>6 and Spring.DiffTimers(Spring.GetTimer(),camera.time)>.5 then
        Spring.SendCommands("screenshot png")
        log("screenshot")
        Spring.SendCommands({"setmaxspeed "..cfg.speed,"setminspeed "..cfg.speed,"setmaxspeed "..cfg.speed})
        camera=nil
    end
end
function widget:Update()
    if camera and Spring.DiffTimers(Spring.GetTimer(),camera.time)>5 then
        log("screenshot timeout: restoring speed")
        Spring.SendCommands({"setmaxspeed "..cfg.speed,"setminspeed "..cfg.speed})
        camera=nil
    end
end
function widget:Shutdown()
    if camera then
        Spring.SendCommands({"setmaxspeed "..cfg.speed,"setminspeed "..cfg.speed})
        camera=nil
    end
    if damageHook and widgetHandler.UnitDamaged==damageHook then
        widgetHandler.UnitDamaged=priorDamage;widgetHandler:UpdateCallIn("UnitDamaged")
    end
end
