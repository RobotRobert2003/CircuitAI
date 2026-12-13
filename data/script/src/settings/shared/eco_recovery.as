// Economy recovery after a base wipe (owner 2026-12-10; systems/construction/eco_recovery.as).
// Every part has its own switch so headless tests can measure each one against the baseline.
// On for TECH T1 wipes only (owner 2026-12-10): the headless suite showed TECH T1 back to full
// output in ~255 s vs 480-800 s; FRONT/AIR T1 and T2 wipes showed no clear gain yet.
namespace Global {
namespace EcoRecovery {
        bool Enabled = true;
        bool TechOnly = true;              // only the TECH role runs it
        int MaxTier = 1;                   // only while no factory above this tier stands (T1 wipes)
        // The lost factory comes back at its old site once the ground there is clear of enemies
        // (the defensive groups swept it), by up to FactoryCrew builders, after the mex spots.
        bool Rebuild = true;
        // T2 losses (advanced mexes, fusions, advanced converters) are rebuilt as T2 only while
        // T2 can be afforded (a T2 constructor stands and metal income >= ResetT2MetalIncome or
        // the bank >= ResetT2Bank); otherwise as T1 (mex, wind/solar, T1 converter).
        bool Reset = true;
        // Lost mex spots are retaken first (before the factory, energy and converters).
        bool Mex = true;
        // Lost energy and converters are rebuilt by the recovery crew (off: left to the role's own program).
        bool Eco = true;
        // Rez bots resurrect the lost buildings' wrecks first. With none of our own an ally is
        // asked for RezAsk of its rez bots ("barbrez|rec"); none within RezWaitSeconds: a T1 bot
        // lab of ours makes them, and with no T1 bot lab a builder adds one when the wrecks are
        // worth at least RezOwnLabMinMetal.
        bool Rez = true;
        // Cratered sites are handed to the native terrain restore before they are rebuilt.
        // Off: with it off all three T1 scenarios recovered fastest (headless 2026-12-10).
        bool Restore = false;

        float BaseRadius = 2500.0f;        // losses this close to the start count
        int TriggerLosses = 5;             // eco structures lost within TriggerSeconds start a recovery
        int TriggerSeconds = 60;           // (a lost factory whose tier has no other one starts it too)
        float SiteClearThreat = 8.0f;      // surface threat at a site at or below this: the sweep is done there
        int EpisodeMaxSeconds = 900;       // a recovery ends after this at the latest
        float CrewRadius = 4000.0f;        // builders this close to the start may be taken
        int Crew = 6;                      // builders on recovery sites at once
        bool Recruit = true;               // builders on long tasks are pulled into the crew every 5 s
        int RecruitTries = 40;             // units looked at per pull
        int FactoryCrew = 2;               // of them on the factory
        int SiteTaskSeconds = 120;         // a site order not finished by then is retried elsewhere
        int SiteMaxTries = 3;              // then the site is given up
        float ResetT2MetalIncome = 25.0f;
        float ResetT2Bank = 800.0f;
        int RezWant = 2;                   // rez bots wanted on the wrecks
        int RezAsk = 2;                    // asked from allies at once
        int RezWaitSeconds = 40;           // then our own lab makes them
        float RezMinMetal = 300.0f;        // wrecks worth less: no rez bots are sought
        float RezOwnLabMinMetal = 1200.0f; // a T1 bot lab only for rez bots above this
        float RezSearchRadius = 2500.0f;   // a rez bot takes the nearest resurrectable wreck this close to it
        int RezHoldSeconds = 40;           // a site a rez bot is raising is left to it this long
        float RestoreDamage = 8.0f;        // elmos off the start height before a site is restored
        float RestoreRadius = 96.0f;
        float DoneRadius = 160.0f;         // a factory of the lost def this close: the factory site is back
        float SiteRadius = 40.0f;          // any other structure of the site's kind this close: back
        float ConvEnergyShare = 0.75f;     // converters are rebuilt once energy income is back to this share
        float EnergyDoneShare = 1.1f;      // energy sites are left once energy income is back to this share
        bool MexDirect = true;             // a lost spot marked closed with no order anywhere is built direct
        int MexNativeSeconds = 20;         // a mex spot the native economy has queued is left to it this long
        bool ClearWrecks = true;           // a site whose order dies at once (a wreck on it) is reclaimed first
        int BlockedSeconds = 10;           // an order dead this soon: the site is blocked
        int BlockedBackoffSeconds = 20;    // a blocked site is not ordered again this soon (unless its wreck can be reclaimed)
        int WreckRetrySeconds = 30;        // one reclaim per site this often
        float WreckRadius = 16.0f;         // the area reclaim stays on the wreck (it lies at the lost structure's centre)
        // While metal starves, the wrecks of cheap lost structures are reclaimed for their metal first.
        bool Salvage = true;
        float SalvageShare = 0.35f;        // metal income under this share of the pre-loss income ...
        float SalvageBank = 400.0f;        // ... and less than this banked
        float SalvageMinCost = 150.0f;     // cheaper wrecks (mexes, winds, T1 converters) are not worth a trip
        float SalvageMaxCost = 600.0f;     // dearer wrecks (fusions, AFUS, T2 converters) are left for rez bots
        int SalvageCrew = 2;               // builders reclaiming at once
        float FactoryCheapCost = 1000.0f;  // plants up to this cost are rebuilt at once
        float FactoryIncomeShare = 0.3f;   // dearer ones once metal income is back to this share (or half banked)
}
}
