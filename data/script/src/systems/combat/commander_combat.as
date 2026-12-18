#include "../../global.as"
#include "../world/coverage_lanes.as"

namespace CommanderCombat {
    int appliedRole=-1;
    string appliedSide;
    // Per-AI overrides (D-293). Any role, profile hook or message handler of
    // this AI may call Override(); it wins over the profile JSON and the
    // Global::Commander defaults and is re-applied after every role change.
    array<string> overrideKeys;
    array<float> overrideValues;
    void Option(const string &in key,float fallback) {
        const float value=aiSetupMgr.ConfigFloat("commander/combat/"+key,fallback);
        if(!aiBuilderMgr.SetCommanderCombatOption(key,value))
            GenericHelpers::LogUtil("[Commander] rejected option "+key,1);
    }
    bool Override(const string &in key,float value) {
        const bool accepted=aiBuilderMgr.SetCommanderCombatOption(key,value);
        if(!accepted) { GenericHelpers::LogUtil("[Commander] rejected override "+key,1); return false; }
        const int index=overrideKeys.find(key);
        if(index<0) { overrideKeys.insertLast(key); overrideValues.insertLast(value); }
        else overrideValues[index]=value;
        GenericHelpers::LogUtil("[Commander] override "+key+"="+value+(accepted?"":" rejected"),1);
        return accepted;
    }
    // Drop an override; the next Update re-applies JSON and defaults.
    void ClearOverride(const string &in key) {
        const int index=overrideKeys.find(key);
        if(index<0) return;
        overrideKeys.removeAt(index); overrideValues.removeAt(index);
        if(key.findFirst("t3.")==0) aiBuilderMgr.SetCommanderCombatOption("reset."+key,0.f);
        appliedRole=-1;
    }
    void Update() {
        CoverageLanes::Tick();
        // Configure once per role transition. Native observes only the maintained
        // commander registry; script does not scan units or issue combat orders.
        const int role=int(Global::AISettings::Role);
        const string side=Global::AISettings::Side.length()>0?Global::AISettings::Side:ai.GetSideName();
        if(role!=appliedRole || side!=appliedSide) {
            appliedRole=role;
            appliedSide=side;
            // D-356: the roles whose commander leaves home at all come from the
            // profile (commander.json advance_roles); SEA, AIR, TECH and SUPPORT
            // commanders stay home by default (no D-gun under water, build
            // power worth more at the base). front_duty (the lane push and the
            // work ladder) stays FRONT-only; INV-236 checks the pair natively.
            bool front=false;
            {
                array<string>@ roles=aiSetupMgr.ConfigString("commander/combat/advance_roles","FRONT,TACTICAL").split(",");
                const string own=Team::Roster::RoleName(Global::AISettings::Role);
                for(uint i=0;i<roles.length();++i) {
                    string name=roles[i];
                    while(name.length()>0 && name.substr(0,1)==" ") name=name.substr(1);
                    while(name.length()>0 && name.substr(name.length()-1,1)==" ") name=name.substr(0,name.length()-1);
                    if(name==own) front=true;
                }
            }
            Option("commander_group_combat_distance",1000.f);
            Option("commander_group_combat_memory",30.f);
            Option("commander_group_radius",600.f);
            Option("commander_group_rebase_gap",0.f);
            Option("commander_group_rebase_behind",300.f);
            Option("commander_group_rebase_seconds",10.f);
            Option("enabled",Global::Commander::Enabled?1.f:0.f);
            Option("advance",front?1.f:0.f);
            aiBuilderMgr.SetCommanderCombatOption("front_duty",(role==int(AiRole::FRONT) && front)?1.f:0.f);
            Option("leash",front?Global::Commander::FrontLeash:Global::Commander::HomeLeash);
            Option("scan",Global::Commander::Scan);
            Option("support",Global::Commander::SupportMetal);
            Option("min_value",Global::Commander::MinimumValue);
            Option("kill_reward",Global::Commander::KillReward);
            Option("hp_reserve",Global::Commander::HpReserve);
            Option("retreat",Global::Commander::Retreat);
            Option("recover",Global::Commander::Recover);
            Option("aggression",Global::Commander::AggressionWeight);
            Option("step",Global::Commander::Step);
            Option("max_approach",Global::Commander::MaxApproach);
            Option("max_seconds",Global::Commander::MaxSeconds);
            Option("align_seconds",Global::Commander::AlignSeconds);
            Option("shots",Global::Commander::Shots);
            Option("margin",Global::Commander::EnergyMargin);
            Option("cloak_seconds",Global::Commander::CloakSeconds);
            Option("escape_seconds",Global::Commander::EscapeSeconds);
            Option("friendly_margin",Global::Commander::FriendlyMargin);
            Option("front_workers",Global::Commander::FrontWorkers);
            Option("front_distance",Global::Commander::FrontDistance);
            Option("front_push_ahead",0.f);
            // D-356 push bound and end; D-357 corridor mex sweep. JSON supplies the
            // policy; the fallbacks equal the native defaults (legacy behaviour).
            Option("front_persistent",0.f);
            Option("front_radar_spacing",500.f);
            Option("front_mex_los",0.f);
            Option("cloak_energy_retreat",0.f);
            Option("cloak_retreat_distance",600.f);
            Option("cloak_energy_release",0.f); // D-472: 0 keeps the D-373 latch
            Option("health_retreat",.3f);
            Option("health_recover",.7f); // owner 2026-11-01: retreat under 30% until 70%
            Option("decoys",1.f);
            Option("decoy_bait",1.f);
            Option("decoy_health_retreat",.9f);
            Option("decoy_health_recover",.95f);
            Option("decoy_front_cloak_income",0.f);
            Option("health_shot_seconds",2.f);
            Option("commander_group_jammer_edge",0.f);
            Option("commander_group_jammer_gain",.25f);
            Option("commander_group_jammer_spacing",.6f);
            Option("commander_group_jammer_hold",10.f);
            Option("commander_group_sensor_defense_band",3.f);
            Option("commander_group_jammer_outage",60.f);
            Option("commander_group_jammer_income",25.f);
            // owner 2026-11-03: the probe Juno (commander.json commander_group_juno_*); native keeps it off until set.
            Option("commander_group_juno_probe",1.f);
            Option("commander_group_juno_metal",45.f);
            Option("commander_group_juno_energy",1200.f);
            Option("commander_group_juno_seconds",10.f);
            Option("commander_group_juno_porc_range",1900.f);
            Option("commander_group_juno_behind",250.f);
            Option("commander_group_juno_hold_seconds",180.f);
            Option("commander_group_juno_max",2.f);
            // owner 2026-12-02: group light AA against several attacking drones (commander.json commander_group_drone_*).
            Option("commander_group_drone_aa",1.f);
            Option("commander_group_drone_min",3.f);
            Option("commander_group_drone_radius",900.f);
            Option("commander_group_drone_seconds",8.f);
            Option("commander_group_drone_max",2.f);
            Option("commander_group_drone_cooldown",20.f);
            Option("commander_group_drone_reach",1200.f);
            Option("commander_group_defence_metal",50.f);
            Option("commander_group_defence_energy",1000.f);
            Option("commander_group_budget_seconds",30.f);
            Option("commander_group_budget_fraction",.25f);
            Option("commander_group_mex_upgrade",1.f);
            Option("commander_group_mex_priority",3.f);
            Option("commander_group_radar_priority",2.f);
            Option("commander_group_line_priority",1.f);
            Option("front_mex_defence",0.f);
            Option("front_mex_min_income",0.f);
            Option("front_mex_base_radius",Global::RoleSettings::Front::AllyRange);
            Option("front_line_enabled",0.f);
            Option("front_line_fog",1000.f);
            Option("front_fortify_bank",.5f);
            Option("front_fortify_priority",1.f);
            Option("front_fortify_advance",0.f);
            Option("front_line_spacing",1.5f);
            Option("front_defence_spacing",.5f);
            aiBuilderMgr.SetCommanderCombatOption("front_defence_definition",-1.f);
            array<string>@ defenceNames=aiSetupMgr.ConfigString("commander/combat/front_defence_definitions",
                "armllt,corllt,leglht,armbeamer,corhllt,legmg").split(",");
            for(uint i=0;i<defenceNames.length();++i) {
                CCircuitDef@ defence=ai.GetCircuitDef(defenceNames[i]);
                if(defence !is null) aiBuilderMgr.SetCommanderCombatOption("front_defence_definition",float(defence.id));
            }
            // D-475: the commander group's tactical queue, a reserved block of
            // launchers built by T2 seats that expansion work has no room for.
            // tactical_t2 0 keeps it off; the JSON enables it per profile.
            Option("commander_group_tactical_t2",0.f);
            Option("commander_group_tactical_metal",4000.f);
            Option("commander_group_tactical_energy",.25f);
            Option("commander_group_tactical_cols",3.f);
            Option("commander_group_tactical_rows",3.f);
            Option("commander_group_tactical_min_fill",.5f);
            Option("commander_group_tactical_rear",300.f);
            Option("commander_group_tactical_retry_seconds",10.f);
            Option("commander_group_tactical_order_seconds",300.f);
            // D-476: expansion jobs at once (one per constructor); 1 keeps the single job.
            Option("commander_group_expansion_jobs",1.f);
            // D-479: static artillery on the tactical queue (incomes 0: off).
            Option("commander_group_artillery_t2_income",0.f);
            Option("commander_group_artillery_t1_income",0.f);
            Option("commander_group_artillery_bank",.75f);
            Option("commander_group_artillery_spare",15.f);
            Option("commander_group_artillery_energy",.5f);
            Option("commander_group_artillery_energy_cover",1.f);
            // D-495: the T1 gun only for a target, at a site in its reach outside
            // every known enemy weapon. FRONT only: the profile veto (D-142) stays
            // for every other role, so their T1 income is forced to 0 below.
            Option("commander_group_artillery_t1_counter",1400.f);
            Option("commander_group_artillery_t1_value",1.f);
            Option("commander_group_artillery_t1_cluster",400.f);
            Option("commander_group_artillery_t1_mobile_range",820.f);
            Option("commander_group_artillery_t1_height_gain",.6f);
            Option("commander_group_artillery_t1_margin",64.f);
            Option("commander_group_artillery_t1_vision_seconds",30.f);
            Option("commander_group_artillery_t1_max",2.f);
            Option("commander_group_artillery_t1_eval_seconds",10.f);
            if(role!=int(AiRole::FRONT)) aiBuilderMgr.SetCommanderCombatOption("commander_group_artillery_t1_income",0.f);
            // D-480: the seat's T1 constructor collects base, then approach, mexes first (0: off).
            Option("commander_group_seat_mex",0.f);
            Option("commander_group_seat_base_radius",1200.f);
            Option("commander_group_seat_approach_ahead",0.f);
            Option("commander_group_seat_clear_radius",64.f);
            Option("commander_group_seat_skip_seconds",30.f);
            // D-483: construction turrets owed per finished T1 defence, T2 defence, other job.
            Option("commander_group_nano_t1",1.f);
            Option("commander_group_nano_t2",1.f);
            Option("commander_group_nano_other",1.f);
            // D-481: front-line geo fortification and the Cerberus guard (0: off).
            Option("commander_group_geo_fortify",0.f);
            Option("commander_group_geo_income",20.f);
            Option("commander_group_geo_front_radius",1800.f);
            Option("commander_group_geo_reclaim",1.f);
            Option("commander_group_geo_guard_front",2.f);
            Option("commander_group_geo_guard_front_offset",192.f);
            Option("commander_group_geo_guard_spacing",128.f);
            Option("commander_group_geo_guard_side_offset",192.f);
            Option("commander_group_geo_guard_seconds",240.f);
            {
                const array<string> keys={"commander_group_geo_definition","commander_group_geo_guard_definition",
                    "commander_group_geo_guard_front_definition","commander_group_geo_guard_side_definition"};
                const array<string> defaults={"armgmm,corbhmth,legrampart","corbhmth","armllt,corllt,leglht","armflak,corflak,legflak"};
                for(uint k=0;k<keys.length();++k) {
                    aiBuilderMgr.SetCommanderCombatOption(keys[k],-1.f);
                    array<string>@ names=aiSetupMgr.ConfigString("commander/combat/"+keys[k]+"s",defaults[k]).split(",");
                    for(uint i=0;i<names.length();++i) {
                        CCircuitDef@ def=ai.GetCircuitDef(names[i]);
                        if(def !is null) aiBuilderMgr.SetCommanderCombatOption(keys[k],float(def.id));
                    }
                }
            }
            // D-479 T2 and T1 artillery; D-495 the T1 guns that may take
            // counter-battery work (not the Amputator: 1000 range loses that duel).
            for(uint tier=0;tier<3;++tier) {
                const string key=tier==0?"commander_group_artillery_t2_definition"
                    :tier==1?"commander_group_artillery_t1_definition":"commander_group_artillery_t1_counter_definition";
                aiBuilderMgr.SetCommanderCombatOption(key,-1.f);
                array<string>@ names=aiSetupMgr.ConfigString("commander/combat/"+key+"s",
                    tier==0?"armamb,cortoast,legacluster":tier==1?"armguard,corpun,legcluster":"armguard,corpun").split(",");
                for(uint i=0;i<names.length();++i) {
                    CCircuitDef@ gun=ai.GetCircuitDef(names[i]);
                    if(gun !is null) aiBuilderMgr.SetCommanderCombatOption(key,float(gun.id));
                }
            }
            // Owner 2026-11-30 (CommanderPad.cpp): pad caps (0: off), the T2 heavy porc ahead of a
            // standing T2 special launcher, and T2 seats rebuilding the front's T2 jammers.
            Option("commander_group_pad_radius",500.f);
            Option("commander_group_pad_artillery_max",0.f);
            Option("commander_group_pad_hlt_max",0.f);
            Option("commander_group_pad_nano_max",0.f);
            // owner 2026-11-30: a finished defence's build chain (build_chain*.json "defence") adds no nano turret
            // while defence_chain_nano_max of that nano of ours stand within defence_chain_nano_radius (0: off). Every role.
            aiBuilderMgr.SetDefenceChainNanoCap(int(aiSetupMgr.ConfigFloat("commander/combat/defence_chain_nano_max",0.f)),
                aiSetupMgr.ConfigFloat("commander/combat/defence_chain_nano_radius",500.f));
            Option("commander_group_high_ground",0.f);          // owner 2026-11-30: group artillery onto nearby higher ground
            Option("commander_group_high_ground_radius",300.f);
            Option("commander_group_high_ground_gain",24.f);
            Option("commander_group_high_ground_forward",64.f);
            Option("commander_group_high_ground_air",0.f);      // owner 2026-12-02: unreachable high ground by AIR air constructors
            Option("commander_group_high_ground_air_pending_seconds",290.f);
            Option("commander_group_high_ground_air_serve_seconds",1200.f);
            Option("commander_group_high_ground_air_retry_seconds",600.f);
            Option("commander_group_high_ground_air_forward",300.f);   // owner 2026-12-04: air-only plateau ahead
            Option("commander_group_high_ground_air_prefer",64.f);     // ... beats a ground spot this much lower
            Option("commander_group_high_ground_far_radius",550.f);    // owner 2026-12-04: adjacent plateau past the radius
            Option("commander_group_high_ground_far_gain",64.f);
            Option("commander_group_launcher_heavy",0.f);
            Option("commander_group_launcher_heavy_ahead",260.f);
            Option("commander_group_launcher_heavy_radius",350.f);
            Option("commander_group_launcher_heavy_search",1400.f);
            Option("commander_group_launcher_heavy_bank",.5f);
            Option("commander_group_jammer_rebuild",0.f);
            Option("commander_group_jammer_rebuild_target",.6f);
            Option("commander_group_jammer_rebuild_behind",1000.f);
            Option("commander_group_jammer_rebuild_ahead",300.f);
            Option("commander_group_jammer_rebuild_seconds",5.f);
            Option("commander_group_jammer_rebuild_energy",500.f);
            {
                const array<string> keys={"commander_group_pad_hlt_definition","commander_group_pad_nano_definition","commander_group_launcher_definition",
                    "commander_group_launcher_heavy_definition"};
                // Overwatch, Warden, Cacophony; T1/T2 construction turrets; Paralyzer, Catalyst, Perdition; Pulsar, Bulwark, Bastion
                const array<string> defaults={"armhlt,corhlt,legmg","armnanotc,cornanotc,legnanotc,armnanotct2,cornanotct2,legnanotct2","armemp,cortron,legperdition","armanni,cordoom,legbastion"};
                for(uint k=0;k<keys.length();++k) {
                    aiBuilderMgr.SetCommanderCombatOption(keys[k],-1.f);
                    array<string>@ names=aiSetupMgr.ConfigString("commander/combat/"+keys[k]+"s",defaults[k]).split(",");
                    for(uint i=0;i<names.length();++i) {
                        CCircuitDef@ def=ai.GetCircuitDef(names[i]);
                        if(def !is null) aiBuilderMgr.SetCommanderCombatOption(keys[k],float(def.id));
                    }
                }
            }
            aiBuilderMgr.SetCommanderCombatOption("commander_group_tactical_definition",-1.f);
            array<string>@ tacticalNames=aiSetupMgr.ConfigString("commander/combat/commander_group_tactical_definitions",
                "armemp,cortron").split(",");   // owner 2026-11-13: Perditions only from FRONT tactical
            for(uint i=0;i<tacticalNames.length();++i) {
                CCircuitDef@ launcher=ai.GetCircuitDef(tacticalNames[i]);
                if(launcher !is null) aiBuilderMgr.SetCommanderCombatOption("commander_group_tactical_definition",float(launcher.id));
            }
            Option("front_line_depth",800.f);
            Option("front_mex_offset",160.f);
            Option("front_work_behind",400.f);
            Option("jam_safe",0.f);
            Option("jam_heavy_cost",900.f);
            // Owner 2026-11-25: FRONT commanders stay inside live friendly jammer cover.
            Option("jam_leash",0.f);
            Option("jam_leash_margin",64.f);
            Option("jam_leash_search",3000.f);
            Option("jam_leash_mobile_lead",128.f);
            Option("jam_leash_hold",0.f);          // owner 2026-11-25: jammer died -> hold behind our furthest lane porc
            Option("jam_leash_hold_behind",300.f);
            Option("front_push_screen",0.f);
            Option("front_push_until_seconds",0.f);
            Option("front_push_home_riot",0.f);
            Option("front_lane_margin",0.f);
            Option("front_mex_reach",0.f);
            Option("front_mex_behind",400.f);
            Option("front_mex_adopt_radius",0.f); // D-478: orphan-lane spots this AI owns (0: off)
            Option("front_mex_ahead",600.f);
            Option("front_mex_capture_enemy",0.f);
            Option("front_mex_turret_every",0.f);
            Option("front_mex_enemy_home",0.f);
            Option("front_standoff",Global::Commander::FrontStandoff);
            Option("front_radius",Global::Commander::FrontRadius);
            Option("front_threat",Global::Commander::FrontThreat);
            Option("front_recovery",Global::Commander::FrontRecovery?1.f:0.f);
            Option("front_repair_combat",0.f);
            Option("front_solar_income",0.f);
            Option("front_solar_max_income",0.f);
            Option("front_solar_storage",.2f);
            Option("front_solar_radius",300.f);
            Option("artillery_local_max",0.f);        // D-492: the group holds artillery back past this many near its commander (0: off)
            Option("artillery_local_radius",0.f);     // D-492: ... within this of the commander
            Option("front_solar_stall",0.f);          // D-490: the emergency solar also while energy stalls
            Option("front_keep_own_build",0.f);       // D-490: never swap the commander off its own construction
            Option("front_assist_break_energy",0.f);  // D-490: bank share under which an assist is broken off (0: off)
            Option("front_assist_close_seconds",0.f); // D-493: assist offers stay closed this long after a break
            Option("front_mex_seconds",Global::Commander::FrontMexSeconds);
            Option("front_stall_seconds",Global::Commander::FrontStallSeconds);
            Option("front_detour_seconds",Global::Commander::FrontDetourSeconds);
            Option("t3_decline_gate",Global::Commander::T3DeclineGate);
            Option("move_resend_seconds",Global::Commander::MoveResendSeconds);
            Option("fallback_goal_hold_seconds",Global::Commander::FallbackGoalHoldSeconds);
            Option("t3_immediate_shot",0.f);
            Option("t3_position_seconds",0.f);
            Option("t3_intercept",Global::Commander::T3Intercept);
            Option("t3_health",Global::Commander::T3Health);
            Option("t3_distance",Global::Commander::T3Distance);
            Option("afus_defence_radius",Global::Commander::AfusDefenceRadius);
            aiBuilderMgr.SetCommanderCombatOption("afus_def",-1.f);
            for(uint i=0;i<Global::Commander::AfusDefenceUnits.length();++i) {
                CCircuitDef@ afus=ai.GetCircuitDef(Global::Commander::AfusDefenceUnits[i]);
                if(afus !is null) aiBuilderMgr.SetCommanderCombatOption("afus_def",float(afus.id));
            }
            Option("detection_margin",Global::Commander::DetectionMargin);
            Option("fallback",Global::Commander::Fallback?1.f:0.f);
            Option("fallback_metal",Global::Commander::FallbackMetal);
            Option("fallback_range_scale",Global::Commander::FallbackRangeScale);
            Option("fallback_group_radius",Global::Commander::FallbackGroupRadius);
            Option("fallback_offset",Global::Commander::FallbackOffset);
            Option("fallback_search",Global::Commander::FallbackSearch);
            Option("fallback_prepare_seconds",Global::Commander::FallbackPrepareSeconds);
            Option("fallback_hold_seconds",Global::Commander::FallbackHoldSeconds);
            Option("fallback_porc_range",Global::Commander::FallbackPorcRange);
            Option("fallback_duel_seconds",Global::Commander::FallbackDuelSeconds);
            Option("fallback_duel_health",Global::Commander::FallbackDuelHealth);
            Option("sensor_memory",Global::Commander::SensorMemory);
            Option("t3_leash",Global::Commander::T3Leash);
            Option("t3_hold_seconds",Global::Commander::T3HoldSeconds);
            Option("t3_dodge_seconds",Global::Commander::T3DodgeSeconds);
            Option("t3_hunt_leash",Global::Commander::T3HuntLeash);
            Option("t3_screen",Global::Commander::T3Screen);
            Option("t3_hunt",Global::Commander::T3Hunt);
            Option("t3_artillery_approach",Global::Commander::T3ArtilleryApproach);
            Option("t3_trade",Global::Commander::T3Trade);
            Option("t3_cloaked_volley_risk",Global::Commander::T3CloakedVolleyRisk);
            Option("t3_retry_seconds",Global::Commander::T3RetrySeconds);
            Option("t3_bait_count",Global::Commander::T3BaitCount);
            Option("t3_bait_margin",Global::Commander::T3BaitMargin);
            Option("t3_bait_distance",Global::Commander::T3BaitDistance);
            Option("t3_bait_spacing",Global::Commander::T3BaitSpacing);
            Option("t3_bait_timeout",Global::Commander::T3BaitTimeout);
            // D-299 work ladder
            Option("line_income",Global::Commander::LineIncome);
            Option("line_min",Global::Commander::LineMin);
            Option("line_max",Global::Commander::LineMax);
            Option("line_radius",Global::Commander::LineRadius);
            Option("line_spacing",Global::Commander::LineSpacing);
            Option("line_hold_seconds",Global::Commander::LineHoldSeconds);
            Option("line_retry_seconds",Global::Commander::LineRetrySeconds);
            Option("timed_interval",Global::Commander::TimedInterval);
            Option("timed_until",Global::Commander::TimedUntil);
            Option("work_radius",Global::Commander::WorkRadius);
            Option("work_clearance",Global::Commander::WorkClearance);
            Option("repair_health",Global::Commander::RepairHealth);
            Option("reclaim_storage",Global::Commander::ReclaimStorage);
            Option("reclaim_metal",Global::Commander::ReclaimMetal);
            Option("radar_coverage",Global::Commander::RadarCoverage);
            Option("base_radius",Global::Commander::BaseRadius);
            Global::Commander::Work=aiSetupMgr.ConfigFloat("commander/combat/work",Global::Commander::Work?1.f:0.f)>0.f;
            aiBuilderMgr.SetCommanderCombatOption("work",Global::Commander::Work?1.f:0.f);
            const string baitName=aiSetupMgr.ConfigString("commander/combat/t3_bait_unit",
                UnitHelpers::GetStaticLLTNameForSide(side));
            CCircuitDef@ bait=ai.GetCircuitDef(baitName);
            aiBuilderMgr.SetCommanderCombatOption("t3_bait_def",bait is null?-1.f:float(bait.id));
            for(uint i=0;i<overrideKeys.length();++i)
                aiBuilderMgr.SetCommanderCombatOption(overrideKeys[i],overrideValues[i]);
            Global::Commander::FrontRadius=AiMax(100.f,aiSetupMgr.ConfigFloat("commander/combat/front_radius",Global::Commander::FrontRadius));
            Global::Commander::FrontRadarSpacing=AiMax(100.f,aiSetupMgr.ConfigFloat("commander/combat/front_radar_spacing",Global::Commander::FrontRadarSpacing));
            Global::Commander::FrontLaserSpacing=AiMax(100.f,aiSetupMgr.ConfigFloat("commander/combat/front_laser_spacing",Global::Commander::FrontLaserSpacing));
            Global::Commander::DonorReserve=AiMax(0.f,aiSetupMgr.ConfigFloat("commander/combat/donor_reserve",Global::Commander::DonorReserve));
            Global::Commander::GrantLimit=AiMax(1.f,aiSetupMgr.ConfigFloat("commander/combat/grant_limit",Global::Commander::GrantLimit));
            Global::Commander::EnergyRequestSeconds=AiMax(1.f,aiSetupMgr.ConfigFloat("commander/combat/request_seconds",Global::Commander::EnergyRequestSeconds));
            Global::Commander::GrantSeconds=AiMax(1.f,AiMin(10.f,aiSetupMgr.ConfigFloat("commander/combat/grant_seconds",Global::Commander::GrantSeconds)));
            GenericHelpers::LogUtil("[Commander] policy role="+role+" advance="+front,1);
        }
        CommanderFront::Update();
        CommanderEnergy::Update();
    }
}
