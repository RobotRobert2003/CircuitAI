#include "sea_lanes.as"

// Owner 2026-12-14: low-priority picket radars. A naval constructor with
// nothing better to do puts a naval radar / sonar tower (armfrad, corfrad,
// legfrad: "Naval Radar / Sonar Tower" in BAR language/en/units.json) out on
// the water routes from the home harbour toward the enemy, so fleets coming
// in are seen on radar before they reach the harbour (SeaCombat inbound
// blips). One picket on most maps; the map config raises it (2 on Deeploria
// Fields and Supreme Isthmus v2.1).
//
// Sites: the naval terrain route from the harbour to the water by each enemy
// start on this water body, PicketRadarDistance along it (at most 45% of the
// route). The first site is on the shortest route; a second one is the site
// on another route farthest from the first, else twice as far along the
// shortest route. Computed once (retried every PicketRadarRetrySeconds while
// empty). Cost: one native route per enemy start, once.
namespace SeaPicket {
    array<AIFloat3> sites;
    int computedFrame=-100000;
    int nextTry=0;
    IUnitTask@ pending;
    dictionary siteRetry;   // site index -> frame before which it is not retried

    int Wanted() {
        const int map=Global::Map::Config.SeaPicketRadars;
        return map>0 ? map : Global::RoleSettings::Sea::PicketRadars;
    }
    AIFloat3 Harbour() {
        for (uint i=0;i<SeaLayout::berths.length();++i)
            if (SeaLayout::berths[i].slot>=0 && !SeaLayout::berths[i].retired) return SeaLayout::berths[i].centre;
        return Factory::primaryT1Shipyard is null ? Global::Map::StartPos : Factory::primaryT1Shipyard.GetPos(ai.frame);
    }
    AIFloat3 Along(const array<AIFloat3>@ route,float distance,float &out length) {
        length=0;
        for (uint i=1;i<route.length();++i) length+=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
        const float want=AiMin(distance,length*.45f);
        float walked=0;
        for (uint i=1;i<route.length();++i) {
            const float leg=sqrt(MapHelpers::SqDist(route[i-1],route[i]));
            if (walked+leg>=want && leg>0) {
                const float t=(want-walked)/leg;
                return AIFloat3(route[i-1].x+(route[i].x-route[i-1].x)*t,0,route[i-1].z+(route[i].z-route[i-1].z)*t);
            }
            walked+=leg;
        }
        return route.length()>0 ? route[route.length()-1] : AIFloat3(-1,0,-1);
    }
    void Compute() {
        computedFrame=ai.frame;
        sites.resize(0);
        const AIFloat3 home=Harbour();
        const int body=aiBattle.WaterBody(home,false);
        if (body<0) return;
        const float distance=Global::RoleSettings::Sea::PicketRadarDistance;
        array<AIFloat3> starts=Lanes::EnemyStarts();
        array<AIFloat3> candidates; array<float> lengths;
        AIFloat3 shortestFar(-1,0,-1); float shortest=1e30f;
        for (uint i=0;i<starts.length();++i) {
            AIFloat3 water,land;
            if (SeaLanes::Final(body,starts[i],water,land)<0) continue;
            array<AIFloat3>@ route=aiBattle.GetTerrainRoute(home,water,5,10,1,3,1000000);
            if (route is null || route.length()<2) continue;
            float length=0;
            const AIFloat3 p=Along(route,distance,length);
            if (p.x<0 || aiBattle.Height(p)>=-8.0f || aiBattle.WaterBody(p,false)!=body) continue;
            candidates.insertLast(p); lengths.insertLast(length);
            if (length<shortest) { shortest=length; shortestFar=Along(route,distance*2,length); }
        }
        if (candidates.length()==0) return;
        uint first=0;
        for (uint i=1;i<candidates.length();++i) if (lengths[i]<lengths[first]) first=i;
        sites.insertLast(candidates[first]);
        if (Wanted()>=2) {
            float best=Global::RoleSettings::Sea::PicketRadarSpacing*Global::RoleSettings::Sea::PicketRadarSpacing;
            int pick=-1;
            for (uint i=0;i<candidates.length();++i) {
                const float d=MapHelpers::SqDist(candidates[i],candidates[first]);
                if (d>=best) { best=d; pick=int(i); }
            }
            if (pick>=0) sites.insertLast(candidates[pick]);
            else if (shortestFar.x>=0 && aiBattle.Height(shortestFar)<-8.0f
                && MapHelpers::SqDist(shortestFar,candidates[first])>=Global::RoleSettings::Sea::PicketRadarSpacing*Global::RoleSettings::Sea::PicketRadarSpacing)
                sites.insertLast(shortestFar);
        }
        string text="";
        for (uint i=0;i<sites.length();++i) text+=" "+int(sites[i].x)+","+int(sites[i].z);
        GenericHelpers::LogUtil("[SEA][Picket] sites="+sites.length()+" wanted="+Wanted()+" body="+body+text,1);
    }
    bool EnemyNear(const AIFloat3 &in p,float radius) {
        const int contacts=aiBattle.GetSeaForceCount();
        for (int i=0;i<contacts;++i) {
            const int flags=aiBattle.GetSeaForceFlags(i);
            if ((flags&(1|128))!=0) continue;
            if (MapHelpers::SqDist(aiBattle.GetSeaForcePos(i),p)<=radius*radius) return true;
        }
        return false;
    }
    IUnitTask@ Make(CCircuitUnit@ u) {
        if (!Global::RoleSettings::Sea::PicketRadarsEnabled || u is null || !u.circuitDef.IsMobile()
            || UnitHelpers::IsCommander(u.circuitDef)
            || !(SeaConstructor::IsT1(u.circuitDef) || SeaConstructor::IsT2(u.circuitDef))) return null;
        if (ai.frame<Global::RoleSettings::Sea::PicketRadarStartSeconds*SECOND || ai.frame<nextTry) return null;
        if (pending !is null && !pending.IsDead()) return null;
        @pending=null;
        if (Factory::primaryT1Shipyard is null) return null;
        if (aiEconomyMgr.metal.income<Global::RoleSettings::Sea::PicketRadarMinMetalIncome) return null;
        nextTry=ai.frame+5*SECOND;
        if (sites.length()==0 && ai.frame-computedFrame>=Global::RoleSettings::Sea::PicketRadarRetrySeconds*SECOND) Compute();
        const string side=UnitHelpers::GetSideForUnitName(u.circuitDef.GetName());
        CCircuitDef@ radar=ai.GetCircuitDef(side=="armada" ? "armfrad" : side=="cortex" ? "corfrad" : "legfrad");
        if (radar is null || !radar.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(radar)) return null;
        if (aiEconomyMgr.metal.current<radar.costM || aiEconomyMgr.energy.current<radar.costE) return null;
        const AIFloat3 from=u.GetPos(ai.frame);
        if (aiBattle.WaterBody(from,false)!=aiBattle.WaterBody(Harbour(),false)) return null;
        const int wanted=AiMin(Wanted(),int(sites.length()));
        for (int i=0;i<wanted;++i) {
            const AIFloat3 site=sites[i];
            if (aiBuilderMgr.FindOwnNear(site,400.0f,radar) !is null
                || aiBuilderMgr.FindUnfinishedNear(site,400.0f,radar) !is null) continue;
            int64 retry=0;
            if (siteRetry.exists(""+i)) { siteRetry.get(""+i,retry); if (ai.frame<retry) continue; }
            if (EnemyNear(site,Global::RoleSettings::Sea::PicketRadarEnemyClearance)) continue;
            IUnitTask@ task=aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::RADAR,Task::Priority::LOW,
                radar,site,256.0f,true,120*SECOND));
            if (task is null) continue;
            @pending=task;
            siteRetry.set(""+i,int64(ai.frame+Global::RoleSettings::Sea::PicketRadarRetrySeconds*SECOND));
            GenericHelpers::LogUtil("[SEA][Picket] radar site="+i+" def="+radar.GetName()+" ship="+u.id
                +" x="+int(site.x)+" z="+int(site.z)+" travel="+int(sqrt(MapHelpers::SqDist(from,site))),1);
            return task;
        }
        return null;
    }
}
