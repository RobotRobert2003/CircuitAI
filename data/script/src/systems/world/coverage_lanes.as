// Strategic inspection rollout: fixed corridors drive FRONT commanders only.
// Assistance and dead-seat recovery are advisory proposals; they never replace
// the native commander route or issue unit orders. See KI-670.
#include "lanes.as"
#include "../presentation/widget_link.as"
#include "../sea/sea_layout.as"

namespace CoverageLanes {
    bool loaded=false, enabled=false, frontPublished=false;
    float tolerance=.2f, spacingWeight=32.f, resourceWeight=2.f, halfWidth=384.f;
    float minWidth=64.f;    // D-358: coverage.json min_width, the narrowest corridor a seat may take
    // D-356: the corridor consumers' levers (coverage.json), pushed natively
    // once; D-357: whether this AI's corridor is also its mex territory claim.
    float advance=512.f, rangeSlack=256.f, baseRadius=1200.f;
    bool defendFollows=false, claim=true;
    // D-359: assistance levers (coverage.json): whether seats help each other,
    // the surface threat (the commander's front_threat scale) on the lane ahead
    // of the commander that makes a seat ask, how far ahead it looks, and how
    // long a helper keeps the fork after the last request.
    bool assistEnabled=true;
    float assistThreat=3.f, assistAhead=1200.f;
    int assistSeconds=90;
    int nextTick=0, nextFront=0;
    string frontKey;
    string routeStatus="waiting", proposalStatus="none";
    // D-357: the corridor this AI last announced to its allies (re-sent when
    // the roster grows), and the message grammar:
    //   corridor|<version>|teamId|halfWidth|x,z,x,z,...   (no points: cleared)
    array<AIFloat3> published;
    int rosterSeen=-1;
    const string CorridorPrefix="corridor|";
    const int CorridorVersion=1;
    // D-359: the fixed seat and lane. The seat (rank among the side's FRONT
    // roster entries, dead or alive, by start position along the team axis)
    // changes only on explicit roster/terrain revisions, not pressure polls.
    // Assistance never modifies this executed commander lane.
    int fixedRank=-1, fixedCount=0, fixedClass=-1, fixedCorridor=-1;
    array<int> classCorridors;          // the class's corridors in lateral order at assignment
    array<AIFloat3> fixedPoints;        // the published fixed lane
    // Owner 2026-11-30: the allied FRONT lanes from their corridor messages, kept for the
    // battle squads (systems/combat/battle_squads.as): team id string -> array<AIFloat3>@.
    dictionary allyLanes;
    // D-359: assistance state and the message grammar:
    //   assist|<version>|teamId|corridor|progress|helperTeam|<1 asking, 0 released>
    const string AssistPrefix="assist|";
    const int AssistVersion=1;
    int helpingTeam=-1, helpingCorridor=-1, helpingUntil=-1;
    bool helpingDead=false;             // a dead seat's corridor: kept while it is dead
    array<AIFloat3> forkPoints;         // the routed link from the fork point to the helped corridor
    bool requesting=false;
    int requestedHelper=-1;
    dictionary requests;                // team id string -> frame of its last request (a seat under pressure does not help)
    void Load() {
        if(loaded)return;loaded=true;
        enabled=aiSetupMgr.ConfigBool("coverage/enabled",false);
        tolerance=aiSetupMgr.ConfigFloat("coverage/tolerance",.2f);
        spacingWeight=aiSetupMgr.ConfigFloat("coverage/spacing_weight",32.f);
        resourceWeight=aiSetupMgr.ConfigFloat("coverage/resource_weight",2.f);
        halfWidth=aiSetupMgr.ConfigFloat("coverage/half_width",384.f);
        minWidth=aiSetupMgr.ConfigFloat("coverage/min_width",64.f);
        advance=aiSetupMgr.ConfigFloat("coverage/advance",512.f);
        rangeSlack=aiSetupMgr.ConfigFloat("coverage/range_slack",256.f);
        baseRadius=aiSetupMgr.ConfigFloat("coverage/base_radius",1200.f);
        defendFollows=aiSetupMgr.ConfigBool("coverage/defend_follows_lane",false);
        claim=aiSetupMgr.ConfigBool("coverage/claim",true);
        assistEnabled=aiSetupMgr.ConfigBool("coverage/assist_enabled",true);
        assistThreat=aiSetupMgr.ConfigFloat("coverage/assist_threat",3.f);
        assistAhead=AiMax(0.f,AiMin(4096.f,aiSetupMgr.ConfigFloat("coverage/assist_ahead",1200.f)));
        assistSeconds=aiSetupMgr.ConfigInt("coverage/assist_seconds",90);
        laneSpacing=aiSetupMgr.ConfigFloat("field/corridors/lane_spacing",768.f);
        aiBattle.SetFrontLaneOptions(advance,rangeSlack,baseRadius,defendFollows);
        aiBattle.SetLaneFrontOptions(aiSetupMgr.ConfigFloat("coverage/front_horizon",0.f),
            aiSetupMgr.ConfigFloat("coverage/front_memory",20.f),aiSetupMgr.ConfigFloat("coverage/front_ratio",1.5f),
            aiSetupMgr.ConfigFloat("coverage/front_margin",128.f),aiSetupMgr.ConfigFloat("coverage/front_minimum_cost",100.f));
        GenericHelpers::LogUtil("[CoverageLane] enabled="+enabled+" advance="+int(advance)+" range_slack="+int(rangeSlack)
            +" base_radius="+int(baseRadius)+" defend_follows_lane="+defendFollows+" claim="+claim
            +" assist="+assistEnabled+" assist_threat="+assistThreat+" assist_ahead="+int(assistAhead)+" assist_seconds="+assistSeconds,1);
    }
    AIFloat3 Centre(const array<AIFloat3>& in points) {
        AIFloat3 p(0,0,0);for(uint i=0;i<points.length();++i)p+=points[i];
        return p/float(AiMax(1,int(points.length())));
    }
    bool Axis(AIFloat3& out ours,AIFloat3& out theirs) {
        array<AIFloat3> a=Lanes::AllyStarts(),b=Lanes::EnemyStarts();
        if(a.length()==0 || b.length()==0)return false;
        ours=Centre(a);theirs=Centre(b);return ours.SqDistance2D(theirs)>4096.f;
    }
    float Side(const AIFloat3& in p,const AIFloat3& in a,const AIFloat3& in b) {
        return -(p.x-a.x)*(b.z-a.z)+(p.z-a.z)*(b.x-a.x);
    }
    // Roster::WithRole contains remote instances. Add this instance exactly
    // once so all observers rank the same set; never mutate roster-owned entries.
    array<Team::Roster::Entry@>@ Seats(AiRole role) {
        array<Team::Roster::Entry@>@ result=Team::Roster::WithRole(role);
        bool found=false;
        for(uint i=0;i<result.length();++i)if(result[i].teamId==ai.teamId)found=true;
        if(!found && (Global::AISettings::Role==role
            || (role==AiRole::SEA && SeaLayout::PolicyActive()
                && Global::AISettings::Role==AiRole::TACTICAL))) {
            Team::Roster::Entry@ self=Team::Roster::Entry();
            self.teamId=ai.teamId;self.role=role;self.startPos=Global::Map::StartPos;
            self.startFactory=Global::AISettings::StartFactory;
            result.insertLast(self);
        }
        return result;
    }
    // Every ally sorts the same FRONT roster, dead entries included (D-359:
    // income-loss suspects retain their seats; recovery is advisory).
    // Team id breaks equal starts.
    void SeatOf(int teamId,const AIFloat3& in startPos,AiRole role,const AIFloat3& in a,const AIFloat3& in b,int& out rank,int& out count) {
        rank=0;count=1;const float own=Side(startPos,a,b);
        array<Team::Roster::Entry@>@ entries=Seats(role);
        for(uint i=0;i<entries.length();++i) {
            if(entries[i].teamId==teamId)continue;
            ++count;const float side=Side(entries[i].startPos,a,b);
            if(side<own || (side==own && entries[i].teamId<teamId))++rank;
        }
    }
    void Seat(AiRole role,const AIFloat3& in a,const AIFloat3& in b,int& out rank,int& out count) {
        SeatOf(ai.teamId,Global::Map::StartPos,role,a,b,rank,count);
    }
    bool NavalClearance(const AIFloat3& in p,int body,float clearance) {
        if(clearance<=0 || aiBattle.Height(p)>=-8.f || aiBattle.WaterBody(p,false)!=body)return false;
        const float step=AiMax(64.f,clearance*.5f);
        for(int ring=1;ring<=2;++ring)for(int spoke=0;spoke<12;++spoke) {
            const float angle=float(spoke)*6.2831853f/12.f, radius=float(ring)*step;
            const AIFloat3 q(p.x+cos(angle)*radius,0,p.z+sin(angle)*radius);
            if(q.x<0 || q.z<0 || q.x>=AiTerrainWidth() || q.z>=AiTerrainHeight()
                || aiBattle.Height(q)>=-8.f || aiBattle.WaterBody(q,false)!=body)return false;
        }
        return true;
    }
    AIFloat3 NavalOffshorePoint(const AIFloat3& in point,int body,float clearance) {
        if(NavalClearance(point,body,clearance))return point;
        const float limit=AiMax(384.f,clearance*1.5f);
        for(float radius=64.f;radius<=limit;radius+=64.f)for(int spoke=0;spoke<16;++spoke) {
            const float angle=float(spoke)*6.2831853f/16.f;
            const AIFloat3 q(point.x+cos(angle)*radius,0,point.z+sin(angle)*radius);
            if(q.x<0 || q.z<0 || q.x>=AiTerrainWidth() || q.z>=AiTerrainHeight()
                || !NavalClearance(q,body,clearance) || !aiBattle.IsPassable(q,Lanes::NAVAL))continue;
            return q;
        }
        return point;
    }
    bool NavalSegmentOpen(const AIFloat3& in a,const AIFloat3& in b,int body) {
        const float distance=sqrt(MapHelpers::SqDist(a,b));
        const int samples=AiMax(1,int(distance/64.f)+1);
        for(int i=1;i<samples;++i) {
            const float t=float(i)/float(samples);
            const AIFloat3 p(a.x+(b.x-a.x)*t,0.f,a.z+(b.z-a.z)*t);
            if(aiBattle.Height(p)>=-8.f || aiBattle.WaterBody(p,false)!=body
                || !aiBattle.IsPassable(p,Lanes::NAVAL)) return false;
        }
        return true;
    }
    void NormaliseNavalRoute(array<AIFloat3>& inout points,int body) {
        if(points.length()<4)return;
        const int farthestLookahead=AiMax(24,
            AiMin(128,Global::RoleSettings::Sea::SeaLaneSimplifyLookahead));
        array<AIFloat3> simple;
        simple.insertLast(points[0]);
        uint from=0;
        while(from+1<points.length()) {
            const uint last=points.length()-1;
            uint next=from+1;
            const uint limit=uint(AiMin(int(last),int(from)+farthestLookahead));
            for(uint candidate=limit;candidate>from+1;--candidate) {
                if(!NavalSegmentOpen(points[from],points[candidate],body))continue;
                next=candidate;
                break;
            }
            simple.insertLast(points[next]);
            from=next;
        }
        points=simple;
    }
    void SmoothNavalRoute(array<AIFloat3>& inout points,int body) {
        if(points.length()<3)return;
        array<AIFloat3> smooth;
        smooth.insertLast(points[0]);
        const int samples=6;
        for(uint i=0;i+1<points.length();++i) {
            const AIFloat3 p0=points[i==0 ? i : i-1];
            const AIFloat3 p1=points[i];
            const AIFloat3 p2=points[i+1];
            const AIFloat3 p3=points[i+2<points.length() ? i+2 : i+1];
            array<AIFloat3> curve;
            AIFloat3 previous=smooth[smooth.length()-1];
            bool open=true;
            for(int sample=1;sample<=samples;++sample) {
                const float t=float(sample)/float(samples), t2=t*t, t3=t2*t;
                AIFloat3 q=.5f*((2.f*p1)
                    +(-p0+p2)*t
                    +(2.f*p0-5.f*p1+4.f*p2-p3)*t2
                    +(-p0+3.f*p1-3.f*p2+p3)*t3);
                q.x=AiMax(AiMin(p1.x,p2.x),AiMin(AiMax(p1.x,p2.x),q.x));
                q.z=AiMax(AiMin(p1.z,p2.z),AiMin(AiMax(p1.z,p2.z),q.z));
                if(!NavalSegmentOpen(previous,q,body)) { open=false; break; }
                curve.insertLast(q); previous=q;
            }
            if(open) {
                for(uint sample=0;sample<curve.length();++sample)smooth.insertLast(curve[sample]);
            } else if(NavalSegmentOpen(smooth[smooth.length()-1],p2,body)) {
                smooth.insertLast(p2);
            } else {
                for(uint waypoint=i+1;waypoint<points.length();++waypoint) {
                    if(MapHelpers::SqDist(smooth[smooth.length()-1],points[waypoint])<1.f)continue;
                    smooth.insertLast(points[waypoint]);
                }
                points=smooth;
                return;
            }
        }
        points=smooth;
    }
    void NavalOffshoreRoute(array<AIFloat3>& inout points,int body,bool normalise=false) {
        const float clearance=Global::RoleSettings::Sea::SeaLaneShoreClearance;
        if(clearance<=0 || points.length()<3)return;
        // Endpoints may be a harbor mouth or a live contact at shore; only
        // interior lane geometry is shifted. Combat still closes to its target.
        for(uint i=1;i+1<points.length();++i)
            points[i]=NavalOffshorePoint(points[i],body,clearance);
        // Offshore correction is point-local and can turn adjacent 64-elmo
        // samples around opposite sides of a shoreline. Collapse only spans
        // whose full naval water line is passable; real channels and islands
        // still retain every necessary bend. The look-ahead bounds cost to
        // 24 samples per retained vertex (one refresh per lane, not per frame).
        if(normalise) {
            NormaliseNavalRoute(points,body);
            SmoothNavalRoute(points,body);
        }
    }
    // The corridor a seat holds: the class's corridors in lateral order shared
    // by rank (distinct while there are at least as many corridors as seats).
    int CorridorForRank(int rank,int count) {
        const int n=int(classCorridors.length());
        if(n==0 || count<=0)return -1;
        return classCorridors[uint(AiMin(n-1,int((float(rank)+.5f)/float(count)*float(n))))];
    }
    // D-361: the side's seats matched to the physical lanes in front of them.
    // Physical lanes are every class's corridors in lateral order, lanes of
    // different classes within half a lane spacing of each other being the
    // same ground. Seats in lateral order are matched to distinct physical
    // lanes minimising total lateral displacement (Hungarian assignment,
    // O(seats squared x lanes)); a seat may
    // only take a lane with a corridor of its class. Every ally computes the
    // same table from the same roster and field, so no message is needed.
    // With more seats than lanes, or without the table, the rank share applies.
    dictionary seatCorridor;            // team id string -> corridor id of the seat's fixed lane
    dictionary otherSeatLanes;          // both movement classes of each ally's physical lane
    int seatRevision=-1, assignmentRevision=0;
    string seatRoster;
    bool seatsMatched=false;
    float laneSpacing=768.f;            // field.json corridors/lane_spacing
    float LateralOf(const AIFloat3& in p,const AIFloat3& in a,const AIFloat3& in b) {
        return Side(p,a,b)/AiMax(1.f,sqrt(a.SqDistance2D(b)));
    }
    int ClassOfFactory(const string &in factory) { return UnitHelpers::IsT1VehicleLab(factory)?Lanes::LAND:Lanes::BOT; }
    bool ComputeSeats(const AIFloat3& in a,const AIFloat3& in b) {
        seatCorridor.deleteAll();
        otherSeatLanes.deleteAll();
        array<Team::Roster::Entry@>@ entries=Seats(AiRole::FRONT);
        array<int> seatTeam,seatCls;array<float> seatLat;array<AIFloat3> seatStart;
        // the roster may hold only the others: this seat is added from its own settings
        array<int> teams;array<AIFloat3> starts;array<string> factories;
        bool self=false;
        for(uint i=0;i<entries.length();++i) {
            teams.insertLast(entries[i].teamId);starts.insertLast(entries[i].startPos);factories.insertLast(entries[i].startFactory);
            if(entries[i].teamId==ai.teamId)self=true;
        }
        // Roster starts arrive as whole elmos; truncate our own the same way so
        // every ally builds a bit-identical table (D-460).
        if(!self){teams.insertLast(ai.teamId);starts.insertLast(AIFloat3(float(int(Global::Map::StartPos.x)),0.f,float(int(Global::Map::StartPos.z))));factories.insertLast(Global::AISettings::StartFactory);}
        for(uint i=0;i<teams.length();++i) {
            const float lat=LateralOf(starts[i],a,b);
            seatTeam.insertLast(teams[i]);seatLat.insertLast(lat);seatCls.insertLast(ClassOfFactory(factories[i]));seatStart.insertLast(starts[i]);
            for(uint j=seatTeam.length()-1;j>0 && (seatLat[j-1]>seatLat[j] || (seatLat[j-1]==seatLat[j] && seatTeam[j-1]>seatTeam[j]));--j) {
                const int t=seatTeam[j];seatTeam[j]=seatTeam[j-1];seatTeam[j-1]=t;
                const int c=seatCls[j];seatCls[j]=seatCls[j-1];seatCls[j-1]=c;
                const float l=seatLat[j];seatLat[j]=seatLat[j-1];seatLat[j-1]=l;
                const AIFloat3 s=seatStart[j];seatStart[j]=seatStart[j-1];seatStart[j-1]=s;
            }
        }
        if(seatTeam.length()==0)return false;
        // every class's corridors, sorted by lateral position
        array<float> allLat;array<int> allCls,allId;
        array<int> classes={Lanes::LAND,Lanes::BOT};
        for(uint k=0;k<2;++k) {
            array<int>@ ids=aiBattle.CorridorsForClass(classes[k],a,b,minWidth);
            if(ids is null)continue;
            for(uint i=0;i<ids.length();++i) {
                const AIFloat3 mid=aiBattle.CorridorPoint(ids[i],.5f);
                if(mid.x<0)continue;
                allLat.insertLast(LateralOf(mid,a,b));allCls.insertLast(classes[k]);allId.insertLast(ids[i]);
                for(uint j=allLat.length()-1;j>0 && allLat[j-1]>allLat[j];--j) {
                    const float l=allLat[j];allLat[j]=allLat[j-1];allLat[j-1]=l;
                    const int c=allCls[j];allCls[j]=allCls[j-1];allCls[j-1]=c;
                    const int d=allId[j];allId[j]=allId[j-1];allId[j-1]=d;
                }
            }
        }
        // physical lanes: the bot corridors (the finest list), each vehicle
        // corridor joining the nearest bot lane within half a spacing that has
        // no vehicle corridor yet, or standing as a lane of its own; no corridor
        // is lost to a chain of near neighbours
        array<float> laneLat;array<int> laneLand,laneBot;
        for(uint i=0;i<allLat.length();++i)if(allCls[i]==Lanes::BOT){laneLat.insertLast(allLat[i]);laneLand.insertLast(-1);laneBot.insertLast(allId[i]);}
        for(uint i=0;i<allLat.length();++i) {
            if(allCls[i]!=Lanes::LAND)continue;
            int best=-1;float bestD=laneSpacing*.5f;
            for(uint j=0;j<laneLat.length();++j) {
                const float d=abs(laneLat[j]-allLat[i]);
                if(laneLand[j]<0 && d<=bestD){bestD=d;best=int(j);}
            }
            if(best>=0){laneLand[uint(best)]=allId[i];continue;}
            uint j=laneLat.length();
            laneLat.insertLast(allLat[i]);laneLand.insertLast(allId[i]);laneBot.insertLast(-1);
            for(;j>0 && laneLat[j-1]>laneLat[j];--j) {
                const float l=laneLat[j];laneLat[j]=laneLat[j-1];laneLat[j-1]=l;
                const int x=laneLand[j];laneLand[j]=laneLand[j-1];laneLand[j-1]=x;
                const int y=laneBot[j];laneBot[j]=laneBot[j-1];laneBot[j-1]=y;
            }
        }
        const int m=int(seatTeam.length()),L=int(laneLat.length());
        if(L==0 || m>L)return false;
        // D-460 (KI-742): the cost of seat i on lane j, computed once (O(m L A)
        // over A allied starts). Squared lateral displacement: with absolute
        // differences every matching of seats lying on one side of two lanes
        // ties, and the solver returned a crossing one (Glitters: the corner
        // seat got the inner lane through its neighbour's base). Plus a
        // penalty per allied base the walk from the seat's start to the lane's
        // home end crosses, held by an ally nearer that end; plus a small
        // depth term so a tie gives the outer lane to the rearmost seat.
        const array<AIFloat3> allies=Lanes::AllyStarts();
        const float axisLength=AiMax(1.f,sqrt(a.SqDistance2D(b)));
        float minDepth=1e30f;
        array<float> depth(uint(m));
        for(int i=0;i<m;++i) {
            depth[uint(i)]=((seatStart[uint(i)].x-a.x)*(b.x-a.x)+(seatStart[uint(i)].z-a.z)*(b.z-a.z))/axisLength;
            minDepth=AiMin(minDepth,depth[uint(i)]);
        }
        float laneCentre=0.f;
        for(int j=0;j<L;++j)laneCentre+=laneLat[uint(j)];
        laneCentre/=float(L);
        array<float> cost(uint(m*L),Unusable);
        for(int i=0;i<m;++i)for(int j=0;j<L;++j) {
            const int id=seatCls[uint(i)]==Lanes::LAND?laneLand[uint(j)]:laneBot[uint(j)];
            if(id<0)continue;
            const float lateral=seatLat[uint(i)]-laneLat[uint(j)];
            float c=lateral*lateral;
            const AIFloat3 home=HomeEnd(id,a);
            if(home.x>=0.f)c+=CrossingPenalty(seatStart[uint(i)],home,allies);
            c+=SeatTieWeight*(depth[uint(i)]-minDepth)*abs(laneLat[uint(j)]-laneCentre);
            cost[uint(i*L+j)]=c;
        }
        // minimum-cost assignment of seats to distinct lanes (Hungarian method,
        // O(m^2 L)) over that table; a lane without a corridor of the seat's
        // class is unusable.
        array<float> u(uint(m+1),0.f),v(uint(L+1),0.f),minv(uint(L+1),0.f);
        array<int> p(uint(L+1),0),way(uint(L+1),0);
        array<bool> used(uint(L+1),false);
        for(int i=1;i<=m;++i) {
            p[0]=i;int j0=0;
            for(int j=0;j<=L;++j){minv[uint(j)]=1e30f;used[uint(j)]=false;}
            do {
                used[uint(j0)]=true;const int i0=p[uint(j0)];float delta=1e30f;int j1=0;
                for(int j=1;j<=L;++j) {
                    if(used[uint(j)])continue;
                    const float reduced=cost[uint((i0-1)*L+j-1)]-u[uint(i0)]-v[uint(j)];
                    if(reduced<minv[uint(j)]){minv[uint(j)]=reduced;way[uint(j)]=j0;}
                    if(minv[uint(j)]<delta){delta=minv[uint(j)];j1=j;}
                }
                for(int j=0;j<=L;++j) {
                    if(used[uint(j)]){u[uint(p[uint(j)])]+=delta;v[uint(j)]-=delta;}
                    else minv[uint(j)]-=delta;
                }
                j0=j1;
            } while(p[uint(j0)]!=0);
            do {const int j1=way[uint(j0)];p[uint(j0)]=p[uint(j1)];j0=j1;} while(j0!=0);
        }
        for(int j=1;j<=L;++j) {
            const int i=p[uint(j)];
            if(i<=0)continue;
            const int id=seatCls[uint(i-1)]==Lanes::LAND?laneLand[uint(j-1)]:laneBot[uint(j-1)];
            if(id<0){seatCorridor.deleteAll();return false;}   // only an unusable lane was left for a seat
            seatCorridor.set(""+seatTeam[uint(i-1)],int64(id));
            if(seatTeam[uint(i-1)]!=ai.teamId) {
                if(laneLand[uint(j-1)]>=0)otherSeatLanes.set(""+laneLand[uint(j-1)],true);
                if(laneBot[uint(j-1)]>=0)otherSeatLanes.set(""+laneBot[uint(j-1)],true);
            }
        }
        GenericHelpers::LogUtil("[CoverageLane] seats matched: "+m+" seats over "+L+" physical lanes ("+allLat.length()+" corridors)",1);
        return true;
    }
    // D-460 (KI-742) assignment levers. Unusable outranks any sum of real
    // costs (m <= 16 seats, squared lateral <= 1e8, penalties <= 16 x 1.44e6).
    const float Unusable=1e12f;
    const float SeatTieWeight=1e-4f;    // per elmo of depth x elmo of lane outerness
    // The end of a corridor nearer our side.
    AIFloat3 HomeEnd(int corridor,const AIFloat3& in ours) {
        const AIFloat3 p=aiBattle.CorridorPoint(corridor,0.f),q=aiBattle.CorridorPoint(corridor,1.f);
        if(p.x<0)return q;
        if(q.x<0)return p;
        return p.SqDistance2D(ours)<=q.SqDistance2D(ours)?p:q;
    }
    // baseRadius squared per allied base within baseRadius of the walk from
    // `start` to `home`, held by an ally nearer `home` (a teammate in front).
    // The seat's own base is the ally start within SelfMatchElmos of it:
    // roster starts are truncated to whole elmos, script starts are not.
    const float SelfMatchElmos=64.f;
    float CrossingPenalty(const AIFloat3& in start,const AIFloat3& in home,const array<AIFloat3>& in allies) {
        const float own=start.SqDistance2D(home),radiusSq=baseRadius*baseRadius;
        const float dx=home.x-start.x,dz=home.z-start.z,len2=dx*dx+dz*dz;
        float penalty=0.f;
        for(uint k=0;k<allies.length();++k) {
            const AIFloat3 o=allies[k];
            if(o.SqDistance2D(start)<SelfMatchElmos*SelfMatchElmos || o.SqDistance2D(home)>=own)continue;
            float u=len2>0.f?((o.x-start.x)*dx+(o.z-start.z)*dz)/len2:0.f;u=AiMax(0.f,AiMin(1.f,u));
            const float px=start.x+dx*u-o.x,pz=start.z+dz*u-o.z;
            if(px*px+pz*pz<radiusSq)penalty+=radiusSq;
        }
        return penalty;
    }
    int CorridorOfTeam(int teamId) {
        int64 id=-1;
        if(seatsMatched && seatCorridor.get(""+teamId,id))return int(id);
        return -1;
    }
    // The enemy start a seat heads for: the lateral match of its share.
    AIFloat3 EndFor(int rank,int count,const AIFloat3& in a,const AIFloat3& in b) {
        array<AIFloat3> enemies=Lanes::EnemyStarts();
        if(enemies.length()==0 || count<=0)return AIFloat3(-1,0,-1);
        for(uint i=1;i<enemies.length();++i)for(uint j=i;j>0 && Side(enemies[j],a,b)<Side(enemies[j-1],a,b);--j) {
            AIFloat3 swap=enemies[j];enemies[j]=enemies[j-1];enemies[j-1]=swap;
        }
        const float share=(float(rank)+.5f)/float(count);
        return enemies[uint(AiMin(int(enemies.length())-1,int(share*float(enemies.length()))))];
    }
    // D-358: a seat takes a corridor of the field's table (the planner's
    // obstacle-separated lanes, lateral order along the team axis, corridors
    // narrower than a formation excluded). Seats share the corridors by rank
    // when there are fewer corridors than seats. Until the table exists, or
    // on a profile without the field, the area-quantile solver remains the
    // fallback (KI-668 retires it once the corridor path is Played).
    int lastCorridor=-1;
    class NavalRouteCache {
        string key;
        int frame=0;
        array<AIFloat3> points;
    }
    array<NavalRouteCache@> navalRouteCache;
    string NavalRouteKey(const AIFloat3& in from,const AIFloat3& in to,
        const AIFloat3& in a,const AIFloat3& in b,float share,int seats) {
        const int bucket=1024;
        const int x=int(floor(from.x/float(bucket)))*bucket;
        const int z=int(floor(from.z/float(bucket)))*bucket;
        return x+","+z+":"+int(to.x)+","+int(to.z)+":"+int(a.x)+","+int(a.z)
            +":"+int(b.x)+","+int(b.z)+":"+int(share*1000.f)+":"+seats;
    }
    array<AIFloat3>@ CopyRoute(const array<AIFloat3>& in source) {
        array<AIFloat3>@ copy=array<AIFloat3>();
        for(uint i=0;i<source.length();++i)copy.insertLast(source[i]);
        return copy;
    }
    array<AIFloat3>@ CachedNavalRoute(const string &in key) {
        int found=-1;
        for(uint i=0;i<navalRouteCache.length();++i)
            if(navalRouteCache[i].key==key) { found=int(i); break; }
        if(found<0)return null;
        navalRouteCache[found].frame=ai.frame;
        return CopyRoute(navalRouteCache[found].points);
    }
    void CacheNavalRoute(const string &in key,const array<AIFloat3>& in points) {
        NavalRouteCache@ entry=NavalRouteCache(); entry.key=key; entry.frame=ai.frame;
        for(uint i=0;i<points.length();++i)entry.points.insertLast(points[i]);
        if(navalRouteCache.length()>=8) {
            int oldest=0;
            for(uint i=1;i<navalRouteCache.length();++i)
                if(navalRouteCache[i].frame<navalRouteCache[oldest].frame)oldest=int(i);
            navalRouteCache.removeAt(oldest);
        }
        navalRouteCache.insertLast(@entry);
    }
    // INV-237: a published front corridor is passable for its class along
    // every segment, sampled every 32 elmos on the field's own open-cell
    // raster (CorridorOpen, no snapping). The first and the last segment join
    // the snapped endpoints and are not sampled.
    void CheckPassable(const array<AIFloat3>& in centre,int cls,int corridor) {
        for(uint i=2;i+1<centre.length();++i) {
            const AIFloat3 a=centre[i-1],b=centre[i];
            const float len=sqrt(a.SqDistance2D(b));
            const int steps=AiMax(1,int(len/32.f));
            for(int k=0;k<=steps;++k) {
                const float t=float(k)/float(steps);
                const AIFloat3 p(a.x+(b.x-a.x)*t,0,a.z+(b.z-a.z)*t);
                if(!aiBattle.CorridorOpen(cls,p)) {
                    Invariants::Violation("INV-237", ""+corridor, "front corridor segment "+(i-1)+" crosses closed ground at ("+int(p.x)+","+int(p.z)+") for class "+cls);
                    return;
                }
            }
        }
    }
    bool PathPassable(const array<AIFloat3>& in points,int cls) {
        if (points.length()<2) return false;
        float previousHeight=0.0f;
        bool previousLand=false, havePrevious=false;
        for (uint i=1;i<points.length();++i) {
            const AIFloat3 a=points[i-1],b=points[i];
            const float length=sqrt(MapHelpers::SqDist(a,b));
            const int steps=AiMax(1,int(length/32.0f)+1);
            for (int step=0;step<=steps;++step) {
                const float t=float(step)/float(steps);
                const AIFloat3 p(a.x+(b.x-a.x)*t,0,a.z+(b.z-a.z)*t);
                if (!aiBattle.IsPassable(p,cls)) return false;
                const float height=aiBattle.Height(p);
                const bool land=height>=0.0f;
                if (havePrevious && abs(height-previousHeight)
                        >32.0f*1.5f) return false;
                previousHeight=height; previousLand=land; havePrevious=true;
            }
        }
        return true;
    }
    bool MoveDefPathPassable(const array<AIFloat3>& in points,int cls) {
        if (points.length()<2) return false;
        for (uint i=1;i<points.length();++i) {
            const AIFloat3 a=points[i-1],b=points[i];
            const int steps=AiMax(1,int(sqrt(MapHelpers::SqDist(a,b))/32.0f)+1);
            for (int step=0;step<=steps;++step) {
                const float t=float(step)/float(steps);
                const AIFloat3 p(a.x+(b.x-a.x)*t,0,a.z+(b.z-a.z)*t);
                if (!aiBattle.IsPassable(p,cls)) return false;
            }
        }
        return true;
    }
    array<AIFloat3>@ Route(const AIFloat3& in from,const AIFloat3& in to,const AIFloat3& in a,
            const AIFloat3& in b,int cls,float share,int seats,int matched=-1) {
        lastCorridor=-1;
        string navalKey="";
        if(cls==Lanes::NAVAL) {
            navalKey=NavalRouteKey(from,to,a,b,share,seats);
            array<AIFloat3>@ cached=CachedNavalRoute(navalKey);
            if(cached !is null)return cached;
        }
        array<int>@ corridors=aiBattle.CorridorsForClass(cls,a,b,minWidth);
        if(cls!=Lanes::NAVAL)classCorridors.resize(0);   // the sea lanes (sea_lanes.as) route here too; the FRONT list is the land one
        const bool corridorSeatsDistinct=cls!=Lanes::NAVAL
            || SeaMath::NavalCorridorSeatsDistinct(int(corridors is null ? 0 : corridors.length()),seats);
        // NAVAL starts, ends and detours use the connected-water distributed
        // solver, whose resource weight attracts the route through mex clusters.
        // Land classes retain their field corridor geometry.
        if(cls!=Lanes::NAVAL && corridors !is null && corridors.length()>0
            && corridorSeatsDistinct) {
            if(cls!=Lanes::NAVAL)for(uint i=0;i<corridors.length();++i)classCorridors.insertLast(corridors[i]);
            // D-361: the matched lane when the seats were matched, else the rank share
            int pick=AiMin(int(corridors.length())-1,int(share*float(corridors.length())));
            for(uint i=0;i<corridors.length();++i)if(corridors[i]==matched)pick=int(i);
            lastCorridor=corridors[uint(pick)];
            array<AIFloat3>@ centre=aiBattle.CorridorCentre(lastCorridor,from,to);
            // Only on a failed FRONT assignment, cached by frontKey. Try
            // nearest free lanes before sharing. A ranked enemy start may
            // be on a different island; never draw a straight leg to it.
            if((centre is null || centre.length()<2) && (cls==Lanes::LAND || cls==Lanes::BOT)) {
                const int original=lastCorridor;
                const int n=int(corridors.length());
                for(int pass=0;pass<4 && (centre is null || centre.length()<2);++pass) {
                    for(int step=0;step<2*n-1;++step) {
                        const int at=pick+(step%2==0 ? step/2 : -(step+1)/2);
                        if(at<0 || at>=n || (step==0 && pass<2))continue;
                        const int id=corridors[uint(at)];
                        const bool taken=seatsMatched && otherSeatLanes.exists(""+id);
                        if(taken!=(pass%2==1))continue;
                        AIFloat3 goal=to;
                        if(pass>=2) {
                            const AIFloat3 first=aiBattle.CorridorPoint(id,0.f),last=aiBattle.CorridorPoint(id,1.f);
                            if(first.x<0 || last.x<0)continue;
                            goal=first.SqDistance2D(b)<last.SqDistance2D(b)?first:last;
                        }
                        @centre=aiBattle.CorridorCentre(id,from,goal);
                        if(centre is null || centre.length()<2)continue;
                        lastCorridor=id;
                        GenericHelpers::LogUtil("[CoverageLane] retry team="+ai.teamId+" original="+original
                            +" selected="+id+" shared="+taken+" corridorEnd="+(pass>=2),1);
                        break;
                    }
                }
            }
            if(centre !is null && centre.length()>=2) {
                CheckPassable(centre,cls,lastCorridor);
                if(cls==Lanes::NAVAL)NavalOffshoreRoute(centre,aiBattle.WaterBody(from,false));
                GenericHelpers::LogUtil("[CoverageLane] corridor "+lastCorridor+" of "+corridors.length()+" class="+cls
                    +" rank-share="+share+" width="+int(aiBattle.CorridorWidth(lastCorridor))+" length="+int(aiBattle.CorridorLength(lastCorridor)),1);
                return centre;
            }
            lastCorridor=-1;
        }
        if(cls==Lanes::NAVAL && corridors !is null && corridors.length()>0) {
            GenericHelpers::LogUtil("[CoverageLane] distributed NAVAL seats="+seats
                +" corridors="+int(corridors.length())+" rank-share="+share,1);
        }
        const float routeResourceWeight=cls==Lanes::NAVAL
            ? Global::RoleSettings::Sea::SeaLaneResourceWeight : resourceWeight;
        const float routeSpacingWeight=cls==Lanes::NAVAL
            ? Global::RoleSettings::Sea::SeaLaneSpacingWeight : spacingWeight;
        array<AIFloat3>@ route=aiBattle.GetDistributedRoute(from,to,a,b,cls,share,seats,
            tolerance,routeSpacingWeight,routeResourceWeight,
            cls==Lanes::NAVAL ? Global::RoleSettings::Sea::SeaLaneDepthWeight : 0.f);
        if(cls==Lanes::NAVAL && route !is null) {
            NavalOffshoreRoute(route,aiBattle.WaterBody(from,false),true);
            CacheNavalRoute(navalKey,route);
            return CopyRoute(route);
        }
        return route;
    }
    // Snap only within the requested movement class. Native routing still
    // requires connectivity and refuses missing connections.
    AIFloat3 Nearby(const AIFloat3& in point,int cls) {
        for(int ring=0;ring<=16;++ring)for(int k=0;k<16;++k) {
            const float angle=float(k)*6.2831853f/16.f;
            AIFloat3 p(point.x+cos(angle)*float(ring)*64.f,0,point.z+sin(angle)*float(ring)*64.f);
            if(p.x<0 || p.z<0 || p.x>=AiTerrainWidth() || p.z>=AiTerrainHeight())continue;
            if(aiBattle.IsPassable(p,cls)){p.y=aiBattle.Height(p);return p;}
        }
        return AIFloat3(-1,0,-1);
    }
    // Collinear interior points are dropped from both encodings; the corridor
    // distance and progress are the same on the thinned polyline.
    array<AIFloat3>@ Thin(const array<AIFloat3>& in points) {
        array<AIFloat3> thinned;
        for(uint i=0;i<points.length();++i) {
            if(i>0 && i+1<points.length()) {
                const AIFloat3 a=points[i]-points[i-1],b=points[i+1]-points[i];
                if(abs(a.x*b.z-a.z*b.x)<1.f)continue;
            }
            thinned.insertLast(points[i]);
        }
        return thinned;
    }
    // ---- polyline geometry on the fixed lane (O(vertices), once per poll)
    float Length(const array<AIFloat3>& in points) {
        float total=0;for(uint i=1;i<points.length();++i)total+=sqrt(points[i].SqDistance2D(points[i-1]));
        return total;
    }
    // Progress (elmos from the first vertex) of the nearest point of the
    // polyline to p, and the distance to it.
    float Progress(const array<AIFloat3>& in points,const AIFloat3& in p,float& out distance) {
        float best=1e30f,at=0,walked=0;
        for(uint i=1;i<points.length();++i) {
            const AIFloat3 a=points[i-1],b=points[i];
            const float dx=b.x-a.x,dz=b.z-a.z,len2=dx*dx+dz*dz,len=sqrt(len2);
            float u=len2>0?((p.x-a.x)*dx+(p.z-a.z)*dz)/len2:0;u=AiMax(0.f,AiMin(1.f,u));
            const float px=a.x+dx*u-p.x,pz=a.z+dz*u-p.z,d=sqrt(px*px+pz*pz);
            if(d<best){best=d;at=walked+len*u;}
            walked+=len;
        }
        distance=best;return at;
    }
    // Owner 2026-12-18 (The Tartar Steppe, AI 15 on P16): Progress restricted to the lane between
    // progress lo and hi. A lane that folds (a spike up to the map edge and back) passes close to
    // itself; the plain nearest point then jumps back across the fold. O(points).
    float ProgressWithin(const array<AIFloat3>& in points,const AIFloat3& in p,float lo,float hi,float& out distance) {
        float best=1e30f,at=AiMax(0.f,lo),walked=0;
        for(uint i=1;i<points.length();++i) {
            const AIFloat3 a=points[i-1],b=points[i];
            const float dx=b.x-a.x,dz=b.z-a.z,len2=dx*dx+dz*dz,len=sqrt(len2);
            if(walked+len<lo || walked>hi || len<=0){walked+=len;continue;}
            const float uLo=AiMax(0.f,(lo-walked)/len),uHi=AiMin(1.f,(hi-walked)/len);
            float u=((p.x-a.x)*dx+(p.z-a.z)*dz)/len2;u=AiMax(uLo,AiMin(uHi,u));
            const float px=a.x+dx*u-p.x,pz=a.z+dz*u-p.z,d=sqrt(px*px+pz*pz);
            if(d<best){best=d;at=walked+len*u;}
            walked+=len;
        }
        distance=best;return at;
    }
    // The point at a progress, and the index of the last vertex at or before it.
    AIFloat3 PointAt(const array<AIFloat3>& in points,float progress,int& out index) {
        index=0;
        if(points.length()==0)return AIFloat3(-1,0,-1);
        float walked=0;
        for(uint i=1;i<points.length();++i) {
            const float len=sqrt(points[i].SqDistance2D(points[i-1]));
            if(walked+len>=progress) {
                const float u=len>0?AiMax(0.f,AiMin(1.f,(progress-walked)/len)):0;
                index=int(i)-1;
                AIFloat3 p=points[i-1]+(points[i]-points[i-1])*u;p.y=aiBattle.Height(p);return p;
            }
            walked+=len;
        }
        index=int(points.length())-1;return points[points.length()-1];
    }
    // Owner 2026-11-30: the lanes battle squads walk. Our own fixed lane (a FRONT seat) and every
    // allied FRONT lane, by team id; LaneOf gives one oriented from our side to the nearest enemy
    // start (a copy), null when that team has no lane. O(teams) / O(points).
    array<int>@ LaneTeams() {
        array<int> teams;
        if(frontPublished && fixedPoints.length()>=2)teams.insertLast(ai.teamId);
        array<string>@ keys=allyLanes.getKeys();
        for(uint i=0;i<keys.length();++i)teams.insertLast(int(parseInt(keys[i])));
        return teams;
    }
    array<AIFloat3>@ LaneOf(int team) {
        array<AIFloat3> points;
        if(team==ai.teamId){if(!frontPublished || fixedPoints.length()<2)return null;points=fixedPoints;}
        else{array<AIFloat3>@ p=null;if(!allyLanes.get(""+team,@p) || p is null || p.length()<2)return null;points=p;}
        const array<AIFloat3> enemies=Lanes::EnemyStarts();
        float first=1e30f,last=1e30f;
        for(uint i=0;i<enemies.length();++i){
            first=AiMin(first,points[0].SqDistance2D(enemies[i]));
            last=AiMin(last,points[points.length()-1].SqDistance2D(enemies[i]));
        }
        if(first<last)points.reverse();
        return points;
    }
    AIFloat3 CommanderPos() {
        CCircuitUnit@ c=Builder::commander;
        return c is null?AIFloat3(-1,0,-1):c.GetPos(ai.frame);
    }
    // ---- publication
    // frontlanes state: 1;frame;<factory,kind,contact,x,z,...>;... Record 0 kind 2
    // is the fixed lane; contact is the first vertex of its unsupplied section
    // (-1: all supplied). Record 1 kind 3 is the fork link while assisting.
    string Record(int factory,int kind,int contact,const array<AIFloat3>& in points) {
        string payload=""+factory+","+kind+","+contact;
        array<AIFloat3>@ thin=Thin(points);
        for(uint i=0;i<thin.length();++i) payload+=","+int(thin[i].x)+","+int(thin[i].z);
        return payload;
    }
    void PublishWidget() {
        if(!frontPublished || fixedPoints.length()<2) {
            WidgetLink::SetState("frontlanes",WidgetLink::Line("frontlanes","1;"+ai.frame));return;
        }
        string payload="1;"+ai.frame+";"+Record(0,2,-1,fixedPoints);
        // Proposals are published separately; legacy lane renderers cannot
        // accidentally show an advisory fork as an executed movement plan.
        WidgetLink::SetState("frontlanes",WidgetLink::Line("frontlanes",payload));
    }
    // D-357: this AI's corridor as its allies' mex territory input. Applied
    // natively here and broadcast once per publication; a grown roster re-sends.
    string EncodeCorridor(const array<AIFloat3>& in points) {
        string payload=CorridorPrefix+CorridorVersion+"|"+ai.teamId+"|"+int(halfWidth)+"|";
        array<AIFloat3>@ thin=Thin(points);
        for(uint i=0;i<thin.length();++i) payload+=(i>0?",":"")+int(thin[i].x)+","+int(thin[i].z);
        return payload;
    }
    // D-456/C5: allies read this message for two things, the mex territory
    // (claim) and their factory corridors. Send it when either is in use.
    bool Broadcasts() {
        return claim || aiSetupMgr.ConfigBool("factory_corridors/enabled",true);
    }
    // D-460 (KI-744): the lane road reserved past the factory corridors'
    // connection point: max(road_share x the map's length along the team
    // axis, the distance until the lane has passed every allied start by
    // base_radius), capped by the lane. 0 road_share turns it off.
    array<AIFloat3>@ RoadPoints(const array<AIFloat3>& in points) {
        array<AIFloat3> road;
        const float share=aiSetupMgr.ConfigFloat("factory_corridors/road_share",.2f);
        AIFloat3 a,b;
        if(share<=0.f || points.length()<2 || !Axis(a,b))return road;
        const float length=AiMax(1.f,sqrt(a.SqDistance2D(b)));
        const float ux=(b.x-a.x)/length,uz=(b.z-a.z)/length;
        const float mapLength=abs(float(AiTerrainWidth())*ux)+abs(float(AiTerrainHeight())*uz);
        const array<AIFloat3> allies=Lanes::AllyStarts();
        float front=-1e30f;
        for(uint i=0;i<allies.length();++i)front=AiMax(front,(allies[i].x-a.x)*ux+(allies[i].z-a.z)*uz);
        front+=baseRadius;
        float passed=0.f,walked=0.f;
        for(uint i=1;i<points.length() && passed<=0.f;++i) {
            walked+=sqrt(points[i].SqDistance2D(points[i-1]));
            if((points[i].x-a.x)*ux+(points[i].z-a.z)*uz>=front)passed=walked;
        }
        const float total=Length(points);
        const float wanted=AiMin(total,AiMax(share*mapLength,passed>0.f?passed:total));
        road.insertLast(points[0]);
        walked=0.f;
        for(uint i=1;i<points.length();++i) {
            const float step=sqrt(points[i].SqDistance2D(points[i-1]));
            if(walked+step>=wanted) {
                road.insertLast(points[i-1]+(points[i]-points[i-1])*((wanted-walked)/AiMax(step,1e-3f)));
                break;
            }
            road.insertLast(points[i]);walked+=step;
        }
        return road;
    }
    void Claim(const array<AIFloat3>& in points) {
        array<AIFloat3>@ thin=Thin(points);
        aiTerrainMgr.SetFactoryLane(ai.teamId,thin);
        // D-460: FRONT factories now face this lane, and its road is held.
        aiTerrainMgr.SetFactoryFacingGoal(FrontLayout::ForwardGoal());
        aiTerrainMgr.SetFactoryLaneRoad(RoadPoints(points),ai.GetCircuitDef(Global::AISettings::StartFactory));
        if(claim)aiEconomyMgr.SetMexCorridor(ai.teamId,thin,halfWidth);
        published=thin;
        rosterSeen=Team::Roster::Count();
        if(Broadcasts())AiSendMessage(EncodeCorridor(points));
    }
    void Unclaim() {
        if(published.length()==0)return;
        array<AIFloat3> empty;
        aiTerrainMgr.SetFactoryLane(ai.teamId,empty);
        aiTerrainMgr.SetFactoryLaneRoad(empty,null);
        aiEconomyMgr.SetMexCorridor(ai.teamId,empty,halfWidth);
        published.resize(0);
        if(Broadcasts())AiSendMessage(EncodeCorridor(empty));
    }
    // ---- assistance (D-359)
    dictionary deadSince;               // team id string -> first frame its income read zero
    // The engine's team income, read on demand (UpdateTeamEconomy fills the
    // entry); a dead team has none. A seat counts as dead only after two polls
    // without income, and never in the first minute while incomes settle.
    bool Dead(int teamId) {
        const bool noIncome=aiEconomyMgr.UpdateTeamEconomy(teamId) && !aiEconomyMgr.IsTeamAlive(teamId);
        const string k=""+teamId;
        if(!noIncome){deadSince.delete(k);return false;}
        int64 since=-1;
        if(!deadSince.get(k,since)){deadSince.set(k,int64(ai.frame));return false;}
        return ai.frame>=60*SECOND && ai.frame-int(since)>=20*SECOND;
    }
    bool RecentlyAsked(int teamId) {
        int64 frame=-1;
        return requests.get(""+teamId,frame) && ai.frame-int(frame)<=assistSeconds*SECOND;
    }
    // The seat under pressure picks its helper so exactly one answers: the
    // laterally adjacent living seat whose own corridor's choke carries the
    // lower surface threat, not one that is asking itself; the lower team id
    // breaks ties. -1 when no neighbour can help.
    int ChooseHelper(const AIFloat3& in a,const AIFloat3& in b) {
        array<Team::Roster::Entry@>@ entries=Seats(AiRole::FRONT);
        int best=-1;float bestThreat=1e30f;
        for(uint i=0;i<entries.length();++i) {
            Team::Roster::Entry@ e=entries[i];
            if(e.teamId==ai.teamId || RecentlyAsked(e.teamId) || Dead(e.teamId))continue;
            int rank,count;SeatOf(e.teamId,e.startPos,AiRole::FRONT,a,b,rank,count);
            if(rank!=fixedRank-1 && rank!=fixedRank+1)continue;
            int corridor=CorridorOfTeam(e.teamId);
            if(corridor<0)corridor=CorridorForRank(rank,count);
            if(corridor<0 || corridor==fixedCorridor)continue;
            const float threat=aiBattle.SurfThreat(aiBattle.CorridorChoke(corridor));
            if(threat<bestThreat || (threat==bestThreat && e.teamId<best)){bestThreat=threat;best=e.teamId;}
        }
        return best;
    }
    // The lane ahead of the commander (assist_ahead elmos, 128-elmo steps) is
    // held by surface threat above assist_threat.
    bool NeedsHelp() {
        const AIFloat3 c=CommanderPos();
        if(c.x<0 || fixedPoints.length()<2)return false;
        float distance;const float from=Progress(fixedPoints,c,distance);
        const float to=AiMin(Length(fixedPoints),from+assistAhead);
        int index;
        for(float d=from;d<=to;d+=128.f)if(aiBattle.SurfThreat(PointAt(fixedPoints,d,index))>assistThreat)return true;
        return false;
    }
    // Who merges a dead seat's corridor: the living seat nearest by rank, the
    // lower rank on a tie. Every ally evaluates the same roster.
    int MergerFor(int deadRank,const AIFloat3& in a,const AIFloat3& in b) {
        array<Team::Roster::Entry@>@ entries=Seats(AiRole::FRONT);
        int best=-1,bestGap=1<<30,bestRank=1<<30;
        for(uint i=0;i<entries.length();++i) {
            Team::Roster::Entry@ e=entries[i];
            if(e.teamId!=ai.teamId && Dead(e.teamId))continue;
            int rank,count;SeatOf(e.teamId,e.startPos,AiRole::FRONT,a,b,rank,count);
            const int gap=AiMax(rank-deadRank,deadRank-rank);
            if(gap>0 && (gap<bestGap || (gap==bestGap && rank<bestRank))){bestGap=gap;bestRank=rank;best=e.teamId;}
        }
        return best;
    }
    void BeginHelp(int team,int corridor,bool dead,const AIFloat3& in a,const AIFloat3& in b) {
        if(fixedPoints.length()<2 || corridor<0 || fixedClass<0)return;
        if(helpingTeam==team && helpingCorridor==corridor) {   // renewed
            helpingUntil=ai.frame+assistSeconds*SECOND;helpingDead=helpingDead || dead;return;
        }
        array<int>@ compatible=aiBattle.CorridorsForClass(fixedClass,a,b,minWidth);
        bool legal=false;
        if(compatible !is null)for(uint i=0;i<compatible.length();++i)if(compatible[i]==corridor)legal=true;
        if(!legal){proposalStatus="movement-class mismatch";return;} // Never route vehicles on bot-only ground.
        const AIFloat3 c=CommanderPos();
        float distance;const float progress=c.x<0?0.f:Progress(fixedPoints,c,distance);
        int index;const AIFloat3 fork=PointAt(fixedPoints,progress,index);
        array<AIFloat3>@ link=aiBattle.CorridorLink(corridor,fork);
        if(link is null || link.length()<2) {
            proposalStatus="no passable helper link";
            GenericHelpers::LogUtil("[CoverageLane] assist refused: no link from progress "+int(progress)+" to corridor "+corridor,1);return;
        }
        Team::Roster::Entry@ e=Team::Roster::Get(team);
        int rank,count;
        if(e !is null)SeatOf(e.teamId,e.startPos,AiRole::FRONT,a,b,rank,count);else{rank=fixedRank;count=fixedCount;}
        const AIFloat3 theirEnd=Nearby(EndFor(rank,count,a,b),fixedClass);
        array<AIFloat3> merged;
        for(int i=0;i<=index;++i)merged.insertLast(fixedPoints[uint(i)]);
        for(uint i=0;i<link.length();++i)merged.insertLast(link[i]);
        if(theirEnd.x>=0) {
            array<AIFloat3>@ rest=aiBattle.CorridorCentre(corridor,link[link.length()-1],theirEnd);
            if(rest !is null)for(uint i=1;i<rest.length();++i)merged.insertLast(rest[i]);
        }
        if(merged.length()<2)return;
        proposalStatus=dead?"income-loss suspect":"observed lane pressure";
        helpingTeam=team;helpingCorridor=corridor;helpingDead=dead;
        helpingUntil=ai.frame+assistSeconds*SECOND;
        forkPoints=merged;
        PublishWidget();
        GenericHelpers::LogUtil("[CoverageLane] proposed assistance for team "+team+" corridor "+corridor+(dead?" (dead seat)":"")
            +" fork at progress "+int(progress)+" link points="+link.length()+" merged points="+merged.length(),1);
    }
    void EndHelp(const string &in why) {
        if(helpingTeam<0)return;
        GenericHelpers::LogUtil("[CoverageLane] assist ended for team "+helpingTeam+": "+why,1);
        helpingTeam=-1;helpingCorridor=-1;helpingUntil=-1;helpingDead=false;proposalStatus="none";
        forkPoints.resize(0);
        PublishWidget();
    }
    void Assist(const AIFloat3& in a,const AIFloat3& in b) {
        if(!assistEnabled || fixedPoints.length()<2)return;
        // expiry of a request-driven fork; a dead seat's merge ends when it lives again
        if(helpingTeam>=0) {
            if(helpingDead && !Dead(helpingTeam))EndHelp("the seat is alive again");
            else if(!helpingDead && ai.frame>helpingUntil)EndHelp("the requests stopped");
        }
        // a dead seat's corridor is merged by its nearest living neighbour
        if(helpingTeam<0) {
            array<Team::Roster::Entry@>@ entries=Seats(AiRole::FRONT);
            for(uint i=0;i<entries.length() && helpingTeam<0;++i) {
                Team::Roster::Entry@ e=entries[i];
                if(e.teamId==ai.teamId || !Dead(e.teamId))continue;
                int rank,count;SeatOf(e.teamId,e.startPos,AiRole::FRONT,a,b,rank,count);
                int corridor=CorridorOfTeam(e.teamId);
                if(corridor<0)corridor=CorridorForRank(rank,count);
                if(corridor<0 || corridor==fixedCorridor || MergerFor(rank,a,b)!=ai.teamId)continue;
                BeginHelp(e.teamId,corridor,true,a,b);
            }
        }
        // own need: ask the chosen neighbour while the lane ahead is held
        const bool need=NeedsHelp();
        if(need) {
            const int helper=ChooseHelper(a,b);
            if(helper>=0) {
                float distance;const float progress=Progress(fixedPoints,CommanderPos(),distance);
                AiSendMessage(AssistPrefix+AssistVersion+"|"+ai.teamId+"|"+fixedCorridor+"|"+int(progress)+"|"+helper+"|1");
                if(!requesting || helper!=requestedHelper)
                    GenericHelpers::LogUtil("[CoverageLane] asking team "+helper+" for assistance on corridor "+fixedCorridor+" at progress "+int(progress),1);
                requesting=true;requestedHelper=helper;
            }
        } else if(requesting) {
            AiSendMessage(AssistPrefix+AssistVersion+"|"+ai.teamId+"|"+fixedCorridor+"|0|"+requestedHelper+"|0");
            GenericHelpers::LogUtil("[CoverageLane] assistance released on corridor "+fixedCorridor,1);
            requesting=false;requestedHelper=-1;
        }
        // INV-238: advisory proposals never mutate the executed fixed lane.
        if(abs(aiBattle.GetFrontLaneLength()-Length(fixedPoints))>1.f)
            Invariants::Violation("INV-238", ""+fixedCorridor, "advisory proposal changed the commander lane");
    }
    // Team::HandleMessage: an ally's corridor claim or assistance request.
    // Returns true when the message was one of ours. Bounded by the sender's
    // point count.
    bool HandleMessage(const string &in msg,int fromTeamId) {
        if(msg.length()>=AssistPrefix.length() && msg.substr(0,AssistPrefix.length())==AssistPrefix) {
            Load();
            array<string>@ parts=msg.split("|");
            if(parts.length()<7 || int(parseInt(parts[1]))!=AssistVersion)return true;
            const int team=int(parseInt(parts[2])),corridor=int(parseInt(parts[3])),helper=int(parseInt(parts[5]));
            const bool asking=parts[6]=="1";
            if(team!=fromTeamId || team==ai.teamId)return true;
            if(asking)requests.set(""+team,int64(ai.frame));else requests.delete(""+team);
            if(!assistEnabled || helper!=ai.teamId || Global::AISettings::Role!=AiRole::FRONT || !frontPublished)return true;
            AIFloat3 a,b;if(!Axis(a,b))return true;
            if(asking)BeginHelp(team,corridor,false,a,b);
            else if(helpingTeam==team && !helpingDead)EndHelp("released by the requester");
            return true;
        }
        if(msg.length()<CorridorPrefix.length() || msg.substr(0,CorridorPrefix.length())!=CorridorPrefix)return false;
        Load();
        array<string>@ parts=msg.split("|");
        if(parts.length()<5 || int(parseInt(parts[1]))!=CorridorVersion)return true;
        const int team=int(parseInt(parts[2]));
        if(team!=fromTeamId || team==ai.teamId)return true;
        const float width=float(parseInt(parts[3]));
        array<AIFloat3> points;
        if(parts[4].length()>0) {
            array<string>@ values=parts[4].split(",");
            for(uint i=0;i+1<values.length();i+=2) {
                const float x=float(parseInt(values[i])),z=float(parseInt(values[i+1]));
                if(x<0 || z<0 || x>=AiTerrainWidth() || z>=AiTerrainHeight())continue;
                points.insertLast(AIFloat3(x,0,z));
            }
        }
        aiTerrainMgr.SetFactoryLane(team,points);
        AirRadarPickets::Corridor(team,points);   // owner 2026-11-24: AIR's lane radar pickets
        if(points.length()>=2){array<AIFloat3>@ kept=points;allyLanes.set(""+team,@kept);}else allyLanes.delete(""+team);
        if(Global::AISettings::Role==AiRole::TACTICAL) {
            factoryFallbackRevision=-1;
            factoryFallbackNext=0;
        }
        if(claim)aiEconomyMgr.SetMexCorridor(team,points,width>0.f?width:halfWidth);
        GenericHelpers::LogUtil("[CoverageLane] corridor from team "+team+" points="+points.length()+(claim?"":" (claim off)"),1);
        return true;
    }
    // Immutable snapshot, one publication per ten-second strategic poll.
    // Terrain routes remain revision-driven; threat sampling is bounded to 33
    // points and never scans units. Values are this AI's legal observations.
    void PublishStrategy() {
        const AIFloat3 c=CommanderPos();
        string payload="1;"+ai.frame+";"+assignmentRevision+";"+fixedClass+";"+fixedCorridor+";"+fixedRank+";"+fixedCount
            +";"+int(c.x)+","+int(c.z)+";"+int(c.x>=0?aiBattle.GetFrontLaneProgress(c):-1.f)
            +";"+helpingTeam+","+helpingCorridor+","+(helpingDead?1:0)+";"+requestedHelper+";"+seatRevision;
        payload+=";"+Record(0,2,-1,fixedPoints)+";"+Record(1,3,-1,forkPoints);
        payload+=";";
        const float length=Length(fixedPoints);
        for(int i=0;i<=32 && length>0;++i) {
            int index;const AIFloat3 p=PointAt(fixedPoints,length*float(i)/32.f,index);
            payload+=(i>0?"|":"")+int(p.x)+","+int(p.z)+","+aiBattle.SurfThreat(p);
        }
        payload+=";"+aiBuilderMgr.DescribeCommanderFront(Builder::commander is null?-1:Builder::commander.id);
        payload+=";"+routeStatus+";"+proposalStatus;
        payload+=";"+aiBattle.DescribeLaneFront();
        payload+=";"+aiBuilderMgr.DescribeDefense();
        WidgetLink::SetState("strategy",WidgetLink::Line("strategy",payload));
    }
    void Clear() {
        aiBuilderMgr.SetCommanderCombatOption("front_corridor",-1.f);
        aiBuilderMgr.SetCommanderCombatOption("front_corridor_class",-1.f);
        array<AIFloat3> empty;aiBattle.SetFrontLane(empty,halfWidth);
        frontPublished=false;frontKey="";
        helpingTeam=-1;helpingCorridor=-1;helpingUntil=-1;helpingDead=false;forkPoints.resize(0);
        fixedPoints.resize(0);fixedCorridor=-1;routeStatus="disabled";
        PublishWidget();PublishStrategy();
        Unclaim();
    }
    int factoryFallbackRevision=-1, factoryFallbackNext=0, factoryFallbackClass=-1;
    bool factoryFallbackPublished=false;
    bool previewEnabled=false;
    // Preview records share the widget protocol, never the live route cache.
    // Kind 4 is shared by hover, T2 and T3; kind 7 is naval. Negative contact
    // distinguishes complete (-1), partial (-2) and no travel (-3).
    class Preview {
        int factory, kind;
        AIFloat3 origin;
        string record;
        bool partial=false;
    }
    array<Preview@> previews;
    AIFloat3 previewTarget(-1,0,-1);
    uint64 previewRevision=0;
    string previewPayload;

    void AddPreview(array<Preview@>& inout current,int factory,int kind,const AIFloat3& in origin) {
        for (uint i=0;i<previews.length();++i) {
            Preview@ old=previews[i];
            if (old.factory==factory && old.kind==kind && old.origin.SqDistance2D(origin)<1.f) {
                current.insertLast(old);
                return;
            }
        }
        Preview@ entry=Preview();
        entry.factory=factory;
        entry.kind=kind;
        entry.origin=origin;
        current.insertLast(entry);
    }

    void RefreshPreviews() {
        const array<AIFloat3> enemies=Lanes::EnemyStarts();
        const array<AIFloat3> allies=Lanes::AllyStarts();
        AIFloat3 target(-1,0,-1);
        if (enemies.length()>0 && allies.length()>0)
            target=Lanes::PreviewOpponent(Global::Map::StartPos,Centre(allies),Centre(enemies),enemies);
        const uint64 revision=aiTerrainMgr.HeightRevision();
        if (revision==0 || revision!=previewRevision || target.SqDistance2D(previewTarget)>0.f) {
            previews.resize(0);
            previewRevision=revision;
            previewTarget=target;
        }
        array<Preview@> current;
        if (target.x>=0) {
            int sharedTier=0, sharedId=-1, navalId=-1;
            AIFloat3 sharedExit=Global::Map::StartPos, navalExit=Global::Map::StartPos;
            array<string>@ keys=Factory::allFactories.getKeys();
            for (uint i=0;i<keys.length();++i) {
                CCircuitUnit@ lab;
                if (!Factory::allFactories.get(keys[i],@lab) || lab is null || !ai.IsOwnedUnit(lab)
                    || lab.circuitDef is null || lab.GetBuildProgress()<1.f) continue;
                const string name=lab.circuitDef.GetName();
                int tier=0;
                if (UnitHelpers::IsT1HoverPlant(name) || UnitHelpers::IsFloatingHoverPlant(name)) tier=1;
                else if (UnitHelpers::IsT2VehicleLab(name)) tier=2;
                else if (UnitHelpers::IsLandGantry(name)) tier=3;
                else if (!UnitHelpers::IsT1Shipyard(name) && !UnitHelpers::IsT2Shipyard(name)) continue;
                // One origin per lane, independent of dictionary iteration order.
                if (tier==0) {
                    if (navalId>=0 && lab.id>=navalId) continue;
                } else if (tier<sharedTier || (tier==sharedTier && lab.id>=sharedId)) continue;
                const int facing=aiTerrainMgr.GetBuildingFacing(lab);
                if (facing<0 || facing>3) continue;
                const float depth=float(lab.circuitDef.GetFootprintZ())*8.f;
                const AIFloat3 exitPos=LayoutHelpers::Offset(lab.GetPos(ai.frame),facing,0,depth+48.f);
                if (tier==0) {
                    navalId=lab.id;
                    navalExit=exitPos;
                } else {
                    sharedTier=tier;
                    sharedId=lab.id;
                    sharedExit=exitPos;
                }
            }
            AddPreview(current,sharedId,4,sharedExit);
            AddPreview(current,navalId,7,navalExit);
        }
        previews=current;
    }

    // Spread new searches across updates. Existing factories keep their
    // serialized results until their exit, destination or terrain changes.
    bool previewDirty=false;
    void PreviewTick() {
        if (ai.frame>=factoryFallbackNext) {
            RefreshPreviews();
            previewDirty=true;
        }
        if (!previewDirty) return;
        string payload;
        int publishedCount=0;
        bool solved=false;
        for (uint i=0;i<previews.length();++i) {
            Preview@ item=previews[i];
            if (item.record.length()==0) {
                if (solved) return;
                const int cls=item.kind==7 ? Lanes::NAVAL : Lanes::HOVER;
                const int radius=cls==Lanes::NAVAL ? 32 : 48;
                const int snap=item.factory>=0 ? 24 : (cls==Lanes::NAVAL ? 4096 : 256);
                array<AIFloat3>@ path=aiBattle.GetPreviewRoute(item.origin,previewTarget,cls,radius,snap);
                int status=-3;
                if (path !is null && path.length()>1) {
                    const float reach=cls==Lanes::NAVAL ? 768.f : 128.f;
                    status=path[path.length()-1].SqDistance2D(previewTarget)<=reach*reach ? -1 : -2;
                } else {
                    @path=array<AIFloat3>();
                    path.insertLast(item.origin);
                    path.insertLast(item.origin);
                }
                item.partial=status==-2;
                item.record=Record(item.factory,item.kind,status,path);
                solved=true;
            }
            // Physical counts include frames, unlike the finished factory registry.
            // Filter at publication so a cached partial returns if the yard is lost.
            if (item.kind==7 && item.partial
                && (item.factory>=0 || UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1Shipyards())>0
                    || UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2Shipyards())>0)) continue;
            payload+=";"+item.record;
            ++publishedCount;
        }
        previewDirty=false;
        if (previewPayload==payload) return;
        previewPayload=payload;
        WidgetLink::SetState("frontlanes",WidgetLink::Line("frontlanes","1;"+ai.frame+payload));
        GenericHelpers::LogUtil("[TACTICAL][Preview] target="+int(previewTarget.x)+","+int(previewTarget.z)
            +" routes="+publishedCount+" bytes="+payload.length(),1);
    }

    string tacticalLanePublished;
    array<AIFloat3> tacticalLanePoints;
    void PublishTacticalLane(const array<AIFloat3>& in points) {
        if (points.length()<2) return;
        tacticalLanePoints.resize(0);
        for (uint i=0;i<points.length();++i)
            tacticalLanePoints.insertLast(points[i]);
        if (previewEnabled) return;
        string payload="1;"+ai.frame+";0,1,-1";
        array<AIFloat3>@ thin=Thin(points);
        for (uint i=0;i<thin.length();++i)
            payload+=","+int(thin[i].x)+","+int(thin[i].z);
        if (payload==tacticalLanePublished) return;
        tacticalLanePublished=payload;
        WidgetLink::SetState("frontlanes",WidgetLink::Line("frontlanes",payload));
    }
    AIFloat3 TacticalWaterApproach(const AIFloat3 &in start,int cls,int requiredBody=-1) {
        AIFloat3 best(-1,0,-1);
        float bestDistance=1e30f;
        const int spokes=24,rings=64,step=64;
        for(int ring=1;ring<=rings;++ring) {
            const float distance=float(ring*step);
            for(int k=0;k<spokes;++k) {
                const float angle=float(k)*6.2831853f/float(spokes);
                AIFloat3 point(start.x+cos(angle)*distance,0,
                    start.z+sin(angle)*distance);
                if(point.x<0 || point.z<0 || point.x>=AiTerrainWidth()
                    || point.z>=AiTerrainHeight() || aiBattle.Height(point)>=0
                    || aiBattle.WaterBody(point,false)<0
                    || (requiredBody>=0 && aiBattle.WaterBody(point,false)!=requiredBody)
                    || !aiBattle.IsPassable(point,cls)) continue;
                const float d=start.SqDistance2D(point);
                if(d>=bestDistance) continue;
                array<AIFloat3>@ route=aiBattle.GetTerrainRoute(
                    start,point,cls,1.f,1.f,0.f,1.0e9f);
                if(route !is null && route.length()>1) {
                    bestDistance=d;
                    best=point;
                }
            }
            if(best.x>=0) break;
        }
        return best;
    }
    void TacticalWaterApproaches(const AIFloat3 &in start,int cls,int requiredBody,
        array<AIFloat3> &out points) {
        points.resize(0);
        const int spokes=24,rings=64,step=64;
        for (int ring=1;ring<=rings && points.length()<16;++ring) {
            const float distance=float(ring*step);
            for (int k=0;k<spokes && points.length()<16;++k) {
                const float angle=float(k)*6.2831853f/float(spokes);
                AIFloat3 point(start.x+cos(angle)*distance,0,
                    start.z+sin(angle)*distance);
                if(point.x<0 || point.z<0 || point.x>=AiTerrainWidth()
                    || point.z>=AiTerrainHeight() || aiBattle.Height(point)>=0
                    || (requiredBody>=0 && aiBattle.WaterBody(point,false)!=requiredBody)
                    || !aiBattle.IsPassable(point,cls)) continue;
                bool separated=true;
                for (uint i=0;i<points.length();++i)
                    if (MapHelpers::SqDist(point,points[i])<=192.0f*192.0f) {
                        separated=false; break;
                    }
                if (!separated) continue;
                array<AIFloat3>@ approach=aiBattle.GetTerrainRoute(
                    start,point,cls,1.f,1.f,0.f,1.0e9f);
                if (approach !is null && approach.length()>=2)
                    points.insertLast(point);
            }
        }
    }
    bool TacticalOffshoreRoute(const AIFloat3 &in from,const AIFloat3 &in to,
        int cls,array<AIFloat3> &out route) {
        route.resize(0);
        const float dx=to.x-from.x,dz=to.z-from.z,length=sqrt(dx*dx+dz*dz);
        if (length<=1.0f) return false;
        const float nx=-dz/length,nz=dx/length;
        array<AIFloat3> candidates;
        array<float> scores;
        const array<float> fractions={.35f,.50f,.65f};
        const array<float> offsets={-1600.0f,-1200.0f,-800.0f,-400.0f,0.0f,
            400.0f,800.0f,1200.0f,1600.0f};
        for (uint f=0;f<fractions.length();++f) for (uint o=0;o<offsets.length();++o) {
            AIFloat3 point(from.x+dx*fractions[f]+nx*offsets[o],0,
                from.z+dz*fractions[f]+nz*offsets[o]);
            if (point.x<0 || point.z<0 || point.x>=AiTerrainWidth()
                || point.z>=AiTerrainHeight() || aiBattle.Height(point)>=-64.0f
                || !aiBattle.IsPassable(point,cls)) continue;
            const float score=-aiBattle.Height(point)-abs(offsets[o])*.01f;
            int insert=int(candidates.length());
            while (insert>0 && scores[uint(insert-1)]<score) --insert;
            candidates.insertAt(insert,point); scores.insertAt(insert,score);
        }
        for (uint i=0;i<candidates.length();++i) {
            array<AIFloat3> combined;
            combined.insertLast(from);
            combined.insertLast(candidates[i]);
            combined.insertLast(to);
            if (!PathPassable(combined,cls)) continue;
            bool cleared=true;
            const float terminal=512.0f;
            for (uint segment=1;segment<combined.length() && cleared;++segment) {
                const AIFloat3 a=combined[segment-1],b=combined[segment];
                const int steps=AiMax(1,int(sqrt(MapHelpers::SqDist(a,b))/32.0f)+1);
                for (int step=0;step<=steps;++step) {
                    const float t=float(step)/float(steps);
                    const AIFloat3 point(a.x+(b.x-a.x)*t,0,a.z+(b.z-a.z)*t);
                    if (MapHelpers::SqDist(point,from)<=terminal*terminal
                        || MapHelpers::SqDist(point,to)<=terminal*terminal) continue;
                    if (aiBattle.Height(point)>=0.0f) {
                        cleared=false; break;
                    }
                }
            }
            if (!cleared) continue;
            for (uint p=0;p<combined.length();++p)
                route.insertLast(combined[p]);
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] offshore accepted bend="
                +int(candidates[i].x)+","+int(candidates[i].z)
                +" from="+int(from.x)+","+int(from.z)
                +" to="+int(to.x)+","+int(to.z),1);
            return true;
        }
        GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] offshore candidates refused="
            +candidates.length()+" from="+int(from.x)+","+int(from.z)
            +" to="+int(to.x)+","+int(to.z),1);
        return false;
    }
    bool TacticalWaterRoute(const AIFloat3 &in from,int cls,
        array<AIFloat3> &out route) {
        route.resize(0);
        AIFloat3 start=Nearby(Global::Map::StartPos,cls);
        if(start.x<0) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] no hover start projection",1);
            return false;
        }
        const int fromBody=aiBattle.WaterBody(from,false);
        AIFloat3 water=fromBody>=0 ? from : TacticalWaterApproach(start,cls);
        const int body=aiBattle.WaterBody(water,false);
        if (water.x<0 || body<0) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] no reachable home water from "
                +int(start.x)+","+int(start.z),1);
            return false;
        }
        const AIFloat3 enemy=Lanes::TacticalEnemyStart();
        array<AIFloat3> enemyWaterCandidates;
        TacticalWaterApproaches(Nearby(enemy,cls),cls,-1,enemyWaterCandidates);
        AIFloat3 axisStart,axisEnd;
        int rank=0,count=1;
        if (!Axis(axisStart,axisEnd)) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] no team axis for water route",1);
            return false;
        }
        Seat(SeaLayout::PolicyActive() ? AiRole::SEA : AiRole::TACTICAL,
            axisStart,axisEnd,rank,count);
        const float share=(float(rank)+.5f)/float(AiMax(1,count));
        array<AIFloat3>@ naval=null;
        AIFloat3 enemyWater(-1,0,-1);
        for (uint candidate=0;naval is null
            && candidate<enemyWaterCandidates.length();++candidate) {
            array<AIFloat3> offshore;
            if (TacticalOffshoreRoute(water,enemyWaterCandidates[candidate],cls,offshore)) {
                @naval=array<AIFloat3>();
                for (uint i=0;i<offshore.length();++i) naval.insertLast(offshore[i]);
                enemyWater=enemyWaterCandidates[candidate];
                break;
            }
        }
        if (naval is null || enemyWater.x<0) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] water route failed body="+body
                +" from="+int(water.x)+","+int(water.z)
                +" candidates="+enemyWaterCandidates.length(),1);
            return false;
        }
        if (fromBody<0) {
            array<AIFloat3>@ approach=aiBattle.GetTerrainRoute(
                from,water,cls,1.f,1.f,0.f,1.0e9f);
            if (approach is null || approach.length()<2) return false;
            for (uint i=0;i<approach.length();++i) route.insertLast(approach[i]);
            for (uint i=1;i<naval.length();++i) route.insertLast(naval[i]);
        } else {
            for (uint i=0;i<naval.length();++i) route.insertLast(naval[i]);
        }
        return route.length()>=2;
    }
    bool TacticalWaterGoal(const AIFloat3 &in from,int cls,AIFloat3 &out goal) {
        goal=AIFloat3(-1,0,-1);
        array<AIFloat3> route;
        if (tacticalLanePoints.length()>=2) {
            for (uint i=0;i<tacticalLanePoints.length();++i)
                route.insertLast(tacticalLanePoints[i]);
        } else if (!TacticalWaterRoute(from,cls,route)) return false;
        int nearest=0; float distance=1e30f;
        for (uint i=0;i<route.length();++i) {
            const float candidate=MapHelpers::SqDist(from,route[i]);
            if (candidate<distance) { distance=candidate; nearest=int(i); }
        }
        goal=route[uint(AiMin(int(route.length())-1,nearest+1))];
        return goal.x>=0;
    }
    bool TacticalFactoryLane() {
        if(Global::AISettings::Role!=AiRole::TACTICAL || allyLanes.getSize()==0)
            return false;
        const int cls=Lanes::HOVER;
        const int revision=aiBattle.CorridorRevision();
        if (SeaLayout::PolicyActive()) {
            if (factoryFallbackRevision==revision && factoryFallbackClass==cls)
                return true;
            factoryFallbackRevision=revision;
            factoryFallbackClass=cls;
            tacticalLanePoints.resize(0);
            const AIFloat3 start=Nearby(Global::Map::StartPos,cls);
            array<AIFloat3> route;
            if (start.x>=0 && TacticalWaterRoute(start,cls,route))
                for (uint i=0;i<route.length();++i)
                    tacticalLanePoints.insertLast(route[i]);
            if (!previewEnabled) WidgetLink::SetState("frontlanes",
                WidgetLink::Line("frontlanes","1;"+ai.frame));
            factoryFallbackPublished=false;
            return true;
        }
        if(factoryFallbackRevision==revision && factoryFallbackClass==cls) return true;
        factoryFallbackRevision=revision;
        factoryFallbackClass=cls;
        const AIFloat3 start=Nearby(Global::Map::StartPos,cls);
        const AIFloat3 landStart=Nearby(Global::Map::StartPos,Lanes::LAND);
        if(start.x<0) return true;
        array<AIFloat3> tacticalWater;
        if (TacticalWaterRoute(start,cls,tacticalWater)) {
            aiTerrainMgr.SetFactoryLane(ai.teamId,tacticalWater);
            factoryFallbackPublished=true;
            PublishTacticalLane(tacticalWater);
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] assigned water lane start="
                +int(start.x)+","+int(start.z)
                +" end="+int(tacticalWater[tacticalWater.length()-1].x)+","
                +int(tacticalWater[tacticalWater.length()-1].z)
                +" points="+tacticalWater.length(),1);
            return true;
        }
        AIFloat3 connection(-1,0,-1);
        float connectedDistance=1e30f;
        array<string>@ keys=allyLanes.getKeys();
        if(landStart.x>=0) for(uint i=0;i<keys.length();++i) {
            array<AIFloat3>@ lane;
            if(!allyLanes.get(keys[i],@lane) || lane is null) continue;
            AIFloat3 candidate(-1,0,-1);
            float distance=1e30f;
            for(uint p=0;p<lane.length();++p) {
                const float d=start.SqDistance2D(lane[p]);
                if(d>=distance) continue;
                AIFloat3 projected=Nearby(lane[p],Lanes::LAND);
                if(projected.x<0) continue;
                distance=d; candidate=projected;
            }
            if(candidate.x<0) continue;
            array<AIFloat3>@ landRoute=aiBattle.GetTerrainRoute(
                landStart,candidate,Lanes::LAND,1.f,1.f,0.f,1.0e9f);
            if(landRoute is null || landRoute.length()<2) continue;
            if(distance<connectedDistance) {
                connectedDistance=distance;
                connection=candidate;
            }
        }
        AIFloat3 goal=connection;
        const bool connected=goal.x>=0;
        if(!connected) goal=TacticalWaterApproach(start,cls);
        if(goal.x<0) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] no connected FRONT body or water approach from "
                +int(start.x)+","+int(start.z),1);
            return true;
        }
        const AIFloat3 routeStart=connected ? landStart : start;
        array<AIFloat3>@ points=aiBattle.GetTerrainRoute(
            routeStart,goal,connected ? Lanes::LAND : cls,1.f,1.f,0.f,1.0e9f);
        if(points is null || points.length()<2) {
            GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] rejected "
                +(connected ? "land connection" : "water approach"),1);
            return true;
        }
        aiTerrainMgr.SetFactoryLane(ai.teamId,points);
        factoryFallbackPublished=true;
        PublishTacticalLane(points);
        GenericHelpers::LogUtil("[FactoryCorridor][TACTICAL] "
            +(connected ? "connected to FRONT land" : "terminated at water")
            +" start="+int(start.x)+","+int(start.z)
            +" end="+int(goal.x)+","+int(goal.z)
            +" points="+points.length(),1);
        return true;
    }
    void FactoryFallback() {
        if(frontPublished || ai.frame<factoryFallbackNext)return;
        factoryFallbackNext=ai.frame+10*SECOND;
        if(!Team::Roster::IsComplete())return;
        if(TacticalFactoryLane()) return;
        const bool isolatedFront=Global::AISettings::Role==AiRole::FRONT && Lanes::EnemyStarts().length()==0;
        array<Team::Roster::Entry@>@ fronts=Team::Roster::WithRole(AiRole::FRONT);
        if(!isolatedFront && (Global::AISettings::Role==AiRole::FRONT || fronts.length()>0)) {
            if(factoryFallbackPublished) {
                array<AIFloat3> empty;aiTerrainMgr.SetFactoryLane(ai.teamId,empty);
                factoryFallbackPublished=false;factoryFallbackRevision=-1;
            }
            return;
        }
        // A complete roster with no FRONT (e.g. a solo TECH game) cannot
        // supply an allied lane. Use a terrain-validated home-to-centre route;
        // never fabricate a straight-line connection or silently disable admission.
        const int revision=aiBattle.CorridorRevision();

        const int cls=UnitHelpers::IsT1HoverPlant(Global::AISettings::StartFactory)
            ? Lanes::HOVER : ClassOfFactory(Global::AISettings::StartFactory);
        if(factoryFallbackRevision==revision && factoryFallbackClass==cls)return;
        factoryFallbackRevision=revision;factoryFallbackClass=cls;
        // Starts and map centres may land in an impassable coarse terrain cell.
        // Reuse the bounded endpoint projection used by normal FRONT lanes.
        const AIFloat3 from=Nearby(Global::Map::StartPos,cls),to=Nearby(LayoutHelpers::TerrainCentre(),cls);
        if(from.x<0 || to.x<0)return;
        array<AIFloat3>@ points=aiBattle.GetTerrainRoute(from,to,cls,1.f,1.f,0.f,0.f);
        if(points !is null && points.length()>1) {
            aiTerrainMgr.SetFactoryLane(ai.teamId,points);factoryFallbackPublished=true;
            GenericHelpers::LogUtil("[FactoryCorridor] fallback lane class="+cls+" points="+points.length(),1);
        }
    }
    void Tick() {
        Load();
        if (previewEnabled && Global::AISettings::Role==AiRole::TACTICAL) PreviewTick();
        FactoryFallback();
        if(!enabled || Global::AISettings::Role!=AiRole::FRONT) {
            if(frontPublished)Clear();
            return;
        }
        if(frontPublished && ai.frame>=nextFront) {
            nextFront=ai.frame+SECOND;
            WidgetLink::SetState("lane_front",WidgetLink::Line("lane_front",""+assignmentRevision+";"+aiBattle.DescribeLaneFront()));
        }
        if(ai.frame<nextTick || ai.frame<(2+ai.teamId%16)*SECOND)return;
        nextTick=ai.frame+10*SECOND;
        if(!Team::Roster::IsComplete() && ai.frame<30*SECOND)return;
        // A late ally learns this corridor too (the roster grew since the claim).
        if(frontPublished && published.length()>0 && Team::Roster::Count()!=rosterSeen) {
            rosterSeen=Team::Roster::Count();
            AiSendMessage(EncodeCorridor(published));
        }
        AIFloat3 a,b;if(!Axis(a,b))return;
        array<Team::Roster::Entry@>@ roster=Seats(AiRole::FRONT);
        array<string> signatures;
        for(uint i=0;i<roster.length();++i)signatures.insertLast(""+roster[i].teamId+":"+roster[i].startFactory+":"+int(roster[i].startPos.x)+":"+int(roster[i].startPos.z));
        signatures.sortAsc();string signature;
        for(uint i=0;i<signatures.length();++i)signature+=signatures[i]+";";
        if(seatRevision!=aiBattle.CorridorRevision() || signature!=seatRoster) {
            seatRevision=aiBattle.CorridorRevision();seatRoster=signature;++assignmentRevision;
            Seat(AiRole::FRONT,a,b,fixedRank,fixedCount);
            seatsMatched=ComputeSeats(a,b);
        }
        const int rank=fixedRank,count=fixedCount;
        const int cls=ClassOfFactory(Global::AISettings::StartFactory);
        const int matched=CorridorOfTeam(ai.teamId);
        const float share=(float(rank)+.5f)/float(count);
        const AIFloat3 start=Global::Map::StartPos,end=EndFor(rank,count,a,b);
        if(end.x<0)return;
        const string key=""+rank+":"+count+":"+cls+":"+int(start.x)+":"+int(start.z)+":"+int(end.x)+":"+int(end.z)+":"+int(a.x)+":"+int(a.z)+":"+int(b.x)+":"+int(b.z)+":"+aiBattle.CorridorRevision()+":"+assignmentRevision;
        if(key==frontKey) {
            if(frontPublished){Assist(a,b);PublishStrategy();}
            return;
        }
        // Terrain and these strategic endpoints are immutable for this key.
        // Cache failures too; retry only after a table/endpoint change, and
        // never keep an obsolete seat while its replacement is unreachable.
        frontKey=key;routeStatus="routing";fixedClass=cls;fixedCorridor=-1;
        aiBuilderMgr.SetCommanderCombatOption("front_corridor",-1.f);
        aiBuilderMgr.SetCommanderCombatOption("front_corridor_class",-1.f);
        if(frontPublished) {
            EndHelp("the lane was re-routed");
            array<AIFloat3> empty;aiBattle.SetFrontLane(empty,halfWidth);
            frontPublished=false;fixedPoints.resize(0);
            PublishWidget();
            Unclaim();
        }
        const AIFloat3 from=Nearby(start,cls),to=Nearby(end,cls);
        if(from.x<0 || to.x<0) {
            routeStatus="endpoint unreachable";PublishStrategy();
            GenericHelpers::LogUtil("[CoverageLane] endpoint unreachable rank="+rank+" seats="+count,1);return;
        }
        array<AIFloat3>@ points=Route(from,to,a,b,cls,share,count,matched);
        if(points is null || points.length()<2) {
            routeStatus="route unreachable";PublishStrategy();
            GenericHelpers::LogUtil("[CoverageLane] front unreachable rank="+rank+" seats="+count,1);return;
        }
        if(!aiBattle.SetFrontLane(points,halfWidth)){routeStatus="native route rejected";PublishStrategy();return;}
        // The native lane ends (own start, enemy starts) otherwise exist only
        // once TECH's lane survey runs; the corridor sweep's enemy-home rule
        // (front_mex_enemy_home, CBattleAnalysis::EnemyEndDistance) reads them.
        // Lanes::Compute sets the same values when it runs.
        aiBattle.ClearLaneEnds();
        aiBattle.AddAllyEnd(Global::Map::StartPos);
        array<AIFloat3> enemies=Lanes::EnemyStarts();
        for(uint i=0;i<enemies.length();++i)aiBattle.AddEnemyEnd(enemies[i]);
        frontKey=key;frontPublished=true;routeStatus=lastCorridor>=0?"field corridor":"fallback route";
        fixedPoints=points;fixedClass=cls;fixedCorridor=lastCorridor;
        aiBuilderMgr.SetCommanderCombatOption("front_corridor",float(lastCorridor));
        aiBuilderMgr.SetCommanderCombatOption("front_corridor_class",float(cls));
        PublishWidget();
        Claim(points);
        GenericHelpers::LogUtil("[CoverageLane] front assigned rank="+rank+" seats="+count+" class="+cls+" points="+points.length()+" corridor="+lastCorridor+(matched<0?" by share":matched==lastCorridor?" matched":" fallback")+" (revision-stable)",1);
        Assist(a,b);
        PublishStrategy();
    }
}
