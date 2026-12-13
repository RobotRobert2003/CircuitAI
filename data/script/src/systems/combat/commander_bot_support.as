// Commander Intercept's bounded allied bot donation. Runs on the callback
// thread, once/second with active requests only. Roster/lane scans are limited
// to each request's three-second lease renewal; no allied task inspection.
namespace DefensiveGroups {
    class BotOrder {
        string key;
        int team=-1, target=-1, seen=-1, lastRequest=-100000;
        bool sent=false;
        array<int> units;
        IUnitTask@ gather;
    }
    class BotTicket { string key, name; int team=-1, factory=-1, frame=-1, stale=-1; IUnitTask@ task; }
    class BotGift { string key; int id=-1, frame=-1; }
    array<BotOrder@> botOrders;
    array<BotTicket@> botTickets;
    array<BotGift@> botGifts;
    dictionary botRequests;

    BotOrder@ BotFind(const string &in key,int team) {
        for (uint i=0;i<botOrders.length();++i) if (botOrders[i].key==key && botOrders[i].team==team) return botOrders[i];
        return null;
    }
    // Count actual intervening ground lanes, ordered across the map rather
    // than by arbitrary lane IDs. Without explicit lanes, use FRONT seats.
    bool BotNear(const AIFloat3 &in origin,const AIFloat3 &in other) {
        AIFloat3 home,enemy; Axes(home,enemy);
        const float dx=enemy.x-home.x,dz=enemy.z-home.z;
        const float length=sqrt(dx*dx+dz*dz); if (length<1.0f) return false;
        const float a=(-dz*origin.x+dx*origin.z)/length,b=(-dz*other.x+dx*other.z)/length;
        const float low=AiMin(a,b),high=AiMax(a,b);
        array<float> positions;
        for (int l=0;l<aiBattle.GetLaneCount();++l) {
            if (aiBattle.GetLaneClass(l)!=Lanes::LAND && aiBattle.GetLaneClass(l)!=Lanes::BOT) continue;
            const AIFloat3 p=aiBattle.GetLanePoint(l,0.0f);
            const float at=(-dz*p.x+dx*p.z)/length;
            if (at<=low+64.0f || at>=high-64.0f) continue;
            bool duplicate=false;
            for (uint j=0;j<positions.length();++j) if (abs(positions[j]-at)<128.0f) duplicate=true;
            if (!duplicate) positions.insertLast(at);
        }
        if (aiBattle.GetLaneCount()==0) {
            array<Team::Roster::Entry@>@ all=Team::Roster::All();
            for (uint i=0;i<all.length();++i) {
                if (all[i].role!=AiRole::FRONT) continue;
                const float at=(-dz*all[i].startPos.x+dx*all[i].startPos.z)/length;
                if (at<=low+64.0f || at>=high-64.0f) continue;
                bool duplicate=false;
                for (uint j=0;j<positions.length();++j) if (abs(positions[j]-at)<128.0f) duplicate=true;
                if (!duplicate) positions.insertLast(at);
            }
        }
        return positions.length()<uint(Global::DefensiveGroups::InterceptBotLanes);
    }
    bool BotActive(BotOrder@ o) {
        return Enabled() && !o.sent && ai.frame-o.seen<=Global::DefensiveGroups::InterceptBotLeaseSeconds*SECOND;
    }
    void RequestBots(Operation@ op) {
        if (!op.front || !Vehicle(Global::AISettings::StartFactory)) return;
        int64 last=-100000; if (!botRequests.get(op.key,last)) last=-100000;
        if (ai.frame-last<3*SECOND) return;
        botRequests.set(op.key,int64(ai.frame));
        int selected=-1; float best=1e30f;
        array<Team::Roster::Entry@>@ all=Team::Roster::All();
        for (uint i=0;i<all.length();++i) {
            Team::Roster::Entry@ e=all[i];
            if (e.teamId==ai.teamId || e.role!=AiRole::FRONT || !UnitHelpers::IsT1BotLab(e.startFactory)
                || !BotNear(Global::Map::StartPos,e.startPos)) continue;
            const float d=Global::Map::StartPos.SqDistance2D(e.startPos);
            if (d<best || (d==best && e.teamId<selected)) { best=d; selected=e.teamId; }
        }
        if (selected>=0) AiSendMessage(MSG+"|botcall|"+op.key+"|"+op.target,selected);
    }
    bool BotMessage(const array<string> &in p,int from) {
        if (p[1]=="botcall" && p.length()==4) {
            Team::Roster::Entry@ e=Team::Roster::Get(from);
            if (!Enabled() || e is null || e.role!=AiRole::FRONT || !Vehicle(e.startFactory)
                || Global::AISettings::Role!=AiRole::FRONT || !UnitHelpers::IsT1BotLab(Global::AISettings::StartFactory)
                || !BotNear(e.startPos,Global::Map::StartPos)) return true;
            BotOrder@ o=BotFind(p[2],from);
            if (o is null) {
                // One batch per commander on this donor, even if two vehicle
                // responders request it. The first accepted owner retains it.
                for (uint i=0;i<botOrders.length();++i) if (botOrders[i].key==p[2]) return true;
                @o=BotOrder(); o.key=p[2]; o.team=from; o.target=parseInt(p[3]); botOrders.insertLast(o);
                Log(o.key+" bot support accepted for team="+from);
            }
            o.seen=ai.frame; return true;
        }
        if (p[1]=="botend") {
            BotOrder@ o=BotFind(p[2],from); if (o !is null) o.seen=-1000000;
            return true;
        }
        if (p[1]=="botsent" && p.length()==4) {
            Operation@ op=Find(p[2]); Team::Roster::Entry@ e=Team::Roster::Get(from);
            if (op is null || op.kind!=1 || e is null || e.role!=AiRole::FRONT || !UnitHelpers::IsT1BotLab(e.startFactory)
                || !BotNear(Global::Map::StartPos,e.startPos)) return true;
            const array<string>@ ids=p[3].split(",");
            if (ids.length()<6 || ids.length()>10) return true;
            for (uint i=0;i<ids.length();++i) {
                BotGift@ gift=BotGift(); gift.key=op.key; gift.id=parseInt(ids[i]); gift.frame=ai.frame; botGifts.insertLast(gift);
            }
            return true;
        }
        return false;
    }
    bool BotControls(CCircuitUnit@ f) {
        if (!UnitHelpers::IsT1BotLab(f.circuitDef.GetName())) return false;
        for (uint i=0;i<botOrders.length();++i) if (BotActive(botOrders[i])) return true;
        return false;
    }
    IUnitTask@ BotFactoryTask(CCircuitUnit@ f) {
        if (!BotControls(f)) return null;
        const string first=Buildable(f,Global::DefensiveGroups::InterceptBots);
        if (first.length()==0) return null;
        for (uint i=0;i<botOrders.length();++i) {
            BotOrder@ o=botOrders[i]; if (!BotActive(o)) continue;
            int count=int(o.units.length());
            for (uint j=0;j<botTickets.length();++j) if (botTickets[j].key==o.key && botTickets[j].team==o.team) ++count;
            if (count>=Global::DefensiveGroups::InterceptBotBatch) continue;
            const string n=BotPick(f,o,first,count);
            CCircuitDef@ d=ai.GetCircuitDef(n); SquadUtility::Hold(d,1);
            if (!d.IsAvailable(ai.frame)) { SquadUtility::Unhold(n); continue; }
            IUnitTask@ task=aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::FIREPOWER,Task::Priority::HIGH,d,f.GetPos(ai.frame),64.0f),true);
            if (task is null) { SquadUtility::Unhold(n); continue; }
            BotTicket@ t=BotTicket(); t.key=o.key; t.team=o.team; t.name=n; t.factory=f.id; t.frame=ai.frame; @t.task=task; botTickets.insertLast(t);
            Log(o.key+" bot support builds "+n); return task;
        }
        // Keep the completed batch together before starting independent army
        // recruits. ConstructorTask has already run ahead of this provider.
        return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
    }
    // Owner 2026-12-11: while our own operation on the same commander reads the push as Centurion/Pounder
    // heavy, Grunt/Pawn/Goblin stay at most AntiSpamPreyMaxShare of this batch; past that the lab builds the
    // first non-prey MixFill bot it can. O(batch + operations + fill).
    string BotPick(CCircuitUnit@ f,BotOrder@ o,const string &in first,int count) {
        if (Global::DefensiveGroups::AntiSpamPrey.find(first)<0) return first;
        Operation@ op=null;
        for (uint i=0;i<operations.length();++i) if (operations[i].key==o.key) { @op=operations[i]; break; }
        if (op is null || !AntiSpamHeavy(op)) return first;
        int prey=0;
        for (uint k=0;k<o.units.length();++k) {
            CCircuitUnit@ u=ai.GetTeamUnit(o.units[k]);
            if (u !is null && u.circuitDef !is null && Global::DefensiveGroups::AntiSpamPrey.find(u.circuitDef.GetName())>=0) ++prey;
        }
        for (uint j=0;j<botTickets.length();++j)
            if (botTickets[j].key==o.key && botTickets[j].team==o.team && Global::DefensiveGroups::AntiSpamPrey.find(botTickets[j].name)>=0) ++prey;
        if (float(prey+1)<=Global::DefensiveGroups::AntiSpamPreyMaxShare*float(count+1)+0.001f) return first;
        for (uint k=0;k<Global::DefensiveGroups::MixFill.length();++k) {
            const string n=Global::DefensiveGroups::MixFill[k];
            if (Global::DefensiveGroups::AntiSpamPrey.find(n)>=0) continue;
            CCircuitDef@ d=ai.GetCircuitDef(n);
            if (d !is null && f.circuitDef.CanBuild(d)) return n;
        }
        return first;
    }
    bool BotExternallyOwned(CCircuitUnit@ u) {
        IUnitTask@ current=u.task;
        return current !is null && (current.GetType()==int(Task::Type::PLAYER) || current.GetType()==int(Task::Type::RETREAT)
            || current.IsExternalControlled());
    }
    bool BotCompleted(CCircuitUnit@ u) {
        if (botTickets.length()==0) return false;
        if (BotExternallyOwned(u)) return false;
        for (uint i=0;i<botTickets.length();++i) {
            BotTicket@ t=botTickets[i];
            if (t.factory!=u.GetProducerId() || t.name!=u.circuitDef.GetName() || u.GetProductionFrame()<t.frame) continue;
            botTickets.removeAt(i); SquadUtility::Unhold(t.name);
            BotOrder@ o=BotFind(t.key,t.team); if (o is null || !BotActive(o)) return false;
            if (o.units.find(u.id)<0) o.units.insertLast(u.id);
            if (o.gather is null || o.gather.IsDead())
                // Native EnqueueGather accepts RAID or ATTACK promotion only.
                // The high threshold retains this finite batch until trade.
                @o.gather=aiMilitaryMgr.EnqueueGather(TaskF::Defend(Task::FightType::ATTACK,1000000.0f),Global::Map::StartPos,ai.frame+12*MINUTE);
            if (o.gather !is null) aiMilitaryMgr.TransferUnit(u,o.gather);
            return true;
        }
        return false;
    }
    IUnitTask@ BotHold(CCircuitUnit@ u) {
        if (botOrders.length()==0 && botTickets.length()==0) return null;
        if (BotExternallyOwned(u)) return null;
        BotCompleted(u);
        for (uint i=0;i<botOrders.length();++i) if (BotActive(botOrders[i]) && botOrders[i].units.find(u.id)>=0) return botOrders[i].gather;
        return null;
    }
    void BotDrop(uint i) {
        BotOrder@ o=botOrders[i]; botOrders.removeAt(i);
        for (int j=int(botTickets.length())-1;j>=0;--j) if (botTickets[j].key==o.key && botTickets[j].team==o.team) {
            BotTicket@ t=botTickets[j]; botTickets.removeAt(uint(j)); SquadUtility::Unhold(t.name);
            if (t.task !is null && !t.task.IsDead()) t.task.Abort();
        }
        if (o.gather !is null && !o.gather.IsDead()) o.gather.Abort();
    }
    void BotTick() {
        for (int i=int(botGifts.length())-1;i>=0;--i) {
            BotGift@ g=botGifts[i]; Operation@ op=Find(g.key); CCircuitUnit@ u=ai.GetTeamUnit(g.id);
            // Owner 2026-12-11: a donor under the Centurion/Pounder prey cap sends a MixFill bot instead (BotPick).
            if (op !is null && u !is null && (Global::DefensiveGroups::InterceptBots.find(u.circuitDef.GetName())>=0
                    || Global::DefensiveGroups::MixFill.find(u.circuitDef.GetName())>=0)
                && (aiMilitaryMgr.BattleSquadOf(u.id)==op.squad || Add(op,u))) {
                Log(op.key+" bot gift joined id="+u.id); botGifts.removeAt(uint(i));
            } else if (op is null || ai.frame-g.frame>10*SECOND) botGifts.removeAt(uint(i));
        }
        for (int i=int(botTickets.length())-1;i>=0;--i) {
            BotTicket@ t=botTickets[i]; if (t.task !is null && !t.task.IsDead()) continue;
            if (t.stale<0) t.stale=ai.frame;
            if (ai.frame-t.stale>=2*SECOND) { botTickets.removeAt(uint(i)); SquadUtility::Unhold(t.name); }
        }
        for (int i=int(botOrders.length())-1;i>=0;--i) {
            BotOrder@ o=botOrders[i];
            if (!Enabled() || ai.frame-o.seen>Global::DefensiveGroups::InterceptBotLeaseSeconds*SECOND) { BotDrop(uint(i)); continue; }
            if (o.sent) continue;
            array<CCircuitUnit@> give; string ids="";
            for (int j=int(o.units.length())-1;j>=0;--j) {
                CCircuitUnit@ u=ai.GetTeamUnit(o.units[j]);
                // A player, retreat or another task may have taken ownership
                // since completion. Release that reservation; never gift it.
                if (u is null || o.gather is null || o.gather.IsDead() || u.task !is o.gather) o.units.removeAt(uint(j));
            }
            for (uint j=0;j<o.units.length();++j) {
                CCircuitUnit@ u=ai.GetTeamUnit(o.units[j]);
                if (u.GetPos(ai.frame).SqDistance2D(Global::Map::StartPos)>350.0f*350.0f) continue;
                give.insertLast(u); ids+=(ids.length()>0 ? "," : "")+u.id;
            }
            if (give.length()<uint(Global::DefensiveGroups::InterceptBotBatch)) continue;
            // Commit before synchronous ownership callbacks. The receiver's
            // pending IDs tolerate either message-before-gift or gift-before-message.
            o.sent=true; AiSendMessage(MSG+"|botsent|"+o.key+"|"+ids,o.team);
            ai.GiveUnits(give,o.team);
            Log(o.key+" traded bot support count="+give.length()+" team="+o.team);
        }
    }
    void BotClear() {
        while (botOrders.length()>0) BotDrop(botOrders.length()-1);
        botGifts.resize(0); botRequests.deleteAll();
    }
}
