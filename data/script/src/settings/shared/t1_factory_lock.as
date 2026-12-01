// T1 factory lock (owner 2026-12-01; systems/production/t1_factory_lock.as).
namespace Global {
namespace T1FactoryLock {
        // Once any T2 factory of this AI (bot lab, vehicle plant, aircraft plant, shipyard) has stood
        // finished for AfterT2Seconds, its T1 bot labs and T1 vehicle plants build only constructors,
        // Air Emergency defence units and rez bots, and only when existing code asks for them. A hard
        // override of every other production (rare units, response.json counters, waves, scouts ...).
        // Not locked: a lab Spam pumps on a lane, the edge lane lab and RezReplenish's rez lab.
        bool Enabled = true;
        int AfterT2Seconds = 120;
        // [T1Lock] stat line: blocked orders and what the locked labs built, every LogSeconds.
        int LogSeconds = 60;
}
}
