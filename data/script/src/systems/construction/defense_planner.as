// Policy catalog for the reusable native defense mechanism. Costs, weapons,
// stockpiles, geometry and live capabilities come from the engine, not this table.
namespace DefensePlanner {
    bool loaded=false;
    int loadedRole=-1;
    bool loadedAdvancedOnly=false;
    int generation=0; // bumped on every (re)load; CommanderGroupAirAA restates slot 17 after one
    void Option(int slot,const string& in key,float fallback,const string& in path) {
        aiBuilderMgr.SetDefenseRule(slot,key,aiSetupMgr.ConfigFloat(path+key,fallback));
    }
    void Rule(int slot,const string& in name,const string& in key,int band,int limit,
        float metal,float energy,float seconds,float priority,float valueRatio,
        float light,float heavy,float air,float stationary,float nuclear,float plasma) {
        CCircuitDef@ def=ai.GetCircuitDef(name);
        if(def is null) return; // content availability, not an invented equivalent
        const string path="commander/defense/rules/"+key+"/";
        aiBuilderMgr.SetDefenseRule(slot,"def",float(def.id));
        Option(slot,"surplus_priority",0,path);
        Option(slot,"band",float(band),path);Option(slot,"limit",float(limit),path);
        Option(slot,"metal",metal,path);Option(slot,"energy",energy,path);
        Option(slot,"seconds",seconds,path);Option(slot,"priority",priority,path);
        Option(slot,"value_ratio",valueRatio,path);Option(slot,"window",30,path);
        Option(slot,"reserve",.2f,path);Option(slot,"efficiency",.65f,path);
        Option(slot,"light",light,path);Option(slot,"heavy",heavy,path);Option(slot,"air",air,path);
        Option(slot,"static",stationary,path);Option(slot,"nuclear",nuclear,path);Option(slot,"plasma",plasma,path);
        Option(slot,"fallback_for",-1,path); // D-469: an earlier slot this rule stands in for
        Option(slot,"surplus_step",0,path);Option(slot,"surplus_count",0,path);   // owner 2026-11-30: surplus series
        Option(slot,"pad_limit",0,path);     // owner 2026-11-30: count cap in the group radius surplus cannot raise (0: none)
        // Local saturation is native. Keep a separate per-AI safety cap so
        // defenses left at an old front do not consume the new station's quota.
        const int total=int(aiSetupMgr.ConfigFloat(path+"total_limit",32));
        if(priority>0 && (!loadedAdvancedOnly || (slot!=0 && slot!=1 && slot!=15 && slot!=16))
            && def.IsBuildAllowed() && def.maxThisUnit<total) def.maxThisUnit=total;
    }
    void Load(bool advancedOnly=false) {
        if(Global::AISettings::Role!=AiRole::FRONT && !advancedOnly) return;
        // Startup may load FRONT defaults before role setup applies TECH caps.
        // Reconfigure on ownership/mode changes; never retain the T1 catalog or
        // zero startup defense caps when engineers are released (D-419).
        if(loaded && loadedRole==int(Global::AISettings::Role) && loadedAdvancedOnly==advancedOnly) return;
        loaded=true;loadedRole=int(Global::AISettings::Role);loadedAdvancedOnly=advancedOnly;++generation;
        const string path="commander/defense/";
        Option(-1,"surplus_metal",0,path); Option(-1,"surplus_energy_margin",100,path);
        Option(-1,"surplus_income",0,path); // D-476: spare metal/s that also admits surplus (0: bank only)
        Option(-1,"surplus_fire_seconds",10,path); Option(-1,"surplus_limit",32,path);
        Option(-1,"enabled",1,path);Option(-1,"radius",1800,path);
        Option(-1,"memory",45,path);Option(-1,"strategic_memory",600,path);
        Option(-1,"heavy_metal",1200,path);Option(-1,"heavy_health",4000,path);
        Option(-1,"baseline_health",1000,path);Option(-1,"stable_seconds",60,path);Option(-1,"stable_distance",160,path);
        Option(-1,"urgent_band",4,path);
        Option(-1,"approach",0,path); // D-469: elmos past turret range an approaching ground army still counts
        Option(-1,"surplus_t2_only",0,path);Option(-1,"surplus_front_window",0,path);   // owner 2026-11-30
        Option(-1,"seat_grace",5,path); // D-470: seconds a commander waits for a seat to start a choice it cannot build
        Option(-1,"shield_in_plasma_zone",1,path);Option(-1,"shield_safe_seconds",10,path);
        const string side=Global::AISettings::Side.length()>0?Global::AISettings::Side:ai.GetSideName();
        const bool cor=side=="cortex",leg=side=="legion";
        // D-469: slot 0 is the constructor turret (Beamer, Twin Guard, and
        // Cacophony, which BAR's build menu puts in Legion's Twin Guard slot).
        // Slot 16, the light laser a commander builds itself (Sentry, Guard,
        // Pharos), stands in only when no group seat can start slot 0.
        // Legion has no HLT row: the Cacophony moved up to slot 0, and the hive
        // in BAR's HLT slot fires drones the planner cannot model (0 damage).
        Rule(0,cor?"corhllt":leg?"legmg":"armbeamer","light",2,2,0,0,60,1,0,1,.15f,0,0,0,0);
        // Owner 2026-11-30: the Cacophony counts as Legion's T1.5 heavy laser tower: it takes the hlt pad cap.
        if(leg) Option(0,"pad_limit",0,"commander/defense/rules/hlt/");
        if(!leg) Rule(1,cor?"corhlt":"armhlt","hlt",2,3,20,500,90,2,0,1,.6f,0,0,0,0);
        Rule(2,cor?"corvipe":leg?"legapopupdef":"armpb","t2",2,4,50,1000,90,4,0,1,1,0,0,0,0);
        Rule(3,cor?"cordoom":leg?"legbastion":"armanni","heavy",2,3,120,2500,120,3,.75f,cor||leg?.5f:0,1,0,0,0,0);
        // Owner 2026-11-02: the T2 pop-up plasma artillery (Persecutor / Eviscerator / Rattlesnake) builds
        // at the T2 pop-up's gates (+50/+1000, 90 s), against ground like the T2 row. No static weight:
        // that would hold it until the group stood still 60 s.
        Rule(4,cor?"cortoast":leg?"legacluster":"armamb","artillery",2,3,50,1000,90,3,0,1,1,0,0,0,0);
        Rule(5,cor?"corint":leg?"leglrpc":"armbrtha","lrpc",1,2,200,5000,240,2,1,0,0,0,1,0,0);
        Rule(6,cor?"corflak":leg?"legflak":"armflak","aa",2,3,50,1000,90,2,0,0,0,1,0,0,0);
        Rule(7,cor?"corfmd":leg?"legabm":"armamd","antinuke",3,2,50,1000,240,1,0,0,0,0,0,1,0);
        Rule(8,cor?"corgate":leg?"legdeflector":"armgate","shield",3,2,100,2500,150,1,0,0,0,0,0,0,1);
        Rule(15,UnitHelpers::GetStaticAALightNameForSide(side),"aa_light",2,3,0,0,60,1,0,0,0,1,0,0,0);
        // Owner 2026-11-14: T1.5 AA (Ferret/Chainsaw, SAM/Eradicator, Rhapsis/Lupara,
        // 50% each) at the urgent band, off (priority 0) until CommanderGroupAirAA sees
        // a bomber raid near the commander; it switches the priority and the pick.
        Rule(17,cor?"cormadsam":leg?"legrhapsis":"armferret","aa_t15",4,3,0,0,180,0,0,0,0,1,0,0,0);
        Rule(16,UnitHelpers::GetStaticLLTNameForSide(side),"llt",2,2,0,0,60,1,0,1,.15f,0,0,0,0);
        Option(16,"fallback_for",0,"commander/defense/rules/llt/");
        // Read coverage from every faction. A captured builder can be supported
        // by a policy-added buildable row; priority zero means coverage only.
        const array<string> anti={"armamd","corfmd","legabm"};
        const array<string> shield={"armgate","corgate","legdeflector"};
        for(uint i=0;i<3;++i) {
            Rule(9+int(i)*2,anti[i],"allied_antinuke",3,2,0,0,240,0,0,0,0,0,0,1,0);
            Rule(10+int(i)*2,shield[i],"allied_shield",3,2,0,0,150,0,0,0,0,0,0,0,1);
        }
        if(advancedOnly) {
            aiBuilderMgr.SetDefenseRule(0,"priority",0);
            aiBuilderMgr.SetDefenseRule(1,"priority",0);
            aiBuilderMgr.SetDefenseRule(15,"priority",0);
            aiBuilderMgr.SetDefenseRule(16,"priority",0);
        }
    }
}
