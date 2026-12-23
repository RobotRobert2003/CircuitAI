void test_naval_endpoints_reject_map_corner_and_invalid_water() {
    Check(SeaMath::NavalEndpointValid(3136,6496,8192,8192,-20,0,0,64));
    Check(!SeaMath::NavalEndpointValid(0,0,8192,8192,-20,0,0,64));
    Check(!SeaMath::NavalEndpointValid(32,512,8192,8192,-20,0,0,64));
    Check(!SeaMath::NavalEndpointValid(3136,6496,8192,8192,-7,0,0,64));
    Check(!SeaMath::NavalEndpointValid(3136,6496,8192,8192,-20,1,0,64));
}
void test_sea_checkpoints_keep_lane_spacing_and_choose_behind_the_fleet() {
    Check(SeaMath::CheckpointSpaced(.2f,-1.0f,.2f,.06f));
    Check(!SeaMath::CheckpointSpaced(.19f,-1.0f,.2f,.06f));
    Check(!SeaMath::CheckpointSpaced(.25f,.2f,.2f,.06f));
    Check(SeaMath::CheckpointSpaced(.26f,.2f,.2f,.06f));
    array<float> checkpoints={.2f,.36f,.61f,.82f};
    Check(SeaMath::CheckpointBehind(checkpoints,.19f)==-1);
    Check(SeaMath::CheckpointBehind(checkpoints,.2f)==0);
    Check(SeaMath::CheckpointBehind(checkpoints,.6f)==1);
    Check(SeaMath::CheckpointBehind(checkpoints,.81f)==2);
    Check(SeaMath::CheckpointBehind(checkpoints,.99f)==3);
}
void test_t1_submarine_stream_waits_for_completed_fusions() {
    Check(SeaMath::T1SubmarineStreamReady(true,true,0,0));
    Check(!SeaMath::T1SubmarineStreamReady(true,true,0,2));
    Check(!SeaMath::T1SubmarineStreamReady(true,true,1,2));
    Check(SeaMath::T1SubmarineStreamReady(true,true,2,2));
    Check(!SeaMath::T1SubmarineStreamReady(true,false,3,2));
    Check(!SeaMath::T1SubmarineStreamReady(false,true,3,2));
}
void test_t1_submarine_home_defense_is_bounded_and_threat_driven() {
    Check(SeaMath::T1SubmarineHomeDefenseNeed(true,3,0,4));
    Check(!SeaMath::T1SubmarineHomeDefenseNeed(true,3,1,4));
    Check(!SeaMath::T1SubmarineHomeDefenseNeed(false,0,0,4));
    Check(!SeaMath::T1SubmarineHomeDefenseNeed(true,0,0,0));
}
void test_expansion_guards_do_not_take_light_assault_wave_ships() {
    Check(!SeaMath::ExpansionEscortCandidate(true,true,true,false));
    Check(!SeaMath::ExpansionEscortCandidate(true,true,false,true));
    Check(SeaMath::ExpansionEscortCandidate(true,true,false,false));
    Check(!SeaMath::ExpansionEscortCandidate(false,true,false,false));
    Check(SeaMath::ExpansionEscortShortfall(true,4,2,0)==2);
    Check(SeaMath::ExpansionEscortShortfall(true,4,3,1)==0);
    Check(SeaMath::ExpansionEscortShortfall(false,4,0,0)==0);
}
void test_submarine_target_commit_rejects_only_nonurgent_flips() {
    Check(SeaMath::HoldCommittedSubmarineTarget(7*SECOND,8,10,11,false,false));
    Check(!SeaMath::HoldCommittedSubmarineTarget(8*SECOND,8,10,11,false,false));
    Check(!SeaMath::HoldCommittedSubmarineTarget(7*SECOND,8,10,11,false,true));
    Check(SeaMath::HoldCommittedSubmarineTarget(7*SECOND,8,10,11,true,true));
}
void test_recovery_lane_waits_until_main_fleet_passes_the_wreck() {
    Check(SeaMath::RecoveryLaneSide(1000,1600,384)==1);
    Check(SeaMath::RecoveryLaneSide(1600,1000,384)==-1);
    Check(SeaMath::RecoveryLaneSide(1000,1200,384)==0);
    Check(SeaMath::RecoveryLaneSide(-1,1000,384)==2);
}
void test_recovery_ignores_known_surface_hulls_without_anti_sub() {
    Check(!SeaMath::RecoveryContactDanger(true,true,false));
    Check(!SeaMath::RecoveryContactDanger(true,false,false));
    Check(SeaMath::RecoveryContactDanger(true,true,true));
    Check(SeaMath::RecoveryContactDanger(true,false,true));
    Check(SeaMath::RecoveryContactDanger(false,true,false));
}
void test_native_wave_recall_uses_losses_not_the_launch_ship_floor() {
    Check(!SeaMath::NativeSurfaceBattleRebuild(13,14,.4f));
    Check(!SeaMath::NativeSurfaceBattleRebuild(4,5,.4f));
    Check(SeaMath::NativeSurfaceBattleRebuild(3,5,.4f));
    Check(SeaMath::NativeSurfaceBattleRebuild(8,14,.4f));
    Check(!SeaMath::NativeSurfaceBattleRebuild(9,14,.4f));
    Check(SeaMath::NativeSurfaceBattleRebuild(0,5,.4f));
}
void test_native_casualties_do_not_infer_destruction_from_damage_or_departure() {
    Check(!SeaMath::NativeSurfaceCasualtyRecall(0,12,.4f));
    Check(!SeaMath::NativeSurfaceCasualtyRecall(1,12,.4f));
    Check(!SeaMath::NativeSurfaceCasualtyRecall(2,18,.4f));
    Check(!SeaMath::NativeSurfaceCasualtyRecall(4,12,.4f));
    Check(SeaMath::NativeSurfaceCasualtyRecall(5,12,.4f));
    Check(SeaMath::NativeSurfaceCasualtyRecall(2,5,.4f));
    Check(!SeaMath::NativeSurfaceCasualtyRecall(0,0,.4f));
}
void test_active_fleet_regroups_only_when_local_enemy_is_stronger() {
    Check(!SeaMath::ActiveFleetRegroup(1000,0,1.5f));
    Check(!SeaMath::ActiveFleetRegroup(1000,1000,1.5f));
    Check(!SeaMath::ActiveFleetRegroup(1000,999,1.5f));
    Check(!SeaMath::ActiveFleetRegroup(1000,1100,1.5f));
    Check(!SeaMath::ActiveFleetRegroup(1000,1500,1.5f));
    Check(SeaMath::ActiveFleetRegroup(1000,1501,1.5f));
    Check(SeaMath::ActiveFleetRegroup(1000,1100,1.05f));
    Check(!SeaMath::ActiveFleetRegroup(0,1000,1.5f));
    Check(SeaMath::ActiveFleetAttackPermission(1000,1200,true));
    Check(!SeaMath::ActiveFleetAttackPermission(1000,1200,false));
    Check(!SeaMath::ActiveFleetAttackPermission(0,200,true));
    Check(!SeaMath::DefendAttackReady(1000,1200,1.15f));
    Check(!SeaMath::DefendAttackReady(1100,1000,1.15f));
    Check(SeaMath::DefendAttackReady(1200,1000,1.15f));
    Check(!SeaMath::DefendAttackReady(2000,0,1.15f));
}
void test_harbor_defense_needs_an_enemy_at_home() {
    Check(SeaMath::HarborDefenseThreat(true,false,1200.0f*1200.0f,1800.0f));
    Check(!SeaMath::HarborDefenseThreat(false,false,0.0f,1800.0f));
    Check(SeaMath::HarborDefenseThreat(false,true,1200.0f*1200.0f,1800.0f));
    Check(!SeaMath::HarborDefenseThreat(true,true,1801.0f*1801.0f,1800.0f));
    Check(!SeaMath::HarborDefenseThreat(true,true,0.0f,0.0f));
}
void test_all_sea_maps_do_not_share_too_few_naval_corridors() {
    Check(SeaMath::NavalCorridorSeatsDistinct(8,8));
    Check(SeaMath::NavalCorridorSeatsDistinct(9,8));
    Check(!SeaMath::NavalCorridorSeatsDistinct(4,8));
    Check(!SeaMath::NavalCorridorSeatsDistinct(1,2));
    Check(SeaMath::NavalCorridorSeatsDistinct(0,0));
}
void test_squad_wave_requires_two_more_hulls_after_each_launch() {
    Check(SeaMath::SquadNextWaveShips(5,2)==7);
    Check(SeaMath::SquadNextWaveShips(7,2)==9);
    Check(SeaMath::SquadNextWaveShips(0,2)==0);
    Check(SeaMath::SquadNextWaveShips(5,0)==0);
    Check(SeaMath::SquadWaveMinimum(true,5,7)==5);
    Check(SeaMath::SquadWaveMinimum(false,5,7)==7);
    Check(SeaMath::SquadWaveMinimum(false,5,9)==9);
    Check(SeaMath::SquadWaveMinimum(false,5,0)==5);
}
void test_fleet_wave_requirement_never_waits_for_missing_dead_hulls() {
    Check(SeaMath::FleetWaveMinimum(0,5,2)==5);
    Check(SeaMath::FleetWaveMinimum(5,5,2)==7);
    Check(SeaMath::FleetWaveRequirement(68,5,2,5)==5);
    Check(SeaMath::FleetWaveRequirement(68,5,2,55)==55);
    Check(SeaMath::FleetWaveRequirement(68,5,2,70)==70);
    Check(SeaMath::FleetWaveRequirement(0,5,2,3)==5);
    Check(SeaMath::TierTwoWaveRequirement(true,60,2,2,4)==4);
    Check(SeaMath::TierTwoWaveRequirement(true,60,2,2,64)==62);
    Check(SeaMath::TierTwoWaveRequirement(true,60,2,2,0)==0);
    Check(SeaMath::TierTwoWaveRequirement(true,0,2,2,1)==1);
    Check(SeaMath::TierTwoWaveRequirement(false,60,2,2,64)==0);
}
void test_t2_wave_core_escalates_from_last_committed_frontline_count() {
    Check(SeaMath::TierTwoWaveMinimum(false,4,2,2)==0);
    Check(SeaMath::TierTwoWaveMinimum(true,0,2,2)==2);
    Check(SeaMath::TierTwoWaveMinimum(true,2,2,2)==4);
    Check(SeaMath::TierTwoWaveMinimum(true,7,2,2)==9);
    Check(SeaMath::TierTwoWaveMinimum(true,0,2,2)==2);
}
void test_main_fleet_wave_grows_from_actual_committed_ship_count() {
    Check(SeaMath::FleetWaveMinimum(0,5,2)==5);
    Check(SeaMath::FleetWaveMinimum(3,5,2)==5);
    Check(SeaMath::FleetWaveMinimum(11,5,2)==13);
    Check(SeaMath::FleetWaveMinimum(68,5,0)==5);   // growth 0: fixed minimum, no ratchet
    Check(SeaMath::TierTwoWaveMinimum(true,7,2,0)==2);
    Check(SeaMath::FleetStrengthAllowsAttack(0.0f,1000.0f,.9f));
    Check(SeaMath::FleetStrengthAllowsAttack(900.0f,1000.0f,.9f));
    Check(!SeaMath::FleetStrengthAllowsAttack(901.0f,1000.0f,.9f));
    Check(!SeaMath::FleetStrengthAllowsAttack(10.0f,0.0f,.9f));
    Check(SeaMath::FleetStrengthAllowsAttack(5000.0f,1000.0f,0.0f));
    Check(SeaMath::FleetStrengthAllowsAttack(-2147483648.0f,1000.0f,.9f));
}
void test_missile_ship_waits_for_ten_completed_frontline_t2() {
    Check(SeaMath::MissileShipProductionReady(0,0));
    Check(!SeaMath::MissileShipProductionReady(9,10));
    Check(SeaMath::MissileShipProductionReady(10,10));
    Check(SeaMath::MissileShipProductionReady(12,10));
}
void test_fleet_health_fallback_uses_sixty_and_seventy_percent_hysteresis() {
    Check(SeaMath::FleetHealthFallback(false,.59f,.60f,.70f));
    Check(!SeaMath::FleetHealthFallback(false,.60f,.60f,.70f));
    Check(SeaMath::FleetHealthFallback(true,.69f,.60f,.70f));
    Check(!SeaMath::FleetHealthFallback(true,.70f,.60f,.70f));
    Check(!SeaMath::FleetHealthFallback(false,.20f,0.0f,0.0f));
    Check(SeaMath::FleetHealthLocalMember(1099.0f*1099.0f,1100.0f));
    Check(!SeaMath::FleetHealthLocalMember(1101.0f*1101.0f,1100.0f));
}
void test_strength_retry_checks_both_budgets_and_expires_while_waiting() {
    const float metal=SeaMath::NativeSurfaceRetryRequirement(100,1000,1.05f,true,false);
    const float power=SeaMath::NativeSurfaceRetryRequirement(150,200,1.05f,true,false);
    Check(SeaMath::NativeSurfaceWaveReady(5,1050,metal,5,1.0f));
    Check(!SeaMath::NativeSurfaceWaveReady(5,1040,metal,5,1.0f));
    Check(SeaMath::NativeSurfaceWavePowerReady(210,power));
    Check(!SeaMath::NativeSurfaceWavePowerReady(209,power));
    Check(SeaMath::NativeSurfaceRetryActive(1799,1800));
    Check(!SeaMath::NativeSurfaceRetryActive(1800,1800));
    Check(!SeaMath::NativeSurfaceRetryActive(1801,1800));
    Check(SeaMath::NativeSurfaceRetryRequirement(150,200,1.05f,false,false)==150);
    Check(SeaMath::NativeSurfaceRetryRequirement(150,200,1.05f,true,true)==150);
    Check(SeaMath::NativeSurfaceRetryRequirement(300,200,1.05f,true,false)==300);
}
void test_tidal_reclaim_preserves_energy_margin_and_refund_storage() {
    Check(SeaMath::TidalReclaimFits(3000,1500,400,0,1.15f,100,1000,300,0));
    Check(!SeaMath::TidalReclaimFits(2100,1500,400,0,1.15f,100,1000,300,0));
    Check(!SeaMath::TidalReclaimFits(3000,1500,400,1000,1.15f,100,1000,300,0));
    Check(!SeaMath::TidalReclaimFits(3000,1500,400,0,1.15f,800,1000,300,0));
    Check(!SeaMath::TidalReclaimFits(3000,1500,400,0,1.15f,100,0,300,0));
    Check(SeaMath::EconomyFootprintsOverlap(100,80,120,100,24,24));
    Check(!SeaMath::EconomyFootprintsOverlap(150,80,120,100,24,24));
    Check(!SeaMath::EconomyFootprintsOverlap(100,130,120,100,24,24));
    Check(SeaMath::GantryHoverTurn(0,0,10));
    Check(SeaMath::GantryHoverTurn(0,9,10));
    Check(!SeaMath::GantryHoverTurn(0,10,10));
    Check(SeaMath::GantryHoverTurn(1,10,10));
    Check(SeaMath::GantryHoverTurn(1,19,10));
    Check(!SeaMath::GantryHoverTurn(1,20,10));
}
void test_assault_sub_response_forms_a_swarm_for_any_live_threat() {
    Check(SeaMath::AssaultSubResponseTarget(true,0,3,2.0f)==0);
    Check(SeaMath::AssaultSubResponseTarget(true,1,3,2.0f)==3);
    Check(SeaMath::AssaultSubResponseTarget(true,2,3,2.0f)==4);
    Check(SeaMath::AssaultSubResponseTarget(true,10,3,1.25f)==13);
    Check(SeaMath::AssaultSubResponseTarget(false,20,10,2.0f)==0);
    Check(SeaMath::AssaultSubResponseTarget(true,20,0,2.0f)==0);
}
void test_assault_sub_response_needs_surface_frontline_after_initial_three() {
    Check(SeaMath::AssaultSubResponseAllowed(20,3,0,2)==3);
    Check(SeaMath::AssaultSubResponseAllowed(20,3,1,2)==3);
    Check(SeaMath::AssaultSubResponseAllowed(20,3,2,2)==4);
    Check(SeaMath::AssaultSubResponseAllowed(20,3,6,2)==6);
    Check(SeaMath::AssaultSubResponseAllowed(5,3,20,2)==5);
    Check(SeaMath::AssaultSubResponseAllowed(20,3,0,0)==20);
    Check(SeaMath::SubmarineBattleRearTarget(3,4)==0);
    Check(SeaMath::SubmarineBattleRearTarget(4,4)==1);
    Check(SeaMath::SubmarineBattleRearTarget(8,4)==2);
}
void test_cheap_drones_do_not_create_naval_aa_threat() {
    Check(SeaMath::NavalAirResponseCost(45,45)==0);
    Check(SeaMath::NavalAirResponseCost(45,15)==30);
    Check(SeaMath::NavalAirResponseCost(10,20)==0);
    Check(SeaMath::LegionFrigateHoverCovered(5,10,0,2));
    Check(!SeaMath::LegionFrigateHoverCovered(5,9,0,2));
    Check(SeaMath::LegionFrigateHoverCovered(5,0,1,2));
}
void test_sea_cohesion_accepts_one_connected_chain_not_disconnected_pairs() {
    array<AIFloat3> chain={AIFloat3(0,0,0),AIFloat3(80,0,0),AIFloat3(160,0,0),AIFloat3(240,0,0)};
    Check(SeaMath::ConnectedCohesionCount(chain,100)==4);
    array<AIFloat3> split={AIFloat3(0,0,0),AIFloat3(80,0,0),AIFloat3(500,0,0),AIFloat3(580,0,0)};
    Check(SeaMath::ConnectedCohesionCount(split,100)==2);
}
void test_legion_torpedo_hulls_use_water_range_for_surfaced_targets() {
    Check(SeaMath::NavalRangeSlot(false,false,true,false)==2);
    Check(SeaMath::NavalRangeSlot(false,false,true,true)==1);
    Check(SeaMath::NavalRangeSlot(true,false,true,true)==2);
    Check(SeaMath::NavalRangeSlot(false,true,true,true)==2);
}
void test_control_requires_positive_survey_and_fleet_evidence() {
    Check(SeaMath::ControlState(0,1000,300,90,0,10,.6f,600)==0);
    Check(SeaMath::ControlState(0,1000,300,90,6,10,.6f,600)==3);
    Check(SeaMath::ControlState(0,100,300,90,10,10,.6f,600)==0);
    Check(SeaMath::ControlState(0,1000,30,90,10,10,.6f,600)==0);
    Check(SeaMath::ControlState(0,1000,300,90,0,0,.6f,600)==0);
}
void test_control_revokes_on_contact_and_distinguishes_advantage() {
    Check(SeaMath::ControlState(1000,1000,300,90,10,10,.6f,600)==1);
    Check(SeaMath::ControlState(1000,1600,300,90,10,10,.6f,600)==2);
    Check(SeaMath::ControlState(0,1600,300,90,5,10,.6f,600)==0);
}
void test_scout_raids_reject_hidden_submerged_allied_and_outmatching_targets() {
    Check(SeaMath::ScoutRaidTarget(32,true,false,300,0,96));
    Check(SeaMath::ScoutRaidTarget(0,true,true,650,300,96));
    Check(!SeaMath::ScoutRaidTarget(0,true,true,300,650,96));
    Check(!SeaMath::ScoutRaidTarget(0,false,false,650,0,96));
    Check(!SeaMath::ScoutRaidTarget(128,true,false,650,0,96));
    Check(!SeaMath::ScoutRaidTarget(2,true,false,650,0,96));
    Check(!SeaMath::ScoutRaidTarget(1,true,false,650,0,96));
    Check(!SeaMath::ScoutRaidTarget(16,false,false,650,0,96));
    Check(!SeaMath::ScoutRaidTarget(0,true,true,396,300,96));
}
void test_recovery_danger_radius_covers_underwater_weapon_range() {
    Check(SeaMath::RecoveryDangerRadius(600,0)==600);
    Check(SeaMath::RecoveryDangerRadius(600,400)==600);
    Check(SeaMath::RecoveryDangerRadius(600,700)==828);
    Check(SeaMath::RecoveryDangerRadius(-1,-1)==0);
}
void test_scout_assembly_does_not_release_understrength_suicide_wave() {
    Check(SeaMath::ScoutRaidExpired(10,30,90,2,2,3,false));
    Check(!SeaMath::ScoutRaidExpired(10,30,90,3,2,3,false));
    Check(SeaMath::ScoutRaidExpired(31,30,90,3,2,3,false));
    Check(!SeaMath::ScoutRaidExpired(31,30,90,3,3,3,true));
    Check(SeaMath::ScoutRaidExpired(91,30,90,3,3,3,true));
}
void test_squad_leg_release_needs_ship_weighted_majority() {
    Check(SeaMath::SquadLegReady(17,20,.85f));
    Check(!SeaMath::SquadLegReady(16,20,.85f));
    Check(SeaMath::SquadLegReady(34,40,.85f));
    Check(!SeaMath::SquadLegReady(33,40,.85f));
    Check(!SeaMath::SquadLegReady(0,20,.85f));
    Check(!SeaMath::SquadLegReady(20,0,.85f));
}
void test_invasion_replans_only_uncommitted_or_dead_slots() {
    Check(SeaMath::ReplanInvasionSlot(-1,false,false));
    Check(SeaMath::ReplanInvasionSlot(4,true,true));
    Check(SeaMath::ReplanInvasionSlot(0,false,true));
    Check(SeaMath::ReplanInvasionSlot(0,true,false));
    Check(!SeaMath::ReplanInvasionSlot(0,true,true));
    for (int state=1;state<=3;++state)
        Check(!SeaMath::ReplanInvasionSlot(state,false,false));
}
void test_conversion_counts_active_draw_and_pending_capacity_once() {
    // 2000 income, 300 productive spending, 700 conversion, 980 completed +
    // committed capacity, 100 reserve: another 620 E/s can be converted.
    Check(SeaMath::ConversionGap(2000,1000,700,980,100)==620);
    Check(SeaMath::ConversionGap(2000,300,0,980,100)==620);
    Check(SeaMath::ConversionGap(2000,1000,700,1580,100)==20);
    Check(SeaMath::ConversionGap(500,1000,0,70,100)==0);
    Check(SeaMath::ConversionGap(500,0,50,70,100)==330);
}
void test_pre_t2_submarine_baseline_waits_for_surface_core() {
    Check(!SeaMath::PreT2SubmarineBaseline(false,false,5,6));
    Check(SeaMath::PreT2SubmarineBaseline(false,false,6,6));
    Check(SeaMath::PreT2SubmarineBaseline(false,true,0,6));
    Check(SeaMath::PreT2SubmarineBaseline(true,false,0,6));
    Check(SeaMath::PreT2SubmarineBaseline(false,false,0,0));
}
void test_conversion_uses_surplus_and_activation_bank_not_metal_income_ceiling() {
    Check(SeaMath::ConversionReady(false,750,1000,.75f,2000,250,620,600,0,3));
    Check(!SeaMath::ConversionReady(false,725,1000,.75f,2000,250,60,70,2,3));
    Check(SeaMath::ConversionReady(false,725,1000,.75f,2000,250,70,70,2,3));
    Check(!SeaMath::ConversionReady(false,725,1000,.75f,2000,250,69,70,2,3));
    Check(SeaMath::ConversionReady(false,725,1000,.75f,4000,250,600,600,2,3));
    Check(!SeaMath::ConversionReady(false,725,1000,.75f,4000,250,599,600,2,3));
    Check(!SeaMath::ConversionReady(false,724,1000,.75f,2000,250,620,600,0,3));
    Check(!SeaMath::ConversionReady(false,900,1000,.75f,2000,250,449,600,0,3));
    Check(!SeaMath::ConversionReady(false,900,1000,.75f,2000,250,620,600,3,3));
    Check(!SeaMath::ConversionReady(true,1000,1000,.75f,2000,250,620,600,0,3));
    Check(!SeaMath::ConversionReady(false,0,0,.75f,2000,250,620,600,0,3));
    Check(!SeaMath::ConversionReady(false,590,1000,0,2000,250,620,600,0,3));
    Check(SeaMath::EconomyPatchColumns(48,true,false)==6);
    Check(SeaMath::EconomyPatchColumns(6,true,true)==3);
    Check(SeaMath::EconomyPatchColumns(6,false,false)==3);
    Check(SeaMath::EconomyPatchColumns(4,false,false)==2);
    Check(SeaMath::EconomyPatchColumns(2,false,false)==2);
}
void test_sea_eco_fallback_waits_for_both_layouts_to_fail() {
    Check(!SeaMath::EconomyPadFallbackReady(1,2,1,1,false));
    Check(!SeaMath::EconomyPadFallbackReady(2,2,0,1,false));
    Check(!SeaMath::EconomyPadFallbackReady(2,2,1,1,true));
    Check(SeaMath::EconomyPadFallbackReady(2,2,1,1,false));
    Check(SeaMath::EconomyPadFallbackReady(3,2,2,1,false));
    Check(!SeaMath::EconomyPadFallbackReady(2,0,1,1,false));
    Check(!SeaMath::EconomyPadFallbackReady(2,2,1,0,false));
}
void test_fusion_investment_needs_sustained_income_and_uncommitted_bank() {
    Check(SeaMath::CapitalEnergyReady(35,1200,300,1000,5200,33500,360,.45f,30,1200));
    Check(!SeaMath::CapitalEnergyReady(29,1200,6000,50000,5200,33500,360,.45f,30,1200));
    Check(!SeaMath::CapitalEnergyReady(35,1199,6000,50000,5200,33500,360,.45f,30,1200));
    Check(!SeaMath::CapitalEnergyReady(35,1200,99,1000,5200,33500,360,.45f,30,1200));
    Check(!SeaMath::CapitalEnergyReady(35,1200,300,499,5200,33500,360,.45f,30,1200));
    Check(!SeaMath::CapitalEnergyReady(30,1200,100,1000,5200,33500,360,.45f,30,1200));
}
void test_seaplane_requires_sustained_income_even_with_gifted_bank() {
    Check(!SeaMath::SeaplaneEconomyReady(false,80,1500,100000,100000,1450,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,79.9f,1500,100000,100000,1450,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1499,100000,100000,1450,5000,80,1500,500,1000));
}
void test_sea_control_requires_complete_recent_coverage_and_quiet() {
    Check(SeaMath::SeaSecured(0,1,0,900,900));
    Check(!SeaMath::SeaSecured(-1,1,0,900,900));
    Check(!SeaMath::SeaSecured(0,.999f,0,900,900));
    Check(!SeaMath::SeaSecured(0,1,1,900,900));
    Check(!SeaMath::SeaSecured(0,1,-1,900,900));
    Check(!SeaMath::SeaSecured(0,1,0,899,900));
    Check(!SeaMath::SeaSecured(0,1,0,-1,900));
}
void test_invasion_admission_needs_escort_predecessor_and_both_resources() {
    Check(SeaMath::InvasionFactoryReady(true,true,true,true,150,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(false,true,true,true,150,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(true,false,true,true,150,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(true,true,false,true,150,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(true,true,true,false,150,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(true,true,true,true,149,5000,150,5000));
    Check(!SeaMath::InvasionFactoryReady(true,true,true,true,150,4999,150,5000));
}
void test_seaplane_preserves_full_cost_and_reserve_after_commitments() {
    Check(SeaMath::SeaplaneEconomyReady(true,80,1500,1950,6000,1450,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1500,1949,6000,1450,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1500,1950,5999,1450,5000,80,1500,500,1000));
    // A 400-metal queued commitment is unavailable even with 2300 banked.
    Check(!SeaMath::SeaplaneEconomyReady(true,100,2000,2300-400,10000,1450,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,100,2000,-100,10000,1450,5000,80,1500,500,1000));
}
void test_seaplane_uses_actual_faction_and_modified_costs() {
    Check(SeaMath::SeaplaneEconomyReady(true,80,1500,1900,6500,1400,5500,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1500,1950,6000,2900,10000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1500,1950,6000,-1,5000,80,1500,500,1000));
    Check(!SeaMath::SeaplaneEconomyReady(true,80,1500,1950,6000,1450,5000,80,1500,-1,1000));
}

void test_rear_fusion_footprint_keeps_protected_margin() {
    Check(SeaMath::RearFootprint(-160,96,64));
    Check(!SeaMath::RearFootprint(-159,96,64));
    Check(!SeaMath::RearFootprint(160,96,64));
    Check(!SeaMath::RearFootprint(-160,-1,64));
}
void test_shared_factory_support_budget_and_pending_power() {
    Check(SeaMath::ProductionShare(300,1200)==.25f);
    Check(SeaMath::ProductionShare(900,1200)==.75f);
    Check(SeaMath::ProductionShare(300,300)==1);
    Check(SeaMath::ProductionShare(0,0)==0);
    Check(SeaMath::ProductionShare(300,0)==0);
    Check(SeaMath::SupportNeeded(1000,800,300,200,40));
    Check(!SeaMath::SupportNeeded(899,800,300,200,40));
    // Framed/queued 200 BP removes a shortage even before it becomes usable.
    Check(!SeaMath::SupportNeeded(1000,1000,300,200,40));
    Check(!SeaMath::SupportNeeded(20000,8300,300,200,40));
    Check(SeaMath::SupportNeeded(20000,8100,300,200,40));
}
void test_counter_admission_and_time_to_coverage() {
    // Existing and queued coverage together prevent duplicate responses.
    Check(SeaMath::Deficit(1500,900,600)==0);
    Check(SeaMath::Deficit(1500,900,300)==300);
    // Prefer the timely adequate escort over a capital hull for a small raid.
    Check(SeaMath::CounterScore(300,400,10,true)>SeaMath::CounterScore(300,10000,120,true));
    Check(SeaMath::CounterScore(300,400,10,false)==0);
    Check(SeaMath::CounterScore(300,400,0,true)==0);
    Check(SeaMath::CounterScore(0,400,10,true)==0);
    Check(SeaMath::CounterScore(300,0,10,true)==0);
    // A lower income tech transition is still constrained by its full package.
    Check(!SeaMath::TechReady(30,800,800,2000,30,800,800,4400,22000,150,.65));
    Check(SeaMath::TechReady(30,800,1500,2000,30,800,800,4400,22000,150,.65));
    Check(!SeaMath::TechReady(30,799,5000,2000,30,800,800,4400,22000,150,.65));
    Check(!SeaMath::LateTechReady(14*60*SECOND,15,0,true,40,800,16,400));
    Check(SeaMath::LateTechReady(15*60*SECOND,15,0,true,40,800,16,400));
    Check(!SeaMath::LateTechReady(20*60*SECOND,15,1,true,80,1200,16,400));
    Check(!SeaMath::LateTechReady(20*60*SECOND,15,0,false,80,1200,16,400));
    Check(!SeaMath::LateTechReady(20*60*SECOND,15,0,true,15,800,16,400));
}
void test_canceled_unframed_berth_is_retryable() {
    Check(SeaMath::RetryBerth(true,false,0));
    Check(!SeaMath::RetryBerth(true,true,0));
    Check(!SeaMath::RetryBerth(true,false,1));
    Check(!SeaMath::RetryBerth(true,false,2));
    Check(!SeaMath::RetryBerth(true,false,3));
    Check(!SeaMath::RetryBerth(true,false,-1));
    Check(!SeaMath::RetryBerth(false,false,0));
}
void test_safety_interruption_restarts_unchanged_site_timer() {
    Check(SeaMath::RestartStability(-1,false));
    Check(SeaMath::RestartStability(1200,true));
    Check(!SeaMath::RestartStability(1200,false));
}

void test_yard_whole_footprint_stays_forward_of_economy() {
    Check(SeaMath::ForwardFootprint(300,100,72,128));
    Check(!SeaMath::ForwardFootprint(299,100,72,128));
    Check(!SeaMath::ForwardFootprint(300,-1,72,128));
    Check(!SeaMath::ForwardFootprint(300,100,72,-1));
}

void test_aa_screen_slots_stay_separate_and_overlap() {
    // Reinforcements/losses do not move survivors' slots. Fixed six columns
    // form as many rows as necessary rather than collapsing to a centre.
    for (int n=0;n<120;++n) for (int j=0;j<n;++j)
        Check(SeaMath::AAColumn(n,6)!=SeaMath::AAColumn(j,6)
            || SeaMath::AARow(n,6)!=SeaMath::AARow(j,6));
    Check(SeaMath::AAColumn(0,6)==0 && SeaMath::AAColumn(1,6)==1 && SeaMath::AAColumn(2,6)==-1);
    Check(SeaMath::AARow(6,6)==1 && SeaMath::AAColumn(6,6)==0);
    Check(SeaMath::AARow(6,0)==6); // invalid column tuning cannot divide by zero
    Check(SeaMath::AASpacing(320,750)==320);
    Check(SeaMath::AASpacing(320,400)==220);
}
void test_interception_respects_speed_weapon_reach_and_horizon() {
    Check(SeaMath::InterceptLead(700,60,750,12)==0);
    Check(SeaMath::InterceptLead(990,60,750,12)==4);
    Check(SeaMath::InterceptLead(5000,60,750,12)==12);
    Check(SeaMath::InterceptLead(5000,0,750,12)==0);
    Check(SeaMath::InterceptLead(5000,60,750,0)==0);
}

void test_recovery_low_metal_hysteresis() {
    Check(SeaMath::RecoveryLowMetal(false,199,1000,.2f,.4f));
    Check(!SeaMath::RecoveryLowMetal(false,200,1000,.2f,.4f));
    Check(SeaMath::RecoveryLowMetal(true,399,1000,.2f,.4f));
    Check(!SeaMath::RecoveryLowMetal(true,400,1000,.2f,.4f));
    Check(!SeaMath::RecoveryLowMetal(true,0,0,.2f,.4f));
}
void test_recovery_resurrection_waits_for_the_metal_gate() {
    Check(SeaMath::RecoveryResurrectAllowed(false));
    Check(!SeaMath::RecoveryResurrectAllowed(true));
}
void test_recovery_fleet_and_income_both_scale_capacity() {
    Check(SeaMath::RecoveryCount(1000,1499,60,6000)==0);
    Check(SeaMath::RecoveryCount(20,1500,60,6000)==1);
    Check(SeaMath::RecoveryCount(60,6000,60,6000)==2);
    Check(SeaMath::RecoveryCount(600,6000,60,6000)==2);
    Check(SeaMath::RecoveryCount(120,60000,60,6000)==3);
    Check(SeaMath::RecoveryCount(600,60000,60,6000)==11);
    Check(SeaMath::RecoveryCount(60,6000,0,6000)==0);
}
void test_expansion_rejects_hostile_coverage_and_invalid_thresholds() {
    Check(!SeaMath::ExpansionNeedsEscort(3600,10000));
    Check(SeaMath::ExpansionNeedsEscort(3601,10000));
    Check(SeaMath::ExpansionThreatSafe(0,.1f));
    Check(SeaMath::ExpansionThreatSafe(.1f,.1f));
    Check(!SeaMath::ExpansionThreatSafe(.1001f,.1f));
    Check(!SeaMath::ExpansionThreatSafe(-1,.1f));
    Check(!SeaMath::ExpansionThreatSafe(0,-1));
}
void test_cluster_fortification_preserves_metal_reserve_and_energy_funding() {
    Check(SeaMath::ExpansionFortFunded(120,10,0,50,170,500));
    Check(!SeaMath::ExpansionFortFunded(119,10,0,50,170,500));
    Check(!SeaMath::ExpansionFortFunded(120,10,0,49,170,500));
    Check(!SeaMath::ExpansionFortFunded(1000,0,10000,50,170,500));
}
void test_capacity_and_commander_boundaries() {
    Check(SeaMath::AssistPriority(true,false,false)==-1);
    Check(SeaMath::AssistPriority(false,true,false)==1);
    Check(SeaMath::AssistPriority(false,false,true)==1);
    Check(SeaMath::AssistPriority(false,false,false)==0);
    Check(!SeaMath::CommanderHandoff(false,10,4));
    Check(!SeaMath::CommanderHandoff(true,3,4));
    Check(SeaMath::CommanderHandoff(true,4,4));
    Check(!SeaMath::CommanderHandoff(true,4,0));
    Check(SeaMath::CapacityPressure(51,50,200,1000,false));
    Check(!SeaMath::CapacityPressure(51,50,199,1000,false));
    Check(!SeaMath::CapacityPressure(50,60,990,1000,false));
    Check(SeaMath::CapacityPressure(50,60,990,1000,true));
    Check(!SeaMath::CapacityPressure(50,60,990,0,true));
    Check(SeaMath::HarborAdmission(true,false,false));
    Check(!SeaMath::HarborAdmission(false,true,false));
    Check(!SeaMath::HarborAdmission(false,false,true));
    Check(SeaMath::HarborAdmission(false,true,true));
}
void test_mission_prefers_production_denial_but_defends_urgent_contacts() {
    const float yard=SeaMath::ObjectiveScore(8|32,true,650,1000,false,false);
    Check(yard>SeaMath::ObjectiveScore(0,false,150,300,false,false));
    Check(SeaMath::ObjectiveScore(0,false,880,300,true,false)>yard);
    Check(SeaMath::ObjectiveScore(8|32,true,650,1000,false,true)>yard);
}
void test_pursuit_accounts_for_free_fire_and_mission_leash() {
    Check(!SeaMath::Engagement(7000,700,0));
    Check(SeaMath::Engagement(800,700,0));
    Check(SeaMath::Engagement(900,700,.02f));
    Check(SeaMath::PursuitBad(230,81,67.2f,1,1,3,30,0,12,0));
    Check(!SeaMath::PursuitBad(230,81,67.2f,1,2,3,30,0,12,0));
    Check(SeaMath::PursuitBad(150,81,60,1,3,6,10,.02f,12,0));
    Check(SeaMath::PursuitBad(0,81,60,1,3,6,50,0,12,1));
    Check(!SeaMath::PursuitBad(0,81,90,.8f,1,6,0,.05f,12,0));
    Check(SeaMath::PursuitBad(0,81,90,.7f,.6f,6,0,.05f,12,0));
    Check(!SeaMath::PursuitBad(0,81,90,.7f,2,6,0,.05f,12,0));
}
void test_growth_does_not_credit_expanders_or_other_tiers() {
    Check(SeaMath::LocalWorkPower(125,true,true,true,false)==0);
    Check(SeaMath::LocalWorkPower(350,false,false,true,false)==0);
    Check(SeaMath::LocalWorkPower(125,false,true,false,false)==0);
    Check(SeaMath::LocalWorkPower(125,false,true,true,true)==0);
    Check(SeaMath::LocalWorkPower(125,false,true,true,false)==125);
    Check(SeaMath::GrowthUsage(20,5)==15);
    Check(SeaMath::GrowthUsage(3,5)==0);
}
void test_reinforcements_join_locally_without_inheriting_far_release() {
    Check(SeaMath::JoinCohort(100,720,2,24,false,false));
    Check(!SeaMath::JoinCohort(100,720,2,24,true,false));
    Check(SeaMath::JoinCohort(100,720,2,24,true,true));
    Check(!SeaMath::JoinCohort(100,720,24,24,false,true));
    Check(!SeaMath::JoinCohort(721*721,720,2,24,false,true));
}
void test_remembered_structure_requires_visual_reacquisition() {
    Check(SeaMath::ApproachRange(700,500,false)==616);
    Check(SeaMath::ApproachRange(700,500,true)==400);
    Check(SeaMath::ApproachRange(300,500,true)==264);
}
void test_first_t2_startup_buffer_preserves_expansion_reserve() {
    Check(SeaMath::TechStartupBank(80,2,800,true)==160);
    Check(SeaMath::TechStartupBank(30,2,800,true)==100);
    Check(SeaMath::TechStartupBank(500,2,800,true)==800);
    Check(SeaMath::TechStartupBank(80,2,800,false)==800);
    Check(SeaMath::TechReady(80,1200,160,1000,30,800,160,4000,20000,150,.65f));
    Check(!SeaMath::TechReady(29,1200,160,1000,30,800,160,4000,20000,150,.65f));
}
void test_shore_survey_cannot_repeat_nearby_coast_forever() {
    Check(SeaMath::ScoutScore(true,true,100,6000)>SeaMath::ScoutScore(false,true,100,200));
    Check(SeaMath::ScoutScore(false,true,100,6000)>SeaMath::ScoutScore(true,false,3600,200));
    Check(SeaMath::ScoutScore(true,true,100,1000)>SeaMath::ScoutScore(true,true,100,2000));
}
void test_asw_arc_is_symmetric_and_uses_all_slots() {
    Check(SeaMath::AntiSubAngle(0,1,2.4f)==0);
    Check(SeaMath::AntiSubAngle(0,3,2.4f)==-1.2f);
    Check(SeaMath::AntiSubAngle(1,3,2.4f)==0);
    Check(SeaMath::AntiSubAngle(2,3,2.4f)==1.2f);
}
void test_submarine_priority_includes_antisub_and_naval_infrastructure() {
    const int flagship=SeaMath::SubmarineTargetRank(true,false,false,false);
    const int ship=SeaMath::SubmarineTargetRank(false,false,false,false);
    const int factory=SeaMath::SubmarineTargetRank(false,true,false,true);
    Check(flagship>ship && ship>factory && factory>0);
    const int antiSubmarine=SeaMath::SubmarineTargetRank(false,false,false,false,true);
    Check(flagship>antiSubmarine && antiSubmarine>ship);
    Check(SeaMath::SubmarineTargetRank(false,true,false,false)>0);
    Check(SeaMath::SubmarineTargetRank(false,true,false,false)<factory);
    Check(SeaMath::SubmarineTargetRank(false,false,true,false)==ship);
}
void test_shore_deadlines_prioritize_access_without_starving_interior() {
    // A nearby coast just reaching its revisit deadline must not suppress
    // the first survey of a distant construction-accessible enemy coast.
    Check(SeaMath::SurveyPriority(2,true,0,90,12000,12000)>SeaMath::SurveyPriority(2,false,90,90,0,12000));
    Check(SeaMath::SurveyPriority(2,true,0,90,0,12000)>SeaMath::SurveyPriority(1,true,0,180,0,12000));
    Check(SeaMath::SurveyPriority(1,true,0,180,0,12000)>SeaMath::SurveyPriority(0,true,0,300,0,12000));
    Check(SeaMath::SurveyPriority(0,false,1500,300,0,12000)>SeaMath::SurveyPriority(2,false,90,90,0,12000));
    Check(SeaMath::SurveyPriority(2,false,90,90,0,12000)>SeaMath::SurveyPriority(2,false,90,90,6000,12000));
}
void test_enemy_shore_revisit_beats_ordinary_first_survey() {
    // The scout-only priority floor leaves the old submarine ranks unchanged.
    Check(SeaMath::SurveyPriority(6,false,90,90,6000,12000)
        >SeaMath::SurveyPriority(2,true,0,90,0,12000));
    Check(SeaMath::SurveyPriority(6,true,0,90,6000,12000)
        >SeaMath::SurveyPriority(6,false,90,90,0,12000));
    // Age still grows for other waters; this is a preference, not a permanent
    // ban on surveying them. Fresh coast cells are filtered by the controller.
    Check(SeaMath::SurveyPriority(0,false,3000,300,0,12000)
        >SeaMath::SurveyPriority(6,false,90,90,0,12000));
    // A remote end should be inspected before polishing adjacent coast cells.
    Check(SeaMath::SurveyPriority(7,true,0,90,9000,12000)
        >SeaMath::SurveyPriority(6,true,0,90,4000,12000));
}
void test_fleet_ratio_counts_pending_and_disables_zero_weights() {
    Check(SeaMath::CompositionDeficit(3,1)>SeaMath::CompositionDeficit(6,1));
    Check(SeaMath::CompositionDeficit(6,2)==SeaMath::CompositionDeficit(3,1));
    Check(SeaMath::CompositionDeficit(0,0)<SeaMath::CompositionDeficit(100,1));
}
void test_aa_quota_earns_one_per_frigate_screen_and_destroyer_pair() {
    Check(SeaMath::AAProductionTarget(0,0,0,2,4)==0);
    Check(SeaMath::AAProductionTarget(0,2,0,2,4)==0);
    Check(SeaMath::AAProductionTarget(0,1,1,2,4)==0);
    Check(SeaMath::AAProductionTarget(0,2,1,2,4)==1);
    Check(SeaMath::AAProductionTarget(0,4,1,2,4)==1);
    Check(SeaMath::AAProductionTarget(0,4,2,2,4)==2);
    Check(SeaMath::AAProductionTarget(3,0,0,3,5)==3);
    Check(SeaMath::AAProductionTarget(3,3,0,3,5)==3);
    Check(SeaMath::AAProductionTarget(3,2,1,3,5)==3);
    Check(SeaMath::AAProductionTarget(3,3,1,3,5)==4);
    Check(SeaMath::AAProductionTarget(3,6,1,3,5)==4);
    Check(SeaMath::AAProductionTarget(3,6,2,3,5)==5);
    Check(SeaMath::AAProductionTarget(3,99,99,3,5)==5);
    Check(SeaMath::FrigateBeforeDestroyer(0,0,4));
    Check(SeaMath::FrigateBeforeDestroyer(3,0,4));
    Check(!SeaMath::FrigateBeforeDestroyer(4,0,4));
    Check(SeaMath::FrigateBeforeDestroyer(4,1,4));
    Check(SeaMath::FrigateBeforeDestroyer(7,1,4));
    Check(!SeaMath::FrigateBeforeDestroyer(8,1,4));
    Check(!SeaMath::FrigateBeforeDestroyer(-1,0,4));
}
void test_seaplane_branch_uses_a_persistable_45_percent_roll() {
    Check(SeaMath::SeaplaneBranch(0,.45f));
    Check(SeaMath::SeaplaneBranch(449,.45f));
    Check(!SeaMath::SeaplaneBranch(450,.45f));
    Check(!SeaMath::SeaplaneBranch(999,.45f));
    Check(!SeaMath::SeaplaneBranch(-1,.45f));
    Check(!SeaMath::SeaplaneBranch(1000,.45f));
    Check(!SeaMath::SeaplaneBranch(0,0.0f));
    Check(SeaMath::SeaplaneBranch(999,1.0f));
}
void test_scout_retention_never_delays_threat_or_task_recovery() {
    Check(SeaMath::RetainScoutTravel(true,true,true,true,false));
    Check(!SeaMath::RetainScoutTravel(false,true,true,true,false));
    Check(!SeaMath::RetainScoutTravel(true,false,true,true,false));
    Check(!SeaMath::RetainScoutTravel(true,true,false,true,false));
    Check(!SeaMath::RetainScoutTravel(true,true,true,false,false));
    Check(!SeaMath::RetainScoutTravel(true,true,true,true,true));
}

void test_guardable_land_excludes_rocks_and_narrow_fragments() {
    Check(!SeaMath::GuardableLand(20,8,64,16));
    Check(!SeaMath::GuardableLand(100,4,64,16));
    Check(SeaMath::GuardableLand(64,16,64,16));
    Check(SeaMath::GuardableLand(10000,9000,64,16));
}
void test_capacity_projects_are_bounded_per_factory_not_globally_serialized() {
    Check(SeaMath::SupportProjectAvailable(1,4,false));
    Check(!SeaMath::SupportProjectAvailable(1,4,true));
    Check(!SeaMath::SupportProjectAvailable(4,4,false));
    Check(!SeaMath::SupportProjectAvailable(0,0,false));
}
void test_amphibious_interception_requires_fresh_local_known_contact() {
    Check(SeaMath::AmphibiousIntercept(256|2,970,1000000,500,5000)); // Marauder is below 1000 metal
    Check(SeaMath::AmphibiousIntercept(256|2,2000,1000000,1000,5000));
    Check(!SeaMath::AmphibiousIntercept(256|2|1,2000,1000000,1000,5000));
    Check(!SeaMath::AmphibiousIntercept(256|2|128,2000,1000000,1000,5000));
    Check(!SeaMath::AmphibiousIntercept(2,2000,1000000,1000,5000));
    Check(!SeaMath::AmphibiousIntercept(256|2,500,1000000,1000,5000));
    Check(!SeaMath::AmphibiousIntercept(256|2,2000,26000000,1000,5000));
}
void test_unplanned_invasion_slots_never_own_overflow_factory_tasks() {
    Check(!SeaMath::MatchesFactoryReservation(-1,-1,-1));
    Check(!SeaMath::MatchesFactoryReservation(-1,25,-1));
    Check(!SeaMath::MatchesFactoryReservation(33,25,26));
    Check(SeaMath::MatchesFactoryReservation(25,25,-1));
    Check(SeaMath::MatchesFactoryReservation(26,25,26));
}
void test_replacement_line_requires_numbers_and_health_adjusted_power() {
    Check(!SeaMath::ReplacementReady(2,4000,1000,3,1.15f));
    Check(!SeaMath::ReplacementReady(6,900,1000,3,1.15f));
    Check(SeaMath::ReplacementReady(3,1200,1000,3,1.15f));
    Check(SeaMath::ReplacementReady(4,1600,0,3,1.15f));
}

void test_engaged_fleet_outranks_distant_yard() {
    // D-301: an armed warship 600 away beats a yard 3000 away once engaged.
    const float yard=SeaMath::ObjectiveScore(8|32,true,650,3000,false,false);
    const float warship=SeaMath::ObjectiveScore(0,false,880,600,false,false);
    Check(yard>warship);
    Check(SeaMath::EngagedObjectiveScore(warship,true,3.0f)>yard);
    Check(SeaMath::EngagedObjectiveScore(warship,false,3.0f)==warship);
    Check(SeaMath::EngagedObjectiveScore(warship,true,1.0f)==warship);
}
void test_capital_ships_follow_the_cruiser_core() {
    Check(SeaMath::CapitalTarget(3,4,3,3)==0);
    Check(SeaMath::CapitalTarget(4,4,3,3)==1);
    Check(SeaMath::CapitalTarget(7,4,3,3)==2);
    Check(SeaMath::CapitalTarget(40,4,3,3)==3);
    Check(SeaMath::CapitalTarget(9,4,0,3)==0);
    Check(SeaMath::FlagshipReady(8000,10,2,0,0,1,10,2,3,8000,true,true));
    Check(SeaMath::FlagshipReady(8000,10,2,0,1,2,10,2,3,8000,true,true));
    Check(!SeaMath::FlagshipReady(8000,10,2,0,2,2,10,2,3,8000,true,true));
    Check(SeaMath::FlagshipReady(8000,0,0,3,0,1,10,2,3,8000,true,true));
    Check(!SeaMath::FlagshipReady(8000,0,0,2,0,1,10,2,3,8000,true,true));
    Check(SeaMath::FlagshipCapitalReady(10,2,0,10,2,3));
    Check(SeaMath::FlagshipCapitalReady(0,0,3,10,2,3));
    Check(!SeaMath::FlagshipCapitalReady(9,2,2,10,2,3));
    Check(SeaMath::FlagshipCycleReady(0,0,-1,5,1));
    Check(!SeaMath::FlagshipCycleReady(1,4,0,5,1));
    Check(SeaMath::FlagshipCycleReady(1,5,0,5,1));
    Check(SeaMath::FlagshipCycleReady(1,10,0,5,2));
    Check(!SeaMath::RetireT1Combat(9,10));
    Check(SeaMath::RetireT1Combat(10,10));
    Check(SeaMath::AdjacentSeaLane(2,1,8,1));
    Check(SeaMath::AdjacentSeaLane(2,3,8,1));
    Check(!SeaMath::AdjacentSeaLane(2,4,8,1));
    Check(!SeaMath::AdjacentSeaLane(2,2,0,1));
    Check(SeaMath::AdjacentSeaLane(0,1,8,1));
    Check(!SeaMath::AdjacentSeaLane(0,7,8,1));
    Check(SeaMath::LaneObjectiveScore(10.0f,0,1.5f)==15.0f);
    Check(SeaMath::LaneObjectiveScore(10.0f,1,1.5f)==10.0f);
    Check(SeaMath::LaneObjectiveScore(10.0f,0,1.0f)==10.0f);
    Check(SeaMath::OpponentObjectiveScore(10.0f,4,4,.7f)==10.0f);
    Check(SeaMath::OpponentObjectiveScore(10.0f,4,8,.7f)==7.0f);
    Check(SeaMath::OpponentObjectiveScore(10.0f,-1,8,.7f)==10.0f);
    Check(SeaMath::JointLaneAttack(2000,400,1000,1500,.5f,1.25f,1.15f));
    Check(!SeaMath::JointLaneAttack(2000,1000,1000,2200,.5f,1.25f,1.15f));
    Check(!SeaMath::JointLaneAttack(1000,200,500,1800,.5f,1.25f,1.15f));
    Check(SeaMath::FlagshipReady(12000,15,5,0,0,1,15,5,3,12000,true,true));
    Check(!SeaMath::FlagshipReady(11999,15,5,0,0,1,15,5,3,12000,true,true));
    Check(!SeaMath::FlagshipReady(20000,14,5,0,0,1,15,5,3,12000,true,true));
    Check(!SeaMath::FlagshipReady(20000,15,4,0,0,1,15,5,3,12000,true,true));
    Check(!SeaMath::FlagshipReady(20000,15,5,0,1,1,15,5,3,12000,true,true));
    Check(!SeaMath::FlagshipReady(20000,15,5,0,0,1,15,5,3,12000,false,true));
    Check(!SeaMath::FlagshipReady(20000,15,5,0,0,1,15,5,3,12000,true,false));
    Check(SeaMath::CapitalSubSafe(300,0,400,1.25f));
    Check(!SeaMath::CapitalSubSafe(5000,5000,400,1.25f));
    Check(SeaMath::CapitalSubSafe(5000,6250,400,1.25f));
    Check(SeaMath::CapitalPacketReady(false,0,0,3,1));
    Check(!SeaMath::CapitalPacketReady(true,2,1,3,1));
    Check(!SeaMath::CapitalPacketReady(true,3,0,3,1));
    Check(SeaMath::CapitalPacketReady(true,3,1,3,1));
}

void test_worker_groups_rotate_and_replace_missing_lead() {
    Check(SeaMath::WorkerGroup(0,0,0)==0);
    Check(SeaMath::WorkerGroup(1,0,0)==1);
    Check(SeaMath::WorkerGroup(1,1,0)==2);
    Check(SeaMath::WorkerGroup(1,1,1)==0);
    Check(SeaMath::WorkerGroup(2,1,1)==1);
    Check(SeaMath::WorkerGroup(2,2,1)==2);
    Check(SeaMath::WorkerGroup(0,2,2)==0);
}
void test_expansion_worker_group_leads_with_expansion() {
    // first=wanted=1 matches the even split
    for (int e=0;e<4;++e) for (int n=0;n<4;++n) for (int c=0;c<4;++c)
        Check(SeaMath::ExpansionWorkerGroup(e,n,c,1,1)==SeaMath::WorkerGroup(e,n,c));
    // two expansion ships, then one energy and one conversion ship
    Check(SeaMath::ExpansionWorkerGroup(0,0,0,2,2)==0);
    Check(SeaMath::ExpansionWorkerGroup(1,0,0,2,2)==0);
    Check(SeaMath::ExpansionWorkerGroup(2,0,0,2,2)==1);
    Check(SeaMath::ExpansionWorkerGroup(2,1,0,2,2)==2);
    Check(SeaMath::ExpansionWorkerGroup(2,1,1,2,2)==0);
    // open spots want more expansion ships before the split resumes
    Check(SeaMath::ExpansionWorkerGroup(2,1,1,2,4)==0);
    Check(SeaMath::ExpansionWorkerGroup(3,1,1,2,4)==0);
    Check(SeaMath::ExpansionWorkerGroup(4,1,1,2,4)==1);
    Check(SeaMath::ExpansionWorkerGroup(4,2,1,2,4)==2);
}
void test_on_our_half_splits_by_distance_share() {
    Check(SeaMath::OnOurHalf(100.0f*100.0f,300.0f*300.0f,.5f));
    Check(SeaMath::OnOurHalf(200.0f*200.0f,200.0f*200.0f,.5f));
    Check(!SeaMath::OnOurHalf(300.0f*300.0f,100.0f*100.0f,.5f));
    Check(!SeaMath::OnOurHalf(0.0f,0.0f,.5f));
    Check(!SeaMath::OnOurHalf(100.0f,100.0f,0.0f));
}
void test_tech_support_uses_work_and_completion_time() {
    Check(SeaMath::TechSupportCount(18000,90,100,100,2)==2);
    Check(SeaMath::TechSupportCount(45000,90,100,100,2)==4);
    Check(SeaMath::TechSupportCount(45100,90,100,100,2)==5);
    Check(SeaMath::TechSupportCount(100,90,100,100,2)==2);
    Check(SeaMath::TechSupportCount(100,0,100,0,2)==2);
}
void test_tech_support_never_blocks_a_constrained_yard() {
    Check(SeaMath::TechSupportFirst(0,0,2,true,true));
    Check(SeaMath::TechSupportFirst(1,0,2,true,true));
    Check(!SeaMath::TechSupportFirst(1,1,2,true,true));
    Check(!SeaMath::TechSupportFirst(0,0,2,false,true));
    Check(!SeaMath::TechSupportFirst(0,0,2,true,false));
    Check(!SeaMath::TechSupportFirst(2,0,2,true,true));
}

void test_tech_conversion_redirect_keeps_unneeded_conversion() {
 Check(SeaMath::TechConversionRedirect(1000,200,100,100,100,1150,45,300)==10);
}
void test_tech_conversion_redirect_is_zero_when_funded() {
 Check(SeaMath::TechConversionRedirect(2000,200,100,100,100,1150,45,300)==0);
}
void test_tech_conversion_redirect_cannot_invent_capacity() {
 Check(SeaMath::TechConversionRedirect(0,200,100,100,100,1150,45,20)==20);
}

void test_hover_superior_needs_a_gun_a_hover_and_the_ratio() {
    // A strong destroyer group against one hover holds; an equal force does not.
    Check(SeaMath::HoverSuperior(true,4800,160,160,2.0f));
    Check(!SeaMath::HoverSuperior(true,4800,4800,4800,2.0f));
    Check(SeaMath::HoverSuperior(true,4800,2400,2400,2.0f));
    Check(!SeaMath::HoverSuperior(true,4799,2400,2400,2.0f));
    // Hover-blind or torpedo-only hulls never stand; no hover, no decision.
    Check(!SeaMath::HoverSuperior(false,4800,160,160,2.0f));
    Check(!SeaMath::HoverSuperior(true,4800,160,0,2.0f));
    Check(!SeaMath::HoverSuperior(true,4800,0,160,0.0f));
    Check(SeaMath::HoverObjectiveScore(10.0f,true,1.25f)==12.5f);
    Check(SeaMath::HoverObjectiveScore(10.0f,false,1.25f)==10.0f);
    Check(SeaMath::HoverObjectiveScore(10.0f,true,1.0f)==10.0f);
    Check(SeaMath::RememberedEnemyMetal(0,4800)==4800);
    Check(SeaMath::RememberedEnemyMetal(6000,4800)==6000);
    Check(SeaMath::RememberedEnemyMetal(0,0)==0);
}

void test_squad_promotes_only_at_the_native_reachable_bar() {
    // Gathered power must reach max(quota, threat * scale), like CDefendTask.
    Check(!SeaMath::SquadPromote(100,150,0,1.0f,0,0,1.0f));
    Check(SeaMath::SquadPromote(150,150,0,1.0f,0,0,1.0f));
    Check(!SeaMath::SquadPromote(400,150,500,1.0f,0,0,1.0f));
    Check(SeaMath::SquadPromote(500,150,500,1.0f,0,0,1.0f));
    Check(SeaMath::SquadPromote(350,150,500,0.7f,0,0,1.0f));
    // No ships never launch, even against nothing.
    Check(!SeaMath::SquadPromote(0,0,0,1.0f,0,0,1.0f));
}
void test_squad_allied_credit_requires_the_same_local_water_fight() {
    Check(SeaMath::AlliedFight(2,2,1000,1000,2000,1000,2200));
    Check(!SeaMath::AlliedFight(2,3,1000,1000,1000,1000,2200));
    Check(!SeaMath::AlliedFight(2,2,1000,1000,9000,1000,2200));
    Check(!SeaMath::AlliedFight(2,2,-1,1000,1000,1000,2200));
    Check(SeaMath::SquadMusterReady(2,3,5));
    Check(SeaMath::SquadMusterReady(1,4,5));
    Check(!SeaMath::SquadMusterReady(0,5,5));
    Check(!SeaMath::SquadMusterReady(2,2,5));
}
void test_squad_reinforcements_join_the_one_active_fleet() {
    Check(SeaMath::SquadWaveReady(false,1,4,5));
    Check(SeaMath::SquadWaveReady(true,1,4,5));
    Check(!SeaMath::SquadWaveReady(true,0,4,5));
    Check(SeaMath::SquadWaveReady(true,5,0,5));
}
void test_repairing_ships_do_not_contribute_to_squad_launch() {
    Check(SeaMath::SquadShipReady(false,1.0f,.75f));
    Check(SeaMath::SquadShipReady(false,.75f,.75f));
    Check(!SeaMath::SquadShipReady(false,.749f,.75f));
    Check(!SeaMath::SquadShipReady(true,1.0f,.75f));
}
void test_allied_harbor_assistance_takes_half_the_ready_fleet() {
    Check(SeaMath::SquadAssistShips(0,.5f)==0);
    Check(SeaMath::SquadAssistShips(4,.5f)==2);
    Check(SeaMath::SquadAssistShips(5,.5f)==3);
    Check(SeaMath::SquadAssistShips(7,.5f)==4);
    Check(SeaMath::SquadAssistShips(7,0)==0);
}
void test_squad_must_also_match_known_enemy_metal() {
    // Power bar met, but 2000 metal cannot launch at a known 4800-metal fleet.
    Check(!SeaMath::SquadPromote(200,150,0,1.0f,2000,4800,1.0f));
    Check(SeaMath::SquadPromote(400,150,0,1.0f,4800,4800,1.0f));
    Check(SeaMath::SquadPromote(400,150,0,0.7f,3400,4800,1.0f));
    Check(!SeaMath::SquadPromote(400,150,0,0.7f,3300,4800,1.0f));
    Check(!SeaMath::SquadPromote(400,150,0,1.0f,4559,4800,.95f));
    Check(SeaMath::SquadPromote(400,150,0,1.0f,4560,4800,.95f));
    Check(!SeaMath::SquadPromote(400,150,0,1.0f,5039,4800,1.05f));
    Check(SeaMath::SquadPromote(400,150,0,1.0f,5040,4800,1.05f));
}
void test_squad_pressure_detects_quota_or_local_outmatch() {
    Check(SeaMath::SquadUnderPressure(100,150,5000,0,0.7f));
    Check(!SeaMath::SquadUnderPressure(300,150,5000,0,0.7f));
    Check(SeaMath::SquadUnderPressure(300,150,3000,5000,0.7f));
    Check(!SeaMath::SquadUnderPressure(300,150,3600,5000,0.7f));
    Check(!SeaMath::SquadUnderPressure(300,150,100,5000,0.0f));
}
void test_squad_pressure_steps_once_in_a_bounded_rear_band() {
    const float lane=SeaMath::SquadPressureBack(.70f,10000,.05f,500,800);
    Check(lane>.649f && lane<.651f);
    const float shortLane=SeaMath::SquadPressureBack(.30f,4000,.05f,500,800);
    Check(shortLane>.174f && shortLane<.176f);
    const float capped=SeaMath::SquadPressureBack(.90f,20000,.05f,500,800);
    Check(capped>.859f && capped<.861f);
    Check(SeaMath::SquadPressureBack(.01f,10000,.05f,500,800)==0);
}
void test_squad_pressure_resumes_after_compact_hold_only() {
    Check(!SeaMath::SquadPressureResume(false,14,15,18,20,90));
    Check(!SeaMath::SquadPressureResume(true,15,15,20,20,90));
    Check(!SeaMath::SquadPressureResume(false,15,15,17,20,90));
    Check(SeaMath::SquadPressureResume(false,15,15,18,20,90));
    Check(!SeaMath::SquadPressureResume(false,15,15,0,0,90));
}
void test_squad_regroup_spread_and_lead_hysteresis() {
    Check(SeaMath::SquadSpreadRadius(4,600)==600);
    Check(SeaMath::SquadSpreadRadius(20,600)==1280);
    Check(SeaMath::SquadSpreadRadius(0,0)==64);
    Check(SeaMath::SquadKeepLead(true,1000,1400,1.5f));
    Check(!SeaMath::SquadKeepLead(true,1000,1600,1.5f));
    Check(!SeaMath::SquadKeepLead(false,1000,10,1.5f));
}
void test_squad_regroup_expires_and_clears_unsafe_points() {
    Check(!SeaMath::SquadRegroupDone(false,true,59,60));
    Check(SeaMath::SquadRegroupDone(false,true,60,60));
    Check(SeaMath::SquadRegroupDone(true,true,1,60));
    Check(SeaMath::SquadRegroupDone(false,false,1,60));
    Check(!SeaMath::SquadRegroupDone(false,true,600,0));
}
void test_squad_hold_reissues_a_stalled_regroup_but_keeps_an_active_route() {
    Check(SeaMath::SquadHoldReissue(true,-14,false));
    Check(!SeaMath::SquadHoldReissue(true,-14,true));
    Check(SeaMath::SquadHoldReissue(true,-16,false));
    Check(!SeaMath::SquadHoldReissue(false,-14,false));
    Check(!SeaMath::SquadHoldReissue(true,-12,false));
}
void test_compact_sea_pad_envelope_uses_actual_footprints() {
    Check(SeaMath::CompactPadHalfAcross(96.0f,64.0f,32.0f)==80.0f);
    Check(SeaMath::CompactPadHalfAlong(96.0f,64.0f,16.0f,32.0f)==120.0f);
    Check(SeaMath::CompactPadFusionOffset(96.0f,64.0f,16.0f)==96.0f);
    Check(SeaMath::CompactPadCentreBack(64.0f,16.0f)==40.0f);
}
void test_squad_stage_stays_rear_until_the_midline_and_fallback_never_moves_forward() {
    Check(SeaMath::SquadStage(false,false)==0);
    Check(SeaMath::SquadStage(true,false)==1);
    Check(SeaMath::SquadStage(false,true)==0);
    Check(SeaMath::SquadStage(true,true)==0);
}
void test_squad_stage_advances_in_held_five_percent_steps() {
    Check(SeaMath::AdvanceSquadStage(.25f,.70f,29,30,.05f,.06f,.85f)==.25f);
    const float next=SeaMath::AdvanceSquadStage(.25f,.70f,30,30,.05f,.06f,.85f);
    Check(next>.299f && next<.301f);
    Check(SeaMath::AdvanceSquadStage(.30f,.32f,30,30,.05f,.06f,.85f)==.30f);
    Check(SeaMath::AdvanceSquadStage(.80f,1.0f,30,30,.05f,.06f,.85f)==.85f);
}
void test_squad_fallback_regresses_only_one_fifteen_percent_band() {
    const float mid=SeaMath::RegressSquadStage(.70f,.15f,.25f);
    Check(mid>.549f && mid<.551f);
    Check(SeaMath::RegressSquadStage(.30f,.15f,.25f)==.25f);
    Check(SeaMath::RegressSquadStage(.85f,.15f,.25f)==.70f);
    const float gather=SeaMath::RegressSquadStage(.45f,.10f,.05f);
    Check(gather>.349f && gather<.351f);
}
void test_surface_squad_admits_torpedo_frigates_without_admitting_subs_or_support() {
    Check(SeaMath::SurfaceSquadHull(false,false,false,false,false,true,false,false));
    Check(SeaMath::SurfaceSquadHull(false,false,false,false,false,false,true,false));
    // Legion legnavyfrigate: surfaced hull with water/torpedo capability only.
    Check(SeaMath::SurfaceSquadHull(false,false,false,false,false,false,false,true));
    Check(!SeaMath::SurfaceSquadHull(true,false,false,false,false,false,false,true));
    Check(!SeaMath::SurfaceSquadHull(false,false,false,true,false,true,false,false));
    Check(!SeaMath::SurfaceSquadHull(false,false,false,false,true,true,false,false));
    Check(!SeaMath::SurfaceSquadHull(false,true,false,false,false,true,false,false));
    Check(!SeaMath::NavalEnemyCombatHull(true,true,true,true,true));
    Check(SeaMath::NavalEnemyCombatHull(false,false,true,false,false));
}
void test_native_surface_hulls_include_siege_combat_but_exclude_specialists() {
    Check(SeaMath::NativeSurfaceHull(true,false,false,false,false,true,false,false));
    Check(SeaMath::NativeSurfaceHull(true,false,false,false,false,false,false,true));
    Check(!SeaMath::NativeSurfaceHull(false,false,false,false,false,true,false,false));
    Check(!SeaMath::NativeSurfaceHull(true,true,false,false,false,true,false,false));
    Check(!SeaMath::NativeSurfaceHull(true,false,true,false,false,true,false,false));
    Check(!SeaMath::NativeSurfaceHull(true,false,false,true,false,true,false,false));
    Check(!SeaMath::NativeSurfaceHull(true,false,false,false,true,true,false,false));
}
void test_native_surface_wave_release_uses_enemy_metal_and_ship_floor() {
    Check(SeaMath::NativeSurfaceWaveReady(5,1050,1000,5,1.05f));
    Check(!SeaMath::NativeSurfaceWaveReady(5,1049,1000,5,1.05f));
    Check(!SeaMath::NativeSurfaceWaveReady(4,2000,1000,5,1.05f));
    Check(!SeaMath::NativeSurfaceWaveReady(5,2000,-1,5,1.05f));
}
void test_native_surface_wave_release_uses_power_floor() {
    Check(SeaMath::NativeSurfaceWavePowerReady(150,150));
    Check(!SeaMath::NativeSurfaceWavePowerReady(149,150));
    Check(!SeaMath::NativeSurfaceWavePowerReady(-1,150));
    Check(SeaMath::NativeSurfaceWavePowerReady(3,0));
}
void test_native_surface_wave_release_is_bounded_with_reserve() {
    Check(SeaMath::NativeSurfaceWaveReleaseSize(30,16)==16);
    Check(SeaMath::NativeSurfaceWaveReleaseSize(16,16)==16);
    Check(SeaMath::NativeSurfaceWaveReleaseSize(14,16)==14);
    Check(SeaMath::NativeSurfaceWaveReleaseSize(13,16)==13);
    Check(SeaMath::NativeSurfaceWaveReleaseSize(0,16)==0);
    Check(SeaMath::NativeSurfaceWaveReleaseSize(30,0)==0);
    Check(SeaMath::FleetPacketGatherRequired(10,.90f)==9);
    Check(SeaMath::FleetPacketGatherRequired(5,.90f)==5);
    Check(SeaMath::FleetPacketGatherReady(9,10,.90f));
    Check(!SeaMath::FleetPacketGatherReady(8,10,.90f));
    Check(!SeaMath::FleetPacketGatherReady(0,0,.90f));
    Check(SeaMath::FleetPacketMetalReady(800,1000,.8f));
    Check(!SeaMath::FleetPacketMetalReady(799,1000,.8f));
    Check(!SeaMath::FleetPacketMetalReady(1,0,.8f));
    Check(SeaMath::FleetLaneTargetAllowed(0,500.0f*500.0f,500.0f,false,0,0));
    Check(!SeaMath::FleetLaneTargetAllowed(0,501.0f*501.0f,500.0f,false,0,0));
    Check(!SeaMath::FleetLaneTargetAllowed(1,0,500.0f,false,0,1000.0f));
    Check(SeaMath::FleetLaneTargetAllowed(1,0,500.0f,true,900.0f*900.0f,1000.0f));
    Check(!SeaMath::FleetLaneTargetAllowed(1,0,500.0f,true,1001.0f*1001.0f,1000.0f));
}
void test_native_surface_wave_stages_30_to_45_seconds() {
    Check(SeaMath::NativeSurfaceStagingHold(2300,2000,180,150,30,45)==30);
    Check(SeaMath::NativeSurfaceStagingHold(2100,2000,150,150,30,45)==45);
    Check(SeaMath::NativeSurfaceStagingHold(2300,2000,164,150,30,45)==45);
    Check(SeaMath::NativeSurfaceStagingHold(0,0,0,0,30,45)==30);
    Check(SeaMath::NativeSurfaceStagingHold(0,0,0,0,-1,20)==0);
}
void test_native_surface_failed_wave_raises_the_next_offensive_floor() {
    Check(SeaMath::NativeSurfaceFailureFloor(0,5,2,20)==7);
    Check(SeaMath::NativeSurfaceFailureFloor(9,5,2,20)==9);
    Check(SeaMath::NativeSurfaceFailureFloor(0,19,2,20)==20);
    Check(SeaMath::NativeSurfaceFailureFloor(7,0,2,20)==7);
    Check(SeaMath::NativeSurfaceFailureFloor(1000000000,0,2,20)==20);
    Check(SeaMath::NativeSurfaceOffensiveMinimum(3,7)==7);
    Check(SeaMath::NativeSurfaceOffensiveMinimum(5,0)==5);
}
void test_native_surface_wave_minimum_distinguishes_small_and_urgent_contacts() {
    Check(SeaMath::NativeSurfaceWaveMinimum(2,5,800,1200,3,false,3)==3);
    Check(SeaMath::NativeSurfaceWaveMinimum(2,5,2000,1200,3,false,3)==5);
    Check(SeaMath::NativeSurfaceWaveMinimum(2,5,5000,1200,3,true,3)==3);
}
void test_native_surface_wave_timeout_never_bypasses_ship_floor() {
    Check(SeaMath::NativeSurfaceWaveTimeout(120,120,5,5,0));
    Check(!SeaMath::NativeSurfaceWaveTimeout(120,120,2,5,0));
    Check(!SeaMath::NativeSurfaceWaveTimeout(119,120,5,5,0));
    Check(!SeaMath::NativeSurfaceWaveTimeout(120,120,5,5,3000));
}
void test_assigned_sea_sectors_are_same_side_and_stable() {
    Check(SeaMath::AssignedSector(0,2,2)==0);
    Check(SeaMath::AssignedSector(1,2,2)==1);
    Check(SeaMath::AssignedSector(0,4,2)==0);
    Check(SeaMath::AssignedSector(1,4,2)==0);
    Check(SeaMath::AssignedSector(2,4,2)==1);
    Check(SeaMath::AssignedSector(3,4,2)==1);
    Check(SeaMath::AssignedSector(0,1,3)==0);
    Check(SeaMath::AssignedSector(0,0,2)==0);
    Check(SeaMath::AssignedSector(0,2,0)==-1);
}
void test_flagship_support_is_completed_before_the_next_capital_round() {
    Check(SeaMath::FlagshipSupportStep(0,0,0,0,4,8)==-1);
    Check(SeaMath::FlagshipSupportStep(1,1,1,0,4,8)==0);
    Check(SeaMath::FlagshipSupportStep(1,2,1,0,4,8)==1);
    Check(SeaMath::FlagshipSupportStep(1,2,2,3,4,8)==2);
    Check(SeaMath::FlagshipSupportStep(1,2,2,4,4,8)==-1);
    Check(SeaMath::FlagshipSupportStep(2,2,2,7,4,8)==0);
}
void test_forward_shipyard_belongs_to_only_the_closest_lateral_sea_lane() {
    array<int> teams={11,12,13,14};
    array<float> sides={-3000,-1000,1000,3000};
    Check(SeaMath::ClosestLateralSeat(teams,sides,-2600,11)==11);
    Check(SeaMath::ClosestLateralSeat(teams,sides,-700,11)==12);
    Check(SeaMath::ClosestLateralSeat(teams,sides,800,11)==13);
    Check(SeaMath::ClosestLateralSeat(teams,sides,2900,11)==14);
    Check(SeaMath::ClosestLateralSeat(teams,sides,0,11)==12);
}

void test_supported_threat_counts_nearby_enemy_fleets_on_the_same_body() {
    array<float> metal={2000,6000,1000}; array<float> x={0,1500,0}; array<float> z={0,0,0};
    array<int> body={0,0,1};
    array<float>@ t=SeaMath::SupportedThreats(metal,x,z,body,2200);
    Check(t[0]==8000 && t[1]==8000 && t[2]==1000);
    array<float> far={0,5000,0};
    @t=SeaMath::SupportedThreats(metal,far,z,body,2200);
    Check(t[0]==2000 && t[1]==6000);
}
void test_joint_fleet_combines_allies_that_are_too_weak_alone() {
    array<float> metal={3000,3000}, power={60,60};
    array<float> threat={5000}, none={0}, value={5000};
    array<int>@ a=SeaMath::JointAssign(metal,power,threat,none,value,1.0f,100,1.3f,true);
    Check(a[0]==0 && a[1]==0);
    // Together still too weak: both hold.
    array<float> strong={7000};
    @a=SeaMath::JointAssign(metal,power,strong,none,value,1.0f,100,1.3f,true);
    Check(a[0]==-1 && a[1]==-1);
}
void test_joint_fleet_picks_the_weaker_player_and_respects_support() {
    array<float> metal={3000,3000}, power={120,120};
    array<float> threat={6000,2000}, none={0,0}, value={6000,2000};
    array<int>@ a=SeaMath::JointAssign(metal,power,threat,none,value,1.0f,100,1.3f,false);
    // Solo: the strongest squad alone takes the weak fleet; the other holds.
    Check(a[0]==1 && a[1]==-1);
    // The weak fleet supported by the strong one is 8000: nobody attacks.
    array<float> supported={8000,8000};
    @a=SeaMath::JointAssign(metal,power,supported,none,value,1.0f,100,1.3f,true);
    Check(a[0]==-1 && a[1]==-1);
}
void test_joint_fleet_splits_only_with_margin_on_every_part() {
    array<float> metal={5000,5000}, power={100,100};
    array<float> threat={2000,3000}, none={0,0}, value={2000,3000};
    array<int>@ a=SeaMath::JointAssign(metal,power,threat,none,value,1.0f,100,1.3f,true);
    Check(a[0]==0 && a[1]==1);
    @a=SeaMath::JointAssign(metal,power,threat,none,value,1.0f,100,1.3f,false);
    Check(a[0]==0 && a[1]==-1);
    array<float> small={3000,3000};
    array<float> close={2500,2600};
    @a=SeaMath::JointAssign(small,power,close,none,close,1.0f,100,1.3f,true);
    Check(a[0]==0 && a[1]==-1);
}
void test_joint_fleet_reinforces_an_engaged_fleet_without_the_quota() {
    array<float> metal={1500}, weak={10};
    array<float> threat={5000}, committed={4000}, value={5000};
    array<int>@ a=SeaMath::JointAssign(metal,weak,threat,committed,value,1.0f,150,1.3f,true);
    Check(a[0]==0);
    array<float> none={0};
    array<float> rich={6000};
    @a=SeaMath::JointAssign(rich,weak,threat,none,value,1.0f,150,1.3f,true);
    Check(a[0]==-1);
}
void test_economy_recovers_deficits_before_optional_growth() {
    Check(SeaMath::EconomyProject(false,true,true,true,0,0,true)==1);
    Check(SeaMath::EconomyProject(false,false,true,true,0,0,true)==2);
    Check(SeaMath::EconomyProject(false,false,true,false,0,0,true)==0);
    Check(SeaMath::EconomyProject(true,false,false,true,1,1,true)==0);
    Check(SeaMath::EconomyProject(true,false,true,false,1,1,true)==0);
}
void test_economy_keeps_growing_fusion_converter_pairs() {
    Check(SeaMath::EconomyProject(true,false,false,true,0,0,false)==1);
    Check(SeaMath::EconomyProject(true,false,false,true,1,0,false)==2);
    Check(SeaMath::EconomyProject(true,false,false,true,1,1,false)==1);
    Check(SeaMath::EconomyProject(true,false,false,false,2,1,false)==1);
    Check(SeaMath::EconomyProject(true,false,true,true,2,2,false)==2);
    Check(SeaMath::EconomyProject(false,false,false,true,0,0,false)==0);
}
void test_surface_waves_grow_without_a_cap_but_reinforcements_need_five() {
    Check(SeaMath::SquadWaveMinimum(false,5,0)==5);
    Check(SeaMath::SquadWaveMinimum(false,5,9)==9);
    Check(SeaMath::SquadWaveMinimum(false,5,101)==101);
    Check(SeaMath::SquadWaveMinimum(true,5,101)==5);
}
void test_surface_fleet_rebuilds_below_five_or_at_forty_percent_losses() {
    Check(!SeaMath::SquadRebuild(5,5,5,.4f));
    Check(SeaMath::SquadRebuild(4,5,5,.4f));
    Check(!SeaMath::SquadRebuild(7,10,5,.4f));
    Check(SeaMath::SquadRebuild(6,10,5,.4f));
    Check(!SeaMath::SquadRebuild(9,14,5,.4f));
    Check(SeaMath::SquadRebuild(8,14,5,.4f));
}
void test_fleet_plan_runs_three_cruisers_per_missile_ship() {
    // Owner 2026-12-13: phase one shares the inventory 3:1, cruisers first.
    // Order as digits: 1 cruiser, 2 missile ship, 3 battleship.
    int order=0, cruisers=0, missiles=0;
    for (int i=0;i<8;++i) {
        const int hull=SeaMath::FleetPlanPick(cruisers,missiles,0,3,1,0,3);
        if (hull==SeaMath::FleetCruiser) ++cruisers;
        else if (hull==SeaMath::FleetMissile) ++missiles;
        order=order*10+hull+1;
    }
    Check(order==11121112);
    // A lost cruiser is replaced before the next missile ship.
    Check(SeaMath::FleetPlanPick(5,2,0,3,1,0,3)==SeaMath::FleetCruiser);
    // A refused cruiser leaves the missile ship; nothing allowed gives -1.
    Check(SeaMath::FleetPlanPick(0,0,0,3,1,0,2)==SeaMath::FleetMissile);
    Check(SeaMath::FleetPlanPick(0,0,0,3,1,0,0)==-1);
}
void test_fleet_plan_phase_two_builds_three_cruisers_one_battleship_per_cycle() {
    Check(!SeaMath::FleetPhaseTwo(2,1,4));
    Check(SeaMath::FleetPhaseTwo(3,1,4));
    Check(SeaMath::FleetPhaseTwo(4,0,4));
    Check(!SeaMath::FleetPhaseTwo(40,40,0));
    int order=0, b=0, c=0, m=0;
    for (int i=0;i<5;++i) {
        const int hull=SeaMath::FleetPlanPick(c,m,b,3,1,1,7);
        if (hull==SeaMath::FleetBattleship) ++b;
        else if (hull==SeaMath::FleetCruiser) ++c;
        else if (hull==SeaMath::FleetMissile) ++m;
        order=order*10+hull+1;
    }
    Check(order==11132);   // C C C B M
    for (int i=0;i<5;++i) {
        const int hull=SeaMath::FleetPlanPick(c,m,b,3,1,1,7);
        if (hull==SeaMath::FleetBattleship) ++b;
        else if (hull==SeaMath::FleetCruiser) ++c;
        else if (hull==SeaMath::FleetMissile) ++m;
    }
    Check(b==2 && c==6 && m==2);
    // A battleship refused (one heavy at a time) yields a cruiser and is
    // caught up afterwards.
    Check(SeaMath::FleetPlanPick(0,0,0,3,1,1,3)==SeaMath::FleetCruiser);
    Check(SeaMath::FleetPlanPick(3,0,0,3,1,1,7)==SeaMath::FleetBattleship);
}
void test_fleet_packet_core_accepts_a_missile_ship_before_battleships() {
    Check(SeaMath::FleetPacketCoreReady(false,0,0,0,3,1,1));
    Check(!SeaMath::FleetPacketCoreReady(true,2,1,1,3,1,1));
    Check(!SeaMath::FleetPacketCoreReady(true,3,0,0,3,1,1));
    Check(SeaMath::FleetPacketCoreReady(true,3,0,1,3,1,1));
    Check(SeaMath::FleetPacketCoreReady(true,3,1,0,3,1,1));
    Check(!SeaMath::FleetPacketCoreReady(true,3,0,1,3,1,0));
}
void test_long_range_sub_keeps_the_composition_share() {
    Check(SeaMath::LongRangeSubDue(0,0,.5f,2.0f));
    Check(SeaMath::LongRangeSubDue(0,3,.5f,2.0f));
    Check(!SeaMath::LongRangeSubDue(1,3,.5f,2.0f));
    Check(SeaMath::LongRangeSubDue(1,4,.5f,2.0f));
    Check(!SeaMath::LongRangeSubDue(2,7,.5f,2.0f));
    Check(SeaMath::LongRangeSubDue(2,8,.5f,2.0f));
    Check(!SeaMath::LongRangeSubDue(0,10,0,2.0f));
}
