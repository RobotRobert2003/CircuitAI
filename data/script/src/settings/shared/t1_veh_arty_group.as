// T1 vehicle artillery group (owner 2026-12-02; systems/production/t1_veh_arty_group.as).
namespace Global {
namespace T1VehArtyGroup {
        bool Enabled = true;
        // behaviour.json "squad_formations" template; no template, no group
        string Template = "t1_vehicle_artillery";
        // free Shellshocker/Wolverine/Barrage/Lance standing before a T1 vehicle plant starts a group
        int ArtyCount = 5;
        // the plant then builds ScreenCount Blitz/Incisor/ScreenLegion and AACount Whistler/Lasher/Lance
        int ScreenCount = 5;
        int AACount = 1;
        string ScreenLegion = "leghelios";   // Helios (owner 12-02); "leghades" = Alaris
        // owner 2026-12-18: once all ScreenCount + AACount recruits have joined, the same plant builds a second
        // wave for that group - Wave2Tanks medium tanks, Stout/Brute/Decurion (armstump/corraid/leggat), and
        // Wave2AA more Whistler/Lasher/Lance - which join it wherever it is (launched or not)
        int Wave2Tanks = 3;
        int Wave2AA = 1;
        // recruits owed after launch (a deadline launch's missing screen/AA, the second wave) join for this long
        int LateSeconds = 300;
        int GatherSeconds = 180;
        int CheckSeconds = 5;
        float RallyOffset = 250.0f;
}
}
