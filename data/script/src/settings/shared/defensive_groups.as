namespace Global { namespace DefensiveGroups {
    bool Enabled = true;
    float Boundary = 0.4f;            // normalized home -> enemy progress
    float ContactRadius = 1000.0f;
    int BrushSustainSeconds = 30;
    int BrushMinEnemies = 8;
    int QuietSeconds = 90;
    int InterceptFronts = 2;
    int BrushLanes = 2;               // impacted lane and nearest vehicle FRONT
    int MinGroup = 5;                 // same muster as air emergency
    float GroupCostRatio = 0.5f;
    float BrushCostRatio = 1.1f;       // preserve the army: muster an advantage first
    int GatherSeconds = 45;
    // Owner 2026-12-06 (Forge: Commander Intercept squads of 5 launched after 45 s and died piecemeal to the
    // human commanders): an intercept launches once all responders together muster InterceptMinGroup at the
    // rally with InterceptCostRatio x the commander's metal, or after InterceptGatherSeconds with at least
    // InterceptTimeoutMinGroup. Brush Guard keeps MinGroup / BrushCostRatio / no timeout.
    int InterceptMinGroup = 12;
    float InterceptCostRatio = 1.0f;
    int InterceptGatherSeconds = 90;
    int InterceptTimeoutMinGroup = 8;
    float RallyBehind = 1000.0f;
    int CrewMin = 3, CrewMax = 6;
    float CrewBehind = 250.0f;
    int LaneSearchSteps = 2;
    int ArtilleryRetrySeconds = 60;
    int InterceptBotLanes = 3;
    int InterceptBotBatch = 8; // grouped donation, within the requested 6-10
    int InterceptBotLeaseSeconds = 30;
    array<string> InterceptBots = {"armpw", "corak", "legcen"};
    string InterceptTemplate = "commander_intercept";
    string BrushTemplate = "brush_guard";
    array<string> Medium = {"armstump", "corraid", "leggat"};
    array<string> T1Ranged = {"armsam", "cormist", "legrail", "legbar"};
    array<string> T1Riot = {"armjanus", "corlevlr", "leghelios"};
    array<string> Heavy = {"armbull", "correap", "legaheattank"};
    // Same faction order as Heavy. This is a one-time completed opening batch;
    // subsequent support recruitment retains the heavy-tank percentage rules.
    array<string> T2Opening = {"armlatnk", "corsala", "legaskirmtank"};
    array<int> T2OpeningCount = {10, 5, 10};
    array<string> T2Support = {"armlatnk", "armmart", "corgol", "legmed", "legamcluster"};
    array<string> Radar = {"armseer", "corvrad", "legavrad"};
    array<string> Jammer = {"armjam", "coreter", "legavjam"};
    array<string> Flak = {"armyork", "corsent", "legvflak"};
} }
