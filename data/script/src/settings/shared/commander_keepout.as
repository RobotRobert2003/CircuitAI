// Commander keep-out (2026-12-20, early-push analysis; test, off by default).
// In the Hades Ponds and Stronghold games of 2026-12-19, 60-67% of the army metal we lost by 12:00 died
// within 400 elmos of a human commander (D-gun 250, laser 300, his towers and escort beside him) at 3-4
// metal lost per metal killed; from 700 elmos out we traded even or better. A test that ordered army units
// out of 700 elmos of a living commander cut army losses by 36-48% in 6 arena games at the same enemy
// losses. systems/combat/commander_keepout.as.
namespace Global {
namespace CommanderKeepOut {
        bool Enabled = false;
        float Radius = 700.0f;              // an army unit this close to a living enemy commander walks back out
        float ExitMargin = 80.0f;           // ... to Radius + this, straight away from him
        // Stronghold arenas 2026-12-20: units parked on the bubble's edge were shelled by the fort's towers
        // (Agitator, Twin Guard, Warden, Beamer made 61% of the kills 400-700 from the commander). With this
        // on, the way out is lengthened in ExitStep steps, up to ExitMaxExtra, until it is outside the reach
        // of every known enemy ground-firing tower near the commander.
        bool ExitClearsTowers = false;
        float ExitStep = 150.0f;
        float ExitMaxExtra = 1200.0f;
        float TowerScan = 2200.0f;          // towers this close to a bubble are considered
        int MemorySeconds = 8;              // a commander that left sight keeps its bubble this long where last seen
        // Defending comes first: no bubble round a commander inside our start box, this close to an allied
        // start, or this close to our own commander.
        bool StartBoxExempt = true;
        float BaseRadius = 1300.0f;
        float OwnCommanderRadius = 1000.0f;
        int LogSeconds = 60;
}
}
