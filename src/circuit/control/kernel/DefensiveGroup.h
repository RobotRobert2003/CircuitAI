#pragma once
// Defensive formations: callback-thread, ally-owned evidence. No engine handles
// survive a callback. Tests: defensive_group_test.cpp. Damage coalesces by
// attacker (at most one damage sample/second); old evidence expires on read.
#include "terrain/RangedGeometry.h"
#include <algorithm>
#include <cmath>
#include <map>
#include <string>
#include <vector>

namespace circuit::defensive {
using ranged::Point;
inline float Progress(Point p, Point home, Point enemy) {
    const float x=enemy.x-home.x, z=enemy.z-home.z, d=x*x+z*z;
    return d>1.f ? ((p.x-home.x)*x+(p.z-home.z)*z)/d : 1.f;
}
struct Hit {
    int attacker=-1, victim=-1, frame=-1, first=-1, kills=0, lastKill=-1, lastStaticKill=-1;
    Point pos{}, firstPos{}, victimPos{}, staticVictimPos{};
    float tech=1.f;
};
struct History {
    std::map<int,Hit> hits;
    std::map<int,int> dead;
    int nextPrune=0;
    void Add(int attacker,int victim,int frame,Point pos,Point at,float tech,bool killed,bool structure=false) {
        dead.erase(attacker); // an engine id can be reused
        auto& h=hits[attacker];
        if(h.first<0) { h.first=frame; h.firstPos=pos; }
        h.attacker=attacker; h.victim=victim; h.frame=frame;
        h.pos=pos; h.tech=tech;
        // Later damage must not relocate an earlier kill across the boundary.
        if(killed || h.kills==0) h.victimPos=at;
        if(killed) {
            ++h.kills; h.lastKill=frame;
            if(structure) { h.lastStaticKill=frame; h.staticVictimPos=at; }
        }
    }
    void Prune(int frame,int memory) {
        if(frame<nextPrune) return;
        nextPrune=frame+30;
        for(auto i=hits.begin();i!=hits.end();) {
            if(frame-i->second.frame>memory) i=hits.erase(i); else ++i;
        }
        for(auto i=dead.begin();i!=dead.end();) {
            if(frame-i->second>memory*10) i=dead.erase(i); else ++i;
        }
    }
};
inline bool Advancing(const Hit& h,Point home,Point enemy,float boundary,int frame,int memory) {
    // Stopping to fire at our buildings is still an inward assault. For mobile
    // casualties alone, require observed advance to reject defending our push.
    const bool structure=h.lastStaticKill>=0 && frame-h.lastStaticKill<=memory
        && Progress(h.staticVictimPos,home,enemy)<=boundary;
    const bool moving=Progress(h.victimPos,home,enemy)<=boundary
        && Progress(h.firstPos,home,enemy)-Progress(h.pos,home,enemy)>.004f;
    return Progress(h.pos,home,enemy)<=boundary+.06f && (structure || moving);
}
struct Growth {
    int first=-1, sample=-1, initial=0, peak=0;
    bool active=false;
    // Owner 2026-12-18 (White Fire Remake: a human push walked into AI 15's base and no Brush Guard opened all
    // game; every sampled force there arrived whole, 18 -> 18 and 43 -> 35, so the old "count > initial" growth
    // rule never passed): a force that keeps its strength (the caller samples it only while it meets the size
    // or metal floor) for `sustain` frames on our side of the boundary is admitted, growing or not. Losing over
    // half of it, or no sample for 2 x sustain, starts the clock again.
    bool Observe(int count,int frame,int sustain,bool advancing) {
        if(first<0 || frame-sample>sustain*2 || count<initial/2) {
            first=frame; initial=count; peak=count; active=false;
        }
        sample=frame; peak=std::max(peak,count);
        active=active || (advancing && frame-first>=sustain);
        return active;
    }
};
// An admitted force can cross coarse cell boundaries while pausing to repair.
// Stable enemy IDs retain continuity; an unseen/dead force cannot seed a new
// admission after expiry. Owned by one controller, never engine pointers.
struct ForceMemory {
    std::map<int,int> members;
    bool Contains(int id,int frame,int memory) const {
        const auto i=members.find(id);
        return i!=members.end() && frame-i->second<=memory;
    }
    void Prune(int frame,int memory) {
        for(auto i=members.begin();i!=members.end();) {
            if(frame-i->second>memory) i=members.erase(i); else ++i;
        }
    }
};
enum class Phase { GATHER, APPROACH, SWEEP, PEEL, REPAIR, GUARD, ASSAULT };
inline bool Breakthrough(float own,float defenders,float ratio,bool ready) {
    return ready && defenders>0.f && own>=defenders*ratio;
}
inline float AnchorRadius(float reach,Point offset,Point outward) {
    const float radial=offset.x*outward.x+offset.z*outward.z;
    const float tangent=offset.z*outward.x-offset.x*outward.z;
    return std::sqrt(std::max(0.f,reach*reach-tangent*tangent))-radial;
}
// A terrain-projected slot can be far from the virtual centre (e.g. opposite
// rims of a crater). A hull already at its assigned slot cannot catch that
// centre; continue the route until the slots emerge on the far side instead.
inline bool WaitForCohesion(float centreDistance,float allowed,float slotDistance,float arrival) {
    return centreDistance>allowed && slotDistance>arrival;
}
inline Point BallOffset(int index,int count,Point forward,float spacing,float depth,float trail=0.f) {
    const int width=std::max(1,int(std::ceil(std::sqrt(float(count)))));
    const float rows=std::ceil(float(count)/float(width));
    const float lateral=(float(index%width)-float(width-1)*.5f)*spacing;
    const float back=(float(index/width)-(rows-1.f)*.5f)*depth+trail;
    return {-forward.z*lateral-forward.x*back,forward.x*lateral-forward.z*back};
}
inline bool Reformed(float centreGap,float memberGap,float tolerance,float radius) {
    return centreGap<tolerance && memberGap<radius+tolerance;
}
inline bool PassedFirst(Point pos,Point first,Point next,float clearance=0.f) {
    const float dx=next.x-first.x,dz=next.z-first.z;
    const float length=std::hypot(dx,dz);
    // A MOVE inside the engine's completion envelope can finish before its
    // queued continuation arrives, admitting an internal ATTACK ahead of it.
    return length>1.f && (pos.x-first.x)*dx+(pos.z-first.z)*dz>-std::max(0.f,clearance)*length;
}
inline Point Arc(Point target,Point back,float radius,float angle);
// The straight approach meets the firing circle tangentially on either side.
// Inside the circle there is no external tangent; join the nearest radius.
inline float EntryAngle(float distance,float radius,float side) {
    return side*std::acos(std::clamp(radius/std::max(std::max(1.f,radius),distance),0.f,1.f));
}
// Expand smoothly from the swipe's tangent: zero initial radial derivative,
// then progressively turn outward. Arc distance, rather than a wall-clock
// timeout, controls this curve; waiting for cohesion cannot skip its entrance.
inline float ExitSide(Point back,Point centre,Point mapCentre) {
    return -back.z*(mapCentre.x-centre.x)+back.x*(mapCentre.z-centre.z)>=0.f ? 1.f : -1.f;
}
inline float SwipeSide(Point back,Point heading,float fallback) {
    const float tangent=-back.z*heading.x+back.x*heading.z;
    return std::fabs(tangent)<.001f ? fallback : (tangent>0.f ? 1.f : -1.f);
}
inline Point ExitArc(Point target,Point back,float radius,float distance,float outward,float side=1.f) {
    const float r=std::max(64.f,radius);
    const float d=std::max(0.f,distance);
    const float angle=side*std::atan(d/(r+d));
    const float opening=std::max(1.f,outward);
    // Zero initial radial derivative preserves the swipe's tangent, then the
    // radius keeps growing. A capped radius stranded growing formations in
    // PEEL inside their enlarged safety envelope. The angle stays below45deg
    // so the path also keeps gaining distance on the original homeward side.
    const float growth=std::max(0.f,d+opening*std::expm1(-d/opening));
    return Arc(target,back,r+growth,angle);
}
inline bool CutPass(int entered,int alive,float minimumHealth,float lossLimit,float hurt) {
    // Retreat at the limit, before the next casualty can exceed the budget. A pass always tolerates one
    // loss: the old alive <= ceil(entered x (1 - loss)) equals entered for 1-4 hulls at loss 0.2, so
    // every small pass cut with nothing lost (All That Simmers 12-18: 2-4 Demons peeled 15 frames
    // after each engage, 4 times). Identical to the old rule whenever entered x loss >= 1.
    if(entered<=0) return false;
    const int allowed=std::max(1,int(std::floor(float(entered)*lossLimit+1e-4f)));
    return entered-alive>=allowed || minimumHealth<hurt;
}
inline int Support(int tanks,int numerator,int denominator=100) {
    return std::max(0,tanks)*std::max(0,numerator)/std::max(1,denominator);
}
inline Point Arc(Point target,Point back,float radius,float angle) {
    const float c=std::cos(angle),s=std::sin(angle);
    return {target.x+radius*(back.x*c-back.z*s), target.z+radius*(back.x*s+back.z*c)};
}
} // namespace circuit::defensive
