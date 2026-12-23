#include "../../global.as"
#include "../../helpers/units/unit_helpers.as"
#include "../../helpers/common/generic_helpers.as"
#include "roster.as"
#include "sea_tech.as"
#include "donation.as"
#include "sea_assist.as"
#include "builder_recovery.as"
#include "geo_release.as"
#include "commander_energy.as"
#include "pinpointer_pool.as"
#include "ally_clear.as"
#include "ally_paths.as"
#include "nuke_recon.as"
#include "lolcannon_recon.as"
#include "../combat/front_radar.as"
#include "../combat/anti_spam.as"
#include "../combat/air_emergency_defense.as"
#include "../combat/defensive_groups.as"
#include "../combat/heavy_air_escort.as"
#include "../world/coverage_lanes.as"
#include "../production/rez_replenish.as"
#include "../construction/eco_recovery.as"
#include "engineering_lanes.as"
#include "catalyst_trade.as"
#include "../combat/mobile_antinuke.as"
#include "../construction/silo_antinukes.as"
#include "air_artillery.as"   // owner 2026-12-01: AIR air constructors build a FRONT's high-ground artillery
#include "../air/air_anti_aa_artillery.as"   // owner 2026-12-16: AIR's own guns against enemy anti-air near home
#include "air_build_request.as"   // owner 2026-12-02: the FRONT side, shared by every FRONT artillery placement

namespace Team {
    // Return true if the def represents a T2 constructor (land or air)
    bool IsT2Constructor(const CCircuitDef @d) {
        if (d is null) return false;
        // Tier via helper (bots/vehicles)
        int tier = UnitHelpers::GetConstructorTier(d);
        if (tier == 2) return true;
        // Air constructors: infer T2 by explicit names
        const string n = d.GetName();
        // T2 air constructors (BAR): armaca/coraca/legaca
        if (UnitHelpers::IsAirConstructor(d)) {
            if (n == "armaca" || n == "coraca" || n == "legaca") return true;
        }
        return false;
    }

    // Shared experimental-role recovery, replacing spare-only orphan donations.
    void CheckOrphaned() { Recovery::Update(); SeaTech::Tick(); AirEmergencyDefense::Tick(); SiloAntiNukes::Tick(); HeavyAirEscort::Tick(); AirArtillery::Tick(); }

    // True when teamId is on our ally team (ai.GetTeamIds() lists our own ally team).
    bool IsAlly(int teamId) {
        array<Id>@ teams = ai.GetTeamIds();
        if (teams is null) return false;
        for (uint i = 0; i < teams.length(); ++i) {
            if (int(teams[i]) == teamId) return true;
        }
        return false;
    }

    // Called from Main::AiMessage for every message from an allied BARb: roster
    // lines first, then the constructor recovery request. CInitScript::SendMessage only
    // delivers within one ally team; the check below keeps that true even if two
    // ally teams' AIs run in the same process and the native filter ever changes.
    void HandleMessage(const string &in msg, int fromTeamId) {
        if (!IsAlly(fromTeamId)) {
            GenericHelpers::LogUtil("[Team] Ignored message from non-allied team " + fromTeamId + ": " + msg, 2);
            return;
        }
        if (HeavyLaneGroup::HandleMessage(msg, fromTeamId)) return;   // owner 2026-12-18: TECH heavy gift -> our lane group
        if (DefensiveGroups::Handle(msg, fromTeamId)) return;
        if (SeaTech::Handle(msg, fromTeamId)) return;
        if (NukeRecon::Handle(msg, fromTeamId)) return;
        if (SiloAntiNukes::Handle(msg, fromTeamId)) return;   // owner, 2026-11-18: allied antinuke interceptions
        if (LolCannonRecon::Handle(msg, fromTeamId)) return;
        if (FrontRadar::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-10-27: allied long-range radars
        if (AntiSpam::HandleMessage(msg, fromTeamId)) return;     // owner, 2026-10-27: allied anti-spam lanes and counts
        if (EdgeLanes::HandleMessage(msg, fromTeamId)) return;    // owner, 2026-11-01: an edge-lane FRONT judged dead
        if (ScoutRaid::HandleMessage(msg, fromTeamId)) return;    // owner, 2026-11-07: allied scout pile-up pins and rush calls
        if (AirEmergencyDefense::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-12: AIR base emergency -> nearest FRONTs
        if (HeavyAirEscort::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-30: T3 heavy under capital air attack -> AIR fighter escort
        if (AirArtillery::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-12-01: high-ground artillery by AIR air constructors
        if (CatalystTrade::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-13: Legion FRONT asks a Cortex FRONT for a T2 constructor
        if (MobileAntiNuke::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-24: FRONT without the lab asks for a mobile antinuke
        if (SquadUtility::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-29: T3 squad utility from an allied T2 lab
        if (AllyPaths::HandleMessage(msg, fromTeamId)) return;   // owner, 2026-11-27: allied T2 lab / gantry exit paths
        if (Roster::HandleMessage(msg, fromTeamId)) return;
        if (EngineeringLanes::Handle(msg, fromTeamId)) return;
        if (CoverageLanes::HandleMessage(msg, fromTeamId)) return;   // D-357: a FRONT ally's corridor claim
        if (CommanderEnergy::HandleMessage(msg, fromTeamId)) return;
        if (PinpointerPool::HandleMessage(msg, fromTeamId)) return;
        if (GeoRelease::HandleMessage(msg, fromTeamId)) return;
        if (AllyClear::HandleMessage(msg, fromTeamId)) return;
        if (Ferry::HandleMessage(msg, fromTeamId)) return;
        if (Donation::HandleMessage(msg, fromTeamId)) return;
        if (EcoRecovery::HandleMessage(msg, fromTeamId)) return;    // owner 2026-12-10: rez bots for an ally's wiped base
        if (RezReplenish::HandleMessage(msg, fromTeamId)) return;   // rez bot sharing (owner, 2026-10-26)
        if (SeaAssist::HandleMessage(msg, fromTeamId)) return;
        if (AllyClear::HandleMessage(msg, fromTeamId)) return;
        if (AmphibiousBeaches::HandleMessage(msg, fromTeamId)) return;
        Recovery::HandleMessage(msg, fromTeamId);
    }

}
