#include "control/kernel/DefensiveGroup.h"
#include <cassert>
#include <iostream>
#include <functional>
using namespace circuit::defensive;
int main() {
    assert(std::fabs(Progress({400,1200},{0,1000},{1000,1000})-.4f)<1e-6f);
    assert(std::fabs(Progress({600,900},{1000,1000},{0,1000})-.4f)<1e-6f);
    assert(Progress({0,0},{0,0},{0,0})==1.f);
    Hit stopped;
    stopped.pos=stopped.firstPos={400,0}; stopped.victimPos={350,0};
    assert(!Advancing(stopped,{0,0},{1000,0},.4f,100,2700)); // defending our mobile push
    stopped.lastStaticKill=100; stopped.staticVictimPos={350,0};
    assert(Advancing(stopped,{0,0},{1000,0},.4f,100,2700)); // stopped salvo into our economy
    assert(!Advancing(stopped,{0,0},{1000,0},.4f,2801,2700)); // old kill cannot admit a new push
    stopped.staticVictimPos={500,0};
    assert(!Advancing(stopped,{0,0},{1000,0},.4f,100,2700)); // outside our boundary
    stopped.victimPos={350,0}; stopped.firstPos={500,0};
    assert(Advancing(stopped,{0,0},{1000,0},.4f,100,2700));
    // Owner 2026-12-18: a force that keeps its strength for the sustain window is admitted, growing or not.
    // It must advance, and loss of over half the force (or no sample for 2 x sustain) restarts the clock.
    Growth g;
    assert(!g.Observe(8,0,900,true));
    assert(!g.Observe(8,899,900,true));
    assert(g.Observe(8,900,900,true));       // unchanged size, held 900 frames: admitted
    assert(!g.Observe(2,960,900,true));      // lost over half: restarts
    assert(!g.Observe(12,5000,900,true));    // stale: restarts
    Growth g2;
    assert(!g2.Observe(9,0,900,false));
    assert(!g2.Observe(9,901,900,false));     // not advancing: never admitted
    assert(g2.Observe(9,930,900,true));
    ForceMemory force;
    force.members[42]=100;
    assert(force.Contains(42,200,2700)); // same force after a coarse rebin
    assert(!force.Contains(43,200,2700)); // unrelated force cannot inherit
    assert(!force.Contains(42,2801,2700));
    force.Prune(2801,2700);
    assert(force.members.empty());
    History h;
    h.Add(4,10,0,{400,0},{350,0},1,false);
    h.Add(4,10,30,{300,0},{350,0},1,true);
    assert(h.hits.size()==1 && h.hits.begin()->second.first==0);
    assert(h.hits.begin()->second.kills==1);
    h.dead[4]=31;
    h.Prune(4000,2700);
    assert(h.hits.empty() && h.dead.count(4));
    h.Add(4,11,4010,{200,0},{250,0},1,true);
    assert(!h.dead.count(4)); // engine id reuse
    for(int victim=100;victim<10000;++victim) h.Add(4,victim,4020,{190,0},{250,0},1,false);
    assert(h.hits.size()==1 && h.hits.begin()->second.first==4010);
    assert(h.hits.begin()->second.lastKill==4010); // damage cannot refresh an old kill
    h.Add(5,12,5000,{400,0},{350,0},1,true,true);
    h.Add(5,13,5010,{400,0},{500,0},1,true,false);
    h.Add(5,14,5020,{400,0},{700,0},1,false);
    const auto& assault=h.hits.at(5);
    assert(assault.lastStaticKill==5000 && assault.staticVictimPos.x==350);
    assert(Advancing(assault,{0,0},{1000,0},.4f,5020,2700));
    assert(!Advancing(assault,{0,0},{1000,0},.4f,7701,2700));
    assert(!CutPass(10,9,.99f,.2f,.65f));
    assert(CutPass(10,8,.99f,.2f,.65f));
    assert(CutPass(10,10,.64f,.2f,.65f));
    assert(!CutPass(0,0,1.f,.2f,.65f));
    // 12-18: small passes are not cut with nothing lost; one loss still cuts them.
    assert(!CutPass(2,2,1.f,.2f,.65f));
    assert(!CutPass(4,4,1.f,.2f,.65f));
    assert(CutPass(2,1,1.f,.2f,.65f));
    assert(CutPass(5,4,1.f,.2f,.65f));
    assert(CutPass(9,8,1.f,.2f,.65f));   // unchanged: 9 x 0.2 = 1.8 allows one loss
    assert(WaitForCohesion(500.f,300.f,180.f,56.f));
    assert(!WaitForCohesion(500.f,300.f,20.f,56.f)); // projected crater slot reached
    assert(!WaitForCohesion(200.f,300.f,180.f,56.f)); // ordinary compact formation
    assert(!Reformed(20.f,700.f,140.f,300.f)); // centre alone cannot hide a stranded cohort member
    assert(Reformed(20.f,250.f,140.f,300.f));
    const auto rear=BallOffset(3,4,{1.f,0.f},56.f,56.f,250.f);
    assert(rear.x==-278.f && rear.z==28.f); // trailing utility is part of terrain clearance
    assert(Support(4,20)==0 && Support(5,20)==1 && Support(10,20)==2);
    assert(Support(1,50)==0 && Support(2,50)==1);
    assert(!Breakthrough(1799.f,1000.f,1.8f,true));
    assert(Breakthrough(1800.f,1000.f,1.8f,true));
    assert(!Breakthrough(1800.f,1000.f,1.8f,false));
    assert(!Breakthrough(1800.f,0.f,1.8f,true));
    // A world-fixed square translated around either side of a target still
    // gives a strict majority feasible firing positions at the median radius.
    for(int a=-65;a<=65;++a) {
        const float angle=float(a)/100.f;
        Point outward{std::cos(angle),std::sin(angle)};
        std::vector<float> feasible;
        for(int x=-2;x<=2;++x) for(int z=-2;z<=2;++z)
            feasible.push_back(AnchorRadius(400.f,{float(x*56),float(z*56)},outward));
        std::sort(feasible.begin(),feasible.end(),std::greater<float>());
        const float anchor=feasible[feasible.size()/2];
        int inRange=0;
        for(int x=-2;x<=2;++x) for(int z=-2;z<=2;++z)
            if(std::hypot(outward.x*anchor+x*56,outward.z*anchor+z*56)<=400.001f) ++inRange;
        assert(inRange*2>25);
    }
    // Updating a pair must not reverse a hull already on its second leg.
    assert(!PassedFirst({90,20},{100,0},{200,0}));
    assert(PassedFirst({110,20},{100,0},{200,0}));
    assert(PassedFirst({90,20},{100,0},{0,0}));
    assert(!PassedFirst({110,20},{100,0},{0,0}));
    assert(!PassedFirst({100,20},{100,0},{100,0}));
    // Preserve a forward pair before the first MOVE enters its completion
    // envelope, in both travel directions; distant joins remain unchanged.
    assert(PassedFirst({70,20},{100,0},{200,0},48.f));
    assert(!PassedFirst({40,20},{100,0},{200,0},48.f));
    assert(PassedFirst({130,20},{100,0},{0,0},48.f));
    assert(!PassedFirst({160,20},{100,0},{0,0},48.f));
    assert(!PassedFirst({100,20},{100,0},{100,0},48.f));
    // A straight entry must meet the circle's tangent without a sharp turn.
    for(float side:{-1.f,1.f}) for(float distance:{450.f,1000.f,2000.f}) {
        const float angle=EntryAngle(distance,400.f,side);
        const auto entry=Arc({0,0},{1,0},400.f,angle);
        const float dx=entry.x-distance,dz=entry.z;
        const float length=std::hypot(dx,dz);
        const Point tangent{-std::sin(angle)*side,std::cos(angle)*side};
        assert((dx*tangent.x+dz*tangent.z)/length>.99999f);
    }
    assert(EntryAngle(200.f,400.f,1.f)==0.f);
    // Exit starts tangent to the swipe, opens away, and never reverses across
    // the target. Waiting at distance zero preserves this same entrance.
    const auto start=ExitArc({0,0},{1,0},400,0,500);
    const auto first=ExitArc({0,0},{1,0},400,.01f,500);
    assert(std::fabs(start.x-400.f)<.001f && start.z==0.f);
    assert(std::fabs(first.x-start.x)<.001f && first.z>start.z);
    float previous=400.f;
    for(int distance=1;distance<=1000;++distance) {
        const auto exit=ExitArc({0,0},{1,0},400,float(distance),500);
        const float radius=std::hypot(exit.x,exit.z);
        assert(radius>=previous-.001f && exit.x>0.f && exit.z>0.f);
        previous=radius;
    }
    // A large, growing army must be able to leave a safety envelope wider
    // than the old radius+500 cap, keeping a homeward component throughout.
    const auto far=ExitArc({0,0},{1,0},400,4000,500);
    assert(std::hypot(far.x,far.z)>3000.f && far.x>2000.f);
    assert(ExitSide({-1,0},{100,100},{400,400})==-1.f);
    assert(ExitSide({1,0},{100,100},{400,400})==1.f);
    assert(SwipeSide({1,0},{-.8f,-.6f},1.f)==-1.f);
    assert(SwipeSide({1,0},{-.8f,.6f},-1.f)==1.f);
    assert(SwipeSide({1,0},{-1.f,0.f},-1.f)==-1.f);
    for(int distance=0;distance<=4000;distance+=10) {
        const auto right=ExitArc({0,0},{1,0},400,float(distance),500,1.f);
        const auto left=ExitArc({0,0},{1,0},400,float(distance),500,-1.f);
        assert(std::fabs(left.x-right.x)<.001f && std::fabs(left.z+right.z)<.001f);
    }
    // The swipe stays on a constant range circle on both map orientations;
    // neither entry nor exit is a chord through the enemy's center.
    for(int i=-65;i<=65;++i) {
        const auto p=Arc({100,200},{1,0},500,float(i)/100.f);
        assert(std::fabs(std::hypot(p.x-100,p.z-200)-500)<.001f);
        assert(p.x>100);
    }
    std::cout << "defensive group tests passed\n";
}
