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
        // Owner 2026-12-18: T1 constructors hogged the metal meant for T2 units and porc. While the lock
        // holds, the T1 bot labs and vehicle plants (locked or not: spam, edge lane and rez labs too) make
        // only FRONT's commander-group T1 constructor replacement plus T1Constructors more T1 constructors,
        // whoever asks. A recruit that dies unbuilt gives its place back. The budget is per lock: when every
        // T2 factory has fallen the lock and the limit lift; a T2 factory that stands again starts a new one.
        bool CapT1Constructors = true;
        int T1Constructors = 5;
        // Owner 2026-12-18 17:37: "When metal reaches 90% of total, this blockage is released and the normal
        // routine can take over (for build power, etc)": while the metal bank is at or above this share of
        // storage the cap does not apply and the T1 constructors made then are not charged to the budget.
        float CapReleaseMetalShare = 0.9f;
}
}
