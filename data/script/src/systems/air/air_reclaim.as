#include "../../helpers/math/production_math.as"

namespace AirReclaim {
    class Job {
        int target = -1;
        int slot = -1;
        IUnitTask@ task;
    }
    array<Job@> jobs;

    void Tick()
    {
        // Owner 2026-11-30: guard every handle; a job, its task or its target can be
        // gone between asks (target reclaimed or killed, task aborted by native).
        for (int i = int(jobs.length()) - 1; i >= 0; --i) {
            Job@ job = jobs[i];
            if (job is null) { jobs.removeAt(i); continue; }
            if (job.target < 0 || ai.GetTeamUnit(job.target) is null) {
                if (job.slot >= 0) aiTerrainMgr.ReleasePersistentBuilding(job.slot);
                jobs.removeAt(i);
            } else if (job.task is null || job.task.IsDead()) jobs.removeAt(i);
        }
    }
    // Owner 2026-11-30 (half pad): the T1 energy is reclaimed while the first fusion
    // rises (from EcoPadReclaimAtFusionProgress built), so its metal funds the pad's
    // fusions; the energy-margin test below still keeps the remaining income over pull.
    bool PadEarly()
    {
        if (!AirEcoLayout::PadActive()) return false;
        const string fusion = UnitHelpers::GetFusionNameForSide(Global::AISettings::Side);
        for (uint i = 0; i < AirEconomy::owned.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(AirEconomy::owned[i]);
            if (u !is null && u.circuitDef !is null && u.circuitDef.GetName() == fusion
                && u.GetBuildProgress() >= Global::RoleSettings::Air::EcoPadReclaimAtFusionProgress) return true;
        }
        return false;
    }
    bool Allowed()
    {
        return (AirEconomy::HasReactor() || PadEarly()) && !AirEconomy::recovery && !aiEconomyMgr.isEnergyStalling;
    }
    // Played (Glitters 11-30 v1): with the energy margin alone every wind and solar went
    // by minute 24 (energy 3,250 vs the live AIR's 5,100) and converter metal fell with it
    // (102 vs 232 M/s at 30). On the pad, T1 energy output is retired only up to
    // EcoPadReclaimEnergyShare of the reactors' energy (frames past the reclaim progress
    // count by their progress), so energy income keeps rising while the metal comes back.
    float PadReactorEnergy()
    {
        float e = AirEcoLayout::ReactorEnergy();
        const string side = Global::AISettings::Side;
        const string fusion = UnitHelpers::GetFusionNameForSide(side), advanced = UnitHelpers::GetAdvFusionNameForSide(side);
        for (uint i = 0; i < AirEconomy::owned.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(AirEconomy::owned[i]);
            if (u is null || u.circuitDef is null || u.GetBuildProgress() >= 1.0f
                || u.GetBuildProgress() < Global::RoleSettings::Air::EcoPadReclaimAtFusionProgress) continue;
            const string n = u.circuitDef.GetName();
            if (n == fusion || n == advanced) e += u.GetBuildProgress() * aiEconomyMgr.GetEnergyMake(u.circuitDef);
        }
        return e;
    }
    bool PadEnergyRoom(float output)
    {
        if (!AirEcoLayout::PadActive() || output <= 0.0f) return true;
        const float retired = float(aiTerrainMgr.GetLayoutInt("air.halfpad.reclaimedE", 0));
        return retired + output <= Global::RoleSettings::Air::EcoPadReclaimEnergyShare * PadReactorEnergy();
    }
    int Concurrent()
    {
        const int base = AirThinHome::ReclaimConcurrent();
        return AirEcoLayout::PadActive() ? AiMax(base, Global::RoleSettings::Air::EcoPadReclaimConcurrent) : base;
    }
    // Half pad: a T1 converter goes only once standing advanced converters already
    // convert what it did (metal income never dips): advanced draw >= retired T1 draw.
    bool T1ConverterReplaced(const CCircuitDef@ t1)
    {
        if (!AirEcoLayout::PadActive() || t1 is null) return true;
        CCircuitDef@ adv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));
        if (adv is null) return false;
        const float t1Use = AiMax(1.0f, aiEconomyMgr.GetEnergyUse(t1));
        const int retired = aiTerrainMgr.GetLayoutInt("air.halfpad.t1convRetired", 0);
        return float(adv.count) * aiEconomyMgr.GetEnergyUse(adv) >= float(retired + 1) * t1Use;
    }
    float Output(CCircuitUnit@ unit) {
        const string name=unit.circuitDef.GetName();
        const string side=UnitHelpers::GetSideForUnitName(name);
        if(name==UnitHelpers::GetWindNameForSide(side))
            return AiMax(0.0f,AiMin(25.0f,(ai.GetWindMin()+ai.GetWindMax())*0.5f));
        if(AirThinHome::IsT1Converter(unit.circuitDef)) return 0.0f; // a converter makes no energy; retiring it frees its draw
        return aiEconomyMgr.GetEnergyMake(unit.circuitDef);
    }
    // Owner 2026-12-16 (Rock Jungle, AI 8): from 21 to 23 min the energy bank sat full
    // (~13.2k of 13.6k) while converters ate the surplus, so pull ran at income (3,840 vs
    // 3,777 E/s) and every wind and solar failed the margin test; no T1 energy was reclaimed
    // from 20:49 to 33:29. Converters only run on surplus and throttle when energy falls,
    // so while the bank floats their draw is not counted against a retirement.
    // O(1): two def counts.
    float ReclaimPull()
    {
        const float pull = aiEconomyMgr.energy.pull;
        if (!Global::RoleSettings::Air::ReclaimIgnoresConverterDraw || aiEconomyMgr.energy.storage <= 0.0f
            || AirEconomy::bankE < aiEconomyMgr.energy.storage * Global::RoleSettings::Air::FloatingEnergyFraction) return pull;
        const string side = Global::AISettings::Side;
        CCircuitDef@ t1 = ai.GetCircuitDef(UnitHelpers::GetEnergyConverterNameForSide(side));
        CCircuitDef@ adv = ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(side));
        float draw = 0.0f;
        if (t1 !is null) draw += float(t1.count) * aiEconomyMgr.GetEnergyUse(t1);
        if (adv !is null) draw += float(adv.count) * aiEconomyMgr.GetEnergyUse(adv);
        return AiMax(0.0f, pull - draw);
    }
    bool CandidateFits(CCircuitUnit@ unit, float pendingOutput, float pendingRefund) {
        // A T1 converter makes no energy and frees its draw when retired, so the energy
        // margin never applies (Glitters 2026-11-13: pull ran at income and every T1
        // converter failed the margin test); only the refund must fit the metal storage.
        if (AirThinHome::IsT1Converter(unit.circuitDef))
            return aiEconomyMgr.metal.storage - aiEconomyMgr.metal.current >= pendingRefund + unit.circuitDef.costM;
        return AirMath::EnergyRetirementFits(AirEconomy::energy,ReclaimPull(),
            Output(unit),pendingOutput,AirThinHome::ReclaimMargin(),
            aiEconomyMgr.metal.current,aiEconomyMgr.metal.storage,unit.circuitDef.costM,pendingRefund);
    }
    IUnitTask@ MakeTask(CCircuitUnit@ worker)
    {
        Tick();
        // Reuse one owned-ID snapshot; O(3N + J) for fixed three energy types,
        // J bounded cleanup jobs. Reserve output and refunds before another order.
        if (worker is null || worker.circuitDef is null || !worker.circuitDef.IsMobile() || !Allowed()
            || jobs.length() >= uint(Concurrent())) return null;
        // Half pad: the T1 constructors reclaim; T2 constructors build the pad's reactors.
        if (AirEcoLayout::PadActive() && UnitHelpers::GetConstructorTier(worker.circuitDef) >= 2) return null;
        float pendingOutput=0.0f,pendingRefund=0.0f;
        for(uint j=0;j<jobs.length();++j) {
            if (jobs[j] is null) continue;
            CCircuitUnit@ target=ai.GetTeamUnit(jobs[j].target);
            if(target !is null && target.circuitDef !is null) {pendingOutput+=Output(target);pendingRefund+=target.circuitDef.costM;}
        }
        const string side = Global::AISettings::Side;
        array<string> names = {UnitHelpers::GetWindNameForSide(side), UnitHelpers::GetSolarNameForSide(side), UnitHelpers::GetAdvSolarNameForSide(side)};
        // AirThinHome (owner 2026-11-13): T1 converters go last, while the bank can run their replacements
        if (AirThinHome::T1ConvertersRetired() && AirThinHome::replaceCredit >= Global::RoleSettings::Air::ConverterDraw
            && AirEconomy::bankE >= aiEconomyMgr.energy.storage * Global::RoleSettings::Air::ThinHomeConverterReclaimBank)
            names.insertLast(UnitHelpers::GetEnergyConverterNameForSide(side));
        // Owner 2026-11-24 (space for the eco blocks): past the first reactor every T1
        // converter is reclaimed too, not only those an advanced converter has replaced.
        // A converter makes no energy, so only the metal-storage refund test applies.
        const bool siteOnlyConverters = false;
        if (Global::RoleSettings::Air::ReclaimT1ConvertersAfterFusion && names.length() == 3)
            names.insertLast(UnitHelpers::GetEnergyConverterNameForSide(side));
        const bool creditedConverters = names.length() == 4 && AirThinHome::T1ConvertersRetired()
            && AirThinHome::replaceCredit >= Global::RoleSettings::Air::ConverterDraw;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        // Two passes while an eco-block site is clearing: its structures first, any tier.
        for (uint pass = AirEcoLayout::SiteClearing() ? 0 : 1; pass < 2; ++pass)
        for (uint tier = 0; tier < names.length(); ++tier) {

            CCircuitUnit@ best = null;
            float distance = Global::RoleSettings::Air::ReclaimEnergyRadius * Global::RoleSettings::Air::ReclaimEnergyRadius;
            for (uint i = 0; i < ids.length(); ++i) {
                CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
                if (u is null || u.circuitDef is null || u.GetBuildProgress() < 1.0f || u.circuitDef.GetName() != names[tier]) continue;
                if (tier == 3 && !T1ConverterReplaced(u.circuitDef)) continue;
                if (tier < 3 && !PadEnergyRoom(Output(u))) continue;
                bool pending = false;
                for (uint j = 0; j < jobs.length(); ++j) if (jobs[j] !is null && jobs[j].target == u.id) pending = true;
                if (pending || !CandidateFits(u,pendingOutput,pendingRefund) || !AirHome::EconomySite(u.GetPos(ai.frame))
                    || !aiTerrainMgr.CanReachAt(worker, u.GetPos(ai.frame), worker.circuitDef.GetBuildDistance())) continue;
                const bool first = AirEcoLayout::ReclaimFirst(u.GetPos(ai.frame));
                if ((tier == 3 && siteOnlyConverters && !first) || (pass == 0 && !first)) continue;
                // Site structures rank ahead of every other one of their tier (distance / 100).
                const float sq = MapHelpers::SqDist(worker.GetPos(ai.frame), u.GetPos(ai.frame)) * (first ? 0.0001f : 1.0f);
                if (sq < distance) { @best = u; distance = sq; }
            }
            if (best is null || ai.GetTeamUnit(best.id) is null || best.circuitDef is null) continue;
            IUnitTask@ task = aiBuilderMgr.Enqueue(TaskB::Reclaim(Task::Priority::NORMAL, best, 120 * SECOND));
            if (task is null) continue;
            Job job; job.target = best.id; @job.task = task;
            for (uint c = 0; c < AirLayout::windClusters.length(); ++c) {
                if (AirLayout::windClusters[c] is null) continue;
                for (uint s = 0; s < AirLayout::windClusters[c].slots.length(); ++s) {
                    CCircuitUnit@ occupant = aiTerrainMgr.GetReservationUnit(AirLayout::windClusters[c].slots[s]);
                    if (occupant !is null && occupant.id == best.id) job.slot = AirLayout::windClusters[c].slots[s];
                }
            }
            jobs.insertLast(job);
            if (tier == 3 && creditedConverters) AirThinHome::replaceCredit -= Global::RoleSettings::Air::ConverterDraw;
            if (tier == 3 && AirEcoLayout::PadActive())
                aiTerrainMgr.SetLayoutInt("air.halfpad.t1convRetired", aiTerrainMgr.GetLayoutInt("air.halfpad.t1convRetired", 0) + 1);
            if (tier < 3 && AirEcoLayout::PadActive())
                aiTerrainMgr.SetLayoutInt("air.halfpad.reclaimedE", aiTerrainMgr.GetLayoutInt("air.halfpad.reclaimedE", 0) + int(Output(best) + 0.5f));
            Lifecycle::Retire(best, tier == 3 ? "AIR T1 converter retired past the first fusion (thin home)" : "AIR low-tier energy replaced by completed reactor");
            if (!AirEconomy::HasReactor() && !PadEarly()) Invariants::Violation("INV-110", "AIR", "low-tier energy reclaim without completed reactor");
            GenericHelpers::LogUtil("[AIR][Reclaim] " + names[tier] + " id=" + best.id + " worker=" + worker.id, 1);
            return task;
        }
        return null;
    }
}
