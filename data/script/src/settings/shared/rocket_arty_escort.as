// T2 artillery escort battle groups (owner 2026-12-05/06; systems/production/rocket_arty_escort.as).
namespace Global {
namespace RocketArtyEscort {
        bool Enabled = true;
        // behaviour.json "squad_formations" template; no template, no escort
        string Template = "t2_rocket_escort";
        // living unescorted launchers of one kind (vehicle: Ambassador/Negotiator/Boreas/Tremor; bot: Arbiter/Thanatos),
        // in no battle squad, within ClusterRadius of each other, before their T2 plant/lab builds an escort
        int ArtyCount = 3;
        // escorts per launcher in the cluster (Bull / Tiger / Prometheus / Sumo / Phalanx); a Tremor counts TremorEscorts
        int EscortsPerLauncher = 1;
        int TremorEscorts = 2;
        // at most this many escorts per group (the flak, radar and jammer come on top)
        int MaxEscorts = 12;
        // flak, radar and jammer each, from the same plant/lab (SquadUtility::KindsFor); 0 = none
        int SupportEach = 1;
        // owner named no support for Legion vehicles (Boreas + Prometheus); true adds Charon/Pheme/Cicero as for the others
        bool LegionVehicleSupport = true;
        // the escorted launchers: those within ClusterRadius of the launcher with the most such neighbours
        float ClusterRadius = 1500.0f;
        // gathering: GatherSeconds + GatherPerUnitSeconds per queued unit, at most GatherMaxSeconds
        int GatherSeconds = 120;
        int GatherPerUnitSeconds = 15;
        int GatherMaxSeconds = 330;
        int CheckSeconds = 5;
        float RallyOffset = 250.0f;
}
}
