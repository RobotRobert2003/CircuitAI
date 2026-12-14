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
        bool active=false, wantsFusion=false, compact=false;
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
        aiTerrainMgr.SetLayoutInt(key+".compact",b.compact ? 1 : 0);
        aiTerrainMgr.SetLayoutInt(key+".annex",int(b.annex.length()));
        for (uint a=0;a<b.annex.length();++a) aiTerrainMgr.SetLayoutInt(key+".annex."+a,b.annex[a]);
        aiTerrainMgr.SetLayoutInt(key+".x",int(b.centre.x)); aiTerrainMgr.SetLayoutInt(key+".z",int(b.centre.z));
        aiTerrainMgr.SetLayoutInt(key+".hx",int(b.harbor.x)); aiTerrainMgr.SetLayoutInt(key+".hz",int(b.harbor.z));
        aiTerrainMgr.SetLayoutInt("sea.eco.count",int(blocks.length()));
        aiTerrainMgr.SetLayoutInt("sea.eco.facing",direction);
    }
    void Reset() {
        ready=false; blocks.resize(0); exits.deleteAll(); cursor=0; nextSearch=0; backoff=10; dynamic=false; dynamicCursor=0;
        templateCursor=0; nextTemplate=0; templateCompact=false; failedSweeps=0; SeaEcoPad::Reset();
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
            b.compact=aiTerrainMgr.GetLayoutInt(key+".compact",0)!=0;
            for (int a=0;a<aiTerrainMgr.GetLayoutInt(key+".annex",0);++a) {
                const int z=aiTerrainMgr.GetLayoutInt(key+".annex."+a,0); if (z>0) b.annex.insertLast(z);
            }
            b.centre=AIFloat3(float(aiTerrainMgr.GetLayoutInt(key+".x",0)),0,float(aiTerrainMgr.GetLayoutInt(key+".z",0)));
            b.harbor=AIFloat3(float(aiTerrainMgr.GetLayoutInt(key+".hx",0)),0,float(aiTerrainMgr.GetLayoutInt(key+".hz",0)));
            blocks.insertLast(b);
        }
        const int savedMode=aiTerrainMgr.GetLayoutInt("sea.eco.templateCompact",-1);
        templateCompact=!Global::RoleSettings::Sea::T2EconomyPreferredTemplate || savedMode>0;
        aiTerrainMgr.SetLayoutInt("sea.eco.templateCompact",templateCompact ? 1 : 0);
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
        int converterColumns, converterRows, nanoColumns, nanoRows, fusionColumns, fusionRows;
        float width, depth, nanoWidth, nanoDepth, converterWidth, converterDepth, fusionWidth, fusionDepth;
        bool compact;
        TemplateShape(CCircuitDef@ nano, CCircuitDef@ converter, CCircuitDef@ fusion, int rows, int facing, bool fallback=false) {
            compact=fallback;
            converterColumns=2; converterRows=fallback ? 1 : 2;
            nanoColumns=fallback ? 2 : 3; nanoRows=fallback ? 2 : 3;
            fusionColumns=fallback ? 1 : 2; fusionRows=fallback ? 1 : rows;
            const float nanoAcross=float(facing%2==0 ? nano.GetFootprintX() : nano.GetFootprintZ());
            const float nanoAlong=float(facing%2==0 ? nano.GetFootprintZ() : nano.GetFootprintX());
            const float converterAcross=float(facing%2==0 ? converter.GetFootprintX() : converter.GetFootprintZ());
            const float converterAlong=float(facing%2==0 ? converter.GetFootprintZ() : converter.GetFootprintX());
            const float fusionAcross=float(facing%2==0 ? fusion.GetFootprintX() : fusion.GetFootprintZ());
            const float fusionAlong=float(facing%2==0 ? fusion.GetFootprintZ() : fusion.GetFootprintX());
            nanoWidth=16.0f*nanoAcross*float(nanoColumns); nanoDepth=16.0f*nanoAlong*float(nanoRows);
            converterWidth=16.0f*converterAcross*float(converterColumns); converterDepth=16.0f*converterAlong*float(converterRows);
            fusionWidth=16.0f*fusionAcross*float(fusionColumns); fusionDepth=16.0f*fusionAlong*float(fusionRows);
            width=AiMax(nanoWidth,AiMax(converterWidth,fusionWidth)); depth=nanoDepth+converterDepth+fusionDepth;
        }
        int ConverterCount() const { return converterColumns*converterRows; }
        int NanoCount() const { return nanoColumns*nanoRows; }
        int FusionCount() const { return fusionColumns*fusionRows; }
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
        b.compact=shape.compact;
        b.zone=aiTerrainMgr.ReserveZone(p,facing,width*.5f,depth*.5f,false);
        if (b.zone<=0) { TemplateFailure(2); return false; }
        const float nanoFront=depth*.5f-shape.converterDepth, fusionFront=nanoFront-shape.nanoDepth;
        b.converterBand=TemplateBand(b.zone,converter,LayoutHelpers::Offset(p,facing,(shape.converterWidth-width)*.5f,depth*.5f),facing,
            shape.converterColumns,shape.converterRows);
        b.group=TemplateBand(b.zone,nano,LayoutHelpers::Offset(p,facing,(shape.nanoWidth-width)*.5f,nanoFront),facing,
            shape.nanoColumns,shape.nanoRows);
        b.fusionBand=TemplateBand(b.zone,fusion,LayoutHelpers::Offset(p,facing,(shape.fusionWidth-width)*.5f,fusionFront),facing,
            shape.fusionColumns,shape.fusionRows);
        const bool converterFits=b.converterBand>0
            && aiTerrainMgr.GetGroupCount(b.converterBand,false)==shape.ConverterCount();
        const bool nanoFits=b.group>0 && aiTerrainMgr.GetGroupCount(b.group,false)==shape.NanoCount();
        const bool fusionFits=b.fusionBand>0
            && aiTerrainMgr.GetGroupCount(b.fusionBand,false)==shape.FusionCount();
        const bool activeFits=aiTerrainMgr.GetZoneActivationState(b.zone)==0;
        bool fits=converterFits && nanoFits && fusionFits && activeFits;
        if (!converterFits) TemplateFailure(3);
        else if (!nanoFits) TemplateFailure(4);
        else if (!fusionFits) TemplateFailure(5);
        else if (!activeFits) TemplateFailure(6);
        // The outer corners of the reactor band are farthest from the caretakers.
        for (int col=0;col<shape.fusionColumns && fits;++col) {
            const float across=(shape.fusionWidth-width)*.5f
                +(float(col)-float(shape.fusionColumns-1)*.5f)*shape.fusionWidth/float(shape.fusionColumns);
            const AIFloat3 target=LayoutHelpers::Offset(p,facing,across,
                fusionFront-shape.fusionDepth+8.0f*float(fusion.GetFootprintZ()));
            if (fits && aiTerrainMgr.CountGroupSlotsWithin(b.group,target,nano.GetBuildDistance())==0) {
                fits=false; TemplateFailure(7);
            }
        }
        if (builder !is null && fits) {
            fits=fits && aiTerrainMgr.NextReachableSlot(builder,fusion,b.zone,b.fusionBand,shape.FusionCount())>=0
                && aiTerrainMgr.NextReachableSlot(builder,converter,b.zone,b.converterBand,shape.ConverterCount())>=0;
            if (!fits) TemplateFailure(8);
        }
        if (fits && SeaLayout::NewlyBlocked(paths,harbor)) {
            fits=false; TemplateFailure(9);
        }
        if (!fits) {
            aiTerrainMgr.ReleaseZone(b.zone); return false;
        }
        blocks.insertLast(b); SeaLayout::geometryFrame=-1; SeaLayout::Invalidate(); Save(blocks.length()-1);
        GenericHelpers::LogUtil("[SEA][EcoBlock] template"+(shape.compact ? " compact" : "")
            +" centre="+int(p.x)+","+int(p.z)+" team="+ai.teamId+" facing="+facing
            +" nanos="+shape.NanoCount()+" converters="+shape.ConverterCount()+" fusions="+shape.FusionCount()
            +" compact="+CompactModules()+" zone="+b.zone,1);
        return true;
    }
    bool TryTemplateOptions(const AIFloat3 &in p,const AIFloat3 &in harbor,int facing,int body,
        CCircuitUnit@ builder,CCircuitDef@ nano,CCircuitDef@ converter,CCircuitDef@ fusion,int fusionRows) {
        TemplateShape shape(nano,converter,fusion,fusionRows,facing,templateCompact);
        return TryTemplate(p,harbor,facing,body,builder,nano,converter,fusion,shape);
    }
    int templateCursor=0, nextTemplate=0;
    bool templateCompact=false;
    // Full template sweeps that found no site (SeaEcoPad fires its fallback after Sea::EcoPadAfterSweeps).
    int failedSweeps=0;
    bool TemplateComplete() {
        int compact=0;
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0 || b.fusionBand==0) continue;
            if (!b.compact) return true;
            ++compact;
        }
        return templateCompact
            && compact>=AiMax(1,Global::RoleSettings::Sea::T2EconomyCompactGridTarget);
    }
    int CompactModules() {
        int count=0;
        for (uint i=0;i<blocks.length();++i)
            if (blocks[i].zone>0 && blocks[i].compact) ++count;
        return count;
    }
    int CompactFusionOrders() {
        int count=0;
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0 || !b.compact || b.fusionBand==0) continue;
            const int state=aiTerrainMgr.GetReservationState(b.fusion);
            if (state>=1 && state<=3) ++count;
        }
        return count;
    }
    void SetTemplateMode(bool compact) {
        if (templateCompact==compact) return;
        templateCompact=compact;
        aiTerrainMgr.SetLayoutInt("sea.eco.templateCompact",compact ? 1 : 0);
        templateCursor=0; nextTemplate=ai.frame+SECOND;
    }
    AIFloat3 clearingTemplate(-1,0,-1);
    int clearingFacing=-1, clearingBody=-1;
    bool PlanTemplate(CCircuitUnit@ builder) {
        if (!Global::RoleSettings::Sea::T2EconomyPreferredTemplate) SetTemplateMode(true);
        if (TemplateComplete() || ai.frame<nextTemplate) return false;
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
        if (clearingTemplate.x>=0) {
            if (SeaLayout::RetiringTidalCount(ai.GetCircuitDef(UnitHelpers::GetTidalNameForSide(side)))>0) {
                nextTemplate=ai.frame+SECOND; return false;
            }
            const AIFloat3 wanted=clearingTemplate; const int facing=clearingFacing;
            clearingTemplate=AIFloat3(-1,0,-1); clearingFacing=-1; clearingBody=-1;
            if (TryTemplateOptions(wanted,harbor,facing,body,builder,nano,converter,fusion,fusionRows))
                return true;
            if (clearingTemplate.x>=0) return false;
        }
        if (templateCursor==0) {
            // Only try the newest live template's two adjacent sites. Matching
            // edges let two modules read as one 3x6 band without reserving it early.
            for (int i=int(blocks.length())-1;i>=0;--i) {
                Block@ b=blocks[i]; if (b.zone==0 || b.fusionBand==0) continue;
                const TemplateShape shape(nano,converter,fusion,fusionRows,b.facing,templateCompact);
                for (int sign=-1;sign<=1;sign+=2) {
                    const AIFloat3 p=LayoutHelpers::Offset(b.centre,b.facing,float(sign)*(b.halfAcross+shape.width*.5f),0);
                    if (MapHelpers::SqDist(p,harbor)<=radius*radius
                        && TryTemplateOptions(p,harbor,b.facing,body,builder,nano,converter,fusion,fusionRows)) {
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
            const int c=templateCursor++, site=c/4, col=site%7;
            const int rotation=c%4, facing=(direction+rotation)%4;
            const TemplateShape shape(nano,converter,fusion,fusionRows,facing,templateCompact);
            const float width=shape.width, depth=shape.depth;
            const float across=float((col+1)/2)*160.0f*(col%2==0 ? -1.0f : 1.0f);
            const float rear=AiMax(width,depth)*.5f+nano.GetBuildDistance()+64.0f+float(site/7)*160.0f;
            AIFloat3 p=LayoutHelpers::Offset(harbor,direction,across,-rear);
            // Snap the envelope edges, not each band's centre, to the reservation lattice.
            const float hx=(facing%2==0 ? width : depth)*.5f, hz=(facing%2==0 ? depth : width)*.5f;
            p.x=floor((p.x-hx)/16.0f)*16.0f+hx; p.z=floor((p.z-hz)/16.0f)*16.0f+hz;
            if (MapHelpers::SqDist(p,harbor)<=radius*radius
                && TryTemplateOptions(p,harbor,facing,body,builder,nano,converter,fusion,fusionRows)) {
                templateCursor=0; return true;
            }
        }
        if (templateCursor>=112) {
            if (!templateCompact) {
                SetTemplateMode(true);
                GenericHelpers::LogUtil("[SEA][EcoBlock] preferred template did not fit; reserving compact grids"
                    +TemplateFailureSummary(),1);
                ResetTemplateFailures();
            } else {
                templateCursor=0; nextTemplate=ai.frame+30*SECOND; ++failedSweeps;
                GenericHelpers::LogUtil("[SEA][EcoBlock] compact template did not fit; retrying later"
                    +TemplateFailureSummary(),1);
            }
        }
        return false;
    }
    bool Preplan() {
        if (!Global::RoleSettings::Sea::T2EconomyTemplate || SeaEcoPad::Active()) return false;
        if (TemplateComplete()) return false;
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
            if (zone==0) zone=aiTerrainMgr.ReserveExitCone(factory,Global::RoleSettings::Sea::ExitLength,Global::RoleSettings::Sea::ExitMargin);
            if (zone>0) { exits.set(""+factory.id,zone); aiTerrainMgr.SetLayoutInt(key,zone); }
        }
        bool any=false, templateReserved=false;
        for (uint i=0;i<blocks.length();++i) {
            Block@ b=blocks[i]; if (b.zone==0) continue;
            if (b.compact && b.fusion>=0) {
                const int fusionState=aiTerrainMgr.GetReservationState(b.fusion);
                if (fusionState<1 || fusionState>3) { b.fusion=-1; Save(i); }
            }
            if (!b.active && (b.fusionBand>0 ? aiTerrainMgr.GetZoneActivationState(b.zone)==1
                : (aiTerrainMgr.GetGroupActivationState(b.group)==1 || !aiTerrainMgr.IsReservationBuildable(b.fusion)))) {
                for (uint a=0;a<b.annex.length();++a) aiTerrainMgr.ReleaseZone(b.annex[a]);
                b.annex.resize(0);
                aiTerrainMgr.ReleaseZone(b.zone); b.zone=0; Save(i); continue;
            }
            any=true;
            templateReserved=templateReserved || (b.fusionBand>0 && !b.compact);
        }
        if (Harbor().x>=0) Preplan();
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
                completed ? (b.fusionBand>0 ? aiTerrainMgr.GetGroupCount(b.group,false)
                    : Global::RoleSettings::Sea::T2EconomyCaretakerTarget)
                    : b.compact ? aiTerrainMgr.GetGroupCount(b.group,false)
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
            const int slot=aiTerrainMgr.NextReachableSlot(u,d,b.zone,reactor ? b.fusionBand : b.converterBand,4);
            if (slot==-2) held=true;
            if (slot<0) continue;
            held=true;
            if (reactor) {
                if (!b.wantsFusion) { b.wantsFusion=true; Save(i); }
                IUnitTask@ power=Nano(u,b,d,true);
                if (power !is null) { Save(i); return power; }
                const int caretakerMinimum=b.compact
                    ? aiTerrainMgr.GetGroupCount(b.group,false)
                    : Global::RoleSettings::Sea::FusionMinimumTurrets;
                const int consumed=aiTerrainMgr.GetGroupCount(b.group,false)
                    -aiTerrainMgr.GetGroupCount(b.group,true);
                if (consumed<caretakerMinimum) {
                    if (ai.frame-compactReadyLog>=30*SECOND) {
                        compactReadyLog=ai.frame;
                        GenericHelpers::LogUtil("[SEA][EcoCompactReady] team="+ai.teamId
                            +" block="+i+" consumed="+consumed+" required="+caretakerMinimum
                            +" slot="+slot,1);
                    }
                    continue;
                }
                if (ai.frame-compactReadyLog>=30*SECOND) {
                    compactReadyLog=ai.frame;
                    GenericHelpers::LogUtil("[SEA][EcoCompactReady] team="+ai.teamId
                        +" block="+i+" consumed="+consumed+" required="+caretakerMinimum
                        +" slot="+slot+" placing=1",1);
                }
                if (!Rear(b,d,slot)) { Invariants::Violation("INV-137",d.GetName(),"SEA fusion footprint is forward of harbor"); continue; }
            }
            IUnitTask@ task=SeaLayout::Pinned(d,slot,kind,Task::Priority::NORMAL);
            if (task is null) {
                if (reactor && b.compact) GenericHelpers::LogUtil("[SEA][EcoCompact] team="+ai.teamId
                    +" block="+i+" pin_failed=1 slot="+slot,1);
                continue;
            }
            if (reactor && b.compact) b.fusion=slot;
            b.active=true; Save(i);
            GenericHelpers::LogUtil("[SEA][EcoBlock] build="+d.GetName()+" slot="+slot+" group="+b.group+" template",1);
            if (reactor && b.compact) GenericHelpers::LogUtil("[SEA][EcoCompact] team="+ai.teamId
                +" modules="+CompactModules()+" fusion_orders="+CompactFusionOrders(),1);
            return task;
        }
        return null;
    }
    int compactReadyLog=-100000;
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
