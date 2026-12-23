// Site priority (owner, 2026-12-18): for TECH, after 2 gantries stand and the metal income holds
// 600/s (10 s minimum), the lolcannon site clearing takes priority over future gantry sites until
// a lolcannon stands; the same for the second LRPC block.
#include "../../define.as"
#include "../../global.as"
#include "../../helpers/common/generic_helpers.as"
#include "../../helpers/units/unit_helpers.as"

/******************************************************************************

SITE PRIORITY

Played (Hellas Basin 12-17, TECH AI 8): its only clearable lolcannon sites lay on
the ground of its second Experimental Gantry, planned at 0:30 and ordered at
22:13; the clearing lease (ReserveClearingZone) was refused for our own layout
zone ("existing plans kept") and no lolcannon went up in two hours.

The gate (IsOn, per beneficiary: LOL the lolcannon program until our first
lolcannon stands, LRPC the LRPC block program while block 2 is placed, until it
stands) holds while Global::SitePriority::Enabled, we are TECH, MinGantries of
our own gantries stand finished (counted every 5 s over Factory::factoryList)
and Economy::GetMinMetalIncomeLast10s() >= MinMetalIncome.

While it holds, LolCannon::PickClear / LrpcBlock::PickClear may yield (Yield)
the ground of our gantry clusters that have not started
(TechFactories::Unstarted: no gantry frame or live order, no turret ordered or
framed) where it overlaps the candidate site: TechFactories::ReleaseClusterGround
frees their slot, turret group, exit lane and envelope and leaves them held plans
with no ground, so PlanAhead places them elsewhere. Started clusters, standing
gantries and other AIs' plans are never touched. At most MaxYieldsPerSearch per
search and MaxYieldsPerProgram per beneficiary.

Each yielded ground goes on the keep-out list (at most KeepOutMax rectangles):
TechFactories::Plan steps a gantry candidate around it (KeptOut), so the plan
does not return before the clearing lease takes the ground. The list empties for
a beneficiary that stands, and KeepOutLingerSeconds after its gate went off.

Log [SitePriority]: on / off (with why), every yield, the keep-out list emptied.

Cost: Tick O(1) a second plus O(factories) every 5 s; Yield O(clusters) per
candidate, only in PickClear (no free site); KeptOut O(KeepOutMax) per gantry
candidate in Plan. No per-frame or per-unit work.

******************************************************************************/
namespace SitePriority {
    const int LOL = 0, LRPC = 1;
    const array<string> NAMES = { "lolcannon", "LRPC block 2" };

    void Log(const string &in s) { GenericHelpers::LogUtil("[SitePriority] " + s, 1); }
    string At(const AIFloat3 &in p) { return "(" + int(p.x) + ", " + int(p.z) + ")"; }

    bool Tech() { return Global::AISettings::Role == AiRole::TECH; }

    // ---------------------------------------------------------------- the gate

    int gantries = 0, nextCount = 0;
    // Our own finished gantries, counted at most every 5 s over the factory list (O(factories)).
    // A gantry that dies leaves the list at once (AiUnitRemoved): the next count drops.
    int Gantries()
    {
        if (ai.frame < nextCount) return gantries;
        nextCount = ai.frame + 5 * SECOND;
        int n = 0;
        for (uint i = 0; i < Factory::factoryList.length(); ++i) {
            CCircuitUnit@ f = Factory::factoryList[i];
            if (!ai.IsOwnedUnit(f) || f.circuitDef is null || f.GetBuildProgress() < 1.0f) continue;
            if (UnitHelpers::IsGantryLab(f.circuitDef.GetName())) ++n;
        }
        gantries = n;
        return n;
    }

    // The beneficiary stands (its priority is over for good)
    bool Done(int who)
    {
        if (who == LOL) return LolCannon::Built() >= 1;
        return LrpcBlock::blocksDone >= 2;
    }
    // The beneficiary is the one this rule speaks for now (LRPC: block 2 is the next block)
    bool Wanted(int who)
    {
        if (who == LOL) return Global::SitePriority::Lolcannon && LolCannon::Enabled() && LolCannon::RoleMay();
        return Global::SitePriority::LrpcSecond && LrpcBlock::On() && LrpcBlock::blocksDone == 1;
    }
    // "" when the gate holds for who, else why not. O(1) (the gantry count is cached).
    string Why(int who)
    {
        if (!Global::SitePriority::Enabled) return "disabled";
        if (!Tech()) return "not TECH";
        if (!Wanted(who)) return "not wanted";
        if (Done(who)) return NAMES[who] + " stands";
        const int g = Gantries();
        if (g < Global::SitePriority::MinGantries) return g + "/" + Global::SitePriority::MinGantries + " gantries stand";
        const float m = Economy::GetMinMetalIncomeLast10s();
        if (!Economy::IncomeWindowReady() || m < Global::SitePriority::MinMetalIncome)
            return "metal 10 s min " + int(m) + " < " + int(Global::SitePriority::MinMetalIncome);
        return "";
    }
    bool IsOn(int who) { return Why(who).length() == 0; }

    // ---------------------------------------------------------------- the keep-out list

    array<AIFloat3> koLo, koHi;
    array<int> koWho;
    array<bool> wasOn = { false, false };
    array<int> offSince = { -1, -1 };    // the frame the gate last went off, -1 while on / never on
    array<int> yields = { 0, 0 };        // per beneficiary, until it stands
    int searchYields = 0;

    void AddKeepOut(const AIFloat3 &in lo, const AIFloat3 &in hi, int who)
    {
        const int cap = AiMax(1, Global::SitePriority::KeepOutMax);
        while (int(koLo.length()) >= cap) { koLo.removeAt(0); koHi.removeAt(0); koWho.removeAt(0); }
        koLo.insertLast(lo); koHi.insertLast(hi); koWho.insertLast(who);
    }
    void DropKeepOut(int who, const string &in why)
    {
        int n = 0;
        for (int i = int(koLo.length()) - 1; i >= 0; --i) {
            if (koWho[i] != who) continue;
            koLo.removeAt(i); koHi.removeAt(i); koWho.removeAt(i);
            ++n;
        }
        if (n > 0) Log("keep-out list for " + NAMES[who] + " emptied (" + n + " rectangle(s)): " + why);
    }
    // A gantry candidate whose ground (centre c, half sizes hx / hz) overlaps a yielded site. O(KeepOutMax).
    bool KeptOut(const AIFloat3 &in c, float hx, float hz)
    {
        for (uint i = 0; i < koLo.length(); ++i)
            if (c.x + hx > koLo[i].x && c.x - hx < koHi[i].x && c.z + hz > koLo[i].z && c.z - hz < koHi[i].z) return true;
        return false;
    }

    // Economy AiUpdateEconomy, once a second (manager/economy.as): the on / off lines and the keep-out lifetime
    int nextTick = 0;
    void Tick()
    {
        if (!Global::SitePriority::Enabled || !Tech() || ai.frame < nextTick) return;
        nextTick = ai.frame + SECOND;
        for (int who = LOL; who <= LRPC; ++who) {
            const string why = Why(who);
            const bool on = why.length() == 0;
            if (on && !wasOn[who])
                Log("on: " + Gantries() + " gantries stand, metal 10 s min " + int(Economy::GetMinMetalIncomeLast10s()) + " >= "
                    + int(Global::SitePriority::MinMetalIncome) + "; " + NAMES[who] + " outranks future gantry sites");
            else if (!on && wasOn[who]) Log("off for " + NAMES[who] + ": " + why);
            if (on) offSince[who] = -1;
            else if (wasOn[who]) offSince[who] = ai.frame;
            wasOn[who] = on;
            if (Done(who)) DropKeepOut(who, NAMES[who] + " stands");
            else if (!on && offSince[who] >= 0 && ai.frame - offSince[who] >= Global::SitePriority::KeepOutLingerSeconds * SECOND)
                DropKeepOut(who, "the gate is off " + Global::SitePriority::KeepOutLingerSeconds + " s (" + why + ")");
        }
    }

    // ---------------------------------------------------------------- the yield

    // A site search begins (LolCannon::PickClear, LrpcBlock::PickClear)
    void NewSearch() { searchYields = 0; }

    // The candidate site (centre c, half sizes hx / hz) for who was refused for reserved ground: with the gate on,
    // our unstarted gantry clusters whose ground overlaps it give it up (TechFactories::ReleaseClusterGround), up to
    // MaxYieldsPerSearch this search and MaxYieldsPerProgram for who. Returns how many yielded (0: none, the
    // candidate stays refused). Called with no task dispatch between the release and the caller's re-test. O(clusters).
    int Yield(int who, const AIFloat3 &in c, float hx, float hz)
    {
        if (!IsOn(who)) return 0;
        int n = 0;
        // why nothing yielded (logged once per search): our clusters overlapping the site and why each stays
        string stays = "";
        int overl = 0;
        for (uint i = 0; i < TechFactories::clusters.length(); ++i) {
            if (searchYields >= Global::SitePriority::MaxYieldsPerSearch || yields[who] >= Global::SitePriority::MaxYieldsPerProgram) break;
            TechFactories::Cluster@ k = TechFactories::clusters[i];
            if (k is null || k.labRes < 0) continue;
            AIFloat3 lo, hi;
            TechFactories::ClusterGround(k, lo, hi);
            if (c.x + hx <= lo.x || c.x - hx >= hi.x || c.z + hz <= lo.z || c.z - hz >= hi.z) continue;
            ++overl;
            if (!TechFactories::Unstarted(k)) {
                if (overl <= 3) stays += " " + k.defName + " slot=" + k.labRes + " at " + At(k.pos) + " (tier " + k.tier
                    + (k.built || k.labSeen ? ", standing" : (k.started ? ", started" : (k.ahead ? ", held, not unstarted" : ", planned, not unstarted"))) + ")";
                continue;
            }
            const AIFloat3 at = k.pos;
            const int slot = k.labRes;
            const string def = k.defName;
            TechFactories::ReleaseClusterGround(k, "site priority: yield unstarted");
            AddKeepOut(lo, hi, who);
            ++searchYields; ++yields[who]; ++n;
            Log("yield " + def + " cluster slot=" + slot + " at " + At(at) + " for " + NAMES[who] + " site " + At(c) + " ("
                + yields[who] + "/" + Global::SitePriority::MaxYieldsPerProgram + " for it)");
        }
        if (lastNoYield != ai.frame) { lastNoYield = ai.frame; noYieldLogs = 0; }
        if (n == 0 && searchYields == 0 && noYieldLogs++ < 3) {
            Log("no gantry plan of ours yields for " + NAMES[who] + " site " + At(c) + ": " + overl + " of our "
                + TechFactories::clusters.length() + " factory clusters overlap it" + (stays.length() > 0 ? ":" + stays : "")
                + (yields[who] >= Global::SitePriority::MaxYieldsPerProgram ? " (yield cap reached)" : ""));
        }
        return n;
    }
    int lastNoYield = -1, noYieldLogs = 0;   // the no-yield line: at most 3 sites per search
}  // namespace SitePriority
