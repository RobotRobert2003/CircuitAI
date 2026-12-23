// Owner 2026-12-18 (Hellas Basin P12/P16): a SEA commander whose start is some
// way from the shore took the nearest water, a small pond on our side, built its
// opening tidals there and then retried a shipyard in the pond all game. The
// opening now marches to the nearest water body that matters for naval play.
//
// Body ranks (WaterTheatres bodies, 8-deep, 64-elmo cells):
//   2 = enemy territory touches it (enemy shore cells >= the theatre gate);
//   1 = a sea (not a pond) with no enemy shore;
//   0 = a pond with no enemy start in it: never an opening target.
// The target is the interior water cell of the best body nearest to the start,
// scored by distance (+ OpeningSeaFriendlyPenalty for rank 1), within
// OpeningSeaMaxMarch. No body in reach -> (-1,0,-1) and callers keep the old
// nearest-water behaviour. One O(water cells) pass per start, cached.
// Owner 2026-12-19 (test): commanders that marched to the north Hellas sea built
// 3 tidals and then retried a yard all game. Its near shore is only tidal-deep,
// and native CTerrainManager::CanBeBuiltAt vetoes every shipyard in a ship area
// under 16% of the map while a larger one exists (that sea is about 15%). Deep
// cells are now tried nearest first (up to MaxYardTests) and the first one where
// the T1 shipyard passes the native build test (4 facings) wins; if none fits in
// reach, the nearest candidate is kept (tidals still help).
namespace SeaOpeningWater {
    array<AIFloat3> starts;
    array<AIFloat3> targets;
    array<int> targetBodies;
    array<int> ranks;
    const uint MaxYardTests=1500; // nearest deep candidates given the native shipyard build test
    const float YardDepth=32.0f; // cell-centre depth pre-filter (shipyards: minwaterdepth 30)
    bool gaveUp=false; // the opening walk timed out: build where the commander stands

    bool Ready() {
        if (ranks.length()>0) return true;
        if (!WaterTheatres::analysed) {
            const array<AIFloat3> ours=Lanes::AllyStarts(), theirs=Lanes::EnemyStarts();
            if (ours.length()==0 || theirs.length()==0) return false;
            WaterTheatres::Analyse(ours,theirs);
            if (!WaterTheatres::analysed) return false;
        }
        ranks.resize(WaterTheatres::bodies.length());
        string text="";
        for (uint i=0;i<WaterTheatres::bodies.length();++i) {
            WaterTheatres::Body@ b=WaterTheatres::bodies[i];
            ranks[i]=-1;
            if (int(b.cells.length())<WaterTheatres::minCells) continue;
            const int gate=AiMax(4,int(b.shore.length()/20));
            ranks[i]=b.enemyShores>=gate ? 2 : b.pond ? 0 : 1;
            text+=" "+b.id+(b.pond ? "P" : "S")+"="+ranks[i];
        }
        GenericHelpers::LogUtil("[SEA][OpeningWater] body ranks"+text,1);
        return true;
    }
    int Rank(int body) {
        if (!Ready() || body<0 || body>=int(ranks.length())) return -1;
        return ranks[body];
    }
    bool Allowed(int body) { return Rank(body)>=1; }
    AIFloat3 Target(const AIFloat3 &in start, int &out body) {
        body=-1;
        for (uint i=0;i<starts.length();++i)
            if (starts[i].distance2D(start)<1.0f) { body=targetBodies[i]; return targets[i]; }
        if (!Ready()) return AIFloat3(-1,0,-1);
        const float limit=Global::RoleSettings::Sea::OpeningSeaMaxMarch;
        const float penalty=Global::RoleSettings::Sea::OpeningSeaFriendlyPenalty;
        float nearestAny=1.0e20f; AIFloat3 result(-1,0,-1);
        int nearestBody=-1;
        array<double> keys; array<AIFloat3> cells; array<int> cellBodies;
        float fallbackScore=1.0e20f; AIFloat3 fallback(-1,0,-1); int fallbackBody=-1;
        for (uint i=0;i<WaterTheatres::bodies.length();++i) {
            WaterTheatres::Body@ b=WaterTheatres::bodies[i];
            const int rank=i<ranks.length() ? ranks[i] : -1;
            if (rank<0) continue;
            for (uint j=0;j<b.cells.length();++j) {
                const int c=b.cells[j], x=c%WaterTheatres::width, z=c/WaterTheatres::width;
                if (WaterTheatres::At(x-1,z)!=b.id || WaterTheatres::At(x+1,z)!=b.id
                    || WaterTheatres::At(x,z-1)!=b.id || WaterTheatres::At(x,z+1)!=b.id) continue;
                const AIFloat3 p=WaterTheatres::Pos(c);
                const float d=p.distance2D(start);
                if (d<nearestAny) { nearestAny=d; nearestBody=b.id; }
                if (rank<1 || d>limit) continue;
                const float score=d+(rank==1 ? penalty : 0.0f);
                if (score<fallbackScore) { fallbackScore=score; fallback=p; fallbackBody=b.id; }
                // Shipyards need 30 deep (BAR minwaterdepth); only deep cells reach the build test.
                if (aiBattle.Height(p)>-YardDepth) continue;
                // Key = whole score, then the cell's list index: sorts nearest first.
                keys.insertLast(double(int(score))*65536.0+double(cells.length()));
                cells.insertLast(p); cellBodies.insertLast(b.id);
            }
        }
        const CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT1ShipyardForSide(Global::AISettings::Side));
        keys.sortAsc();
        int fit=-1; uint tested=0;
        for (uint k=0;k<keys.length() && tested<MaxYardTests && fit<0 && yard !is null;++k) {
            const int i=int(keys[k]-floor(keys[k]/65536.0)*65536.0);
            ++tested;
            for (int f=0;f<4;++f)
                if (aiTerrainMgr.BuildableFraction(yard,cells[i],0.0f,0.0f,f)>=1.0f) { fit=i; break; }
        }
        if (fit>=0) { result=cells[fit]; body=cellBodies[fit]; }
        else { result=fallback; body=fallbackBody; }
        starts.insertLast(start); targets.insertLast(result); targetBodies.insertLast(body);
        if (start.distance2D(Global::Map::StartPos)<1.0f)
            GenericHelpers::LogUtil("[SEA][OpeningWater] start="+int(start.x)+","+int(start.z)
                +" target body="+body+" rank="+Rank(body)
                +" at="+int(result.x)+","+int(result.z)
                +" march="+(result.x>=0 ? int(result.distance2D(start)) : -1)
                +" yardFits="+(fit>=0)+" tested="+tested+"/"+keys.length()
                +" nearest body="+nearestBody+" rank="+Rank(nearestBody)+" at "+int(nearestAny),1);
        return result;
    }
    int Body(const AIFloat3 &in start) {
        int body=-1;
        Target(start,body);
        return body;
    }
}
