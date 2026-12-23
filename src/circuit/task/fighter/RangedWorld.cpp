#include "task/fighter/RangedWorld.h"
#include "unit/RangedPolicy.h"
#include "unit/CircuitDef.h"
#include <cstdio>
#include "util/WeaponReach.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "Log.h"
#include "module/MilitaryManager.h"
#include "setup/SetupManager.h"
#include "terrain/TerrainManager.h"
#include "unit/CircuitUnit.h"
#include "unit/CircuitWDef.h"
#include "unit/enemy/EnemyUnit.h"
#include "unit/enemy/EnemyManager.h"
#include "spring/SpringMap.h"
#include "spring/SpringUnit.h"
#include "spring/SpringCallback.h"
#include "util/Performance.h"
#include "unit/ally/AllyTeam.h"
#include "Damage.h"
#include "WeaponMount.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>

namespace circuit {
using springai::AIFloat3;
static ranged::Point P(const AIFloat3& p) { return {p.x,p.z}; }
static const bool verifyRangedQueries=std::getenv("CIRCUIT_VERIFY_RANGED_QUERIES")!=nullptr;
// A contact unseen for longer than this leaves the stall history (frames).
static constexpr int HISTORY_FRAMES = 1800;
bool CRangedWorld::PeerSeesCommander(const Contact& contact,CCircuitDef* def,const AIFloat3& shooter,float peerRadius) const
{
    if(!contact.los || !contact.def || !contact.def->IsEnemyRoleAny(CCircuitDef::COMM)) return false;
    EnsureAllies();
    bool seen=false;
    // Reuse the current legal friendly snapshot and spatial buckets. No army
    // scan per hull; only commander candidates query local same-definition
    // peers. LOS is aggregate legal LOS plus the individual peer's sight disc.
    allies.Query(P(contact.pos),def->GetLosRadius(),[&](int index) {
        const auto& peer=friends[index];
        if(!seen && peer.def==def && peer.pos.SqDistance2D(contact.pos)<=SQUARE(peer.los)
            && peer.pos.SqDistance2D(shooter)<=SQUARE(peerRadius)) {
            auto* observer=circuit->GetFriendlyUnit(peer.id);
            if(observer && !observer->GetUnit()->IsBeingBuilt()) seen=true;
        }
    });
    return seen;
}
bool CRangedWorld::Called(int contact,const AIFloat3& shooter) const
{
    const auto& info=circuit->GetMilitaryManager()->GetArtySnipeInfo();
    if((info.callRadius<=0.f)&&(info.callFirstRadius<=0.f)) return false;
    return circuit->GetAllyTeam()->ArtyCallers(contact,shooter.x,shooter.z,info.callRadius,info.callFirstRadius,circuit->GetLastFrame(),FRAMES_PER_SEC*10)>0;
}
CRangedWorld::CRangedWorld(CCircuitAI* circuit)
    : circuit(circuit), observation(circuit->GetAllyTeam()->GetRangedObservation(circuit)),
      contacts(observation->Contacts()), objectives(observation->Objectives()),
      enemies(observation->Enemies()), staticHazards(observation->StaticHazards()),
      clusterValues(observation->ClusterValues()), friends(observation->Friends()),
      allies(observation->AlliesIndex()),
      ghosts(observation->Ghosts()), ghostHazards(observation->GhostHazards()),
      history(MAX_UNITS,HISTORY_FRAMES)
{
    const float width=float(circuit->GetMap()->GetWidth()*SQUARE_SIZE);
    const float height=float(circuit->GetMap()->GetHeight()*SQUARE_SIZE);
    formations.Configure(width,height);
}
CRangedWorld::Weapon::Weapon() = default;
CRangedWorld::Weapon::~Weapon() = default;
CRangedWorld::Weapon::Weapon(Weapon&&) noexcept = default;
CRangedWorld::Weapon& CRangedWorld::Weapon::operator=(Weapon&&) noexcept = default;
CRangedWorld::~CRangedWorld() = default;

const CRangedWorld::Capabilities& CRangedWorld::CapabilitiesFor(CCircuitDef* def)
{
    auto [it,fresh]=capabilities.try_emplace(def->GetId());
    auto& c=it->second;
    if (!fresh) return c;
    auto* ud=def->GetDef();
    c.speed=def->GetSpeed(); c.turnRate=ud->GetTurnRate();
    c.acceleration=ud->GetMaxAcceleration(); c.radius=def->GetRadius();
    c.cloak=def->IsAbleToCloak();
    c.cloakCost=ud->GetCloakCost(); c.cloakMoving=ud->GetCloakCostMoving();
    const std::unique_ptr<springai::WeaponDef> death(ud->GetDeathExplosion());
    if (death) c.blastRadius=death->GetAreaOfEffect(); // wrapper already returns radius
    for (auto* raw: ud->GetWeaponMounts()) {
        Weapon w; w.mount.reset(raw);
        const std::unique_ptr<springai::WeaponDef> wd(raw->GetWeaponDef());
        if (!wd || wd->IsShield() || wd->IsManualFire()) continue;
        const auto& params=wd->GetCustomParams();
        w.fake=params.find("fake_weapon")!=params.end();
        w.def=circuit->GetWeaponDef(wd->GetWeaponDefId());
        const std::unique_ptr<springai::Damage> damage(wd->GetDamage());
        if (damage) w.damage=damage->GetTypes();
        if(params.find("carried_unit")!=params.end()) c.droneRange=std::max(c.droneRange,wd->GetRange());
        const bool carrier=def->GetRangedPolicy().mode==RangedPolicy::Mode::CARRIER;
        if (!carrier && (w.fake || w.damage.empty() || w.damage[0]<=0.f || wd->IsParalyzer())) continue;
        w.index=raw->GetWeaponMountId(); w.category=raw->GetOnlyTargetCategory();
        w.range=wd->GetRange(); w.arc=raw->GetMaxAngleDif();
        w.forward=w.arc>-.99f;
        w.reload=std::max(.1f,wd->GetReload());
        w.burst=std::max(wd->GetBeamTime(),wd->GetSalvoDelay()*std::max(0,wd->GetSalvoSize()-1));
        w.alphaScale=float(std::max(1,wd->GetSalvoSize())*std::max(1,wd->GetProjectilesPerShot()));
        w.splash=wd->GetAreaOfEffect(); w.heightMod=wd->GetHeightMod(); w.cylinder=wd->GetCylinderTargetting();
        // Engine Weapon::GetLeadVec can predict anywhere from boost to
        //2-boost times actual velocity. Cache definition metadata once, not
        // live weapon state or hidden enemy data in the formation loop.
        w.leadScale=2.f-std::clamp(wd->GetPredictBoost(),0.f,1.f);
        w.targetMoveError=std::max(0.f,wd->GetTargetMoveError());
        const std::string weaponType=wd->GetType();
        w.ballistic=weaponType=="Cannon";
        w.instant=weaponType=="BeamLaser" || weaponType=="LightningCannon" || weaponType=="Melee";
        w.continuous=wd->IsNoExplode();
        // Immutable per-definition metadata: two callbacks once per beam,
        // retained for this AI lifetime; no live weapon calls in risk scoring.
        if(weaponType=="BeamLaser") {
            w.beamMinIntensity=wd->GetMinIntensity();
            w.beamTargetBorder=std::max(0.f,wd->GetTargetBorder());
        }
        w.guided=wd->IsTracks();
        // highTrajectory 2 = switchable, fired low unless toggled (RangedPolicy::lowTrajectory).
        w.high=w.def && w.def->IsHighTrajectory()
            && !(def->GetRangedPolicy().lowTrajectory && w.ballistic && wd->GetHighTrajectory()==2);
        w.speed=wd->GetProjectileSpeed();
        w.gravity=wd->GetMyGravity()>0.f ? wd->GetMyGravity() : -circuit->GetMap()->GetGravity();
        w.heightBoost=wd->GetHeightBoostFactor();
        w.starburst=weaponType=="StarburstLauncher";
        if(weaponType=="MissileLauncher" && wd->GetTrajectoryHeight()>0.f) {
            w.pursuit.height=wd->GetTrajectoryHeight(); w.pursuit.maxSpeed=w.speed;
            w.pursuit.startSpeed=wd->GetStartVelocity(); w.pursuit.accel=wd->GetWeaponAcceleration();
            w.pursuit.aoe=wd->GetAreaOfEffect();
        }
        w.highFixed=w.ballistic && w.high && wd->GetHighTrajectory()==1;
        c.weapons.push_back(std::move(w));
    }
    return c;
}

// Owner 2026-12-07: see RangedWorld.h. Distinct ranges, so two mounts of the same rocket count once.
const CRangedWorld::Weapon* CRangedWorld::EngageWeapon(CCircuitDef* def, int landCategory)
{
    if (def == nullptr || def->GetEngageRank() < 2) return nullptr;
    const auto& caps = CapabilitiesFor(def);
    auto [it, fresh] = engageIndex.try_emplace(def->GetId(), -1);
    if (fresh) {
        std::vector<std::pair<float, int>> ground;   // (range, index)
        for (int i = 0; i < int(caps.weapons.size()); ++i) {
            const Weapon& w = caps.weapons[i];
            if (w.fake || w.range <= 0.f || (w.category & landCategory) == 0) continue;
            if (w.damage.empty() || w.damage[0] <= 0.f) continue;
            ground.emplace_back(w.range, i);
        }
        std::sort(ground.begin(), ground.end(), [](const auto& a, const auto& b) { return a.first > b.first; });
        int rank = 0; float last = -1.f;
        for (const auto& [range, index] : ground) {
            if (std::fabs(range - last) > .5f) { ++rank; last = range; }
            if (rank == def->GetEngageRank()) { it->second = index; break; }
        }
        circuit->LOG("[EngageWeapon] %s rank %i -> %s", def->GetDef()->GetName(), def->GetEngageRank(),
            it->second >= 0 ? ("weapon " + std::to_string(caps.weapons[it->second].index) + " range "
                + std::to_string(int(caps.weapons[it->second].range))).c_str() : "none (too few ground weapons)");
    }
    return (it->second >= 0 && it->second < int(caps.weapons.size())) ? &caps.weapons[it->second] : nullptr;
}

void CRangedWorld::Refresh()
{
    const int now=circuit->GetLastFrame();
    if (frame==now) return;
    performance::Scope measured(circuit,performance::RANGED_SNAPSHOT);
    frame=now; formations.Clear();
    largestSpacing=0.f;
    // D-462: the ally team's shared contacts for this frame and enemy revision
    // (built here if this AI is the first reader since they changed), and this
    // AI bound as the reader of the shared friend cells for its turn.
    observation->AcquireContacts(circuit);
    const auto& bounds=observation->Bounds();
    largestRange=bounds.largestRange; largestStaticRange=bounds.largestStaticRange;
    largestCohortHazard=bounds.largestCohortHazard;
    nonnegativeHazardCosts=bounds.nonnegativeHazardCosts; finiteStaticHazards=bounds.finiteStaticHazards;
    largestGhostHazard=observation->LargestGhostHazard(); // owner 2026-11-02 ghost porc
    observation->BindFriends(circuit);
    largestFriendRadius=0.f; // slots only; friends' radius comes from the observation per query
    ObserveHistory(now);
    performance::Scope statePhase(circuit,performance::RANGED_STATE);
    for (auto it=slots.begin();it!=slots.end();) {
        auto* u=circuit->GetTeamUnit(it->first);
        if (!u || u->IsDead() || !u->GetCircuitDef()->HasEngagementPolicy()) {
            // Match task-release cleanup even if a lifecycle callback arrived
            // after this snapshot. Otherwise stale members inflate rush value
            // and keep empty cohorts alive. Advance before Leave erases here.
            const int stale=(it++)->first;
            Leave(stale);
            continue;
        }
        formations.Add(P(it->second.pos),it->first);
        largestSpacing=std::max(largestSpacing,it->second.spacing); ++it;
    }
    for (auto it=shots.begin();it!=shots.end();) {
        if (it->second.until<=now || !circuit->GetEnemyManager()->GetEnemyUnit(it->second.target) || !slots.count(it->first)) {
            auto sum=reserved.find(it->second.target);
            if (sum!=reserved.end()) {
                sum->second-=it->second.damage;
                if (sum->second<.01f) reserved.erase(sum);
            }
            it=shots.erase(it);
        } else ++it;
    }
    for (auto it=escorts.begin();it!=escorts.end();) {
        if (!circuit->GetTeamUnit(it->first) || !slots.count(it->second.anchor)) it=escorts.erase(it); else ++it;
    }
}

void CRangedWorld::Join(CCircuitUnit* unit)
{
    const auto* d=unit->GetCircuitDef();
    SetSlot(unit->GetId(),unit->GetPos(circuit->GetLastFrame()),d->GetRangedPolicy().spacing,d->GetCostM());
    if(d->GetRangedPolicy().coordinated) JoinCohort(unit);
}
void CRangedWorld::InvalidateCohortPlans(CohortPlan& group)
{
    group.frame=group.formationFrame=-1;
    // Membership can change between callbacks in one frame. Invalidate both
    // ends so the paired plan is reusable for every shooter without repeating
    // partner discovery/validation until the next observation or mutation.
    auto partner=cohorts.find(group.formationPartner);
    if(partner!=cohorts.end()) partner->second.frame=partner->second.formationFrame=-1;
}

void CRangedWorld::ObserveHistory(int now)
{
    // Per-AI repair/stall tracking over the shared contacts, in contact order:
    // the writes the pre-D-462 enemy pass made, then its 60-second expiry.
    // O(E identified contacts) array writes; the expiry costs O(1) (INV-249).
    performance::Scope measured(circuit,performance::RANGED_HISTORY);
    const bool verify=CRangedObservation::verify;
    for (const auto& c:contacts) {
        if (!c.def) continue;
        auto& entry=history.Touch(c.id); auto& h=entry.value;
        if (c.los) {
            if (now-h.frame>=300) {
                // A repaired target remains legal, but repeated negligible net
                // progress makes another useful shot preferable. Unknown repair
                // income and hidden repairers are never inspected.
                h.stalled=(h.frame>0 && h.engaged>=h.frame && h.health-c.health< std::max(20.f,h.health*.03f)) ? std::min(4,h.stalled+1) : 0;
                h.health=c.health; h.frame=now;
            }
            entry.seen=now;
        }
        if (verify) {
            auto& l=legacyHistory[c.id];
            if (c.los) {
                if (now-l.frame>=300) {
                    l.stalled=(l.frame>0 && l.engaged>=l.frame && l.health-c.health< std::max(20.f,l.health*.03f)) ? std::min(4,l.stalled+1) : 0;
                    l.health=c.health; l.frame=now;
                }
                l.seen=now;
            }
        }
    }
    history.Prune(now);
    if (!verify) return;
    for (auto it=legacyHistory.begin();it!=legacyHistory.end();) {
        if (now-it->second.seen>HISTORY_FRAMES) it=legacyHistory.erase(it); else ++it;
    }
    bool equal=true;
    for (const auto& c:contacts) {
        const auto* e=history.Find(c.id); const auto l=legacyHistory.find(c.id);
        if ((e==nullptr)!=(l==legacyHistory.end())) { equal=false; break; }
        if (e && (e->seen!=l->second.seen || e->value.stalled!=l->second.stalled || e->value.frame!=l->second.frame
                  || e->value.engaged!=l->second.engaged || e->value.health!=l->second.health)) { equal=false; break; }
    }
    if (!equal) circuit->LOG("[INVARIANT] INV-249 ranged contact history differs from the erasing map (team %d frame %d)",circuit->GetTeamId(),now);
}

void CRangedWorld::EnsureAllies() const
{
    // D-462: friend cells load from the engine on first touch this frame, with
    // this AI's callbacks; the data is what a full read at Refresh would hold.
    observation->BindFriends(circuit);
}
void CRangedWorld::Leave(int id) {
    rushes.Leave(id);
    if(verifyRangedQueries && !rushes.Valid())
        circuit->LOG("[INVARIANT] INV-196 local rush membership or original-front casualty accounting is inconsistent");
    slots.erase(id); ReleaseShot(id); unitWhy.erase(id);
    auto member=membership.find(id);
    if(member!=membership.end()) {
        auto group=cohorts.find(member->second);
        if(group!=cohorts.end()) {
            std::erase(group->second.members,id);
            InvalidateCohortPlans(group->second);
            if(group->second.members.empty()) {
                auto partner=cohorts.find(group->second.formationPartner);
                if(partner!=cohorts.end() && partner->second.formationPartner==group->first) {
                    partner->second.formationPartner=-1;
                    partner->second.formationRear=false;
                }
                cohorts.erase(group);
            }
        }
        membership.erase(member);
    }
}
const group_layout::Slot* CRangedWorld::LayoutSlot(const CohortPlan& g,int id,const AIFloat3& origin,
                                                   const AIFloat3& back,float rowWidth,float spacing) const
{
    const int now=circuit->GetLastFrame();
    if(g.layoutFrame!=now) {
        // One layout per cohort per frame: every member of it reads the same
        // order, so nobody's slot depends on which member decided first.
        g.layoutFrame=now;
        layoutMembers.clear();
        for(int member:g.members) {
            auto* u=circuit->GetTeamUnit(member);
            if(!u || u->IsDead()) continue;
            const AIFloat3 p=u->GetPos(now);
            layoutMembers.push_back({member,{p.x,p.z}});
        }
        group_layout::Order({origin.x,origin.z},{back.x,back.z},
            group_layout::PerRow(rowWidth,spacing,int(layoutMembers.size())),layoutMembers,g.layout);
    }
    for(const auto& slot:g.layout) if(slot.id==id) return &slot;
    return nullptr;
}

void CRangedWorld::MergeCohorts(int from,int into)
{
    if(from==into) return;
    auto source=cohorts.find(from), target=cohorts.find(into);
    if(source==cohorts.end() || target==cohorts.end()) return;
    for(int member:source->second.members) { target->second.members.push_back(member); membership[member]=into; }
    // The target keeps its own partner; without one it takes the source's, so a
    // screen merging into a lone screen keeps its rockets. Otherwise the
    // source's partner is free again and pairs anew (GroundFormations.cpp).
    auto partner=cohorts.find(source->second.formationPartner);
    if(partner!=cohorts.end() && partner->second.formationPartner==from) {
        if(target->second.formationPartner<0) {
            target->second.formationPartner=source->second.formationPartner;
            target->second.formationRear=source->second.formationRear;
            partner->second.formationPartner=into;
        } else {
            partner->second.formationPartner=-1; partner->second.formationRear=false;
        }
    }
    for(auto& [key,plan]:cohorts) if(plan.recruitTarget==from) plan.recruitTarget=into;
    InvalidateCohortPlans(target->second);
    target->second.recruitTarget=-1; target->second.recruitUrgent=false;
    circuit->LOG("COHORT: merged group=%d members=%u by=registry",into,unsigned(target->second.members.size()));
    cohorts.erase(source);
}

int CRangedWorld::SplitCohort(int key,const std::vector<int>& leaving)
{
    auto source=cohorts.find(key);
    if(source==cohorts.end() || leaving.empty()) return -1;
    const int fresh=nextCohort++;
    auto& part=cohorts[fresh];
    auto& group=source->second;   // std::map inserts keep references valid
    for(int member:leaving) {
        if(std::find(group.members.begin(),group.members.end(),member)==group.members.end()) continue;
        std::erase(group.members,member);
        part.members.push_back(member); membership[member]=fresh;
    }
    if(part.members.empty()) { cohorts.erase(fresh); return -1; }
    InvalidateCohortPlans(group);
    part.frame=part.formationFrame=-1;
    if(group.members.empty()) {
        // Everyone left: the new part takes over the old one's partner.
        part.formationPartner=group.formationPartner; part.formationRear=group.formationRear;
        auto partner=cohorts.find(group.formationPartner);
        if(partner!=cohorts.end() && partner->second.formationPartner==key) partner->second.formationPartner=fresh;
        cohorts.erase(key);
    }
    circuit->LOG("COHORT: split group=%d part=%d members=%u",key,fresh,unsigned(part.members.size()));
    return fresh;
}

bool CRangedWorld::CompositionDue(int key,int frame,int period)
{
    auto group=cohorts.find(key);
    if(group==cohorts.end() || frame<group->second.nextComposition) return false;
    // Stagger by key so groups formed together are not all checked on one frame.
    group->second.nextComposition=frame+std::max(1,period)+key%std::max(1,period/2);
    return true;
}

void CRangedWorld::SetRecruitTarget(int key,int target,bool urgent)
{
    auto group=cohorts.find(key);
    if(group!=cohorts.end()) { group->second.recruitTarget=target; group->second.recruitUrgent=target>=0 && urgent; }
}

void CRangedWorld::SetSlot(int id,const AIFloat3& pos,float spacing,float value)
{
    auto old=slots.find(id);
    if(old!=slots.end()) formations.Remove(P(old->second.pos),id);
    slots[id]={pos,spacing,value};
    // Cache immutable type facts at the mutation boundary, not in every local
    // neighbor test. A reused unit ID receives fresh facts on Join/SetSlot.
    if(const auto* unit=circuit->GetTeamUnit(id)) {
        auto* def=unit->GetCircuitDef();
        slots[id].radius=def->GetRadius();
        slots[id].coordinated=def->GetRangedPolicy().coordinated;
        largestFriendRadius=std::max(largestFriendRadius,slots[id].radius);
    }
    largestSpacing=std::max(largestSpacing,spacing);
    formations.Add(P(pos),id);
}
bool CRangedWorld::FreeSlot(int id,const AIFloat3& pos,float spacing) const
{
    const auto own=slots.find(id);
    const float radius=own==slots.end()?0.f:own->second.radius;
    const float friendRadius=std::max(largestFriendRadius,observation->FriendRadius());
    return !formations.Any(P(pos),std::max({spacing,largestSpacing,radius+friendRadius}),[&](int other) {
        const auto it=slots.find(other); if(other==id || it==slots.end()) return false;
        // D-228: Thug screen reservations must not exclude the entire narrow
        // firing band of a Starlight behind them. Other artillery pairs retain
        // their old spacing; FriendlyLine still forbids shooting through hulls.
        const float separation=own==slots.end()?std::max(spacing,it->second.spacing)
            :cohort::PairSpacing(spacing,it->second.spacing,own->second.coordinated,
                                 it->second.coordinated,radius+it->second.radius);
        return pos.SqDistance2D(it->second.pos)<separation*separation;
    });
}
void CRangedWorld::Nearby(const AIFloat3& pos,float radius,std::vector<int>& result) const
{
    result.clear(); enemies.Query(P(pos),radius,[&](int i) {
        if(contacts[i].pos.SqDistance2D(pos)<=radius*radius) result.push_back(i);
    });
}
bool CRangedWorld::KiteIgnored(const Contact& c) const
{
    if(c.ghost) return false;
    if(c.def==nullptr) {
        // Never-identified ground dot, moving beyond radar jiggle.
        if(!(kiteDotSpeed>0.f) || c.airDot || c.seenDef!=nullptr) return false;
        return c.velocity.x*c.velocity.x+c.velocity.z*c.velocity.z>kiteDotSpeed*kiteDotSpeed;
    }
    return kiteMinTech>0.f && c.mobile && c.tech<kiteMinTech && !c.def->IsEnemyRoleAny(CCircuitDef::COMM);
}
bool CRangedWorld::PorcHazardIgnored(const Contact& c) const
{
    // A structure (live or ghost, identified) outside the hull's porc_hazards list is no hazard.
    // Unidentified dots and blind-hit origins (no def) keep their hazard; mobiles are unchanged.
    const RangedPolicy* p=porcFilter;
    if(p==nullptr || !p->porcHazardList) return false;
    if(porcExempt>=0 && c.id==porcExempt) return true;   // the group's assault target
    // ... and every heavy porc of its cluster (within 1200 of it): a Bastion beside the Persecutor
    // being assaulted otherwise still keeps the group out of range (arena 2026-11-23).
    if(porcExempt>=0 && c.def!=nullptr && p->heavyPorcDefs.count(c.def->GetId())>0
        && c.pos.SqDistance2D(porcExemptPos)<=1200.f*1200.f) return true;
    if(c.def==nullptr) return false;
    if(c.mobile && !c.ghost) return false;
    return p->porcHazardDefs.count(c.def->GetId())==0;
}
bool CRangedWorld::AssaultJoin(int porc,int unit,int frame,int minGroup,int maxWaitFrames,int& waiting)
{
    // Owner 2026-11-23: bounded registry (stale observation->assaults dropped after 60 s, members after 3 s).
    for(auto it=observation->assaults.begin();it!=observation->assaults.end();) {
        if(frame-it->second.last>FRAMES_PER_SEC*60) it=observation->assaults.erase(it); else ++it;
    }
    CRangedObservation::Assault& a=observation->assaults[porc];
    if(a.first<0) a.first=frame;
    a.last=frame;
    a.waiting[unit]=frame;
    for(auto it=a.waiting.begin();it!=a.waiting.end();) {
        if(frame-it->second>FRAMES_PER_SEC*3) it=a.waiting.erase(it); else ++it;
    }
    waiting=int(a.waiting.size());
    if(a.go<0 && (waiting>=minGroup || frame-a.first>=maxWaitFrames)) {
        a.go=frame;
        circuit->LOG("RANGED: assault go porc=%d waiting=%d after=%.0fs",porc,waiting,float(frame-a.first)/FRAMES_PER_SEC);
    }
    return a.go>=0;
}
float CRangedWorld::GuardMetal(int porc,const AIFloat3& at,float radius) const
{
    std::vector<int> found;  // not "near": a Windows header macro
    Nearby(at,radius,found);
    float total=0.f;
    for(int i:found) {
        const auto& c=contacts[i];
        if(c.id==porc || c.def==nullptr || !c.armed || c.def->IsAbleToFly() || c.pos.y<-20.f) continue;
        if(c.pos.SqDistance2D(at)>radius*radius) continue;
        const float health=c.def->GetHealth()>0.f ? std::clamp(c.health/c.def->GetHealth(),0.f,1.f) : 1.f;
        total+=c.cost*health;
    }
    for(const auto& g:ghosts) {
        if(g.id==porc || g.def==nullptr || !g.armed || g.pos.SqDistance2D(at)>radius*radius) continue;
        total+=g.cost;
    }
    return total;
}
float CRangedWorld::AssaultMetal(const AIFloat3& at,float radius) const
{
    float total=0.f;
    for(const auto& [id,slot]:slots) {
        if(slot.pos.SqDistance2D(at)>radius*radius) continue;
        CCircuitUnit* u=circuit->GetTeamUnit(id);
        if(u==nullptr || u->IsDead() || !u->GetCircuitDef()->GetRangedPolicy().outrangeAssault) continue;
        total+=u->GetCircuitDef()->GetCostM()*std::clamp(u->GetHealthPercent(),0.f,1.f);
    }
    return total;
}
bool CRangedWorld::CommanderContact(const Contact& c)
{
    return !c.ghost && c.mobile && c.def!=nullptr && c.def->IsEnemyRoleAny(CCircuitDef::COMM);
}
bool CRangedWorld::SpamHazardIgnored(const Contact& c) const
{
    // Identified mobile spam of the hull's roster (the controller's Spam rule for identified contacts),
    // or a dot last seen as such. Never a ghost (structure) or a commander.
    const RangedPolicy* p=spamFilter;
    if(p==nullptr || c.ghost) return false;
    const CCircuitDef* d=c.def!=nullptr ? c.def : c.seenDef;
    if(d==nullptr || !d->IsMobile() || d->IsEnemyRoleAny(CCircuitDef::COMM)) return false;
    if(c.def!=nullptr && !c.mobile) return false;
    return (p->spamMaxCost>0.f && d->GetCostM()<=p->spamMaxCost) || p->spamDefs.count(d->GetId())>0;
}
bool CRangedWorld::Safe(const AIFloat3& from,const AIFloat3& to,float margin,bool escaping,float press,float ghostRange) const
{
    const AIFloat3 center=(from+to)*.5f;
    // Only static hazards can reject this predicate. Preserve the old bounds
    // for unusual negative margins; for ordinary nonnegative margins the
    // static maximum remains a conservative bound for the same exact test.
    const float query=(margin>=0.f && finiteStaticHazards?largestStaticRange:largestRange)+margin+std::sqrt(from.SqDistance2D(to))*.5f;
    const bool safe=!staticHazards.Any(P(center),query,[&](int i) {
        const auto& c=contacts[i];
        const float hazard=Hz(c,press);
        if(!(hazard>0.f)) return false;
        const float radius=hazard+margin;
        if(escaping) return !ranged::SafeSegment(P(from),P(to),P(c.pos),radius);
        return !(ranged::SegmentDistanceSq(P(c.pos),P(from),P(to))>=radius*radius);
    });
    if(verifyRangedQueries) {
        // Same live observation, old full-contact bounds/predicate. No commands
        // or RNG calls. Run separately from timing: this deliberately repeats
        // the old expensive query and checks static-bound reduction in-engine.
        bool legacy=true;
        enemies.Query(P(center),largestRange+margin+std::sqrt(from.SqDistance2D(to))*.5f,[&](int i) {
            const auto& c=contacts[i]; if(!legacy || Hz(c,press)<=0.f || c.mobile) return;
            const float radius=Hz(c,press)+margin;
            legacy=escaping ? ranged::SafeSegment(P(from),P(to),P(c.pos),radius)
                : ranged::SegmentDistanceSq(P(c.pos),P(from),P(to))>=radius*radius;
        });
        if(legacy!=safe) circuit->LOG("[INVARIANT] INV-161 ranged safety query differs from legacy predicate");
    }
    return safe && !GhostBlocks(from,to,margin,escaping,press,ghostRange);
}
bool CRangedWorld::GhostBlocks(const AIFloat3& from,const AIFloat3& to,float margin,bool escaping,float press,float ghostRange) const
{
    if(!(ghostRange>0.f) || ghosts.empty()) return false;
    const AIFloat3 center=(from+to)*.5f;
    return ghostHazards.Any(P(center),largestGhostHazard+std::max(0.f,margin)+std::sqrt(from.SqDistance2D(to))*.5f,[&](int i) {
        const auto& c=ghosts[i];
        if(c.groundRange>ghostRange) return false;
        const float hazard=Hz(c,press);
        if(!(hazard>0.f)) return false;
        const float radius=hazard+margin;
        if(escaping) return !ranged::SafeSegment(P(from),P(to),P(c.pos),radius);
        return !(ranged::SegmentDistanceSq(P(c.pos),P(from),P(to))>=radius*radius);
    });
}
// Owner 2026-11-07 (Sector 318C): an unseen heavy laser tower hit Thugs
// whose sight is shorter than its reach. Bounded: at most 32 live hazards per
// AI, merged when a new origin lies within 128 of an old one; expired on read.
void CRangedWorld::AddBlindHit(const AIFloat3& origin,float reach,int until)
{
    if(!(reach>0.f) || !std::isfinite(origin.x) || !std::isfinite(origin.z)) return;
    const int now=circuit->GetLastFrame();
    for(size_t i=0;i<blindHits.size();) {
        if(blindUntil[i]<=now) { blindHits[i]=blindHits.back(); blindHits.pop_back(); blindUntil[i]=blindUntil.back(); blindUntil.pop_back(); continue; }
        if(blindHits[i].pos.SqDistance2D(origin)<128.f*128.f) {
            blindHits[i].hazardRadius=std::max(blindHits[i].hazardRadius,reach);
            blindHits[i].groundRange=blindHits[i].hazardRadius;
            blindUntil[i]=std::max(blindUntil[i],until); return;
        }
        ++i;
    }
    if(blindHits.size()>=32) return;
    Contact c; c.id=-1; c.def=nullptr; c.pos=origin; c.armed=true; c.mobile=false; c.ghost=true;
    c.groundRange=reach; c.hazardRadius=reach; c.cost=0.f;
    blindHits.push_back(c); blindUntil.push_back(until);
}
const CRangedWorld::Contact* CRangedWorld::BlindDanger(const AIFloat3& pos,float margin,float& penetration)
{
    const int now=circuit->GetLastFrame();
    const Contact* deepest=nullptr; penetration=0.f;
    for(size_t i=0;i<blindHits.size();++i) {
        if(blindUntil[i]<=now) continue;
        const float depth=blindHits[i].hazardRadius+margin-std::sqrt(pos.SqDistance2D(blindHits[i].pos));
        if(depth>penetration) { penetration=depth; deepest=&blindHits[i]; }
    }
    return deepest;
}
bool CRangedWorld::BlindCovers(const AIFloat3& from,const AIFloat3& to,float margin,bool escaping)
{
    const int now=circuit->GetLastFrame();
    for(size_t i=0;i<blindHits.size();++i) {
        if(blindUntil[i]<=now) continue;
        const float r=blindHits[i].hazardRadius+margin;
        if(escaping ? !ranged::SafeSegment(P(from),P(to),P(blindHits[i].pos),r)
            : ranged::SegmentDistanceSq(P(blindHits[i].pos),P(from),P(to))<r*r) return true;
    }
    return false;
}
void CRangedWorld::NearbyGhosts(const AIFloat3& pos,float margin,float ghostRange,float press,std::vector<int>& result) const
{
    result.clear();
    if(!(ghostRange>0.f) || ghosts.empty()) return;
    ghostHazards.Query(P(pos),largestGhostHazard+std::max(0.f,margin),[&](int i) {
        const auto& c=ghosts[i];
        if(c.groundRange>ghostRange) return;
        const float hazard=Hz(c,press);
        if(hazard>0.f && pos.SqDistance2D(c.pos)<std::pow(hazard+margin,2.f)) result.push_back(i);
    });
}
float CRangedWorld::Danger(const AIFloat3& pos,float margin,float press,float ghostRange,float staticMargin) const
{
    float danger=0.f;
    const float fixedMargin=staticMargin<0.f?margin:staticMargin;
    const float queryMargin=std::max(margin,fixedMargin);
    enemies.Query(P(pos),largestRange+queryMargin,[&](int i) {
        const auto& c=contacts[i]; const float hazard=Hz(c,press); if(hazard<=0.f) return;
        const float m=c.mobile?margin:fixedMargin;
        if(pos.SqDistance2D(c.pos)<std::pow(hazard+m,2.f)) danger+=c.cost;
    });
    if(ghostRange>0.f && !ghosts.empty()) ghostHazards.Query(P(pos),largestGhostHazard+std::max(0.f,fixedMargin),[&](int i) {
        const auto& c=ghosts[i]; if(c.groundRange>ghostRange) return;
        const float hazard=Hz(c,press); if(hazard<=0.f) return;
        if(pos.SqDistance2D(c.pos)<std::pow(hazard+fixedMargin,2.f)) danger+=c.cost;
    });
    return danger;
}
std::string CRangedWorld::ExplainLeg(const AIFloat3& from,const AIFloat3& to,float margin,float press,float ghostRange,float staticMargin) const
{
    // Trace only: segment test as Safe (statics + ghosts, non-escaping) and point test as DangerSign at 'to'.
    std::string out; int n=0;
    const float fixedMargin=staticMargin<0.f?margin:staticMargin;
    const auto add=[&](const Contact& c,const char* why,float hz,float m,float dist) {
        if(n>=4) return; ++n;
        char buf[200];
        snprintf(buf,sizeof(buf)," [%s %s id=%d %s%s hz=%.0f m=%.0f dist=%.0f at=%.0f,%.0f]",why,
            c.def?c.def->GetDef()->GetName():"dot",c.id,c.ghost?"ghost":(c.mobile?"mobile":"static"),c.los?"":" nolos",hz,m,dist,c.pos.x,c.pos.z);
        out+=buf;
    };
    const auto scan=[&](const std::vector<Contact>& list,bool ghostList) {
        for(const auto& c:list) {
            if(ghostList && c.groundRange>ghostRange) continue;
            const float hz=Hz(c,press); if(!(hz>0.f)) continue;
            if(!c.mobile || c.ghost) {
                const float r=hz+margin;
                const float d2=ranged::SegmentDistanceSq(P(c.pos),P(from),P(to));
                if(d2<r*r) add(c,"leg",hz,margin,std::sqrt(d2));
            }
            const float m=(c.mobile && !c.ghost)?margin:fixedMargin;
            const float pd2=to.SqDistance2D(c.pos);
            if(c.cost>0.f && pd2<std::pow(hz+m,2.f)) add(c,"point",hz,m,std::sqrt(pd2));
        }
    };
    scan(contacts,false);
    if(ghostRange>0.f) scan(ghosts,true);
    return out.empty()?std::string(" [none]"):out;
}
int CRangedWorld::DangerSign(const AIFloat3& pos,float margin,float press,float ghostRange,float staticMargin) const
{
    // Callers ask ==0 or >0, not a magnitude. Nonnegative finite contributions
    // permit existence short-circuiting without changing either comparison.
    // Keep ordered accumulation for exceptional/negative values; -1 also
    // represents NaN, for which both original comparisons are false.
    int result;
    if(!nonnegativeHazardCosts) {
        const float value=Danger(pos,margin,press,ghostRange,staticMargin);
        result=value>0.f?1:value==0.f?0:-1;
    } else {
        const float fixedMargin=staticMargin<0.f?margin:staticMargin;
        const auto hit=[&](const Contact& c) {
            const float hazard=Hz(c,press);
            const float m=(c.mobile && !c.ghost)?margin:fixedMargin;
            return hazard>0.f && c.cost>0.f
                && pos.SqDistance2D(c.pos)<std::pow(hazard+m,2.f);
        };
        result=enemies.Any(P(pos),largestRange+std::max(margin,fixedMargin),[&](int i) { return hit(contacts[i]); }) ? 1 : 0;
        // Ghost costs are filtered finite and nonnegative at Refresh.
        if(result==0 && ghostRange>0.f && !ghosts.empty()
            && ghostHazards.Any(P(pos),largestGhostHazard+std::max(0.f,fixedMargin),[&](int i) {
                return ghosts[i].groundRange<=ghostRange && hit(ghosts[i]); })) result=1;
    }
    if(verifyRangedQueries) {
        const float value=Danger(pos,margin,press,ghostRange,staticMargin);
        const int expected=value>0.f?1:value==0.f?0:-1;
        if(result!=expected) circuit->LOG("[INVARIANT] INV-161 ranged danger sign differs from ordered sum");
    }
    return result;
}
int CRangedWorld::StaticDangerSign(const AIFloat3& pos,float staticMargin,float press,float ghostRange) const
{
    // Owner 2026-12-19 (press_shot): the static half of DangerSign. Same static
    // index and bound as Safe, so O(static hazards near pos) per call.
    const float m=std::max(0.f,staticMargin);
    const auto hit=[&](const Contact& c) {
        const float hazard=Hz(c,press);
        return hazard>0.f && c.cost>0.f && pos.SqDistance2D(c.pos)<std::pow(hazard+m,2.f);
    };
    if(staticHazards.Any(P(pos),(finiteStaticHazards?largestStaticRange:largestRange)+m,[&](int i) { return hit(contacts[i]); })) return 1;
    if(ghostRange>0.f && !ghosts.empty() && ghostHazards.Any(P(pos),largestGhostHazard+m,[&](int i) {
        return ghosts[i].groundRange<=ghostRange && hit(ghosts[i]); })) return 1;
    return 0;
}
bool CRangedWorld::FriendlySplash(int id,const AIFloat3& target,float radius) const
{
    if(radius<=16.f) return false;
    EnsureAllies();
    return allies.Any(P(target),radius+observation->FriendRadius(),[&](int i) {
        const auto& f=friends[i];
        return f.id!=id && target.SqDistance2D(f.pos)<std::pow(radius+f.radius,2.f);
    });
}
bool CRangedWorld::FriendlySplash(int id,const AIFloat3& target,float radius,const Weapon& weapon,float factor)
{
    if(factor<=0.f) return FriendlySplash(id,target,radius);
    if(radius<=16.f) return false;
    EnsureAllies();
    return allies.Any(P(target),radius+largestFriendRadius,[&](int i) {
        Friend& f=friends[i];
        if(f.id==id || target.SqDistance2D(f.pos)>=std::pow(radius+f.radius,2.f)) return false;
        if(!f.def || f.def->IsRoleComm()) return true;
        const int armor=MetadataFor(f.def).armor;
        const float hit=armor>=0 && size_t(armor)<weapon.damage.size()?weapon.damage[armor]*weapon.alphaScale:0.f;
        if(hit<=0.f) return false;
        if(f.combatHealth<0.f) f.combatHealth=circuit->GetUnitAPI()->GetCombatHealth(f.id);
        return f.combatHealth<factor*hit;
    });
}
void CRangedWorld::Statics(const AIFloat3& from,float radius,std::vector<StaticPost>& out) const
{
    out.clear();
    EnsureAllies();
    allies.Query(P(from),radius,[&](int i) {
        const Friend& f=friends[i];
        if(!f.def || f.def->IsMobile() || !f.screen || f.range<=0.f) return;
        if(from.SqDistance2D(f.pos)<=radius*radius) out.push_back({f.pos,f.range});
    });
}
bool CRangedWorld::HasScreen(int id,const AIFloat3& from,const AIFloat3& target) const
{
    EnsureAllies();
    const float distance=from.SqDistance2D(target);
    return allies.Any(P(from),700.f,[&](int i) {
        const auto& f=friends[i];
        return f.id!=id && f.screen && f.pos.SqDistance2D(target)<distance && f.pos.SqDistance2D(from)<490000.f;
    });
}
bool CRangedWorld::Engaged(int contact,float margin,int* ally) const
{
    if(ally) *ally=-1;
    if(contact<0 || size_t(contact)>=contacts.size()) return false;
    const auto& c=contacts[contact];
    // Only identified, currently visible ground contacts can be an allied
    // engagement; a radar dot or aircraft never pulls a precision gun forward.
    if(!c.def || !c.los || c.def->IsAbleToFly() || c.pos.y< -20.f) return false;
    if(engagedFrame!=frame || engagedMargin!=margin || engagedGeneration!=observation->ContactGeneration()) {
        engagedMemo.assign(contacts.size(),-1); // reuses capacity
        engagedFrame=frame; engagedMargin=margin; engagedGeneration=observation->ContactGeneration();
    }
    int& memo=engagedMemo[contact];
    if(memo<0) {
        // One bounded local query per contact per frame: O(allies near c).
        // Other assisters are excluded so assisting guns never bootstrap
        // each other forward. Allied teams' units are included because the
        // snapshot is GetFriendlyUnitIds (engine: same allyteam, not neutral).
        // The broad phase is sized by the largest screen range of ALL allies,
        // so this query needs the complete friend picture: one full read per
        // side per frame, shared by every assister of the ally team.
        EnsureAllies();
        observation->LoadAllFriends();
        int found=-1;
        allies.Any(P(c.pos),observation->ScreenRange()+margin+c.radius,[&](int k) {
            const auto& f=friends[k];
            if(!f.screen || f.assist || f.range<=0.f) return false;
            const float reach=f.range+margin+c.radius;
            if(f.pos.SqDistance2D(c.pos)>reach*reach) return false;
            found=k; return true;
        });
        memo=found+1;
    }
    if(memo>0 && ally) *ally=friends[memo-1].id;
    return memo>0;
}
bool CRangedWorld::FriendlyLine(const Weapon& w,int id,const AIFloat3& from,const AIFloat3& target) const
{
    // Ballistic/high-arc trajectories may legitimately clear a screen. For
    // direct and guided projectiles, reserve a conservative firing corridor;
    // engine avoidance alone did not prevent Medusa rockets hitting a radar.
    // Query local cells along this segment, not all allies for every target.
    if(w.fake || w.ballistic) return false;
    const AIFloat3 delta=target-from;
    const float length=delta.SqLength2D();
    if(length<1.f) return false;
    EnsureAllies();
    // Guided rockets curve in height and may descend after losing a target.
    // A straight-line height exemption let Medusa hit a radar on a hillside
    // after its target died. Require a clear 2-D corridor for guided weapons,
    // including their splash padding. Direct beams retain the height test.
    // The Medusa fixture requires zero allied damage as well as target kills.
    const float padding=w.guided ? std::max(8.f,w.splash) : 8.f;
    return allies.Any(P((from+target)*.5f),std::sqrt(length)*.5f+observation->FriendRadius()+padding,[&](int i) {
        const auto& f=friends[i];
        if(f.id==id) return false;
        const float t=((f.pos.x-from.x)*delta.x+(f.pos.z-from.z)*delta.z)/length;
        if(t<=0.f || t>=1.f) return false;
        const auto p=from+delta*t;
        const float radius=f.radius+padding;
        return f.pos.SqDistance2D(p)<radius*radius
            && (w.guided || std::fabs(f.pos.y-(p.y+24.f))<radius+24.f);
    });
}
float CRangedWorld::Range(const Weapon& w,const AIFloat3& from,const AIFloat3& to) const
{
    // Owner 2026-11-12: a static_exact_reach hull (Barrage) measures the height
    // difference to the ground under the target, not to its mid point: a 90-tall
    // Twin Guard cut the Barrage ring from 530 to 507, inside Beamer reach.
    const float toY=exactStatic ? std::min(to.y,circuit->GetTerrainManager()->GetAreaData()->GetElevationAt(to.x,to.z)) : to.y;
    // Owner 2026-11-15 (Kolmogorov: Fatboys and Myrmidons misjudged hills): the
    // engine's own reach (util/WeaponReach.h: TestRange + Cannon GetStaticRange2D),
    // shorter firing uphill, longer from a hilltop. The old ballistic estimate,
    // range minus the rise, never granted the downhill boost and under-cut uphill.
    weapon_reach::Ballistics b;
    b.range=w.range; b.heightMod=w.heightMod; b.cylinder=w.cylinder;
    if(w.ballistic) { b.kind=weapon_reach::Kind::CANNON; b.speed=w.speed; b.gravity=w.gravity; b.heightBoost=w.heightBoost; }
    else if(w.starburst) b.kind=weapon_reach::Kind::STARBURST;
    return weapon_reach::Reach2D(b,from.y,toY);
}
float CRangedWorld::StandoffRange(const Weapon& w,const AIFloat3& to,const AIFloat3& dir,float fraction) const
{
    const auto* area=circuit->GetTerrainManager()->GetAreaData();
    auto standAt=[&](float r) {
        AIFloat3 p(to.x+dir.x*r,0.f,to.z+dir.z*r);
        CTerrainManager::CorrectPosition(p);
        p.y=area->GetElevationAt(p.x,p.z);
        return p;
    };
    // Fixed point of r = Range(stand(r), to) * fraction from the flat guess; the
    // reach changes slowly with r, so two or three steps settle within 8 elmos.
    float r=w.range*fraction;
    for(int i=0;i<3;++i) {
        const float next=Range(w,standAt(r),to)*fraction;
        if(std::fabs(next-r)<8.f) return std::min(r,next);
        r=next;
        if(r<=0.f) break;
    }
    if(r>0.f) {
        // not settled: never stand where the last test says the shot falls short
        r=std::min(r,Range(w,standAt(r),to)*fraction);
        if(r>0.f) return r;
    }
    // Kolmogorov 2026-11-15 replay: a target on a plateau 300+ above is out of a
    // Fatboy's reach from any foot of the slope (the shell cannot climb that high).
    // Walk the ring inwards: the first radius whose own stand reaches is taken,
    // which puts the stand up on the plateau. At most 5 more elevation reads.
    static constexpr float steps[]={.85f,.7f,.55f,.4f,.25f};
    for(const float k:steps) {
        const float q=w.range*fraction*k;
        if(Range(w,standAt(q),to)*fraction>=q) return q;
    }
    return 0.f;
}
bool CRangedWorld::Trajectory(const Weapon& w,const AIFloat3& from,const AIFloat3& to) const
{
    if(w.fake) return true; // carrier requires actual firing fixture
    const auto* area=circuit->GetTerrainManager()->GetAreaData();
    // Owner 2026-12-05 (Darkside 34:00, a Catapult held T1 targets behind a small cliff and
    // never fired): a trajectoryHeight missile was "high", so always clear. Test its pursuit
    // curve as the engine does; a close target falls back to the straight ray below.
    bool line=false;
    if(w.pursuit.height>0.f) {
        const auto shot=weapon_reach::PursuitClear(w.pursuit,from.x,from.y+24.f,from.z,to.x,to.y+16.f,to.z,
            [area](float x,float z){ return area->GetElevationAt(x,z); });
        if(shot!=weapon_reach::PursuitShot::LINE) return shot==weapon_reach::PursuitShot::CLEAR;
        line=true;
    }
    if(w.high && !w.highFixed && !line) return true; // starburst, switchable arcs: range only
    const float distance=std::sqrt(from.SqDistance2D(to));
    // Owner 2026-11-24 (cliff-top Persecutor: the engine refused shots this called clear): 16-elmo
    // samples (32 stepped over cliff lips); as the engine, a cannon's last 1/16 is not tested and a
    // straight shot stopped by the ground within its AoE of the target still lands.
    const int steps=std::max(1,int(distance/16.f));
    const int last=w.ballistic ? std::max(1,int(steps*.9375f)) : steps;
    float tangent=0.f;
    if(w.ballistic && w.speed>0.f && w.gravity>0.f) {
        const float v2=w.speed*w.speed;
        const float disc=v2*v2-w.gravity*(w.gravity*distance*distance+2.f*(to.y-from.y)*v2);
        if(disc<0.f) return false;
        // a fixed highTrajectory=1 cannon takes the high root (CCannon::CalcWantedDir)
        tangent=((w.highFixed ? v2+std::sqrt(disc) : v2-std::sqrt(disc)))/std::max(1.f,w.gravity*distance);
    }
    for(int i=1;i<last;++i) {
        const float t=float(i)/steps, x=distance*t;
        const float y=w.ballistic && w.speed>0.f ? from.y+24.f+x*tangent-w.gravity*x*x*(1.f+tangent*tangent)/(2.f*w.speed*w.speed)
            : from.y+24.f+(to.y-from.y)*t;
        if(area->GetElevationAt(from.x+(to.x-from.x)*t,from.z+(to.z-from.z)*t)>y) {
            if(w.ballistic) return false;
            const float rest=distance-x, dy=to.y-y;
            return rest*rest+dy*dy<=std::max(64.f,w.splash*w.splash);
        }
    }
    return true;
}
void CRangedWorld::ReleaseShot(int owner)
{
    auto it=shots.find(owner); if(it==shots.end()) return;
    auto sum=reserved.find(it->second.target);
    if(sum!=reserved.end()) {
        sum->second-=it->second.damage;
        if(sum->second<.01f) reserved.erase(sum);
    }
    shots.erase(it);
}
void CRangedWorld::ReserveShot(int owner,int target,float damage,int until)
{
    ReleaseShot(owner); shots[owner]={target,until,damage}; reserved[target]+=damage;
    history.Touch(target).value.engaged=circuit->GetLastFrame();
    if(CRangedObservation::verify) legacyHistory[target].engaged=circuit->GetLastFrame();
}
float CRangedWorld::Reserved(int target,int owner) const
{
    const auto r=reserved.find(target); const auto s=shots.find(owner);
    return std::max(0.f,(r==reserved.end()?0.f:r->second)-(s!=shots.end() && s->second.target==target?s->second.damage:0.f));
}
float CRangedWorld::Progress(int target,float penalty) const
{
    const auto* entry=history.Find(target);
    const float progress=entry==nullptr?1.f:std::max(.05f,std::pow(penalty,float(entry->value.stalled)));
    if(CRangedObservation::verify) {
        const auto it=legacyHistory.find(target);
        const float legacy=it==legacyHistory.end()?1.f:std::max(.05f,std::pow(penalty,float(it->second.stalled)));
        if(legacy!=progress) circuit->LOG("[INVARIANT] INV-249 ranged progress differs from the erasing map (target %d)",target);
    }
    return progress;
}
float CRangedWorld::ClusterValue(const AIFloat3& target,float radius) const
{
    // A coarse density score, not predicted damage. Aggregate once per shared
    // snapshot so a dense battle does not become an enemy-pair scan for every
    // splash shooter. Cost depends on weapon footprint, not total army size.
    if(radius<32.f) return 0.f;
    float value=0.f;
    const int cells=int(std::ceil(std::min(512.f,radius)/128.f));
    const int x=int(target.x/128.f),z=int(target.z/128.f);
    for(int dz=-cells;dz<=cells;++dz) for(int dx=-cells;dx<=cells;++dx) {
        if(dx*dx+dz*dz>cells*cells) continue;
        const auto* cell=clusterValues.Find(x+dx,z+dz);
        if(cell) value+=*cell;
    }
    return value;
}
bool CRangedWorld::Escort(CCircuitUnit* sensor,AIFloat3& position)
{
    performance::Scope measured(circuit,performance::RANGED_ESCORT);
    Refresh();
    auto* d=sensor->GetCircuitDef(); const auto& meta=MetadataFor(d);
    const float radar=meta.radar, jammer=meta.jammer;
    static const bool trace=std::getenv("CIRCUIT_RANGED_TRACE")!=nullptr;
    const bool report=trace && frame%150==3;
    if(report) circuit->LOG("RANGED: escort sensor=%d radar=%.0f jammer=%.0f land=%d anchors=%u",sensor->GetId(),radar,jammer,int(d->IsLander()),unsigned(slots.size()));
    if((radar<=0.f && jammer<=0.f) || d->IsAbleToFly() || !d->IsLander()) return false;
    EnsureAllies();
    const bool isJammer=jammer>0.f;
    const auto pos=sensor->GetPos(frame);
    float best=-1.f; int anchor=-1;
    for(const auto& [id,slot]:slots) {
        if(!circuit->GetTerrainManager()->CanMoveToPos(sensor->GetArea(),slot.pos)) continue;
        AIFloat3 coveragePoint=slot.pos;
        if(!isJammer) {
            float nearest=2000.f*2000.f;
            enemies.Query(P(slot.pos),2000.f,[&](int i) {
                const float distance=slot.pos.SqDistance2D(contacts[i].pos);
                if(distance<nearest) { nearest=distance; coveragePoint=contacts[i].pos; }
            });
        }
        bool covered=false;
        allies.Query(P(coveragePoint),std::max(radar,jammer),[&](int i) {
            const auto& f=friends[i]; if(f.id==sensor->GetId()) return;
            // Radar over the firing line does not replace vision of targets.
            // A radar escort's scarce useful resource here is its allied LOS.
            const float reach=isJammer?f.jammer:f.los;
            if(reach>0.f && f.pos.SqDistance2D(coveragePoint)<reach*reach*.81f) covered=true;
        });
        for(const auto& [other,lease]:escorts) {
            if(other==sensor->GetId() || lease.jammer!=isJammer) continue;
            const auto a=slots.find(lease.anchor);
            if(a!=slots.end() && a->second.pos.SqDistance2D(slot.pos)<262144.f) covered=true;
        }
        if(covered) continue;
        auto* gun=circuit->GetTeamUnit(id);
        if(!gun) continue;
        AIFloat3 direction=isJammer ? circuit->GetSetupManager()->GetBasePos()-slot.pos : coveragePoint-slot.pos;
        if(direction.SqLength2D()<1.f) direction=circuit->GetSetupManager()->GetBasePos()-slot.pos;
        direction.Normalize2D();
        const float offset=gun->GetCircuitDef()->GetRangedPolicy().sensorOffset;
        AIFloat3 candidate=slot.pos+direction*offset;
        bool safe=false;
        // A short-range anchor may put the nominal forward sensor offset
        // inside static coverage. Try the firing line itself, then another
        // anchor; never reserve an unreachable/unsafe escort slot.
        for(int attempt=0;attempt<2;++attempt) {
            CTerrainManager::CorrectPosition(candidate);
            candidate.y=circuit->GetTerrainManager()->GetAreaData()->GetElevationAt(candidate.x,candidate.z);
            safe=circuit->GetTerrainManager()->CanMoveToPos(sensor->GetArea(),candidate)
                && Safe(pos,candidate,32.f,true) && DangerSign(candidate,32.f)==0;
            if(safe) break;
            candidate=slot.pos;
        }
        if(!safe) continue;
        const auto previous=escorts.find(sensor->GetId());
        const float value=slot.value/(256.f+std::sqrt(pos.SqDistance2D(slot.pos))) *
            (previous!=escorts.end() && previous->second.anchor==id?1.5f:1.f);
        if(value>best) { best=value; anchor=id; position=candidate; }
    }
    if(anchor<0) { if(report) circuit->LOG("RANGED: escort covered sensor=%d",sensor->GetId()); escorts.erase(sensor->GetId()); return false; }
    escorts[sensor->GetId()]={anchor,isJammer};
    if(report) circuit->LOG("RANGED: escort choice sensor=%d anchor=%d pos=%.0f,%.0f",sensor->GetId(),anchor,position.x,position.z);
    return true;
}
}
