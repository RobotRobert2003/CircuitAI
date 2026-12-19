#include "control/group/BattleSquads.h"
#include <cstdlib>
#include "module/MilitaryManager.h"
#include "module/EconomyManager.h"
#include "setup/SetupManager.h"
#include "task/fighter/RangedWorld.h"
#include "task/fighter/RouteTask.h"
#include "terrain/TerrainManager.h"
#include "terrain/BattleAnalysis.h"
#include "unit/ally/AllyTeam.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "spring/SpringCallback.h"
#include "spring/SpringUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"
#include "AISCommands.h"
#include "Sim/Units/CommandAI/Command.h"
#include <sstream>
#include <limits>

namespace circuit {
using springai::AIFloat3;
using defensive::Phase;
namespace {
// Owner 2026-12-08 (water commander): a contact fully under the surface (its top below water level, the
// engine's underwater test). Land weapons cannot target it, so a Commander Intercept never opens on it and a
// launched one stops chasing it; only commanders out of the water are intercepted. O(1).
bool Underwater(const CRangedWorld::Contact& c) {
    CCircuitDef* d=c.def ? c.def : c.seenDef;
    return c.pos.y+(d ? d->GetHeight() : 20.f)<0.f;
}
ranged::Point P(const AIFloat3& p) { return {p.x,p.z}; }
bool IsHeavy(const CRangedWorld::Contact& c,const std::vector<BattleSquadTemplate>& templates) {
    if(!c.def || c.mobile || !c.armed) return false;
    for(const auto& t:templates) if(std::binary_search(t.heavyPorc.begin(),t.heavyPorc.end(),c.def->GetId())) return true;
    return false;
}
float Dist(const AIFloat3& a,const AIFloat3& b) { return std::sqrt(a.SqDistance2D(b)); }
}

void CBattleSquads::PressureHit(CCircuitUnit* victim,CEnemyInfo* attacker,bool killed) {
    if(templates.empty()) return;
    if(!victim || !attacker || !attacker->GetCircuitDef()) return;
    const auto* d=attacker->GetCircuitDef();
    if(!d->IsMobile() || d->IsAbleToFly() || !d->IsAttacker()) return;
    auto* v=victim->GetCircuitDef();
    // Only the requested losses count: mex, army, porc and energy.
    if(v->IsAbleToFly() || (v->IsMobile() && !v->IsAttacker())) return;
    if(!v->IsMobile() && !v->IsAttacker() && !v->IsMex() && !v->IsWind() && ai->GetEconomyManager()->GetEnergyMake(v)<=0.f) return;
    auto& h=ai->GetAllyTeam()->defensivePressure;
    const int frame=ai->GetLastFrame();
    h.Prune(frame,90*FRAMES_PER_SEC);
    const int key=attacker->GetId();
    const auto old=h.hits.find(key);
    if(!killed && old!=h.hits.end() && frame-old->second.frame<FRAMES_PER_SEC) return;
    h.Add(attacker->GetId(),victim->GetId(),frame,P(attacker->GetPos()),P(victim->GetPos(frame)),d->GetTechLevel(),killed,!v->IsMobile());
}
void CBattleSquads::PressureDead(int id) {
    if(templates.empty()) return;
    ai->GetAllyTeam()->defensivePressure.dead[id]=ai->GetLastFrame();
    ai->GetAllyTeam()->defensivePressure.hits.erase(id);
    brushForce.members.erase(id);
}

// Once/three seconds from script. The ID index costs O(U+E); commander escort
// probes cost O(C*K*log(H)). Growth and force memory add logarithmic lookups per
// examined contact/attacker and linear expiry in retained records. H is recent
// attackers, C commanders (normally <=16), K local contacts, U the unit-ID high
// water mark, E current contacts. Excludes the shared world refresh/local query.
// Only ally observations are used; no borrowed Contact/UnitDef escapes.
std::string CBattleSquads::Pressure(const AIFloat3& home,const AIFloat3& enemy,
    float boundary,float radius,int sustain,int minimum) {
    auto world=military->GetRangedWorld(); world->Refresh();
    const int frame=ai->GetLastFrame(), memory=90*FRAMES_PER_SEC;
    auto& history=ai->GetAllyTeam()->defensivePressure;
    history.Prune(frame,memory);
    brushForce.Prune(frame,memory);
    const auto& contacts=world->Contacts();
    for(const auto& c:contacts) if(c.id>=0 && size_t(c.id)>=pressureIndex.size()) pressureIndex.resize(size_t(c.id)+1,-1);
    std::fill(pressureIndex.begin(),pressureIndex.end(),-1);
    for(size_t i=0;i<contacts.size();++i) if(contacts[i].id>=0) pressureIndex[contacts[i].id]=int(i);
    auto byId=[&](int id)->const CRangedWorld::Contact* {
        return id>=0 && size_t(id)<pressureIndex.size() && pressureIndex[id]>=0 ? &contacts[pressureIndex[id]] : nullptr;
    };
    auto advancing=[&](const defensive::Hit& h) {
        return defensive::Advancing(h,P(home),P(enemy),boundary,frame,memory);
    };
    // Owner 2026-12-08: ships and hovers out on the water never open or anchor a land Brush Guard (its
    // tanks cannot reach them). One lane-grid cell lookup per examined contact.
    auto* battle=ai->GetBattle();
    // Owner 2026-12-09 sea rule: a contact standing deeper than sea_depth is in the sea, not on land, even where
    // a bot could wade there (Glacial Gap: wading commanders and shore ships pulled Brush Guards into the water).
    const float seaDepth=SeaDepthAny();
    auto onLand=[&](const AIFloat3& p) {
        if(InSea(p,seaDepth)) return false;
        return battle==nullptr || battle->IsPassable(p,CBattleAnalysis::L_BOT) || battle->IsPassable(p,CBattleAnalysis::L_LAND);
    };
    std::ostringstream result;
    int emitted=0;
    // intercept_contact_radius (owner 2026-12-19): a commander that stands back from its push still escorts it.
    const int interceptTemplate=TemplateIndex("commander_intercept");
    const float commanderRadius=interceptTemplate>=0
        ? std::max(radius,templates[interceptTemplate].interceptContactRadius) : radius;
    const bool commanderLog=frame%(30*FRAMES_PER_SEC)<3*FRAMES_PER_SEC;
    int commanderRows=0;
    for(const auto& c:contacts) {
        const auto* commander=c.def ? c.def : c.seenDef;
        if(c.ghost || !c.mobile || !commander || !commander->IsEnemyRoleAny(CCircuitDef::COMM)) continue;
        // Owner 2026-12-19 diagnostic (once per 30 s window): why a commander in sight is not an intercept target.
        if(commanderLog) ai->LOG("DEFENSE: commander %i at %.0f,%.0f progress=%.3f los=%i underwater=%i sea=%i frame=%i",
            c.id,c.pos.x,c.pos.z,defensive::Progress(P(c.pos),P(home),P(enemy)),int(c.los),int(Underwater(c)),
            int(InSea(c.pos,seaDepth)),frame);
        if(Underwater(c) || InSea(c.pos,seaDepth) || defensive::Progress(P(c.pos),P(home),P(enemy))>boundary) continue;
        world->Nearby(c.pos,commanderRadius,nearby);
        int escorts=0,kills=0; float metal=0.f;
        // Probe only this commander and its local escorts, rather than
        // scanning every recent hit and searching the escort vector for each.
        auto lostTo=[&](int id) {
            const auto hit=history.hits.find(id);
            if(hit==history.hits.end()) return;
            const auto& h=hit->second;
            if(h.lastKill>=0 && frame-h.lastKill<=memory
                && defensive::Progress(h.victimPos,P(home),P(enemy))<=boundary) kills+=h.kills;
        };
        lostTo(c.id);
        for(int i:nearby) {
            const auto& e=contacts[i];
            const auto* escort=e.def ? e.def : e.seenDef;
            // Owner 2026-12-11: "ignore sea threats": an escort out in the sea is not part of the land fight.
            if(e.id==c.id || !escort || !e.mobile || !escort->IsAttacker() || escort->IsAbleToFly() || e.pos.SqDistance2D(c.pos)>commanderRadius*commanderRadius
                || InSea(e.pos,seaDepth)) continue;
            ++escorts; metal+=escort->GetCostM(); lostTo(e.id);
        }
        if(commanderLog) ai->LOG("DEFENSE: commander %i escorts=%i kills=%i radius=%.0f frame=%i",c.id,escorts,kills,commanderRadius,frame);
        if(escorts>0 && kills>0) {
            ++commanderRows;
            if(emitted++) result<<';';
            result<<"1|"<<c.id<<'|'<<c.pos.x<<'|'<<c.pos.z<<'|'<<metal<<'|'<<escorts;
        }
    }
    // Deepest recent advancing T1 attacker is the pressure anchor. A mixed
    // tier/unknown local force cannot pass the pure T1 admission rule.
    const defensive::Hit* seed=nullptr;
    // brush_guard brush_any_tier: a no-commander push of any tier is a brush push (owner 2026-12-06).
    const int brushTemplate=TemplateIndex("brush_guard");
    const bool anyTier=brushTemplate>=0 && templates[brushTemplate].brushAnyTier>.5f;
    const float minMetal=brushTemplate>=0 ? templates[brushTemplate].brushMinMetal : 0.f;
    const int minMetalCount=brushTemplate>=0 ? std::max(1,int(templates[brushTemplate].brushMinMetalCount+.5f)) : 3;
    const bool diagnostic=frame%(30*FRAMES_PER_SEC)<3*FRAMES_PER_SEC;
    int logged=0;
    for(const auto& [key,h]:history.hits) {
        const auto* contact=byId(h.attacker);
        if(diagnostic && logged++<3) ai->LOG("DEFENSE: pressure attacker=%i known=%i tier=%.0f kills=%i advance=%.4f victim=%.3f frame=%i",
            h.attacker,int(contact!=nullptr),h.tech,h.kills,
            defensive::Progress(h.firstPos,P(home),P(enemy))-defensive::Progress(h.pos,P(home),P(enemy)),
            defensive::Progress(h.victimPos,P(home),P(enemy)),frame);
        if(!contact || !onLand(contact->pos)) continue;
        const auto& at=contact->pos;
        const bool identified=brushForce.Contains(h.attacker,frame,memory);
        if(defensive::Progress(P(at),P(home),P(enemy))>boundary && !identified) continue;
        bool continuing=identified;
        const auto cell=std::make_pair(int(at.x/radius),int(at.z/radius));
        for(int x=-1;x<=1;++x) for(int z=-1;z<=1;++z) {
            const auto old=growing.find({cell.first+x,cell.second+z});
            if(old!=growing.end() && old->second.active && frame-old->second.sample<memory) continuing=true;
        }
        // Admission needs advancing kills. Once admitted, continued damage
        // on our side is sufficient: preserving our units must not terminate
        // the very response that is preventing further casualties.
        if(!continuing && ((h.tech>1.f && !anyTier) || !advancing(h) || h.lastKill<0 || frame-h.lastKill>memory)) continue;
        if(!seed || defensive::Progress(P(at),P(home),P(enemy))
            <defensive::Progress(P(byId(seed->attacker)->pos),P(home),P(enemy))) seed=&h;
    }
    const CRangedWorld::Contact* seedContact=seed ? byId(seed->attacker) : nullptr;
    // An admitted human mass can pause to repair without giving us fresh
    // victims. Retain that response while its observed force still occupies
    // the active pressure cells on our side. This cannot create a new alarm.
    if(!seedContact) for(const auto& c:contacts) {
        const auto* d=c.def ? c.def : c.seenDef;
        if(!d || !d->IsMobile() || d->IsAbleToFly() || !d->IsAttacker()
            || d->IsEnemyRoleAny(CCircuitDef::COMM) || !onLand(c.pos)) continue;
        const auto cell=std::make_pair(int(c.pos.x/radius),int(c.pos.z/radius));
        bool active=brushForce.Contains(c.id,frame,memory);
        if(defensive::Progress(P(c.pos),P(home),P(enemy))>boundary && !active) continue;
        for(int x=-1;x<=1;++x) for(int z=-1;z<=1;++z) {
            const auto g=growing.find({cell.first+x,cell.second+z});
            if(g!=growing.end() && g->second.active && frame-g->second.sample<memory) active=true;
        }
        if(active && (!seedContact || defensive::Progress(P(c.pos),P(home),P(enemy))
            <defensive::Progress(P(seedContact->pos),P(home),P(enemy)))) seedContact=&c;
    }
    if(seedContact) {
        const AIFloat3 at=seedContact->pos;
        world->Nearby(at,radius,nearby);
        bool pure=true, knownForce=false; int count=0; float metal=0.f;
        for(int i:nearby) {
            const auto& c=contacts[i];
            if(c.pos.SqDistance2D(at)>radius*radius || c.airDot || (c.def && c.def->IsAbleToFly()) || !onLand(c.pos)) continue;
            // A unit positively identified recently does not become an
            // unknown tier merely because it moved from LOS into radar.
            // This classifies composition only; firing still uses live LOS.
            const auto* def=c.def ? c.def : c.seenDef;
            // Owner 2026-12-18 (White Fire Remake): with any tier admitted, an unidentified radar dot in the push
            // no longer blocks it (it is not counted); only a commander makes the force not a brush push.
            if(!def) { if(!anyTier) pure=false; continue; }
            if(!def->IsMobile() || !def->IsAttacker()) continue;
            if((def->GetTechLevel()>1.f && !anyTier) || def->IsEnemyRoleAny(CCircuitDef::COMM)) pure=false;
            knownForce=knownForce || brushForce.Contains(c.id,frame,memory);
            ++count; metal+=def->GetCostM();
        }
        // Coarse spatial key is stable under a slow push; neighboring bins
        // inherit an overlapping history so a boundary does not reset growth.
        const auto key=std::make_pair(int(at.x/radius),int(at.z/radius));
        auto found=growing.find(key);
        if(found==growing.end()) {
            defensive::Growth initial;
            for(const auto& [k,g]:growing) if(std::abs(k.first-key.first)<=1 && std::abs(k.second-key.second)<=1
                && frame-g.sample<sustain*FRAMES_PER_SEC) { initial=g; break; }
            found=growing.emplace(key,initial).first;
        }
        // Owner 2026-12-18: big enough = minimum units, or (brush_min_metal) a few heavy units of that much metal.
        const bool enough=count>=minimum || (minMetal>0.f && count>=minMetalCount && metal>=minMetal);
        if(diagnostic) ai->LOG("DEFENSE: growth pure=%i count=%i metal=%.0f enough=%i initial=%i first=%i frame=%i",
            int(pure),count,metal,int(enough),found->second.initial,found->second.first,frame);
        // Mixed T1/T2 may sustain a positively identified admitted force;
        // fresh admission needs a pure (no commander) force held for the sustain window.
        if((pure && enough) || knownForce) {
            const bool admitted=pure && enough && found->second.Observe(count,frame,sustain*FRAMES_PER_SEC,true);
            if(admitted || knownForce) {
                found->second.active=true;
                found->second.sample=frame;
                // O(K log P) updates for this local force, O(P) expiry per pressure
                // sample. P contains only admitted observed IDs; deaths erase them.
                // This avoids dropping a response when its unchanged army crosses
                // more than one coarse bin as the deepest seed changes (Cortex arena).
                for(int i:nearby) {
                    const auto& c=contacts[i];
                    const auto* def=c.def ? c.def : c.seenDef;
                    if(def && def->IsMobile() && def->IsAttacker() && !def->IsAbleToFly()
                        && c.pos.SqDistance2D(at)<=radius*radius) brushForce.members[c.id]=frame;
                }
                if(emitted++) result<<';';
                result<<"2|-1|"<<at.x<<'|'<<at.z<<'|'<<metal<<'|'<<count;
                // Owner 2026-12-19 (Moonshine replay-copy arena: the commander stood ~1,200 behind its Centurions as
                // an unidentified radar dot, so no intercept opened until our units happened to see it at 8:45):
                // with no commander row, report the nearest unidentified ground dot (or one last seen as a
                // commander) deeper than the push and within intercept_contact_radius of it, as
                // "4|id|x|z|distance|0", so script can send a probe to identify it. One Nearby query per brush
                // row (every 3 s). Script decides whether to act.
                if(commanderRows==0 && interceptTemplate>=0 && templates[interceptTemplate].interceptContactRadius>0.f) {
                    const float reach=templates[interceptTemplate].interceptContactRadius;
                    const float atProgress=defensive::Progress(P(at),P(home),P(enemy));
                    world->Nearby(at,reach,nearby);
                    const CRangedWorld::Contact* dot=nullptr; float best=std::numeric_limits<float>::max();
                    for(int i:nearby) {
                        const auto& c=contacts[i];
                        if(c.def || c.ghost || !c.mobile || c.airDot || !onLand(c.pos)) continue;
                        if(c.seenDef && !c.seenDef->IsEnemyRoleAny(CCircuitDef::COMM)) continue;
                        const float d2=c.pos.SqDistance2D(at);
                        if(d2>reach*reach || d2<400.f*400.f || defensive::Progress(P(c.pos),P(home),P(enemy))<=atProgress) continue;
                        if(d2<best) { best=d2; dot=&c; }
                    }
                    if(dot) result<<";4|"<<dot->id<<'|'<<dot->pos.x<<'|'<<dot->pos.z<<'|'<<std::sqrt(best)<<"|0";
                }
            }
        }
    }
    for(auto i=growing.begin();i!=growing.end();) {
        if(frame-i->second.sample>memory*2) i=growing.erase(i); else ++i;
    }
    return result.str();
}

int CBattleSquads::CommanderState(int id,const AIFloat3& home,const AIFloat3& enemy,float boundary,float radius) {
    const auto& dead=ai->GetAllyTeam()->defensivePressure.dead;
    if(dead.count(id)) return -1;
    // Escort losses stop new emergency admissions, but do not let a living
    // commander deep in our base escape an already committed interception.
    auto world=military->GetRangedWorld(); world->Refresh();
    const auto& contacts=world->Contacts();
    for(const auto& c:contacts) if(c.id==id) {
        if(defensive::Progress(P(c.pos),P(home),P(enemy))>boundary) return -1;
        if(Underwater(c) || InSea(c.pos,SeaDepthAny())) return 3;   // owner 2026-12-09: in the sea counts as underwater   // not interceptable: the script ends the intercept (InterceptUnderwaterSeconds)
        world->Nearby(c.pos,radius,nearby);
        for(int i:nearby) {
            const auto& e=contacts[i];
            if(e.id!=id && e.def && e.mobile && e.armed && !e.def->IsAbleToFly()
                && e.pos.SqDistance2D(c.pos)<=radius*radius) return 1;
        }
        // Absence of LOS is never evidence of death. With LOS on the commander
        // wait for refreshed observations before concluding its escorts cleared.
        // Owner 2026-12-06 (Entrenched Plains): 2 = only a remembered image (ghost), so policy can time a
        // launched intercept out into a lane battlegroup instead of parking it at the last sighting.
        return c.ghost ? 2 : 0;
    }
    return 2;   // not observed at all (older policy reads only < 0); 3 = under water (2026-12-08)
}

bool CBattleSquads::Defense(int id,int mode,int target,const AIFloat3& site) {
    const auto i=squads.find(id);
    if(i==squads.end() || mode<1 || mode>4 || !std::isfinite(site.x) || !std::isfinite(site.z)) return false;
    auto& s=i->second;
    // A policy heartbeat from before the conversion must not restore Brush
    // Guard, its stale pressure goal or its old artillery guard assignment.
    if(s.defense==4 && mode!=4) return true;
    // Script heartbeats can carry the old admission site after escorts die.
    // Once launched, the native observer owns this commander's last sighting.
    if(mode==1 && s.launched && s.defense==1 && s.focus==target) return true;
    if(!s.launched && s.goal.x>=0.f) {
        // Owner 2026-12-19: log a large drift (the Moonshine replay-copy arena lost Brush Guard members far
        // forward of where the rally was created). Script re-pins the rally with BattleSquadRally.
        if(site.SqDistance2D(s.goal)>SQUARE(150.f))
            ai->LOG("DEFENSE: rally drift squad=%i by %.0f,%.0f to %.0f,%.0f frame=%i",
                id,site.x-s.goal.x,site.z-s.goal.z,s.rally.x+site.x-s.goal.x,s.rally.z+site.z-s.goal.z,ai->GetLastFrame());
        s.rally.x+=site.x-s.goal.x; s.rally.z+=site.z-s.goal.z;
        CTerrainManager::CorrectPosition(s.rally);
    }
    // Owner 2026-12-06: policy turns a stale Commander Intercept into a Frontline Assault down its lane,
    // the same state the native breakthrough sets.
    if(mode==4 && s.defense!=4) {
        const int frame=ai->GetLastFrame();
        s.defenseState=4; s.phase=Phase::ASSAULT; s.label="Frontline Assault"; s.passFrame=frame;
        for(auto& m:s.members) m.enteredPass=frame;
        ai->LOG("DEFENSE: converted squad=%i to frontline assault members=%u goal=%.0f,%.0f frame=%i",
            s.id,unsigned(s.members.size()),site.x,site.z,frame);
    }
    const AIFloat3 previousGoal=s.goal;
    s.defense=mode; s.focus=mode==1 ? target : -1; s.guarding=mode==3 ? target : -1; s.goal=site;
    // Team messages intentionally carry only X/Z. A ground target at Y=0
    // falsely grants downhill range when the actual ground is raised.
    s.goal.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(site.x,site.z);
    // Owner 2026-12-09 sea rule (Glacial Gap: a north-shore Brush Guard sent to a site on the south landmass
    // was projected onto the nearest shore and stood in the sea band for 10 minutes): for a land-bound group a
    // Brush Guard / guard / assault site no land hull's own area reaches becomes a hold where the group stands,
    // and a reachable site in the sea moves to the nearest dry ground toward the group. O(M) + DryPoint.
    if(mode>1 && templates[s.tmpl].seaDepth>0.f && LandBound(s)) {
        const float depth=templates[s.tmpl].seaDepth;
        auto terrain=ai->GetTerrainManager();
        CCircuitUnit* probe=nullptr; bool reaches=false;
        for(const auto& m:s.members) {
            if(m.rank==Rank::UTILITY) continue;
            auto u=ai->GetTeamUnit(m.id); if(!u || SeaCapable(u->GetCircuitDef()) || u->GetArea()==nullptr) continue;
            if(!probe) probe=u;
            auto at=s.goal; CTerrainManager::CorrectPosition(at);
            if(terrain->CanMoveToPos(u->GetArea(),at)) { probe=u; reaches=true; break; }
        }
        if(probe && !reaches) {
            auto here=s.anchor.x>=0.f ? s.anchor : s.rally;
            if(previousGoal.SqDistance2D(here)>SQUARE(200.f))   // once per new hold, not every heartbeat
                ai->LOG("DEFENSE: unreachable site squad=%i mode=%i site=%.0f,%.0f hold=%.0f,%.0f frame=%i",
                    id,mode,site.x,site.z,here.x,here.z,ai->GetLastFrame());
            s.goal=here;
        }
        if(probe && InSea(s.goal,depth)) {
            auto dry=s.goal;
            if(DryPoint(probe,dry,depth)) s.goal=dry;
        }
        if(mode==2 && target==-2) s.rally=s.goal;
        s.goal.y=terrain->GetAreaData()->GetElevationAt(s.goal.x,s.goal.z);
    }
    // Policy sends this once, after peeling to safety, to actually relocate
    // the formation to an alternate lane rather than only changing its target.
    if(mode==2 && target==-2) { s.rally=s.goal; s.phase=Phase::REPAIR; s.phaseFrame=ai->GetLastFrame(); }
    if(s.route) s.route->SetFormationControl(true);
    return true;
}
int CBattleSquads::DefenseState(int id) const {
    const auto i=squads.find(id); return i==squads.end() ? -1 : i->second.defenseState;
}
AIFloat3 CBattleSquads::Position(int id) const {
    const auto i=squads.find(id); return i==squads.end() ? AIFloat3(-1.f,0.f,-1.f) : i->second.anchor;
}
int CBattleSquads::RepairTarget(int id) const {
    const auto i=squads.find(id);
    if(i==squads.end() || i->second.defenseState!=2) return -1;
    const auto& s=i->second;
    const auto& t=templates[s.tmpl];
    // A growing ball can exceed the old fixed 350-elmo repair radius. Its
    // damaged outer ranks still block full-health departure, so let the crew
    // service the same formation/cohesion envelope used by the controller.
    const float radius=std::max(350.f,t.spacing*std::sqrt(float(s.members.size()))+t.paceTolerance);
    int result=-1; float health=1.f;
    for(const auto& m:i->second.members) {
        auto u=ai->GetTeamUnit(m.id);
        if(u && u->GetTask()==i->second.route && u->GetHealthPercent()<health
            && u->GetPos(ai->GetLastFrame()).SqDistance2D(s.anchor)<SQUARE(radius)) {
            result=m.id; health=u->GetHealthPercent();
        }
    }
    return result;
}
int CBattleSquads::ArtilleryNear(const AIFloat3& at) const {
    int best=-1; float distance=std::numeric_limits<float>::max();
    for(const auto& [id,s]:squads) {
        if(s.defense || s.homeward || s.reserve) continue;   // owner 2026-12-06: a lane reserve keeps its guns
        bool gun=false;
        for(const auto& m:s.members) if(m.rank==Rank::ARTILLERY) { gun=true; break; }
        const float d=s.anchor.SqDistance2D(at);
        if(gun && d<distance) { best=id; distance=d; }
    }
    return best;
}
bool CBattleSquads::HeavyPorc(const AIFloat3& p,float margin) {
    auto w=military->GetRangedWorld(); w->Refresh();
    // Escape probes may overshoot an edge before their caller clamps the
    // destination. Terrain's height lookup requires an in-map coordinate.
    auto probe=p; CTerrainManager::CorrectPosition(probe);
    auto covers=[&](const CRangedWorld::Contact& c) {
        if(!IsHeavy(c,templates)) return false;
        auto at=probe; at.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(at.x,at.z);
        float reach=0.f;
        for(const auto& weapon:w->CapabilitiesFor(c.def).weapons) if(!weapon.fake && (weapon.category&ai->GetLandCategory()))
            reach=std::max(reach,w->Range(weapon,c.pos,at));
        return probe.SqDistance2D(c.pos)<SQUARE(reach+margin+c.radius);
    };
    for(const auto& c:w->Contacts()) if(covers(c)) return true;
    for(const auto& c:w->Ghosts()) if(covers(c)) return true;
    return false;
}

bool CBattleSquads::ReformPoint(const Squad& s,const BattleSquadTemplate& t,const AIFloat3& centre,
    const AIFloat3& goal,int frame,AIFloat3& point) {
    auto terrain=ai->GetTerrainManager(); auto world=military->GetRangedWorld();
    using AreaPtr=decltype(ai->GetTeamUnit(0)->GetArea());
    struct Slot { AreaPtr area; ranged::Point offset; };
    std::vector<Slot> slots; slots.reserve(s.members.size());
    AIFloat3 closest=centre; float nearest=1e30f,radius=0.f,hull=0.f;
    int index=0;
    for(const auto& member:s.members) {
        auto u=ai->GetTeamUnit(member.id); if(!u || u->GetTask()!=s.route) continue;
        const auto offset=defensive::BallOffset(index++,int(s.members.size()),s.forward,t.spacing,t.rowDepth,
            member.rank==Rank::UTILITY ? t.repairBehind*.5f : 0.f);
        slots.push_back({u->GetArea(),offset}); radius=std::max(radius,std::hypot(offset.x,offset.z));
        hull=std::max(hull,world->CapabilitiesFor(u->GetCircuitDef()).radius);
        if(member.enteredPass==s.passFrame) {
            const auto at=u->GetPos(frame); const float distance=at.SqDistance2D(goal);
            if(distance<nearest) { nearest=distance; closest=at; }
        }
    }
    if(slots.empty()) return false;
    radius=std::max(radius+hull,t.spacing*std::sqrt(float(s.members.size())));
    const float shift=radius+t.paceTolerance;
    const auto forward=squad_formation::Toward(P(centre),P(goal),s.forward);
    const ranged::Point directions[]={{0,0},{1,0},{.70710678f,.70710678f},{0,1},{-.70710678f,.70710678f},
        {-1,0},{-.70710678f,-.70710678f},{0,-1},{.70710678f,-.70710678f}};
    const AIFloat3 bases[]={centre,closest};
    float best=1e30f;
    // Rare stationary-cohesion recovery, not a per-member path query. At most
    //18 candidates, O(M+B*(M+C+G)), B<=18; cached terrain and legal contacts
    // only, no engine callbacks or worker borrows. Check every actual slot,
    // including interior cells and trailing utilities, before choosing a ball.
    for(const auto& base:bases) for(const auto& direction:directions) {
        AIFloat3 candidate(base.x+(forward.x*direction.x-forward.z*direction.z)*shift,0.f,
            base.z+(forward.z*direction.x+forward.x*direction.z)*shift);
        auto corrected=candidate; CTerrainManager::CorrectPosition(corrected);
        if(corrected.SqDistance2D(candidate)>1.f || candidate.SqDistance2D(centre)>SQUARE(shift*3.f)) continue;
        bool fits=true;
        for(const auto& slot:slots) {
            AIFloat3 at(candidate.x+slot.offset.x,0.f,candidate.z+slot.offset.z);
            auto inside=at; CTerrainManager::CorrectPosition(inside);
            if(inside.SqDistance2D(at)>1.f || !terrain->CanMoveToPos(slot.area,at)) { fits=false; break; }
        }
        if(!fits) continue;
        const auto unsafe=[&](const CRangedWorld::Contact& c) {
            const auto* known=c.def ? c.def : c.seenDef;
            return known && !known->IsAbleToFly() && c.armed && c.groundRange>0.f
                && candidate.SqDistance2D(c.pos)<SQUARE(c.groundRange+c.radius+radius+t.paceTolerance);
        };
        for(const auto& c:world->Contacts()) if(unsafe(c)) { fits=false; break; }
        if(!fits) continue;
        for(const auto& c:world->Ghosts()) if(unsafe(c)) { fits=false; break; }
        if(!fits || HeavyPorc(candidate,radius+t.heavyMargin)) continue;
        const float score=candidate.SqDistance2D(goal)+candidate.SqDistance2D(centre)*.25f;
        if(score<best) { best=score; point=candidate; }
    }
    return best<1e30f;
}

void CBattleSquads::DecideDefense(Squad& s,const BattleSquadTemplate& t,const AIFloat3& observedCentre,int frame) {
    AIFloat3 centre=observedCentre, cohortCentre(0.f,0.f,0.f);
    const bool brushPass=s.defense>1 && s.defense!=4 && s.passFrame>=0 && s.passFormation>0
        && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL);
    int cohortMembers=0;
    s.defenseState=s.defense==4 ? 4 : 0;
    s.own=0.f;
    int armed=0,fired=0,screenFired=0; float health=1.f,speed=1e6f;
    std::vector<std::pair<AIFloat3,float>> armedHealth;
    std::vector<float> armedReach;
    const bool landBound=t.seaDepth>0.f && LandBound(s);   // owner 2026-12-09 sea rule
    for(auto& m:s.members) {
        auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route) continue;
        if((s.defense==4 || brushPass) && m.enteredPass==s.passFrame) { cohortCentre+=u->GetPos(frame); ++cohortMembers; }
        speed=std::min(speed,military->GetRangedWorld()->CapabilitiesFor(u->GetCircuitDef()).speed);
        health=std::min(health,u->GetHealthPercent());
        if(m.rank==Rank::UTILITY) continue;
        armedHealth.emplace_back(u->GetPos(frame),u->GetHealthPercent());
        armedReach.push_back(u->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND)*t.rangeFraction);
        ++armed; s.own+=u->GetCircuitDef()->GetCostM()*u->GetHealthPercent();
        // Automatic fire does not reliably generate EVENT_WEAPON_FIRED. Poll
        // own cached ground-weapon indices until this member fires once. O(M*W)
        // callbacks at most per decision; no wrappers/allocations per shot.
        if(s.defense>1 && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL)
            && m.enteredPass==s.passFrame && m.countedPass!=s.passFrame) {
            bool shot=u->GetFireFrame()>=s.passFrame;
            if(!shot) for(auto& [index,previous]:m.reloads) {
                const int reload=ai->GetUnitAPI()->GetVisibleWeaponReload(u->GetId(),index);
                if(previous>=0 && reload>previous && reload>frame) shot=true;
                previous=reload;
            }
            if(shot) { m.countedPass=s.passFrame; ++s.firedCount; }
        }
        if(m.rank==Rank::SCREEN && m.enteredPass==s.passFrame && m.countedPass==s.passFrame) ++screenFired;
    }
    fired=s.firedCount;
    // Owner 2026-12-08: a target counts only where an armed member can get within its weapon range by its own
    // movement area (an all-land group skips ships out at sea; amphibious members keep the ships they can
    // reach). Distinct areas of the armed members, O(M) to build; O(A) cached sector lookups per candidate.
    std::vector<std::pair<terrain::SArea*,float>> reachAreas;
    bool reachAny=false;
    for(const auto& m:s.members) {
        if(m.rank==Rank::UTILITY) continue;
        auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route) continue;
        const float range=u->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND)*t.rangeFraction;
        auto* area=u->GetArea();
        if(area==nullptr) { reachAny=true; continue; }
        bool found=false;
        for(auto& [a,r]:reachAreas) if(a==area) { r=std::max(r,range); found=true; break; }
        if(!found) reachAreas.emplace_back(area,range);
    }
    auto hittable=[&](const AIFloat3& p) {
        if(reachAny || reachAreas.empty()) return true;
        for(const auto& [a,r]:reachAreas) if(ai->GetTerrainManager()->CanMobileReachAt(a,p,r)) return true;
        return false;
    };
    // New factory arrivals must catch the moving cohort, not drag its centre
    // back toward the plant during a brush pass or committed assault.
    if(cohortMembers>0) centre=cohortCentre*(1.f/float(cohortMembers));
    // brush_exchange: pass cuts and the repair gate use the median health of the armed hulls with the
    // group (RepairTarget's radius), not the single weakest hull: one badly hurt tank ended every pass,
    // and a straggler outside the crew's reach held the group in repair for minutes (arena 12-06). O(M log M).
    float groupHealth=health;
    if(t.brushExchange>.5f) {
        const float reachR=std::max(350.f,t.spacing*std::sqrt(float(s.members.size()))+t.paceTolerance);
        std::vector<float> hp;
        for(const auto& [at,h]:armedHealth) if(at.SqDistance2D(centre)<SQUARE(reachR)) hp.push_back(h);
        if(!hp.empty()) { std::nth_element(hp.begin(),hp.begin()+hp.size()/2,hp.end()); groupHealth=hp[hp.size()/2]; }
    }
    s.slowestSpeed=speed<1e6f ? speed : 0.f;
    // A cohesion wait holds the last forward waypoint. Clearing its lookahead
    // would pull every destination backwards, then forwards on the next tick,
    // making the ball brake/turn precisely while it should fire in passing.
    if(!brushPass) s.travelDirection={0.f,0.f};
    if(!s.launched) {
        // Owner 2026-12-14 (Rock Jungle AI 14: the Commander Intercept stood 3+ min at its rally under Sheldons it
        // could not reach): shelled for shelled_pull_seconds, the rally moves outside every shooter's shown reach,
        // at most once per shelled_step_seconds. Script launches earlier when the strength allows. O(H x 8).
        int shooter=-1; AIFloat3 shooterPos; float reach=0.f;
        if(ShelledFor(s,t,t.shelledPullSeconds,centre,frame,shooter,shooterPos,reach)
            && frame-s.shellFrame>=int(t.shelledStepSeconds*FRAMES_PER_SEC)) {
            const AIFloat3 out=OutOfShelling(s,t,s.rally);
            s.shellFrame=frame;
            if(out.x>=0.f) {
                ai->LOG("SQUAD: shelled squad=%i team=%i label=%s rally %.0f,%.0f -> %.0f,%.0f shooter=%i at=%.0f,%.0f reach=%.0f shells=%u for=%is frame=%i",
                    s.id,ai->GetTeamId(),s.label.c_str(),s.rally.x,s.rally.z,out.x,out.z,shooter,shooterPos.x,shooterPos.z,reach,
                    unsigned(s.shells.size()),(frame-s.shelledSince)/FRAMES_PER_SEC,frame);
                s.rally=out;
            }
        }
        s.anchor=s.rally; PlaceDefense(s,t,frame,nullptr,false); return;
    }
    auto w=military->GetRangedWorld(); w->Refresh();
    const auto& contacts=w->Contacts();
    const CRangedWorld::Contact* target=nullptr;
    bool unreachableTarget=false;
    float nearest=1e30f, hostile=0.f, defenders=0.f;
    bool defendersKnown=true;
    AIFloat3 search=s.goal;
    if(s.defense==4) search=centre; // clear the frontline while the goal leads to its backline
    if(s.defense==3) {
        const auto guard=squads.find(s.guarding);
        auto leader=s.guarding<=-2 ? ai->GetTeamUnit(-2-s.guarding) : nullptr;
        if(leader) search=leader->GetPos(frame);
        else if(guard!=squads.end()) search=guard->second.anchor;
        else { s.defense=2; s.guarding=-1; }
    }
    w->Nearby(s.defense==1 ? s.goal : search,t.engageRadius,nearby);
    // brush_exchange: heavy porc seen near the search, once per decision. O(C+G) filter, then O(H) per candidate.
    std::vector<const CRangedWorld::Contact*> heavies;
    const bool avoidCovered=t.brushExchange>.5f && (s.defense==2 || s.defense==3);
    float standoff=300.f;
    if(!armedReach.empty()) {
        std::vector<float> r=armedReach;
        std::nth_element(r.begin(),r.begin()+r.size()/2,r.end());
        standoff=std::max(100.f,r[r.size()/2]);
    }
    if(avoidCovered) {
        const float heavyScan=t.engageRadius+2000.f;
        for(const auto& c:contacts) if(IsHeavy(c,templates) && c.pos.SqDistance2D(search)<SQUARE(heavyScan)) heavies.push_back(&c);
        for(const auto& c:w->Ghosts()) if(IsHeavy(c,templates) && c.pos.SqDistance2D(search)<SQUARE(heavyScan)) heavies.push_back(&c);
    }
    const auto underHeavy=[&](const AIFloat3& p) {
        if(heavies.empty()) return false;
        auto at=p; CTerrainManager::CorrectPosition(at);
        at.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(at.x,at.z);
        for(const auto* h:heavies) {
            float reach=0.f;
            for(const auto& weapon:w->CapabilitiesFor(h->def).weapons) if(!weapon.fake && (weapon.category&ai->GetLandCategory()))
                reach=std::max(reach,w->Range(weapon,h->pos,at));
            if(at.SqDistance2D(h->pos)<SQUARE(reach+h->radius)) return true;
        }
        return false;
    };
    for(int i:nearby) {
        const auto& c=contacts[i];
        if(c.pos.SqDistance2D(search)>SQUARE(t.engageRadius)) continue;
        if(s.defense==1 && c.id==s.focus) {
            // Owner 2026-12-18 (Commander Dive trial, Moonshine): a commander on a ledge or among its own buildings
            // sat in a sector the squad's area lacks, so the intercept and the dive ended "patrol over" one second
            // after launch while their guns could hit it from the next sector. Reachable within the squad's
            // median armed reach (standoff) counts as reachable; the per-hull CanEverHit patrol check below still
            // decides whether the squad can actually shoot it.
            if(GroundReachable(s,c.pos,std::max(standoff,t.interceptReachRadius)) || Underwater(c) || InSea(c.pos,t.seaDepth)) target=&c;
            else unreachableTarget=true;
            break;
        }
        if(landBound && InSea(c.pos,t.seaDepth)) continue;   // owner 2026-12-09: sea threats fall to other groups
        const auto* known=c.def ? c.def : c.seenDef;
        if(!known && !c.airDot) defendersKnown=false;
        if(known && known->IsMobile() && known->IsAttacker() && !known->IsAbleToFly()) hostile+=known->GetCostM();
        if(known && !known->IsAbleToFly() && known->IsAttacker()) defenders+=known->GetCostM();
        if(!c.def || c.def->IsAbleToFly() || c.pos.y<-20.f) continue;
        if(!GroundReachable(s,c.pos)) continue;
        if(s.defense==1) continue;
        if(!c.los || (!c.armed && s.defense!=4)) continue;
        if(!hittable(c.pos)) continue;
        if(s.defense==3 && (!c.mobile || c.pos.SqDistance2D(search)>SQUARE(t.guardRadius))) continue;
        // The brush stands on an arc round the target at the majority's firing distance, on our side of it:
        // skip a target whose standoff point there lies under heavy porc too (Swirly Rock headless 12-06:
        // every pass of AI 10 aborted at the start with heavy_porc_goal). O(H) per candidate.
        if(avoidCovered && (underHeavy(c.pos) || underHeavy([&]{
            const auto back=squad_formation::Toward(P(c.pos),P(centre),{1.f,0.f});
            return AIFloat3(c.pos.x+back.x*standoff,0.f,c.pos.z+back.z*standoff); }()))) continue;
        // Commanders receive higher target priority; individual preferred-fire
        // commands below still wait for that hull's true weapon range.
        const float d=c.pos.SqDistance2D(centre)*(CRangedWorld::CommanderContact(c)?t.commanderPriority:1.f)
            +(s.defense==4 ? (c.armed?0.f:1e8f) : (c.mobile?0.f:1000000.f));
        if(d<nearest) { target=&c; nearest=d; }
    }
    // Owner 2026-12-07 move cap: Brush Guard and Frontline Assault go looking for enemies. A known enemy
    // within seek_radius of the group (seen, radar-identified or a ghost structure) is a target too; armed
    // ones first, the nearest wins. O(K+G) over the local query and the ghost list, once per decision.
    const bool capped=t.moveCapSeconds>0.f && s.defense>1;
    // Enemy porc protection (enemy_porc_margin). Owner 2026-12-07 follow-up: only the heavy porc list
    // (brush_guard heavy_porc: Pulsar, Bulwark, Bastion, Persecutor, Rattlesnake, Eviscerator) is avoided;
    // Brush Guard fights and patrols outside their reach and trades with everything else, other porc included.
    std::vector<const CRangedWorld::Contact*> enemyPorc;
    const bool porcRule=capped && s.defense==2 && t.enemyPorcMargin>=0.f;
    if(porcRule) {
        const float scan=std::max(t.seekRadius,t.engageRadius)+2500.f;
        for(const auto& c:contacts) if(IsHeavy(c,templates) && c.groundRange>0.f && c.pos.SqDistance2D(centre)<SQUARE(scan)) enemyPorc.push_back(&c);
        for(const auto& c:w->Ghosts()) if(IsHeavy(c,templates) && c.groundRange>0.f && c.pos.SqDistance2D(centre)<SQUARE(scan)) enemyPorc.push_back(&c);
    }
    const auto porcCovered=[&](const AIFloat3& p) {
        for(const auto* c:enemyPorc) if(p.SqDistance2D(c->pos)<SQUARE(c->groundRange+c->radius+t.enemyPorcMargin)) return true;
        return false;
    };
    if(porcRule) { target=nullptr; nearest=1e30f; }  // Brush Guard re-picks below: only enemies outside heavy porc reach
    if(capped && s.defense!=3 && (t.seekRadius>0.f || porcRule)) {
        auto consider=[&](const CRangedWorld::Contact& c) {
            const bool local=c.pos.SqDistance2D(search)<=SQUARE(t.engageRadius);
            if(!local && c.pos.SqDistance2D(centre)>SQUARE(t.seekRadius)) return;
            if(!c.def || c.def->IsAbleToFly() || c.pos.y<-20.f
                || !GroundReachable(s,c.pos) || (landBound && InSea(c.pos,t.seaDepth))) return;
            if(s.defense!=4 && !c.armed && c.mobile) return;
            if(!hittable(c.pos)) return;
            if(porcRule) {
                // Anything outside heavy porc reach, with our firing slot outside it too; heavy porc itself
                // is never a Brush Guard target.
                if(IsHeavy(c,templates)) return;
                if(porcCovered(c.pos)) return;
                const auto back=squad_formation::Toward(P(c.pos),P(centre),{1.f,0.f});
                if(porcCovered(AIFloat3(c.pos.x+back.x*standoff,0.f,c.pos.z+back.z*standoff))) return;
            }
            if(avoidCovered && (underHeavy(c.pos) || underHeavy([&]{
                const auto back=squad_formation::Toward(P(c.pos),P(centre),{1.f,0.f});
                return AIFloat3(c.pos.x+back.x*standoff,0.f,c.pos.z+back.z*standoff); }()))) return;
            const float d=c.pos.SqDistance2D(centre)*(CRangedWorld::CommanderContact(c)?t.commanderPriority:1.f)
                +(c.armed ? 0.f : 4000000.f);
            if(d<nearest) { target=&c; nearest=d; }
        };
        for(int i:nearby) consider(contacts[i]);
        seekBuffer.clear();
        if(t.seekRadius>0.f) w->Nearby(centre,t.seekRadius,seekBuffer);
        for(int i:seekBuffer) consider(contacts[i]);
        for(const auto& c:w->Ghosts()) if(c.armed || !c.mobile) consider(c);
    }
    const auto& base=ai->GetSetupManager()->GetBasePos();
    if(s.defense==1) {
        if(unreachableTarget) {
            s.defenseState=7;
            if(t.log>0.f && frame>=s.nextLog) {
                s.nextLog=frame+10*FRAMES_PER_SEC;
                ai->LOG("DEFENSE: intercept ignores unreachable target squad=%i target=%i goal=%.0f,%.0f frame=%i",
                    s.id,s.focus,s.goal.x,s.goal.z,frame);
            }
            return;
        }
        if(target) s.goal=target->pos;
        // An underwater commander: hold the shore patrol (state 6) with no ATTACK or priority target, instead
        // of every land hull standing at the water's edge firing at what it can never hit.
        s.focusUnderwater=target && (Underwater(*target) || InSea(target->pos,t.seaDepth));   // owner 2026-12-09 sea rule
        if(s.focusUnderwater) {
            target=nullptr;
            if(s.unreachableSince<0) {
                s.unreachableSince=frame;
                ai->LOG("DEFENSE: intercept patrol squad=%i target=%i underwater frame=%i",s.id,s.focus,frame);
            }
        }
        // Reuse raider reachability: actual connected firing stands, height
        // and blocked shot lines. Cached per def/area/approach/target cell,
        // with the existing global per-frame probe budget. UNKNOWN cannot
        // prove access or expire a group; a traded bot may restore access.
        auto* observedDef=target ? (target->def ? target->def : target->seenDef) : nullptr;
        const float aim=observedDef ? observedDef->GetHeight()*.5f : 16.f;
        bool accessible=false,unknown=false;
        for(const auto& m:s.members) {
            if(s.focusUnderwater) break;
            auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route || m.rank==Rank::UTILITY) continue;
            // Patrol when this hull cannot follow the commander's terrain,
            // even if a downhill gun could reach it from a distant shelf.
            // Patrol placement below retains in-range preferred fire. Using
            // weapon range here confused a possible shot with a chase route.
            if(!ai->GetTerrainManager()->CanReachAt(u,s.goal,std::max(standoff,t.interceptReachRadius))) continue;   // same tolerance as the focus check above
            const auto reach=ai->GetBattle()->CanEverHit(u->GetCircuitDef(),u->GetArea(),u->GetPos(frame),s.goal,aim,t.rangeFraction);
            if(reach==CBattleAnalysis::ShotReach::OK) { accessible=true; break; }
            if(reach==CBattleAnalysis::ShotReach::UNKNOWN) unknown=true;
        }
        if(accessible) s.unreachableSince=-1;
        else if(!unknown) {
            if(s.unreachableSince<0) {
                s.unreachableSince=frame;
                ai->LOG("DEFENSE: intercept patrol squad=%i target=%i frame=%i",s.id,s.focus,frame);
            }
            s.defenseState=frame-s.unreachableSince>=t.interceptPatrolSeconds*FRAMES_PER_SEC ? 7 : 6;
        } else if(s.unreachableSince>=0) s.defenseState=6;
        s.forward=squad_formation::Toward(P(centre),P(s.goal),s.forward);
        bool covered=false;
        // Only retreat behind substantial static cover stops pursuit. Owner 2026-12-15 (All That Simmers:
        // the commander sat at 534 hp beside a Twin Guard while three intercepts held 1,000+ back): cover
        // is a heavy defence only, the templates' heavy_porc lists (IsHeavy); light turrets never stop it.
        // ignored_cover still exempts a def even if it is listed heavy. Same O(contacts+ghosts) scan.
        const auto towardsHome=squad_formation::Toward(P(s.goal),P(base),{-s.forward.x,-s.forward.z});
        const bool retreating=target && target->velocity.x*towardsHome.x+target->velocity.z*towardsHome.z<-.05f;
        bool staticCover=false;
        auto cover=[&](const CRangedWorld::Contact& c) {
            if(IsHeavy(c,templates) && !std::binary_search(t.ignoredCover.begin(),t.ignoredCover.end(),c.def->GetId())
                && c.pos.SqDistance2D(s.goal)<SQUARE(c.groundRange+c.radius)) staticCover=true;
        };
        for(const auto& c:contacts) cover(c);
        for(const auto& c:w->Ghosts()) cover(c);
        const bool advancing=target && target->velocity.x*towardsHome.x+target->velocity.z*towardsHome.z>.05f;
        covered=staticCover && (retreating || (s.order==battle_group::Order::HOLD && !advancing));
        if(target) s.order=covered ? battle_group::Order::HOLD : battle_group::Order::ATTACK;
        s.anchor=centre;
        if(t.log>0.f && frame>=s.nextLog) {
            s.nextLog=frame+10*FRAMES_PER_SEC;
            ai->LOG("DEFENSE: intercept squad=%i target=%i contact=%i cover=%i centre=%.0f,%.0f goal=%.0f,%.0f access=%i unknown=%i frame=%i",
                s.id,s.focus,int(target!=nullptr),int(covered),centre.x,centre.z,s.goal.x,s.goal.z,int(accessible),int(unknown),frame);
        }
        if(covered) { PlaceDefense(s,t,frame,nullptr,false); return; }
        // A ring around stale fog coordinates can remain outside LOS forever.
        // Seek the last legal sighting itself until contact is regained; then
        // immediately restore each hull's true maximum firing distance. No
        // unseen-id target or unseen position is consulted for this search.
        s.target=target && target->los ? target->id : -1;
        if(!target) { s.anchor=s.goal; PlaceDefense(s,t,frame,nullptr,false); }
        else PlaceDefense(s,t,frame,&target->pos,true);
        return;
    }
    // Count remembered static defense at full metal value as well. Contacts
    // and ghosts are disjoint snapshots; unseen mobile ids never receive fire.
    for(const auto& c:w->Ghosts()) if(c.armed && c.pos.SqDistance2D(search)<=SQUARE(t.engageRadius)) defenders+=c.cost;
    if(s.defense!=4 && defensive::Breakthrough(s.own,defenders,t.breakthroughRatio,
        defendersKnown && (s.phase==Phase::GATHER || s.phase==Phase::REPAIR || s.phase==Phase::GUARD)
            && health>=t.repairDone)) {
        s.defense=4; s.defenseState=4; s.phase=Phase::ASSAULT;
        s.label="Frontline Assault"; s.guarding=-1;
        s.passFrame=frame;
        for(auto& m:s.members) m.enteredPass=frame;
        ai->LOG("DEFENSE: breakthrough squad=%i own=%.0f defenders=%.0f ratio=%.2f members=%u frame=%i",
            s.id,s.own,defenders,t.breakthroughRatio,unsigned(s.members.size()),frame);
    }
    const float formationRadius=t.spacing*std::sqrt(float(s.members.size()));
    // Pace the current pass's cohort, not a stream of recruits still travelling
    // from the factory. Collision nudges within the compact ball do not require
    // exact slot arrival; otherwise a crowded row can deadlock the whole group.
    auto step=[&](const AIFloat3& goal) {
        const float distance=Dist(s.anchor,goal);
        bool lag=false; int lagging=-1, lagCount=0, checked=0;
        const bool tolerant=t.brushExchange>.5f && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP);
        const float cohesion=t.paceTolerance+t.spacing*std::sqrt(float(s.members.size()))*.5f;
        for(const auto& m:s.members) { auto u=ai->GetTeamUnit(m.id);
            const bool incoming=m.enteredPass!=s.passFrame && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL || s.defense==4);
            // Utility slots deliberately trail the ball. Their assigned rear
            // offset must not deadlock the anchor's cohesion wait (heavy arena).
            const float lead=std::min(s.slowestSpeed*1.5f,t.paceTolerance*.6f);
            const float allowed=cohesion+lead+(m.rank==Rank::UTILITY ? t.repairBehind*.5f : 0.f);
            if(!incoming && u && u->GetTask()==s.route) {
                const auto at=u->GetPos(frame);
                const float slotDistance=m.sent.x>=0.f ? Dist(at,m.sent) : 1e30f;
                ++checked;
                if(defensive::WaitForCohesion(Dist(at,s.anchor),allowed,slotDistance,std::max(32.f,t.spacing))) {
                    if(lagging<0) lagging=m.id;
                    ++lagCount;
                    if(!tolerant) { lag=true; break; }
                }
            }
        }
        // brush_exchange: during an approach or sweep only a quarter of the cohort lagging waits/reforms the
        // ball; a lone straggler (arena 12-06: four approaches in a row reformed for one tank) catches up.
        if(tolerant && lagCount>0 && lagCount*4>=std::max(1,checked)) lag=true;
        if(lag && s.defense!=4) {
            bool exposed=false;
            for(int i:nearby) {
                const auto& c=contacts[i];
                const auto* known=c.def ? c.def : c.seenDef;
                if(known && !known->IsAbleToFly() && c.armed && c.groundRange>0.f
                    && centre.SqDistance2D(c.pos)<SQUARE(c.groundRange+c.radius+formationRadius+t.paceTolerance)) { exposed=true; break; }
            }
            if(exposed) {
                // A cohesion pause under enemy guns concentrates their fire.
                // Keep the brush/exit moving; health and the original casualty
                // budget still cut the pass. Reform the ball at safety.
                if(s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL) lag=false;
            }
        }
        if(!lag) s.waitSince=-1;
        else {
            if(s.waitSince<0) s.waitSince=frame;
            if(frame-s.waitSince>=std::max(1,int(t.waitSeconds*FRAMES_PER_SEC))) {
                s.waitSince=frame;
                // Collision nudges and circling can have nonzero velocity
                // indefinitely without catching the ball. Recover a sustained
                // cohesion wait, not only a hull reporting exact standstill.
                if(ReformPoint(s,t,centre,goal,frame,s.reformGoal)) {
                    s.reforming=true; s.anchor=s.reformGoal; s.travelDirection={0.f,0.f};
                    ai->LOG("DEFENSE: reform squad=%i stuck=%i rally=%.0f,%.0f frame=%i",s.id,lagging,s.reformGoal.x,s.reformGoal.z,frame);
                }
                else if(t.log>0.f) ai->LOG("DEFENSE: cohesion squad=%i stuck=%i no_safe_reform=1 frame=%i",s.id,lagging,frame);
            }
        }
        const float travel=lag?0.f:std::min(distance,std::max(1.f,speed)*t.period);
        const auto dir=squad_formation::Toward(P(s.anchor),P(goal),s.forward);
        s.anchor=AIFloat3(s.anchor.x+dir.x*travel,0.f,s.anchor.z+dir.z*travel);
        if(travel>0.f) s.travelDirection=dir;
        return travel;
    };
    const float capLead=std::max(1.f,s.slowestSpeed)*std::max(1.f,t.moveCapSeconds)*1.2f;
    // One capped leg toward to: as far as the slowest hull walks in a little over one cap period.
    const auto leg=[&](const AIFloat3& from,const AIFloat3& to) {
        const float d=Dist(from,to);
        if(d<=capLead) return to;
        const auto dir=squad_formation::Toward(P(from),P(to),s.forward);
        AIFloat3 p(from.x+dir.x*capLead,0.f,from.z+dir.z*capLead); CTerrainManager::CorrectPosition(p);
        return p;
    };
    const auto capLog=[&](const char* mode) {
        if(t.log>0.f && frame>=s.nextLog) {
            s.nextLog=frame+10*FRAMES_PER_SEC;
            ai->LOG("DEFENSE: seek squad=%i mode=%s phase=%i armed=%i centre=%.0f,%.0f anchor=%.0f,%.0f goal=%.0f,%.0f target=%i ghost=%i own=%.0f hostile=%.0f hp=%.2f orders_engage=%i orders_move=%i frame=%i",
                s.id,mode,int(s.phase),armed,centre.x,centre.z,s.anchor.x,s.anchor.z,s.goal.x,s.goal.z,
                target ? target->id : -1,int(target && target->ghost),s.own,hostile,groupHealth,s.ordersEngage,s.ordersMove,frame);
            s.ordersEngage=0; s.ordersMove=0;
        }
    };
    if(capped && s.defense==4) {
        s.reforming=false; s.travelDirection={0.f,0.f};
        s.defenseState=target ? 4 : 5; s.target=target ? target->id : -1;
        s.forward=squad_formation::Toward(P(centre),P(target?target->pos:s.goal),s.forward);
        if(target) { s.anchor=centre; capLog("assault_engage"); PlaceDefense(s,t,frame,&target->pos,true); }
        else { s.anchor=leg(centre,s.goal); capLog("assault_advance"); PlaceDefense(s,t,frame,nullptr,false); }
        return;
    }
    if(s.defense==4) {
        // Same route and membership, now a committed frontline attacker.
        // Clear armed defenders before economy; script advances the lane goal
        // and chains adjacent backlines only after the current lane is cleared.
        s.defenseState=target ? 4 : 5; s.target=target ? target->id : -1;
        s.forward=squad_formation::Toward(P(centre),P(target?target->pos:s.goal),s.forward);
        if(s.reforming) {
            float furthest=0.f;
            for(const auto& m:s.members) if(m.enteredPass==s.passFrame) {
                auto u=ai->GetTeamUnit(m.id); if(u && u->GetTask()==s.route) furthest=std::max(furthest,Dist(u->GetPos(frame),s.reformGoal));
            }
            s.anchor=s.reformGoal;
            PlaceDefense(s,t,frame,target ? &target->pos : nullptr,false);
            if(defensive::Reformed(Dist(centre,s.reformGoal),furthest,t.paceTolerance,formationRadius)) { s.reforming=false; s.waitSince=-1; }
        }
        else if(target) { s.anchor=centre; PlaceDefense(s,t,frame,&target->pos,true); }
        else { step(s.goal); PlaceDefense(s,t,frame,nullptr,false); }
        if(t.log>0.f && frame>=s.nextLog) {
            s.nextLog=frame+10*FRAMES_PER_SEC;
            ai->LOG("DEFENSE: assault squad=%i armed=%i anchor=%.0f,%.0f centre=%.0f,%.0f goal=%.0f,%.0f target=%i frame=%i",
                s.id,armed,s.anchor.x,s.anchor.z,centre.x,centre.z,s.goal.x,s.goal.z,target ? target->id : -1,frame);
        }
        return;
    }
    auto capturePass=[&]() {
        s.passSwept=false;
        s.passFrame=frame; s.passSize=armed; s.passLost=0; s.firedCount=0; fired=0;
        s.passFormation=0;
        for(auto& m:s.members) { auto u=ai->GetTeamUnit(m.id);
            if(u && u->GetTask()==s.route) {
                m.enteredPass=frame; m.reloads.clear();
                m.passSlot=s.passFormation++;
                if(m.rank!=Rank::UTILITY) for(const auto& gun:w->CapabilitiesFor(u->GetCircuitDef()).weapons)
                    if(!gun.fake && (gun.category&ai->GetLandCategory()))
                        m.reloads.emplace_back(gun.index,ai->GetUnitAPI()->GetVisibleWeaponReload(u->GetId(),gun.index));
            }
        }
    };
    auto phase=[&](Phase next,const char* why) {
        if(next==s.phase) return;
        ai->LOG("DEFENSE: squad=%i phase=%i->%i why=%s armed=%i fired=%i pass=%i lost=%i minhp=%.3f hp=%.3f frame=%i",s.id,int(s.phase),int(next),why,armed,fired,s.passSize,s.passLost,health,groupHealth,frame);
        s.phase=next; s.phaseFrame=frame;
        if(next==Phase::REPAIR) {
            s.passFormation=0;
            if(s.passSwept) ai->LOG("DEFENSE: swipe returned squad=%i pass=%i frame=%i",s.id,s.passFrame,frame);
        }
        if(next==Phase::APPROACH) {
            capturePass();
            s.peelTarget=target ? target->pos : s.goal;
            s.entryPlanned=false; s.entryComplete=false;
            s.arcBack=squad_formation::Toward(P(s.peelTarget),P(centre),{-s.forward.x,-s.forward.z});
            s.arcSign=defensive::ExitSide(s.arcBack,P(centre),P(CTerrainManager::GetTerrainCenter()));
            s.arcAngle=0.f;
            // Translate the ball through the arc without constantly rotating
            // its slots toward the target. Different hulls become closest;
            // the same front row must not absorb every exchange in a pass.
            s.forward=squad_formation::Toward(P(centre),P(target ? target->pos : s.goal),s.forward);
        }
        if(next==Phase::SWEEP) {
            s.passSwept=true;
            // Firing can begin before the centre reaches its tangent point.
            // Keep that straight leg; do not replace it with a premature
            // radial/tangential corner when the leading tank shoots.
            s.swipeStartAngle=s.arcAngle;
        }
        if(next==Phase::PEEL) {
            const bool emergency=s.passFormation==0;
            // A heavy-porc escape may precede the first swipe. Capture that
            // cohort too: otherwise every new recruit shares the -1 epoch,
            // enters cohesion waits and can keep the escape from finishing.
            if(emergency) capturePass();
            if(emergency) s.peelTarget=target ? target->pos : s.goal;
            s.arcBack=squad_formation::Toward(P(s.peelTarget),P(centre),{1.f,0.f});
            if(emergency) s.arcSign=defensive::ExitSide(s.arcBack,P(centre),P(CTerrainManager::GetTerrainCenter()));
            s.peelRadius=Dist(centre,s.peelTarget);
            s.peelDistance=0.f;
            s.anchor=centre;
            s.travelDirection={-s.arcBack.z*s.arcSign,s.arcBack.x*s.arcSign};
        }
    };
    if(s.phase==Phase::GATHER) phase(Phase::REPAIR,"launch");
    // Owner 2026-12-18 (cut_hold_ratio / repair_skip_ratio, BattleSquads.h): a squad far heavier than the armed
    // ground near its site fights through losses and returns from repair without walking home. O(1): own and
    // defenders are this decision's sums.
    // defenders 0 with losses = unseen shooters: keep the old loss rule there.
    const bool overwhelming=t.cutHoldRatio>0.f && defenders>0.f && s.own>=defenders*t.cutHoldRatio;
    const bool pressOn=t.repairSkipRatio>0.f && s.own>=defenders*t.repairSkipRatio && groupHealth>=t.repairSkipHealth;
    if(s.phase==Phase::SWEEP || s.phase==Phase::APPROACH) {
        // Reinforcements must not conceal casualties taken during this pass.
        if(overwhelming) { if(groupHealth<t.brushHurt) phase(Phase::PEEL,"hurt"); }
        else if(defensive::CutPass(s.passSize,s.passSize-s.passLost,groupHealth,t.brushLoss,t.brushHurt)) phase(Phase::PEEL,"losses");
    }
    const bool guardThreat=s.defense==3 && target;
    bool blocked=false;
    if(!guardThreat && HeavyPorc(s.anchor,t.heavyMargin+t.spacing*std::sqrt(float(s.members.size())))) {
        blocked=true;
        s.defenseState=1; phase(Phase::PEEL,"heavy_porc_anchor");
    }
    // A repair centre can be outside a gun's range while its front row is
    // still taking fire. Use the existing local contact query, including the
    // ball's radius and cohesion allowance, rather than waiting for full
    // health at an unsafe fixed rally. No new world scan or engine callback.
    const auto repairThreat=[&](const AIFloat3& point) {
        for(int i:nearby) {
            const auto& c=contacts[i];
            const auto* known=c.def ? c.def : c.seenDef;
            if(!known || known->IsAbleToFly() || !c.armed || c.groundRange<=0.f) continue;
            const float reach=c.groundRange+c.radius+formationRadius+t.paceTolerance;
            if(point.SqDistance2D(c.pos)<SQUARE(reach)) return true;
        }
        return false;
    };
    // retreat_porc_behind: our lane's porc front, cached 10 s. Progress is measured along home -> site.
    const auto laneAxis=squad_formation::Toward(P(base),P(s.goal.x>=0.f ? s.goal : centre),{s.forward.x,s.forward.z});
    const auto progressOf=[&](const AIFloat3& p) { return (p.x-base.x)*laneAxis.x+(p.z-base.z)*laneAxis.z; };
    const auto clampRally=[&](AIFloat3& rally) {
        if(!capped || t.retreatPorcBehind<0.f) return;
        if(frame-s.porcFrontFrame>=10*FRAMES_PER_SEC) {
            s.porcFrontFrame=frame; s.frontProgress=-1.f;
            const float siteProgress=progressOf(s.goal.x>=0.f ? s.goal : centre);
            for(const auto& kv:ai->GetTeamUnits()) {
                CCircuitUnit* own=kv.second;
                if(!own || !own->IsFinished()) continue;
                const CCircuitDef* d=own->GetCircuitDef();
                if(!d || d->IsMobile() || !d->IsAttacker()) continue;
                const auto at=own->GetPos(frame);
                const float along=progressOf(at);
                const float lateral=std::fabs((at.x-base.x)*laneAxis.z-(at.z-base.z)*laneAxis.x);
                if(lateral>t.porcLaneWidth || along>siteProgress+1500.f) continue;
                s.frontProgress=std::max(s.frontProgress,along);
            }
        }
        if(s.frontProgress<0.f) return;
        const float minProgress=s.frontProgress-t.retreatPorcBehind;
        const float at=progressOf(rally);
        if(at<minProgress) {
            rally.x+=laneAxis.x*(minProgress-at); rally.z+=laneAxis.z*(minProgress-at);
            CTerrainManager::CorrectPosition(rally);
        }
    };
    if(capped) {
        s.reforming=false; s.travelDirection={0.f,0.f}; s.waitSince=-1;
        // Engaged (APPROACH) with nothing left to fight: hold where we are and look again.
        if((s.phase==Phase::APPROACH || s.phase==Phase::SWEEP) && !target) {
            if(!repairThreat(centre)) s.rally=centre;
            phase(Phase::REPAIR,"no_target");
        }
        if(s.phase==Phase::SWEEP) s.phase=Phase::APPROACH;
        if(s.phase==Phase::PEEL) {
            // One retreat leg away from the fight (repair_behind x 1.5), pushed out of known guns and heavy
            // porc toward home; chosen once on entry (phase() zeroes peelDistance).
            if(s.peelDistance<=0.f) {
                const auto from=target ? target->pos : s.peelTarget;
                const auto away=squad_formation::Toward(P(from),P(centre),{-s.forward.x,-s.forward.z});
                const auto home=squad_formation::Toward(P(centre),P(base),{-s.forward.x,-s.forward.z});
                AIFloat3 rally(centre.x+away.x*t.repairBehind*1.5f,0.f,centre.z+away.z*t.repairBehind*1.5f);
                CTerrainManager::CorrectPosition(rally);
                for(int n=0;n<8 && (repairThreat(rally) || HeavyPorc(rally,t.heavyMargin+formationRadius));++n) {
                    rally.x+=home.x*t.repairBehind*.5f; rally.z+=home.z*t.repairBehind*.5f;
                    CTerrainManager::CorrectPosition(rally);
                }
                clampRally(rally);
                s.rally=rally; s.peelDistance=1.f;
            }
            s.anchor=s.rally;
            if(Dist(centre,s.rally)<t.paceTolerance+formationRadius || frame-s.phaseFrame>=int(2.f*t.moveCapSeconds*FRAMES_PER_SEC))
                phase(Phase::REPAIR,"peel_done");
        }
        if(s.phase==Phase::REPAIR) {
            s.defenseState=2;
            const auto home=squad_formation::Toward(P(centre),P(base),{-s.forward.x,-s.forward.z});
            for(int n=0;!pressOn && n<8 && repairThreat(s.rally);++n) {
                s.rally.x+=home.x*t.repairBehind*.5f; s.rally.z+=home.z*t.repairBehind*.5f;
                CTerrainManager::CorrectPosition(s.rally);
            }
            clampRally(s.rally);  // owner: never more than retreat_porc_behind behind our lane's porc front
            s.anchor=s.rally;
            const bool healthy=groupHealth>=t.repairDone || pressOn;
            if(healthy && target && (s.defense==3 || s.own>=hostile*t.advantageEnter)) phase(Phase::APPROACH,"engage");
            else if(healthy && !target && s.defense==3) phase(Phase::GUARD,"repaired_guard");
            else if(healthy && !target && s.defense==2 && s.goal.x>=0.f) {
                // Nothing in sight: walk to the pressure site to look for it, one capped leg at a time.
                const auto next=leg(centre,s.goal);
                if(!HeavyPorc(next,t.heavyMargin+formationRadius) && !repairThreat(next)) { s.rally=next; s.anchor=next; }
            }
        }
        if(s.phase==Phase::GUARD) {
            s.defenseState=3;
            const auto back=squad_formation::Toward(P(search),P(base),{1.f,0.f});
            AIFloat3 goal(search.x+back.x*t.repairBehind,0.f,search.z+back.z*t.repairBehind);
            for(int n=0;n<8 && HeavyPorc(goal,t.heavyMargin+formationRadius);++n) {
                goal.x+=back.x*t.repairBehind*.5f; goal.z+=back.z*t.repairBehind*.5f;
            }
            CTerrainManager::CorrectPosition(goal);
            s.anchor=goal;
            if(target) phase(Phase::APPROACH,"guard_target");
        }
        s.target=target ? target->id : -1;
        if(blocked) s.defenseState=1;
        if(s.phase==Phase::APPROACH && target) {
            // The engagement block: every hull to its own firing slot on our side of the target.
            s.forward=squad_formation::Toward(P(centre),P(target->pos),s.forward);
            s.anchor=centre;
            capLog("engage");
            PlaceDefense(s,t,frame,&target->pos,true);
            return;
        }
        capLog(s.phase==Phase::PEEL ? "retreat" : s.phase==Phase::GUARD ? "guard" : "seek");
        PlaceDefense(s,t,frame,nullptr,false);
        return;
    }
    if(s.phase==Phase::PEEL && !s.reforming) {
        // Outward spiral continues the swipe, rather than reversing through
        // the enemy. Heading is fixed for the pass; the radius opens to repair.
        const auto p0=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,s.peelDistance,t.repairBehind,s.arcSign);
        const auto p1=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,s.peelDistance+1.f,t.repairBehind,s.arcSign);
        const float derivative=std::max(.1f,std::hypot(p1.x-p0.x,p1.z-p0.z));
        const float increment=std::max(1.f,speed)*t.period/derivative;
        const float next=s.peelDistance+increment;
        const auto arc=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,next,t.repairBehind,s.arcSign);
        AIFloat3 safe(arc.x,0.f,arc.z); CTerrainManager::CorrectPosition(safe);
        const auto home=squad_formation::Toward(P(centre),P(base),{-s.forward.x,-s.forward.z});
        // Under heavy porc, exit straight toward home until a safe arc exists.
        if(HeavyPorc(safe,t.heavyMargin+formationRadius)) {
            safe=AIFloat3(centre.x+home.x*t.repairBehind,0.f,centre.z+home.z*t.repairBehind);
            for(int n=0;n<8 && HeavyPorc(safe,t.heavyMargin+formationRadius);++n) { safe.x+=home.x*t.repairBehind; safe.z+=home.z*t.repairBehind; }
            CTerrainManager::CorrectPosition(safe);
        }
        const float remaining=Dist(s.anchor,safe);
        s.peelDistance+=increment*step(safe)/std::max(1.f,remaining);
        if(s.peelDistance>=t.repairBehind*2.f && Dist(centre,safe)<t.paceTolerance && !repairThreat(safe)) { s.rally=safe; phase(Phase::REPAIR,"peel_done"); }
    }
    if(s.phase==Phase::REPAIR) {
        s.defenseState=2;
        const auto home=squad_formation::Toward(P(centre),P(base),{-s.forward.x,-s.forward.z});
        // Bounded O(8*K) local checks. This also handles a fresh damaged
        // muster or an enemy that follows the completed outward arc.
        for(int n=0;!pressOn && n<8 && repairThreat(s.rally);++n) {
            s.rally.x+=home.x*t.repairBehind*.5f;
            s.rally.z+=home.z*t.repairBehind*.5f;
            CTerrainManager::CorrectPosition(s.rally);
        }
        // This is a gather destination after leaving combat. Holding a moving
        // virtual anchor for scattered members prevents those same members
        // from ever receiving the actual rally. Arrival/full-health gates
        // still precede the next paced combat pass.
        s.anchor=s.rally;
        if((groupHealth>=t.repairDone || pressOn) && Dist(centre,s.rally)<t.paceTolerance && (target || s.defense==2)
            && (s.defense==3 || s.own>=hostile*t.advantageEnter)) {
            const auto back=squad_formation::Toward(P(target ? target->pos : s.goal),P(centre),{1.f,0.f});
            s.arcBack=back;
            phase(Phase::APPROACH,"repaired");
        }
        if(groupHealth>=t.repairDone && Dist(centre,s.rally)<t.paceTolerance && !target && s.defense==3) phase(Phase::GUARD,"repaired_guard");
    }
    if(s.defense==3 && !target && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP)) { phase(Phase::PEEL,"guard_no_target"); }
    if(s.phase==Phase::GUARD) {
        s.defenseState=3;
        const auto back=squad_formation::Toward(P(search),P(base),{1.f,0.f});
        AIFloat3 goal(search.x+back.x*t.repairBehind,0.f,search.z+back.z*t.repairBehind);
        for(int n=0;n<8 && HeavyPorc(goal,t.heavyMargin+formationRadius);++n) {
            goal.x+=back.x*t.repairBehind*.5f; goal.z+=back.z*t.repairBehind*.5f;
        }
        CTerrainManager::CorrectPosition(goal);
        if(!HeavyPorc(goal,t.heavyMargin+formationRadius)) step(goal);
        if(target) phase(Phase::APPROACH,"guard_target");
    }
    if(s.phase==Phase::SWEEP && !target) phase(Phase::PEEL,"no_target");
    // Turn on the first tank's shot, rather than a support missile at much
    // longer range or a late centre arrival after the lead ranks are damaged.
    // Tangential entry and queued continuations keep this turn moving.
    // screenFired was counted this tick against the previous pass when APPROACH began on this same tick
    // (REPAIR->APPROACH): that stale count started the sweep at the repair rally and the whole pass ran out of
    // range, unfired (Swirly Rock headless 12-06). Only a shot of this pass counts.
    if(s.phase==Phase::APPROACH && target && screenFired>0 && s.phaseFrame!=frame) phase(Phase::SWEEP,"screen_fired");
    // A pressure report can lie just beyond LOS from the repair rally. Seek
    // firing distance of that legal observation; never require LOS before
    // leaving the rally, or the group can wait forever without reacquiring it.
    // Freeze the legal contact position for one brush, independently of fire
    // target selection. Retargeting individual hulls must not jerk the whole
    // movement curve across a moving enemy line on every decision.
    const AIFloat3* approach=(s.phase==Phase::APPROACH || s.phase==Phase::SWEEP) ? &s.peelTarget : nullptr;
    if(approach && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP)) {
        // Furthest anchor from which a strict majority can shoot. Placing a
        // whole ball at the shortest gun's range leaves its rear half unable
        // to fire; subtracting the ball's depth instead dives the front. The
        // median feasible anchor preserves the greatest range for the pass.
        if(!s.entryPlanned) {
        std::vector<float> radii;
        radii.reserve(s.members.size());
        const int width=std::max(1,int(std::ceil(std::sqrt(float(s.passFormation)))));
        const float rows=std::ceil(float(s.passFormation)/float(width));
        const auto dir=defensive::Arc({0.f,0.f},s.arcBack,1.f,s.arcAngle);
        for(const auto& m:s.members) {
            auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route) continue;
            if(m.enteredPass!=s.passFrame || m.passSlot<0) continue;
            const int slot=m.passSlot;
            const float lateral=(float(slot%width)-float(width-1)*.5f)*t.spacing;
            const float back=(float(slot/width)-(rows-1.f)*.5f)*t.rowDepth;
            if(m.rank==Rank::UTILITY) continue;
            const float reach=StandoffFor(u,*approach,dir,t.rangeFraction);
            const ranged::Point offset{-s.forward.z*lateral-s.forward.x*back,s.forward.x*lateral-s.forward.z*back};
            radii.push_back(defensive::AnchorRadius(reach,offset,dir));
        }
        std::sort(radii.begin(),radii.end(),std::greater<float>());
        const size_t majority=radii.empty() ? 0 : std::min(radii.size()-1,size_t(s.passSize/2));
            s.peelRadius=radii.empty() ? 64.f : std::max(64.f,radii[majority]);
            s.arcAngle=defensive::EntryAngle(Dist(centre,*approach),s.peelRadius,s.arcSign);
            s.entryPlanned=true;
            // A sweep begun by the first screen shot before this plan measured its arc from the
            // unplanned angle 0: the planned entry angle alone exceeded brush_angle and the pass
            // peeled on the same tick, unfired (Swirly Rock 12-06 AI 15).
            if(s.phase==Phase::SWEEP) s.swipeStartAngle=s.arcAngle;
        }
        const float reach=s.peelRadius;
        const auto arc=defensive::Arc(P(*approach),s.arcBack,reach,s.arcAngle);
        AIFloat3 goal(arc.x,0.f,arc.z); CTerrainManager::CorrectPosition(goal);
        if(!guardThreat && HeavyPorc(goal,t.heavyMargin+t.spacing*std::sqrt(float(s.members.size())))) {
            blocked=true;
            s.defenseState=1; phase(Phase::PEEL,"heavy_porc_goal");
        } else {
            const float moved=step(goal);
            bool enteredSweep=false;
            // A missile/support unit can fire long before the medium tanks
            // reach their brush. Its first shot must not start a timed sweep
            // from the repair rally. Turn when the ball reaches the majority's
            // firing approach; MOVE and fire-at-will remain active throughout.
            if(Dist(centre,goal)<t.paceTolerance && s.phase==Phase::APPROACH) {
                if(target) { phase(Phase::SWEEP,"arc_reached"); enteredSweep=true; }
                else if(frame-s.phaseFrame>=t.brushSeconds*FRAMES_PER_SEC) phase(Phase::PEEL,"no_target_timer");
            }
            if(s.phase==Phase::SWEEP) {
                if(Dist(s.anchor,goal)<=std::max(24.f,speed*t.period)) s.entryComplete=true;
                // A cohesion wait must not skip ahead around the circle.
                if(s.entryComplete && (enteredSweep || moved>0.f))
                    s.arcAngle+=s.arcSign*std::max(.01f,(enteredSweep ? speed*t.period : moved)/std::max(100.f,reach));
                // brush_exchange: the whole arc trades fire; only losses/damage (CutPass above) end it early.
                const bool volley=t.brushExchange<=.5f && fired*2>s.passSize;
                if(volley) phase(Phase::PEEL,"majority_fired");
                else if(s.arcSign*(s.arcAngle-s.swipeStartAngle)>=t.brushAngle) phase(Phase::PEEL,"arc_done");
                else if(frame-s.phaseFrame>=t.brushSeconds*FRAMES_PER_SEC) phase(Phase::PEEL,"sweep_timer");
            }
        }
    }
    // A PEEL reached during this tick stops closing immediately; next tick
    // chooses the repair rally. Priority targets never issue ATTACK movement.
    if(s.reforming) {
        if(s.phase!=Phase::PEEL) phase(Phase::PEEL,"reform");
        if(repairThreat(s.reformGoal)) {
            // A rally chosen from legal observations can become threatened
            // while stragglers are arriving. Never hold the army there under
            // fire. Restart the outward curve without resetting its casualty
            // cohort or budget, then reform again only after reaching safety.
            s.reforming=false; s.waitSince=-1;
            s.peelTarget=target ? target->pos : s.goal;
            s.arcBack=squad_formation::Toward(P(s.peelTarget),P(centre),{1.f,0.f});
            s.arcSign=defensive::ExitSide(s.arcBack,P(centre),P(CTerrainManager::GetTerrainCenter()));
            s.peelRadius=Dist(centre,s.peelTarget); s.peelDistance=0.f;
            s.anchor=centre; s.travelDirection={-s.arcBack.z*s.arcSign,s.arcBack.x*s.arcSign};
            ai->LOG("DEFENSE: reform threatened squad=%i resume_exit=1 frame=%i",s.id,frame);
        }
    }
    if(s.reforming) {
        s.anchor=s.reformGoal; s.travelDirection={0.f,0.f};
        float furthest=0.f;
        for(const auto& m:s.members) if(m.enteredPass==s.passFrame) {
            auto u=ai->GetTeamUnit(m.id); if(u && u->GetTask()==s.route) furthest=std::max(furthest,Dist(u->GetPos(frame),s.reformGoal));
        }
        if(defensive::Reformed(Dist(centre,s.reformGoal),furthest,t.paceTolerance,formationRadius) && !repairThreat(s.reformGoal)) {
            s.rally=s.reformGoal; s.reforming=false; s.waitSince=-1; phase(Phase::REPAIR,"reformed");
        }
    }
    s.target=target ? target->id : -1;
    if(blocked) s.defenseState=1;
    if(t.log>0.f && frame>=s.nextLog) {
        s.nextLog=frame+10*FRAMES_PER_SEC;
        ai->LOG("DEFENSE: brush squad=%i phase=%i armed=%i fired=%i anchor=%.0f,%.0f centre=%.0f,%.0f goal=%.0f,%.0f target=%i minhp=%.8f repair=%i rally=%.0f,%.0f own=%.0f hostile=%.0f enter=%.2f mode=%i base=%.0f,%.0f frame=%i",
            s.id,int(s.phase),armed,fired,s.anchor.x,s.anchor.z,centre.x,centre.z,s.goal.x,s.goal.z,target ? target->id : -1,health,RepairTarget(s.id),s.rally.x,s.rally.z,s.own,hostile,t.advantageEnter,s.defense,base.x,base.z,frame);
    }
    PlaceDefense(s,t,frame,target && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL) ? &target->pos : nullptr,false);
}

void CBattleSquads::PlaceDefense(Squad& s,const BattleSquadTemplate& t,int frame,const AIFloat3* target,bool focus) {
    auto route=EnsureRoute(s);
    const bool brushPass=s.defense>1 && s.defense!=4 && s.passFormation>0 && !s.reforming
        && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL);
    const int formation=brushPass ? s.passFormation : int(s.members.size());
    // Owner: send two MOVE waypoints in series, retaining a continuation in
    // the engine queue instead of braking at each single moving destination.
    // The pair follows the same entry/swipe/exit curve; never a chord through
    // the enemy. Geometry and heavy-porc checks are once per squad decision.
    const float lead=std::min(s.slowestSpeed*1.5f,t.paceTolerance*.6f);
    bool paired=brushPass && std::hypot(s.travelDirection.x,s.travelDirection.z)>.01f;
    AIFloat3 pairFirst=s.anchor,pairNext=s.anchor,pairThird=s.anchor;
    if(paired) {
        const auto ahead=[&](float distance) {
            if(s.phase==Phase::SWEEP && s.entryComplete) {
                const auto here=defensive::Arc(P(s.peelTarget),s.arcBack,s.peelRadius,s.arcAngle);
                const auto future=defensive::Arc(P(s.peelTarget),s.arcBack,s.peelRadius,
                    s.arcAngle+s.arcSign*distance/std::max(64.f,s.peelRadius));
                return AIFloat3(s.anchor.x+future.x-here.x,0.f,s.anchor.z+future.z-here.z);
            }
            if(s.phase==Phase::PEEL) {
                const auto here=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,s.peelDistance,t.repairBehind,s.arcSign);
                const auto delta=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,s.peelDistance+1.f,t.repairBehind,s.arcSign);
                const float derivative=std::max(.1f,std::hypot(delta.x-here.x,delta.z-here.z));
                const auto future=defensive::ExitArc(P(s.peelTarget),s.arcBack,s.peelRadius,
                    s.peelDistance+distance/derivative,t.repairBehind,s.arcSign);
                return AIFloat3(s.anchor.x+future.x-here.x,0.f,s.anchor.z+future.z-here.z);
            }
            return AIFloat3(s.anchor.x+s.travelDirection.x*distance,0.f,s.anchor.z+s.travelDirection.z*distance);
        };
        pairFirst=ahead(lead); pairNext=ahead(lead*2.f); pairThird=ahead(lead*3.f);
        const float margin=t.heavyMargin+t.spacing*std::sqrt(float(s.members.size()));
        if(!(s.defense==3 && target) && (HeavyPorc(pairFirst,margin) || HeavyPorc(pairNext,margin) || HeavyPorc(pairThird,margin))) paired=false;
    }
    const auto selected=ai->GetEnemyManager()->GetEnemyUnit(s.target);
    const bool commander=selected && selected->GetCircuitDef() && selected->GetCircuitDef()->IsRoleComm();
    // Keep the commander's selection inside the same fractional reach as its
    // approach. A full-range boundary test can become false between the cached
    // observation and the engine consuming SET_TARGET on a moving patrol.
    const float selectFraction=commander ? t.rangeFraction : 1.f;
    float interceptAim=16.f;
    if(s.defense==1) {
        // Cached, legally identified definition only; no hidden position read.
        const auto enemy=ai->GetEnemyManager()->GetEnemyUnit(s.focus);
        if(enemy && enemy->GetCircuitDef()) interceptAim=enemy->GetCircuitDef()->GetHeight()*.5f;
    }
    // Classify once for this placement, reusing the raider's bounded cache.
    // Inaccessible vehicles must not consume firing-fan slots: a donated bot
    // batch gets the full semicircle even while the vehicle screen patrols.
    // O(M) temporary bytes; no allocation on the ordinary/Brush paths.
    std::vector<char> firing;
    int fanSize=0;
    if(s.defense==1 && s.launched && s.order!=battle_group::Order::HOLD) {
        firing.resize(s.members.size(),0);
        for(size_t i=0;i<s.members.size();++i) {
            const auto& m=s.members[i]; auto u=ai->GetTeamUnit(m.id);
            if(!u || u->GetTask()!=route || m.rank==Rank::UTILITY || s.focusUnderwater) continue;
            const auto& at=target ? *target : s.goal;
            if(!ai->GetTerrainManager()->CanReachAt(u,at,0.f)) continue;
            const auto reach=ai->GetBattle()->CanEverHit(u->GetCircuitDef(),u->GetArea(),u->GetPos(frame),at,interceptAim,t.rangeFraction);
            // UNKNOWN retains a provisional slot; it does not prove access
            // for the ten-minute timer in DecideDefense.
            if(reach==CBattleAnalysis::ShotReach::OK || reach==CBattleAnalysis::ShotReach::UNKNOWN) { firing[i]=1; ++fanSize; }
        }
    }
    // Owner 2026-12-15 (All That Simmers): while the intercept's commander is out of our LOS, up to
    // intercept_spotters scout/raider members nearest his last known position walk into their own sight of it.
    // Only while launched and not holding behind heavy cover. O(M) plus a partial sort of at most M pairs,
    // only on decisions where he is unseen; no allocation otherwise.
    std::vector<char> spotter;
    AIFloat3 spotAt=target ? *target : s.goal;
    if(s.defense==1 && s.launched && s.order!=battle_group::Order::HOLD && t.interceptSpotters>=1.f && !s.focusUnderwater) {
        const auto seen=ai->GetEnemyManager()->GetEnemyUnit(s.focus);
        if(!seen || !seen->IsInLOS()) {
            std::vector<std::pair<float,size_t>> closest;
            for(size_t i=0;i<s.members.size();++i) {
                const auto& m=s.members[i]; auto u=ai->GetTeamUnit(m.id);
                if(!u || u->GetTask()!=route || m.rank==Rank::UTILITY) continue;
                const auto* d=u->GetCircuitDef();
                if(!(d->IsRoleScout() || d->IsRoleRaider()) || d->GetLosRadius()<=0.f) continue;
                closest.emplace_back(u->GetPos(frame).SqDistance2D(spotAt),i);
            }
            const size_t take=std::min(closest.size(),size_t(t.interceptSpotters));
            if(take>0) {
                std::partial_sort(closest.begin(),closest.begin()+take,closest.end());
                spotter.assign(s.members.size(),0);
                for(size_t k=0;k<take;++k) spotter[closest[k].second]=1;
            }
        }
    }
    int index=0,fanIndex=0,incoming=0;
    size_t memberIndex=0;
    for(auto& m:s.members) {
        const bool canFire=firing.empty() || firing[memberIndex]!=0;
        const bool spot=!spotter.empty() && spotter[memberIndex]!=0;
        ++memberIndex;
        auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=route) continue;
        // Fixed slots survive casualty holes and new factory completions.
        // Recruits append behind this pass; the full ball reforms for repair.
        const int layout=brushPass ? (m.enteredPass==s.passFrame && m.passSlot>=0
            ? m.passSlot : s.passFormation+incoming++) : index;
        auto point=paired ? pairFirst : s.anchor;
        auto continuation=pairNext;
        auto following=pairThird;
        const bool utility=m.rank==Rank::UTILITY;
        // MOVE destinations stay beyond the next decision's slot so engine
        // braking does not stop each tank at every half-second waypoint. All
        // hulls share this lookahead and the anchor's slowest-member cadence.
        if(!paired && !focus && !s.reforming && s.launched && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL)) {
            const float lead=std::min(s.slowestSpeed*1.5f,t.paceTolerance*.6f);
            point.x+=s.travelDirection.x*lead; point.z+=s.travelDirection.z*lead;
        }
        if(focus && target && !utility) {
            // Each hull gets 98% of its own true ground range, including
            // elevation. A fan spreads the ranks without shortening that range.
            const float span=s.defense==1 ? t.interceptFan : std::min(1.45f,float(s.members.size()-1)*t.spacing/(2.f*std::max(64.f,u->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND))));
            const int count=s.defense==1 ? fanSize : int(s.members.size());
            const int slot=s.defense==1 ? fanIndex : index;
            const float angle=count>1 ? (float(slot)/float(count-1)-.5f)*2.f*span : 0.f;
            if(canFire) ++fanIndex;
            const auto back=defensive::Arc({0.f,0.f},{-s.forward.x,-s.forward.z},1.f,angle);
            const float range=StandoffFor(u,*target,back,t.rangeFraction);
            point=AIFloat3(target->x+back.x*range,0.f,target->z+back.z*range);
            if(s.defense==1 && t.interceptDodge>0.f) {
                // Sideways strafe across the commander's line of fire: the slot moves
                // tangentially, the side flipping per hull on a staggered clock. O(1).
                const int flip=std::max(1,int(t.interceptDodgeSeconds*FRAMES_PER_SEC));
                const float side=(((frame+m.id*13)/flip)%2) ? 1.f : -1.f;
                point.x-=back.z*t.interceptDodge*side; point.z+=back.x*t.interceptDodge*side;
            }
        } else {
            const auto offset=defensive::BallOffset(layout,formation,s.forward,t.spacing,t.rowDepth,utility?t.repairBehind*.5f:0.f);
            point.x+=offset.x; point.z+=offset.z;
            continuation.x+=offset.x; continuation.z+=offset.z;
            following.x+=offset.x; following.z+=offset.z;
        }
        ++index;
        CTerrainManager::CorrectPosition(point);
        if(s.defense==1 && s.launched && s.order!=battle_group::Order::HOLD && !utility) {
            auto terrain=ai->GetTerrainManager();
            const auto& at=target ? *target : s.goal;
            const auto back=squad_formation::Toward(P(at),P(u->GetPos(frame)),{1.f,0.f});
            if(!canFire) {
                // Patrol a short tangent beside the nearest reachable sector,
                // rather than repeatedly ordering a vehicle onto the shelf.
                point=terrain->GetMovePosition(u->GetArea(),at);
                const float side=((frame/(15*FRAMES_PER_SEC)+index)%2) ? 1.f : -1.f;
                point.x-=back.z*t.interceptPatrolRadius*side;
                point.z+=back.x*t.interceptPatrolRadius*side;
                CTerrainManager::CorrectPosition(point);
                point=terrain->GetMovePosition(u->GetArea(),point);
            } else if(!terrain->CanMoveToPos(u->GetArea(),point)) {
                point=terrain->GetMovePosition(u->GetArea(),point);
            }
        }
        if(spot) {
            // Spotter: stand intercept_spotter_sight x own sight radius from his last known position, on our side.
            const auto here=u->GetPos(frame);
            const auto toward=squad_formation::Toward(P(spotAt),P(here),{-s.forward.x,-s.forward.z});
            const float sight=u->GetCircuitDef()->GetLosRadius()*t.interceptSpotterSight;
            point=AIFloat3(spotAt.x+toward.x*sight,0.f,spotAt.z+toward.z*sight);
            CTerrainManager::CorrectPosition(point);
            auto terrain=ai->GetTerrainManager();
            if(!terrain->CanMoveToPos(u->GetArea(),point)) point=terrain->GetMovePosition(u->GetArea(),point);
        }
        auto terrain=ai->GetTerrainManager();
        bool movable=terrain->CanMoveToPos(u->GetArea(),point);
        if(!movable && s.defense>1) {
            // A slot on a cliff must not leave its hull on an obsolete order
            // while the rest waits for cohesion. Reuse the existing connected
            // area projection; normal slots keep their single cached test.
            point=terrain->GetMovePosition(u->GetArea(),point);
            CTerrainManager::CorrectPosition(point);
            movable=terrain->CanMoveToPos(u->GetArea(),point);
        }
        // Owner 2026-12-09 sea rule: a land-only hull's slot in the sea moves to dry ground, else no new order.
        if(movable && !DryPoint(u,point,t.seaDepth)) continue;
        point.y=terrain->GetAreaData()->GetElevationAt(point.x,point.z);
        if(!movable) continue;
        const auto projectContinuation=[&](AIFloat3& destination) {
            CTerrainManager::CorrectPosition(destination);
            const bool snapped=!terrain->CanMoveToPos(u->GetArea(),destination);
            if(snapped) {
                destination=terrain->GetMovePosition(u->GetArea(),destination);
                CTerrainManager::CorrectPosition(destination);
                if(!terrain->CanMoveToPos(u->GetArea(),destination)) return false;
                // A terrain detour must not introduce a new heavy-porc dive.
                if(!(s.defense==3 && target) && HeavyPorc(destination,t.heavyMargin)) return false;
            }
            if(!SeaCapable(u->GetCircuitDef()) && InSea(destination,t.seaDepth)) return false;   // owner 2026-12-09
            destination.y=terrain->GetAreaData()->GetElevationAt(destination.x,destination.z);
            return true;
        };
        // Keep rolling along a cliff's reachable edge instead of projecting
        // only the first point and dropping every continuation inside it.
        bool sendPair=paired && projectContinuation(continuation)
            && point.SqDistance2D(continuation)>=SQUARE(48.f);
        // A faster hull may already be between this pair's waypoints. Replacing
        // its queue at index zero would turn it backwards to the passed point.
        if(sendPair && defensive::PassedFirst(P(u->GetPos(frame)),P(point),P(continuation),64.f)) {
            point=continuation;
            if(projectContinuation(following) && point.SqDistance2D(following)>=SQUARE(48.f)) {
                continuation=following;
            } else sendPair=false;
        }
        // An exhausted queue can acquire an engine-internal ATTACK. Merely
        // asking HasCommands then suppresses MOVE recovery for five seconds.
        // One live own-unit command read per active member; no wrapper or scan.
        const bool lostMove=brushPass && ai->GetUnitAPI()->GetCMD(u->GetId())!=CMD_MOVE;
        // A finished commander ATTACK window hands the hull back to its MOVE slot now.
        if(m.attackUntil>=0 && frame>=m.attackUntil) { m.attackUntil=-1; m.sent.x=-1.f; }
        const bool attacking=m.attackUntil>=0;
        static const bool traceMotion=std::getenv("CIRCUIT_TRACE_DEFENSE")!=nullptr;
        if(lostMove && traceMotion) {
            const auto here=u->GetPos(frame);
            ai->LOG("DEFENSE: move recovery squad=%i id=%i phase=%i pair=%i pos=%.0f,%.0f first=%.0f,%.0f next=%.0f,%.0f micro=%i frame=%i",
                s.id,m.id,int(s.phase),int(sendPair),here.x,here.z,point.x,point.z,continuation.x,continuation.z,u->GetMicroUntil(),frame);
        }
        // Owner 2026-12-11: Commander Intercept spacing moves capped too (intercept_move_cap_seconds); its
        // engagement orders go at the normal rate (no engage_move_seconds wait).
        const float moveCap=s.defense==1 ? t.interceptMoveCapSeconds : (s.defense>1 ? t.moveCapSeconds : 0.f);
        const float engageWait=s.defense==1 ? 0.f : t.engageMoveSeconds;
        if(moveCap>0.f) {
            // Owner 2026-12-07 move cap. An engagement order brings this hull within its reach of the enemy
            // position; it is re-sent only for a new target, a moved slot or a hull knocked off its slot,
            // at most every engage_move_seconds. Every other order waits move_cap_seconds after this hull's
            // last other order. A hull standing on its slot with an empty queue is not re-ordered.
            const bool engage=focus && target && !utility
                && Dist(point,*target)<=u->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND)*1.05f+48.f;
            const auto here=u->GetPos(frame);
            const float slack=std::max(96.f,t.paceTolerance*.5f);
            const bool displaced=here.SqDistance2D(point)>SQUARE(slack) && !ai->GetCallback()->Unit_HasCommands(u->GetId());
            const bool moved=m.sent.x<0.f || m.sent.SqDistance2D(point)>SQUARE(std::max(t.repath,slack));
            bool send=false;
            if(engage) {
                send=(m.sent.x<0.f || !m.sentEngage || m.sentTarget!=s.target || moved || displaced)
                    && frame-m.lastEngageMove>=int(engageWait*FRAMES_PER_SEC);
            } else {
                send=(m.sent.x<0.f || m.sentEngage || moved || displaced)
                    && frame-m.lastIdleMove>=int(moveCap*FRAMES_PER_SEC);
            }
            // A spotter goes at once: the move cap must not leave the commander unseen for 10 s.
            if(spot) send=m.sent.x<0.f || moved || displaced;
            if(!attacking && send && route->SetUnitRoute(u,{point},engage ? 32.f : 48.f)) {
                if(spot) ai->LOG("DEFENSE: intercept spotter squad=%i id=%i target=%i at=%.0f,%.0f to=%.0f,%.0f frame=%i",
                    s.id,m.id,s.focus,spotAt.x,spotAt.z,point.x,point.z,frame);
                m.sent=point; m.sentNext=AIFloat3(-1.f,0.f,-1.f); m.sentFrame=frame;
                m.sentEngage=engage; m.sentTarget=engage ? s.target : -1;
                if(engage) { m.lastEngageMove=frame; ++s.ordersEngage; }
                else { m.lastIdleMove=frame; ++s.ordersMove; }
            }
        } else if(!attacking && (lostMove || m.sent.x<0.f || sendPair!=(m.sentNext.x>=0.f) || frame==s.phaseFrame || m.sent.SqDistance2D(point)>t.repath*t.repath
            || (sendPair && m.sentNext.SqDistance2D(continuation)>t.repath*t.repath)
            || (frame-m.sentFrame>5*FRAMES_PER_SEC && !ai->GetCallback()->Unit_HasCommands(u->GetId())))) {
            auto points=sendPair ? std::vector<AIFloat3>{point,continuation} : std::vector<AIFloat3>{point};
            if(route->SetUnitRoute(u,std::move(points),24.f)) {
                m.sent=point; m.sentNext=sendPair ? continuation : AIFloat3(-1.f,0.f,-1.f); m.sentFrame=frame;
            }
        }
        u->TrySetFireState(CCircuitDef::FireType::OPEN);
        bool inRange=false;
        if(target && !utility && s.target>=0) {
            const auto from=u->GetPos(frame);
            const auto world=military->GetRangedWorld();
            AIFloat3 futureFrom=from;
            const float delay=std::max(1.f,t.period*FRAMES_PER_SEC)+1.f;
            if(commander) {
                float velocity[3]{}; ai->GetUnitAPI()->GetVelocity(u->GetId(),velocity);
                futureFrom+=AIFloat3(velocity[0],velocity[1],velocity[2])*delay;
            }
            for(const auto& gun:world->CapabilitiesFor(u->GetCircuitDef()).weapons) {
                if(gun.fake || !(gun.category&ai->GetLandCategory())) continue;
                auto aim=*target;
                if(commander) {
                    // Engine TestRange aims at the commander's raised, led
                    // position, not its ground origin. Keep movement at98%,
                    // but only select when both the current and led aim fit.
                    aim.y+=selected->GetCircuitDef()->GetHeight()*.5f;
                    const auto velocity=selected->GetVel(); // legal cached observation
                    const float distance=std::hypot(Dist(from,aim),aim.y-from.y);
                    const float flight=gun.instant ? 0.f : distance/std::max(1.f,gun.speed-std::hypot(velocity.x,velocity.z));
                    const float frames=flight*gun.leadScale+delay;
                    const auto led=aim+velocity*frames;
                    const float error=gun.targetMoveError*FRAMES_PER_SEC*std::hypot(velocity.x,velocity.z);
                    const float currentAvailable=world->Range(gun,from,aim)*selectFraction-error;
                    if(currentAvailable<=0.f || from.SqDistance2D(aim)>SQUARE(currentAvailable)) continue;
                    const float available=world->Range(gun,futureFrom,led)*selectFraction-error;
                    if(available<=0.f || futureFrom.SqDistance2D(led)>SQUARE(available)) continue;
                }
                if(from.SqDistance2D(aim)<=SQUARE(world->Range(gun,from,aim)*selectFraction)) { inRange=true; break; }
            }
        }
        if(inRange) {
            // SET_TARGET keeps the long MOVE arc; engine fire-at-will can fire
            // at another reachable target when the preferred one is out of arc.
            if(u->GetPriorityTarget()!=s.target) {
                if(commander && t.log>0.f) ai->LOG("DEFENSE: preferred squad=%i id=%i target=%i action=select frame=%i",s.id,u->GetId(),s.target,frame);
                u->CmdPriorityTarget(s.target);
            }
            // Owner 2026-12-06: a real ATTACK on the commander for a staggered window of each
            // cycle, between the dodging MOVE slots. One command per hull per cycle.
            if(commander && s.defense==1 && t.interceptAttackCycle>0.f && !attacking && selected->IsInLOS() && selected->GetUnit()) {
                const int cycle=std::max(1,int(t.interceptAttackCycle*FRAMES_PER_SEC));
                const int window=std::max(1,std::min(cycle,int(t.interceptAttackSeconds*FRAMES_PER_SEC)));
                if((frame+m.id*29)%cycle<window) {
                    TRY_UNIT(ai,u,u->GetUnit()->Attack(selected->GetUnit(),UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY,frame+window+FRAMES_PER_SEC);)
                    m.attackUntil=frame+window;
                    if(t.log>0.f) ai->LOG("DEFENSE: intercept attack squad=%i id=%i target=%i frame=%i",s.id,u->GetId(),s.target,frame);
                }
            }
        } else if(u->GetPriorityTarget()>=0) {
            if(t.log>0.f) ai->LOG("DEFENSE: preferred squad=%i id=%i target=%i action=clear frame=%i",s.id,u->GetId(),u->GetPriorityTarget(),frame);
            u->ClearPriorityTarget();
        }
    }
}
} // namespace circuit
