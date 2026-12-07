// FRONT energy overflow into metal (owner, 2026-10-31; Front::OverflowConverters, on in experimental_balanced).
// Played (AI 13, Crimson Bay): rezzed fusions filled the energy bank from 6:00 to the end, 1,800-2,500 E/s
// went unused and metal stalled 783 s, but not one T2 converter went up: the eco ladder only asked for one
// at the very end of its work (after the reactor and HelpFrame), from its 2-4 "ladder" T2 constructors, one
// at a time, and both were held on mex upgrades or on a starving advanced fusion the whole game.
//   - Overflow: the energy bank at Front::OverflowBankPercent or more, or income beating the pull by
//     Front::OverflowSpareEnergy, for Front::OverflowSeconds. While it lasts, any FRONT T2 constructor asking
//     for work (before the eco ladder) builds T2 converters, up to Front::OverflowParallel unfinished at a
//     time (one per spare converter draw, at least one while the bank is full), up to
//     Front::OverflowMaxConverters. Every Front::OverflowPullSeconds one T2 constructor that only helps
//     (FrontMexUp::Helper) is moved onto a converter when none is going up.
//   - Mexes first: while the bank is full and our T1 mexes are not all upgraded, a T2 constructor asking for
//     work takes an open mex upgrade (FrontMexUp) before converters and the ladder's reactor work.
//   - Blocks: converters go in gap-free Front::OverflowBlockCols x Front::OverflowBlockRows rectangles
//     (footprint 4 = 64-elmo squares at a 64-elmo pitch, nothing between rows or columns), sited behind the eco anchor away
//     from the map centre, every cell buildable and no surface threat at the block when it is chosen; one
//     block is filled before the next is chosen. Each order keeps to its cell (siteRadius) or is dropped.
//   - Build power: T2 labs and plants recruit extra T2 constructors on top of the profile minimum, 1-3 for
//     a lasting overflow (Front::OverflowExtraT2*) and up to Front::MexUpExtraT2Max while T1 mexes of ours
//     wait for an upgrade; T2 bot labs also make up to Front::MexUpExtraAssistMax fast-assist bots
//     (Butler, Twitcher, Proteus), which help our mex upgrade frames, then our converter frames.
// Measured whatever the setting (Front::OverflowLog): once a minute
//   [FRONT][Overflow] min N | E +income pull bank/storage | full Xs | over E | conv ... | M +income
// "over" is the energy above a full bank (income beyond the pull while the bank is at 98%+), which is
// shared to allies or lost.
//
// SUPPORT (owner, 2026-11-13; Support::OverflowConverters): Hades Ponds, a Legion SUPPORT floated its energy bank
// for most of the game and never built a converter (its eco planner's converters wait behind defence, labs and a
// full metal bank). A SUPPORT T2 constructor asking for work now plants the same blocks, Support::OverflowBlockCols
// (2) wide, until the overflow ends; no fusion needed first. FRONT stays as set
// (off in experimental_balanced since 2026-11-08). Log [SUPPORT][Overflow].
namespace FrontOverflow {
    bool Support() { return Global::AISettings::Role == AiRole::SUPPORT; }
    bool On()
    {
        if (Support()) return Global::RoleSettings::Support::OverflowConverters;
        return Global::RoleSettings::Front::OverflowConverters && Global::AISettings::Role == AiRole::FRONT;
    }
    bool LogOn() { return (Global::RoleSettings::Front::OverflowLog && Global::AISettings::Role == AiRole::FRONT) || (Support() && On()); }
    // Owner 2026-11-13: FRONT keeps native's converter fill-in (overflow blocks off), but its T2 converters go into
    // the same gap-free blocks: a native CONVERT order for the T2 converter is swapped for the next block cell
    // (TidyNative). Front::TidyNativeConverters.
    bool Tidy() { return Global::RoleSettings::Front::TidyNativeConverters && Global::AISettings::Role == AiRole::FRONT; }
    string Tag() { return Support() ? "[SUPPORT][Overflow] " : "[FRONT][Overflow] "; }
    int BlockCols() { return Support() ? Global::RoleSettings::Support::OverflowBlockCols : Global::RoleSettings::Front::OverflowBlockCols; }
    int BlockRows() { return Support() ? Global::RoleSettings::Support::OverflowBlockRows : Global::RoleSettings::Front::OverflowBlockRows; }
    // FRONT: its eco ladder's first fusion; SUPPORT (no ladder): any fusion or equivalent standing
    bool FirstFusion()
    {
        // SUPPORT: no fusion needed (headless Hades Ponds 11-13: a Legion SUPPORT on geos and advanced solars sat at
        // 95% of an 8,800 bank with +300-600 spare and no fusion, so the blocks never opened); a T2 constructor is
        if (!Support()) return FrontEcoLadder::FirstFusionStands();
        return true;
    }

    CCircuitDef@ ConvDef() { return ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side)); }
    const float ConvDraw = 600.0f;      // armmmkr / cormmkr / legadveconv energyconv_capacity
    const float ConvMetal = 10.34f;     // 600 * 0.01724

    // ---- overflow state ----------------------------------------------------------------------------
    int overflowSince = -1;     // first frame of the current overflow, -1 when none
    bool BankFull(float pct)
    {
        return aiEconomyMgr.energy.storage > 0.0f && aiEconomyMgr.energy.current >= aiEconomyMgr.energy.storage * pct;
    }
    float Spare() { return aiEconomyMgr.energy.income - aiEconomyMgr.energy.pull; }
    bool Overflowing()
    {
        if (aiEconomyMgr.isEnergyStalling) return false;
        return BankFull(Global::RoleSettings::Front::OverflowBankPercent) || Spare() >= Global::RoleSettings::Front::OverflowSpareEnergy;
    }
    int OverflowFor() { return overflowSince < 0 ? 0 : (ai.frame - overflowSince) / SECOND; }
    bool Active() { return On() && FirstFusion() && OverflowFor() >= Global::RoleSettings::Front::OverflowSeconds; }

    int Pending()
    {
        CCircuitDef@ d = ConvDef();
        return d is null ? 0 : aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::CONVERT), d) + aiBuilderMgr.GetUnfinishedCount(d);
    }
    // converters wanted under construction now
    int Allowed()
    {
        if (!Active()) return 0;
        CCircuitDef@ d = ConvDef();
        if (d is null || d.count >= Global::RoleSettings::Front::OverflowMaxConverters) return 0;
        // native CBConvertTask aborts an unstarted converter order while the bank is under 55% of storage
        // (arm C, 2026-10-31: most cells that failed without "no site" died that way, at once and unlogged)
        if (!BankFull(Global::RoleSettings::Front::OverflowOrderBankPercent)) return 0;
        int n = int(Spare() / ConvDraw);
        if (BankFull(Global::RoleSettings::Front::OverflowBankPercent)) n = AiMax(n, Global::RoleSettings::Front::OverflowFullBankParallel);
        return AiMin(Global::RoleSettings::Front::OverflowParallel, n);
    }
    // the ladder's cap on the converter def (native included): what stands plus what we may start
    int CapTarget()
    {
        CCircuitDef@ d = ConvDef();
        if (!On() || d is null) return 0;
        return AiMin(Global::RoleSettings::Front::OverflowMaxConverters, d.count + AiMax(0, Allowed() - aiBuilderMgr.GetUnfinishedCount(d)));
    }

    // ---- blocks ------------------------------------------------------------------------------------
    array<AIFloat3> cells;      // the current block's cells, filled in order
    array<int> cellState;       // 0 open, 1 ordered, 2 done/occupied, 3 failed
    array<IUnitTask@> cellTasks;
    int blocks = 0;
    int blockRetry = -1;
    AIFloat3 blockCentre(-1.0f, 0.0f, -1.0f);
    array<AIFloat3> allCells;   // every block's cells, for the log's placement check
    uint blockFirstCell = 0;    // the current block's first entry in allCells
    bool anchored = false;      // the current block's first converter stands (its grid is set)

    float Snap(float v) { return float(int(v / 16.0f)) * 16.0f; }   // even footprints sit on 16-elmo lines

    bool CellsFit(CCircuitDef@ d, const AIFloat3 &in c, array<AIFloat3>@ fitCells, CCircuitUnit@ u, int cols, int rows)
    {
        // The def's own width (arm C, 2026-10-31): BAR footprint 4 is 8 engine squares, 64 elmo (GetFootprintX
        // = 4 cells of 16); a 32-elmo pitch put every neighbour cell half on its neighbour and the native site
        // search refused it - the TECH layout's converter grid is at 64 for the same reason
        const float pitch = float(AiMax(2, d.GetFootprintX())) * 16.0f;
        fitCells.resize(0);
        // The whole block and the converter's block-map yard round it free of every structure and yard (arm C,
        // 2026-10-31): experimental_balanced block_map.json gives converters yard [8, 8] (64 elmo a side) that
        // no other structure may stand in, and a 16-elmo look at each cell centre missed it - 68 of 118 cell
        // orders on Forge aborted "no site within 24". Own converters ignore each other, so only the outside
        // edge needs the margin.
        const float margin = Global::RoleSettings::Front::OverflowBlockMargin;
        const AIFloat3 mid(Snap(c.x), 0.0f, Snap(c.z));
        if (aiTerrainMgr.BuildableFraction(d, mid, float(cols) * pitch * 0.5f + margin, float(rows) * pitch * 0.5f + margin, 0) < 1.0f) return false;
        for (int r = 0; r < rows; ++r) {
            for (int k = 0; k < cols; ++k) {
                const AIFloat3 p(Snap(c.x) + (float(k) - float(cols - 1) * 0.5f) * pitch, 0.0f, Snap(c.z) + (float(r) - float(rows - 1) * 0.5f) * pitch);
                if (aiTerrainMgr.BuildableFraction(d, p, pitch * 0.5f - 1.0f, pitch * 0.5f - 1.0f, 0) < 1.0f) return false;
                // ground the constructor can walk to (arm C, 2026-10-31: "behind the base" on Forge was a ledge the
                // T2 vehicles could not reach, and native's site search, which needs a reach, refused every cell)
                if (u !is null && !aiTerrainMgr.CanMoveTo(u, p)) return false;
                if (Planned(d, p)) return false;
                fitCells.insertLast(p);
            }
        }
        // no surface threat at the block
        return aiBattle.SurfThreat(c) <= Global::RoleSettings::Front::OverflowMaxThreat;
    }

    // ground an ally's layout holds (a gantry site, a TECH zone) or a reservation covers: native's site
    // search refuses it (arm C, 2026-10-31: a block on Forge sat on an allied gantry reservation)
    bool Planned(CCircuitDef@ d, const AIFloat3 &in p)
    {
        return aiTerrainMgr.IsAllyLayoutBlocked(d, p, 0) || aiTerrainMgr.IsReserved(p);
    }

    array<AIFloat3> givenUp;    // centres of blocks given up: not chosen again
    bool NearGivenUp(const AIFloat3 &in p)
    {
        for (uint i = 0; i < givenUp.length(); ++i) if (MapHelpers::SqDist(p, givenUp[i]) < 128.0f * 128.0f) return true;
        return false;
    }

    // The best site for a cols x rows block: rings round the eco anchor, the side away from the map centre first
    // Owner 2026-11-13: blocks prefer ground our finished nano turrets reach, so they help build it. Our turrets
    // (positions, build ranges) are read once per ChooseBlock; a block site scores Front::OverflowNanoBonus per
    // turret reaching its centre (at most OverflowNanoCount), and points round each turret within 2500 of the
    // eco anchor are tried besides the rings round the anchor.
    array<AIFloat3> nanoPos;
    array<float> nanoReach;
    void ReadNanos()
    {
        nanoPos.resize(0); nanoReach.resize(0);
        const array<string> names = {"armnanotc", "cornanotc", "legnanotc", "armnanotct2", "cornanotct2", "legnanotct2"};
        array<CCircuitDef@> defs;
        for (uint i = 0; i < names.length(); ++i) { CCircuitDef@ nd = ai.GetCircuitDef(names[i]); if (nd !is null) defs.insertLast(nd); }
        if (defs.length() == 0) return;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ n = ai.GetTeamUnit(ids[i]);
            if (n is null || n.circuitDef is null || n.GetBuildProgress() < 1.0f) continue;
            bool nano = false;
            for (uint k = 0; k < defs.length() && !nano; ++k) nano = (defs[k] is n.circuitDef);
            if (!nano) continue;
            nanoPos.insertLast(n.GetPos(ai.frame));
            nanoReach.insertLast(n.circuitDef.GetBuildDistance());
        }
    }
    int NanosReaching(const AIFloat3 &in c)
    {
        int k = 0;
        for (uint i = 0; i < nanoPos.length(); ++i) {
            const float r = nanoReach[i] - 48.0f;   // the block's centre, so its inner cells are in reach
            if (r > 0.0f && MapHelpers::SqDist(c, nanoPos[i]) <= r * r) ++k;
        }
        return AiMin(k, Global::RoleSettings::Front::OverflowNanoCount);
    }

    // a block round `anchor`: the eco anchor first, then our start (headless Hades Ponds 11-13: a corner anchor at
    // 640,640 fitted no SUPPORT block in 35 min)
    bool SearchBlock(CCircuitDef@ d, CCircuitUnit@ u, int cols, int rows, AIFloat3 &out best, array<AIFloat3>@ bestCells)
    {
        if (SearchBlockAt(FrontEcoLadder::Anchor(), d, u, cols, rows, best, bestCells)) return true;
        return SearchBlockAt(FrontEcoLadder::Clamped(Global::Map::StartPos.x, Global::Map::StartPos.z), d, u, cols, rows, best, bestCells);
    }
    bool SearchBlockAt(const AIFloat3 &in anchor, CCircuitDef@ d, CCircuitUnit@ u, int cols, int rows, AIFloat3 &out best, array<AIFloat3>@ bestCells)
    {
        const float w = float(aiTerrainMgr.GetTerrainWidth()), h = float(aiTerrainMgr.GetTerrainHeight());
        const AIFloat3 centre(w * 0.5f, 0.0f, h * 0.5f);
        float bx = anchor.x - centre.x, bz = anchor.z - centre.z;
        const float bl = sqrt(bx * bx + bz * bz);
        if (bl > 1.0f) { bx /= bl; bz /= bl; } else { bx = 1.0f; bz = 0.0f; }
        const float startBack = (Global::Map::StartPos.x - centre.x) * bx + (Global::Map::StartPos.z - centre.z) * bz;
        array<AIFloat3> fit;
        best = AIFloat3(-1.0f, 0.0f, -1.0f);
        float bestScore = -1.0e9f;
        // round our nano turrets first: a block just inside each turret's reach, 8 directions
        const float bonus = Global::RoleSettings::Front::OverflowNanoBonus;
        for (uint ni = 0; ni < nanoPos.length(); ++ni) {
            if (MapHelpers::SqDist(nanoPos[ni], anchor) > 2500.0f * 2500.0f) continue;
            const float off = AiMax(96.0f, nanoReach[ni] - 48.0f - 32.0f);
            for (int a = 0; a < 8; ++a) {
                const float ang = 6.2831853f * float(a) / 8.0f;
                const AIFloat3 p = FrontEcoLadder::Clamped(nanoPos[ni].x + cos(ang) * off, nanoPos[ni].z + sin(ang) * off);
                const float back = (p.x - centre.x) * bx + (p.z - centre.z) * bz;
                if (back < startBack - 200.0f) continue;
                const float ring = sqrt(MapHelpers::SqDist(p, anchor));
                const float score = back - 0.5f * ring + bonus * float(NanosReaching(p));
                if (score <= bestScore || NearGivenUp(p)) continue;
                if (!CellsFit(d, p, fit, u, cols, rows)) continue;
                bestScore = score; best = p; bestCells = fit;
            }
        }
        const array<float> rings = {0.0f, 160.0f, 320.0f, 480.0f, 640.0f, 800.0f, 1000.0f, 1200.0f, 1400.0f, 1600.0f};
        for (uint ri = 0; ri < rings.length(); ++ri) {
            const int spokes = rings[ri] <= 0.0f ? 1 : 12;
            for (int a = 0; a < spokes; ++a) {
                const float ang = 6.2831853f * float(a) / float(spokes);
                const AIFloat3 p = FrontEcoLadder::Clamped(anchor.x + cos(ang) * rings[ri], anchor.z + sin(ang) * rings[ri]);
                // away from the centre, then near the anchor; never nearer the centre than the start by more than 200
                const float back = (p.x - centre.x) * bx + (p.z - centre.z) * bz;
                if (back < startBack - 200.0f) continue;
                const float score = back - 0.5f * rings[ri] + bonus * float(NanosReaching(p));
                if (score <= bestScore || NearGivenUp(p)) continue;
                if (!CellsFit(d, p, fit, u, cols, rows)) continue;
                bestScore = score; best = p; bestCells = fit;
            }
            if (best.x >= 0.0f && ri >= 2) break;   // good enough: no need to walk further out
        }
        return best.x >= 0.0f;
    }

    // The configured block, else smaller gap-free ones (arm D, 2026-10-31: in arm C no 3x3 block with its
    // yard fitted 84 times, most on Carrot Mountains, Forge and Angel Crossing, and those FRONTs built none)
    bool ChooseBlock(CCircuitDef@ d, CCircuitUnit@ u)
    {
        if (ai.frame < blockRetry) return false;
        const int c0 = BlockCols(), r0 = BlockRows();
        const array<int> shapes = {c0, r0, c0, AiMax(1, r0 - 1), AiMax(1, r0 - 1), c0, 2, 2};
        AIFloat3 best;
        array<AIFloat3> bestCells;
        int cols = 0, rows = 0;
        ReadNanos();
        for (uint k = 0; k + 1 < shapes.length() && cols == 0; k += 2) {
            if (SearchBlock(d, u, shapes[k], shapes[k + 1], best, bestCells)) { cols = shapes[k]; rows = shapes[k + 1]; }
        }
        const AIFloat3 anchor = FrontEcoLadder::Anchor();
        if (cols == 0) {
            blockRetry = ai.frame + 60 * SECOND;
            GenericHelpers::LogUtil(Tag() + "no " + c0 + "x" + r0 + " (nor smaller) converter block fits round the eco anchor "
                + int(anchor.x) + "," + int(anchor.z) + "; retry in 60 s", 1);
            return false;
        }
        cells = bestCells;
        cellState.resize(cells.length()); cellTasks.resize(cells.length());
        for (uint i = 0; i < cells.length(); ++i) { cellState[i] = 0; @cellTasks[i] = null; }
        blockCentre = best; blocks++; failsHere = 0; blockFirstCell = allCells.length(); anchored = false;
        for (uint i = 0; i < cells.length(); ++i) allCells.insertLast(cells[i]);
        GenericHelpers::LogUtil(Tag() + "converter block " + blocks + " at " + int(best.x) + "," + int(best.z) + " ("
            + cols + "x" + rows + ", eco anchor " + int(anchor.x) + "," + int(anchor.z) + ", " + NanosReaching(best) + " of our "
            + nanoPos.length() + " nano turrets reach it)", 1);
        return true;
    }

    // A cell's converter: ours standing or framed on it, or slipped by the native site search (siteRadius 24
    // lets it move one 16-elmo step); out = where it stands
    bool Occupied(CCircuitDef@ d, const AIFloat3 &in p, AIFloat3 &out at)
    {
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef !is d) continue;
            const AIFloat3 q = u.GetPos(ai.frame);
            if (MapHelpers::SqDist(q, p) <= 24.0f * 24.0f) { at = q; return true; }
        }
        return false;
    }
    // The block's first converter slipped: the open cells follow it, so the block stays gap-free round what
    // stands (arm C, 2026-10-31: the slipped first converter overlapped its neighbours' cells and they failed)
    void Follow(const AIFloat3 &in from, const AIFloat3 &in to)
    {
        const float dx = to.x - from.x, dz = to.z - from.z;
        if (dx * dx + dz * dz <= 4.0f * 4.0f) return;
        int moved = 0;
        for (uint i = 0; i < cells.length(); ++i) {
            if (cellState[i] != 0) continue;
            const AIFloat3 was = cells[i];
            cells[i] = AIFloat3(was.x + dx, was.y, was.z + dz);
            for (uint k = blockFirstCell; k < allCells.length(); ++k)
                if (MapHelpers::SqDist(allCells[k], was) < 1.0f) { allCells[k] = cells[i]; break; }
            moved++;
        }
        if (moved > 0) GenericHelpers::LogUtil(Tag() + "converter block " + blocks + " follows its first converter: "
            + moved + " open cells moved " + int(dx) + "," + int(dz), 1);
    }

    void RefreshCells(CCircuitDef@ d)
    {
        for (uint i = 0; i < cells.length(); ++i) {
            if (cellState[i] == 1) {
                if (cellTasks[i] !is null && !cellTasks[i].IsDead()) {
                    // the block's first frame: where it really stands sets the grid for the open cells
                    if (!anchored) {
                        AIFloat3 at;
                        if (Occupied(d, cells[i], at)) { Follow(cells[i], at); anchored = true; }
                    }
                    continue;
                }
                // the order ended: built, framed, or failed
                AIFloat3 at;
                const bool built = Occupied(d, cells[i], at);
                if (built && !anchored) { Follow(cells[i], at); anchored = true; }
                cellState[i] = built ? 2 : 3;
                @cellTasks[i] = null;
                if (cellState[i] == 3) { blockFails++; failsHere++; }
            }
        }
        // a block whose cells keep failing is given up: base structures came into its yard after it was chosen
        if (failsHere >= Global::RoleSettings::Front::OverflowBlockFailLimit && OpenCell() >= 0) {
            int dropped = 0;
            for (uint i = 0; i < cells.length(); ++i) if (cellState[i] == 0) { cellState[i] = 3; dropped++; }
            givenUp.insertLast(blockCentre);
            GenericHelpers::LogUtil(Tag() + "converter block " + blocks + " given up after " + failsHere
                + " failed cells (" + dropped + " not ordered)", 1);
        }
    }
    int blockFails = 0;
    int failsHere = 0;      // failed cells in the current block
    int OpenCell()
    {
        for (uint i = 0; i < cells.length(); ++i) if (cellState[i] == 0) return int(i);
        return -1;
    }
    bool BlockFinished()
    {
        for (uint i = 0; i < cells.length(); ++i) if (cellState[i] <= 1) return false;
        return true;
    }

    IUnitTask@ OrderCell(CCircuitUnit@ u, CCircuitDef@ d, const string &in why)
    {
        // owner 2026-11-30: a FRONT's mini TECH eco pad takes T2 converters on its own bays first (front_eco_pad.as)
        IUnitTask@ pad = FrontEcoPad::Converter(u, d, why);
        if (pad !is null) return pad;
        RefreshCells(d);
        if (cells.length() == 0 || (OpenCell() < 0 && BlockFinished())) {
            if (!ChooseBlock(d, u)) return null;
        }
        const int i = OpenCell();
        if (i < 0) return null;   // the rest of the block is ordered
        if (Planned(d, cells[i])) { cellState[i] = 3; blockFails++; failsHere++; return null; }   // planned over since the block was chosen
        if ((u !is null && !aiTerrainMgr.CanMoveTo(u, cells[i])) || aiBattle.SurfThreat(cells[i]) > Global::RoleSettings::Front::OverflowMaxThreat) return null;   // another constructor, or later
        ordering = true;
        IUnitTask@ t = aiBuilderMgr.Enqueue(TaskB::Common(Task::BuildType::CONVERT, Task::Priority::HIGH, d, cells[i], 0.0f, true, 180 * SECOND));
        ordering = false;
        if (t is null) { cellState[i] = 3; blockFails++; failsHere++; return null; }
        IBuilderTask@ bt = cast<IBuilderTask>(t);
        if (bt !is null) {
            bt.siteRadius = 24.0f;   // its own cell or nothing
            // native's unlogged auto-aborts (the reach/threat check on the walk, a retreat) dropped many cell
            // orders 0-3 s after they were given with the bank full (arm D); the order's timeout still ends it
            bt.canAutoAbort = false;
        }
        cellState[i] = 1; @cellTasks[i] = t;
        if (cellOrdered.length() < cells.length()) cellOrdered.resize(cells.length());
        cellOrdered[i] = ai.frame;
        ordered++;
        GenericHelpers::LogUtil(Tag() + "T2 converter " + (d.count + Pending()) + " in block " + blocks + " cell " + (i + 1) + "/" + cells.length()
            + " at " + int(cells[i].x) + "," + int(cells[i].z) + (u is null ? "" : " by " + u.circuitDef.GetName() + " " + u.id) + " (" + why + ")"
            + " | E +" + int(aiEconomyMgr.energy.income) + " pull " + int(aiEconomyMgr.energy.pull)
            + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage) + " for " + OverflowFor() + " s", 1);
        return t;
    }
    int ordered = 0;
    array<int> cellOrdered;     // frame each cell was ordered

    // Front_BuilderAiTaskRemoved: how a cell order ended (arm C diagnosis: cells failed with no site abort)
    void TaskRemoved(IUnitTask@ task, bool done)
    {
        if (task is null || (!On() && !Tidy())) return;
        for (uint i = 0; i < cellTasks.length(); ++i) {
            if (cellTasks[i] !is task) continue;
            IBuilderTask@ bt = cast<IBuilderTask>(task);
            const bool framed = bt !is null && bt.target !is null;
            const float pct = aiEconomyMgr.energy.storage > 0.0f ? aiEconomyMgr.energy.current / aiEconomyMgr.energy.storage : 0.0f;
            const int age = i < cellOrdered.length() ? (ai.frame - cellOrdered[i]) / SECOND : -1;
            GenericHelpers::LogUtil(Tag() + "cell " + (i + 1) + " of block " + blocks + " order ended " + (done ? "done" : "unbuilt")
                + (framed ? ", frame stands" : ", no frame") + " after " + age + " s, builders " + task.GetUnits().length()
                + " | bank " + int(pct * 100.0f) + "% M bank " + int(aiEconomyMgr.metal.current), 1);
            // native's own converter abort (bank under 55%, no frame yet): the cell is fine, it opens again
            if (!done && !framed && pct < 0.56f && cellState[i] == 1) { cellState[i] = 0; @cellTasks[i] = null; }
            return;
        }
    }

    // ---- builder work ------------------------------------------------------------------------------
    bool IsAssistBot(CCircuitUnit@ u)
    {
        return u !is null && u.circuitDef !is null && UnitHelpers::GetAllFastAssistBots().find(u.circuitDef.GetName()) >= 0;
    }
    int T1MexesLeft() { return FrontEcoLadder::Done(FrontEcoLadder::MexName()); }

    // Front_BuilderAiMakeTask, before the eco ladder
    IUnitTask@ Work(CCircuitUnit@ u)
    {
        if (!On() && Tidy() && u !is null && u.circuitDef !is null && FrontMexUp::IsT2Constructor(u)) {
            if (IsCellTask(u.task) || FrontEcoPad::IsPadTask(u.task)) return u.task;
            if (FrontFactoryNanos::Free(u)) return Orphan(u);   // a block cell nobody is on (null: native work)
            return null;
        }
        if (!On() || u is null || u.circuitDef is null || UnitHelpers::IsCommander(u.circuitDef)) return null;
        if (IsAssistBot(u)) return Assist(u);
        if (!FrontMexUp::IsT2Constructor(u) || LolCannon::IsCrew(u.id)) return null;
        // mexes first while energy is not what we lack
        if (!Support() && Global::RoleSettings::Front::OverflowMexFirst && BankFull(Global::RoleSettings::Front::OverflowBankPercent) && T1MexesLeft() > 0) {
            IUnitTask@ up = FrontMexUp::Upgrade(u, "mexes before more energy (bank full)");
            if (up !is null) return up;
        }
        CCircuitDef@ d = ConvDef();
        if (d is null || !u.circuitDef.CanBuild(d) || !d.IsAvailable(ai.frame)) return null;
        // Native re-asks busy builders (Reevaluate) and swaps on a new task (memory: builder re-ask swaps):
        // a constructor on one of our cells keeps it, a busy one is left alone, and an order nobody is on
        // is reused before a new cell is ordered (arm C, 2026-10-31: re-asks orphaned most cell orders, which
        // then timed out with no builder)
        if (IsCellTask(u.task) || FrontEcoPad::IsPadTask(u.task)) return u.task;
        if (!FrontFactoryNanos::Free(u)) return null;
        IUnitTask@ orphan = Orphan(u);
        if (orphan !is null) return orphan;
        if (Pending() >= Allowed()) return null;
        return OrderCell(u, d, "asked for work");
    }
    bool IsCellTask(IUnitTask@ t)
    {
        if (t is null || t.IsDead()) return false;
        for (uint i = 0; i < cellTasks.length(); ++i) if (cellTasks[i] is t) return true;
        return false;
    }
    // Front_BuilderAiMakeTask: native's default task is a CONVERT order (CEconomyManager fill-in: energy bank
    // over 88%, metal not full, under 2 converter orders). A T2 converter there is replaced by the next cell of
    // the current block (an orphan cell first); null keeps native's order (no block fits, not our T2 converter).
    // Front_BuilderAiTaskAdded: native's T2 converter orders reach builders without our AiMakeTask too (headless
    // Legion FRONT 11-13: 14 converters, none through the default task), so every one is noted when added and
    // swapped for a block cell on the next Update while nobody has framed it.
    bool ordering = false;      // our own cell Enqueue in progress
    array<IUnitTask@> natives;
    void NoteNative(IUnitTask@ task)
    {
        if (!Tidy() || ordering || FrontEcoPad::ordering || task is null) return;
        IBuilderTask@ b = cast<IBuilderTask>(task);
        if (b is null || b.GetBuildType() != int(Task::BuildType::CONVERT)) return;
        CCircuitDef@ d = ConvDef();
        if (d is null || !(b.buildDef is d)) return;
        natives.insertLast(task);
    }
    void SwapNatives()
    {
        CCircuitDef@ d = ConvDef();
        for (int i = int(natives.length()) - 1; i >= 0; --i) {
            IBuilderTask@ b = cast<IBuilderTask>(natives[i]);
            natives.removeAt(uint(i));
            if (d is null || b is null || b.IsDead() || b.target !is null || IsCellTask(b) || FrontEcoPad::IsPadTask(b)) continue;
            array<CCircuitUnit@>@ on = b.GetUnits();
            CCircuitUnit@ u = (on is null || on.length() == 0) ? null : on[0];
            IUnitTask@ t = OrderCell(u, d, "native fill-in, tidied into the block");
            if (t is null) continue;   // no block: native's order stands
            aiBuilderMgr.AbortTask(b);
            if (u !is null && ai.GetTeamUnit(u.id) !is null) aiBuilderMgr.AssignTask(u, t);
        }
    }

    IUnitTask@ TidyNative(CCircuitUnit@ u, IBuilderTask@ nat)
    {
        if (!Tidy() || u is null || nat is null || nat.IsDead() || IsCellTask(nat) || FrontEcoPad::IsPadTask(nat)) return null;
        CCircuitDef@ d = ConvDef();
        if (d is null || !(nat.buildDef is d) || !u.circuitDef.CanBuild(d)) return null;
        IUnitTask@ t = Orphan(u);
        if (t is null) @t = OrderCell(u, d, "native fill-in, tidied into the block");
        if (t is null) return null;
        aiBuilderMgr.AbortTask(nat);
        return t;
    }

    // an ordered cell nobody is building, that this constructor can reach
    IUnitTask@ Orphan(CCircuitUnit@ u)
    {
        for (uint i = 0; i < cellTasks.length(); ++i) {
            if (cellState[i] != 1 || cellTasks[i] is null || cellTasks[i].IsDead()) continue;
            if (cellTasks[i].GetUnits().length() > 0 || !aiTerrainMgr.CanMoveTo(u, cells[i])) continue;
            return cellTasks[i];
        }
        return null;
    }

    // fast-assist bots: our mex upgrade frames, then our converter frames
    IUnitTask@ Assist(CCircuitUnit@ u)
    {
        const AIFloat3 p = u.GetPos(ai.frame);
        CCircuitDef@ moho = ai.GetCircuitDef(UnitHelpers::GetT2MexNameForSide(Global::AISettings::Side));
        CCircuitUnit@ f = null;
        if (moho !is null && aiBuilderMgr.GetUnfinishedCount(moho) > 0) @f = aiBuilderMgr.FindUnfinishedNear(p, 3000.0f, moho);
        CCircuitDef@ d = ConvDef();
        if (f is null && d !is null && aiBuilderMgr.GetUnfinishedCount(d) > 0) @f = aiBuilderMgr.FindUnfinishedNear(p, 3000.0f, d);
        if (f is null) return null;
        return aiBuilderMgr.Enqueue(TaskB::Repair(Task::Priority::HIGH, f, 60 * SECOND));
    }

    // one helper a pull onto a converter when none is going up
    int lastPull = -100000;
    void Pull()
    {
        if (!Active() || ai.frame - lastPull < Global::RoleSettings::Front::OverflowPullSeconds * SECOND) return;
        lastPull = ai.frame;
        CCircuitDef@ d = ConvDef();
        if (d is null || !d.IsAvailable(ai.frame)) return;
        bool orphaned = false;
        for (uint i = 0; i < cellTasks.length() && !orphaned; ++i)
            orphaned = cellState[i] == 1 && cellTasks[i] !is null && !cellTasks[i].IsDead() && cellTasks[i].GetUnits().length() == 0;
        if (!orphaned && (Pending() > 0 || Allowed() <= 0)) return;
        array<int>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (!FrontMexUp::IsT2Constructor(u) || LolCannon::IsCrew(u.id) || !u.circuitDef.CanBuild(d)) continue;
            if (!FrontMexUp::Helper(u) || FrontMexUp::PulledRecently(u.id)) continue;
            IUnitTask@ t = Orphan(u);
            if (t is null) @t = OrderCell(u, d, "left a helper's job");
            if (t is null) return;
            FrontMexUp::Pulled(u.id);
            aiBuilderMgr.AssignTask(u, t);
            return;
        }
    }

    // ---- extra T2 constructors (Front_FactoryAiMakeTask) -------------------------------------------
    int lastRecruit = -100000;
    int ExtraForOverflow()
    {
        if (!Active() || OverflowFor() < Global::RoleSettings::Front::OverflowExtraT2Seconds) return 0;
        const float over = AiMax(0.0f, Spare() - Global::RoleSettings::Front::OverflowSpareEnergy);
        return AiMin(Global::RoleSettings::Front::OverflowExtraT2Max, 1 + int(over / Global::RoleSettings::Front::OverflowExtraT2Spare));
    }
    int ExtraForMexes()
    {
        const int left = T1MexesLeft();
        return left <= 0 ? 0 : AiMin(Global::RoleSettings::Front::MexUpExtraT2Max, left);
    }
    IUnitTask@ Recruit(CCircuitUnit@ lab, const string &in labName, const string &in side)
    {
        if (!On() || lab is null) return null;
        const bool bot = UnitHelpers::IsT2BotLab(labName), veh = UnitHelpers::IsT2VehicleLab(labName);
        if (!bot && !veh) return null;
        if (ai.frame - lastRecruit < Global::RoleSettings::Front::OverflowRecruitSeconds * SECOND) return null;
        const int base = Global::RoleSettings::Front::MinT2BotConstructorCount + Global::RoleSettings::Front::MinT2VehicleConstructorCount;
        const int forOverflow = ExtraForOverflow(), forMexes = ExtraForMexes();
        const int want = base + AiMax(forOverflow, forMexes);
        const int have = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors())
            + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleConstructors());
        string name = "";
        string why = "";
        if (have < want) {
            array<string> names = bot ? UnitHelpers::GetT2BotConstructors(side) : UnitHelpers::GetT2VehicleConstructors(side);
            if (names.length() > 0) name = names[0];
            why = "T2 constructors " + have + " of " + want + " (overflow +" + forOverflow + ", T1 mexes left " + T1MexesLeft() + ")";
        } else if (bot && forMexes > 0) {
            const int assists = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllFastAssistBots());
            if (assists < Global::RoleSettings::Front::MexUpExtraAssistMax) {
                array<string> names = UnitHelpers::GetFastAssistBots(side);
                if (names.length() > 0) name = names[0];
                why = "assist bots " + assists + " of " + Global::RoleSettings::Front::MexUpExtraAssistMax + " for " + T1MexesLeft() + " T1 mexes";
            }
        }
        if (name.length() == 0) return null;
        CCircuitDef@ def = ai.GetCircuitDef(name);
        if (def is null || !def.IsAvailable(ai.frame) || !lab.circuitDef.CanBuild(def)) return null;
        IUnitTask@ t = aiFactoryMgr.Enqueue(TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, def, lab.GetPos(ai.frame), 64.f));
        if (t is null) return null;
        lastRecruit = ai.frame;
        recruits++;
        GenericHelpers::LogUtil(Tag() + "" + labName + " " + lab.id + " recruits " + name + ": " + why, 1);
        return t;
    }
    int recruits = 0;

    // ---- update and measurement (Front_EconomyUpdate) ---------------------------------------------
    int lastUpdate = -1;
    int minuteFrom = 0;
    float fullSeconds = 0.0f, overE = 0.0f;
    float totalFull = 0.0f, totalOver = 0.0f;
    int minutes = 0;
    void Update()
    {
        if (!LogOn() && !On() && !Tidy()) return;
        const int dt = lastUpdate < 0 ? 0 : AiMin(ai.frame - lastUpdate, 10 * SECOND);
        lastUpdate = ai.frame;
        if (Overflowing()) { if (overflowSince < 0) overflowSince = ai.frame; }
        else overflowSince = -1;
        const float sec = float(dt) / float(SECOND);
        if (BankFull(0.98f)) {
            fullSeconds += sec;
            overE += AiMax(0.0f, Spare()) * sec;
        }
        if (On() || Tidy()) {
            CCircuitDef@ d = ConvDef();
            if (d !is null) RefreshCells(d);
            if (On()) Pull();
            else SwapNatives();
        }
        if (ai.frame - minuteFrom >= 60 * SECOND) {
            minutes++;
            totalFull += fullSeconds; totalOver += overE;
            if (LogOn()) Report();
            fullSeconds = 0.0f; overE = 0.0f; minuteFrom = ai.frame;
        }
    }
    // finished T2 converters: on a block cell (within 4 elmo), near one (within 32: built off its cell), elsewhere
    string Placement(CCircuitDef@ d)
    {
        if (d is null) return "";
        int on = 0, near = 0, away = 0;
        array<Id>@ ids = ai.GetOwnedUnitIds();
        for (uint i = 0; i < ids.length(); ++i) {
            CCircuitUnit@ u = ai.GetTeamUnit(ids[i]);
            if (u is null || u.circuitDef !is d || u.GetBuildProgress() < 1.0f) continue;
            const AIFloat3 p = u.GetPos(ai.frame);
            float best = 1.0e9f;
            for (uint k = 0; k < allCells.length(); ++k) best = AiMin(best, MapHelpers::SqDist(p, allCells[k]));
            if (best <= 4.0f * 4.0f) on++; else if (best <= 32.0f * 32.0f) near++; else away++;
        }
        return " | placed " + on + " on cell " + near + " off cell " + away + " outside blocks";
    }
    void Report()
    {
        CCircuitDef@ d = ConvDef();
        const int standing = d is null ? 0 : d.count - aiBuilderMgr.GetUnfinishedCount(d);
        const int framed = d is null ? 0 : aiBuilderMgr.GetUnfinishedCount(d);
        const int queued = d is null ? 0 : aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::CONVERT), d);
        int inBlocks = 0;
        for (uint i = 0; i < cells.length(); ++i) if (cellState[i] == 2) inBlocks++;
        GenericHelpers::LogUtil(Tag() + "min " + minutes + " | E +" + int(aiEconomyMgr.energy.income) + " pull " + int(aiEconomyMgr.energy.pull)
            + " bank " + int(aiEconomyMgr.energy.current) + "/" + int(aiEconomyMgr.energy.storage)
            + " | full " + int(fullSeconds) + " s, over " + int(overE) + " E (" + int(overE / 60.0f) + "/s)"
            + " | total full " + int(totalFull) + " s, over " + int(totalOver) + " E"
            + " | T2 conv " + standing + " standing " + framed + " framed " + queued + " queued (+" + int(float(standing) * ConvMetal) + " M/s)"
            + " | blocks " + blocks + " (" + inBlocks + " of " + cells.length() + " in the last, " + blockFails + " cells failed, " + ordered + " ordered)" + Placement(d)
            + " | fusions " + FrontEcoLadder::Fusions() + " adv " + FrontEcoLadder::AdvFusions() + (FrontEcoLadder::FirstFusionStands() ? " (first fusion stands)" : "")
            + " own " + FrontEcoLadder::Done(UnitHelpers::GetFusionNameForSide(Global::AISettings::Side))
            + " geo " + FrontEcoLadder::Equivalents(FrontEcoLadder::GeoLike, "", true)
            + " | T2 ctors " + (UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2BotConstructors()) + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT2VehicleConstructors()))
            + " assist " + UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllFastAssistBots()) + " recruited " + recruits
            + " | mexes T1 " + T1MexesLeft() + " T2 " + FrontEcoLadder::Total(UnitHelpers::GetT2MexNameForSide(Global::AISettings::Side))
            + " | M +" + int(Economy::GetMinMetalIncomeLast10s()) + " bank " + int(aiEconomyMgr.metal.current)
            + (On() ? " | overflow " + OverflowFor() + " s" : " | converters off"), 1);
    }
}
