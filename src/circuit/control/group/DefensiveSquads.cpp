#include "control/group/BattleSquads.h"
#include "module/MilitaryManager.h"
#include "module/EconomyManager.h"
#include "setup/SetupManager.h"
#include "task/fighter/RangedWorld.h"
#include "task/fighter/RouteTask.h"
#include "terrain/TerrainManager.h"
#include "unit/ally/AllyTeam.h"
#include "unit/CircuitUnit.h"
#include "unit/enemy/EnemyUnit.h"
#include "spring/SpringCallback.h"
#include "spring/SpringUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"
#include <sstream>
#include <limits>

namespace circuit {
using springai::AIFloat3;
using defensive::Phase;
namespace {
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
    h.Add(attacker->GetId(),victim->GetId(),frame,P(attacker->GetPos()),P(victim->GetPos(frame)),d->GetTechLevel(),killed);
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
        // The loss must be on our side and the attacker must have advanced
        // toward home. This rejects damage exchanged while defending our push.
        return defensive::Progress(h.victimPos,P(home),P(enemy))<=boundary
            && defensive::Progress(h.pos,P(home),P(enemy))<=boundary+.06f
            && (defensive::Progress(h.firstPos,P(home),P(enemy))-
                defensive::Progress(h.pos,P(home),P(enemy))>.004f);
    };
    std::ostringstream result;
    int emitted=0;
    for(const auto& c:contacts) {
        if(!CRangedWorld::CommanderContact(c) || defensive::Progress(P(c.pos),P(home),P(enemy))>boundary) continue;
        world->Nearby(c.pos,radius,nearby);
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
            if(e.id==c.id || !e.def || !e.mobile || !e.armed || e.def->IsAbleToFly() || e.pos.SqDistance2D(c.pos)>radius*radius) continue;
            ++escorts; metal+=e.cost; lostTo(e.id);
        }
        if(escorts>0 && kills>0) {
            if(emitted++) result<<';';
            result<<"1|"<<c.id<<'|'<<c.pos.x<<'|'<<c.pos.z<<'|'<<metal<<'|'<<escorts;
        }
    }
    // Deepest recent advancing T1 attacker is the pressure anchor. A mixed
    // tier/unknown local force cannot pass the pure T1 admission rule.
    const defensive::Hit* seed=nullptr;
    const bool diagnostic=frame%(30*FRAMES_PER_SEC)<3*FRAMES_PER_SEC;
    int logged=0;
    for(const auto& [key,h]:history.hits) {
        const auto* contact=byId(h.attacker);
        if(diagnostic && logged++<3) ai->LOG("DEFENSE: pressure attacker=%i known=%i tier=%.0f kills=%i advance=%.4f victim=%.3f frame=%i",
            h.attacker,int(contact!=nullptr),h.tech,h.kills,
            defensive::Progress(h.firstPos,P(home),P(enemy))-defensive::Progress(h.pos,P(home),P(enemy)),
            defensive::Progress(h.victimPos,P(home),P(enemy)),frame);
        if(h.tech>1.f || !contact) continue;
        const auto& at=contact->pos;
        if(defensive::Progress(P(at),P(home),P(enemy))>boundary) continue;
        bool continuing=brushForce.Contains(h.attacker,frame,memory);
        const auto cell=std::make_pair(int(at.x/radius),int(at.z/radius));
        for(int x=-1;x<=1;++x) for(int z=-1;z<=1;++z) {
            const auto old=growing.find({cell.first+x,cell.second+z});
            if(old!=growing.end() && old->second.active && frame-old->second.sample<memory) continuing=true;
        }
        // Admission needs advancing kills. Once admitted, continued damage
        // on our side is sufficient: preserving our units must not terminate
        // the very response that is preventing further casualties.
        if(!continuing && (!advancing(h) || h.lastKill<0 || frame-h.lastKill>memory)) continue;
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
            || d->GetTechLevel()>1.f || d->IsEnemyRoleAny(CCircuitDef::COMM)
            || defensive::Progress(P(c.pos),P(home),P(enemy))>boundary) continue;
        const auto cell=std::make_pair(int(c.pos.x/radius),int(c.pos.z/radius));
        bool active=brushForce.Contains(c.id,frame,memory);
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
            if(c.pos.SqDistance2D(at)>radius*radius || c.airDot || (c.def && c.def->IsAbleToFly())) continue;
            // A unit positively identified recently does not become an
            // unknown tier merely because it moved from LOS into radar.
            // This classifies composition only; firing still uses live LOS.
            const auto* def=c.def ? c.def : c.seenDef;
            if(!def) { pure=false; continue; }
            if(!def->IsMobile() || !def->IsAttacker()) continue;
            if(def->GetTechLevel()>1.f || def->IsEnemyRoleAny(CCircuitDef::COMM)) pure=false;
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
        if(diagnostic) ai->LOG("DEFENSE: growth pure=%i count=%i initial=%i first=%i frame=%i",int(pure),count,found->second.initial,found->second.first,frame);
        if(pure && count>=minimum) {
            const bool admitted=found->second.Observe(count,frame,sustain*FRAMES_PER_SEC,true);
            if(admitted || knownForce) {
                found->second.active=true;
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
        world->Nearby(c.pos,radius,nearby);
        for(int i:nearby) {
            const auto& e=contacts[i];
            if(e.id!=id && e.def && e.mobile && e.armed && !e.def->IsAbleToFly()
                && e.pos.SqDistance2D(c.pos)<=radius*radius) return 1;
        }
        // Absence of LOS is never evidence of death. With LOS on the commander
        // wait for refreshed observations before concluding its escorts cleared.
        return 0;
    }
    return 0;
}

bool CBattleSquads::Defense(int id,int mode,int target,const AIFloat3& site) {
    const auto i=squads.find(id);
    if(i==squads.end() || mode<1 || mode>3 || !std::isfinite(site.x) || !std::isfinite(site.z)) return false;
    auto& s=i->second;
    // Script heartbeats can carry the old admission site after escorts die.
    // Once launched, the native observer owns this commander's last sighting.
    if(mode==1 && s.launched && s.defense==1 && s.focus==target) return true;
    if(!s.launched && s.goal.x>=0.f) {
        s.rally.x+=site.x-s.goal.x; s.rally.z+=site.z-s.goal.z;
        CTerrainManager::CorrectPosition(s.rally);
    }
    s.defense=mode; s.focus=mode==1 ? target : -1; s.guarding=mode==3 ? target : -1; s.goal=site;
    // Team messages intentionally carry only X/Z. A ground target at Y=0
    // falsely grants downhill range when the actual ground is raised.
    s.goal.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(site.x,site.z);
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
    int result=-1; float health=1.f;
    for(const auto& m:i->second.members) {
        auto u=ai->GetTeamUnit(m.id);
        if(u && u->GetTask()==i->second.route && u->GetHealthPercent()<health
            && u->GetPos(ai->GetLastFrame()).SqDistance2D(i->second.anchor)<350.f*350.f) {
            result=m.id; health=u->GetHealthPercent();
        }
    }
    return result;
}
int CBattleSquads::ArtilleryNear(const AIFloat3& at) const {
    int best=-1; float distance=std::numeric_limits<float>::max();
    for(const auto& [id,s]:squads) {
        if(s.defense || s.homeward) continue;
        bool gun=false;
        for(const auto& m:s.members) if(m.rank==Rank::ARTILLERY) { gun=true; break; }
        const float d=s.anchor.SqDistance2D(at);
        if(gun && d<distance) { best=id; distance=d; }
    }
    return best;
}
bool CBattleSquads::HeavyPorc(const AIFloat3& p,float margin) {
    auto w=military->GetRangedWorld(); w->Refresh();
    auto covers=[&](const CRangedWorld::Contact& c) {
        if(!IsHeavy(c,templates)) return false;
        auto at=p; at.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(at.x,at.z);
        float reach=0.f;
        for(const auto& weapon:w->CapabilitiesFor(c.def).weapons) if(!weapon.fake && (weapon.category&ai->GetLandCategory()))
            reach=std::max(reach,w->Range(weapon,c.pos,at));
        return p.SqDistance2D(c.pos)<SQUARE(reach+margin+c.radius);
    };
    for(const auto& c:w->Contacts()) if(covers(c)) return true;
    for(const auto& c:w->Ghosts()) if(covers(c)) return true;
    return false;
}

void CBattleSquads::DecideDefense(Squad& s,const BattleSquadTemplate& t,const AIFloat3& centre,int frame) {
    s.defenseState=0;
    s.own=0.f;
    int armed=0,fired=0; float health=1.f,speed=1e6f;
    for(auto& m:s.members) {
        auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route) continue;
        speed=std::min(speed,military->GetRangedWorld()->CapabilitiesFor(u->GetCircuitDef()).speed);
        health=std::min(health,u->GetHealthPercent());
        if(m.rank==Rank::UTILITY) continue;
        ++armed; s.own+=u->GetCircuitDef()->GetCostM()*u->GetHealthPercent();
        // Automatic fire does not reliably generate EVENT_WEAPON_FIRED. Poll
        // own cached ground-weapon indices until this member fires once. O(M*W)
        // callbacks at most per decision; no wrappers/allocations per shot.
        if(s.defense>1 && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP)
            && m.enteredPass==s.passFrame && m.countedPass!=s.passFrame) {
            bool shot=u->GetFireFrame()>=s.passFrame;
            if(!shot) for(auto& [index,previous]:m.reloads) {
                const int reload=ai->GetUnitAPI()->GetVisibleWeaponReload(u->GetId(),index);
                if(previous>=0 && reload>previous && reload>frame) shot=true;
                previous=reload;
            }
            if(shot) { m.countedPass=s.passFrame; ++s.firedCount; }
        }
    }
    fired=s.firedCount;
    if(!s.launched) { s.anchor=s.rally; PlaceDefense(s,t,frame,nullptr,false); return; }
    auto w=military->GetRangedWorld(); w->Refresh();
    const auto& contacts=w->Contacts();
    const CRangedWorld::Contact* target=nullptr;
    float nearest=1e30f, hostile=0.f;
    AIFloat3 search=s.goal;
    if(s.defense==3) {
        const auto guard=squads.find(s.guarding);
        auto leader=s.guarding<=-2 ? ai->GetTeamUnit(-2-s.guarding) : nullptr;
        if(leader) search=leader->GetPos(frame);
        else if(guard!=squads.end()) search=guard->second.anchor;
        else { s.defense=2; s.guarding=-1; }
    }
    w->Nearby(s.defense==1 ? s.goal : search,t.engageRadius,nearby);
    for(int i:nearby) {
        const auto& c=contacts[i];
        if(s.defense==1 && c.id==s.focus) { target=&c; break; }
        const auto* known=c.def ? c.def : c.seenDef;
        if(known && known->IsMobile() && known->IsAttacker() && !known->IsAbleToFly()) hostile+=known->GetCostM();
        if(!c.def || c.def->IsAbleToFly() || c.pos.y<-20.f) continue;
        if(s.defense==1) continue;
        if(!c.los || !c.armed || CRangedWorld::CommanderContact(c)) continue;
        if(s.defense==3 && (!c.mobile || c.pos.SqDistance2D(search)>SQUARE(t.guardRadius))) continue;
        const float d=c.pos.SqDistance2D(centre)+(c.mobile?0.f:1000000.f);
        if(d<nearest) { target=&c; nearest=d; }
    }
    const auto& base=ai->GetSetupManager()->GetBasePos();
    if(s.defense==1) {
        if(target) s.goal=target->pos;
        s.forward=squad_formation::Toward(P(centre),P(s.goal),s.forward);
        bool covered=false;
        // Only retreat behind substantial static cover stops pursuit. LLTs
        // built by the commander never provide that exception.
        const auto towardsHome=squad_formation::Toward(P(s.goal),P(base),{-s.forward.x,-s.forward.z});
        const bool retreating=target && target->velocity.x*towardsHome.x+target->velocity.z*towardsHome.z<-.05f;
        bool staticCover=false;
        auto cover=[&](const CRangedWorld::Contact& c) {
            if(c.def && !c.mobile && c.armed && !std::binary_search(t.ignoredCover.begin(),t.ignoredCover.end(),c.def->GetId())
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
            ai->LOG("DEFENSE: intercept squad=%i target=%i contact=%i cover=%i centre=%.0f,%.0f goal=%.0f,%.0f frame=%i",
                s.id,s.focus,int(target!=nullptr),int(covered),centre.x,centre.z,s.goal.x,s.goal.z,frame);
        }
        if(covered) { PlaceDefense(s,t,frame,nullptr,false); return; }
        // A ring around stale fog coordinates can remain outside LOS forever.
        // Seek the last legal sighting itself until contact is regained; then
        // immediately restore each hull's true maximum firing distance. No
        // unseen-id target or unseen position is consulted for this search.
        s.target=target ? target->id : -1;
        if(!target) { s.anchor=s.goal; PlaceDefense(s,t,frame,nullptr,false); }
        else PlaceDefense(s,t,frame,&target->pos,true);
        return;
    }
    // Only Intercept overrides commander avoidance. Brush Guard keeps its
    // whole formation outside an observed commander's weapon/death envelope.
    const float formationRadius=t.spacing*std::sqrt(float(s.members.size()));
    auto commanderRisk=[&](const AIFloat3& point) {
        for(int i:nearby) { const auto& c=contacts[i];
            if(CRangedWorld::CommanderContact(c) && point.SqDistance2D(c.pos)<SQUARE(
                std::max(c.groundRange,std::max(c.explosionRadius,c.hazardRadius))+formationRadius+t.heavyMargin)) return true;
        }
        return false;
    };
    // Pace the current pass's cohort, not a stream of recruits still travelling
    // from the factory. Collision nudges within the compact ball do not require
    // exact slot arrival; otherwise a crowded row can deadlock the whole group.
    auto step=[&](const AIFloat3& goal) {
        const float distance=Dist(s.anchor,goal);
        bool lag=false;
        const float cohesion=t.paceTolerance+t.spacing*std::sqrt(float(s.members.size()))*.5f;
        for(const auto& m:s.members) { auto u=ai->GetTeamUnit(m.id);
            const bool incoming=m.enteredPass!=s.passFrame && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP || s.phase==Phase::PEEL);
            // Utility slots deliberately trail the ball. Their assigned rear
            // offset must not deadlock the anchor's cohesion wait (heavy arena).
            const float allowed=cohesion+(m.rank==Rank::UTILITY ? t.repairBehind*.5f : 0.f);
            if(!incoming && u && u->GetTask()==s.route && Dist(u->GetPos(frame),s.anchor)>allowed) { lag=true; break; }
        }
        const float travel=lag?0.f:std::min(distance,std::max(1.f,speed)*t.period);
        const auto dir=squad_formation::Toward(P(s.anchor),P(goal),s.forward);
        s.anchor=AIFloat3(s.anchor.x+dir.x*travel,0.f,s.anchor.z+dir.z*travel);
    };
    auto phase=[&](Phase next) {
        if(next==s.phase) return;
        ai->LOG("DEFENSE: squad=%i phase=%i->%i armed=%i fired=%i pass=%i lost=%i minhp=%.3f frame=%i",s.id,int(s.phase),int(next),armed,fired,s.passSize,s.passLost,health,frame);
        s.phase=next; s.phaseFrame=frame;
        if(next==Phase::APPROACH) {
            s.passFrame=frame; s.passSize=armed; s.passLost=0; s.firedCount=0; s.arcAngle=-t.brushAngle;
            for(auto& m:s.members) { auto u=ai->GetTeamUnit(m.id);
                if(u && u->GetTask()==s.route) {
                    m.enteredPass=frame; m.reloads.clear();
                    if(m.rank!=Rank::UTILITY) for(const auto& gun:w->CapabilitiesFor(u->GetCircuitDef()).weapons)
                        if(!gun.fake && (gun.category&ai->GetLandCategory()))
                            m.reloads.emplace_back(gun.index,ai->GetUnitAPI()->GetVisibleWeaponReload(u->GetId(),gun.index));
                }
            }
        }
        if(next==Phase::PEEL) {
            s.peelTarget=target ? target->pos : s.goal;
            s.arcBack=squad_formation::Toward(P(s.peelTarget),P(centre),{1.f,0.f});
            s.peelRadius=Dist(centre,s.peelTarget);
        }
    };
    if(s.phase==Phase::GATHER) phase(Phase::REPAIR);
    if(s.phase==Phase::SWEEP || s.phase==Phase::APPROACH) {
        // Reinforcements must not conceal casualties taken during this pass.
        if(defensive::CutPass(s.passSize,s.passSize-s.passLost,health,t.brushLoss,t.brushHurt)) phase(Phase::PEEL);
    }
    const bool guardThreat=s.defense==3 && target;
    bool blocked=false;
    if(commanderRisk(s.anchor)) phase(Phase::PEEL);
    if(!guardThreat && HeavyPorc(s.anchor,t.heavyMargin+t.spacing*std::sqrt(float(s.members.size())))) {
        blocked=true;
        s.defenseState=1; phase(Phase::PEEL);
    }
    if(s.phase==Phase::PEEL) {
        // Outward spiral continues the swipe, rather than reversing through
        // the enemy. Heading is fixed for the pass; the radius opens to repair.
        const float elapsed=float(frame-s.phaseFrame)/FRAMES_PER_SEC;
        const float duration=std::max(2.f,t.brushSeconds*.5f);
        const float progress=std::min(1.f,elapsed/duration);
        const auto arc=defensive::Arc(P(s.peelTarget),s.arcBack,s.peelRadius+t.repairBehind*progress,t.brushAngle*progress);
        AIFloat3 safe(arc.x,0.f,arc.z); CTerrainManager::CorrectPosition(safe);
        const auto home=squad_formation::Toward(P(centre),P(base),{-s.forward.x,-s.forward.z});
        // Under heavy porc, exit straight toward home until a safe arc exists.
        if(HeavyPorc(safe,t.heavyMargin+formationRadius) || commanderRisk(safe)) {
            safe=AIFloat3(centre.x+home.x*t.repairBehind,0.f,centre.z+home.z*t.repairBehind);
            for(int n=0;n<8 && (HeavyPorc(safe,t.heavyMargin+formationRadius) || commanderRisk(safe));++n) { safe.x+=home.x*t.repairBehind; safe.z+=home.z*t.repairBehind; }
            CTerrainManager::CorrectPosition(safe);
        }
        step(safe);
        if(progress>=1.f && Dist(centre,safe)<t.paceTolerance) { s.rally=safe; phase(Phase::REPAIR); }
    }
    if(s.phase==Phase::REPAIR) {
        s.defenseState=2;
        step(s.rally);
        if(health>=t.repairDone && Dist(centre,s.rally)<t.paceTolerance && (target || s.defense==2)
            && (s.defense==3 || s.own>=hostile*t.advantageEnter)) {
            const auto back=squad_formation::Toward(P(target ? target->pos : s.goal),P(centre),{1.f,0.f});
            s.arcBack=back;
            phase(Phase::APPROACH);
        }
        if(health>=t.repairDone && Dist(centre,s.rally)<t.paceTolerance && !target && s.defense==3) phase(Phase::GUARD);
    }
    if(s.defense==3 && !target && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP)) { phase(Phase::PEEL); }
    if(s.phase==Phase::GUARD) {
        s.defenseState=3;
        const auto back=squad_formation::Toward(P(search),P(base),{1.f,0.f});
        AIFloat3 goal(search.x+back.x*t.repairBehind,0.f,search.z+back.z*t.repairBehind);
        for(int n=0;n<8 && HeavyPorc(goal,t.heavyMargin+formationRadius);++n) {
            goal.x+=back.x*t.repairBehind*.5f; goal.z+=back.z*t.repairBehind*.5f;
        }
        CTerrainManager::CorrectPosition(goal);
        if(!HeavyPorc(goal,t.heavyMargin+formationRadius)) step(goal);
        if(target) phase(Phase::APPROACH);
    }
    if(s.phase==Phase::SWEEP && !target) phase(Phase::PEEL);
    // A pressure report can lie just beyond LOS from the repair rally. Seek
    // firing distance of that legal observation; never require LOS before
    // leaving the rally, or the group can wait forever without reacquiring it.
    const AIFloat3* approach=target ? &target->pos : (s.phase==Phase::APPROACH ? &s.goal : nullptr);
    if(approach && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP)) {
        // Furthest anchor from which a strict majority can shoot. Placing a
        // whole ball at the shortest gun's range leaves its rear half unable
        // to fire; subtracting the ball's depth instead dives the front. The
        // median feasible anchor preserves the greatest range for the pass.
        std::vector<float> radii;
        radii.reserve(s.members.size());
        const int width=std::max(1,int(std::ceil(std::sqrt(float(s.members.size())))));
        const float rows=std::ceil(float(s.members.size())/float(width));
        const auto dir=defensive::Arc({0.f,0.f},s.arcBack,1.f,s.arcAngle);
        int slot=0;
        for(const auto& m:s.members) {
            auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=s.route) continue;
            const float lateral=(float(slot%width)-float(width-1)*.5f)*t.spacing;
            const float back=(float(slot/width)-(rows-1.f)*.5f)*t.rowDepth;
            ++slot;
            if(m.rank==Rank::UTILITY) continue;
            const float reach=StandoffFor(u,*approach,dir,t.rangeFraction);
            radii.push_back(std::sqrt(std::max(0.f,reach*reach-lateral*lateral))-back);
        }
        std::sort(radii.begin(),radii.end(),std::greater<float>());
        const float reach=radii.empty() ? 64.f : std::max(64.f,radii[radii.size()/2]);
        const auto arc=defensive::Arc(P(*approach),s.arcBack,reach,s.arcAngle);
        AIFloat3 goal(arc.x,0.f,arc.z); CTerrainManager::CorrectPosition(goal);
        if(commanderRisk(goal)) phase(Phase::PEEL);
        else if(!guardThreat && HeavyPorc(goal,t.heavyMargin+t.spacing*std::sqrt(float(s.members.size())))) {
            blocked=true;
            s.defenseState=1; phase(Phase::PEEL);
        } else {
            step(goal);
            if(Dist(centre,goal)<t.paceTolerance && s.phase==Phase::APPROACH) {
                if(target) phase(Phase::SWEEP);
                else if(frame-s.phaseFrame>=t.brushSeconds*FRAMES_PER_SEC) phase(Phase::PEEL);
            }
            if(s.phase==Phase::SWEEP) {
                s.arcAngle+=std::max(.01f,speed*t.period/std::max(100.f,reach));
                if((fired*2>s.passSize && s.arcAngle>=0.f) || s.arcAngle>=t.brushAngle || frame-s.phaseFrame>=t.brushSeconds*FRAMES_PER_SEC)
                    phase(Phase::PEEL);
            }
            s.forward=squad_formation::Toward(P(centre),P(*approach),s.forward);
        }
    }
    // A PEEL reached during this tick stops closing immediately; next tick
    // chooses the repair rally. Priority targets never issue ATTACK movement.
    s.target=target ? target->id : -1;
    if(blocked) s.defenseState=1;
    if(t.log>0.f && frame>=s.nextLog) {
        s.nextLog=frame+10*FRAMES_PER_SEC;
        ai->LOG("DEFENSE: brush squad=%i phase=%i armed=%i fired=%i anchor=%.0f,%.0f centre=%.0f,%.0f goal=%.0f,%.0f target=%i frame=%i",
            s.id,int(s.phase),armed,fired,s.anchor.x,s.anchor.z,centre.x,centre.z,s.goal.x,s.goal.z,target ? target->id : -1,frame);
    }
    PlaceDefense(s,t,frame,target && (s.phase==Phase::APPROACH || s.phase==Phase::SWEEP) ? &target->pos : nullptr,false);
}

void CBattleSquads::PlaceDefense(Squad& s,const BattleSquadTemplate& t,int frame,const AIFloat3* target,bool focus) {
    auto route=EnsureRoute(s);
    const int width=std::max(1,int(std::ceil(std::sqrt(float(s.members.size())))));
    int index=0;
    for(auto& m:s.members) {
        auto u=ai->GetTeamUnit(m.id); if(!u || u->GetTask()!=route) continue;
        auto point=s.anchor;
        const bool utility=m.rank==Rank::UTILITY;
        if(focus && target && !utility) {
            // Each hull gets 98% of its own true ground range, including
            // elevation. A fan spreads the ranks without shortening that range.
            const float rangeGuess=std::max(64.f,u->GetCircuitDef()->GetMaxRange(CCircuitDef::RangeType::LAND));
            const float span=std::min(1.45f,float(s.members.size()-1)*t.spacing/(2.f*rangeGuess));
            const float angle=s.members.size()>1 ? (float(index)/float(s.members.size()-1)-.5f)*2.f*span : 0.f;
            const auto back=defensive::Arc({0.f,0.f},{-s.forward.x,-s.forward.z},1.f,angle);
            const float range=StandoffFor(u,*target,back,t.rangeFraction);
            point=AIFloat3(target->x+back.x*range,0.f,target->z+back.z*range);
        } else {
            const float lateral=(float(index%width)-float(width-1)*.5f)*t.spacing;
            const float rows=std::ceil(float(s.members.size())/float(width));
            const float back=(float(index/width)-(rows-1.f)*.5f)*t.rowDepth+(utility?t.repairBehind*.5f:0.f);
            point.x+=-s.forward.z*lateral-s.forward.x*back;
            point.z+= s.forward.x*lateral-s.forward.z*back;
        }
        ++index;
        CTerrainManager::CorrectPosition(point);
        point.y=ai->GetTerrainManager()->GetAreaData()->GetElevationAt(point.x,point.z);
        if(!ai->GetTerrainManager()->CanMoveToPos(u->GetArea(),point)) continue;
        if(m.sent.x<0.f || m.sent.SqDistance2D(point)>t.repath*t.repath
            || (frame-m.sentFrame>5*FRAMES_PER_SEC && !ai->GetCallback()->Unit_HasCommands(u->GetId()))) {
            if(route->SetUnitRoute(u,{point},24.f)) { m.sent=point; m.sentFrame=frame; }
        }
        u->TrySetFireState(CCircuitDef::FireType::OPEN);
        if(target && !utility && s.target>=0) {
            // SET_TARGET keeps the long MOVE arc; engine fire-at-will can fire
            // at another reachable target when the preferred one is out of arc.
            if(u->GetPriorityTarget()!=s.target) u->CmdPriorityTarget(s.target);
        } else if(u->GetPriorityTarget()>=0) u->ClearPriorityTarget();
    }
}
} // namespace circuit
