// TECH defence crew (owner 2026-11-23): TECH's own T2 constructor for the first antinuke and the
// Pinpointers. Played All That Smolders 11-23: TECH kept 3 T2 constructors, two of them dedicated mex
// upgraders (EarlyMexUpgraders, still upgrading allies at 18:00) and one that the chain's fusion, then a
// Pinpointer, then the growth AFUS seat took for good; the antinuke was ordered at 19:27.
// TECH now keeps 4 (MinimumT2ConstructorBots / T2BotConstructorCap / DonationKeepT2Constructors): the
// first kept T2 land constructor born once the mex upgraders are staffed is claimed here
// (donation.as OnConstructorBuilt), the next keeps the general T2 work. It is never donated, never a mex
// upgrader, never a growth seat. Its work, in order: the first antinuke (its frame, or its order at any
// distance from the pad), an extra antinuke per scouted enemy silo, Pinpointers when wanted, a Juno (owner
// 2026-12-19: ordered through a T1 constructor, the crew helps its frame; JunoWork below), advanced
// converters while energy floats, else a short assist of anything going up near the antinuke pad (the
// timeout brings it back to ask). A lost
// crew is replaced by the next kept constructor the lab builds.
namespace TechDefenceCrew {
    int crewId = -1;

    bool On() {
        return Global::AISettings::Role == AiRole::TECH && Global::RoleSettings::Tech::DefenceCrewEnabled;
    }
    bool Owns(int id) { return crewId >= 0 && id == crewId; }

    bool Steered(IUnitTask@ t) {
        return t !is null && !t.IsDead() && (t.IsExternalControlled() || t.GetType() == int(Task::Type::PLAYER)
            || t.GetType() == int(Task::Type::RETREAT));
    }
    bool OwnedElsewhere(CCircuitUnit@ u) {
        const int id = u.id;
        return EarlyMexUpgraders::IsClaimed(id) || TechAirSquads::Owns(id) || LolCannon::IsCrew(id) || LrpcBlock::IsCrew(id)
            || TechAirFoundry::Owns(id) || TechFlank::Owns(u) || CommanderGroup::Owns(id) || TechGantryCrew::crewId == id
            || TechBuild::IsDedicatedAirCon(u) || TechGrowth::EcoSeat(u) || Team::Ferry::IsGift(id) || Team::Recovery::IsGift(id);
    }
    void Claim(CCircuitUnit@ u, const string &in how) {
        crewId = u.id;
        GenericHelpers::LogUtil("[TECH][DefenceCrew] " + u.circuitDef.GetName() + " " + u.id + " is the antinuke/Pinpointer constructor ("
            + how + ")", 1);
    }
    void Release(const string &in why) {
        if (crewId < 0) return;
        GenericHelpers::LogUtil("[TECH][DefenceCrew] constructor " + crewId + " released: " + why, 1);
        crewId = -1;
    }

    // The crew's own build (antinuke or Pinpointer frame/order): never pulled off it
    bool OnOwnBuild(CCircuitUnit@ u) {
        IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        if (cur is null || cur.IsDead()) return false;
        if (cur.target !is null && cur.target.GetBuildProgress() >= 1.0f) return false;
        const CCircuitDef@ d = cur.target !is null ? cur.target.circuitDef : cur.buildDef;
        if (d is null) return false;
        const string n = d.GetName();
        return UnitHelpers::GetAllAntiNukes().find(n) >= 0 || TechPinpointers::Def() !is null && n == TechPinpointers::Def().GetName()
            || n == UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side);
    }
    bool OnAssist(CCircuitUnit@ u) {
        IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        return cur !is null && !cur.IsDead() && Task::BuildType(cur.GetBuildType()) == Task::BuildType::REPAIR
            && cur.target !is null && cur.target.GetBuildProgress() < 1.0f;
    }

    // manager/builder.as AiMakeTask (TECH), after the mex upgraders
    IUnitTask@ Work(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null) return null;
        if (crewId >= 0 && ai.GetTeamUnit(crewId) is null) Release("lost");
        if (junoConId >= 0 && u.id == junoConId) return JunoConWork(u);
        if (u.id != crewId) return null;
        if (OwnedElsewhere(u)) { Release("taken by another program"); return null; }
        if (Steered(u.task)) return null;
        if (OnOwnBuild(u)) return u.task;
        const int id = u.id;
        const float mi = Economy::GetMinMetalIncomeLast10s();
        const float ei = Economy::GetMinEnergyIncomeLast10s();
        // 1. the first antinuke: its frame, else its order (no distance gate for the crew)
        IUnitTask@ t = TechRules::FirstAntiNuke(u, mi, ei, true);
        if (t !is null) return t;
        @u = ai.GetTeamUnit(id); if (u is null) { Release("lost"); return null; }
        // 2. one more per scouted enemy silo
        @t = SiloAntiNukes::PeripheryWork(u, mi, ei, Global::RoleSettings::Tech::FirstAntiNukeMetalIncome,
            Global::RoleSettings::Tech::FirstAntiNukeEnergyIncome, Global::SiloAntiNukes::TechPeripheryMaxRadius,
            Global::SiloAntiNukes::TechCoreRadius);
        if (t !is null) return t;
        @u = ai.GetTeamUnit(id); if (u is null) { Release("lost"); return null; }
        // 3. Pinpointers when the team has artillery and too few
        if (TechPinpointers::wanted) {
            @t = TechPinpointers::Work(u);
            if (t !is null) return t;
            @u = ai.GetTeamUnit(id); if (u is null) { Release("lost"); return null; }
        }
        // 4. owner 2026-12-19: a Juno, last of the crew's own jobs (a T1 constructor orders it, the crew helps)
        @t = JunoWork(u, mi, ei);
        if (t !is null) return t;
        @u = ai.GetTeamUnit(id); if (u is null) { Release("lost"); return null; }
        // 5. advanced converters while energy floats (a converter worker: the seat waivers apply)
        if (Global::RoleSettings::Tech::DefenceCrewConverters && TechChain::EnergyBankFloats() && !aiEconomyMgr.isEnergyStalling) {
            CCircuitDef@ conv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));
            if (conv !is null && u.circuitDef.CanBuild(conv)) {
                if (TechConverterAssist::OnConverter(u, conv) !is null) return u.task;
                TechBuild::LiftCapForRole(conv.GetName());
                @t = TechBuild::BuildByLayout(u, conv.GetName(), Task::BuildType::CONVERT);
                if (t !is null) return t;
                @u = ai.GetTeamUnit(id); if (u is null) { Release("lost"); return null; }
                @t = TechBuild::AssistNearestOf(u, conv.GetName());
                if (t !is null) return t;
            }
        }
        // 6. a short assist near the antinuke pad, or wait there; the timeout brings it back to ask
        if (OnAssist(u)) return u.task;
        AIFloat3 home = AIFloat3(-1, -1, -1);
        const int slot = Layout::ReserveAntiNuke();
        if (slot >= 0) home = aiTerrainMgr.GetReservationPos(slot);
        if (home.x < 0.0f) home = Global::Map::StartPos;
        CCircuitUnit@ target = aiBuilderMgr.FindUnfinishedNear(home, Global::RoleSettings::Tech::DefenceCrewAssistRadius, null);
        if (target !is null && TechEconomyMath::StructureAssistAllowed(target.circuitDef.IsMobile()) && EcoFlak::AssistanceAllowed(u, target)
            && aiTerrainMgr.CanReachAt(u, target.GetPos(ai.frame), u.circuitDef.GetBuildDistance()))
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::NORMAL, target, Global::RoleSettings::Tech::DefenceCrewAssistSeconds * SECOND));
        return TechBuild::Wait(3 * SECOND);
    }

    // ------------------------------------------------------------ Juno (owner 2026-12-19)
    // The crew's last job: TECH keeps DefenceCrewJunoTarget Junos of its own (ordered, framed or standing),
    // once the first antinuke stands and the steps above have nothing to do. No T2 constructor can build a
    // Juno (BAR: only T1 constructors, land, air, hover or sea, and evolved commanders), so the order goes to
    // a free T1 constructor of ours (idle first, then nearest the antinuke pad), which keeps it through its
    // re-asks; the crew helps the frame once it stands. Site: Layout::PlaceUtility, as the Pinpointers (the
    // Juno's 32000 range reaches across any map, so near the turrets is enough). Its pulse targets are the
    // native CSuperTask's (manager/military.as). The FRONT commander group's probe Juno counts its own team's
    // Junos only (CircuitDef::GetCount), so a TECH Juno does not hold it back.
    // Cost: per crew ask, one O(1) count and one FindUnfinishedNear; an owned-unit scan only when an order is
    // due, at most once per DefenceCrewJunoRetrySeconds.
    int junoConId = -1;
    int junoNextTry = 0;
    int junoLastLog = -100000;

    CCircuitDef@ JunoDef() {
        const string n = PorcHelpers::ForSide(@PorcHelpers::Junos, Global::AISettings::Side);
        return n.length() == 0 ? null : ai.GetCircuitDef(n);
    }
    int JunoOwn(CCircuitDef@ def) {
        return def.count + aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::STORE), def);
    }
    void JunoLog(const string &in msg, bool always = false) {
        if (!always && ai.frame - junoLastLog < 30 * SECOND) return;
        junoLastLog = ai.frame;
        GenericHelpers::LogUtil("[TECH][DefenceCrew][Juno] " + msg, 1);
    }
    void JunoRelease(const string &in why) {
        if (junoConId < 0) return;
        GenericHelpers::LogUtil("[TECH][DefenceCrew][Juno] T1 constructor " + junoConId + " released: " + why, 1);
        junoConId = -1;
    }
    bool OnJuno(CCircuitUnit@ u, CCircuitDef@ def) {
        IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
        if (cur is null || cur.IsDead()) return false;
        const CCircuitDef@ d = cur.target !is null ? cur.target.circuitDef : cur.buildDef;
        return d is def && (cur.target is null || cur.target.GetBuildProgress() < 1.0f);
    }
    CCircuitUnit@ JunoFrameNear(CCircuitUnit@ u, CCircuitDef@ def) {
        CCircuitUnit@ f = aiBuilderMgr.FindUnfinishedNear(u.GetPos(ai.frame), Global::RoleSettings::Tech::DefenceCrewJunoAssistRadius, def);
        if (f is null || !aiTerrainMgr.CanReachAt(u, f.GetPos(ai.frame), u.circuitDef.GetBuildDistance())) return null;
        return f;
    }

    // the crew's step: help a Juno frame, else hand a new order to a T1 constructor (null: next step)
    IUnitTask@ JunoWork(CCircuitUnit@ u, float mi, float ei) {
        if (!Global::RoleSettings::Tech::DefenceCrewJuno || Global::RoleSettings::Tech::DefenceCrewJunoTarget <= 0) return null;
        CCircuitDef@ def = JunoDef();
        if (def is null) return null;
        // after the first antinuke stands
        if (EconomyHelpers::GetAntiNukeCount() == 0 || Layout::AntiNukeFrame() !is null) return null;
        CCircuitUnit@ frame = JunoFrameNear(u, def);
        if (frame !is null) {
            IBuilderTask@ cur = (u.task is null) ? null : cast<IBuilderTask>(u.task);
            if (cur !is null && !cur.IsDead() && cur.target is frame) return u.task;
            JunoLog("crew " + u.id + " helps Juno frame " + frame.id + " (" + int(frame.GetBuildProgress() * 100.0f) + "%)");
            return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
        }
        if (junoConId >= 0 && ai.GetTeamUnit(junoConId) is null) JunoRelease("lost");
        if (JunoOwn(def) >= Global::RoleSettings::Tech::DefenceCrewJunoTarget) return null;
        if (junoConId >= 0 || ai.frame < junoNextTry) return null;
        if (mi < Global::RoleSettings::Tech::DefenceCrewJunoMetalIncome || ei < Global::RoleSettings::Tech::DefenceCrewJunoEnergyIncome) {
            JunoLog("waiting on income: +" + int(mi) + " M, +" + int(ei) + " E (gate +" + int(Global::RoleSettings::Tech::DefenceCrewJunoMetalIncome)
                + " M, +" + int(Global::RoleSettings::Tech::DefenceCrewJunoEnergyIncome) + " E)");
            return null;
        }
        junoNextTry = ai.frame + Global::RoleSettings::Tech::DefenceCrewJunoRetrySeconds * SECOND;
        CCircuitUnit@ con = PickJunoCon(def);
        if (con is null) { JunoLog("no free T1 constructor can build " + def.GetName()); return null; }
        TechBuild::LiftCapForRole(def.GetName());
        IUnitTask@ t = Layout::PlaceUtility(def, con);
        if (t is null || t.IsDead()) { JunoLog("no site for " + def.GetName() + " (T1 constructor " + con.id + ")"); return null; }
        aiBuilderMgr.AssignTask(con, t);
        junoConId = con.id;
        JunoLog(con.circuitDef.GetName() + " " + con.id + " orders " + def.GetName() + " for the defence crew "
            + u.id + " (" + def.count + " of ours)", true);
        return null;   // the crew goes on below until the frame stands
    }

    // the T1 constructor holding the Juno order: keeps it, then helps its frame, then goes back to the pool
    IUnitTask@ JunoConWork(CCircuitUnit@ u) {
        CCircuitDef@ def = JunoDef();
        if (def is null || OwnedElsewhere(u) || TechGantryFill::IsCon(u.id)) { JunoRelease("taken by another program"); return null; }
        if (Steered(u.task)) return null;
        if (OnJuno(u, def)) return u.task;
        CCircuitUnit@ frame = JunoFrameNear(u, def);
        if (frame !is null) return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, frame, 60 * SECOND));
        if (JunoOwn(def) < Global::RoleSettings::Tech::DefenceCrewJunoTarget && Global::RoleSettings::Tech::DefenceCrewJuno) {
            // the order died unframed (blocked site, timeout): one more from here, at the retry pace
            if (ai.frame < junoNextTry) { JunoRelease("its order ended unframed"); return null; }
            junoNextTry = ai.frame + Global::RoleSettings::Tech::DefenceCrewJunoRetrySeconds * SECOND;
            TechBuild::LiftCapForRole(def.GetName());
            IUnitTask@ t = Layout::PlaceUtility(def, u);
            if (t !is null && !t.IsDead()) { JunoLog(u.circuitDef.GetName() + " " + u.id + " re-orders " + def.GetName(), true); return t; }
            JunoRelease("no site for the Juno");
            return null;
        }
        JunoRelease(def.count > 0 ? "the Juno stands" : "no Juno wanted");
        return null;
    }

    bool JunoConEligible(CCircuitUnit@ c, CCircuitDef@ def) {
        if (c is null || c.circuitDef is null || !c.circuitDef.IsMobile()) return false;
        if (UnitHelpers::IsCommander(c.circuitDef) || UnitHelpers::GetConstructorTier(c.circuitDef) != 1 || !c.circuitDef.CanBuild(def)) return false;
        if (c.id == crewId || OwnedElsewhere(c) || TechGantryFill::IsCon(c.id) || TechSurplusSeats::ConverterWorker(c)) return false;
        IUnitTask@ t = c.task;
        if (t is null || t.IsDead()) return true;
        if (Steered(t)) return false;
        IBuilderTask@ b = cast<IBuilderTask>(t);
        if (b !is null && !b.IsDead() && b.target !is null && b.target.GetBuildProgress() < 1.0f
            && Task::BuildType(b.GetBuildType()) == Task::BuildType::FACTORY) return false;
        return true;
    }
    bool JunoConIdle(CCircuitUnit@ c) {
        IUnitTask@ t = c.task;
        if (t is null || t.IsDead()) return true;
        const int type = t.GetType();
        return type == int(Task::Type::IDLE) || type == int(Task::Type::NIL) || type == int(Task::Type::WAIT);
    }
    CCircuitUnit@ PickJunoCon(CCircuitDef@ def) {
        AIFloat3 home = AIFloat3(-1, -1, -1);
        const int slot = Layout::ReserveAntiNuke();
        if (slot >= 0) home = aiTerrainMgr.GetReservationPos(slot);
        if (home.x < 0.0f) home = Global::Map::StartPos;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        int pick = -1;
        bool pickIdle = false;
        float bestSq = 1.0e12f;
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ c = ai.GetTeamUnit(ids[i]);
            if (!JunoConEligible(c, def)) continue;
            const bool idle = JunoConIdle(c);
            if (pickIdle && !idle) continue;
            const float sq = MapHelpers::SqDist(c.GetPos(ai.frame), home);
            if (idle == pickIdle && sq >= bestSq) continue;
            bestSq = sq; pick = c.id; pickIdle = idle;
        }
        return pick < 0 ? null : ai.GetTeamUnit(pick);
    }

    // donation.as OnConstructorBuilt, for a T2 constructor TECH keeps: the first kept land one born once
    // the mex upgraders are staffed (or their phase is over) becomes the crew
    bool ClaimOnBuilt(CCircuitUnit@ u) {
        if (!On() || u is null || u.circuitDef is null) return false;
        if (crewId >= 0 && ai.GetTeamUnit(crewId) is null) Release("lost");
        if (crewId >= 0) return false;
        if (UnitHelpers::GetAllT2BotConstructors().find(u.circuitDef.GetName()) < 0) return false;
        if (EarlyMexUpgraders::On() && !EarlyMexUpgraders::done
            && int(EarlyMexUpgraders::claimed.length()) < EarlyMexUpgraders::Target()) return false;
        if (OwnedElsewhere(u)) return false;
        Claim(u, "kept after the mex upgraders");
        return true;
    }
}
