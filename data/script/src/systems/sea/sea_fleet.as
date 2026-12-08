// SEA joint fleet: allied SEA AIs on one water body share a short summary of
// their squad every FleetSummarySeconds and each computes the same joint plan
// (SeaMath::JointAssign): which enemy fleet each allied squad attacks, or hold.
// There is no coordinator. A squad acts on a joint assignment only when every
// partner publishes the same target key, so latency cannot send one AI out on
// a plan its ally does not share; until then it gathers at home.
//
// Messages: one per active squad per FleetSummarySeconds to the ally team,
// about 100 bytes, no unit IDs or orders. Summaries expire after
// FleetSummaryExpirySeconds. Plan cost: O(P * F) per squad per census
// (P participants, F enemy fleets on the body).
namespace SeaFleet {
    const int NoPlan=-3, Fog=-2, Hold=-1;
    const int StateGather=0, StateMeet=1, StateAttack=2;
    class Summary {
        int team=-1, body=-1, state=0, assignKey=Hold, attackKey=Hold, frame=-1;
        bool ready=false;             // its ships are gathered at its meet point
        float availPower=0, availMetal=0, joinedPower=0, joinedMetal=0;
        AIFloat3 rally, pos, lead;
    }
    class Plan {
        int key=NoPlan;
        bool agree=true;
        float need=0;
        array<int> partners;          // allied team ids assigned the same fleet
        bool reinforce=false;         // squads (ours or allied) already attack this fleet
        string debug;
        AIFloat3 meet, target;
    }
    dictionary summaries;             // "team:body" -> Summary@
    bool Handle(const string &in msg,int sender) {
        if (msg.findFirst("sea-fleet|")!=0) return false;
        array<string>@ f=msg.split("|");
        if (f.length()!=17 || f[1]!="2") return true;
        Summary s;
        s.team=sender; s.body=int(parseInt(f[2])); s.state=int(parseInt(f[3]));
        s.availPower=float(parseInt(f[4])); s.availMetal=float(parseInt(f[5]));
        s.joinedPower=float(parseInt(f[6])); s.joinedMetal=float(parseInt(f[7]));
        s.rally=AIFloat3(float(parseInt(f[8])),0,float(parseInt(f[9])));
        s.pos=AIFloat3(float(parseInt(f[10])),0,float(parseInt(f[11])));
        s.lead=AIFloat3(float(parseInt(f[12])),0,float(parseInt(f[13])));
        s.assignKey=int(parseInt(f[14])); s.attackKey=int(parseInt(f[15])); s.ready=f[16]=="1";
        s.frame=ai.frame;
        summaries.set(""+sender+":"+s.body,@s);
        return true;
    }
    void Publish(int body,int state,float availPower,float availMetal,float joinedPower,float joinedMetal,
        const AIFloat3 &in rally,const AIFloat3 &in pos,const AIFloat3 &in lead,int assignKey,int attackKey,bool ready) {
        AiSendMessage("sea-fleet|2|"+body+"|"+state+"|"+int(availPower)+"|"+int(availMetal)+"|"+int(joinedPower)+"|"+int(joinedMetal)
            +"|"+int(rally.x)+"|"+int(rally.z)+"|"+int(pos.x)+"|"+int(pos.z)+"|"+int(lead.x)+"|"+int(lead.z)
            +"|"+assignKey+"|"+attackKey+"|"+(ready ? "1" : "0"));
    }
    // Fresh allied summaries on a body, ordered by team id.
    array<Summary@>@ Allies(int body) {
        array<Summary@> result;
        array<string>@ keys=summaries.getKeys();
        const int expiry=Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND;
        for (uint i=0;i<keys.length();++i) {
            Summary@ s; summaries.get(keys[i],@s);
            if (s is null || ai.frame-s.frame>expiry) { summaries.delete(keys[i]); continue; }
            if (s.body!=body || s.team==ai.teamId) continue;
            uint at=result.length();
            while (at>0 && result[at-1].team>s.team) --at;
            result.insertAt(at,s);
        }
        return result;
    }
    Summary@ Get(int team,int body) {
        Summary@ s;
        if (!summaries.get(""+team+":"+body,@s) || s is null) return null;
        if (ai.frame-s.frame>Global::RoleSettings::Sea::FleetSummaryExpirySeconds*SECOND) return null;
        return s;
    }
    bool Safe(int body,const AIFloat3 &in p) {
        return aiBattle.WaterBody(p,false)==body && aiBattle.SurfThreat(p)<=Global::RoleSettings::Sea::SquadSafeThreat;
    }
    // A safe water point between the partners' rallies, stepped toward the
    // target up to 4 x 256 elmos but no further than 40% of the way. The
    // inputs are shared, so every partner computes nearly the same point.
    AIFloat3 MeetPoint(int body,const array<AIFloat3> &in rallies,const AIFloat3 &in target) {
        AIFloat3 mid(0,0,0);
        for (uint i=0;i<rallies.length();++i) { mid.x+=rallies[i].x; mid.z+=rallies[i].z; }
        mid.x/=float(rallies.length()); mid.z/=float(rallies.length());
        const AIFloat3 base=Safe(body,mid) ? mid : rallies[0];
        AIFloat3 meet=base;
        const float dx=target.x-base.x, dz=target.z-base.z, length=sqrt(dx*dx+dz*dz);
        if (length>1) for (int step=1;step<=4;++step) {
            const float travel=256.0f*float(step);
            if (travel>length*.4f) break;
            const AIFloat3 p=Spam::_Clamp(AIFloat3(base.x+dx*travel/length,0,base.z+dz*travel/length));
            if (!Safe(body,p)) break;
            meet=p;
        }
        return meet;
    }
    // Allies see nearly, not exactly, the same contacts: one may still see a
    // fleet the other holds only as remembered (fog) threat, or key the same
    // ships by a different lowest ID. Two attack plans agree when they name
    // the same fleet, either is the remembered fleet, or the two fleets are
    // within support range of each other. Hold or no plan never agrees.
    bool SameTarget(int theirs,int mine) {
        if (theirs==mine) return mine!=Hold && mine!=NoPlan;
        if (theirs==Hold || theirs==NoPlan || mine==Hold || mine==NoPlan) return false;
        if (theirs==Fog || mine==Fog) return true;
        SeaEnemyForces::Fleet@ a=SeaEnemyForces::ByKey(theirs);
        SeaEnemyForces::Fleet@ b=SeaEnemyForces::ByKey(mine);
        if (a is null || b is null) return a is null;  // theirs unseen here: trust the overlap
        const float dx=a.x-b.x, dz=a.z-b.z, r=Global::RoleSettings::Sea::EnemySupportRadius;
        return dx*dx+dz*dz<=r*r;
    }
    // This AI's squad on `body` as participant 0, then allies by team id.
    Plan@ Compute(int body,float availPower,float availMetal,float joinedPower,float joinedMetal,int attackKey,bool attacking,
        const AIFloat3 &in rally,float enemyMemory) {
        Plan plan;
        array<SeaEnemyForces::Fleet@> fleets;
        for (uint i=0;i<SeaEnemyForces::fleets.length();++i)
            if (SeaEnemyForces::fleets[i].body==body) fleets.insertLast(SeaEnemyForces::fleets[i]);
        array<float> threat, value, committed;
        array<int> keys;
        // Threat seen on this sea recently but not placed in any known fleet
        // may be anywhere, including beside the fleet we pick: count it as
        // support for every fleet (SquadUnlocatedWeight; 0 ignores it).
        float located=0;
        for (uint i=0;i<fleets.length();++i) located+=fleets[i].metal;
        const float unlocated=AiMax(0.0f,enemyMemory-located)*Global::RoleSettings::Sea::SquadUnlocatedWeight;
        for (uint i=0;i<fleets.length();++i) {
            keys.insertLast(fleets[i].key); threat.insertLast(fleets[i].threat+unlocated);
            value.insertLast(fleets[i].metal); committed.insertLast(0);
        }
        AIFloat3 fogTarget=Spam::_MirrorOfStart();
        if (fleets.length()==0) {
            if (enemyMemory<=0) return plan;     // nothing known: single-squad rules
            keys.insertLast(Fog); threat.insertLast(enemyMemory); value.insertLast(enemyMemory); committed.insertLast(0);
        }
        array<Summary@>@ allies=Allies(body);
        array<int> teams={ai.teamId};
        array<float> metal, power;
        array<AIFloat3> rallies={rally};
        // A squad whose fleet is gone (or never had one) is free to retarget.
        const bool ownFree=attacking && keys.find(attackKey)<0;
        metal.insertLast(availMetal+(ownFree ? joinedMetal : 0)); power.insertLast(availPower+(ownFree ? joinedPower : 0));
        if (attacking && !ownFree) committed[keys.find(attackKey)]+=joinedMetal;
        for (uint i=0;i<allies.length();++i) {
            Summary@ a=allies[i];
            const bool engaged=a.state==StateAttack && keys.find(a.attackKey)>=0;
            teams.insertLast(a.team); rallies.insertLast(a.rally);
            const bool free=a.state==StateAttack && !engaged;
            metal.insertLast(a.availMetal+(free ? a.joinedMetal : 0)); power.insertLast(a.availPower+(free ? a.joinedPower : 0));
            if (engaged) committed[keys.find(a.attackKey)]+=a.joinedMetal;
        }
        array<int>@ assign=SeaMath::JointAssign(metal,power,threat,committed,value,
            Global::RoleSettings::Sea::SquadAttackScale,Global::RoleSettings::Sea::SquadMinPower,
            Global::RoleSettings::Sea::SquadSplitMargin,Global::RoleSettings::Sea::SquadAllowSplit);
        if (assign[0]<0) { plan.key=Hold; return plan; }
        const int g=assign[0];
        plan.key=keys[g];
        plan.need=threat[g]*Global::RoleSettings::Sea::SquadAttackScale-committed[g];
        plan.reinforce=committed[g]>0;
        plan.target=g<int(fleets.length()) ? AIFloat3(fleets[g].x,0,fleets[g].z) : fogTarget;
        array<AIFloat3> meeting={rally};
        for (uint i=1;i<assign.length();++i) {
            if (assign[i]!=g) continue;
            plan.partners.insertLast(teams[i]); meeting.insertLast(rallies[i]);
            if (!SameTarget(allies[i-1].assignKey,plan.key)) plan.agree=false;
        }
        // Lowest team first, so every partner averages the rallies in one order.
        if (plan.partners.length()>0) {
            array<AIFloat3> ordered; array<int> order={ai.teamId};
            for (uint i=0;i<plan.partners.length();++i) order.insertLast(plan.partners[i]);
            for (uint i=0;i<order.length();++i) {
                int pick=0;
                for (uint j=1;j<order.length();++j) if (order[j]<order[pick]) pick=int(j);
                ordered.insertLast(meeting[pick]); order[pick]=0x7fffffff;
            }
            plan.meet=MeetPoint(body,ordered,plan.target);
            plan.debug="rallies=";
            for (uint i=0;i<ordered.length();++i) plan.debug+=int(ordered[i].x)+","+int(ordered[i].z)+";";
            plan.debug+=" target="+int(plan.target.x)+","+int(plan.target.z)+" need="+int(plan.need);
        } else plan.meet=rally;
        return plan;
    }
    void Leave() { summaries.deleteAll(); }
}
