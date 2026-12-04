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
    bool Observe(int count,int frame,int sustain,bool advancing) {
        if(first<0 || frame-sample>sustain*2 || count<initial/2) {
            first=frame; initial=count; peak=count; active=false;
        }
        sample=frame; peak=std::max(peak,count);
        active=active || (advancing && count>initial && frame-first>=sustain);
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
inline Point Arc(Point target,Point back,float radius,float angle);
// Expand smoothly from the swipe's tangent: zero initial radial derivative,
// then progressively turn outward. Arc distance, rather than a wall-clock
// timeout, controls this curve; waiting for cohesion cannot skip its entrance.
inline Point ExitArc(Point target,Point back,float radius,float distance,float outward) {
    const float r=std::max(64.f,radius);
    const float angle=std::atan(distance/r);
    const float opening=std::max(1.f,outward);
    const float growth=opening*(1.f-std::exp(-distance*distance/(2.f*opening*opening)));
    return Arc(target,back,r+growth,angle);
}
inline bool CutPass(int entered,int alive,float minimumHealth,float lossLimit,float hurt) {
    // Retreat at the limit, before the next casualty can exceed the budget.
    return entered>0 && (alive<=std::ceil(float(entered)*(1.f-lossLimit)) || minimumHealth<hurt);
}
inline int Support(int tanks,int numerator,int denominator=100) {
    return std::max(0,tanks)*std::max(0,numerator)/std::max(1,denominator);
}
inline Point Arc(Point target,Point back,float radius,float angle) {
    const float c=std::cos(angle),s=std::sin(angle);
    return {target.x+radius*(back.x*c-back.z*s), target.z+radius*(back.x*s+back.z*c)};
}
} // namespace circuit::defensive
