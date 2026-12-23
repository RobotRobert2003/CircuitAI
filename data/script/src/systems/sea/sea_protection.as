// SEA-only anti-nuke ownership. The home ship guards the real production yard;
// route tasks keep extra interceptors behind flagships. The native stockpile
// manager retains ammunition ownership.
namespace SeaProtection {
    class Ship {
        int id=-1, flagship=-1, guardTarget=-1, seen=-1;
        AIFloat3 goal;
        CRouteTask@ route;
        IUnitTask@ guard;
    }
    class AirEscort {
        int id=-1, flagship=-1, seen=-1;
        IUnitTask@ guard;
    }
    array<Ship@> ships;
    array<AirEscort@> airEscorts;
    array<int> flagships;
    dictionary index, airIndex;
    dictionary packageVip;
    int latestPackageFlagship=-1;
    int baseShip=-1, baseYard=-1;
    AIFloat3 baseHome(-1,0,-1);
    bool Handles(const CCircuitDef@ d) {
        if (d is null) return false;
        const string n=d.GetName();
        return n=="armantiship" || n=="corantiship" || n=="leganavyantinukecarrier";
    }
    bool Flagship(const CCircuitDef@ d) {
        const string n=d.GetName();
        return n=="armepoch" || n=="corblackhy"
            || n=="leganavyflagship" || n=="leganavyartyship";
    }
    int FlagshipCount() { return int(flagships.length()); }
    int JammerDemand() {
        return flagships.length()>0
            ? 1+Global::RoleSettings::Sea::FlagshipJammerEscort*int(flagships.length()) : 1;
    }
    int AADemand() {
        return AiMin(Global::RoleSettings::Sea::RR04MaximumAA,
            AiMax(0,Global::RoleSettings::Sea::FlagshipAAEscort*int(flagships.length())));
    }
    bool Available(CCircuitUnit@ u) {
        return u !is null && u.GetBuildProgress()>=1 && Handles(u.circuitDef)
            && (u.task is null || (u.task.GetType()!=int(Task::Type::PLAYER)
                && u.task.GetType()!=int(Task::Type::RETREAT) && !u.task.IsExternalControlled()));
    }
    int NewestFlagship() {
        int newest=-1;
        array<Id>@ owned=ai.GetOwnedUnitIds();
        for (uint i=0;i<owned.length();++i) {
            CCircuitUnit@ unit=ai.GetTeamUnit(owned[i]);
            if (unit !is null && unit.GetBuildProgress()>=1 && Flagship(unit.circuitDef)
                && unit.id>newest) newest=unit.id;
        }
        return newest;
    }
    void UnitAdded(CCircuitUnit@ unit) {
        if (unit is null) return;
        if (Flagship(unit.circuitDef)) {
            latestPackageFlagship=unit.id;
            return;
        }
        if (!Handles(unit.circuitDef) && !SeaOperations::FlagshipAA(unit.circuitDef)
            && !SeaOperations::Jammer(unit.circuitDef)) return;
        if (latestPackageFlagship<0) latestPackageFlagship=NewestFlagship();
        if (latestPackageFlagship<0) return;
        packageVip.set(""+unit.id,latestPackageFlagship);
        if (SeaOperations::Jammer(unit.circuitDef))
            SeaOperations::persistentEscortVips.set(""+unit.id,latestPackageFlagship);
    }
    void Removed(CCircuitUnit@ unit) {
        if (unit is null) return;
        packageVip.delete(""+unit.id);
        if (unit.id==latestPackageFlagship) latestPackageFlagship=NewestFlagship();
    }
    void Leave() {
        for (uint i=0;i<ships.length();++i) {
            if (ships[i].route !is null && !ships[i].route.IsDead()) ships[i].route.Abort();
            if (ships[i].guard !is null && !ships[i].guard.IsDead()) ships[i].guard.Abort();
        }
        for (uint i=0;i<airEscorts.length();++i)
            if (airEscorts[i].guard !is null && !airEscorts[i].guard.IsDead()) airEscorts[i].guard.Abort();
        ships.resize(0); airEscorts.resize(0); flagships.resize(0);
        index.deleteAll(); airIndex.deleteAll(); packageVip.deleteAll();
        latestPackageFlagship=-1; baseShip=-1; baseYard=-1; baseHome=AIFloat3(-1,0,-1);
    }
    int Demand() { return 1+int(flagships.length()); }
    void Tick() {
        if (!Global::RoleSettings::Sea::FleetOperations) { Leave(); return; }
        flagships.resize(0);
        // Reuse the one-second owned census; O(U + A*F), where A is the small
        // anti-nuke support population. IDs are reacquired after every transfer.
        array<Id>@ ownedIds=ai.GetOwnedUnitIds();
        for (uint i=0;i<ownedIds.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(ownedIds[i]);
            if (u is null || u.GetBuildProgress()<1) continue;
            if (Flagship(u.circuitDef)) flagships.insertLast(u.id);
            if (SeaOperations::FlagshipAA(u.circuitDef)) {
                int at=-1;
                if (!airIndex.get(""+u.id,at)) {
                    AirEscort@ escort=AirEscort(); escort.id=u.id;
                    packageVip.get(""+u.id,escort.flagship);
                    at=int(airEscorts.length()); airEscorts.insertLast(escort); airIndex.set(""+u.id,at);
                }
                airEscorts[at].seen=ai.frame;
            }
            if (!Available(u)) continue;
            int at=-1;
            if (!index.get(""+u.id,at)) {
                Ship@ s=Ship(); s.id=u.id; packageVip.get(""+u.id,s.flagship);
                at=int(ships.length()); ships.insertLast(s); index.set(""+u.id,at);
            }
            ships[at].seen=ai.frame;
        }
        uint live=0;
        for (uint i=0;i<ships.length();++i) {
            Ship@ s=ships[i];
            if (s.seen!=ai.frame) {
                if (s.id==baseShip) baseShip=-1;
                if (s.route !is null && !s.route.IsDead()) s.route.Abort();
                if (s.guard !is null && !s.guard.IsDead()) s.guard.Abort();
                continue;
            }
            @ships[live++]=s;
        }
        ships.resize(live); index.deleteAll();
        for (uint i=0;i<ships.length();++i) index.set(""+ships[i].id,int(i));
        live=0;
        for (uint i=0;i<airEscorts.length();++i) {
            AirEscort@ escort=airEscorts[i];
            if (escort.seen!=ai.frame) {
                if (escort.guard !is null && !escort.guard.IsDead()) escort.guard.Abort();
                continue;
            }
            @airEscorts[live++]=escort;
        }
        airEscorts.resize(live); airIndex.deleteAll();
        for (uint i=0;i<airEscorts.length();++i) airIndex.set(""+airEscorts[i].id,int(i));
        if (baseShip<0 && ships.length()>0) baseShip=ships[0].id;
        if (baseYard>=0 && ai.GetTeamUnit(baseYard) is null) {
            baseYard=-1; baseHome=AIFloat3(-1,0,-1);
        }
        dictionary assigned;
        for (uint i=0;i<ships.length();++i) {
            Ship@ s=ships[i]; CCircuitUnit@ u=ai.GetTeamUnit(s.id); if (!Available(u)) continue;
            const AIFloat3 here=u.GetPos(ai.frame);
            SeaDebug::Decision@ debug;
            if (SeaDebug::Active()) {
                array<int> member={u.id};
                @debug=SeaDebug::Begin("protection-"+u.id,"anti-nuke protection",here,member);
                debug.reason="base station or flagship escort duty; not an attack hull";
                debug.metrics="base_ship="+baseShip+";base_yard="+baseYard;
            }
            if (s.id==baseShip && baseHome.x>=0 && s.route !is null && !s.route.IsDead() && u.task is s.route
                && s.route.IsAtEnd(u) && MapHelpers::SqDist(here,baseHome)>(Global::RoleSettings::Sea::AntiNukeBaseRadius+128)*(Global::RoleSettings::Sea::AntiNukeBaseRadius+128))
                Invariants::Violation("INV-178",""+s.id,"base anti-nuke settled outside its home radius");
            const int body=aiBattle.WaterBody(here,false);
            if (baseHome.x<0 || baseYard<0) {
                // A future reserved forward yard is not the home base. Anchor
                // to the nearest completed real yard, once; retirement never
                // drags the designated base interceptor toward the frontline.
                baseHome=here; float closest=1e30f;
                for (uint j=0;j<SeaEconomy::productionFactories.length();++j) {
                    CCircuitUnit@ yard=ai.GetTeamUnit(SeaEconomy::productionFactories[j]);
                    if (yard is null || yard.GetBuildProgress()<1 || !SeaEconomy::Yard(yard.circuitDef)) continue;
                    const float distance=MapHelpers::SqDist(yard.GetPos(ai.frame),Global::Map::StartPos);
                    if (distance<closest) {
                        closest=distance; baseHome=yard.GetPos(ai.frame); baseYard=yard.id;
                    }
                }
            }
            const AIFloat3 home=baseHome;
            int escort=-1; float best=1e30f;
            if (s.id!=baseShip) for (uint j=0;j<flagships.length();++j) {
                CCircuitUnit@ f=ai.GetTeamUnit(flagships[j]);
                SeaDebug::Candidate@ row;
                if (debug !is null && f !is null) @row=SeaDebug::Add(debug,f.id,ai.teamId,f.GetPos(ai.frame),f.circuitDef.costM,"escort VIP");
                if (f is null || assigned.exists(""+f.id) || aiBattle.WaterBody(f.GetPos(ai.frame),false)!=body) {
                    SeaDebug::Reject(row,"unavailable, already assigned or different water body"); continue;
                }
                const float distance=MapHelpers::SqDist(here,f.GetPos(ai.frame))*(s.flagship==f.id ? .5f : 1.0f);
                if (row !is null) row.metrics="distance_score="+SeaDebug::Number(distance);
                if (distance<best) { best=distance; escort=f.id; }
            }
            if (debug !is null) debug.target=s.id==baseShip ? baseYard : escort;
            if (s.id==baseShip && baseYard>=0) {
                CCircuitUnit@ yard=ai.GetTeamUnit(baseYard);
                if (yard !is null && yard.GetBuildProgress()>=1 && SeaEconomy::Yard(yard.circuitDef)) {
                    if (s.route !is null && !s.route.IsDead()) { s.route.Abort(); @s.route=null; }
                    if (s.guard !is null && !s.guard.IsDead() && s.guardTarget==baseYard && u.task is s.guard) continue;
                    if (s.guard !is null && !s.guard.IsDead()) s.guard.Abort();
                    @s.guard=aiMilitaryMgr.Enqueue(TaskF::PersistentGuard(yard));
                    if (s.guard is null) continue;
                    s.guardTarget=baseYard;
                    if (!aiMilitaryMgr.TransferUnit(u,s.guard)) {
                        s.guard.Abort(); @s.guard=null; s.guardTarget=-1; continue;
                    }
                    s.goal=yard.GetPos(ai.frame); s.flagship=-1;
                    GenericHelpers::LogUtil("[SEA][AntiNuke] id="+s.id+" guards yard="+baseYard,1);
                    continue;
                }
            }
            if (escort>=0) {
                assigned.set(""+escort,true);
                CCircuitUnit@ vip=ai.GetTeamUnit(escort);
                if (vip !is null && SeaProtection::Flagship(vip.circuitDef)) {
                    if (s.route !is null && !s.route.IsDead()) { s.route.Abort(); @s.route=null; }
                    if (s.guard !is null && !s.guard.IsDead() && s.guardTarget==escort && u.task is s.guard) continue;
                    if (s.guard !is null && !s.guard.IsDead()) s.guard.Abort();
                    @s.guard=aiMilitaryMgr.Enqueue(TaskF::PersistentGuard(vip));
                    if (s.guard is null) continue;
                    s.guardTarget=escort;
                    if (!aiMilitaryMgr.TransferUnit(u,s.guard)) {
                        s.guard.Abort(); @s.guard=null; s.guardTarget=-1; continue;
                    }
                    s.goal=vip.GetPos(ai.frame); s.flagship=escort;
                    GenericHelpers::LogUtil("[SEA][AntiNuke] id="+s.id+" guards flagship="+escort,1);
                    continue;
                }
            }
            if (s.guard !is null && !s.guard.IsDead()) s.guard.Abort();
            @s.guard=null; s.guardTarget=-1;
            AIFloat3 goal=home;
            if (escort>=0) {
                const AIFloat3 p=ai.GetTeamUnit(escort).GetPos(ai.frame);
                const float length=AiMax(1.0f,sqrt(MapHelpers::SqDist(p,home)));
                goal=AIFloat3(p.x+(home.x-p.x)*256/length,0,p.z+(home.z-p.z)*256/length);
            }
            // Select a legal nearby water point, never a shared land fallback.
            AIFloat3 selected(-1,0,-1); best=1e30f;
            for (int j=0;j<17;++j) {
                const float a=float(j)*.785398f, r=j==0 ? 0 : j<=8 ? 160.0f : 320.0f;
                const AIFloat3 p=Spam::_Clamp(AIFloat3(goal.x+cos(a)*r,0,goal.z+sin(a)*r));
                if (escort<0 && MapHelpers::SqDist(p,home)>Global::RoleSettings::Sea::AntiNukeBaseRadius*Global::RoleSettings::Sea::AntiNukeBaseRadius) continue;
                const float score=MapHelpers::SqDist(p,goal);
                if (score>=best || aiBattle.WaterBody(p,false)!=body || !aiTerrainMgr.CanMoveTo(u,p)
                    || aiBattle.AmphThreat(p)>.1f || aiBattle.SurfThreat(p)>.1f) continue;
                best=score; selected=p;
            }
            if (selected.x<0) continue;
            if (s.id==baseShip && escort>=0) Invariants::Violation("INV-178",""+s.id,"base anti-nuke assigned away from home");
            if (s.route !is null && !s.route.IsDead() && u.task is s.route && escort==s.flagship
                && MapHelpers::SqDist(selected,s.goal)<192.0f*192.0f) continue;
            array<AIFloat3>@ points=aiBattle.GetTerrainRoute(here,selected,5,10,1,3,1000000);
            if (points.length()<2) { if (MapHelpers::SqDist(here,selected)>128*128) continue; points.resize(0); points.insertLast(selected); }
            bool waterClear=true;
            for (uint point=0;point<points.length();++point)
                if (aiBattle.WaterBody(points[point],false)!=body || !aiTerrainMgr.CanMoveTo(u,points[point]))
                    { waterClear=false; break; }
            if (!waterClear) {
                GenericHelpers::LogUtil("[SEA][RouteReject] anti-nuke="+s.id
                    +" body="+body+" goal="+int(selected.x)+","+int(selected.z),2);
                continue;
            }
            if (s.route is null || s.route.IsDead()) @s.route=cast<CRouteTask>(aiMilitaryMgr.Enqueue(TaskF::Route()));
            if (s.route is null) continue;
            s.route.SetSeaControl(true); s.route.SetHoldPosition(true); s.route.SetTraversal(true,64,false);
            s.route.SetRoute(points);
            if (u.task !is s.route && !aiMilitaryMgr.TransferUnit(u,s.route)) {
                s.route.Abort(); @s.route=null; continue;
            }
            s.goal=selected; s.flagship=escort;
            GenericHelpers::LogUtil("[SEA][AntiNuke] id="+s.id+" base="+(s.id==baseShip)+" flagship="+escort,1);
        }
        // T2 naval AA is a protection formation, not a combat-cohort route.
        // Each live ship retains one stable guard task for the same flagship.
        dictionary flagshipAA;
        for (uint i=0;i<airEscorts.length();++i) {
            AirEscort@ escort=airEscorts[i];
            CCircuitUnit@ unit=ai.GetTeamUnit(escort.id);
            if (unit is null || unit.GetBuildProgress()<1) continue;
            const int body=aiBattle.WaterBody(unit.GetPos(ai.frame),false);
            SeaDebug::Decision@ debug;
            if (SeaDebug::Active()) {
                array<int> member={unit.id};
                @debug=SeaDebug::Begin("aa-escort-"+unit.id,"AA escort",unit.GetPos(ai.frame),member);
                debug.reason="no eligible flagship to escort";
            }
            int selected=-1; float best=1e30f;
            for (uint f=0;f<flagships.length();++f) {
                CCircuitUnit@ vip=ai.GetTeamUnit(flagships[f]);
                if (vip is null) continue;
                SeaDebug::Candidate@ row;
                if (debug !is null) @row=SeaDebug::Add(debug,vip.id,ai.teamId,vip.GetPos(ai.frame),vip.circuitDef.costM,"escort VIP");
                const int vipBody=aiBattle.WaterBody(vip.GetPos(ai.frame),false);
                int used=0;
                if (!flagshipAA.get(""+vip.id,used)) used=0;
                if (body>=0 && vipBody>=0 && body!=vipBody) { SeaDebug::Reject(row,"different water body"); continue; }
                if (used>=AiMax(1,Global::RoleSettings::Sea::FlagshipAAEscort)
                    && vip.id!=escort.flagship) { SeaDebug::Reject(row,"flagship escort slots filled"); continue; }
                const float score=MapHelpers::SqDist(unit.GetPos(ai.frame),vip.GetPos(ai.frame))
                    *(vip.id==escort.flagship ? .25f : 1.0f);
                if (row !is null) row.metrics="score="+SeaDebug::Number(score)+";escorts_used="+used;
                if (score<best) { best=score; selected=vip.id; }
            }
            if (selected<0) continue;
            if (debug !is null) {
                debug.target=selected; debug.reason="persistent guard: AA escort duty";
                for (uint c=0;c<debug.candidateCount;++c)
                    if (debug.candidates[c].id==selected) debug.candidates[c].reason="selected";
            }
            CCircuitUnit@ vip=ai.GetTeamUnit(selected);
            if (vip is null) continue;
            const bool retained=escort.guard !is null && !escort.guard.IsDead()
                && escort.flagship==selected && unit.task is escort.guard;
            if (!retained) {
                if (escort.guard !is null && !escort.guard.IsDead()) escort.guard.Abort();
                @escort.guard=aiMilitaryMgr.Enqueue(TaskF::PersistentGuard(vip));
                if (escort.guard is null || escort.guard.IsDead()
                    || !aiMilitaryMgr.TransferUnit(unit,escort.guard)) {
                    if (escort.guard !is null && !escort.guard.IsDead()) escort.guard.Abort();
                    @escort.guard=null; escort.flagship=-1; continue;
                }
                escort.flagship=selected;
                GenericHelpers::LogUtil("[SEA][Escort] "+unit.circuitDef.GetName()
                    +" follows flagship="+selected+" persistent=1 escort="+unit.id,1);
            }
            int used=0;
            if (!flagshipAA.get(""+selected,used)) used=0;
            flagshipAA.set(""+selected,used+1);
        }
    }
}
