#include "sea_economy.as"
#include "sea_eco_pad.as"

// SEA owns policy/state; the native reservation layer owns the pins.
namespace SeaEcoLayout {
    class Block {
        int zone=0, group=0, fusion=-1;
        int fusionBand=0, converterBand=0, facing=0;
        float halfAcross=0, halfAlong=0;
        // D-344: converter annexes beside a full block (zone ids), within the
        // block's nano reach. Bounded by ConverterAnnexes.
        array<int> annex;
        bool active=false, wantsFusion=false;
        // Owner 2026-12-15: 0 = the D-343 template behind the harbor, 1 = the
        // compact strip, 2 = the compact square (CompactTemplate); nanos = its turrets.
        int shape=0, nanos=9;
        AIFloat3 centre, harbor;
        float half=320.0f;
    }
    array<Block@> blocks;
    dictionary exits;
    int direction=0, cursor=0, nextSearch=0;
    bool ready=false;
    void Save(uint i) {
        Block@ b=blocks[i]; const string key="sea.eco."+i;
        aiTerrainMgr.SetLayoutInt(key+".zone",b.zone);
        aiTerrainMgr.SetLayoutInt(key+".half",int(b.half));
        aiTerrainMgr.SetLayoutInt(key+".group",b.group);
        aiTerrainMgr.SetLayoutInt(key+".fusion",b.fusion);
        aiTerrainMgr.SetLayoutInt(key+".fusionBand",b.fusionBand);
        aiTerrainMgr.SetLayoutInt(key+".converterBand",b.converterBand);
        aiTerrainMgr.SetLayoutInt(key+".facing",b.facing);
        aiTerrainMgr.SetLayoutInt(key+".halfAcross",int(b.halfAcross));
        aiTerrainMgr.SetLayoutInt(key+".halfAlong",int(b.halfAlong));
        aiTerrainMgr.SetLayoutInt(key+".active",b.active ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(key+".wantsFusion",b.wantsFusion ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(key+".shape",b.shape);
        aiTerrainMgr.SetLayoutInt(key+".nanos",b.nanos);
        aiTerrainMgr.SetLayoutInt(key+".annex",int(b.annex.length()));
        for (uint a=0;a<b.annex.length();++a) aiTerrainMgr.SetLayoutInt(key+".annex."+a,b.annex[a]);
        aiTerrainMgr.SetLayoutInt(key+".x",int(b.centre.x)); aiTerrainMgr.SetLayoutInt(key+".z",int(b.centre.z));
        aiTerrainMgr.SetLayoutInt(key+".hx",int(b.harbor.x)); aiTerrainMgr.SetLayoutInt(key+".hz",int(b.harbor.z));
        aiTerrainMgr.SetLayoutInt("sea.eco.count",int(blocks.length()));
        aiTerrainMgr.SetLayoutInt("sea.eco.facing",direction);
    }
    void Reset() {
        ready=false; blocks.resize(0); exits.deleteAll(); cursor=0; nextSearch=0; backoff=10; dynamic=false; dynamicCursor=0;
        templateCursor=0; nextTemplate=0; failedSweeps=0; SeaEcoPad::Reset();
    }
    void Init() {
        if (ready) return;
        ready=true;
        AIFloat3 enemy=LayoutHelpers::TerrainCentre();
        array<AIFloat3> starts=Lanes::EnemyStarts();
        if (starts.length()>0) {
            enemy=AIFloat3(0,0,0);
            for (uint i=0;i<starts.length();++i) enemy=enemy+starts[i];
            enemy=enemy/float(starts.length());
        }
        direction=aiTerrainMgr.GetLayoutInt("sea.eco.facing",LayoutHelpers::FacingToward(Global::Map::StartPos,enemy));
        for (int i=0;i<aiTerrainMgr.GetLayoutInt("sea.eco.count",0);++i) {
            const string key="sea.eco."+i;
            Block b; b.zone=aiTerrainMgr.GetLayoutInt(key+".zone",0); b.group=aiTerrainMgr.GetLayoutInt(key+".group",0);
            b.half=float(aiTerrainMgr.GetLayoutInt(key+".half",320));
            b.fusion=aiTerrainMgr.GetLayoutInt(key+".fusion",-1); b.active=aiTerrainMgr.GetLayoutInt(key+".active",0)!=0;
            b.fusionBand=aiTerrainMgr.GetLayoutInt(key+".fusionBand",0);
            b.converterBand=aiTerrainMgr.GetLayoutInt(key+".converterBand",0);
            b.facing=aiTerrainMgr.GetLayoutInt(key+".facing",direction);
            b.halfAcross=float(aiTerrainMgr.GetLayoutInt(key+".halfAcross",0));
            b.halfAlong=float(aiTerrainMgr.GetLayoutInt(key+".halfAlong",0));
            b.wantsFusion=aiTerrainMgr.GetLayoutInt(key+".wantsFusion",0)!=0;
            b.shape=aiTerrainMgr.GetLayoutInt(key+".shape",0);
            b.nanos=aiTerrainMgr.GetLayoutInt(key+".nanos",9);
            for (int a=0;a<aiTerrainMgr.GetLayoutInt(key+".annex",0);++a) {
                const int z=aiTerrainMgr.GetLayoutInt(key+".annex."+a,0); if (z>0) b.annex.insertLast(z);
            }
            b.centre=AIFloat3(float(aiTerrainMgr.GetLayoutInt(key+".x",0)),0,float(aiTerrainMgr.GetLayoutInt(key+".z",0)));
            b.harbor=AIFloat3(float(aiTerrainMgr.GetLayoutInt(key+".hx",0)),0,float(aiTerrainMgr.GetLayoutInt(key+".hz",0)));
            blocks.insertLast(b);
        }
    }
    bool Managed(const CCircuitDef@ d) {
        if (d is null) return false;
        const string name=d.GetName(), side=UnitHelpers::GetSideForUnitName(name);
        return name==UnitHelpers::GetNavalFusionNameForSide(side)
            || name==UnitHelpers::GetNavalEnergyConverterNameForSide(side)
            || name==UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side);
    }
    float Project(const AIFloat3 &in p, const AIFloat3 &in origin, int facing) {
        if (facing==1) return p.x-origin.x;
        if (facing==2) return origin.z-p.z;
        if (facing==3) return origin.x-p.x;
        return p.z-origin.z;
    }
    float Along(const AIFloat3 &in p, const AIFloat3 &in origin) { return Project(p,origin,direction); }
    bool Rear(Block@ b, CCircuitDef@ fusion, int slot) {
        const AIFloat3 p=aiTerrainMgr.GetReservationPos(slot);
        const int depth=(aiTerrainMgr.GetReservationFacing(slot)%2==direction%2) ? fusion.GetFootprintZ() : fusion.GetFootprintX();
        return SeaMath::RearFootprint(Along(p,b.harbor),float(depth)*8.0f,64.0f);
    }
    AIFloat3 Harbor() {
        CCircuitUnit@ primary=Factory::primaryT1Shipyard;
        if (primary !is null && ai.GetTeamUnit(primary.id) is primary
            && primary.GetBuildProgress()>=1 && UnitHelpers::IsT1Shipyard(primary.circuitDef.GetName()))
            return primary.GetPos(ai.frame);
        AIFloat3 nearest(-1,0,-1); float distance=1e30f;
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ factory=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (factory is null || factory.GetBuildProgress()<1
                || !UnitHelpers::IsT1Shipyard(factory.circuitDef.GetName())) continue;
            const AIFloat3 at=factory.GetPos(ai.frame);
            const float candidate=MapHelpers::SqDist(at,Global::Map::StartPos);
            if (candidate<distance) { distance=candidate; nearest=at; }
        }
        if (nearest.x>=0) return nearest;
        // Before the opening yard finishes, use the nearest reserved home berth.
        distance=1e30f;
        for (uint i=0;i<SeaLayout::berths.length();++i) {
            SeaLayout::Berth@ berth=SeaLayout::berths[i];
            if (berth.slot<0 || berth.retired) continue;
            const float candidate=MapHelpers::SqDist(berth.centre,Global::Map::StartPos);
            if (candidate<distance) { distance=candidate; nearest=berth.centre; }
        }
        return nearest;
    }
    int exhaustedLog=-100000;
    // D-343: false = the planned block behind the harbor (D-062 geometry);
    // true = rings around the shipyard with a shrinking block. Not saved: a
    // load restarts from the planned geometry, which is the same search.
    bool dynamic=false; int dynamicCursor=0;
    int backoff=10; // KI-658: seconds before the next full sweep after one fails
    // KI-657: why candidates failed in the current sweep, logged when a sweep
    // is exhausted (once a minute). dry, threat, forward, zone, band, fusion,
    // rear, reach, path. O(1) per candidate.
    array<int> failures={0,0,0,0,0,0,0,0,0};
    string FailureSummary() {
        const array<string> names={"dry","threat","forward","zone","band","fusion","rear","reach","path"};
        string text="";
        for (uint i=0;i<names.length();++i) { text+=" "+names[i]+"="+failures[i]; failures[i]=0; }
        return text;
    }
    // One candidate block: zone, n x n nano band, fusion behind the harbor,
    // every nano inside the fusion's assist reach, and the flagship still able
    // to leave every yard (no new SeaLayout::NewlyBlocked bit). Releases on any failure.
    bool TryBlock(const AIFloat3 &in p, const AIFloat3 &in harbor, CCircuitDef@ nano, CCircuitDef@ fusion, int n, bool shrunk) {
        if (aiBattle.Height(p)>=0) { ++failures[0]; return false; }
        if (aiBattle.SurfThreat(p)>Global::RoleSettings::Sea::HarborMaxThreat) { ++failures[1]; return false; }
        const float depth=float(nano.GetFootprintZ()*n)*16.0f;
        const float half=AiMax(shrunk ? 240.0f : 320.0f,depth*.5f+192.0f);
        // KI-658: the n x n turret band must stand on wholly free ground, so
        // test that rectangle read-only first (O(band cells), no reservation,
        // no log). Most failing candidates used to reserve a zone, lay a band
        // and release both.
        if (!aiTerrainMgr.CanReserveArea(p,direction,float(nano.GetFootprintX()*n)*8.0f,depth*.5f)) { ++failures[4]; return false; }
        SeaLayout::PathState@ paths=SeaLayout::Baseline(harbor); // D-343: before this candidate reserves
        Block b; b.centre=p; b.harbor=harbor; b.half=half;
        // D-343: a zone touching a teammate's reservation shrinks until it no
        // longer does, instead of being refused; it never covers allied ground.
        b.zone=Global::RoleSettings::Sea::ZoneAroundAllies ? aiTerrainMgr.ReserveZoneAroundAllies(p,direction,half,half)
            : aiTerrainMgr.ReserveZone(p,direction,half,half,false);
        if (b.zone<=0) { ++failures[3]; return false; }
        b.group=aiTerrainMgr.LayBand(b.zone,nano,LayoutHelpers::Offset(p,direction,0,depth*.5f),direction,n,n,0,false,true,false,0);
        if (b.group>0 && aiTerrainMgr.GetGroupCount(b.group,false)==n*n)
            b.fusion=aiTerrainMgr.PackNearGroup(b.zone,fusion,b.group,direction,
                LayoutHelpers::Offset(p,direction,0,-half*.7f),nano.GetBuildDistance()*.8f,0,0);
        int reason=-1;
        if (b.group<=0 || aiTerrainMgr.GetGroupCount(b.group,false)!=n*n) reason=4;
        else if (b.fusion<0) reason=5;
        else if (!Rear(b,fusion,b.fusion)) reason=6;
        else if (aiTerrainMgr.CountGroupSlotsWithin(b.group,aiTerrainMgr.GetReservationPos(b.fusion),nano.GetBuildDistance())<n*n) reason=7;
        else if (SeaLayout::NewlyBlocked(paths,harbor)) reason=8;
        if (reason>=0) { ++failures[reason]; aiTerrainMgr.ReleaseZone(b.zone); return false; }
        blocks.insertLast(b); SeaLayout::geometryFrame=-1; SeaLayout::Invalidate(); Save(blocks.length()-1);
        GenericHelpers::LogUtil("[SEA][EcoBlock] planned"+(shrunk || dynamic ? " dynamic" : "")+" centre="+int(p.x)+","+int(p.z)+" harbor="+int(harbor.x)+","+int(harbor.z)
            +" facing="+direction+" turrets="+(n*n)+" fusion="+b.fusion,1);
        dynamic=false; dynamicCursor=0; backoff=10;
        return true;
    }

    // The script footprint is half-cell X/Z. Rotate the exact centre spacing
    // with the facing instead of mixing native legacy spacing on one axis.
    int TemplateBand(int zone, CCircuitDef@ d, const AIFloat3 &in front, int facing, int cols, int rows) {
        const float x=float(facing%2==0 ? d.GetFootprintX() : d.GetFootprintZ())*16.0f;
        const float z=float(facing%2==0 ? d.GetFootprintZ() : d.GetFootprintX())*16.0f;
        int group=0;
        for (int r=0;r<rows;++r) for (int c=0;c<cols;++c) {
            const AIFloat3 line=LayoutHelpers::Offset(front,facing,
                (float(c)-float(cols-1)*.5f)*x,
                -float(r)*z);
            group=aiTerrainMgr.LayBand(zone,d,line,facing,1,1,0,true,true,false,group);
        }
        return group;
    }
    class TemplateShape {
        int fusionRows;
        float width, depth, nanoWidth, nanoDepth, converterWidth, converterDepth, fusionWidth, fusionDepth;
        TemplateShape(CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion, int rows, int facing) {
            fusionRows=rows;
            const float nanoAcross=float(facing%2==0 ? nano.GetFootprintX() : nano.GetFootprintZ());
            const float nanoAlong=float(facing%2==0 ? nano.GetFootprintZ() : nano.GetFootprintX());
            const float converterAcross=float(facing%2==0 ? converter.GetFootprintX() : converter.GetFootprintZ());
            const float converterAlong=float(facing%2==0 ? converter.GetFootprintZ() : converter.GetFootprintX());
            const float fusionAcross=float(facing%2==0 ? fusion.GetFootprintX() : fusion.GetFootprintZ());
            const float fusionAlong=float(facing%2==0 ? fusion.GetFootprintZ() : fusion.GetFootprintX());
            nanoWidth=48.0f*nanoAcross; nanoDepth=48.0f*nanoAlong;
            converterWidth=32.0f*converterAcross; converterDepth=32.0f*converterAlong;
            fusionWidth=32.0f*fusionAcross; fusionDepth=16.0f*fusionAlong*float(rows);
            width=AiMax(nanoWidth,AiMax(converterWidth,fusionWidth)); depth=nanoDepth+converterDepth+fusionDepth;
        }
    }
    array<int> templateFailures={0,0,0,0,0,0,0,0,0,0};
    void TemplateFailure(int reason) { if (reason>=0 && reason<int(templateFailures.length())) ++templateFailures[reason]; }
    void ResetTemplateFailures() { for (uint i=0;i<templateFailures.length();++i) templateFailures[i]=0; }
    string TemplateFailureSummary() {
        const array<string> names={"site","envelope","zone","converter","nano","fusion","active","assist","reach","path"};
        string text="";
        for (uint i=0;i<names.length();++i) text+=" "+names[i]+"="+templateFailures[i];
        return text;
    }
    bool TryTemplate(const AIFloat3 &in p, const AIFloat3 &in harbor, int facing, int body, CCircuitUnit@ builder,
        CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion, const TemplateShape &in shape) {
        const float width=shape.width, depth=shape.depth;
        const float strategicHalf=(direction%2==facing%2 ? depth : width)*.5f;
        if (Along(p,harbor)+strategicHalf>-64.0f || aiBattle.Height(p)>=0 || (body>=0 && aiBattle.WaterBody(p,false)!=body)
            || aiBattle.SurfThreat(p)>Global::RoleSettings::Sea::HarborMaxThreat) {
            TemplateFailure(0); return false;
        }
        if (!aiTerrainMgr.CanReserveArea(p,facing,width*.5f,depth*.5f)) {
            if (SeaLayout::ClearTidalsForEconomy(builder,p,facing,width*.5f,depth*.5f)>0) {
                clearingTemplate=p; clearingFacing=facing; clearingBody=body;
            }
            TemplateFailure(1); return false;
        }
        SeaLayout::PathState@ paths=SeaLayout::Baseline(harbor);
        Block b; b.centre=p; b.harbor=harbor; b.facing=facing; b.half=strategicHalf; b.halfAcross=width*.5f;
        b.halfAlong=depth*.5f;
        b.zone=aiTerrainMgr.ReserveZone(p,facing,width*.5f,depth*.5f,false);
        if (b.zone<=0) { TemplateFailure(2); return false; }
        const float nanoFront=depth*.5f-shape.converterDepth, fusionFront=nanoFront-shape.nanoDepth;
        b.converterBand=TemplateBand(b.zone,converter,LayoutHelpers::Offset(p,facing,(shape.converterWidth-width)*.5f,depth*.5f),facing,2,2);
        b.group=TemplateBand(b.zone,nano,LayoutHelpers::Offset(p,facing,(shape.nanoWidth-width)*.5f,nanoFront),facing,3,3);
        b.fusionBand=TemplateBand(b.zone,fusion,LayoutHelpers::Offset(p,facing,(shape.fusionWidth-width)*.5f,fusionFront),facing,2,shape.fusionRows);
        const bool converterFits=b.converterBand>0
            && aiTerrainMgr.GetGroupCount(b.converterBand,false)==4;
        const bool nanoFits=b.group>0 && aiTerrainMgr.GetGroupCount(b.group,false)==9;
        const bool fusionFits=b.fusionBand>0
            && aiTerrainMgr.GetGroupCount(b.fusionBand,false)==2*shape.fusionRows;
        const bool activeFits=aiTerrainMgr.GetZoneActivationState(b.zone)==0;
        bool fits=converterFits && nanoFits && fusionFits && activeFits;
        if (!converterFits) TemplateFailure(3);
        else if (!nanoFits) TemplateFailure(4);
        else if (!fusionFits) TemplateFailure(5);
        else if (!activeFits) TemplateFailure(6);
        // The outer corners of the reactor band are farthest from the caretakers.
        for (int col=0;col<2 && fits;++col) {
            const AIFloat3 target=LayoutHelpers::Offset(p,facing,(shape.fusionWidth-width)*.5f+float(2*col-1)*shape.fusionWidth*.25f,
                fusionFront-shape.fusionDepth+8.0f*float(fusion.GetFootprintZ()));
            if (fits && aiTerrainMgr.CountGroupSlotsWithin(b.group,target,nano.GetBuildDistance())==0) {
                fits=false; TemplateFailure(7);
            }
        }
        if (builder !is null && fits) {
            fits=fits && aiTerrainMgr.NextReachableSlot(builder,fusion,b.zone,b.fusionBand,2*shape.fusionRows)>=0
                && aiTerrainMgr.NextReachableSlot(builder,converter,b.zone,b.converterBand,4)>=0;
            if (!fits) TemplateFailure(8);
        }
        if (fits && SeaLayout::NewlyBlocked(paths,harbor)) {
            fits=false; TemplateFailure(9);
        }
        if (!fits) {
            aiTerrainMgr.ReleaseZone(b.zone); return false;
        }
        blocks.insertLast(b); SeaLayout::geometryFrame=-1; SeaLayout::Invalidate(); Save(blocks.length()-1);
        GenericHelpers::LogUtil("[SEA][EcoBlock] template centre="+int(p.x)+","+int(p.z)+" team="+ai.teamId+" facing="+facing
            +" nanos=9 converters=4 fusions="+(2*shape.fusionRows)+" zone="+b.zone,1);
        return true;
    }
    int templateCursor=0, nextTemplate=0, compactDiag=0;
    dictionary compactWhy;  // first refusal reason of each refused footprint test, per sweep
    // Full template sweeps that found no site (SeaEcoPad fires its fallback after Sea::EcoPadAfterSweeps).
    int failedSweeps=0;
    AIFloat3 clearingTemplate(-1,0,-1);
    int clearingFacing=-1, clearingBody=-1;
    // Owner 2026-12-15 (narrow sea spawns): the compact T2 blueprints. Every
    // one holds 4 naval fusions, 8 advanced naval converters and 8 (strip) or
    // 9 (square) naval turrets, 16 elmos apart, and at least
    // Sea::CompactReachShare of its turrets reach every fusion and converter.
    // Measured offline on the real maps: strip 592x304 (8/8 turrets reach all,
    // worst 381 elmos), square 432x416 (9/9, worst 351).
    // Footprints are in 16-elmo units (TemplateShape's half-cell rule).
    float AcrossOf(CCircuitDef@ d, int facing) { return float(facing%2==0 ? d.GetFootprintX() : d.GetFootprintZ())*16.0f; }
    float AlongOf(CCircuitDef@ d, int facing) { return float(facing%2==0 ? d.GetFootprintZ() : d.GetFootprintX())*16.0f; }
    class CompactItem {
        int kind; float across, along; // kind 0 converter, 1 fusion, 2 turret
        CompactItem(int k, float a, float l) { kind=k; across=a; along=l; }
    }
    class CompactShape {
        int kind=0, nanos=0;
        float halfAcross=0, halfAlong=0;
        array<CompactItem@> items;
    }
    CompactShape@ Compact(int kind, CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion, int facing) {
        CompactShape s; s.kind=kind;
        const float gap=16.0f;
        const float cA=AcrossOf(converter,facing), cL=AlongOf(converter,facing);
        const float fA=AcrossOf(fusion,facing), fL=AlongOf(fusion,facing);
        const float nA=AcrossOf(nano,facing), nL=AlongOf(nano,facing);
        if (kind==1) {
            // Strip: C C F F C C / 4x2 turrets / C C F F C C.
            const array<int> row={0,0,1,1,0,0};
            float width=gap*5.0f;
            for (uint i=0;i<row.length();++i) width+=row[i]==1 ? fA : cA;
            const float rowAlong=AiMax(cL,fL);
            const float tg=AiMax(0.0f,Global::RoleSettings::Sea::CompactTurretGap); // owner 2026-12-18: tight turrets
            const float by=(2.0f*nL+tg)*.5f+gap+rowAlong*.5f;
            for (int sign=-1;sign<=1;sign+=2) {
                float x=-width*.5f;
                for (uint i=0;i<row.length();++i) {
                    const float w=row[i]==1 ? fA : cA;
                    s.items.insertLast(CompactItem(row[i],x+w*.5f,float(sign)*by)); x+=w+gap;
                }
            }
            for (int r=0;r<2;++r) for (int c=0;c<4;++c)
                s.items.insertLast(CompactItem(2,(float(c)-1.5f)*(nA+tg),(float(r)-.5f)*(nL+tg)));
            s.nanos=8;
            s.halfAcross=AiMax(width*.5f,(4.0f*nA+3.0f*tg)*.5f); s.halfAlong=by+rowAlong*.5f;
        } else {
            // Square: a ring of 12 slots (fusions mid-side, converters at the
            // corners and beside them) round a 3x3 turret block.
            const float pitch=AiMax(AiMax(cA,cL),AiMax(fA,fL))+gap;
            const array<float> cx={-1.5f,-.5f,.5f,1.5f,1.5f,1.5f,1.5f,.5f,-.5f,-1.5f,-1.5f,-1.5f};
            const array<float> cz={-1.5f,-1.5f,-1.5f,-1.5f,-.5f,.5f,1.5f,1.5f,1.5f,1.5f,.5f,-.5f};
            const array<int> kinds={0,1,0,0,1,0,0,1,0,0,1,0};
            for (uint i=0;i<kinds.length();++i) s.items.insertLast(CompactItem(kinds[i],cx[i]*pitch,cz[i]*pitch));
            // Owner 2026-12-18: the 3x3 turret grid is packed tight (CompactTurretGap, was 32).
            const float q=AiMax(nA,nL)+AiMax(0.0f,Global::RoleSettings::Sea::CompactTurretGap);
            for (int r=-1;r<=1;++r) for (int c=-1;c<=1;++c) s.items.insertLast(CompactItem(2,float(c)*q,float(r)*q));
            s.nanos=9;
            s.halfAcross=1.5f*pitch+AiMax(cA,fA)*.5f; s.halfAlong=1.5f*pitch+AiMax(cL,fL)*.5f;
        }
        return s;
    }
    // Owner 2026-12-15 (8 Horses: the rigid strip and square found no flat,
    // free seabed): any arrangement of 4 fusions, 8 converters and 8-9 turrets
    // with 80% of the turrets reaching every fusion and converter. Turrets on
    // a 3x3 grid (pitch = turret + CompactTurretGap, 0 = touching) round p, then fusions, then converters
    // on a 32-elmo lattice nearest p first, out to CompactClusterRadius
    // (centre distance, so every turret within 113 of p reaches every piece
    // within 287; TryCompact recounts the reach). Each spot: depth for its
    // def, 16-elmo gaps to the pieces taken, then CanReserveBuilding. At most
    // ~410 lattice points and 160 footprint tests. Null when short.
    string ShapeName(int kind) { return kind==1 ? "strip" : kind==2 ? "square" : "cluster"; }
    CompactShape@ Cluster(const AIFloat3 &in p, int facing, CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion) {
        CompactShape s; s.kind=3;
        array<float> ta, tl, ha, hl;
        int tests=0;
        // Owner 2026-12-18: tight 3x3 turret grid (CompactTurretGap, was 32).
        const float q=AiMax(AlongOf(nano,facing),AcrossOf(nano,facing))+AiMax(0.0f,Global::RoleSettings::Sea::CompactTurretGap);
        for (int r=-1;r<=1;++r) for (int c=-1;c<=1;++c) {
            const float a=float(c)*q, l=float(r)*q;
            const AIFloat3 x=LayoutHelpers::Offset(p,facing,a,l);
            if (aiBattle.Height(x)>=-12.0f) continue;
            ++tests; if (!aiTerrainMgr.CanReserveBuilding(nano,x,facing)) continue;
            s.items.insertLast(CompactItem(2,a,l));
            ta.insertLast(a); tl.insertLast(l); ha.insertLast(AcrossOf(nano,facing)*.5f); hl.insertLast(AlongOf(nano,facing)*.5f);
        }
        if (s.items.length()<8) return null;
        s.nanos=int(s.items.length());
        const float reach=Global::RoleSettings::Sea::CompactClusterRadius;
        array<float> la, ll;
        for (float a=-reach;a<=reach;a+=32.0f) for (float l=-reach;l<=reach;l+=32.0f)
            if (a*a+l*l<=reach*reach) { la.insertLast(a); ll.insertLast(l); }
        // nearest first (insertion sort on squared radius; ~410 points)
        for (uint i=1;i<la.length();++i) {
            const float a=la[i], l=ll[i], d=a*a+l*l; int j=int(i)-1;
            while (j>=0 && la[j]*la[j]+ll[j]*ll[j]>d) { la[j+1]=la[j]; ll[j+1]=ll[j]; --j; }
            la[j+1]=a; ll[j+1]=l;
        }
        for (int kind=1;kind>=0;--kind) {
            CCircuitDef@ d=kind==1 ? fusion : converter;
            const int want=kind==1 ? 4 : 8;
            const float hA=AcrossOf(d,facing)*.5f, hL=AlongOf(d,facing)*.5f, deep=kind==1 ? -26.0f : -16.0f;
            int got=0;
            for (uint i=0;i<la.length() && got<want && tests<160;++i) {
                bool clear=true;
                for (uint k=0;k<ta.length() && clear;++k)
                    if (abs(la[i]-ta[k])<hA+ha[k]+16.0f && abs(ll[i]-tl[k])<hL+hl[k]+16.0f) clear=false;
                if (!clear) continue;
                const AIFloat3 x=LayoutHelpers::Offset(p,facing,la[i],ll[i]);
                if (aiBattle.Height(x)>=deep) continue;
                ++tests; if (!aiTerrainMgr.CanReserveBuilding(d,x,facing)) continue;
                s.items.insertLast(CompactItem(kind,la[i],ll[i]));
                ta.insertLast(la[i]); tl.insertLast(ll[i]); ha.insertLast(hA); hl.insertLast(hL);
                ++got;
            }
            if (got<want) return null;
        }
        for (uint k=0;k<ta.length();++k) {
            s.halfAcross=AiMax(s.halfAcross,abs(ta[k])+ha[k]);
            s.halfAlong=AiMax(s.halfAlong,abs(tl[k])+hl[k]);
        }
        return s;
    }
    bool TryCompact(const AIFloat3 &in p, const AIFloat3 &in harbor, int facing, int body, CCircuitUnit@ builder,
        CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion, CompactShape@ s) {
        if (aiBattle.Height(p)>=0 || (body>=0 && aiBattle.WaterBody(p,false)!=body)
            || aiBattle.SurfThreat(p)>Global::RoleSettings::Sea::HarborMaxThreat) {
            TemplateFailure(0); return false;
        }
        // Played 2026-12-15 (8 Horses): a wet centre still left pieces on the
        // shore, and the whole-envelope free test refused nearly every site of
        // the narrow channels. Every piece 12+ deep first (cheap; floating
        // converters refused 6-9 deep water), then every footprint alone
        // (terrain, free cells and zones, factory exit lanes, the engine's own
        // ground test), at most 12 such shapes a call; the zone then claims
        // only the free cells between them (ReserveZone).
        // (unit defs: naval fusions need 25 deep, advanced naval converters 15.)
        for (uint i=0;i<s.items.length();++i)
            if (aiBattle.Height(LayoutHelpers::Offset(p,facing,s.items[i].across,s.items[i].along))
                >=(s.items[i].kind==1 ? -26.0f : s.items[i].kind==0 ? -16.0f : -12.0f)) { TemplateFailure(0); return false; }
        ++compactMedium;
        for (uint i=0;i<s.items.length();++i) {
            CompactItem@ it=s.items[i];
            CCircuitDef@ d=it.kind==0 ? converter : it.kind==1 ? fusion : nano;
            const AIFloat3 q=LayoutHelpers::Offset(p,facing,it.across,it.along);
            if (!aiTerrainMgr.CanReserveBuilding(d,q,facing)) {
                TemplateFailure(1);
                // What refuses it (CanReserveBuilding's order; empty = the engine's ground test).
                array<int> none; string allies;
                string why=aiTerrainMgr.ClearedReserveBlock(d,q,facing,none,false,allies);
                if (why.isEmpty()) why="engine-ground";
                const int cut=why.findFirst(" ");
                const string key=cut>0 ? why.substr(0,cut) : why;
                int64 n=0; compactWhy.get(key,n); compactWhy.set(key,n+1);
                if (compactDiag<10) {
                    ++compactDiag;
                    GenericHelpers::LogUtil("[SEA][EcoBlock] compact piece refused "+(it.kind==0 ? "C" : it.kind==1 ? "F" : "N")
                        +"@"+int(q.x)+","+int(q.z)+" h="+int(aiBattle.Height(q))+" shape="+ShapeName(s.kind)
                        +" centre="+int(p.x)+","+int(p.z)+" why="+why+(allies.isEmpty() ? "" : " allies="+allies),1);
                }
                return false;
            }
        }
        ++compactHeavy;
        SeaLayout::PathState@ paths=SeaLayout::Baseline(harbor);
        Block b; b.centre=p; b.harbor=harbor; b.facing=facing; b.shape=s.kind; b.nanos=s.nanos;
        b.halfAcross=s.halfAcross; b.halfAlong=s.halfAlong;
        b.half=direction%2==facing%2 ? s.halfAlong : s.halfAcross;
        b.zone=aiTerrainMgr.ReserveZone(p,facing,s.halfAcross,s.halfAlong,false);
        if (b.zone<=0) { TemplateFailure(2); return false; }
        for (uint i=0;i<s.items.length();++i) {
            CompactItem@ it=s.items[i];
            CCircuitDef@ d=it.kind==0 ? converter : it.kind==1 ? fusion : nano;
            const AIFloat3 q=LayoutHelpers::Offset(p,facing,it.across,it.along);
            const AIFloat3 front=LayoutHelpers::Offset(q,facing,0,AlongOf(d,facing)*.5f);
            if (it.kind==0) b.converterBand=aiTerrainMgr.LayBand(b.zone,d,front,facing,1,1,0,true,true,false,b.converterBand);
            else if (it.kind==1) b.fusionBand=aiTerrainMgr.LayBand(b.zone,d,front,facing,1,1,0,true,true,false,b.fusionBand);
            else b.group=aiTerrainMgr.LayBand(b.zone,d,front,facing,1,1,0,true,true,false,b.group);
        }
        const int reach=aiTerrainMgr.CountGroupSlotsReachingGroups(b.group,b.converterBand,b.fusionBand,nano.GetBuildDistance());
        const int needed=int(ceil(float(s.nanos)*Global::RoleSettings::Sea::CompactReachShare-.001f));
        int reason=-1;
        if (b.converterBand<=0 || aiTerrainMgr.GetGroupCount(b.converterBand,false)!=8) reason=3;
        else if (b.group<=0 || aiTerrainMgr.GetGroupCount(b.group,false)!=s.nanos) reason=4;
        else if (b.fusionBand<=0 || aiTerrainMgr.GetGroupCount(b.fusionBand,false)!=4) reason=5;
        else if (aiTerrainMgr.GetZoneActivationState(b.zone)!=0) reason=6;
        else if (reach<needed) reason=7;
        else if (builder !is null && (aiTerrainMgr.NextReachableSlot(builder,fusion,b.zone,b.fusionBand,4)<0
            || aiTerrainMgr.NextReachableSlot(builder,converter,b.zone,b.converterBand,8)<0)) reason=8;
        else if (SeaLayout::NewlyBlocked(paths,harbor)) reason=9;
        if (reason>=0) {
            TemplateFailure(reason); aiTerrainMgr.ReleaseZone(b.zone);
            if (reason<=5 && compactDiag<8) {
                // Which item would not lay: each footprint tested alone once the zone is gone
                // (terrain, free cells, factory exit lanes, engine ground test).
                ++compactDiag;
                string row="";
                for (uint i=0;i<s.items.length();++i) {
                    CompactItem@ it=s.items[i];
                    CCircuitDef@ d=it.kind==0 ? converter : it.kind==1 ? fusion : nano;
                    const AIFloat3 q=LayoutHelpers::Offset(p,facing,it.across,it.along);
                    if (!aiTerrainMgr.CanReserveBuilding(d,q,facing))
                        row+=" "+(it.kind==0 ? "C" : it.kind==1 ? "F" : "N")+"@"+int(q.x)+","+int(q.z)+"h"+int(aiBattle.Height(q));
                }
                GenericHelpers::LogUtil("[SEA][EcoBlock] compact probe "+ShapeName(s.kind)+" centre="+int(p.x)+","+int(p.z)
                    +" facing="+facing+" reason="+reason+" conv="+aiTerrainMgr.GetGroupCount(b.converterBand,false)
                    +" refused:"+(row.isEmpty() ? " none alone" : row),1);
            }
            return false;
        }
        blocks.insertLast(b); SeaLayout::geometryFrame=-1; SeaLayout::Invalidate(); Save(blocks.length()-1);
        GenericHelpers::LogUtil("[SEA][EcoBlock] compact "+ShapeName(s.kind)+" centre="+int(p.x)+","+int(p.z)
            +" team="+ai.teamId+" facing="+facing+" nanos="+s.nanos+" converters=8 fusions=4 reachAll="+reach
            +" along="+int(Along(p,harbor))+" zone="+b.zone,1);
        return true;
    }
    int compactCursor=0, compactHeavy=0, compactMedium=0;
    // Rings round the harbor, CompactTemplateRingStep apart from
    // CompactTemplateInner to CompactTemplateRadius; on each ring the bearing
    // straight behind the harbor first, then alternately either side, so the
    // rear wins ties and forward water is the last resort. Four variants per
    // site (square/strip x two facings). At most 48 cheap probes (height,
    // water body, threat, free envelope, every piece wet), 12 footprint
    // tests and 4 full reservations per second; a sweep that fails waits 30 s.
    // Owner 2026-12-15: the flagship escape route zones (SeaBuild::HoldEscapeRoutes)
    // stop native placers; this search keeps the escape itself (NewlyBlocked), so
    // it sees through them and the route is re-routed round what it reserved.
    bool PlanCompact(CCircuitUnit@ builder, const AIFloat3 &in harbor, int body,
        CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion) {
        const bool opened=SeaBuild::OpenEscapeRoutes()>0;
        const bool planned=PlanCompactSearch(builder,harbor,body,nano,converter,fusion);
        if (opened) SeaBuild::HoldEscapeRoutes(true);
        return planned;
    }
    bool PlanCompactSearch(CCircuitUnit@ builder, const AIFloat3 &in harbor, int body,
        CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion) {
        const float inner=Global::RoleSettings::Sea::CompactTemplateInner;
        const float step=AiMax(32.0f,Global::RoleSettings::Sea::CompactTemplateRingStep);
        const float radius=AiMax(Global::RoleSettings::Sea::EconomyBlockRadius,Global::RoleSettings::Sea::CompactTemplateRadius);
        const AIFloat3 ahead=LayoutHelpers::Offset(AIFloat3(0,0,0),direction,0,1.0f);
        const float rear=atan2(-ahead.z,-ahead.x);
        if (compactCursor==0) ResetTemplateFailures();
        compactHeavy=0; compactMedium=0;
        for (int k=0;k<48 && compactHeavy<4 && compactMedium<12;++k) {
            // Decode the cursor: ring, bearing on that ring, variant.
            int c=compactCursor, ring=0;
            float r=inner; int perRing=0;
            while (true) {
                if (r>radius) {
                    compactCursor=0; nextTemplate=ai.frame+30*SECOND; ++failedSweeps;
                    string whys="";
                    const array<string>@ keys=compactWhy.getKeys();
                    for (uint w=0;w<keys.length();++w) { int64 n=0; compactWhy.get(keys[w],n); whys+=" "+keys[w]+"="+n; }
                    compactWhy.deleteAll();
                    GenericHelpers::LogUtil("[SEA][EcoBlock] compact T2 blueprint did not fit; retrying later"+TemplateFailureSummary()
                        +(whys.isEmpty() ? "" : " refusedBy:"+whys),1);
                    return false;
                }
                perRing=5*AiMax(8,int(6.2831853f*r/128.0f));
                if (c<perRing) break;
                c-=perRing; ++ring; r+=step;
            }
            ++compactCursor;
            const int variant=c%5, bearing=c/5, bearings=perRing/5;
            const float slice=6.2831853f/float(bearings);
            const float a=rear+float((bearing+1)/2)*slice*(bearing%2==0 ? 1.0f : -1.0f);
            const int facing=(direction+(variant%2))%4;
            AIFloat3 p(harbor.x+cos(a)*r,0,harbor.z+sin(a)*r);
            CompactShape@ s=null;
            if (variant==4) {
                // The free cluster: pieces wherever the seabed takes them (below).
                p.x=floor(p.x/16.0f)*16.0f; p.z=floor(p.z/16.0f)*16.0f;
                if (aiBattle.Height(p)>=-26.0f || (body>=0 && aiBattle.WaterBody(p,false)!=body)) { TemplateFailure(0); continue; }
                compactMedium+=3;
                @s=Cluster(p,facing,nano,converter,fusion);
                if (s is null) { TemplateFailure(1); continue; }
            } else @s=Compact(variant<2 ? 2 : 1,nano,converter,fusion,facing);
            // Snap the envelope edges to the reservation lattice.
            const float hx=facing%2==0 ? s.halfAcross : s.halfAlong, hz=facing%2==0 ? s.halfAlong : s.halfAcross;
            p.x=floor((p.x-hx)/16.0f)*16.0f+hx; p.z=floor((p.z-hz)/16.0f)*16.0f+hz;
            if (p.x<hx || p.z<hz || p.x>AiTerrainWidth()-hx || p.z>AiTerrainHeight()-hz) { TemplateFailure(0); continue; }
            if (TryCompact(p,harbor,facing,body,builder,nano,converter,fusion,s)) { compactCursor=0; return true; }
        }
        return false;
    }
    bool PlanTemplate(CCircuitUnit@ builder) {
        if (ai.frame<nextTemplate) return false;
        const AIFloat3 harbor=Harbor(); if (harbor.x<0) return false;
        nextTemplate=ai.frame+SECOND;
        const int body=aiBattle.WaterBody(harbor,false);
        const string side=Global::AISettings::Side;
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(side));
        CCircuitDef@ converter=ai.GetCircuitDef(UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side));
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        if (nano is null || converter is null || fusion is null) return false;
        const int fusionTarget=side=="armada"
            ? Global::RoleSettings::Sea::T2EconomyArmadaFusionTarget
            : Global::RoleSettings::Sea::T2EconomyOtherFusionTarget;
        const int fusionRows=AiMax(1,(fusionTarget+1)/2);
        const float radius=Global::RoleSettings::Sea::EconomyBlockRadius;
        if (Global::RoleSettings::Sea::CompactTemplate) return PlanCompact(builder,harbor,body,nano,converter,fusion);
        if (clearingTemplate.x>=0) {
            if (SeaLayout::RetiringTidalCount(ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side)))>0) {
                nextTemplate=ai.frame+SECOND; return false;
            }
            const AIFloat3 wanted=clearingTemplate; const int facing=clearingFacing;
            clearingTemplate=AIFloat3(-1,0,-1); clearingFacing=-1; clearingBody=-1;
            const TemplateShape shape(nano,converter,fusion,fusionRows,facing);
            if (TryTemplate(wanted,harbor,facing,body,builder,nano,converter,fusion,shape))
                return true;
            if (clearingTemplate.x>=0) return false;
        }
        if (templateCursor==0) {
            // Only try the newest live template's two adjacent sites. Matching
            // edges let two modules read as one 3x6 band without reserving it early.
            for (int i=int(blocks.length())-1;i>=0;--i) {
                Block@ b=blocks[i]; if (b.zone==0 || b.fusionBand==0) continue;
                const TemplateShape shape(nano,converter,fusion,fusionRows,b.facing);
                for (int sign=-1;sign<=1;sign+=2) {
                    const AIFloat3 p=LayoutHelpers::Offset(b.centre,b.facing,float(sign)*(b.halfAcross+shape.width*.5f),0);
                    if (MapHelpers::SqDist(p,harbor)<=radius*radius && TryTemplate(p,harbor,b.facing,body,builder,nano,converter,fusion,shape)) {
                        return true;
                    }
                }
                break;
            }
        }
        if (templateCursor==0) ResetTemplateFailures();
        // Eight probes per second, trying the assigned lane front and both
        // 90-degree turns. Never reverse converter/fusion order with 180°.
        for (int k=0;k<8;++k) {
            const int c=templateCursor++, site=c/3, col=site%7;
            const int rotation=c%3, facing=(direction+(rotation==2 ? 3 : rotation))%4;
            const TemplateShape shape(nano,converter,fusion,fusionRows,facing);
            const float width=shape.width, depth=shape.depth;
            const float across=float((col+1)/2)*160.0f*(col%2==0 ? -1.0f : 1.0f);
            const float rear=AiMax(width,depth)*.5f+nano.GetBuildDistance()+64.0f+float(site/7)*160.0f;
            AIFloat3 p=LayoutHelpers::Offset(harbor,direction,across,-rear);
            // Snap the envelope edges, not each band's centre, to the reservation lattice.
            const float hx=(facing%2==0 ? width : depth)*.5f, hz=(facing%2==0 ? depth : width)*.5f;
            p.x=floor((p.x-hx)/16.0f)*16.0f+hx; p.z=floor((p.z-hz)/16.0f)*16.0f+hz;
            if (MapHelpers::SqDist(p,harbor)<=radius*radius && TryTemplate(p,harbor,facing,body,builder,nano,converter,fusion,shape)) {
                templateCursor=0; return true;
            }
        }
        if (templateCursor>=84) {
            templateCursor=0; nextTemplate=ai.frame+30*SECOND; ++failedSweeps;
            GenericHelpers::LogUtil("[SEA][EcoBlock] T2 template did not fit; retrying later"+TemplateFailureSummary(),1);
        }
        return false;
    }
    bool Preplan() {
        if (!Global::RoleSettings::Sea::T2EconomyTemplate || SeaEcoPad::Active()) return false;
        // Owner 2026-12-15: the first T2 yard and its flagship lane first.
        if (Global::RoleSettings::Sea::CompactTemplate && !SeaLayout::TechBerthSettled()) return false;
        for (uint i=0;i<blocks.length();++i)
            if (blocks[i].zone>0
                && (blocks[i].fusionBand>0 || blocks[i].fusion>=0)) return false;
        return PlanTemplate(null);
    }
    bool Plan() {
        Init();
        if (ai.frame<nextSearch) return false;
        nextSearch=ai.frame+SECOND;
        const AIFloat3 harbor=Harbor(); if (harbor.x<0) return false;
        const string side=Global::AISettings::Side;
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(side));
        CCircuitDef@ fusion=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(side));
        if (nano is null || fusion is null) return false;
        const int n=AiMax(2,AiMin(6,Global::RoleSettings::Sea::EconomyTurretSide));
        const float radius=Global::RoleSettings::Sea::EconomyBlockRadius;
        if (dynamic) {
            // D-343: sea water is flat, so the block need not sit on the
            // planned grid. Try rings around the shipyard (never forward of
            // it: exits and the lane stay open), largest block first. At most
            // eight candidates per second; each failure releases its zone.
            for (int k=0;k<8;++k) {
                const int perLevel=1+16*AiMax(1,int(radius/96.0f));
                const int level=dynamicCursor/perLevel, c=dynamicCursor%perLevel;
                const int size=n-level;
                if (size<2) {
                    // KI-658: a full failed sweep backs off 10, 20, 40, then 80 s;
                    // a planned block resets it.
                    dynamic=false; dynamicCursor=0; cursor=0; nextSearch=ai.frame+backoff*SECOND;
                    backoff=AiMin(80,backoff*2);
                    if (ai.frame-exhaustedLog>60*SECOND) {
                        exhaustedLog=ai.frame;
                        GenericHelpers::LogUtil("[SEA][EcoBlock] no site within radius harbor="+int(harbor.x)+","+int(harbor.z)+" facing="+direction+" (planned and dynamic)"+FailureSummary(),1);
                    }
                    return false;
                }
                ++dynamicCursor;
                const AIFloat3 p=SeaLayout::Candidate(harbor,c,96.0f);
                if (MapHelpers::SqDist(p,harbor)>radius*radius) { dynamicCursor=(level+1)*perLevel; continue; }
                if (Along(p,harbor)>0) { ++failures[2]; continue; }
                if (TryBlock(p,harbor,nano,fusion,size,size<n)) return true;
            }
            return false;
        }
        const float depth=float(nano.GetFootprintZ()*n)*16.0f;
        const float half=AiMax(320.0f,depth*.5f+192.0f);
        for (int k=0;k<8;++k) {
            const int c=cursor++;
            const int column=c%13, row=c/13;
            const float across=float((column+1)/2)*128.0f*(column%2==0 ? -1.0f : 1.0f);
            // The economy envelope must not consume the factory's assist disc
            // while a tight shoreline is still fitting its support bank.
            const AIFloat3 p=LayoutHelpers::Offset(harbor,direction,across,-half-nano.GetBuildDistance()-64.0f-float(row)*128.0f);
            if (MapHelpers::SqDist(p,harbor)>radius*radius) {
                if (column==0) {
                    cursor=0;
                    if (Global::RoleSettings::Sea::DynamicTurrets) { dynamic=true; dynamicCursor=0; nextSearch=ai.frame+SECOND; }
                    else {
                        nextSearch=ai.frame+backoff*SECOND; backoff=AiMin(80,backoff*2);
                        // KI-657: say when the whole grid failed. Once a minute at most.
                        if (ai.frame-exhaustedLog>60*SECOND) {
                            exhaustedLog=ai.frame;
                            GenericHelpers::LogUtil("[SEA][EcoBlock] no site within radius harbor="+int(harbor.x)+","+int(harbor.z)+" facing="+direction+FailureSummary(),1);
                        }
                    }
                    break;
                }
                continue;
            }
            if (TryBlock(p,harbor,nano,fusion,n,false)) return true;
        }
        return false;
    }
    void Tick() {
        Init();
        // Actual yards (including inherited/amphibious factories) keep their exits.
        for (uint i=0;i<SeaEconomy::productionFactories.length();++i) {
            CCircuitUnit@ factory=ai.GetTeamUnit(SeaEconomy::productionFactories[i]);
            if (factory is null || exits.exists(""+factory.id)) continue;
            const string key="sea.eco.exit."+factory.id;
            int zone=aiTerrainMgr.GetLayoutInt(key,0);
            // Owner 2026-12-15 (narrow channels): YardExitCone > 0 shortens the standing
            // yard's straight exit zone (the old 800 covered 8 Horses' whole channel).
            const float cone=Global::RoleSettings::Sea::YardExitCone>0 ? Global::RoleSettings::Sea::YardExitCone
                : Global::RoleSettings::Sea::ExitLength;
            if (zone==0) zone=aiTerrainMgr.ReserveExitCone(factory,cone,Global::RoleSettings::Sea::ExitMargin);
            if (zone>0) { exits.set(""+factory.id,zone); aiTerrainMgr.SetLayoutInt(key,zone); }
        }
        bool any=false, templateReserved=false;
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0) continue;
            if (!b.active && (b.fusionBand>0 ? aiTerrainMgr.GetZoneActivationState(b.zone)==1
                : (aiTerrainMgr.GetGroupActivationState(b.group)==1 || !aiTerrainMgr.IsReservationBuildable(b.fusion)))) {
                for (uint a=0;a<b.annex.length();++a) aiTerrainMgr.ReleaseZone(b.annex[a]);
                b.annex.resize(0);
                aiTerrainMgr.ReleaseZone(b.zone); b.zone=0; Save(i); continue;
            }
            any=true;
            templateReserved=templateReserved || b.fusionBand>0;
        }
        if (Harbor().x>=0 && !templateReserved) Preplan();
        // owner 2026-12-13: the FRONT-style pad once the template has failed (sea_eco_pad.as)
        SeaEcoPad::Tick(failedSweeps,templateReserved);
        if (!any && !Global::RoleSettings::Sea::T2EconomyTemplate) Plan();
    }
    IUnitTask@ Nano(CCircuitUnit@ u, Block@ b, CCircuitDef@ work, bool preparing=false, int minimum=0) {
        CCircuitDef@ nano=ai.GetCircuitDef(UnitHelpers::GetT1NavalNanoNameForSide(Global::AISettings::Side));
        if (nano is null || !nano.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(nano)) return null;
        float existing=float(aiTerrainMgr.GetGroupCount(b.group,false)-aiTerrainMgr.GetGroupCount(b.group,true))*nano.GetBuildSpeed();
        const float extent=float(nano.GetFootprintX()*Global::RoleSettings::Sea::EconomyTurretSide)*16.0f;
        for (uint i=0;i<SeaEconomy::projects.length();++i) {
            IBuilderTask@ pending=cast<IBuilderTask>(SeaEconomy::projects[i]);
            if (pending is null || pending.IsDead() || pending.target !is null || pending.buildDef !is nano) continue;
            const AIFloat3 p=pending.GetBuildPos();
            if (b.fusionBand>0 ? abs(Project(p,b.centre,(b.facing+1)%4))<b.halfAcross
                && abs(Project(p,b.centre,b.facing))<b.halfAlong
                : MapHelpers::SqDist(p,b.centre)<extent*extent) existing+=nano.GetBuildSpeed();
        }
        const float floor=float(AiMax(Global::RoleSettings::Sea::FusionMinimumTurrets,minimum))*nano.GetBuildSpeed();
        const float target=preparing ? floor : AiMax(floor,SeaEconomy::UsefulPower(work,Global::RoleSettings::Sea::EconomyIncomeShare));
        if (existing>=target || !SeaEconomy::Fund(nano,u.circuitDef.GetBuildSpeed(),0,0)) return null;
        const int slot=aiTerrainMgr.NextReachableSlot(u,nano,b.zone,b.group,8);
        if (slot<0 || !aiTerrainMgr.CanReachAt(u,aiTerrainMgr.GetReservationPos(slot),u.circuitDef.GetBuildDistance())) return null;
        IUnitTask@ task=SeaLayout::Pinned(nano,slot,Task::BuildType::NANO,Task::Priority::HIGH);
        if (task !is null) { SeaEconomy::Admit(nano,true,true); b.active=true; }
        return task;
    }
    IUnitTask@ Support(CCircuitUnit@ u) {
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0) continue;
            const int fusionSlot=b.fusionBand>0 ? aiTerrainMgr.NextBuilt(b.fusionBand,b.centre) : b.fusion;
            CCircuitUnit@ fusion=aiTerrainMgr.GetReservationUnit(fusionSlot);
            // T2 construction subs cannot build T1 naval turrets. Publish the
            // preparation demand so a T1 constructor can supply this workforce.
            const bool preparing=fusion is null && b.wantsFusion;
            const bool building=fusion !is null && ai.GetTeamUnit(fusion.id) !is null
                && fusion.GetBuildProgress()<1;
            const bool completed=fusion !is null && ai.GetTeamUnit(fusion.id) !is null
                && fusion.GetBuildProgress()>=1;
            if (!preparing && !building && !(completed && Global::RoleSettings::Sea::T2EconomyCaretakerTarget>0)) continue;
            CCircuitDef@ work=ai.GetCircuitDef(UnitHelpers::GetNavalFusionNameForSide(Global::AISettings::Side));
            IUnitTask@ task=Nano(u,b,work,preparing,
                completed ? (b.fusionBand>0 ? b.nanos : Global::RoleSettings::Sea::T2EconomyCaretakerTarget)
                    : Global::RoleSettings::Sea::FusionMinimumTurrets);
            if (task !is null) { Save(i); return task; }
        }
        return SeaEcoPad::Turret(u);
    }
    // D-344: reserve a small zone beside block b (ring around its centre at
    // the block's edge, never forward of the harbor, teammates' cells shrunk
    // out, flagship paths kept) and pack `count` of d against the block's
    // nanos. At most AnnexCandidates rings per ask, ConverterAnnexes per block.
    // Each failure releases its zone. Returns a reachable slot or -1.
    int Annex(CCircuitUnit@ u, Block@ b, uint index, CCircuitDef@ d, int count) {
        if (int(b.annex.length())>=Global::RoleSettings::Sea::ConverterAnnexes || ai.frame<nextAnnex) return -1;
        nextAnnex=ai.frame+2*SECOND;
        const float side=float(AiMax(d.GetFootprintX(),d.GetFootprintZ()))*8.0f;
        const float half=side*float(count>2 ? 2 : 1)+32.0f;
        for (int k=0;k<Global::RoleSettings::Sea::AnnexCandidates;++k) {
            const int c=annexCursor++;
            const float a=float(c%12)*6.2831853f/12.0f, r=b.half+half+float(c/12)*96.0f;
            if (c/12>=3) { annexCursor=0; break; }
            const AIFloat3 p(b.centre.x+cos(a)*r,0,b.centre.z+sin(a)*r);
            if (aiBattle.Height(p)>=0 || Along(p,b.harbor)>0) continue;
            SeaLayout::PathState@ paths=SeaLayout::Baseline(b.harbor);
            const int zone=aiTerrainMgr.ReserveZoneAroundAllies(p,direction,half,half);
            if (zone<=0) continue;
            aiTerrainMgr.PackSet(zone,d,b.group,direction,p,count,false);
            const int slot=aiTerrainMgr.NextReachableSlot(u,d,zone,0,8);
            if (slot<0 || SeaLayout::NewlyBlocked(paths,b.harbor)) { aiTerrainMgr.ReleaseZone(zone); continue; }
            b.annex.insertLast(zone); SeaLayout::Invalidate(); Save(index); annexCursor=0;
            GenericHelpers::LogUtil("[SEA][EcoBlock] annex zone="+zone+" for="+d.GetName()+" at="+int(p.x)+","+int(p.z),1);
            return slot;
        }
        return -1;
    }
    int nextAnnex=0, annexCursor=0;
    IUnitTask@ PlaceTemplate(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType kind, bool reactor, bool& out held) {
        held=false;
        // A live but temporarily blocked pin (-2) is not evidence that we
        // should reserve another module. Try other live modules first.
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0 || b.fusionBand==0) continue;
            const int slot=aiTerrainMgr.NextReachableSlot(u,d,b.zone,reactor ? b.fusionBand : b.converterBand,b.shape>0 && !reactor ? 8 : 4);
            if (slot==-2) held=true;
            if (slot<0) continue;
            held=true;
            if (reactor) {
                if (!b.wantsFusion) { b.wantsFusion=true; Save(i); }
                IUnitTask@ power=Nano(u,b,d,true);
                if (power !is null) { Save(i); return power; }
                if (aiTerrainMgr.GetGroupCount(b.group,false)-aiTerrainMgr.GetGroupCount(b.group,true)
                    <Global::RoleSettings::Sea::FusionMinimumTurrets) continue;
                // Owner 2026-12-15: compact blueprints are sited all round the
                // harbor on narrow water; the flagship escape test guards them.
                if (b.shape==0 && !Rear(b,d,slot)) { Invariants::Violation("INV-137",d.GetName(),"SEA fusion footprint is forward of harbor"); continue; }
            }
            IUnitTask@ task=SeaLayout::Pinned(d,slot,kind,Task::Priority::NORMAL);
            if (task is null) continue;
            b.active=true; Save(i);
            GenericHelpers::LogUtil("[SEA][EcoBlock] build="+d.GetName()+" slot="+slot+" group="+b.group+" template at "+SeaEcoPad::Clock(ai.frame)
                +" | eco turrets used "+(aiTerrainMgr.GetGroupCount(b.group,false)-aiTerrainMgr.GetGroupCount(b.group,true))+" of "+aiTerrainMgr.GetGroupCount(b.group,false),1);
            return task;
        }
        return null;
    }
    IUnitTask@ Place(CCircuitUnit@ u, CCircuitDef@ d, Task::BuildType kind) {
        if (d is null || !d.IsAvailable(ai.frame) || !u.circuitDef.CanBuild(d)) return null;
        // Native converter tasks cancel below 55% storage; do not keep issuing
        // the same doomed order while energy is needed for production/fusions.
        if (kind==Task::BuildType::CONVERT && aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage*.60f) return null;
        const string side=UnitHelpers::GetSideForUnitName(d.GetName());
        const bool legacyConverter=d.GetName()==UnitHelpers::GetNavalEnergyConverterNameForSide(side);
        if (legacyConverter) {
            // T1 converters own a compact tidal-style 3x2 patch. They never
            // attach converter annexes to a fusion/nano economy blueprint.
            const AIFloat3 harbor=Harbor();
            if (harbor.x<0) return null;
            IUnitTask@ task=SeaLayout::Place(u,d,kind,harbor,
                AiMax(4,Global::RoleSettings::Sea::T1ConverterPatchSize),
                Global::RoleSettings::Sea::EconomyBlockRadius);
            if (task !is null) GenericHelpers::LogUtil("[SEA][T1ConverterGrid] build="
                +d.GetName()+" size="+Global::RoleSettings::Sea::T1ConverterPatchSize,1);
            return task;
        }
        Tick();
        const bool reactor=d.GetName()==UnitHelpers::GetNavalFusionNameForSide(side);
        const bool t2=reactor || d.GetName()==UnitHelpers::GetAdvNavalEnergyConverterNameForSide(side);
        if (t2 && Global::RoleSettings::Sea::T2EconomyTemplate) {
            bool held=false;
            IUnitTask@ task=PlaceTemplate(u,d,kind,reactor,held);
            if (task !is null || held) return task;
            // With the fallback pad planned, the pad is the geometry owner (sea_eco_pad.as).
            if (SeaEcoPad::Active()) return SeaEcoPad::Place(u,d,kind);
            if (PlanTemplate(u)) return PlaceTemplate(u,d,kind,reactor,held);
            // T2 conversion and reactors have one exact geometry owner.
            return null;
        }
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0 || (t2 && b.fusionBand>0)) continue;
            int slot=-1;
            if (reactor) {
                if (aiTerrainMgr.GetReservationState(b.fusion)!=0) continue;
                if (!b.wantsFusion) { b.wantsFusion=true; Save(i); }
                IUnitTask@ power=Nano(u,b,d,true);
                if (power !is null) { Save(i); return power; }
                if (aiTerrainMgr.GetGroupCount(b.group,false)-aiTerrainMgr.GetGroupCount(b.group,true)<Global::RoleSettings::Sea::FusionMinimumTurrets) return null;
                slot=b.fusion;
                if (!Rear(b,d,slot)) { Invariants::Violation("INV-137",d.GetName(),"SEA fusion footprint is forward of harbor"); return null; }
            } else {
                if (b.fusionBand==0) slot=aiTerrainMgr.NextReachableSlot(u,d,b.zone,0,8);
                // -2 preserves the cursor for a later ask; do not create new
                // packs simply because the candidate budget was exhausted.
                const int count=2;
                if (slot==-1 && b.fusionBand==0) {
                    aiTerrainMgr.PackSet(b.zone,d,b.group,direction,b.centre,count,false);
                    slot=aiTerrainMgr.NextReachableSlot(u,d,b.zone,0,8);
                }
                // D-344: a full block grows converter annexes instead of
                // leaving converters (T1 and advanced) without a layout slot.
                for (uint a=0;a<b.annex.length() && slot==-1;++a) {
                    slot=aiTerrainMgr.NextReachableSlot(u,d,b.annex[a],0,8);
                    if (slot==-1) {
                        aiTerrainMgr.PackSet(b.annex[a],d,b.group,direction,b.centre,count,false);
                        slot=aiTerrainMgr.NextReachableSlot(u,d,b.annex[a],0,8);
                    }
                }
            }
            if (slot<0) continue;
            if (!aiTerrainMgr.IsReservationBuildable(slot)
                || !aiTerrainMgr.CanReachAt(u,aiTerrainMgr.GetReservationPos(slot),u.circuitDef.GetBuildDistance())) continue;
            IUnitTask@ task=SeaLayout::Pinned(d,slot,kind,Task::Priority::NORMAL);
            if (task !is null) {
                b.active=true; Save(i);
                GenericHelpers::LogUtil("[SEA][EcoBlock] build="+d.GetName()+" slot="+slot+" group="+b.group,1);
                return task;
            }
        }
        Plan(); return null;
    }
}
