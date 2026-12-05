// Heavy rocket artillery escort (owner 2026-12-05; systems/production/rocket_arty_escort.as).
namespace Global {
namespace RocketArtyEscort {
        bool Enabled = true;
        // behaviour.json "squad_formations" template; no template, no escort
        string Template = "t2_rocket_escort";
        // living unescorted Ambassador/Negotiator/Boreas (in no battle squad) before a T2 vehicle plant builds an escort
        int ArtyCount = 3;
        // the plant then builds TankCount Bull (Armada) / Tiger (Cortex) / Prometheus (Legion)
        int TankCount = 3;
        // the escorted launchers: those within ClusterRadius of the launcher with the most such neighbours
        float ClusterRadius = 1500.0f;
        int GatherSeconds = 150;
        int CheckSeconds = 5;
        float RallyOffset = 250.0f;
}
}
