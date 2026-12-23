#include "../define.as"
#include "../unit.as"
#include "../task.as"
#include "../types/map_config.as"
#include "../global.as"
#include "../types/role_config.as"
#include "../helpers/units/unit_helpers.as"
#include "builder.as"
#include "../systems/team/ferry.as"
#include "../systems/production/gantry_fallback.as"
#include "../systems/production/rez_replenish.as"
#include "../systems/production/heavy_wave.as"
#include "../systems/production/lane_porc_arty.as"
#include "../systems/production/t1_factory_lock.as"

namespace Factory {

	/******************************************************************************

    VARIABLES

    ******************************************************************************/

	enum Attr {
		T1 = 0x0001, T2 = 0x0002, T3 = 0x0004, T4 = 0x0008
	}

	class SUserData {
		SUserData(int a) {
			attr = a;
		}
		SUserData() {}
		int attr = 0;
	}

	// Example of userData per UnitDef
	array<SUserData> userData(ai.GetDefCount() + 1);

	// Primary lab references are tracked by Factory manager
	CCircuitUnit@ primaryT1BotLab = null;
	CCircuitUnit@ primaryT2BotLab = null;
	CCircuitUnit@ primaryT1VehPlant = null;
	CCircuitUnit@ primaryT2VehPlant = null;
	CCircuitUnit@ primaryT1AirPlant = null;
	CCircuitUnit@ primaryT2AirPlant = null;
	CCircuitUnit@ primaryT1Shipyard = null;
	CCircuitUnit@ primaryT2Shipyard = null;
	// Hover factories (T1): land and floating variants
	CCircuitUnit@ primaryT1HoverPlant = null;      // armhp/corhp/leghp
	CCircuitUnit@ primaryFloatingHoverPlant = null; // armfhp/corfhp/legfhp
	// Seaplane platform (T2 water tech)
	CCircuitUnit@ primarySeaplanePlatform = null; // armplat/corplat (Legion uses corplat)
	CCircuitUnit@ primaryLandGantry = null;   // Experimental Gantry (land)
	CCircuitUnit@ primaryWaterGantry = null;  // Underwater Experimental Gantry

	// --- Nano per-factory tracking and caps ---
	// Max caretakers per factory type
	const int MaxNanosPerT1Factory = 5;
	const int MaxNanosPerT2Factory = 20;
	// Separate cap for T2 shipyards (naval T2 yards generally need more caretakers)
	const int MaxNanosPerT2Shipyard = 40;
	const int MaxNanosPerGantry    = 40;

	// Large sentinel used when selecting the next factory needing nanos
	const int NanoSelectionInitHigh = 1000000;

	// Track all factories by id -> handle, and each factory's nano count (id -> int)
	dictionary allFactories;      // key: string unitId -> CCircuitUnit@
	// D-289: the same factories as a list, kept with allFactories in AiUnitAdded /
	// AiUnitRemoved (destroyed, given, captured), so a per-ask iteration
	// (the turret ladder) allocates nothing (getKeys() allocates every call).
	array<CCircuitUnit@> factoryList;
	dictionary factoryNanoCounts; // key: string unitId -> int count

	// Queued build counters for key factories/energy
	int T2BotLabQueuedCount = 0;
	int T2VehPlantQueuedCount = 0;
	int T2AirPlantQueuedCount = 0;
	int T2ShipyardQueuedCount = 0;
	int FusionQueuedCount = 0;
	int AdvancedFusionQueuedCount = 0;

	string armlab  ("armlab");
	string armalab ("armalab");
	string armvp   ("armvp");
	string armavp  ("armavp");
	string armsy   ("armsy");
	string armasy  ("armasy");
	string armap   ("armap");
	string armaap  ("armaap");
	string armshltx("armshltx");
	string corlab  ("corlab");
	string coralab ("coralab");
	string corvp   ("corvp");
	string coravp  ("coravp");
	string corsy   ("corsy");
	string corasy  ("corasy");
	string corap   ("corap");
	string coraap  ("coraap");
	string corgant ("corgant");
	string leglab  ("leglab");
	string legalab ("legalab");
	string legvp   ("legvp");
	string legavp  ("legavp");
	string legsy   ("legsy"); // Correct Legion T1 shipyard id (was placeholder 'legjim')
	string legasy  ("legadvshipyard");
	string legap   ("legap");
	string legaap  ("legaap");
	string leggant ("leggant");

	/******************************************************************************

    ANGELSCRIPT HOOKS 

    ******************************************************************************/

	// Called only at recruit completion; no per-frame scan or speculative queue.
	// Recheck role/retirement because task hooks may change either at handover.
	bool AiCanRefillImmediately(CCircuitUnit@ u)
	{
        if (u is null || u.circuitDef is null || Lifecycle::IsRetiring(u)) return false;
        if (Global::AISettings::Role == AiRole::TECH)
            return Global::RoleSettings::Tech::ContinuousGantryProduction && UnitHelpers::IsGantryLab(u.circuitDef.GetName());
		return Global::AISettings::Role == AiRole::AIR
			&& Global::RoleSettings::Air::ContinuousFactoryProduction
			&& u !is null && u.circuitDef !is null && !Lifecycle::IsRetiring(u)
			&& (UnitHelpers::IsT1AircraftPlant(u.circuitDef.GetName())
				|| UnitHelpers::IsT2AircraftPlant(u.circuitDef.GetName()));
	}

	IUnitTask@ AiMakeTask(CCircuitUnit@ u)
	{
		IUnitTask@ t = _AiMakeTaskChain(u);
		// owner, 2026-12-18: the T1 constructor cap covers every provider and every T1 ground lab (spam, edge lane
		// and rez labs too) while the T1 factory lock holds; a capped T1 constructor order waits 3 s instead
		if (t is null) return t;
		IUnitTask@ gated = T1FactoryLock::GateConstructor(u, t, "chain");
		// owner, 2026-12-18: and none while the lane is pushed in or losses mount (DefensiveGroups curtail)
		if (gated !is null) @gated = DefensiveGroups::CurtailConstructor(u, gated, "chain");
		return gated !is null ? gated : aiFactoryMgr.Enqueue(TaskS::Wait(false, 3 * SECOND));
	}

	IUnitTask@ _AiMakeTaskChain(CCircuitUnit@ u)
	{
		// Retirement owns the factory before every production provider, including
		// constructor donations/recovery and spam. Checking only in the TECH
		// delegate allowed these earlier providers to restart a retired lab.
		if (Lifecycle::IsRetiring(u)) return null;
        // owner, 2026-12-18: the T1 factory lock's T1 constructor cap; a capped answer falls through
        IUnitTask@ constructor = DefensiveGroups::CurtailConstructor(u,
            T1FactoryLock::GateConstructor(u, DefensiveGroups::ConstructorTask(u), "defgroups"), "defgroups");
        if (constructor !is null) return constructor;
        IUnitTask@ defensive = DefensiveGroups::FactoryTask(u);
        if (defensive !is null) return defensive;
		// owner, 2026-12-01: a T2 factory stood 2 min -> T1 bot/vehicle labs build only constructors,
		// Air Emergency defence and rez bots (t1_factory_lock.as), ahead of every other provider
		if (T1FactoryLock::Locked(u)) return T1FactoryLock::MakeTask(u);
        IUnitTask@ home = TechBaseResponse::Produce(u);
        if (home !is null) return home;
		GantryFallback::Arm(u);   // owner, 2026-10-26: T3 gantries repeat and rally to their edge lane
		// owner, 2026-11-24: an air emergency this FRONT/TECH answers: its T3 gantries build Razorbacks/Demons/Praetorians first
		IUnitTask@ t3emergency = AirEmergencyDefense::GantryMakeTask(u);
		if (t3emergency !is null) return t3emergency;
		// owner, 2026-11-29: a T2 lab owing a T3 squad's radar / jammer / flak (ours or an ally's) builds it first
		IUnitTask@ squadUtility = SquadUtility::FactoryMakeTask(u);
		if (squadUtility !is null) return squadUtility;
        if(Global::AISettings::Role==AiRole::TECH && FrontlineEngineering::active
            && EngineeringReplacements::BaseEmergency()) return RoleTech::Tech_FactoryAiMakeTask(u);
        if(Global::AISettings::Role==AiRole::TECH) {
            IUnitTask@ replacement=EngineeringReplacements::Recruit(u);
            if(replacement !is null) return replacement;
        }
        if(Global::AISettings::Role==AiRole::FRONT) {
            // owner, 2026-11-12: an allied AIR's base emergency near us: fast defense first
            IUnitTask@ emergency=AirEmergencyDefense::FactoryMakeTask(u);
            if(emergency !is null) return emergency;
            // owner, 2026-11-24: enemy nukes seen -> mobile antinukes for us or an allied FRONT without the lab
            IUnitTask@ mabm=MobileAntiNuke::FactoryMakeTask(u);
            if(mabm !is null) return mabm;
            // owner, 2026-11-13: the first T2 factory builds the dedicated mex upgraders first
            IUnitTask@ mexUp=EarlyMexUpgraders::FactoryMakeTask(u);
            if(mexUp !is null) return mexUp;
            // owner, 2026-11-13: a Cortex FRONT owes a Legion FRONT a T2 constructor for its Catalysts
            IUnitTask@ trade=Team::CatalystTrade::FactoryMakeTask(u);
            if(trade !is null) return trade;
            IUnitTask@ support=FrontFactorySupport::Assist(u,true);
            if(support !is null) return support;
            IUnitTask@ front=CommanderGroup::Recruit(u);
            if(front !is null) return front;
            // owner, 2026-11-23: one extra T1 constructor for the first T2 factory once a trigger passes (front_t2_lab_crew.as)
            IUnitTask@ t2crew=FrontT2LabCrew::FactoryMakeTask(u);
            if(t2crew !is null) return t2crew;
            if(FrontConstructors::OpeningPending(u)) return aiFactoryMgr.Enqueue(TaskS::Wait(true,SECOND));
        }
		// owner, 2026-12-02: 5 free T1 vehicle artillery -> this T1 vehicle plant builds their screen and AA (t1_veh_arty_group.as)
		IUnitTask@ artyGroup = T1VehArtyGroup::FactoryMakeTask(u);
		if (artyGroup !is null) return artyGroup;
		// owner, 2026-12-05/06: 3+ clustered unescorted T2 artillery (Ambassador/Negotiator/Boreas/Tremor, Arbiter/Thanatos) -> this T2 plant/lab
		// builds one escort per launcher (2 per Tremor) plus a flak, radar and jammer (rocket_arty_escort.as)
		IUnitTask@ rocketEscort = RocketArtyEscort::FactoryMakeTask(u);
		if (rocketEscort !is null) return rocketEscort;
		// owner, 2026-12-14: an enemy's porc in this FRONT's lane (2 heavy laser towers or their metal) -> one T2
		// artillery squad from a T2 lab that already turned out its first T2 constructor (lane_porc_arty.as)
		IUnitTask@ lanePorc = LanePorcArty::Produce(u);
		if (lanePorc !is null) return lanePorc;
		// owner, 2026-12-07: 2+ free Fatboys together -> this Armada T2 bot lab builds 4 Sharpshooters, 1 radar, 2 jammers, 2 flak (fatboy_group.as)
		IUnitTask@ fatboyGroup = FatboyGroup::FactoryMakeTask(u);
		if (fatboyGroup !is null) return fatboyGroup;
		IUnitTask@ recovery = Team::Recovery::FactoryMakeTask(u);
		if (recovery !is null) return recovery;
		if (SeaFactories::Hold(u)) return aiFactoryMgr.Enqueue(TaskS::Wait(true, SECOND));
		// owner, 2026-11-13: the first T2 factory builds the dedicated mex upgraders first (FRONT: above)
		if (Global::AISettings::Role != AiRole::FRONT) {
			// owner, 2026-12-03: AIR's eco pad constructor first (air_pad_crew.as)
			IUnitTask@ padCrew = AirPadCrew::FactoryMakeTask(u);
			if (padCrew !is null) return padCrew;
			IUnitTask@ mexUp = EarlyMexUpgraders::FactoryMakeTask(u);
			if (mexUp !is null) return mexUp;
		}
		// owner, 2026-11-17: a due gantry with no free T2 constructor gets one built (tech_gantry.as TechGantryCrew)
		if (Global::AISettings::Role == AiRole::TECH) {
			IUnitTask@ crew = TechGantryCrew::FactoryMakeTask(u);
			if (crew !is null) return crew;
			// owner, 2026-11-18: during a metal overflow the air plants build the T3 reclaim squad and the
			// gantry guard (tech_air_squads.as)
			IUnitTask@ squads = TechAirSquads::FactoryMakeTask(u);
			if (squads !is null) return squads;
		}
		// owner, 2026-10-27: spam-lane turrets repair the lane
		IUnitTask@ anti = AntiSpam::FactoryMakeTask(u);
		if (anti !is null) return anti;
		// Only AIR changes ordering: transport obligations precede optional spam and combat.
		if (Global::AISettings::Role == AiRole::AIR || Global::AISettings::Role == AiRole::TECH) {
			// owner 2026-12-12: AIR's own trapped commander first - its own heavy transport (trapped_commander.as)
			IUnitTask@ rescue = Team::TrappedCommander::FactoryTask(u);
			if (rescue !is null) return rescue;
			IUnitTask@ ferry = Team::Ferry::FactoryMakeTask(u);
			if (ferry !is null) return ferry;
		}
        IUnitTask@ t = Team::HeavyTransport::FactoryTask(u);
        if (t !is null) return t;
        @t = TechFlank::Produce(u);
		if (t !is null) return t;
		@t = LolCannonScouts::Produce(u);   // TECH with no AIR: its lolcannon scout package (owner 2026-10-27)
		if (t !is null) return t;
		// Emergency AIR production must reach its role before optional spam.
		if (AirBaseResponse::Emergency() && (UnitHelpers::IsT1AircraftPlant(u.circuitDef.GetName())
			|| UnitHelpers::IsT2AircraftPlant(u.circuitDef.GetName()))) return AirProduction::MakeTask(u);
		// owner, 2026-12-06: Brush Guard / lane reserve well stocked -> T2 vehicle plants build only Jaguar/Salamander/
		// Gladiator (utility, constructors and escorts above still come first) and the gantry takes over (t3_shift.as)
		@t = T3Shift::FactoryMakeTask(u);
		if (t !is null) return t;
		@t = BattleGroupAir::Produce(u);   // D-509: the anti-air escort a battle group is short of
		if (t !is null) return t;
		@t = BattleGroupCrew::Produce(u);  // D-514: the repair bot a battle group is short of
		if (t !is null) return t;
		@t = EcoRecovery::FactoryTask(u);   // owner 2026-12-10: rez bots for a wiped base's wrecks
		if (t !is null) return t;
		@t = RezReplenish::FactoryMakeTask(u);   // owner, 2026-10-26: T1 bot labs keep rez bots up once the army is big
		if (t !is null) return t;
		@t = SeaCoast::Produce(u);
		if (t is null) @t = Spam::FactoryMakeTask(u);   // coastal recovery owns its land labs
		if (t !is null) return t;

		@t = Team::Ferry::FactoryMakeTask(u);      // AIR owes TECH a transport: build it first
		if (t !is null) return t;

		@t = Team::Donation::FactoryMakeTask(u);   // TECH owes a teammate a T2 constructor: build it first
		if (t !is null) return t;

		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.FactoryAiMakeTaskHandler !is null) {
			@t = cfg.FactoryAiMakeTaskHandler(u);
		}
		else {
			@t = aiFactoryMgr.DefaultMakeTask(u);
		}

		return t;
	}

	void AiTaskAdded(IUnitTask@ task)
	{
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if(cfg !is null && cfg.FactoryAiTaskAddedHandler !is null)
			cfg.FactoryAiTaskAddedHandler(task);

		// RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		// if(cfg !is null && cfg.AiTaskAddedHandler !is null)
		// 	cfg.AiTaskAddedHandler(task);
	}

	void AiTaskRemoved(IUnitTask@ task, bool done)
	{
		HeavyWave::RecruitRemoved(task, done);
		T1FactoryLock::TaskRemoved(task, done);   // owner, 2026-12-18: a T1 constructor that ended unbuilt is refunded
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if(cfg !is null && cfg.FactoryAiTaskRemovedHandler !is null)
			cfg.FactoryAiTaskRemovedHandler(task, done);
		// RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		// if(cfg !is null && cfg.AiTaskRemovedHandler !is null)
		// 	cfg.AiTaskRemovedHandler(task, done);
	}

	void AiUnitAdded(CCircuitUnit@ unit, Unit::UseAs usage)
	{
		if (unit is null) {
			GenericHelpers::LogUtil("[FACTORY] AiUnitAdded: unit=<null>", 2);
			return;
		}
		const CCircuitDef@ cdef = unit.circuitDef;
        // Log basic unitdef info on add
        if (cdef is null) {
            GenericHelpers::LogUtil("[TECH] FactoryAiUnitAdded: cdef=<null> id=" + unit.id, 2);
        } else {
            string uname = cdef.GetName();

            string usageStr = "OTHER";
            switch (usage) {
                case Unit::UseAs::BUILDER: usageStr = "BUILDER"; break;
                case Unit::UseAs::FACTORY: usageStr = "FACTORY"; break;
                default: break;
            }

            bool isComm = cdef.IsRoleAny(Unit::Role::COMM.mask);
            int ctorTier = UnitHelpers::GetConstructorTier(cdef);

            GenericHelpers::LogUtil(
                "[TECH] FactoryAiUnitAdded: id=" + unit.id +
                " name=" + uname +
                " usage=" + usageStr +
                " ctorTier=" + ctorTier +
                " isCommander=" + (isComm ? "true" : "false"),
                2
            );
        }

		// Track primary lab references centrally
		// Minimal guard: only assign when this unit is registered as a FACTORY
		if (usage == Unit::UseAs::FACTORY && cdef !is null && UnitHelpers::IsT1BotLab(cdef.GetName()) && Factory::primaryT1BotLab is null) {
			@Factory::primaryT1BotLab = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT1BotLab set to id=" + unit.id, 2);
		}

		if (cdef !is null && UnitHelpers::IsT2BotLab(cdef.GetName()) && !TechFlank::Owns(unit) && Factory::primaryT2BotLab is null) {
			@Factory::primaryT2BotLab = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT2BotLab set to id=" + unit.id, 2);
		}

		// Vehicle labs
		if (cdef !is null && UnitHelpers::IsT1VehicleLab(cdef.GetName()) && Factory::primaryT1VehPlant is null) {
			@Factory::primaryT1VehPlant = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT1VehPlant set to id=" + unit.id, 2);
		}

		if (cdef !is null && UnitHelpers::IsT2VehicleLab(cdef.GetName()) && Factory::primaryT2VehPlant is null) {
			@Factory::primaryT2VehPlant = unit;
			if (T2VehPlantQueuedCount > 0) { T2VehPlantQueuedCount--; }
			GenericHelpers::LogUtil("[FACTORY] primaryT2VehPlant set to id=" + unit.id, 2);
		}

		// Aircraft plants
		if (cdef !is null && UnitHelpers::IsT1AircraftPlant(cdef.GetName()) && Factory::primaryT1AirPlant is null) {
			@Factory::primaryT1AirPlant = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT1AirPlant set to id=" + unit.id, 2);
		}

		if (cdef !is null && UnitHelpers::IsT2AircraftPlant(cdef.GetName()) && Factory::primaryT2AirPlant is null) {
			@Factory::primaryT2AirPlant = unit;
			if (T2AirPlantQueuedCount > 0) { T2AirPlantQueuedCount--; }
			GenericHelpers::LogUtil("[FACTORY] primaryT2AirPlant set to id=" + unit.id, 2);
		}

		// Shipyards
		if (cdef !is null && UnitHelpers::IsT1Shipyard(cdef.GetName()) && Factory::primaryT1Shipyard is null) {
			@Factory::primaryT1Shipyard = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT1Shipyard set to id=" + unit.id, 2);
		}

		if (cdef !is null && UnitHelpers::IsT2Shipyard(cdef.GetName()) && Factory::primaryT2Shipyard is null) {
			@Factory::primaryT2Shipyard = unit;
			if (T2ShipyardQueuedCount > 0) { T2ShipyardQueuedCount--; }
			GenericHelpers::LogUtil("[FACTORY] primaryT2Shipyard set to id=" + unit.id, 2);
		}

		// Hover plants (T1 land and floating variants)
		if (cdef !is null && UnitHelpers::IsT1HoverPlant(cdef.GetName()) && Factory::primaryT1HoverPlant is null) {
			@Factory::primaryT1HoverPlant = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryT1HoverPlant set to id=" + unit.id, 2);
		}

		if (cdef !is null && UnitHelpers::IsFloatingHoverPlant(cdef.GetName()) && Factory::primaryFloatingHoverPlant is null) {
			@Factory::primaryFloatingHoverPlant = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryFloatingHoverPlant set to id=" + unit.id, 2);
		}

		// Seaplane platform
		if (cdef !is null && UnitHelpers::IsSeaplanePlatform(cdef.GetName()) && Factory::primarySeaplanePlatform is null) {
			@Factory::primarySeaplanePlatform = unit;
			GenericHelpers::LogUtil("[FACTORY] primarySeaplanePlatform set to id=" + unit.id, 2);
		}

		// Track all factories and initialize nano count when a factory is added
		if (usage == Unit::UseAs::FACTORY && cdef !is null) {
			string key = "" + unit.id;
			// Register the factory handle
			allFactories.set(key, @unit);
			if (factoryList.findByRef(unit) < 0) factoryList.insertLast(unit);
			T1FactoryLock::FactoryAdded(unit);   // the T2 timer
			// Ensure a nano count entry exists (0 if new)
			int tmp = 0;
			if (!factoryNanoCounts.get(key, tmp)) {
				factoryNanoCounts.set(key, 0);
			}
			GenericHelpers::LogUtil("[FACTORY] Tracked factory id=" + unit.id + " name=" + cdef.GetName(), 3);
		}

		// Experimental gantries (land & water)
		if (cdef !is null && UnitHelpers::IsLandGantry(cdef.GetName()) && Factory::primaryLandGantry is null) {
			@Factory::primaryLandGantry = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryLandGantry set to id=" + unit.id, 2);
		}
		if (cdef !is null && UnitHelpers::IsWaterGantry(cdef.GetName()) && Factory::primaryWaterGantry is null) {
			@Factory::primaryWaterGantry = unit;
			GenericHelpers::LogUtil("[FACTORY] primaryWaterGantry set to id=" + unit.id, 2);
		}

		// Decrement T2 Bot Lab queued if a T2 bot lab completes registration
		if (cdef !is null && UnitHelpers::IsT2BotLab(cdef.GetName())) {
			if (T2BotLabQueuedCount > 0) { T2BotLabQueuedCount--; }
		}
		// Energy builds: decrement queued counts if fusions arrive here
		if (cdef !is null) {
			string n = cdef.GetName();
			array<string> f = UnitHelpers::GetAllFusionReactors();
			for (uint i = 0; i < f.length(); ++i) { if (f[i] == n) { if (FusionQueuedCount > 0) FusionQueuedCount--; break; } }
			array<string> af = UnitHelpers::GetAllAdvancedFusionReactors();
			for (uint j = 0; j < af.length(); ++j) { if (af[j] == n) { if (AdvancedFusionQueuedCount > 0) AdvancedFusionQueuedCount--; break; } }
		}
		// const CCircuitDef@ cdef = unit.circuitDef;

		// if (usage == Unit::UseAs::FACTORY){
		// 	//GenericHelpers::LogUtil("FACTORY::AiUnitAdded:" + unit.GetId(), 2);

		// 	if (userData[cdef.id].attr & Attr::T3 != 0) {
		// 		// if (ai.teamId != ai.GetLeadTeamId()) then this change affects only target selection,
		// 		// while threatmap still counts "ignored" here units.
		// 		array<string> spam = {"armpw", "corak", "armflea", "armfav", "corfav"};
		// 		for (uint i = 0; i < spam.length(); ++i)
		// 			ai.GetCircuitDef(spam[i]).SetIgnore(true);
		// 	}
			
		// 	const array<Opener::SO>@ opener = Opener::GetOpener(cdef);
		// 	if (opener is null)
		// 		return;

		// 	const AIFloat3 pos = unit.GetPos(ai.frame);
		// 	for (uint i = 0, icount = opener.length(); i < icount; ++i) {
		// 		CCircuitDef@ buildDef = aiFactoryMgr.GetRoleDef(cdef, opener[i].role);
		// 		if ((buildDef is null) || !buildDef.IsAvailable(ai.frame))
		// 			continue;

		// 		Task::Priority priority;
		// 		Task::RecruitType recruit;
		// 		if (opener[i].role == Unit::Role::BUILDER.type) {
		// 			priority = Task::Priority::NORMAL;
		// 			recruit  = Task::RecruitType::BUILDPOWER;
		// 		} else {
		// 			priority = Task::Priority::HIGH;
		// 			recruit  = Task::RecruitType::FIREPOWER;
		// 		}
		// 		for (uint j = 0, jcount = opener[i].count; j < jcount; ++j)
		// 			aiFactoryMgr.Enqueue(TaskS::Recruit(recruit, priority, buildDef, pos, 64.f));
		// 	}
		// }

		// if (usage == Unit::UseAs::BUILDER || cdef.IsRoleAny(Unit::Role::COMM.mask)) {
			
		// 	if (usage != Unit::UseAs::BUILDER || cdef.IsRoleAny(Unit::Role::COMM.mask))
		// 		return;

		// 	// constructor with BASE attribute is assigned to tasks near base
		// 	if (cdef.costM < 200.f) {
		// 		if (energizer1 is null
		// 			&& (uint(cdef.count) > aiMilitaryMgr.GetGuardTaskNum() || cdef.IsAbleToFly()))
		// 		{
		// 			@energizer1 = unit;
		// 			unit.AddAttribute(Unit::Attr::BASE.type);
		// 		}
		// 	} else {
		// 		if (energizer2 is null) {
		// 			@energizer2 = unit;
		// 			unit.AddAttribute(Unit::Attr::BASE.type);
		// 		}
		// 	}
		// }

		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.FactoryAiUnitAdded !is null) {
			cfg.FactoryAiUnitAdded(unit, usage);
		}

	}

	void AiUnitRemoved(CCircuitUnit@ unit, Unit::UseAs usage)
	{
		if (unit is null) 
            return;
		GenericHelpers::LogUtil("Enter FactoryAiUnitRemoved", 4);
		Spam::OnFactoryRemoved(unit);   // drop the factory spam route
		IdleReclaim::UnitRemoved(unit); // a lost lab marks a wreck site
		GantryFallback::Forget(unit);
		HeavyWave::FactoryRemoved(unit);
		T1FactoryLock::FactoryRemoved(unit);
		// Clear lab references when a lab dies
		if (Factory::primaryT1BotLab is unit){ @Factory::primaryT1BotLab = null; }
		if (Factory::primaryT2BotLab is unit){ @Factory::primaryT2BotLab = null; }
		if (Factory::primaryT1VehPlant is unit){ @Factory::primaryT1VehPlant = null; }
		if (Factory::primaryT2VehPlant is unit){ @Factory::primaryT2VehPlant = null; }
		if (Factory::primaryT1AirPlant is unit){ @Factory::primaryT1AirPlant = null; }
		if (Factory::primaryT2AirPlant is unit){ @Factory::primaryT2AirPlant = null; }
		if (Factory::primaryT1Shipyard is unit){ @Factory::primaryT1Shipyard = null; }
		if (Factory::primaryT2Shipyard is unit){ @Factory::primaryT2Shipyard = null; }
		if (Factory::primaryT1HoverPlant is unit){ @Factory::primaryT1HoverPlant = null; }
		if (Factory::primaryFloatingHoverPlant is unit){ @Factory::primaryFloatingHoverPlant = null; }
		if (Factory::primarySeaplanePlatform is unit){ @Factory::primarySeaplanePlatform = null; }
		if (Factory::primaryLandGantry is unit){ @Factory::primaryLandGantry = null; }
		if (Factory::primaryWaterGantry is unit){ @Factory::primaryWaterGantry = null; }
		   
		// Remove factory from tracking maps if it was a factory
		if (usage == Unit::UseAs::FACTORY) {
			string key = "" + unit.id;
			allFactories.delete(key);
			{
				const int at = factoryList.findByRef(unit);
				if (at >= 0) factoryList.removeAt(uint(at));
			}
			factoryNanoCounts.delete(key);
			GenericHelpers::LogUtil("[FACTORY] Untracked factory id=" + unit.id, 3);
		}
		
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;
		if (cfg !is null && cfg.FactoryAiUnitRemoved !is null) {
			cfg.FactoryAiUnitRemoved(unit, usage);
		}
	}

	void AiLoad(IStream& istream)
	{
	}

	void AiSave(OStream& ostream)
	{
	}

	/*
	* New factory switch condition; switch event is also based on eco + caretakers.
	*/
	bool AiIsSwitchTime(int lastSwitchFrame)
	{
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;

		// Delegate to the role handler if present, else the shared default;
		// returning false here stopped factory switching whenever RoleCfg was
		// not yet resolved.
		bool isSwitchTime;
		if (cfg !is null && cfg.AiIsSwitchTimeHandler !is null) {
			isSwitchTime = cfg.AiIsSwitchTimeHandler(lastSwitchFrame);
		} else {
			isSwitchTime = RoleConfigs::DefaultAiIsSwitchTime(lastSwitchFrame);
		}

		if (isSwitchTime) {
			GenericHelpers::LogUtil("Factory switch due (role=" + Global::AISettings::Role + ")", 2);
		}

		return isSwitchTime;
	}

	bool AiIsSwitchAllowed(CCircuitDef@ facDef)
	{
		RoleConfig@ cfg = (Global::profileController is null) ? null : Global::profileController.RoleCfg;

		bool assistRequired = false;
		// NOTE: AngelScript does not zero locals and only diagnoses uninitialised
		//       *globals*, so this must be initialised explicitly.
		bool ok = false;

		// Inputs for the decision
		const float armyCost = aiMilitaryMgr.armyCost;
		const int factoryCount = aiFactoryMgr.GetFactoryCount();
		const float metalCurrent = aiEconomyMgr.metal.current;

		if (cfg !is null && cfg.AiIsSwitchAllowedHandler !is null) {
			ok = cfg.AiIsSwitchAllowedHandler(facDef, armyCost, factoryCount, metalCurrent, assistRequired);
		} else {
			ok = RoleConfigs::DefaultAiIsSwitchAllowed(facDef, armyCost, factoryCount, metalCurrent, assistRequired);
		}

		// Reflect assist decision into managers
		aiFactoryMgr.isAssistRequired = assistRequired;

		GenericHelpers::LogUtil("Factory switch allowed=" + ok + " assist=" + assistRequired + " fac=" + facDef.GetName(), 2);

		return ok;
	}

	// Queued-state predicates (counts > 0)
	bool IsT2LabBuildQueued()      { return T2BotLabQueuedCount > 0; }
	bool IsT2VehPlantBuildQueued() { return T2VehPlantQueuedCount > 0; }
	bool IsT2AirPlantBuildQueued() { return T2AirPlantQueuedCount > 0; }
	bool IsT2ShipyardBuildQueued() { return T2ShipyardQueuedCount > 0; }

	/* --- Utils --- */

	// Removed MakeSwitchLimit; each role config owns MakeSwitchInterval

	// Helper: return commander position if present, else a sentinel AIFloat3(-1,0,0)
	AIFloat3 _CommanderPosOrSentinel()
	{
		CCircuitUnit@ com = Builder::GetCommander();
		if (com is null) {
			GenericHelpers::LogUtil("[FACTORY] Commander is null; returning sentinel position (-1,0,0)", 4);
			return AIFloat3(-1.0f, 0.0f, 0.0f);
		}
		return com.GetPos(ai.frame);
	}

	// Position getters: return lab position or commander position when absent (fallback to sentinel if no commander)
	AIFloat3 GetT1BotLabPos()
	{
		return (Factory::primaryT1BotLab is null) ? _CommanderPosOrSentinel() : Factory::primaryT1BotLab.GetPos(ai.frame);
	}

	AIFloat3 GetT2BotLabPos()
	{
		return (Factory::primaryT2BotLab is null) ? _CommanderPosOrSentinel() : Factory::primaryT2BotLab.GetPos(ai.frame);
	}

	AIFloat3 GetT1AirPlantPos()
	{
		return (Factory::primaryT1AirPlant is null) ? _CommanderPosOrSentinel() : Factory::primaryT1AirPlant.GetPos(ai.frame);
	}

	AIFloat3 GetT1ShipyardPos()
	{
		return (Factory::primaryT1Shipyard is null) ? _CommanderPosOrSentinel() : Factory::primaryT1Shipyard.GetPos(ai.frame);
	}

	AIFloat3 GetT2ShipyardPos()
	{
		return (Factory::primaryT2Shipyard is null) ? _CommanderPosOrSentinel() : Factory::primaryT2Shipyard.GetPos(ai.frame);
	}

	// Master: return the first available factory position in priority order.
	// Priority: T2 Air -> T2 Bot -> T2 Vehicle -> T2 Ship -> T1 Air -> T1 Bot -> T1 Vehicle -> T1 Ship.
	// Fallback: commander position; if no commander, sentinel AIFloat3(-1,0,0).
	// Return the preferred factory unit itself using the same priority order.
	CCircuitUnit@ GetPreferredFactory()
	{
		// Always prefer gantries if available
		if (Factory::primaryLandGantry  !is null) return Factory::primaryLandGantry;
		if (Factory::primaryWaterGantry !is null) return Factory::primaryWaterGantry;

		// T2 labs first
		if (Factory::primaryT2Shipyard !is null) return Factory::primaryT2Shipyard;
		if (Factory::primaryT2AirPlant !is null) return Factory::primaryT2AirPlant;
		if (Factory::primaryT2VehPlant !is null) return Factory::primaryT2VehPlant;
		if (Factory::primaryT2BotLab   !is null) return Factory::primaryT2BotLab;

		// Prefer seaplane platform ahead of hover plants for sea-biased expansions
		if (Factory::primarySeaplanePlatform !is null) return Factory::primarySeaplanePlatform;

		// Hover plants next
		if (Factory::primaryFloatingHoverPlant !is null) return Factory::primaryFloatingHoverPlant;
		if (Factory::primaryT1HoverPlant !is null) return Factory::primaryT1HoverPlant;

		// T1 labs
		if (Factory::primaryT1AirPlant !is null) return Factory::primaryT1AirPlant;
		if (Factory::primaryT1BotLab   !is null) return Factory::primaryT1BotLab;
		if (Factory::primaryT1VehPlant !is null) return Factory::primaryT1VehPlant;
		if (Factory::primaryT1Shipyard !is null) return Factory::primaryT1Shipyard;

		return null;
	}

	// Overload: choose preferred factory anchor given a default fallback position
	AIFloat3 GetPreferredFactoryPos(const AIFloat3 &in defaultPos)
	{
		CCircuitUnit@ preferred = GetPreferredFactory();
		return (preferred is null) ? defaultPos : preferred.GetPos(ai.frame);
	}

	// Compatibility: no-arg version forwards commander/sentinel default
	AIFloat3 GetPreferredFactoryPos()
	{
		return GetPreferredFactoryPos(_CommanderPosOrSentinel());
	}

	// --- Nano helpers ---
	// Determine the nano capacity for a given factory def
	int _GetNanoCapacityForFactoryDef(const CCircuitDef@ d)
	{
		if (d is null) return 0;
		string n = d.GetName();
		if (UnitHelpers::IsLandGantry(n) || UnitHelpers::IsWaterGantry(n)) return MaxNanosPerGantry;
		// T2 classes with special-case for shipyards
		if (UnitHelpers::IsT2Shipyard(n)) {
			return MaxNanosPerT2Shipyard;
		}
		if (UnitHelpers::IsT2BotLab(n) || UnitHelpers::IsT2VehicleLab(n) || UnitHelpers::IsT2AircraftPlant(n) || UnitHelpers::IsSeaplanePlatform(n)) {
			return MaxNanosPerT2Factory;
		}
		// T1 classes (bot/veh/air/ship/hover)
		return MaxNanosPerT1Factory;
	}

	int _GetNanoCount(CCircuitUnit@ u)
	{
		if (u is null) return 0;
		string key = "" + u.id;
		// exists() first: a failed get leaves `cnt` undefined, not 0, so a
		// factory with no entry yet reported a junk nano count.
		if (!factoryNanoCounts.exists(key)) return 0;
		int cnt = 0;
		factoryNanoCounts.get(key, cnt);
		return cnt;
	}

	void _SetNanoCount(CCircuitUnit@ u, int cnt)
	{
		if (u is null) return;
		string key = "" + u.id;
		factoryNanoCounts.set(key, cnt);
	}

	// Choose a factory that still needs nanos by priority: Gantry > T2 > T1
	CCircuitUnit@ SelectFactoryNeedingNano(int excludeFirst = -1, int excludeSecond = -1)
	{
		CCircuitUnit@ best = null;
		int bestCount = NanoSelectionInitHigh;

		array<string>@ keys = allFactories.getKeys();
		if (keys is null) return null;

		// Helper lambda-like via local function objects is not supported; do two passes per priority bucket
		// Pass 1: Gantries
		for (uint i = 0; i < keys.length(); ++i) {
			CCircuitUnit@ f = null; if (!allFactories.get(keys[i], @f) || f is null) continue;
			if (f.id == excludeFirst || f.id == excludeSecond) continue;
			const CCircuitDef@ d = f.circuitDef; if (d is null) continue;
			string n = d.GetName();
			bool isGantry = UnitHelpers::IsLandGantry(n) || UnitHelpers::IsWaterGantry(n);
			if (!isGantry) continue;
			int cap = _GetNanoCapacityForFactoryDef(d);
			int cur = _GetNanoCount(f);
			if (cur < cap && cur < bestCount) { @best = f; bestCount = cur; }
		}
		if (best !is null) return best;

		// Pass 2: T2
		for (uint i = 0; i < keys.length(); ++i) {
			CCircuitUnit@ f = null; if (!allFactories.get(keys[i], @f) || f is null) continue;
			if (f.id == excludeFirst || f.id == excludeSecond) continue;
			const CCircuitDef@ d = f.circuitDef; if (d is null) continue;
			string n = d.GetName();
			bool isT2 = (UnitHelpers::IsT2BotLab(n) || UnitHelpers::IsT2VehicleLab(n) || UnitHelpers::IsT2AircraftPlant(n) || UnitHelpers::IsT2Shipyard(n) || UnitHelpers::IsSeaplanePlatform(n));
			if (!isT2) continue;
			int cap = _GetNanoCapacityForFactoryDef(d);
			int cur = _GetNanoCount(f);
			if (cur < cap && cur < bestCount) { @best = f; bestCount = cur; }
		}
		if (best !is null) return best;

		// Pass 3: T1 and others
		for (uint i = 0; i < keys.length(); ++i) {
			CCircuitUnit@ f = null; if (!allFactories.get(keys[i], @f) || f is null) continue;
			if (f.id == excludeFirst || f.id == excludeSecond) continue;
			const CCircuitDef@ d = f.circuitDef; if (d is null) continue;
			int cap = _GetNanoCapacityForFactoryDef(d);
			int cur = _GetNanoCount(f);
			if (cur < cap && cur < bestCount) { @best = f; bestCount = cur; }
		}

		return best;
	}

	// Queue a nano for a specific factory; increments its nano count on success
	IUnitTask@ EnqueueNanoForFactory(CCircuitUnit@ factoryUnit, Task::Priority prio = Task::Priority::NORMAL)
	{
		if (factoryUnit is null || factoryUnit.circuitDef is null) return null;
		const CCircuitDef@ d = factoryUnit.circuitDef;
		int cap = _GetNanoCapacityForFactoryDef(d);
		int cur = _GetNanoCount(factoryUnit);
		if (cur >= cap) {
			GenericHelpers::LogUtil("[FACTORY] EnqueueNanoForFactory: cap reached for id=" + factoryUnit.id + " cap=" + cap + " cur=" + cur, 3);
			return null;
		}
		string name = d.GetName();
		string side = UnitHelpers::GetSideForUnitName(name);
		AIFloat3 pos = factoryUnit.GetPos(ai.frame);
		// Choose naval vs land caretaker based on factory terrain (covers shipyards, seaplane, floating hover, amphib complexes, water gantry)
		bool isWaterFactory = UnitHelpers::FactoryIsWater(name);
		IUnitTask@ t = null;
		if (isWaterFactory) {
			@t = Builder::EnqueueT1NavalNano(side, pos, /*shake*/ SQUARE_SIZE * 24, /*timeout*/ 300 * SECOND);
		} else {
			@t = Builder::EnqueueT1Nano(side, pos, /*shake*/ SQUARE_SIZE * 24, /*timeout*/ 300 * SECOND, prio);
		}
		if (t !is null) {
			_SetNanoCount(factoryUnit, cur + 1);
			GenericHelpers::LogUtil("[FACTORY] Enqueued " + (isWaterFactory ? "naval " : "") + "nano for id=" + factoryUnit.id + " name=" + name + " newCount=" + (cur + 1) + "/" + cap, 2);
		}
		return t;
	}

	// Enqueue a batch of signature experimental units from a gantry based on side
	// Returns the last enqueued task or null if unavailable. Early-window
	// behaviour, unchanged: the side's signature heavy only.
	IUnitTask@ EnqueueGantrySignatureBatch(CCircuitUnit@ gantry, const string &in side, int count = 5, Task::Priority prio = Task::Priority::HIGH)
	{
		const string heavyName = UnitHelpers::GetGantrySignatureUnitForSide(side);
		if (heavyName.length() == 0) {
			GenericHelpers::LogUtil("[FACTORY] Gantry signature unit unresolved for side='" + side + "'", 2);
			return null;
		}
		array<string> candidates = {heavyName};
		return EnqueueGantryBatchFrom(gantry, candidates, count, prio);
	}

	// D-287: the first candidate this gantry can build and whose cap allows one
	// more. A map cap (armthor = 0 on three water maps) makes IsAvailable false,
	// so the next candidate is taken; no cap is raised here. O(candidates) per
	// gantry ask (one ask per finished batch); no allocation beyond the recruits.
	IUnitTask@ EnqueueGantryBatchFrom(CCircuitUnit@ gantry, const array<string>& in candidates, int count = 5, Task::Priority prio = Task::Priority::HIGH)
	{
		if (gantry is null) return null;
		const CCircuitDef@ facDef = gantry.circuitDef; if (facDef is null) return null;
		CCircuitDef@ heavyDef = null;
		int picked = -1;
		for (uint i = 0; i < candidates.length(); ++i) {
			CCircuitDef@ candidate = ai.GetCircuitDef(candidates[i]);
			if (candidate is null) {
				GenericHelpers::LogUtil("[FACTORY] Gantry candidate missing def: '" + candidates[i] + "'", 3);
				continue;
			}
			// The factory's own build options decide (armshltxuw cannot build armthor)
			if (!facDef.CanBuild(candidate)) {
				GenericHelpers::LogUtil("[FACTORY] Gantry candidate not buildable by " + facDef.GetName() + ": '" + candidates[i] + "'", 3);
				continue;
			}
			if (!candidate.IsAvailable(ai.frame)) {
				GenericHelpers::LogUtil("[FACTORY] Gantry candidate not available now: '" + candidates[i] + "'", 3);
				continue;
			}
			@heavyDef = candidate;
			picked = int(i);
			break;
		}
		if (heavyDef is null) {
			GenericHelpers::LogUtil("[FACTORY] Gantry batch selection failed at " + facDef.GetName() + " (all " + candidates.length() + " candidates unavailable)", 2);
			return null;
		}
		const AIFloat3 pos = gantry.GetPos(ai.frame);
		IUnitTask@ last = null;
		const int n = (count < 1 ? 1 : count);
		for (int i = 0; i < n; ++i) {
			@last = aiFactoryMgr.Enqueue(
				TaskS::Recruit(Task::RecruitType::FIREPOWER, prio, heavyDef, pos, 64.f)
			);
		}
		lastGantryBatchUnit = heavyDef.GetName();   // read by the caller's level-1 trace
		lastGantryBatchIndex = picked;               // position in candidates: a rotation with repeats tracks this, not the name
		GenericHelpers::LogUtil("[FACTORY] Gantry enqueued x" + n + " '" + lastGantryBatchUnit + "' from " + facDef.GetName(), 2);
		return last;
	}
	string lastGantryBatchUnit;   // the unit of the last successful EnqueueGantryBatchFrom
	int lastGantryBatchIndex = -1; // its index in the candidates passed in

}  // namespace Factory
