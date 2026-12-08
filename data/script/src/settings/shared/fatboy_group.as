// Fatboy battle group (owner 2026-12-07; systems/production/fatboy_group.as).
namespace Global {
namespace FatboyGroup {
        bool Enabled = true;
        // behaviour.json "squad_formations" template; no template, no group
        string Template = "t2_fatboy";
        // free Fatboys (armfboy) of this AI within ClusterRadius of each other before an Armada T2 bot lab starts a group
        int FatboyCount = 2;
        float ClusterRadius = 1500.0f;
        // at most this many Fatboys of the cluster join one group
        int FatboyMax = 6;
        // the lab then builds: Sharpshooter (armsnipe), Compass radar bot (armmark), Smuggler jammer bot (armaser),
        // Archangel flak bot (armaak) (names checked against language/en/units.json and armalab buildoptions 2026-12-07)
        int SniperCount = 4;
        int RadarCount = 1;
        int JammerCount = 2;
        int FlakCount = 2;
        // gathering: GatherSeconds + GatherPerUnitSeconds per queued unit, at most GatherMaxSeconds
        int GatherSeconds = 90;
        int GatherPerUnitSeconds = 20;
        int GatherMaxSeconds = 330;
        int CheckSeconds = 5;
        float RallyOffset = 250.0f;
}
}
