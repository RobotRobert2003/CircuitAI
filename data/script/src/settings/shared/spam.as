// Shared defaults; existing Global namespaces are retained for callers.
namespace Global {
namespace Spam {
        bool Enabled = true;
        // D-216: dedicated pressure uses mature, sustained income, while
        // ordinary early raiding stays role-owned. These defaults are tuning,
        // not a required fusion building or a universal PvP timing. A full
        // metal bank admits one pump at FloatMetalIncome (donations included),
        // but never bypasses the energy gate. See doc/spam-routes.md.
        float MinMetalIncome = 60.0f;
        float FloatMetalIncome = 30.0f;
        float MinMetalBank = 1000.0f;
        float LabMetalStep = 100.0f;
        int MaxLabs = 6;
        uint MinWorkers = 4;  // commander plus at least three workers before conversion
        // A start the land army cannot leave (Global::Map::LandLocked, from the
        // map config's start spots) never spams: the units would walk to the
        // shore and stand there. TECH on Tundra Continents was making Grunts
        // for nothing (D-052). True lets such a start spam anyway.
        bool AllowLandLocked = false;
        float MinEnergyIncome = 1500.0f;
        // ... and either falling under this fraction of its threshold deactivates
        float ReleaseFraction = 0.7f;
        // owner, 2026-10-25: the gate holds this long before spam turns on
        // (played: Mescaline TECH turned on at +65 from wind-turbine reclaim,
        // real income +40 to +50; its new lab made 6 units and stood idle)
        float ActivateHoldSeconds = 60.0f;
        // owner, 2026-10-25: while spam is paused, a TECH spam lab keeps making
        // its unit one at a time from a bank over PausedMinMetalBank; idle
        // PausedIdleRetireSeconds, it is retired and builders within
        // PausedReclaimRadius reclaim it (its cluster rebuilds it once spam is on)
        float PausedMinMetalBank = 1000.0f;
        float PausedIdleRetireSeconds = 180.0f;
        float PausedReclaimRadius = 2000.0f;
        // Destination lies this far past the focus along our line of approach
        float BehindEnemyDistance = 2500.0f;
        // Sideways offset between the lanes of different factories
        float LaneSpacing = 900.0f;
        // Within one factory's line: units are dealt lanes 0, +1, -1, +2, -2 ...
        // up to UnitLanes, offset UnitLaneSpacing apart, so the stream is a
        // band rather than a single file. EndSpread scales that offset at the
        // final waypoint - 0 converges every lane on the same endpoint, 1 keeps
        // full width; the run is aimed at one backline, so keep it small.
        int UnitLanes = 5;
        float UnitLaneSpacing = 160.0f;
        float EndSpread = 0.35f;
        // Waypoints stay this far from the map edge
        float MapMargin = 200.0f;
        // Rebuild every lane when the AI's combat focus moves further than
        // this. Small enough to follow a front that is actually shifting,
        // large enough that a squad shuffling in place does not re-issue
        // orders to every spam unit on the map.
        float FrontMoveThreshold = 1200.0f;
        // Rotate the focus to the next enemy start spot this often
        int RefocusMinutes = 6;
        // Which unit each T1 factory spams; factories not listed keep their role logic
        // Edge lanes (owner, 2026-10-17; systems/combat/edge_lanes.as): two FRONTs
        // each build one spam lab (2 construction turrets behind it, turrets
        // first) whose units run one side edge of the map: the edge at
        // EdgeFirstShare of the way from our starts to the enemy's, the same
        // edge at EdgeSecondShare, then the far corner on that side. Points
        // stay EdgeMargin inside the map and in the unit's movement area.
        bool EdgeLanesEnabled = false;
        float EdgeFirstShare = 0.33f;
        float EdgeSecondShare = 0.67f;
        float EdgeMargin = 200.0f;
        // owner, 2026-10-17: start once a T2 factory stands and 65 metal income held 10 s (owner 2026-11-16: 60)
        bool EdgeNeedsT2Factory = true;
        float EdgeMinMetalIncome = 60.0f;    // build and spam from this sustained income
        float EdgeMinEnergyIncome = 500.0f;  // ... and this (ReleaseFraction pauses it)
        bool EdgeVehicleLab = false;         // false: a T1 bot lab; true: a T1 vehicle plant
        int EdgeUnitLanes = 3;               // a narrow band along the edge
        float EdgeUnitLaneSpacing = 96.0f;
        // owner, 2026-11-01: when a lane's FRONT dies its lane goes to the next FRONT
        // nearest that edge (EdgeLanes::Succession), which builds the lab, its turrets
        // and the edge porc once it holds EdgeMinMetalIncome; then the third, and so on.
        // A FRONT counts as dead from EdgeDeadAfterMinutes on, latched, when either
        //   lost  its commander is gone, its 10 s minimum metal income has stayed
        //         under EdgeDeadMetalIncome for EdgeDeadHoldSeconds and it owns fewer
        //         than EdgeDeadMexes mexes (T1 + T2), or
        //   starved  it owns no mex and its income has stayed under
        //         EdgeStarvedMetalIncome for EdgeStarvedHoldSeconds, commander or not,
        // or when its whole team is gone (no metal income for 30 s). Picked from the
        // 16 Sector 318C / Carrot Mountains games 2026-10-28..11-01: the right edge
        // FRONT fit it in 13, at 10-17 min (two at 24-27); no FRONT that fit it ever
        // got back to 40 income. "Fewer than 5 mexes" also fit two FRONTs that came
        // back to 68 and 126 income; "after having had 40 for 2 minutes" missed the
        // Sector right FRONTs, which never reached 40.
        bool EdgeHandoffEnabled = true;
        int EdgeDeadAfterMinutes = 10;
        float EdgeDeadMetalIncome = 40.0f;
        int EdgeDeadHoldSeconds = 120;
        int EdgeDeadMexes = 3;
        float EdgeStarvedMetalIncome = 20.0f;
        int EdgeStarvedHoldSeconds = 240;
        // owner, 2026-10-20: every spam lane releases its units at its end, as the edge lanes do (off here)
        bool LaneReleaseAtEnd = false;
        // owner, 2026-10-24: a spam unit (edge lanes included) is handed back to normal
        // attacks only within this of its own final move order (CRouteTask::IsAtEnd: its
        // lane's last point, lane offset included); until then it keeps its move queue.
        // Also the route task's arrival radius, so an idle unit further out re-issues.
        float LaneEndRadius = 150.0f;
        // Owner 2026-12-02: spam and edge lane units get the whole lane in one queued
        // order (exempt from the 2-waypoint cap). false = 2 points at a time, topped up.
        bool FullLaneOrders = true;
        // owner, 2026-10-24: every spam lane (edge lanes, FRONT and TECH pumps) gets one
        // more last point, the enemy team's back corner across the map from where the
        // lane ended, so the run is an L. A lane ending within CornerMiddleShare of the
        // back edge's length from its middle takes either corner at random (kept per lane).
        bool EnemyCornerEnabled = true;
        float CornerMiddleShare = 0.15f;
        // owner, 2026-10-25 (diagonal maps: Supreme Isthmus, Sulphur Springs, Thermal
        // Shock): lanes end on the enemy's back edge of the PLAYABLE rim, not the map
        // rectangle, then jackknife along it (EdgeLanes::RimEnds). The rim is the map
        // edge pulled straight in, up to RimDepth, to ground the spam unit can reach;
        // the back edge is the rim behind the median enemy start, nearer an enemy start
        // than any allied one and within RimBackReach of an enemy start. The walk along
        // it steps over RimGapSamples unplayable samples, or playable ones off the back
        // that are not an ally's (a map corner past RimBackReach). Off: the rectangle corners.
        bool RimEnabled = true;
        float RimStep = 256.0f;
        float RimDepth = 1536.0f;
        float RimBackReach = 2000.0f;
        int RimGapSamples = 3;
        // owner, 2026-11-08 (The Tartar Steppe): past RimGapSamples the walk still
        // bridges a pocket of up to RimBridgeSamples to a back sample within
        // RimBridgeReach of its last one (an unreachable corner, the rim either side
        // pulled in close together). A long sea or cliff run stays a stop.
        int RimBridgeSamples = 8;
    // owner, 2026-11-12 (Proving Grounds): a lane's end whose back-rim walk reaches no
    // further than RimMinSweep from it is a cut-off piece of the back edge (no jackknife,
    // no return); its samples are left out and the next end tried, at most RimEndTries
    // ends; the longest walk wins when none reaches that far. 1 = the old single end.
    float RimMinSweep = 1200.0f;
    int RimEndTries = 4;
        float RimBridgeReach = 1600.0f;
        // owner, 2026-10-26: after the jackknife to the back edge's far corner, every
        // lane (edge lanes, gantries, FRONT and TECH pumps) runs back along the same
        // edge: its middle, then its other corner (nearest where the lane reached it).
        bool RimReturnEnabled = true;
        // Owner 2026-12-08 (sea maps, Glacial Gap, The Rock Jungle): a lane's legs past its end
        // (the jackknife turn, the return's middle and home, the enemy corner) are walked on land
        // from the waypoint before them (LandRoute::LengthBetween, the lane grid of the spam unit's
        // own class). A waypoint with no land route, or whose route is longer than
        // LegMaxCircuity x the straight line and also more than LegSlack longer (the leg has to
        // retrace through mid-map round a bay or channel), is dropped; the next one is tried from
        // the same point. LegPrune false: only logs what it would drop.
        bool LegPrune = true;
        // Owner 2026-12-08 (Glacial Gap): an edge lane whose land spam unit reaches fewer enemy starts
        // from our start than the side's scout hovercraft is a hovercraft lane (EdgeLanes::DecideHover).
        bool EdgeHoverWhenCut = true;
        float LegMaxCircuity = 2.0f;
        float LegSlack = 1000.0f;
        // owner, 2026-10-26 (host lag delays AI orders): every T3 gantry, any role, is
        // a lag fallback (systems/production/gantry_fallback.as). GantryLagRepeat: the
        // engine repeats its last product until the AI's next order arrives (each order
        // still picks the unit). GantryLaneRoute: its units leave on the route of its
        // nearest edge lane (EdgeLanes::RallyFor), which they follow until the AI
        // orders them; they take the AI's orders as usual.
        bool GantryLagRepeat = true;
        bool GantryLaneRoute = true;
        dictionary UnitByFactory = {
            {"armlab", "armpw"},   {"corlab", "corak"},    {"leglab", "leggob"},
            {"armvp", "armflash"}, {"corvp", "corgator"},  {"legvp", "leghades"}
            // Hover plants are deliberately absent: hovers are wanted as
            // ordinary combat units all game (D-038), so armsh/corsh/legsh no
            // longer carry the spam attribute either.
        };
    }
}
