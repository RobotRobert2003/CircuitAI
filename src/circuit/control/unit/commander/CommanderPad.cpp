/*
 * CommanderPad.cpp
 *
 * Owner 2026-11-30, three commander-group rules:
 *  - pad caps: at most padArtilleryMax T2 pop-up artillery (Rattlesnake, Persecutor,
 *    Eviscerator) and padHltMax T1.5 heavy laser towers (Overwatch, Warden, Cacophony)
 *    of ours within padRadius of a new group build site (GroupBuild, the tactical block);
 *    further forward is a new pad, and porc_front_line.as reclaims what is left behind;
 *  - a T2 heavy porc (Pulsar, Bulwark, Bastion) ahead of every finished T2 special
 *    launcher (Paralyzer, Catalyst, Perdition) near the group, towards the enemy;
 *  - T2 seats rebuild T2 static jammers until most of the lane round the anchor is jammed.
 * Cost: one friendly-unit radius query per capped build offer; one per T2 seat ask
 * at most every 2 s (launchers) and every jammer_rebuild_seconds (jammers), plus a
 * pass over our own DEFENCE tasks. No per-frame work, no army scan.
 */

#include "control/unit/commander/CommanderController.h"
#include "module/BuilderManager.h"
#include "module/EconomyManager.h"
#include "terrain/BattleAnalysis.h"
#include "terrain/TerrainManager.h"
#include "terrain/TerrainData.h"
#include "terrain/HighGround.h"
#include "map/ThreatMap.h"
#include "setup/SetupManager.h"
#include "unit/CircuitUnit.h"
#include "unit/ally/AllyUnit.h"
#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"
#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

namespace circuit {
using springai::AIFloat3;
using BT=IBuilderTask::BuildType;

namespace {
constexpr int PAD_CAP_LOG_SECONDS=30;
constexpr int LAUNCHER_HEAVY_CADENCE_SECONDS=2;
constexpr int LAUNCHER_HEAVY_RETRY_SECONDS=30;
constexpr int LAUNCHER_HEAVY_GIVEUP_SECONDS=180;
constexpr int LAUNCHER_HEAVY_TRIES=5;
constexpr int LAUNCHER_HEAVY_ORDER_SECONDS=240;
constexpr int JAMMER_REBUILD_ORDER_SECONDS=150;
constexpr int JAMMER_REBUILD_PROPOSALS=4;
constexpr float SITE_SEARCH=200.f;
bool Has(const std::vector<int>& defs,int id) { return std::find(defs.begin(),defs.end(),id)!=defs.end(); }
}

int CCommanderController::PadCapFor(const CCircuitDef* def,const std::vector<int>** defs) const {
    if(!def) return 0;
    if(cfg->group.padArtilleryMax>0 && Has(artilleryT2Defs,def->GetId())) { *defs=&artilleryT2Defs; return int(cfg->group.padArtilleryMax); }
    if(cfg->group.padHltMax>0 && Has(padHltDefs,def->GetId())) { *defs=&padHltDefs; return int(cfg->group.padHltMax); }
    if(cfg->group.padNanoMax>0 && Has(padNanoDefs,def->GetId())) { *defs=&padNanoDefs; return int(cfg->group.padNanoMax); }
    return 0;
}

int CCommanderController::PadCount(const AIFloat3& at,const std::vector<int>& defs) const {
    const float radius=cfg->group.padRadius;
    if(radius<=0 || defs.empty()) return 0;
    int count=0;
    for(int id:ai->GetCallback()->GetFriendlyUnitIdsIn(at,radius,false))
        if(auto* own=ai->GetTeamUnit(id); own && Has(defs,own->GetCircuitDef()->GetId())) ++count;
    // Orders not yet placed as frames (a placed frame is a team unit, counted above).
    for(auto* task:ai->GetBuilderManager()->GetTasks(BT::DEFENCE))
        if(!task->IsDead() && !task->GetTarget() && task->GetBuildDef() && Has(defs,task->GetBuildDef()->GetId())
            && task->GetPosition().SqDistance2D(at)<=SQUARE(radius)) ++count;
    return count;
}

bool CCommanderController::PadCapReached(const CCircuitDef* def,const AIFloat3& at) const {
    const std::vector<int>* defs=nullptr;
    const int cap=PadCapFor(def,&defs);
    if(cap<=0 || !defs) return false;
    const int count=PadCount(at,*defs);
    if(count<cap) return false;
    const int frame=ai->GetLastFrame();
    if(frame>=padCapLog) {
        padCapLog=frame+PAD_CAP_LOG_SECONDS*FRAMES_PER_SEC;
        ai->LOG("[CommanderGroup] pad_cap def=%s count=%i cap=%i at=%.0f,%.0f team=%i",
            def->GetDef()->GetName(),count,cap,at.x,at.z,ai->GetTeamId());
    }
    return true;
}

bool CCommanderController::T2Seat(const CCircuitUnit* unit) const {
    return unit && std::find(groupMembers.begin(),groupMembers.begin()+3,unit->GetId())!=groupMembers.begin()+3;
}

// The direction towards the enemy at `at`: along the front lane, else base -> at.
AIFloat3 CCommanderController::ForwardAt(const AIFloat3& at) const {
    auto* battle=ai->GetBattle();
    float dx=0,dz=0;
    if(battle->GetFrontLaneLength()>0.f) {
        const float progress=battle->GetFrontLaneProgress(at);
        const auto here=battle->GetFrontLanePoint(progress);
        const auto ahead=battle->GetFrontLanePoint(std::min(progress+256.f,battle->GetFrontLaneLength()));
        if(OnMap(ahead) && OnMap(here)) { dx=ahead.x-here.x; dz=ahead.z-here.z; }
    }
    float length=std::sqrt(dx*dx+dz*dz);
    if(length<.1f) {
        const auto base=ai->GetSetupManager()->GetBasePos();
        dx=at.x-base.x; dz=at.z-base.z; length=std::sqrt(dx*dx+dz*dz);
    }
    if(length<.1f) return AIFloat3(0.f,0.f,1.f);
    return AIFloat3(dx/length,0.f,dz/length);
}

AIFloat3 CCommanderController::ArtilleryHighGround(CCircuitDef* def,const AIFloat3& site,CCircuitUnit* builder,bool* air) const {
    if(air) *air=false;
    if(cfg->group.highGround<=0 || !def || !builder || !IsArtilleryDef(def)) return site;
    AIFloat3 airOnly(-1.f,0.f,-1.f);
    const bool wantAir=air && cfg->group.highGroundAir>0;
    // Owner 2026-12-04: with air on, high ground only air reaches (up to highGroundAirForward ahead) that stands
    // highGroundAirPrefer above the best ground spot is asked of AIR instead of building lower on foot.
    const float prefer=wantAir?cfg->group.highGroundAirPrefer:-1.f;
    const AIFloat3 forward=ForwardAt(site);
    const int tier=IsArtilleryT1Def(def)?1:2;
    const int frame=ai->GetLastFrame();
    // Owner 2026-12-07 (live game, AI 12): the group asked AIR for a Persecutor on the (4961,6774) high ground, then
    // in the same pass another seat's candidate a few hundred elmos away found no air-only spot and ordered the gun on
    // low ground. While a nearby ask of this tier is pending, no candidate here orders that gun on the ground.
    if(wantAir) {
        int pendingKey=-1;
        if(AirAskPendingNear(site,tier,frame,&pendingKey)) {
            *air=true;
            if(frame>=airBlockLog) {
                airBlockLog=frame+10*FRAMES_PER_SEC;
                ai->LOG("[CommanderGroup] high_ground_air_wait def=%s at=%.0f,%.0f pending=%i tier=%i team=%i",
                    def->GetDef()->GetName(),site.x,site.z,pendingKey,tier,ai->GetTeamId());
            }
            return site;
        }
    }
    const AIFloat3 at=HighGroundSite(ai,def,site,builder,forward,cfg->group.highGroundRadius,
        cfg->group.highGroundGain,cfg->group.highGroundForward,wantAir?&airOnly:nullptr,cfg->group.highGroundAirForward,prefer,
        cfg->group.highGroundFarRadius,cfg->group.highGroundFarGain);
    if(at.x!=site.x || at.z!=site.z) {
        ai->LOG("[CommanderGroup] high_ground def=%s from=%.0f,%.0f,%.0f to=%.0f,%.0f,%.0f team=%i",def->GetDef()->GetName(),
            site.x,site.z,ai->GetTerrainManager()->GetAreaData()->GetElevationAt(site.x,site.z),at.x,at.z,at.y,ai->GetTeamId());
        return at;
    }
    if(!wantAir || airOnly.x<0.f) return site;
    // Owner 2026-12-02: only air can reach the higher ground. One ask per 64-elmo cell of that site; while it is
    // pending (state 1) or an AIR's gun stands (state 3) this gun is not ordered; once it failed (state 2) the ground site.
    const int key=(int(airOnly.x)/64)*4096+int(airOnly.z)/64;
    auto it=airAskStates.find(key);
    if(it!=airAskStates.end() && frame>=it->second.until) { airAskStates.erase(it); it=airAskStates.end(); }
    if(it!=airAskStates.end()) {
        if(it->second.state==1 || it->second.state==3) { *air=true; return site; }
        // Owner 2026-12-04: the air ask failed: the best ground high spot, as without air
        return HighGroundSite(ai,def,site,builder,forward,cfg->group.highGroundRadius,cfg->group.highGroundGain,
            cfg->group.highGroundForward,nullptr,-1.f,-1.f,cfg->group.highGroundFarRadius,cfg->group.highGroundFarGain);
    }
    AirAsk ask; ask.key=key; ask.tier=tier; ask.site=airOnly;
    airAsksNew.push_back(ask);
    airAskStates[key]={1,frame+int(cfg->group.highGroundAirPendingSeconds*FRAMES_PER_SEC),tier,site.x,site.z};
    *air=true;
    ai->LOG("[CommanderGroup] high_ground_air def=%s from=%.0f,%.0f to=%.0f,%.0f,%.0f key=%i tier=%i team=%i",def->GetDef()->GetName(),
        site.x,site.z,airOnly.x,airOnly.z,airOnly.y,key,ask.tier,ai->GetTeamId());
    return site;
}

bool CCommanderController::AirAskPendingNear(const AIFloat3& at,int tier,int frame,int* key) const {
    const float radius=cfg->group.highGroundAirBlockRadius;
    if(radius<=0.f || !OnMap(at)) return false;
    for(const auto& [k,st]:airAskStates) {
        if(st.state!=1 || frame>=st.until || st.tier!=tier || k<0) continue;
        const float cx=float(k/4096)*64.f+32.f, cz=float(k%4096)*64.f+32.f;
        const float dx=cx-at.x, dz=cz-at.z;
        const float fx=st.fromX-at.x, fz=st.fromZ-at.z;
        if(dx*dx+dz*dz<=radius*radius || (st.fromX>=0.f && fx*fx+fz*fz<=radius*radius)) { if(key) *key=k; return true; }
    }
    return false;
}

AIFloat3 CCommanderController::CommanderAirAskSite(int i) const {
    return (i>=0 && i<int(airAsksNew.size()))?airAsksNew[i].site:AIFloat3(-1.f,0.f,-1.f);
}

// Owner 2026-12-02: script's answer for an air ask: built -> no ground gun there for serve seconds; else the
// ground site, no new ask there for retry seconds.
void CCommanderController::CommanderAirResult(int key,bool built) {
    const int frame=ai->GetLastFrame();
    const float seconds=built?cfg->group.highGroundAirServeSeconds:cfg->group.highGroundAirRetrySeconds;
    const auto old=airAskStates.find(key);
    AirAskState next{built?3:2,frame+int(seconds*FRAMES_PER_SEC)};
    if(old!=airAskStates.end()) { next.tier=old->second.tier; next.fromX=old->second.fromX; next.fromZ=old->second.fromZ; }
    airAskStates[key]=next;
    ai->LOG("[CommanderGroup] high_ground_air_result key=%i built=%i team=%i",key,int(built),ai->GetTeamId());
}

// A seat may take a new dedicated job only when it is not on a started frame or another queue's job.
static bool SeatFree(CCircuitUnit* unit,const IUnitTask* a,const IUnitTask* b,const IUnitTask* c) {
    auto* current=unit->GetTask();
    if(!current || current->IsDead()) return true;
    if(current==a || current==b || current==c) return false;
    if(current->GetType()==IUnitTask::Type::RETREAT || current->IsExternalControlled()) return false;
    auto* build=dynamic_cast<IBuilderTask*>(current);
    return !(build && build->GetTarget() && !build->GetTarget()->IsFinished());
}

IUnitTask* CCommanderController::GroupLauncherHeavyWork(CCircuitUnit* unit,CCircuitUnit* anchor,int frame) {
    if(cfg->group.launcherHeavy<=0 || launcherDefs.empty() || launcherHeavyDefs.empty() || !T2Seat(unit)) return nullptr;
    if(launcherHeavyJob && !launcherHeavyJob->IsDead()) {
        if(unit->GetTask()==launcherHeavyJob) return (HealthRetreat(unit) || EnergyRetreat(unit))?nullptr:launcherHeavyJob;
        return nullptr;
    }
    if(frame<launcherHeavyNext || HealthRetreat(unit) || EnergyRetreat(unit)
        || !SeatFree(unit,tacticalJob,junoJob,geoJob)) return nullptr;
    launcherHeavyNext=frame+LAUNCHER_HEAVY_CADENCE_SECONDS*FRAMES_PER_SEC;
    // The builder's own faction first (Pulsar, Bulwark, Bastion), else any it can build.
    CCircuitDef* heavy=nullptr;
    const std::string own=std::string(unit->GetCircuitDef()->GetDef()->GetName()).substr(0,3);
    for(int id:launcherHeavyDefs) {
        auto* d=ai->GetCircuitDefSafe(id);
        if(!d || !unit->GetCircuitDef()->CanBuild(d) || !d->IsAvailable(frame)) continue;
        if(!heavy) heavy=d;
        if(std::string(d->GetDef()->GetName()).substr(0,3)==own) { heavy=d; break; }
    }
    if(!heavy) return nullptr;
    auto* eco=ai->GetEconomyManager();
    const bool metal=eco->GetMetalCur()>=cfg->group.launcherHeavyBank*heavy->GetCostM()
        || eco->GetAvgMetalIncome()-eco->GetMetalPullCor()>=cfg->group.artillerySpare;
    if(!metal || eco->IsEnergyStalling()) return nullptr;
    // Our finished launchers near the group; forget launchers that are gone.
    for(auto it=launcherHeavies.begin();it!=launcherHeavies.end();)
        if(!ai->GetTeamUnit(it->first)) it=launcherHeavies.erase(it); else ++it;
    const auto ids=ai->GetCallback()->GetFriendlyUnitIdsIn(anchor->GetPos(frame),cfg->group.launcherHeavySearch,false);
    auto* builder=ai->GetBuilderManager();
    auto* terrain=ai->GetTerrainManager();
    const float coverR=cfg->group.launcherHeavyRadius;
    for(int id:ids) {
        auto* launcher=ai->GetTeamUnit(id);
        if(!launcher || !launcher->IsFinished() || !Has(launcherDefs,launcher->GetCircuitDef()->GetId())) continue;
        auto& entry=launcherHeavies[id];
        if(frame<entry.next) continue;
        const auto lpos=launcher->GetPos(frame);
        const auto fwd=ForwardAt(lpos);
        AIFloat3 site(lpos.x+fwd.x*cfg->group.launcherHeavyAhead,0.f,lpos.z+fwd.z*cfg->group.launcherHeavyAhead);
        if(!OnMap(site)) { entry.next=frame+LAUNCHER_HEAVY_GIVEUP_SECONDS*FRAMES_PER_SEC; continue; }
        site.y=ai->GetMap()->GetElevationAt(site.x,site.z);
        // Covered: a heavy of any team stands, or is being built, or is ordered by us there.
        bool covered=false;
        for(int hid:ai->GetCallback()->GetFriendlyUnitIdsIn(site,coverR,false)) {
            if(Has(launcherHeavyDefs,ai->GetCallback()->Unit_GetDefId(hid))) { covered=true; break; }
        }
        if(!covered) for(auto* task:builder->GetTasks(BT::DEFENCE))
            if(!task->IsDead() && task->GetBuildDef() && Has(launcherHeavyDefs,task->GetBuildDef()->GetId())
                && task->GetPosition().SqDistance2D(site)<=SQUARE(coverR)) { covered=true; break; }
        if(covered) { entry.tries=0; continue; }
        // Not inside known enemy porc reach (CON SAFETY would drop the order): pull it back towards the launcher.
        if(eco->EnemyPorcClearance(site)<0.f) {
            site=AIFloat3(lpos.x+fwd.x*cfg->group.launcherHeavyAhead*.5f,0.f,lpos.z+fwd.z*cfg->group.launcherHeavyAhead*.5f);
            site.y=ai->GetMap()->GetElevationAt(site.x,site.z);
            if(!OnMap(site) || eco->EnemyPorcClearance(site)<0.f) { entry.next=frame+LAUNCHER_HEAVY_RETRY_SECONDS*FRAMES_PER_SEC; continue; }
        }
        CTerrainManager::TerrainPredicate admit=[&](const AIFloat3& p) {
            return eco->EnemyPorcClearance(unit,p)>=0.f && eco->EnemyPorcClearance(p)>=0.f
                && ai->GetThreatMap()->GetThreatAt(unit,p)<=cfg->front.threat
                && terrain->CanReachAtSafe2(unit,p,unit->GetCircuitDef()->GetBuildDistance());
        };
        const AIFloat3 at=terrain->FindBuildSite(heavy,site,SITE_SEARCH,0,admit);
        if(!OnMap(at)) {
            if(++entry.tries>=LAUNCHER_HEAVY_TRIES) { entry.tries=0; entry.next=frame+LAUNCHER_HEAVY_GIVEUP_SECONDS*FRAMES_PER_SEC; }
            else entry.next=frame+LAUNCHER_HEAVY_RETRY_SECONDS*FRAMES_PER_SEC;
            ai->LOG("[CommanderGroup] launcher_heavy no_site launcher=%s %i def=%s near=%.0f,%.0f tries=%i team=%i",
                launcher->GetCircuitDef()->GetDef()->GetName(),id,heavy->GetDef()->GetName(),site.x,site.z,entry.tries,ai->GetTeamId());
            continue;
        }
        auto* task=builder->Enqueue(TaskB::Common(BT::DEFENCE,IBuilderTask::Priority::HIGH,heavy,at,0.f,true,
            LAUNCHER_HEAVY_ORDER_SECONDS*FRAMES_PER_SEC));
        if(!task) { entry.next=frame+LAUNCHER_HEAVY_RETRY_SECONDS*FRAMES_PER_SEC; continue; }
        launcherHeavyJob=task; launcherHeavyFor=id;
        ai->LOG("[CommanderGroup] launcher_heavy order def=%s launcher=%s %i at=%.0f,%.0f unit=%i team=%i",
            heavy->GetDef()->GetName(),launcher->GetCircuitDef()->GetDef()->GetName(),id,at.x,at.z,unit->GetId(),ai->GetTeamId());
        return task;
    }
    return nullptr;
}

IUnitTask* CCommanderController::GroupJammerRebuildWork(CCircuitUnit* unit,CCircuitUnit* anchor,int frame) {
    if(cfg->group.jammerRebuild<=0 || !T2Seat(unit)) return nullptr;
    if(jammerRebuildJob && !jammerRebuildJob->IsDead()) {
        if(unit->GetTask()==jammerRebuildJob) return (HealthRetreat(unit) || EnergyRetreat(unit))?nullptr:jammerRebuildJob;
        return nullptr;
    }
    if(frame<jammerRebuildNext || HealthRetreat(unit) || EnergyRetreat(unit)
        || !SeatFree(unit,tacticalJob,junoJob,geoJob)) return nullptr;
    jammerRebuildNext=frame+int(cfg->group.jammerRebuildSeconds*FRAMES_PER_SEC);
    auto* def=ai->GetCircuitDefSafe(groupJammer2);
    if(!def || !unit->GetCircuitDef()->CanBuild(def) || !def->IsAvailable(frame)) return nullptr;
    auto* eco=ai->GetEconomyManager();
    if(eco->GetAvgMetalIncome()<cfg->group.jammerIncome || eco->GetAvgEnergyIncome()<cfg->group.jammerRebuildEnergy
        || eco->IsEnergyStalling()) return nullptr;
    auto* battle=ai->GetBattle();
    if(battle->GetFrontLaneLength()<=0.f) return nullptr;
    InitJammerRadii();
    const float radius=def->GetDef()->GetJammerRadius();
    if(radius<=0) return nullptr;
    // Lane samples from behind to ahead of the anchor, centre line and both sides.
    const auto anchorPos=anchor->GetPos(frame);
    const float progress=battle->GetFrontLaneProgress(anchorPos);
    const float from=std::max(0.f,progress-cfg->group.jammerRebuildBehind);
    const float to=std::min(battle->GetFrontLaneLength(),progress+cfg->group.jammerRebuildAhead);
    if(to<=from) return nullptr;
    const float step=std::max(100.f,radius*.4f);
    const float width=std::min(battle->GetFrontLaneWidth()*.5f,radius*.35f);
    struct Sample { AIFloat3 at; float progress; bool jammed=false; };
    std::vector<Sample> samples;
    for(float p=from;p<=to+1.f;p+=step) {
        const auto centre=battle->GetFrontLanePoint(std::min(p,to));
        if(!OnMap(centre)) continue;
        const auto fwd=ForwardAt(centre);
        for(float sign:{0.f,-1.f,1.f}) {
            AIFloat3 at(centre.x-fwd.z*width*sign,0.f,centre.z+fwd.x*width*sign);
            if(OnMap(at)) samples.push_back({at,p});
        }
    }
    if(samples.empty()) return nullptr;
    // Static jammers of any ally (finished or frames) and our own queued jammer orders.
    std::vector<std::pair<AIFloat3,float>> discs;
    const float query=(to-from)+radius+maxJammerRadius+width;
    for(int id:ai->GetCallback()->GetFriendlyUnitIdsIn(anchorPos,query,false)) {
        const int d=ai->GetCallback()->Unit_GetDefId(id);
        if(d<=0 || size_t(d)>=jammerRadii.size() || jammerRadii[d]<=0) continue;
        auto* ally=ai->GetFriendlyUnit(id);
        if(!ally || ally->GetCircuitDef()->IsMobile()) continue;
        discs.push_back({ally->GetPos(frame),jammerRadii[d]});
    }
    for(auto* task:ai->GetBuilderManager()->GetTasks(BT::DEFENCE)) {
        auto* bd=task->GetBuildDef();
        if(task->IsDead() || !bd || size_t(bd->GetId())>=jammerRadii.size() || jammerRadii[bd->GetId()]<=0) continue;
        discs.push_back({task->GetPosition(),jammerRadii[bd->GetId()]});
    }
    int jammed=0;
    for(auto& s:samples) {
        for(const auto& d:discs) if(s.at.SqDistance2D(d.first)<=SQUARE(d.second)) { s.jammed=true; break; }
        if(s.jammed) ++jammed;
    }
    const float share=float(jammed)/float(samples.size());
    if(share>=cfg->group.jammerRebuildTarget) return nullptr;
    // Proposals: a jammer radius*0.35 behind each unjammed sample on the centre line, ranked by how many
    // unjammed samples it would cover, the rearmost first on ties (behind the front is safer).
    struct Proposal { AIFloat3 at; float progress; int gain; };
    std::vector<Proposal> proposals;
    for(const auto& s:samples) {
        if(s.jammed) continue;
        const float p=std::max(0.f,s.progress-radius*.35f);
        const auto at=battle->GetFrontLanePoint(p);
        if(!OnMap(at)) continue;
        bool duplicate=false;
        for(const auto& q:proposals) if(q.at.SqDistance2D(at)<SQUARE(step*.5f)) { duplicate=true; break; }
        if(duplicate) continue;
        int gain=0;
        for(const auto& t:samples) if(!t.jammed && t.at.SqDistance2D(at)<=SQUARE(radius)) ++gain;
        proposals.push_back({at,p,gain});
    }
    std::sort(proposals.begin(),proposals.end(),[](const Proposal& a,const Proposal& b){
        return a.gain!=b.gain?a.gain>b.gain:a.progress<b.progress; });
    auto* terrain=ai->GetTerrainManager();
    CTerrainManager::TerrainPredicate admit=[&](const AIFloat3& p) {
        return eco->EnemyPorcClearance(unit,p)>=0.f && eco->EnemyPorcClearance(p)>=0.f
            && ai->GetThreatMap()->GetThreatAt(unit,p)<=cfg->front.threat
            && terrain->CanReachAtSafe2(unit,p,unit->GetCircuitDef()->GetBuildDistance());
    };
    int tried=0;
    for(const auto& proposal:proposals) {
        if(++tried>JAMMER_REBUILD_PROPOSALS) break;
        const AIFloat3 at=terrain->FindBuildSite(def,proposal.at,SITE_SEARCH,0,admit);
        if(!OnMap(at)) continue;
        auto* task=ai->GetBuilderManager()->Enqueue(TaskB::Common(BT::DEFENCE,IBuilderTask::Priority::HIGH,def,at,0.f,true,
            JAMMER_REBUILD_ORDER_SECONDS*FRAMES_PER_SEC));
        if(!task) continue;
        task->ReserveDefenseIntent();  // publish before the next ally asks
        jammerRebuildJob=task;
        ai->LOG("[CommanderGroup] jammer_rebuild order def=%s jammed=%i/%u (%.0f%%) gain=%i at=%.0f,%.0f unit=%i team=%i",
            def->GetDef()->GetName(),jammed,unsigned(samples.size()),share*100.f,proposal.gain,at.x,at.z,unit->GetId(),ai->GetTeamId());
        return task;
    }
    ai->LOG("[CommanderGroup] jammer_rebuild no_site def=%s jammed=%i/%u (%.0f%%) proposals=%u team=%i",
        def->GetDef()->GetName(),jammed,unsigned(samples.size()),share*100.f,unsigned(proposals.size()),ai->GetTeamId());
    return nullptr;
}

} // namespace circuit
