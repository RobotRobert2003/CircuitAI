// Owner 2026-12-16: "These commander intercept and brush guard defends battlegroups leave a lot of metal. Let's
// have a special battlegroup of rezbots follow after them reclaiming or rezzing all the metal".
// Settings and the full rule: settings/shared/defensive_groups.as (Salvage*). Included by defensive_groups.as.
//
// One salvage crew per Commander Intercept / Brush Guard squad this AI drives, from the moment the squad
// launches (or turns into a Frontline Assault). The crew is this AI's own rez bots, separate from the
// squad's repair crew (DefensiveGroups::RepairCrew). Each bot:
//   1. keeps its reclaim/resurrect job until it ends, unless the squad moved SalvageLeash away from it or a
//      known enemy now reaches the wreck (true ground reach, CBuilderManager::SalvageClearance);
//   2. with no job, every SalvageScanSeconds asks CBuilderManager::FindSalvageTask round the squad, then round
//      the squad's trail, newest point first (the wrecks it left behind);
//   3. with nothing to salvage, walks to the follow point SalvageBehind behind the squad, stepped back toward
//      our start while an enemy reaches it.
// A crew whose squad ended keeps working its trail until nothing is found for SalvageDoneSeconds (at most
// SalvageLingerSeconds), then its bots go back to ordinary builder work. A new crew adopts lingering bots.
// Log: [DefendSalvage] lines (level 1): crew open/end/release, every job, a status line every 30 s per crew.
// Cost: once a second, O(crews x bots) plus at most one native search per idle bot per SalvageScanSeconds
// (each O(trail) FindSalvageTask calls, each O(features in a 1 s snapshot)).
namespace DefendSalvage {
    class Bot {
        int id = -1;
        IUnitTask@ task;
        bool job = false;               // task is a reclaim/resurrect job (false: the follow walk)
        bool rez = false;
        int jobFrame = -1, nextScan = 0;
        AIFloat3 at(-1.0f,0.0f,-1.0f);  // the job's wreck
        AIFloat3 sent(-1.0f,0.0f,-1.0f);// the follow point of the current walk
    }
    class Crew {
        int squad = -1;
        string key;
        bool active = false;
        int members = 0, endedAt = -1, lastFound = -1, opened = -1, lastLog = -100000;
        int rezzes = 0, reclaims = 0;
        int wreckUntil = -1;            // a wreck crew (Wreck()): no squad, works round a fixed point until then
        array<Bot@> bots;
        array<AIFloat3> trail;
        int lastTrail = -100000;
        AIFloat3 centre(-1.0f,0.0f,-1.0f);
        AIFloat3 follow(-1.0f,0.0f,-1.0f);
    }
    array<Crew@> crews;
    array<IUnitTask@> orders;   // rez bot factory orders in flight
    int nextTick = 0;
    bool pulling = false;   // Search is pulling the crew onto one order (no nested pull)

    void Log(const string &in s) { if (Global::DefensiveGroups::SalvageLog>0) GenericHelpers::LogUtil("[DefendSalvage] "+s,1); }
    bool On() { return DefensiveGroups::Enabled() && Global::DefensiveGroups::Salvage; }
    string P(const AIFloat3 &in p) { return ""+int(p.x)+","+int(p.z); }

    Crew@ CrewOf(int id) {
        for (uint i=0; i<crews.length(); ++i) for (uint k=0; k<crews[i].bots.length(); ++k)
            if (crews[i].bots[k].id==id) return crews[i];
        return null;
    }
    Bot@ BotOf(int id) {
        for (uint i=0; i<crews.length(); ++i) for (uint k=0; k<crews[i].bots.length(); ++k)
            if (crews[i].bots[k].id==id) return crews[i].bots[k];
        return null;
    }
    bool Owns(int id) { return BotOf(id) !is null; }

    // A task some other owner holds the bot with: a player order, a retreat, external control, or a native
    // lease (the battle group repair crew; a fighter task).
    bool HeldElsewhere(CCircuitUnit@ u) {
        IUnitTask@ t=u.task;
        if (t is null) return false;
        const int type=t.GetType();
        return type==int(Task::Type::PLAYER) || type==int(Task::Type::RETREAT) || type==int(Task::Type::FIGHTER)
            || t.IsExternalControlled();
    }

    void Release(Crew@ c,uint k,const string &in why) {
        Bot@ b=c.bots[k];
        c.bots.removeAt(k);
        if (b.task !is null && !b.task.IsDead()) b.task.Abort();   // the bot asks for ordinary work
        Log("crew "+c.key+" released bot "+b.id+" ("+why+")");
    }
    void Close(uint index,const string &in why) {
        Crew@ c=crews[index];
        crews.removeAt(index);   // ownership first: Abort may ask for a task at once
        for (uint k=0; k<c.bots.length(); ++k) if (c.bots[k].task !is null && !c.bots[k].task.IsDead()) c.bots[k].task.Abort();
        Log("crew "+c.key+" closed ("+why+"): "+c.rezzes+" resurrect and "+c.reclaims+" reclaim jobs, "+c.bots.length()+" bots back to builder work");
    }

    // Resurrect / reclaim mode for FindSalvageTask: -1 nothing, 0 reclaim, 1 resurrect valuable wrecks, 2 resurrect only.
    int Mode() {
        const float ms=aiEconomyMgr.metal.storage, es=aiEconomyMgr.energy.storage;
        const float metal=ms>0.0f ? aiEconomyMgr.metal.current/ms : 0.0f;
        const float energy=es>0.0f ? aiEconomyMgr.energy.current/es : 0.0f;
        if (metal>=Global::DefensiveGroups::SalvageFullMetal) return energy>=Global::DefensiveGroups::SalvageFullEnergy ? 2 : -1;
        return energy>=Global::DefensiveGroups::SalvageRezEnergy ? 1 : 0;
    }

    // The follow point: SalvageBehind behind the centre toward our start, stepped back 200 at a time (at most 10)
    // while an enemy reaches it. O(steps x threats).
    AIFloat3 FollowPoint(Crew@ c,CCircuitUnit@ probe) {
        AIFloat3 p=DefensiveGroups::Behind(c.centre,Global::Map::StartPos,Global::DefensiveGroups::SalvageBehind);
        if (probe is null) return p;
        for (int step=0; step<10; ++step) {
            if (aiBuilderMgr.SalvageClearance(probe,p,Global::DefensiveGroups::SalvageReachMargin)>=0.0f) break;
            p=DefensiveGroups::Behind(p,Global::Map::StartPos,200.0f);
        }
        return p;
    }

    void Trail(Crew@ c) {
        if (ai.frame-c.lastTrail<Global::DefensiveGroups::SalvageTrailSeconds*SECOND) return;
        c.lastTrail=ai.frame;
        const float step=Global::DefensiveGroups::SalvageTrailStep;
        if (c.trail.length()>0 && c.trail[c.trail.length()-1].SqDistance2D(c.centre)<step*step) return;
        c.trail.insertLast(c.centre);
        while (int(c.trail.length())>AiMax(1,Global::DefensiveGroups::SalvageTrailMax)) c.trail.removeAt(0);
    }

    int Wanted(Crew@ c) {
        if (!c.active) return int(c.bots.length());   // an ended crew keeps what it has, takes no more
        const int per=AiMax(1,Global::DefensiveGroups::SalvagePerUnits);
        return AiMin(Global::DefensiveGroups::SalvageMax,AiMax(Global::DefensiveGroups::SalvageMin,(c.members+per-1)/per));
    }

    // Own finished rez bots that nobody else holds, nearest to the follow point first. O(rez bots x crews).
    void Claim(Crew@ c,int wanted) {
        if (int(c.bots.length())>=wanted || c.follow.x<0.0f) return;
        array<CCircuitUnit@> free; array<float> dist;
        const array<string> names=UnitHelpers::GetAllRezBots();
        for (uint n=0; n<names.length(); ++n) {
            CCircuitDef@ d=ai.GetCircuitDef(names[n]); if (d is null) continue;
            array<Id> ids; ai.GetOwnedUnitIdsForDef(d,ids);
            for (uint k=0; k<ids.length(); ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(ids[k]);
                if (u is null || u.GetBuildProgress()<1.0f || Owns(u.id) || DefensiveGroups::CrewOwner(u.id) !is null
                    || CommanderGroup::Owns(u.id) || HeldElsewhere(u)) continue;
                if (!aiTerrainMgr.CanReachAt(u,c.follow,200.0f)) continue;
                const float d2=u.GetPos(ai.frame).SqDistance2D(c.follow);
                uint at=0; while (at<dist.length() && dist[at]<=d2) ++at;
                free.insertAt(at,u); dist.insertAt(at,d2);
            }
        }
        for (uint i=0; i<free.length() && int(c.bots.length())<wanted; ++i) {
            Bot@ b=Bot(); b.id=free[i].id; c.bots.insertLast(b);
            Log("crew "+c.key+" took bot "+b.id+" ("+free[i].circuitDef.GetName()+", "+int(sqrt(dist[i]))+" from "+P(c.follow)+")");
        }
    }

    bool Search(Crew@ c,Bot@ b,CCircuitUnit@ u,int mode) {
        const float minMetal=mode==2 ? 0.0f : Global::DefensiveGroups::SalvageRezMinMetal;
        const float margin=Global::DefensiveGroups::SalvageReachMargin;
        const int seconds=Global::DefensiveGroups::SalvageJobSeconds;
        IUnitTask@ t=null;
        // Owner 2026-12-17: "They should get their own special bulk orders": the crew shares one area order
        // (its own pool, so no other rez bot joins it): the first bot opens it, the rest join while it has work.
        const float area=Global::DefensiveGroups::SalvageArea;
        const int pool=Global::DefensiveGroups::SalvagePoolBase+c.squad;
        const int crewSize=AiMax(1,int(c.bots.length()));
        if (c.active) @t=aiBuilderMgr.FindBulkRecoveryTask(u,c.centre,Global::DefensiveGroups::SalvageRadius,area,minMetal,margin,mode,seconds,crewSize,pool);
        for (int i=int(c.trail.length())-1; i>=0 && t is null; --i)
            @t=aiBuilderMgr.FindBulkRecoveryTask(u,c.trail[uint(i)],Global::DefensiveGroups::SalvageTrailRadius,area,minMetal,margin,mode,seconds,crewSize,pool);
        if (t is null) return false;
        IBuilderTask@ job=cast<IBuilderTask>(t);
        IUnitTask@ old=b.task; @b.task=t;
        if (old !is null && !old.IsDead() && old !is t) old.Abort();
        b.job=true; b.jobFrame=ai.frame;
        if (job !is null) b.at=job.GetBuildPos(); else b.at=u.GetPos(ai.frame);
        b.rez=job !is null && job.GetBuildType()==int(Task::BuildType::RESURRECT);
        if (b.rez) ++c.rezzes; else ++c.reclaims;
        c.lastFound=ai.frame;
        aiBuilderMgr.AssignTask(u,t);
        Log("crew "+c.key+" bot "+b.id+" "+(b.rez ? "resurrects" : "reclaims")+" at "+P(b.at)+" (mode "+mode
            +", "+(job !is null ? ""+job.GetUnits().length() : "?")+" on the order)");
        // Owner 2026-12-17: area rez / area reclaim "for 3+ rezbots simultaneously": the crew's free bots (on the
        // follow walk or between jobs) join the same order now, not at their own next scan. O(crew).
        if (!pulling && int(c.bots.length())>=Global::DefensiveGroups::SalvageMin) {
            pulling=true;
            for (uint k=0; k<c.bots.length(); ++k) {
                Bot@ o=c.bots[k];
                if (o is b || o.job) continue;
                CCircuitUnit@ ou=ai.GetTeamUnit(o.id);
                if (ou is null || ou.task is null) continue;
                const int type=ou.task.GetType();
                if (type==int(Task::Type::PLAYER) || type==int(Task::Type::RETREAT) || ou.task.IsExternalControlled()) continue;
                o.nextScan=ai.frame+AiMax(1,Global::DefensiveGroups::SalvageScanSeconds)*SECOND;
                Search(c,o,ou,mode);
            }
            pulling=false;
        }
        return true;
    }

    void Work(Crew@ c,Bot@ b,CCircuitUnit@ u) {
        // 1. A job runs to its end unless the squad left it behind, an enemy reaches it, or it overran.
        if (b.job && b.task !is null && !b.task.IsDead()) {
            const float leash=Global::DefensiveGroups::SalvageLeash;
            string drop="";
            if (b.at.SqDistance2D(c.centre)>leash*leash) drop="squad moved away";
            else if (aiBuilderMgr.SalvageClearance(u,b.at,0.0f)<0.0f) drop="enemy reach";
            else if (ai.frame-b.jobFrame>(Global::DefensiveGroups::SalvageJobSeconds+5)*SECOND) drop="timed out";
            // Off a shared order that is still alive: its part is done (the engine found nothing more for it in
            // the circle). Not put back: the next order is looked for at once below.
            if (drop=="" && u.task !is b.task) { @b.task=null; drop="done"; }
            if (drop=="") return;
            if (drop!="done") {
                Log("crew "+c.key+" bot "+b.id+" left its job at "+P(b.at)+": "+drop);
                IUnitTask@ old=b.task; @b.task=null; b.job=false;
                // A shared order: aborted only when no other crew bot is on it (the others drop it on their own check).
                bool shared=false;
                for (uint k=0; k<c.bots.length() && !shared; ++k) shared=c.bots[k] !is b && c.bots[k].task is old;
                if (!shared) old.Abort();
                if (BotOf(b.id) is null) return;   // the abort handed the bot elsewhere (should not happen)
            }
        }
        // A job that just ended: look for the next one at once.
        if (b.job) { b.job=false; b.nextScan=ai.frame; }
        // 2. A new job.
        if (ai.frame>=b.nextScan) {
            b.nextScan=ai.frame+AiMax(1,Global::DefensiveGroups::SalvageScanSeconds)*SECOND;
            const int mode=Mode();
            if (mode>=0 && Search(c,b,u,mode)) return;
        }
        // 3. Follow the squad.
        if (c.follow.x<0.0f) return;
        if (b.task is null || b.task.IsDead() || b.sent.SqDistance2D(c.follow)>200.0f*200.0f) {
            // The new walk first, so an abort that asks for a task at once gets it (BuilderTask).
            IUnitTask@ old=b.task;
            @b.task=aiBuilderMgr.EnqueueGroupFollow(u.id,96.0f,false,c.follow);
            b.sent=c.follow;
            if (old !is null && !old.IsDead() && old !is b.task) old.Abort();
        }
        if (b.task !is null && u.task !is b.task) aiBuilderMgr.AssignTask(u,b.task);
    }

    void Status(Crew@ c) {
        if (ai.frame-c.lastLog<30*SECOND) return;
        c.lastLog=ai.frame;
        int busy=0; for (uint k=0; k<c.bots.length(); ++k) if (c.bots[k].job) ++busy;
        Log("crew "+c.key+" squad="+c.squad+(c.active ? " members="+c.members : " ended "+((ai.frame-c.endedAt)/SECOND)+" s")
            +" bots="+c.bots.length()+"/"+Wanted(c)+" working="+busy+" trail="+c.trail.length()+" at "+P(c.centre)
            +" jobs rez="+c.rezzes+" reclaim="+c.reclaims+" mode="+Mode());
    }

    void Tick() {
        if (ai.frame<nextTick) return;
        nextTick=ai.frame+SECOND;
        if (!On()) { while (crews.length()>0) Close(crews.length()-1,"off"); return; }
        for (uint i=0; i<crews.length(); ++i) crews[i].active=crews[i].wreckUntil>ai.frame;
        // The squads to follow: each driven, launched (or assaulting) defense squad. O(operations x crews).
        for (uint i=0; i<DefensiveGroups::operations.length(); ++i) {
            DefensiveGroups::Operation@ op=DefensiveGroups::operations[i];
            if (DefensiveGroups::Host(op.squad) !is op || !(op.launched || op.assault)) continue;
            const int size=aiMilitaryMgr.BattleSquadSize(op.squad);
            const AIFloat3 centre=aiMilitaryMgr.BattleSquadPosition(op.squad);
            if (size<0 || centre.x<0.0f) continue;
            Crew@ c=null;
            for (uint k=0; k<crews.length() && c is null; ++k) if (crews[k].squad==op.squad) @c=crews[k];
            if (c is null) {
                @c=Crew(); c.squad=op.squad; c.key=op.key; c.opened=ai.frame; c.lastFound=ai.frame;
                // Adopt the bots and trail of a lingering crew near it (a Brush Guard merged into an intercept,
                // a new operation over the last one's ground).
                for (int k=int(crews.length())-1; k>=0; --k) {
                    Crew@ old=crews[uint(k)];
                    if (old.active || old.endedAt<0 || old.centre.SqDistance2D(centre)>3000.0f*3000.0f) continue;
                    for (uint n=0; n<old.bots.length(); ++n) c.bots.insertLast(old.bots[n]);
                    for (uint n=0; n<old.trail.length(); ++n) c.trail.insertLast(old.trail[n]);
                    c.rezzes+=old.rezzes; c.reclaims+=old.reclaims;
                    crews.removeAt(uint(k));
                    Log("crew "+op.key+" adopted crew "+old.key+" ("+old.bots.length()+" bots)");
                }
                crews.insertLast(c);
                Log("crew "+op.key+" opened behind squad "+op.squad+" at "+P(centre)+" ("+size+" members)");
            }
            c.active=true; c.key=op.key; c.members=size; c.centre=centre; c.endedAt=-1;
        }
        int need=0;
        for (int i=int(crews.length())-1; i>=0; --i) {
            Crew@ c=crews[uint(i)];
            for (int k=int(c.bots.length())-1; k>=0; --k) {
                CCircuitUnit@ u=ai.GetTeamUnit(c.bots[uint(k)].id);
                if (u is null) { c.bots.removeAt(uint(k)); continue; }
                if (HeldElsewhere(u)) {
                    // Another owner took it (player, retreat, native lease): no tug of war.
                    @c.bots[uint(k)].task=null;
                    c.bots.removeAt(uint(k));
                    Log("crew "+c.key+" lost bot "+u.id+" to another owner");
                }
            }
            if (c.active) Trail(c);
            else {
                if (c.endedAt<0) {
                    c.endedAt=ai.frame;
                    if (c.trail.length()>0) c.centre=c.trail[c.trail.length()-1];
                    Log("crew "+c.key+" squad "+c.squad+" ended: salvaging its trail ("+c.trail.length()+" points)");
                }
                if (ai.frame-c.endedAt>=Global::DefensiveGroups::SalvageLingerSeconds*SECOND
                    || (ai.frame-c.lastFound>=Global::DefensiveGroups::SalvageDoneSeconds*SECOND
                        && ai.frame-c.endedAt>=Global::DefensiveGroups::SalvageDoneSeconds*SECOND)) {
                    bool working=false;
                    for (uint k=0; k<c.bots.length(); ++k) if (c.bots[k].job && c.bots[k].task !is null && !c.bots[k].task.IsDead()) working=true;
                    if (!working || ai.frame-c.endedAt>=Global::DefensiveGroups::SalvageLingerSeconds*SECOND) {
                        Close(uint(i),ai.frame-c.endedAt>=Global::DefensiveGroups::SalvageLingerSeconds*SECOND ? "linger over" : "trail clean");
                        continue;
                    }
                }
            }
            CCircuitUnit@ probe=null;
            for (uint k=0; k<c.bots.length() && probe is null; ++k) @probe=ai.GetTeamUnit(c.bots[k].id);
            if (c.active) {
                c.follow=FollowPoint(c,probe);
                const int wanted=Wanted(c);
                const bool had=probe !is null;
                Claim(c,wanted);
                // The first bot: the follow point gets its enemy-reach check now.
                for (uint k=0; k<c.bots.length() && probe is null; ++k) @probe=ai.GetTeamUnit(c.bots[k].id);
                if (!had && probe !is null) c.follow=FollowPoint(c,probe);
                need+=AiMax(0,wanted-int(c.bots.length()));
            } else c.follow=FollowPoint(c,probe);
            for (uint k=0; k<c.bots.length(); ++k) {
                CCircuitUnit@ u=ai.GetTeamUnit(c.bots[k].id);
                if (u !is null) Work(c,c.bots[k],u);
            }
            Status(c);
        }
        for (int k=int(orders.length())-1; k>=0; --k) if (orders[uint(k)] is null || orders[uint(k)].IsDead()) orders.removeAt(uint(k));
        shortfall=need;
        Trade(need);
    }
    int shortfall = 0;

    // Owner (via the project thread): "Built if bot or traded with similar constraints as other rez-bot trading
    // gates." An AI with no T1 bot lab (a vehicle seat) asks an announced bot-lab ally through the rez bot sharing
    // transport (rez_replenish.as), under the same gates: only while our own army is above RequestMinArmy, asking
    // up to the tier level that army allows (RequestUpTo, from RequestHighArmy RequestHighUpTo), with our real army
    // in the request so the donor applies its army tiers (GiftTierDonorArmy), its outstanding cap
    // (ShareMaxOutstanding) and its own keep (ShareKeepMin), and at most once per RequestCooldownSeconds (the
    // cooldown and the open ask level are shared with RezReplenish's own requests). Gifts arrive as idle rez bots
    // and Claim takes them. O(rez bots) through RezReplenish::Scan (once per frame).
    void Trade(int need) {
        if (need<=0 || !Global::DefensiveGroups::SalvageProduce || !Global::RezReplenish::ShareEnabled) return;
        RezReplenish::Scan();
        if (RezReplenish::botLabs>0 || RezReplenish::cut) return;   // a bot lab here builds them (FactoryTask)
        int cap=0;
        if (RezReplenish::army>=Global::RezReplenish::RequestHighArmy) cap=Global::RezReplenish::RequestHighUpTo;
        else if (RezReplenish::army>Global::RezReplenish::RequestMinArmy) cap=Global::RezReplenish::RequestUpTo;
        const int have=RezReplenish::rezAll;
        const int level=AiMin(cap,have+need);
        if (level<=have) return;
        if (ai.frame-RezReplenish::lastRequestFrame<Global::RezReplenish::RequestCooldownSeconds*SECOND) return;
        const int donor=RezReplenish::_PickDonor();
        if (donor<0) return;
        RezReplenish::lastRequestFrame=ai.frame;
        RezReplenish::askLevel=AiMax(RezReplenish::askLevel,level);
        AiSendMessage(RezReplenish::MSG+"|req|"+have+"|"+(level-have)+"|"+int(RezReplenish::army)+"|"+level,donor);
        Log("asked team "+donor+" for "+(level-have)+" rez bots (have "+have+", level "+level+", army "+int(RezReplenish::army)+", crews short "+need+")");
    }

    // Factory::AiMakeTask through DefensiveGroups::FactoryTask: a T1 bot lab builds a rez bot while an active
    // crew is short after claiming every free one. O(orders).
    IUnitTask@ FactoryTask(CCircuitUnit@ f) {
        if (!On() || !Global::DefensiveGroups::SalvageProduce || f is null || f.circuitDef is null) return null;
        if (shortfall<=int(orders.length()) || int(orders.length())>=Global::DefensiveGroups::SalvagePendingMax) return null;
        const string n=f.circuitDef.GetName();
        if (!UnitHelpers::IsT1BotLab(n) || Lifecycle::IsRetiring(f) || f.GetBuildProgress()<1.0f) return null;
        array<string> defs=UnitHelpers::GetRezBots(UnitHelpers::GetSideForUnitName(n));
        if (defs.length()==0) return null;
        CCircuitDef@ d=ai.GetCircuitDef(defs[0]);
        if (d is null || !d.IsAvailable(ai.frame)) return null;
        IUnitTask@ t=aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER,Task::Priority::HIGH,d,f.GetPos(ai.frame),64.f));
        if (t is null) return null;
        orders.insertLast(t);
        Log("lab "+n+"("+f.id+") builds "+defs[0]+" for the salvage crews (short "+shortfall+")");
        return t;
    }

    // Builder::AiMakeTask through DefensiveGroups::BuilderTask: a crew bot asking for work gets its job, or the
    // follow walk. O(crews x bots).
    IUnitTask@ BuilderTask(CCircuitUnit@ u) {
        if (u is null) return null;
        Crew@ c=CrewOf(u.id); if (c is null) return null;
        Bot@ b=BotOf(u.id);
        if (b.task !is null && !b.task.IsDead()) return b.task;
        b.job=false;
        if (c.follow.x<0.0f) return null;
        @b.task=aiBuilderMgr.EnqueueGroupFollow(u.id,96.0f,false,c.follow);
        b.sent=c.follow;
        return b.task;
    }

    // Owner 2026-12-18: an early enemy commander fight "immediately builds and dispatches or gets traded rezbots to
    // rez or recover the metal". A crew with no squad, held active for SalvageLingerSeconds round the point where
    // an intercepted commander's fight ended: it claims, builds or trades for bots like a squad crew (Wanted from
    // SalvageMin), searches round the point, then lingers on it like any ended crew. One per key. O(crews).
    void Wreck(const string &in key,const AIFloat3 &in at,int target) {
        if (!On() || at.x<0.0f) return;
        for (uint i=0; i<crews.length(); ++i) if (crews[i].key==key) return;
        Crew@ c=Crew(); c.squad=-1000-target; c.key=key; c.opened=ai.frame; c.lastFound=ai.frame;
        c.wreckUntil=ai.frame+Global::DefensiveGroups::SalvageLingerSeconds*SECOND;
        c.members=Global::DefensiveGroups::SalvageMin*AiMax(1,Global::DefensiveGroups::SalvagePerUnits);
        c.centre=at; c.trail.insertLast(at); c.active=true;
        crews.insertLast(c);
        Log("crew "+key+" opened on the commander fight at "+P(at));
    }

    void Load() { crews.resize(0); orders.resize(0); nextTick=0; shortfall=0; }
}
