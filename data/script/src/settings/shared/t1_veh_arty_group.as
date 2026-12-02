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
        string ScreenLegion = "leghades";   // Alaris (Fast Assault Tank); "leghelios" = Helios (Skirmisher Tank)
        int GatherSeconds = 180;
        int CheckSeconds = 5;
        float RallyOffset = 250.0f;
}
}
