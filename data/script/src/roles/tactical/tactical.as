// role: TACTICAL
#include "../../helpers/units/unit_helpers.as"
#include "../../types/role_config.as"
#include "../../helpers/construction/economy_helpers.as"
#include "../../global.as"
#include "../../types/terrain.as"
#include "../../helpers/objectives/objective_helpers.as"
#include "../../helpers/objectives/objective_executor.as"
#include "../../types/strategic_objectives.as"
#include "../../helpers/construction/sea_constructor_helpers.as"
#include "../../systems/construction/tactical_layout.as"
#include "../../helpers/math/production_math.as"
#include "../../helpers/math/tactical_math.as"
#include "../../systems/combat/tactical_muster.as"

namespace RoleTactical {
	const int PathUnset = 0, PathBoats = 1, PathLand = 2;
	int tacticalPath = PathUnset;
	bool tacticalT2CrewReadyLogged = false;
	int tacticalT2TraceFrame = -30*SECOND;
	int tacticalT2TickFrame = -SECOND;
	int tacticalT3TickFrame = -SECOND;
	int tacticalAmphibiousWaveCount = 0;
	int tacticalT3BatchCount = 0;
	bool tacticalT2UseReservedFallback = false;
	array<AIFloat3> tacticalT2FailedSites;
	IUnitTask@ tacticalT2FactoryTask = null;
	IUnitTask@ tacticalLandGantryTask = null;
	int tacticalLandGantryRetryFrame = -1000000;
	const int TacticalLandGantryRetryFrames = 300*SECOND;

	bool BoatPath() { return tacticalPath==PathBoats; }
	bool LandPath() { return tacticalPath==PathLand; }
	void InitPath() {
		const int saved=aiTerrainMgr.GetLayoutInt("tactical.path",PathUnset);
		if(saved==PathBoats || saved==PathLand) {
			tacticalPath=saved;
		} else {
			const float chance=AiMax(0.0f,AiMin(1.0f,
				Global::RoleSettings::Tactical::BoatPathChance));
			tacticalPath=TacticalMath::BoatPathRoll(AiRandom(0,999),chance)
				? PathBoats : PathLand;
			aiTerrainMgr.SetLayoutInt("tactical.path",tacticalPath);
		}
		GenericHelpers::LogUtil("[TACTICAL][Path] "
			+(BoatPath() ? "BOAT_T3" : "LAND_T3")
			+" persisted="+tacticalPath,1);
	}

	/******************************************************************************

	INITIALIZATION

	******************************************************************************/

	void Tactical_Init() {
		GenericHelpers::LogUtil("Tactical role initialization logic executed", 2);
		InitPath();

		// Apply TACTICAL role settings
		aiTerrainMgr.SetAllyZoneRange(Global::RoleSettings::Tactical::AllyRange);
		// Change scout cap (unit count)
		aiMilitaryMgr.quota.scout = Global::RoleSettings::Tactical::MilitaryScoutCap;

		// Change attack gate (power threshold, not a headcount)
		aiMilitaryMgr.quota.attack = Global::RoleSettings::Tactical::MilitaryAttackThreshold;

		// Change raid thresholds (power)
		aiMilitaryMgr.quota.raid.min = Global::RoleSettings::Tactical::MilitaryRaidMinPower; 
		aiMilitaryMgr.quota.raid.avg = Global::RoleSettings::Tactical::MilitaryRaidAvgPower; 

		Tactical_ApplyStartLimits();
		if(BoatPath() || aiTerrainMgr.GetLayoutInt("sea.hybrid.active",0)!=0)
			ActivateNaval();
		// Reserve the T2 vehicle cluster before the eco pad and other allied
		// layout owners populate the start. Later builder tasks consume this
		// footprint instead of competing for a leftover patch.
		const string initialT2VehiclePlant=Global::AISettings::Side=="armada"
			? "armavp" : Global::AISettings::Side=="cortex" ? "coravp" : "legavp";
		TacticalLayout::Plan(initialT2VehiclePlant,Global::Map::StartPos);
		if(LandPath()) {
			const string initialLandGantry=UnitHelpers::GetLandGantryForSide(
				Global::AISettings::Side);
			TacticalLayout::Plan(initialLandGantry,Global::Map::StartPos);
		}

		// TACTICAL-only: Set default fire state for T1 HOVER combat units to 3 (fire at everything),
		// mirroring FRONT role behavior but scoped to hover units so they aggressively shoot walls/obstacles.
		// Note: 2 = fire at will, 3 = fire at everything
		{
			array<string> t1Combat = UnitHelpers::GetAllT1HoverCombatUnits();
			for (uint i = 0; i < t1Combat.length(); ++i) {
				CCircuitDef@ d = ai.GetCircuitDef(t1Combat[i]);
				if (d is null) continue;
				d.SetFireState(3);
			}
			GenericHelpers::LogUtil("[TACTICAL] Applied default fire state=3 to T1 HOVER combat units", 3);
		}

		// Log all strategic objectives with distance from start once at init
		ObjectiveHelpers::LogAllObjectivesFromStart(AiRole::TACTICAL, "TACTICAL");

		// At init, find and log matching objectives for this role (no assignment)
		ObjectiveHelpers::LogMatchingObjectivesForRole(
			AiRole::TACTICAL,
			"TACTICAL",
			Global::AISettings::Side,
			Objectives::ConstructorClass::HOVER,
			Global::Map::StartPos,
			ai.frame,
			5
		);

		// Select initial objectives per group for tactical T1
		Tactical_SelectObjectiveForGroup(Objectives::BuilderGroup::TACTICAL);

		// Enable tactical constructor for Tactical role
		Builder::SetTacticalEnabled(true);
	}

	void Tactical_ApplyStartLimits() {
		// ****************** LAB LIMITS ****************** //
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT1BotLabs(), Global::RoleSettings::Tactical::StartCapT1BotLabs);
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT2BotLabs(), Global::RoleSettings::Tactical::StartCapT2BotLabs);

		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT1VehicleLabs(), Global::RoleSettings::Tactical::StartCapT1VehiclePlants);
		UnitHelpers::BatchApplyUnitCaps(
			UnitHelpers::GetT2VehicleLabs(Global::AISettings::Side),
			BoatPath() && aiTerrainMgr.GetLayoutInt("tactical.boat.t2.retired",0)!=0
				? 0 : 1);

		// ****************** Aircraft Plant LIMITS ****************** //
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT1AircraftPlants(), Global::RoleSettings::Tactical::StartCapT1AircraftPlants);
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT2AircraftPlants(), Global::RoleSettings::Tactical::StartCapT2AircraftPlants);

		// ****************** Shipyard LIMITS ****************** //
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT1Shipyards(),
			BoatPath() ? Global::RoleSettings::Tactical::BoatT1Shipyards
				: Global::RoleSettings::Tactical::StartCapT1Shipyards);
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetAllT2Shipyards(),
			BoatPath() ? Global::RoleSettings::Tactical::BoatT2Shipyards
				: Global::RoleSettings::Tactical::StartCapT2Shipyards);

		GenericHelpers::LogUtil("Tactical start limits applied", 3);
	}

	/******************************************************************************

	MAIN HOOKS

	******************************************************************************/
 
	void Tactical_MainUpdate() {
		if (SeaLayout::PolicyActive()) RoleSea::Sea_MainUpdate();
		// MainUpdate: no periodic objective scanning (performance). Selection occurs at Init.
		FrontEcoPad::Tick();
		Lanes::Tick();
		TacticalMuster::Tick();
		if(ai.frame-tacticalT2TickFrame<SECOND) return;
		tacticalT2TickFrame=ai.frame;
		Tactical_RetireBoatT2Plant();
		CCircuitUnit@ worker=Builder::primaryT1HoverConstructor;
		if(worker is null) @worker=Builder::tacticalHoverConstructor;
		if(worker is null) @worker=Builder::secondaryT1HoverConstructor;
		if(worker !is null) Tactical_TryT2VehiclePlant(worker);
		if(ai.frame-tacticalT3TickFrame>=SECOND) {
			tacticalT3TickFrame=ai.frame;
			CCircuitUnit@ t2=Builder::primaryT2VehConstructor;
			if(t2 is null) @t2=Builder::freelanceT2VehConstructor;
			if(t2 is null) @t2=Builder::secondaryT2VehConstructor;
			if(LandPath() && t2 !is null) Tactical_TryLandGantry(t2);
		}
	}

	/******************************************************************************

	ECONOMY HOOKS

	******************************************************************************/

	void Tactical_EconomyUpdate() {
		if (SeaLayout::PolicyActive()) RoleSea::Sea_EconomyUpdate();
		const float metalIncome=Economy::GetMinMetalIncomeLast10s();
		const float energyIncome=Economy::GetMinEnergyIncomeLast10s();
		const int combat=ProjectedT1HoverCombat();
		const int constructorTarget=TacticalMath::ConstructorTarget(combat,
			Global::RoleSettings::Tactical::OpeningFastAssaultCount,
			Global::RoleSettings::Tactical::OpeningConstructorCount,
			Global::RoleSettings::Tactical::CombatUnitsPerConstructor,
			Global::RoleSettings::Tactical::MaxHoverConstructorCount);
		array<string> constructor={UnitHelpers::GetT1HoverConstructor(Global::AISettings::Side)};
		UnitHelpers::BatchApplyUnitCaps(constructor,constructorTarget);
		UnitHelpers::BatchApplyUnitCaps(
			UnitHelpers::GetT2VehicleConstructors(Global::AISettings::Side),
			Global::RoleSettings::Tactical::T2VehicleConstructorTarget);
		if(BoatPath() && aiTerrainMgr.GetLayoutInt("tactical.boat.t2.retired",0)!=0)
			UnitHelpers::BatchApplyUnitCaps(
				UnitHelpers::GetT2VehicleLabs(Global::AISettings::Side),0);
		CCircuitDef@ gantry=ai.GetCircuitDef(
			UnitHelpers::GetLandGantryForSide(Global::AISettings::Side));
		if (LandPath() && gantry !is null && ProductionMath::GantryReady(
			metalIncome,energyIncome,aiEconomyMgr.metal.current,aiEconomyMgr.energy.current,
			aiEconomyMgr.energy.storage,gantry.costM,
			Global::RoleSettings::Front::MetalIncomeForGantry,
			Global::RoleSettings::Front::EnergyIncomeForGantry,
			Global::RoleSettings::Front::GantryBankMetalCosts,
			Global::RoleSettings::Front::GantryBankEnergyFill)) {
			array<string> gantryCap={gantry.GetName()};
			UnitHelpers::BatchApplyUnitCaps(
				gantryCap,
				Global::RoleSettings::Tactical::MaxLandGantries);
		}

		int nanoCap=int(energyIncome/Global::RoleSettings::Front::NanoEnergyPerUnit);
		if (nanoCap<Global::RoleSettings::Front::NanoMinCount)
			nanoCap=Global::RoleSettings::Front::NanoMinCount;
		if (energyIncome>Global::RoleSettings::Front::NanoEnergyIncomeThresholdForMax)
			nanoCap=Global::RoleSettings::Front::NanoMaxCount;
		UnitHelpers::BatchApplyUnitCaps(UnitHelpers::GetT1NanoUnitNames(),nanoCap);
		dictionary mapLimits=Global::Map::Config.UnitLimits;
		UnitHelpers::ApplyUnitLimits(mapLimits);
		GenericHelpers::LogUtil("[TACTICAL][Eco] M="+int(metalIncome)+" E="+int(energyIncome)
			+" combat="+combat+" constructors="+constructorTarget+" nanos="+nanoCap,4);
	}

	/******************************************************************************

	FACTORY HOOKS

	******************************************************************************/

	array<string> Tactical_AmphibiousUnits(const string& in side) {
		return UnitHelpers::GetTacticalAmphibiousUnits(side);
	}

	int Tactical_AmphibiousPending(const array<string>& in names) {
		int pending=0;
		for (uint i=0;i<names.length();++i) {
			CCircuitDef@ d=ai.GetCircuitDef(names[i]);
			if (d !is null) pending+=aiFactoryMgr.GetPendingRecruitCount(d);
		}
		return pending;
	}

	int Tactical_Projected(CCircuitDef@ definition) {
		return definition is null ? 0
			: definition.count+aiFactoryMgr.GetPendingRecruitCount(definition);
	}

	IUnitTask@ Tactical_QueueAmphibiousWave(CCircuitUnit@ factory,
		const string& in side) {
		if (factory is null || factory.circuitDef is null) return null;
		const array<string> names=Tactical_AmphibiousUnits(side);
		array<CCircuitDef@> candidates;
		array<int> projected;
		for (uint i=0;i<names.length();++i) {
			CCircuitDef@ d=ai.GetCircuitDef(names[i]);
			if (d is null || !factory.circuitDef.CanBuild(d)
				|| !d.IsAvailable(ai.frame)) continue;
			candidates.insertLast(d);
			projected.insertLast(d.count+aiFactoryMgr.GetPendingRecruitCount(d));
		}
		if (candidates.length()==0) return null;
		const int wave=TacticalMath::AmphibiousWaveSize(
			Economy::GetMinMetalIncomeLast10s(),
			Global::RoleSettings::Tactical::AmphibiousWaveMinimum,
			Global::RoleSettings::Tactical::AmphibiousWaveMaximum,
			Global::RoleSettings::Tactical::AmphibiousWaveMetalIncomePerUnit);
		IUnitTask@ first=null;
		int queued=0;
		string products="";
		array<string> waveUnits;
		array<IUnitTask@> waveTasks;
		for (int n=0;n<wave;++n) {
			int best=-1;
			for (uint i=0;i<candidates.length();++i) {
				if (!candidates[i].IsAvailable(ai.frame)) continue;
				if (best<0 || projected[i]<projected[uint(best)]) best=int(i);
			}
			if (best<0) break;
			CCircuitDef@ product=candidates[uint(best)];
			IUnitTask@ task=aiFactoryMgr.Enqueue(TaskS::Recruit(
				Task::RecruitType::FIREPOWER,Task::Priority::HIGH,
				product,factory.GetPos(ai.frame),64.0f));
			if (task is null) break;
			if (first is null) @first=task;
			waveUnits.insertLast(product.GetName());
			waveTasks.insertLast(task);
			++queued;
			++projected[uint(best)];
			products+=(products.length()==0 ? "" : ",")+product.GetName();
		}
		if (queued>0) {
			++tacticalAmphibiousWaveCount;
			GenericHelpers::LogUtil("[TACTICAL][Amph] wave="
				+tacticalAmphibiousWaveCount+" queued "+queued+"/"
				+wave+" at "+factory.circuitDef.GetName()+" "+products,1);
			TacticalMuster::Add("amphibious",waveUnits,waveTasks,
				factory.GetPos(ai.frame));
		}
		return first;
	}

	IUnitTask@ Tactical_QueueT3Batch(CCircuitUnit@ gantry,const string &in side) {
		if(!LandPath() || gantry is null || gantry.circuitDef is null) return null;
		IUnitTask@ pending=aiFactoryMgr.GetPendingFactoryTask(gantry);
		if(pending !is null) return pending;
		const string hoverName=UnitHelpers::GetTacticalT3HoverForSide(side);
		const string signature=UnitHelpers::GetGantrySignatureUnitForSide(side);
		CCircuitDef@ hoverDefinition=ai.GetCircuitDef(hoverName);
		CCircuitDef@ signatureDefinition=ai.GetCircuitDef(signature);
		const int hovers=Tactical_Projected(hoverDefinition);
		const int signatures=Tactical_Projected(signatureDefinition);
		const int perSignature=AiMax(1,
			Global::RoleSettings::Tactical::T3HoversPerSignature);
		const bool signatureDue=TacticalMath::T3SignatureDue(
			hovers,signatures,perSignature);
		const bool hover=!signatureDue;
		const string selected=hover ? hoverName : signature;
		const int minimum=AiMax(1,
			Global::RoleSettings::Tactical::T3HoverBatchMinimum);
		const int maximum=AiMax(minimum,
			Global::RoleSettings::Tactical::T3HoverBatchMaximum);
		const int selectedCount=hover
			? TacticalMath::T3HoverBatchSize(hovers,signatures,perSignature,
				minimum,maximum,AiRandom(minimum,maximum)) : 1;
		CCircuitDef@ selectedDef=ai.GetCircuitDef(selected);
		if(selectedDef is null || !gantry.circuitDef.CanBuild(selectedDef)
			|| !selectedDef.IsAvailable(ai.frame)) return null;
		array<string> waveUnits;
		array<IUnitTask@> waveTasks;
		IUnitTask@ task=null;
		for(int i=0;i<selectedCount;++i) {
			@task=aiFactoryMgr.Enqueue(TaskS::Recruit(
				Task::RecruitType::FIREPOWER,Task::Priority::HIGH,
				selectedDef,gantry.GetPos(ai.frame),64.0f));
			if(task is null) break;
			waveUnits.insertLast(selectedDef.GetName());
			waveTasks.insertLast(task);
		}
		if(waveTasks.length()==0) return null;
		Factory::lastGantryBatchUnit=selectedDef.GetName();
		Factory::lastGantryBatchIndex=0;
		TacticalMuster::Add(hover ? "land-t3" : "land-t3-signature",
			waveUnits,waveTasks,gantry.GetPos(ai.frame));
		++tacticalT3BatchCount;
		GenericHelpers::LogUtil("[TACTICAL][T3] wave="
			+tacticalT3BatchCount+" product="+Factory::lastGantryBatchUnit
			+" count="+waveTasks.length()+" hover="+
			(selected==hoverName),1);
		return task;
	}



	IUnitTask@ Tactical_FactoryAiMakeTask(CCircuitUnit@ u)
	{
		// Single null/def guard to avoid repeated checks
		const CCircuitDef@ facDef = (u is null ? null : u.circuitDef);
		if (facDef is null) {
			return aiFactoryMgr.DefaultMakeTask(u);
		}

		const string facName = facDef.GetName();
		const string side = UnitHelpers::GetSideForUnitName(facName);
		if (!SeaLayout::PolicyActive() && SeaEconomy::Yard(facDef) && u.GetBuildProgress()>=1)
			Team::SeaAssist::UnlockNaval(null,"operational shipyard");
		if (SeaLayout::PolicyActive() && SeaEconomy::SupportedFactory(facDef)
			&& !UnitHelpers::IsFloatingHoverPlant(facName))
			return RoleSea::Sea_FactoryAiMakeTask(u);

		// First: ensure a baseline of T2 vehicle construction capability.
		// Keep the plant and build the three constructors used by the island
		// economy. Pending recruits count so one ask cannot queue duplicates.
		if (UnitHelpers::IsT2VehicleLab(facName)) {
			string vehCtor = (side == "armada" ? "armacv" : (side == "cortex" ? "coracv" : "legacv"));
			CCircuitDef@ ctorDef = ai.GetCircuitDef(vehCtor);
			const int projectedVehCtors = ctorDef is null ? 0
				: ctorDef.count+aiFactoryMgr.GetPendingRecruitCount(ctorDef);
			const int need=TacticalMath::T2VehicleConstructorNeed(
				ctorDef is null ? 0 : ctorDef.count,
				ctorDef is null ? 0 : aiFactoryMgr.GetPendingRecruitCount(ctorDef),
				Global::RoleSettings::Tactical::T2VehicleConstructorTarget);
			if (need>0) {
				if (ctorDef !is null && ctorDef.IsAvailable(ai.frame)) {
					const AIFloat3 pos = u.GetPos(ai.frame);
					GenericHelpers::LogUtil("[TACTICAL][T2] constructor "
						+projectedVehCtors+"/"+Global::RoleSettings::Tactical::T2VehicleConstructorTarget
						+" at "+facName,1);
					return aiFactoryMgr.Enqueue(
						TaskS::Recruit(Task::RecruitType::BUILDPOWER, Task::Priority::HIGH, ctorDef, pos, 64.f)
					);
				}
			} else if (!tacticalT2CrewReadyLogged) {
				tacticalT2CrewReadyLogged=true;
				GenericHelpers::LogUtil("[TACTICAL][T2] construction crew ready "
					+projectedVehCtors+"/"+Global::RoleSettings::Tactical::T2VehicleConstructorTarget
					+" at "+facName,1);
			}
			if (need==0 && ctorDef !is null
				&& ctorDef.count<Global::RoleSettings::Tactical::T2VehicleConstructorTarget)
				return null;
			if(BoatPath() && need==0)
				return aiFactoryMgr.Enqueue(TaskS::Wait(false,SECOND));
			if (LandPath() && need==0
				&& ctorDef !is null
				&& ctorDef.count>=Global::RoleSettings::Tactical::T2VehicleConstructorTarget) {
				const array<string> amphibious=Tactical_AmphibiousUnits(side);
				if (Tactical_AmphibiousPending(amphibious)>0)
					return aiFactoryMgr.GetPendingFactoryTask(u);
				return Tactical_QueueAmphibiousWave(u,side);
			}
		}
		if (UnitHelpers::IsLandGantry(facName)) {
			if(LandPath()) {
				IUnitTask@ experimental=Tactical_QueueT3Batch(u,side);
				if (experimental !is null) return experimental;
			}
		}

		// Hover opening: first constructor, five fast assault hovers, two more
		// constructors, then one constructor per three normal combat hovers.
		bool isHoverPlant = UnitHelpers::IsT1HoverPlant(facName) || UnitHelpers::IsFloatingHoverPlant(facName);
		if (isHoverPlant) {
			CCircuitDef@ ctor=ai.GetCircuitDef(UnitHelpers::GetT1HoverConstructor(side));
			CCircuitDef@ assault=ai.GetCircuitDef(side=="armada" ? "armsh"
				: side=="cortex" ? "corsh" : "legsh");
			const int constructors=ctor is null ? 0
				: ctor.count+aiFactoryMgr.GetPendingRecruitCount(ctor);
			const int combat=ProjectedT1HoverCombat();
			const int fastAssault=assault is null ? 0
				: assault.count+aiFactoryMgr.GetPendingRecruitCount(assault);
			const int step=TacticalMath::ProductionStep(constructors,fastAssault,combat,
				Global::RoleSettings::Tactical::OpeningFastAssaultCount,
				Global::RoleSettings::Tactical::OpeningConstructorCount,
				Global::RoleSettings::Tactical::CombatUnitsPerConstructor,
				Global::RoleSettings::Tactical::MaxHoverConstructorCount);
			const int target=TacticalMath::ConstructorTarget(combat,
				Global::RoleSettings::Tactical::OpeningFastAssaultCount,
				Global::RoleSettings::Tactical::OpeningConstructorCount,
				Global::RoleSettings::Tactical::CombatUnitsPerConstructor,
				Global::RoleSettings::Tactical::MaxHoverConstructorCount);
			if (ctor !is null) {
				array<string> constructorCap={ctor.GetName()};
				UnitHelpers::BatchApplyUnitCaps(constructorCap,target);
			}
			CCircuitDef@ selected=step==TacticalMath::ProductConstructor ? ctor
				: step==TacticalMath::ProductFastAssault ? assault : null;
			if (selected !is null && selected.IsAvailable(ai.frame) && u.circuitDef.CanBuild(selected)) {
				GenericHelpers::LogUtil("[TACTICAL][Production] step="
					+(step==TacticalMath::ProductConstructor ? "constructor"
						: step==TacticalMath::ProductFastAssault ? "fast-assault" : "normal")
					+" constructors="+constructors+"/"+target+" fast="+fastAssault
					+" combat="+combat,1);
				return aiFactoryMgr.Enqueue(TaskS::Recruit(
					step==TacticalMath::ProductConstructor
						? Task::RecruitType::BUILDPOWER : Task::RecruitType::FIREPOWER,
					Task::Priority::HIGH,selected,u.GetPos(ai.frame),64.0f));
			}
		}

		// No special case triggered, use default factory make task
		return aiFactoryMgr.DefaultMakeTask(u);
	}

	string Tactical_SelectFactoryHandler(const AIFloat3& in pos, bool isStart, bool isReset) {
		if (isStart) {
			// Explicitly start with a land hover plant for TACTICAL role to avoid bot labs
			string side = Global::AISettings::Side;
			string hoverFac = UnitHelpers::GetT1HoverPlantForSide(side); // armhp/corhp/leghp

			if (hoverFac.length() > 0) {
				TacticalLayout::Plan(hoverFac, pos);
				GenericHelpers::LogUtil("[Tactical][SelectFactory] Start: choosing land hover plant '" + hoverFac + "' (side=" + side + ")", 2);
				return hoverFac;
			}

			// As a last resort, defer to generic role-based selection
			if (Global::Map::NearestMapStartPosition !is null) {
				GenericHelpers::LogUtil("[Tactical][SelectFactory] WARNING: hover plant unresolved; deferring to role-based selector", 2);
				return FactoryHelpers::SelectStartFactoryForRole(Global::AISettings::Role, side);
			} else {
				GenericHelpers::LogUtil("[Tactical_SelectFactoryHandler] nearestMapPosition is null; using generic fallback selector", 2);
				return FactoryHelpers::GetFallbackStartFactoryForRole(Global::AISettings::Role, side);
			}
		}

		return "";
	}

	bool Tactical_AiIsSwitchTime(int lastSwitchFrame) {
		int interval = (30 * SECOND);
		return (lastSwitchFrame + interval) <= ai.frame;
	}

	bool Tactical_AiIsSwitchAllowed(const CCircuitDef@ facDef, float armyCost, int factoryCount, float metalCurrent, bool &out assistRequired) {
		if (facDef !is null
			&& (UnitHelpers::IsT1BotLab(facDef.GetName())
				|| UnitHelpers::IsT2BotLab(facDef.GetName()))) {
			assistRequired=false;
			return false;
		}
		if (SeaLayout::PolicyActive() && SeaEconomy::SupportedFactory(facDef)
			&& !UnitHelpers::IsFloatingHoverPlant(facDef.GetName()))
			return RoleSea::Sea_AiIsSwitchAllowed(
				facDef,armyCost,factoryCount,metalCurrent,assistRequired);
		// TACTICAL owns its T2 vehicle-plant transition. Native switching uses a
		// roaming constructor's anchor and stamps the shared cooldown before
		// the start-based FRONT placement can run.
		if (facDef !is null && UnitHelpers::IsT2VehicleLab(facDef.GetName())) {
			assistRequired=false;
			return false;
		}
		const bool isOK = (armyCost > 1.2f * facDef.costM * float(factoryCount)) || (metalCurrent > facDef.costM);
		assistRequired = !isOK;
		return isOK;
	}

	int Tactical_MakeSwitchInterval() {
		return AiRandom(Global::RoleSettings::Sea::MinAiSwitchTime, Global::RoleSettings::Sea::MaxAiSwitchTime) * SECOND;
	}

	/******************************************************************************

	MILITARY HOOKS

	******************************************************************************/

	/******************************************************************************

	BUILDER HOOKS

	******************************************************************************/ 

	void Tactical_BuilderAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage)
	{
		if (unit !is null && SeaLayout::PolicyActive()
			&& (SeaConstructor::IsT1(unit.circuitDef)
				|| SeaConstructor::IsT2(unit.circuitDef)))
			RoleSea::Sea_BuilderAiUnitAdded(unit,usage);
	}

	void Tactical_BuilderAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage)
	{
		if (unit !is null && SeaLayout::PolicyActive()
			&& (SeaConstructor::IsT1(unit.circuitDef)
				|| SeaConstructor::IsT2(unit.circuitDef)))
			RoleSea::Sea_BuilderAiUnitRemoved(unit,usage);
	}

	bool navalInitialized=false;
	void ActivateNaval() {
		if (navalInitialized) return;
		navalInitialized=true;
		SeaLayout::ActivateHybrid();
		if (SeaLayout::Active()) aiBuilderMgr.experimentalBuild=true;
		RoleSea::Sea_ActivatePolicy();
		aiMilitaryMgr.quota.navalAttack=Global::RoleSettings::Sea::MilitaryAttackThreshold;
		aiMilitaryMgr.quota.navalAttackWait=Global::RoleSettings::Sea::MilitaryAttackWaitSeconds;
		aiMilitaryMgr.quota.navalAttackScale=Global::RoleSettings::Sea::MilitaryAttackScale;
		GenericHelpers::LogUtil("[TACTICAL][SeaPolicy] naval="+aiMilitaryMgr.quota.navalAttack
			+" tactical="+aiMilitaryMgr.quota.attack,1);
	}

	void LeaveNaval() {
		if (!navalInitialized) return;
		SeaBuild::Leave();
		aiMilitaryMgr.quota.navalAttack=-1;
		Team::SeaAssist::navalUnlocked=false;
		SeaLayout::hybridActive=false;
		navalInitialized=false;
	}

	void Tactical_FactoryAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage) {
		TacticalLayout::FactoryAdded(unit,usage);
		if (usage==Unit::UseAs::FACTORY && unit !is null && unit.GetBuildProgress()>=1
			&& SeaEconomy::Yard(unit.circuitDef))
			Team::SeaAssist::UnlockNaval(null,"operational shipyard");
	}

	void Tactical_FactoryAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage) {
		Lifecycle::Forget(unit);
	}

	// A construction ship - the one SEA donates (manager/sea_assist.as) or any
	// other - runs SEA's naval ladder with SEA's numbers: T2 shipyard, mex
	// upgrades, naval converter, nanos for the shipyard, tidals. Before this
	// the ship had its seeded shipyard and nothing else it could reach, so it
	// built the yard and idled (D-042).
	IUnitTask@ Tactical_SeaConstructor_AiMakeTask(CCircuitUnit@ builder, IUnitTask@ defaultTask)
	{
		if (!BoatPath()) return defaultTask;
		if (!Global::RoleSettings::Tactical::SeaConstructorMimicsSea) return defaultTask;
		const CCircuitDef@ udef = builder.circuitDef;
		SeaConstructor::Settings@ s = SeaConstructor::FromSea();
		IUnitTask@ t = null;
		if (SeaConstructor::IsT1(udef)) {
			if (builder is Builder::primaryT1SeaConstructor) {
				@t = SeaConstructor::T1Ladder(builder, s, "TACTICAL");
			} else {
				@t = SeaConstructor::AssistPrimary(builder, s, 160 * SECOND);
			}
		} else if (SeaConstructor::IsT2(udef)) {
			@t = SeaConstructor::T2Ladder(builder, s, "TACTICAL");
			if (t is null) @t = SeaConstructor::AssistPrimary(builder, s, 120 * SECOND);
		}
		return SeaConstructor::SharedPlacement(builder,t !is null ? t : defaultTask);
	}

	// D-352: the race-won spots the team owns (a summit, an island; owner this
	// team, no LAND bit) lie beyond native expansion's reach from the start, so
	// an idle hover constructor orders the best-valued one once income allows,
	// one remote job at a time. A spot whose enemy clock has passed is skipped
	// while surface threat stands there (the live half of "reliably"). Mirrors
	// AirBuild::TheatreMex; native admission (IsOwnSpot) stays the judge.
	int tacticalTheatreTraceFrame = -30 * SECOND;
	IUnitTask@ Tactical_TheatreMex(CCircuitUnit@ builder) {
		if (builder is null || !Team::MexClaim::Enabled() || UnitHelpers::IsCommander(builder.circuitDef)) return null;
		if (aiEconomyMgr.metal.income < Global::RoleSettings::Tactical::TheatreMexMetal) return null;
		const float radius = Global::RoleSettings::Tactical::TheatreMexRadius;
		AIFloat3 best(-1.0f, 0.0f, -1.0f);
		float bestValue = 0.0f;
		int owned = 0, hot = 0, closed = 0, parked = 0;
		const int count = ai.GetMetalSpotCount();
		for (int i = 0; i < count; ++i) {
			const AIFloat3 p = ai.GetMetalSpot(i);
			if (p.x < 0.0f || MapHelpers::SqDist(p, Global::Map::StartPos) > radius * radius) continue;
			if (aiEconomyMgr.MexSpotOwner(p) != ai.teamId || (aiEconomyMgr.MexTheatre(p) & 1) != 0) continue;
			++owned;
			const int adm = aiEconomyMgr.MexSpotAdmission(builder, p);
			// One theatre job at a time: a mex task of ours parked on an owned race-won
			// spot (native's own far expansion jobs do not count, there are always some).
			if ((adm & 64) != 0) { ++parked; continue; }
			if (aiEconomyMgr.MexSpotEnemySeconds(p) * SECOND < float(ai.frame)
				&& aiBattle.SurfThreat(p) > Global::RoleSettings::Tactical::TheatreMexThreat) { ++hot; continue; }
			// A spot native would refuse must not pin the best choice (see AirBuild::TheatreMex).
			if ((adm & 62) != 62) { ++closed; continue; }
			const float v = aiEconomyMgr.MexSpotValue(p, ai.teamId);
			if (v > bestValue) { bestValue = v; best = p; }
		}
		array<AIFloat3> none;
		IUnitTask@ t = (parked > 0 || best.x < 0.0f) ? null : aiEconomyMgr.EnqueueMexAvoiding(builder, best, SQUARE_SIZE * 8, true, none);
		if (t !is null || ai.frame - tacticalTheatreTraceFrame >= 30 * SECOND) {
			tacticalTheatreTraceFrame = ai.frame;
			GenericHelpers::LogUtil("[TACTICAL][TheatreMex] builder " + builder.id + " owned=" + owned + " parked=" + parked + " hot=" + hot + " closed=" + closed
				+ " best=" + int(best.x) + ":" + int(best.z) + (t !is null ? " ordered" : " none")
				+ (best.x < 0.0f ? "" : " adm=" + aiEconomyMgr.MexSpotAdmission(builder, best)), 1);
		}
		return t;
	}

	int Tactical_T2VehicleConstructorCount() {
		const array<string> constructors=
			UnitHelpers::GetT2VehicleConstructors(Global::AISettings::Side);
		int count=0;
		for (uint i=0;i<constructors.length();++i) {
			CCircuitDef@ d=ai.GetCircuitDef(constructors[i]);
			if (d !is null) count+=d.count;
		}
		return count;
	}

	void Tactical_RetireBoatT2Plant() {
		const bool retired=aiTerrainMgr.GetLayoutInt(
			"tactical.boat.t2.retired",0)!=0;
		if(!TacticalMath::RetireBoatT2Lab(BoatPath(),
			Tactical_T2VehicleConstructorCount(),
			Global::RoleSettings::Tactical::T2VehicleConstructorTarget,
			retired)) return;
		CCircuitUnit@ plant=Factory::primaryT2VehPlant;
		if(plant is null || plant.GetBuildProgress()<1
			|| Lifecycle::IsRetiring(plant)) return;
		aiTerrainMgr.SetLayoutInt("tactical.boat.t2.retired",1);
		UnitHelpers::BatchApplyUnitCaps(
			UnitHelpers::GetT2VehicleLabs(Global::AISettings::Side),0);
		Lifecycle::Retire(plant,
			"TACTICAL boat path completed three T2 vehicle constructors");
	}

	IUnitTask@ Tactical_TryReclaimBoatT2Plant(CCircuitUnit@ builder) {
		if(!BoatPath() || builder is null || builder.circuitDef is null
			|| UnitHelpers::GetT2VehicleConstructors(Global::AISettings::Side)
				.find(builder.circuitDef.GetName())<0
			|| aiTerrainMgr.GetLayoutInt("tactical.boat.t2.retired",0)==0)
			return null;
		CCircuitUnit@ plant=Factory::primaryT2VehPlant;
		if(plant is null || !Lifecycle::IsRetiring(plant)
			|| plant is builder) return null;
		return aiBuilderMgr.Enqueue(TaskB::Reclaim(
			Task::Priority::HIGH,plant,180*SECOND));
	}

	IUnitTask@ Tactical_TryBoatShipyard(CCircuitUnit@ builder) {
		if(!BoatPath() || builder is null || builder.circuitDef is null) return null;
		const string side=Global::AISettings::Side;
		CCircuitDef@ yard=ai.GetCircuitDef(UnitHelpers::GetT1ShipyardForSide(side));
		if(yard is null || !builder.circuitDef.CanBuild(yard)
			|| !yard.IsAvailable(ai.frame)
			|| yard.count+aiBuilderMgr.GetQueuedBuildCount(
				int(Task::BuildType::FACTORY),yard)>0) return null;
		if(ProjectedT1HoverCombat()<Global::RoleSettings::Tactical::OpeningFastAssaultCount)
			return null;
		// A remote berth can be outside the commander's operating perimeter.
		if (UnitHelpers::IsCommander(builder.circuitDef)) {
			CCircuitDef@ hover=ai.GetCircuitDef(UnitHelpers::GetT1HoverConstructor(side));
			if (hover !is null && hover.count>0 && hover.CanBuild(yard)) return null;
		}
		IUnitTask@ task=SeaLayout::Factory(builder,yard.GetName(),
			-1,builder.GetPos(ai.frame));
		if(task !is null) {
			GenericHelpers::LogUtil("[TACTICAL][BoatPath] "
				+yard.GetName()+" seeded by "+builder.circuitDef.GetName()
				+" "+builder.id,1);
		}
		return task;
	}

	bool Tactical_ValidFactoryAnchor(const AIFloat3& in point) {
		return point.x>float(SQUARE_SIZE) && point.z>float(SQUARE_SIZE)
			&& point.x<float(aiTerrainMgr.GetTerrainWidth())-float(SQUARE_SIZE)
			&& point.z<float(aiTerrainMgr.GetTerrainHeight())-float(SQUARE_SIZE);
	}

	AIFloat3 Tactical_FactoryAnchor(CCircuitUnit@ builder) {
		const AIFloat3 worker=builder.GetPos(ai.frame);
		CCircuitUnit@ factory=Factory::GetPreferredFactory();
		if (factory !is null) {
			const AIFloat3 factoryPos=factory.GetPos(ai.frame);
			if (Tactical_ValidFactoryAnchor(factoryPos)) return factoryPos;
		}
		// Hover constructors pursue remote island objectives. A missing native
		// factory pointer must fall back to the known TACTICAL start, not the
		// constructor's current (often shoreline/water) position.
		return Tactical_ValidFactoryAnchor(Global::Map::StartPos)
			? Global::Map::StartPos : worker;
	}

	bool Tactical_PreviouslyFailedT2Site(const AIFloat3& in point) {
		for (uint i=0;i<tacticalT2FailedSites.length();++i) {
			if (MapHelpers::SqDist(point,tacticalT2FailedSites[i])
				< SQUARE_SIZE*SQUARE_SIZE*4.0f) return true;
		}
		return false;
	}

	bool Tactical_FactorySite(const CCircuitDef@ definition,
		const AIFloat3& in anchor,AIFloat3& out site,
		bool avoidFailedT2Sites=false) {
		site=anchor;
		if (definition is null) return false;
		const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth())*0.5f,0.0f,
			float(aiTerrainMgr.GetTerrainHeight())*0.5f);
		const int facing=LayoutHelpers::FacingToward(anchor,centre);
		if ((!avoidFailedT2Sites || !Tactical_PreviouslyFailedT2Site(anchor))
			&& aiTerrainMgr.CanReserveBuilding(definition,anchor,facing)) {
			return true;
		}
		for (int ring=1;ring<=16;++ring) {
			for (int spoke=0;spoke<12;++spoke) {
				const float angle=0.5235988f*float(spoke);
				const float radius=SQUARE_SIZE*4.0f*float(ring);
				AIFloat3 candidate(anchor.x+cos(angle)*radius,0.0f,
					anchor.z+sin(angle)*radius);
				if (!Tactical_ValidFactoryAnchor(candidate)) continue;
				if (avoidFailedT2Sites && Tactical_PreviouslyFailedT2Site(candidate)) continue;
				if (!aiTerrainMgr.CanReserveBuilding(definition,candidate,facing)) continue;
				site=candidate;
				return true;
			}
		}
		return false;
	}

	int Tactical_ReserveFactorySite(const CCircuitDef@ definition,
		const AIFloat3& in anchor,AIFloat3& out site) {
		site=anchor;
		if (definition is null) return -1;
		const AIFloat3 centre(float(aiTerrainMgr.GetTerrainWidth())*0.5f,0.0f,
			float(aiTerrainMgr.GetTerrainHeight())*0.5f);
		const int facing=LayoutHelpers::FacingToward(anchor,centre);
		int reservation=aiTerrainMgr.ReserveBuilding(definition,anchor,facing,0);
		if (reservation>=0) {
			site=aiTerrainMgr.GetReservationPos(reservation);
			return reservation;
		}
		for (int ring=1;ring<=16;++ring) {
			for (int spoke=0;spoke<12;++spoke) {
				const float angle=0.5235988f*float(spoke);
				const float radius=SQUARE_SIZE*4.0f*float(ring);
				const AIFloat3 candidate(anchor.x+cos(angle)*radius,0.0f,
					anchor.z+sin(angle)*radius);
				if (!Tactical_ValidFactoryAnchor(candidate)) continue;
				reservation=aiTerrainMgr.ReserveBuilding(definition,candidate,facing,0);
				if (reservation<0) continue;
				site=aiTerrainMgr.GetReservationPos(reservation);
				return reservation;
			}
		}
		return -1;
	}

	IUnitTask@ Tactical_TryT2VehiclePlant(CCircuitUnit@ builder) {
		if(BoatPath()
			&& aiTerrainMgr.GetLayoutInt("tactical.boat.t2.retired",0)!=0)
			return null;
		if (builder is null || builder.circuitDef is null) return null;
		if (tacticalT2FactoryTask !is null) {
			if (!tacticalT2FactoryTask.IsDead()) return tacticalT2FactoryTask;
			@tacticalT2FactoryTask=null;
		}
		const string side=Global::AISettings::Side;
		if (builder.circuitDef.GetName()!=UnitHelpers::GetT1HoverConstructor(side)) return null;
		const float metalIncome=Economy::GetMinMetalIncomeLast10s();
		CCircuitDef@ plant=ai.GetCircuitDef(
			side=="armada" ? "armavp" : side=="cortex" ? "coravp" : "legavp");
		const int standing=plant is null ? 0 : plant.count;
		const int unfinished=plant is null ? 0 : aiBuilderMgr.GetUnfinishedCount(plant);
		const bool queued=plant !is null
			&& aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY),plant)>0;
		const bool ready=TacticalMath::StartT2VehiclePlant(
			metalIncome,
			Global::RoleSettings::Tactical::RequiredMetalIncomeForT2VehiclePlant,
			standing,unfinished,queued);
		if (metalIncome>=Global::RoleSettings::Tactical::RequiredMetalIncomeForT2VehiclePlant
			&& ai.frame-tacticalT2TraceFrame>=30*SECOND) {
			tacticalT2TraceFrame=ai.frame;
			GenericHelpers::LogUtil("[TACTICAL][T2] gate M="+int(metalIncome)
				+" ready="+ready+" standing="+standing+" unfinished="+unfinished
				+" queued="+queued+" def="+(plant is null ? "missing" : plant.GetName()
					+" cap="+plant.maxThisUnit+" available="+plant.IsAvailable(ai.frame))
				+" cooldown="+Builder::IsT2VehFactoryOffCooldown()
				+" canBuild="+(plant !is null && builder.circuitDef.CanBuild(plant)),1);
		}
		if (!ready || !Builder::IsT2VehFactoryOffCooldown()) return null;
		if (plant is null || !builder.circuitDef.CanBuild(plant)
			|| !plant.IsAvailable(ai.frame)) return null;
		AIFloat3 site=Global::Map::StartPos;
		float searchRadius=SQUARE_SIZE*24;
		bool reserved=false;
		const bool layoutPlanned=TacticalLayout::Plan(
			plant.GetName(),Global::Map::StartPos);
		int layoutSlot=-1;
		bool validLayout=layoutPlanned
			&& TacticalLayout::FactoryReservation(
				plant.GetName(),site,layoutSlot);
		if (validLayout && Tactical_PreviouslyFailedT2Site(site)) {
			validLayout=false;
			layoutSlot=-1;
		}
		if(!validLayout) {
			GenericHelpers::LogUtil("[TACTICAL][T2] "+plant.GetName()
				+" reserved exit unavailable; waiting for the preplanned slot",1);
			return null;
		}
		if (layoutPlanned && !validLayout)
			tacticalT2UseReservedFallback=true;
		if (validLayout)
			searchRadius=SQUARE_SIZE*4.0f;
		if (tacticalT2UseReservedFallback && layoutSlot<0) {
			reserved=Tactical_FactorySite(
				plant,Global::Map::StartPos,site,true);
			searchRadius=SQUARE_SIZE*(reserved ? 4.0f : 48.0f);
		}
		aiTerrainMgr.SetFactoryCorridorExempt(plant.id);
		IUnitTask@ task=null;
		if(layoutSlot>=0) {
			@task=aiBuilderMgr.Enqueue(TaskB::Factory(
				Task::Priority::HIGH,plant,site,null,
				SQUARE_SIZE*4.0f,false,true,600*SECOND));
			if(task !is null) Builder::MarkT2VehFactoryEnqueued();
		} else {
			@task=Builder::EnqueueT2VehiclePlant(
				side,site,searchRadius,600*SECOND);
		}
		if (task is null) {
			aiTerrainMgr.SetFactoryCorridorExempt(-1);
			return null;
		}
		if (layoutSlot>=0 && !AiPinReservation(task,layoutSlot)) {
			tacticalT2UseReservedFallback=true;
			if (!Tactical_PreviouslyFailedT2Site(site))
				tacticalT2FailedSites.insertLast(site);
			GenericHelpers::LogUtil("[TACTICAL][T2] reservation race slot="
				+layoutSlot+" at "+int(site.x)+","+int(site.z),1);
			aiBuilderMgr.AbortTask(task);
			aiTerrainMgr.SetFactoryCorridorExempt(-1);
			return null;
		}
		if (layoutSlot>=0)
			AiPreferFactoryFacing(
				task,aiTerrainMgr.GetReservationFacing(layoutSlot));
		IBuilderTask@ build=cast<IBuilderTask>(task);
		if (build !is null) build.canAutoAbort=false;
		@tacticalT2FactoryTask=task;
		GenericHelpers::LogUtil("[TACTICAL][T2] "+plant.GetName()+" ordered by "
			+builder.circuitDef.GetName()+" "+builder.id+" M="+int(metalIncome)
			+" at "+int(site.x)+","+int(site.z)
			+(layoutPlanned ? " layout-planned" : "")
			+(layoutSlot>=0 ? " pinned-slot="+layoutSlot : "")
			+(tacticalT2UseReservedFallback
				? (reserved ? " reserved-fallback" : " FRONT-fallback")
				: layoutSlot>=0 ? " protected-exit" : " ordinary-placement"),1);
		return task;
	}

	IUnitTask@ Tactical_TryLandGantry(CCircuitUnit@ builder) {
		if(!LandPath()) return null;
		if (builder is null || builder.circuitDef is null) return null;
		if (ai.frame<tacticalLandGantryRetryFrame) return null;
		if (tacticalLandGantryTask !is null) {
			if (!tacticalLandGantryTask.IsDead()) return null;
			@tacticalLandGantryTask=null;
		}
		const string side=Global::AISettings::Side;
		const array<string> vehicleConstructors=UnitHelpers::GetT2VehicleConstructors(side);
		if (vehicleConstructors.find(builder.circuitDef.GetName())<0) return null;
		CCircuitDef@ gantry=ai.GetCircuitDef(UnitHelpers::GetLandGantryForSide(side));
		const float metalIncome=Economy::GetMinMetalIncomeLast10s();
		const float energyIncome=Economy::GetMinEnergyIncomeLast10s();
		const int standing=gantry is null ? 0 : gantry.count;
		const int unfinished=gantry is null ? 0 : aiBuilderMgr.GetUnfinishedCount(gantry);
		const bool economicGate=gantry !is null && ProductionMath::GantryReady(
			metalIncome,energyIncome,aiEconomyMgr.metal.current,aiEconomyMgr.energy.current,
			aiEconomyMgr.energy.storage,gantry.costM,
			Global::RoleSettings::Front::MetalIncomeForGantry,
			Global::RoleSettings::Front::EnergyIncomeForGantry,
			Global::RoleSettings::Front::GantryBankMetalCosts,
			Global::RoleSettings::Front::GantryBankEnergyFill);
		if (!TacticalMath::StartLandGantry(economicGate,standing,unfinished)) return null;
		if (gantry is null || !builder.circuitDef.CanBuild(gantry)
			|| !gantry.IsAvailable(ai.frame) || Builder::LandGantryQueuedCount>0) return null;
		array<string> gantryCap={gantry.GetName()};
		UnitHelpers::BatchApplyUnitCaps(
			gantryCap,Global::RoleSettings::Tactical::MaxLandGantries);
		dictionary limits=Global::Map::Config.UnitLimits;
		UnitHelpers::ApplyUnitLimits(limits);
		if (!gantry.IsAvailable(ai.frame)) return null;
		const AIFloat3 preferred=Tactical_FactoryAnchor(builder);
		AIFloat3 site=preferred;
		int reservation=-1;
		const bool planned=TacticalLayout::Plan(gantry.GetName(),Global::Map::StartPos)
			&& TacticalLayout::FactoryReservation(gantry.GetName(),site,reservation);
		if (!planned) {
			tacticalLandGantryRetryFrame=ai.frame+30*SECOND;
			GenericHelpers::LogUtil("[TACTICAL][T3] "+gantry.GetName()
				+" no preplanned site near "+int(preferred.x)+","+int(preferred.z)
				+" with a clear exit; retry in 30 s",1);
			return null;
		}
		IUnitTask@ task=aiBuilderMgr.Enqueue(TaskB::Factory(
			Task::Priority::NOW,gantry,site,null,0.0f,false,true,600*SECOND));
		if (task is null) {
			aiTerrainMgr.ReleaseReservation(reservation);
			tacticalLandGantryRetryFrame=ai.frame+30*SECOND;
			return null;
		}
		if (!AiPinReservation(task,reservation)) {
			aiBuilderMgr.AbortTask(task);
			aiTerrainMgr.ReleaseReservation(reservation);
			tacticalLandGantryRetryFrame=ai.frame+30*SECOND;
			GenericHelpers::LogUtil("[TACTICAL][T3] "+gantry.GetName()
				+" reservation "+reservation+" could not be pinned; retry in 30 s",1);
			return null;
		}
		AiPreferFactoryFacing(task,aiTerrainMgr.GetReservationFacing(reservation));
		IBuilderTask@ build=cast<IBuilderTask>(task);
		if (build !is null) build.canAutoAbort=false;
		@tacticalLandGantryTask=task;
		tacticalLandGantryRetryFrame=ai.frame+TacticalLandGantryRetryFrames;
		GenericHelpers::LogUtil("[TACTICAL][T3] "+gantry.GetName()+" ordered by "
			+builder.circuitDef.GetName()+" "+builder.id+" M="+int(metalIncome)
			+" E="+int(energyIncome)+" T2="+Tactical_T2VehicleConstructorCount()
			+" at "+int(site.x)+","+int(site.z)+" pinned-slot="+reservation,1);
		return task;
	}

	IUnitTask@ Tactical_BuilderAiMakeTask(CCircuitUnit@ builder) {
		GenericHelpers::LogUtil("[Tactical_BuilderAiMakeTask] called for builder", 3);
		const CCircuitDef@ udef = builder.circuitDef;
		if (udef is null) return null;
		if (SeaLayout::PolicyActive()
			&& (SeaConstructor::IsT1(udef) || SeaConstructor::IsT2(udef))) {
			IUnitTask@ seaTask=RoleSea::Sea_BuilderAiMakeTask(builder);
			IBuilderTask@ build=cast<IBuilderTask>(seaTask);
			if (build !is null && build.buildDef !is null
				&& build.GetBuildType()==int(Task::BuildType::FACTORY)
				&& (UnitHelpers::IsT1BotLab(build.buildDef.GetName())
					|| UnitHelpers::IsT2BotLab(build.buildDef.GetName()))) {
				aiBuilderMgr.AbortTask(seaTask);
				GenericHelpers::LogUtil("[TACTICAL][Factory] rejected native bot lab "
					+build.buildDef.GetName()+" for builder="+builder.id,1);
				return aiBuilderMgr.Enqueue(TaskB::Wait(5*SECOND));
			}
			return seaTask;
		}
		IUnitTask@ boatYard=Tactical_TryBoatShipyard(builder);
		if(boatYard !is null) return boatYard;
		IUnitTask@ boatReclaim=Tactical_TryReclaimBoatT2Plant(builder);
		if(boatReclaim !is null) return boatReclaim;
		IUnitTask@ t2Plant=Tactical_TryT2VehiclePlant(builder);
		if (t2Plant !is null) return t2Plant;
		IUnitTask@ gantry=Tactical_TryLandGantry(builder);
		if (gantry !is null) return gantry;
		// Normal objective and economy work follows only after the explicit
		// TACTICAL tech transition has had a chance to claim this idle builder.
		IUnitTask@ padFusion=FrontEcoPad::FirstFusion(builder);
		if (padFusion !is null) return padFusion;
		IUnitTask@ padTurret=FrontEcoPad::Turret(builder);
		if (padTurret !is null) return padTurret;
		IUnitTask@ padDrive=FrontEcoPad::Drive(builder);
		if (padDrive !is null) return padDrive;
		IUnitTask@ defaultTask = Builder::MakeDefaultTaskWithLog(builder.id, "TACTICAL");

		// Early return: if the default task represents a resource expansion (MEX/GEO variants), keep it.
		IBuilderTask@ defaultBuilderTask = cast<IBuilderTask>(defaultTask);
		// A constrained island can reject native's representative-unit site
		// before a factory task is ever activated. Let the actual factory task
		// search around this reachable worker instead of waiting indefinitely.
		// No eager task is replaced except an unproductive WAIT.
		if (UnitHelpers::IsCommander(udef) && aiFactoryMgr.GetFactoryCount() == 0
			&& (defaultTask is null || (defaultBuilderTask !is null
				&& Task::BuildType(defaultBuilderTask.GetBuildType()) == Task::BuildType::WAIT))) {
			CCircuitDef@ opening = ai.GetCircuitDef(UnitHelpers::GetT1HoverPlantForSide(Global::AISettings::Side));
			if (opening !is null && opening.IsAvailable(ai.frame) && udef.CanBuild(opening)
				&& aiBuilderMgr.GetQueuedBuildCount(int(Task::BuildType::FACTORY), opening) == 0) {
				IUnitTask@ recovery = aiBuilderMgr.Enqueue(TaskB::Factory(Task::Priority::HIGH,
					opening, builder.GetPos(ai.frame), opening,
					Global::RoleSettings::Tactical::OpeningRecoveryRadius, false, true,
					Global::RoleSettings::Tactical::OpeningRecoveryTimeoutSeconds * SECOND));
				if (recovery !is null) {
					if (defaultTask !is null) aiBuilderMgr.AbortTask(defaultTask);
					GenericHelpers::LogUtil("[TACTICAL][OpeningRecovery] search " + opening.GetName()
						+ " around commander " + builder.id, 1);
					return recovery;
				}
			}
		}
		if (defaultBuilderTask !is null) {
			Task::BuildType dbt = Task::BuildType(defaultBuilderTask.GetBuildType());
			if (dbt==Task::BuildType::ENERGY) {
				IUnitTask@ padReactor=FrontEcoPad::TidyReactor(builder,defaultBuilderTask);
				if (padReactor !is null) return padReactor;
			}
			if (dbt == Task::BuildType::MEX || dbt == Task::BuildType::MEXUP ||
				dbt == Task::BuildType::GEO || dbt == Task::BuildType::GEOUP ||
				dbt == Task::BuildType::ENERGY) {
				GenericHelpers::LogUtil("[TACTICAL] defaultTask is MEX/MEXUP/GEO/GEOUP/ENERGY; returning early", 3);
				return defaultTask;
			}

			// If the default task is a radar but we're low on stored energy (<90% of storage),
			// prefer building a solar collector instead to stabilize the grid.
			if (dbt == Task::BuildType::RADAR) {
                float energyCurrent = aiEconomyMgr.energy.current;
                float energyStorage = aiEconomyMgr.energy.storage;
                float energyIncomeMin10s = Economy::GetMinEnergyIncomeLast10s();
                if (energyStorage > 0.0f
                    && energyCurrent < energyStorage * 0.9f
                    && energyIncomeMin10s < 200.0f) {
                    string unitSide = Global::AISettings::Side;
                    IUnitTask@ solarTask = Builder::EnqueueT1Solar(
						builder.id,
                        unitSide,
                        builder.GetPos(ai.frame),
                        /*shake*/ SQUARE_SIZE * 16,
                        /*timeout*/ 60 * SECOND
                    );
                    if (solarTask !is null) {
                        GenericHelpers::LogUtil("[FRONT] Overriding RADAR defaultTask with T1 solar (energy < 90% storage and income < 200)", 3);
                        return solarTask;
                    }
                }
            }
		}
		if (SeaConstructor::IsT1(udef) || SeaConstructor::IsT2(udef)) {
			return Tactical_SeaConstructor_AiMakeTask(builder, defaultTask);
		}
		if (UnitHelpers::GetConstructorTier(udef)==2) {
			IUnitTask@ economy=Tactical_FrontT2Economy(builder,defaultTask);
			if (economy !is null) {
				if (defaultTask !is null) aiBuilderMgr.AbortTask(defaultTask);
				return economy;
			}
		}
		// D-352: a race-won summit or island the team owns, ahead of the objective chain.
		IUnitTask@ theatre = Tactical_TheatreMex(builder);
		if (theatre !is null) return theatre;

		CCircuitUnit@ tactical = Builder::GetTacticalConstructor();
		if (tactical !is null && builder is tactical) {
			IUnitTask@ t = Tactical_TryHandleObjective(builder, Objectives::BuilderGroup::TACTICAL);
			if (t !is null) return t;

			return defaultTask;
		}

		if (builder is Builder::primaryT1HoverConstructor) {
			IUnitTask@ t1 = Tactical_TryHandleObjective(builder, Objectives::BuilderGroup::PRIMARY);
			if (t1 !is null) return t1;

			// Income-scaled Hover Plant expansion: 1 base + 1 per 50 metal income
			// Place near preferred factory. Prefer land hover plant; fallback to floating variant if needed.
			{
				float mi2 = aiEconomyMgr.metal.income;
				// Allow 1 base plant + one per income step; clamp to configured maximum
				const float step = Global::RoleSettings::Tactical::MetalIncomePerExtraHoverPlant;
				int allowedHoverPlants = 1 + int(step > 0.0f ? (mi2 / step) : 0);
				const int maxHoverPlants = Global::RoleSettings::Tactical::MaxHoverPlants;
				if (allowedHoverPlants > maxHoverPlants) { allowedHoverPlants = maxHoverPlants; }

				int t1HoverCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllT1HoverPlants());
				int floatHoverCount = UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetAllFloatingHoverPlants());
				int totalHoverPlants = t1HoverCount + floatHoverCount;

				if (totalHoverPlants < allowedHoverPlants) {
					string side2 = Global::AISettings::Side;
					AIFloat3 pos2 = Factory::GetPreferredFactoryPos();

					// Try land hover plant first via builder helper (90s cooldown)
					IUnitTask@ thp = Builder::EnqueueT1HoverPlant(side2, pos2, /*shake*/ SQUARE_SIZE * 24, /*timeout*/ 600 * SECOND, Task::Priority::NOW);
					if (thp !is null) return thp;

					// Fallback to floating hover plant (shares cooldown)
					IUnitTask@ tfhp = Builder::EnqueueFloatingHoverPlant(side2, pos2, /*shake*/ SQUARE_SIZE * 24, /*timeout*/ 600 * SECOND, Task::Priority::NOW);
					if (tfhp !is null) return tfhp;
				}
			}
			// Fallback: simple eco structures if no objective was actionable
			return Tactical_FallbackEcoTask(builder);
		}

		if (builder is Builder::secondaryT1HoverConstructor) {
			IUnitTask@ t2 = Tactical_TryHandleObjective(builder, Objectives::BuilderGroup::SECONDARY);
			if (t2 !is null) return t2;
			// Secondary fallback: assist primary if energy is very low, else default
			Objectives::StrategicObjective@ secObj = ObjectiveManager::GetSelectedForGroup(AiRole::TACTICAL, Objectives::BuilderGroup::SECONDARY);
			bool pending = _Tactical_HasPendingChain(secObj, Global::AISettings::Side);
			if (!pending && aiEconomyMgr.energy.income < Global::RoleSettings::Sea::AssistPrimaryWorkerEnergyIncomeMinimum) {
				return GuardHelpers::AssignWorkerGuard(builder, Builder::primaryT1HoverConstructor, Task::Priority::HIGH, true, 160 * SECOND);
			}
		}

		// Fallback to default with logging
		return defaultTask;
	}

	void Tactical_BuilderAiTaskAdded(IUnitTask@ task) {
		if (SeaLayout::PolicyActive()) RoleSea::Sea_BuilderAiTaskAdded(task);
		TacticalLayout::Prepare(task);
		FrontEcoPad::NoteNative(task);
		GenericHelpers::LogUtil("[Tactical_BuilderAiTaskAdded] called for task", 3);
	}

	void Tactical_BuilderAiTaskRemoved(IUnitTask@ task, bool done) {
		if (task is tacticalT2FactoryTask) {
			@tacticalT2FactoryTask=null;
			aiTerrainMgr.SetFactoryCorridorExempt(-1);
		}
		if (task is tacticalLandGantryTask) @tacticalLandGantryTask=null;
		IBuilderTask@ build=cast<IBuilderTask>(task);
		if (!done && build !is null && build.buildDef !is null
			&& UnitHelpers::IsT2VehicleLab(build.buildDef.GetName())) {
			tacticalT2UseReservedFallback=true;
			const AIFloat3 failed=build.GetBuildPos();
			if (!Tactical_PreviouslyFailedT2Site(failed))
				tacticalT2FailedSites.insertLast(failed);
		}
		FrontEcoPad::TaskRemoved(task,done);
		if (SeaLayout::PolicyActive()) RoleSea::Sea_BuilderAiTaskRemoved(task,done);
	}

	IUnitTask@ Tactical_MilitaryAiMakeTask(CCircuitUnit@ unit) {
		IUnitTask@ task=null;
		if (SeaLayout::PolicyActive() && unit !is null
			&& !UnitHelpers::IsTacticalHoverUnit(unit.circuitDef.GetName()))
			@task=SeaCombat::MilitaryTask(unit);
		return task !is null ? task : aiMilitaryMgr.DefaultMakeTask(unit);
	}

	void Tactical_MilitaryAiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage) {
		if (SeaLayout::PolicyActive()) SeaCombat::MilitaryAdded(unit,usage);
	}

	void Tactical_MilitaryAiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage) {
		if (SeaLayout::PolicyActive()) SeaCombat::MilitaryRemoved(unit,usage);
	}

	/******************************************************************************

	BUILDER LOGIC

	******************************************************************************/

	IUnitTask@ Tactical_FallbackEcoTask(CCircuitUnit@ builder)
	{
		if (builder is null || builder.circuitDef is null) return null;
		float mi = aiEconomyMgr.metal.income;
		float ei = aiEconomyMgr.energy.income;
		bool isEnergyFull = aiEconomyMgr.isEnergyFull;
		AIFloat3 pos = builder.GetPos(ai.frame);
		string side = UnitHelpers::GetSideForUnitName(builder.circuitDef.GetName());

		// FRONT-style overflow: converter before more T1 power when the bank is
		// full, using FRONT's land fusion income boundary.
		if (isEnergyFull && mi >= 1.0f
			&& ei < Global::RoleSettings::Front::MinimumEnergyIncomeForFUS) {
			IUnitTask@ tConv = Builder::EnqueueT1EnergyConverter(side, pos, SQUARE_SIZE * 32, SECOND * 30);
			if (tConv !is null) return tConv;
		}

		// FRONT nano gate: metal reserves or the first income-backed caretaker.
		float energyPercent = (aiEconomyMgr.energy.storage > 0.0f)
			? (aiEconomyMgr.energy.current / aiEconomyMgr.energy.storage)
			: 0.0f;
		const int nanos=UnitDefHelpers::SumUnitDefCounts(UnitHelpers::GetT1NanoUnitNames());
		const bool nanoReady=EconomyHelpers::ShouldBuildT1Nano_ByReserves(
			aiEconomyMgr.metal.current,
			Global::RoleSettings::Front::NanoBuildWhenOverMetal,
			energyPercent)
			|| (mi>Global::RoleSettings::Front::NanoMinIncomeForFirst && nanos<1);
		if (Factory::GetPreferredFactory() !is null && nanoReady) {
			AIFloat3 nanoPos = Factory::GetPreferredFactoryPos();
			IUnitTask@ tNano = Builder::EnqueueT1Nano(side, nanoPos, /*shake*/ SQUARE_SIZE * 16, /*timeout*/ 30);
			if (tNano !is null) return tNano;
		}

		// Prefer advanced solar when within Tactical thresholds; otherwise fallback to basic solar if energy remains low
		if (EconomyHelpers::ShouldBuildT1AdvancedSolar(
			/*energyIncome*/ ei,
			/*metalIncome*/ mi,
			/*energyIncomeMinimumThreshold*/ Global::RoleSettings::Tactical::AdvancedSolarEnergyIncomeMinimum,
			/*energyIncomeMaximumThreshold*/ Global::RoleSettings::Tactical::AdvancedSolarEnergyIncomeMaximum,
			/*t2ConstructorCount*/ 0,
			/*t2FactoryCount*/ 0,
			/*isT2FactoryQueued*/ false,
			/*enableT2ProgressGate*/ false,
			/*metalIncomeFallbackMinimum*/ 6.0f
		)) {
			IUnitTask@ tAdv = Builder::EnqueueT1AdvancedSolar(builder.id, side, pos, SQUARE_SIZE * 32, SECOND * 30);
			if (tAdv !is null) return tAdv;
		} else if (EconomyHelpers::ShouldBuildT1Solar(
			/*energyIncome*/ ei,
			/*minEnergyIncome*/ Global::RoleSettings::Tactical::SolarEnergyIncomeMinimum
		)) {
			IUnitTask@ tSolar = Builder::EnqueueT1Solar(builder.id, side, pos, SQUARE_SIZE * 32, SECOND * 30);
			if (tSolar !is null) return tSolar;
		}
		return null;
	}

	int ProjectedT1HoverCombat() {
		const string side=Global::AISettings::Side;
		array<string> units=side=="armada" ? UnitHelpers::GetArmadaT1HoverCombatUnits()
			: side=="cortex" ? UnitHelpers::GetCortexT1HoverCombatUnits()
			: UnitHelpers::GetLegionT1HoverCombatUnits();
		int count=0;
		for (uint i=0;i<units.length();++i) {
			CCircuitDef@ d=ai.GetCircuitDef(units[i]);
			if (d !is null) count+=d.count+aiFactoryMgr.GetPendingRecruitCount(d);
		}
		return count;
	}

	IUnitTask@ Tactical_FrontT2Economy(CCircuitUnit@ builder,IUnitTask@ defaultTask) {
		if (builder is null || defaultTask is null) return null;
		const float mi=Economy::GetMinMetalIncomeLast10s();
		const float ei=Economy::GetMinEnergyIncomeLast10s();
		const bool energyNeeded=aiEconomyMgr.energy.storage>0
			&& aiEconomyMgr.energy.current<aiEconomyMgr.energy.storage
				*Global::RoleSettings::Front::EnergyStorageLowPercent;
		const bool allowed=FrontEnergyMath::NormalAllowed(mi,ei,energyNeeded,
			Global::RoleSettings::Front::MinimumMetalIncomeForFUS,
			Global::RoleSettings::Front::MinimumEnergyIncomeForFUS,
			Global::RoleSettings::Front::MaxEnergyIncomeForFUS,false);
		CCircuitDef@ converter=ai.GetCircuitDef(UnitHelpers::GetAdvEnergyConverterNameForSide(Global::AISettings::Side));
		if (aiEconomyMgr.isEnergyFull && converter !is null && builder.circuitDef.CanBuild(converter)) {
			IUnitTask@ padConverter=FrontEcoPad::Converter(builder,converter,"TACTICAL overflow");
			if (padConverter !is null) return padConverter;
		}
		if (!allowed || Builder::IsOnFusion(builder)) return null;
		IUnitTask@ task=Builder::EnqueueFUS(Global::AISettings::Side,
			Factory::GetPreferredFactoryPos(),SQUARE_SIZE*32,300*SECOND);
		if (task !is null) GenericHelpers::LogUtil("[TACTICAL][Eco] FRONT-style fusion by "
			+builder.circuitDef.GetName()+" "+builder.id+" M="+int(mi)+" E="+int(ei),1);
		return task;
	}

	/******************************************************************************

	OBJECTIVES

	******************************************************************************/

	// Objectives are assigned on MakeTask time; store per-group references here
	// Stored tactical objective for this role (selected once; may be refreshed if invalid)
	Objectives::StrategicObjective@ tacticalObjective = null;
	// Track per-group objectives to allow PRIMARY and SECONDARY to also act on strategic objectives
	Objectives::StrategicObjective@ primaryObjective = null;
	Objectives::StrategicObjective@ secondaryObjective = null;

	// Return true if the objective has at least one eco-satisfied step with remaining count
	bool _Tactical_HasPendingChain(const Objectives::StrategicObjective@ currentObjective, const string &in side)
	{
		if (currentObjective is null || currentObjective.steps.length() == 0) return false;
		for (uint i = 0; i < currentObjective.steps.length(); ++i) {
			auto@ s = currentObjective.steps[i]; if (s is null) continue;
			if (!ObjectiveHelpers::StepEcoSatisfied(s)) continue;
			string unitName = UnitHelpers::GetObjectiveUnitNameForSide(side, s.type);
			if (unitName.length() == 0) continue;
			int q = ObjectiveHelpers::GetObjectiveBuildingsQueuedCount(currentObjective.id, unitName);
			if (q < s.count) return true;
		}
		return false;
	}

	void Tactical_SelectObjectiveForGroup(Objectives::BuilderGroup group)
	{
		string side = Global::AISettings::Side;
		const AIFloat3 ref = Global::Map::StartPos;
		array<Objectives::StrategicObjective@> candidates = ObjectiveHelpers::Find(
			AiRole::TACTICAL, side, Objectives::ConstructorClass::HOVER, 1, ref, ai.frame, group
		);
		string label = ObjectiveManager::GetBuilderGroupLabel(group);
		if (candidates.length() > 0) {
			Objectives::StrategicObjective@ chosen = candidates[0];
			ObjectiveManager::SetSelectedForGroup(AiRole::TACTICAL, group, chosen);
			float d = ObjectiveHelpers::DistanceFrom(ref, chosen);
			GenericHelpers::LogUtil("[TACTICAL][" + label + "] selected id=" + chosen.id + " prio=" + chosen.priority + " d=" + d, 2);
		} else {
			ObjectiveManager::SetSelectedForGroup(AiRole::TACTICAL, group, null);
			GenericHelpers::LogUtil("[TACTICAL][" + label + "] no objective candidates found", 2);
		}
	}

	IUnitTask@ Tactical_TryHandleObjective(CCircuitUnit@ builder, Objectives::BuilderGroup group)
	{
		// 1) Acquire or refresh the objective for the group
		Objectives::StrategicObjective@ currentObjective = _Tactical_GetOrRefreshObjective(group);
		string label = ObjectiveManager::GetBuilderGroupLabel(group);
		if (currentObjective is null || ObjectiveHelpers::IsAssigned(currentObjective.id)) return null;

		GenericHelpers::LogUtil("[TACTICAL][" + label + "] Handling objective '" + currentObjective.id + "'", 2);
		// 2) Execute chain steps first if present (shared logic)
		if (currentObjective.steps.length() > 0) {
			string sideC = Global::AISettings::Side;
			AIFloat3 anchorC = ObjectiveHelpers::PreferredBuildPos(currentObjective, builder.GetPos(ai.frame));

			GenericHelpers::LogUtil("[TACTICAL][" + label + "] Attempting to execute chain step for objective '" + currentObjective.id + "'", 2);

			IUnitTask@ chainTask = ObjectiveExecutor::ExecuteNextChainStep(currentObjective, sideC, anchorC, "Tactical_" + label);
			if (chainTask !is null) return chainTask;
		}

		GenericHelpers::LogUtil("[TACTICAL][" + label + "] Objective not handled'" + currentObjective.id, 2);
		return null;
	}

	// Acquire the current objective for a group; refresh if missing or completed
	Objectives::StrategicObjective@ _Tactical_GetOrRefreshObjective(Objectives::BuilderGroup group)
	{
		Objectives::StrategicObjective@ currentObjective = ObjectiveManager::GetSelectedForGroup(AiRole::TACTICAL, group);
		if (currentObjective is null || ObjectiveHelpers::IsCompleted(currentObjective.id)) {
			Tactical_SelectObjectiveForGroup(group);
			@currentObjective = ObjectiveManager::GetSelectedForGroup(AiRole::TACTICAL, group);
		}
		return currentObjective;
	}

	/******************************************************************************

	ROLE CONFIGURATION

	******************************************************************************/

	bool Tactical_RoleMatch(AiRole preferredMapRole, const string &in side, const AIFloat3& in pos, const string &in defaultStartFactory) {
		bool match = false;

		if (preferredMapRole == AiRole::TACTICAL) match = true;
     
		if (match) { 
			GenericHelpers::LogUtil("[RoleMatch] TACTICAL", 2); 
		}

		return match;
	}

	void Register() {
		if (RoleConfigs::Get(AiRole::TACTICAL) !is null) return;
		RoleConfig@ cfg = RoleConfig(AiRole::TACTICAL, cast<MainUpdateDelegate@>(@Tactical_MainUpdate));

		@cfg.InitHandler = cast<InitDelegate@>(@Tactical_Init);
		@cfg.LayoutPlanHandler = cast<LayoutPlanDelegate@>(@TacticalLayout::Init);
		@cfg.FactoryAiUnitAdded = cast<AiUnitAddedDelegate@>(@Tactical_FactoryAiUnitAdded);
		@cfg.FactoryAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Tactical_FactoryAiUnitRemoved);

		@cfg.AiIsSwitchTimeHandler = cast<AiIsSwitchTimeDelegate@>(@Tactical_AiIsSwitchTime);
		@cfg.AiIsSwitchAllowedHandler = cast<AiIsSwitchAllowedDelegate@>(@Tactical_AiIsSwitchAllowed);
		@cfg.MakeSwitchIntervalHandler = cast<MakeSwitchIntervalDelegate@>(@Tactical_MakeSwitchInterval);

		@cfg.BuilderAiUnitAdded = cast<AiUnitAddedDelegate@>(@Tactical_BuilderAiUnitAdded);
		@cfg.BuilderAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Tactical_BuilderAiUnitRemoved);

		@cfg.BuilderAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Tactical_BuilderAiMakeTask);
		@cfg.FactoryAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Tactical_FactoryAiMakeTask);
		@cfg.FactoryAiTaskRemovedHandler = cast<AiTaskRemovedDelegate@>(@TacticalMuster::TaskRemoved);
		@cfg.MilitaryAiMakeTaskHandler = cast<AiMakeTaskDelegate@>(@Tactical_MilitaryAiMakeTask);
		@cfg.MilitaryAiUnitAdded = cast<AiUnitAddedDelegate@>(@Tactical_MilitaryAiUnitAdded);
		@cfg.MilitaryAiUnitRemoved = cast<AiUnitRemovedDelegate@>(@Tactical_MilitaryAiUnitRemoved);

		@cfg.BuilderAiTaskAddedHandler = cast<AiTaskAddedDelegate@>(@Tactical_BuilderAiTaskAdded);
		@cfg.BuilderAiTaskRemovedHandler = cast<AiTaskRemovedDelegate@>(@Tactical_BuilderAiTaskRemoved);

		@cfg.SelectFactoryHandler = cast<SelectFactoryDelegate@>(@Tactical_SelectFactoryHandler);
		@cfg.EconomyUpdateHandler = cast<EconomyUpdateDelegate@>(@Tactical_EconomyUpdate);

		@cfg.RoleMatchHandler = cast<RoleMatchDelegate@>(@Tactical_RoleMatch);

		RoleConfigs::Register(cfg);
	}
}
