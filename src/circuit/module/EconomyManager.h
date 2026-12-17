/*
 * EconomyManager.h
 *
 *  Created on: Sep 5, 2014
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_MODULE_ECONOMYMANAGER_H_
#define SRC_CIRCUIT_MODULE_ECONOMYMANAGER_H_

#include "resource/EnergyState.h"
#include "module/Module.h"
#include "util/AvailList.h"
#include "resource/MetalField.h"
#include "resource/MexTerritory.h"

#include "AIFloat3.h"

#include <set>
#include <map>
#include <vector>
#include <memory>
#include <cstdint>
#include <functional>
#include <string>
#include <unordered_map>
#include <unordered_set>

namespace springai {
	class Resource;
	class Economy;
}

namespace circuit {

#define INCOME_SAMPLES	5
#define HIDDEN_STORAGE	.0f

extern const char* RES_NAME_METAL;
extern const char* RES_NAME_ENERGY;

class IBuilderTask;
class IMainJob;
class CBFactoryTask;
class CEnergyGrid;

class CEconomyManager final: public IModule {
public:
	friend class CEconomyScript;

	struct SEnergyCond {
		float score = -1.f;
		float metalIncome = -1.f;  // condition
		float energyIncome = -1.f;  // condition
		int limit = 0;
	};
	struct SSideInfo {
		CCircuitDef* mexDef;
		CCircuitDef* geoDef;
		CCircuitDef* defaultDef;
	};

	CEconomyManager(CCircuitAI* circuit);
	virtual ~CEconomyManager();

	void InitHandlers();
	void InitEconomyScores();
private:
	void ReadConfig(float& outMinEInc);
	void InitMetalField();
	void Init();

public:
	virtual int UnitCreated(CCircuitUnit* unit, CCircuitUnit* builder) override;
	virtual int UnitFinished(CCircuitUnit* unit) override;
	virtual int UnitDamaged(CCircuitUnit* unit, CEnemyInfo* attacker) override;
	virtual int UnitDestroyed(CCircuitUnit* unit, CEnemyInfo* attacker) override;

	springai::Resource* GetMetalRes() const { return metalRes; }
	springai::Resource* GetEnergyRes() const { return energyRes; }
	CEnergyGrid* GetEnergyGrid() const { return energyGrid; }
	float GetClusterRange() const { return clusterRange; }
	float GetPylonRange() const { return pylonRange; }
	float GetMetalMake(CCircuitDef* cdef) const;  // script
	float GetEnergyMake(CCircuitDef* cdef) const;  // script
	float GetEnergyUse(CCircuitDef* cdef) const;  // script: converter consumption
	bool IsMetalMap() const { return metalMap; }
	bool IsMetalConverter(const CCircuitDef* cdef) const;
	int GetFieldMexCount(const springai::AIFloat3& center, float radius) const;
	float GetFieldYield(CCircuitDef* def, const springai::AIFloat3& pos);
	IBuilderTask* EnqueueFieldMex(CCircuitUnit* builder, const springai::AIFloat3& center, float radius);
	IBuilderTask* EnqueueFieldUpgrade(CCircuitUnit* builder, const springai::AIFloat3& center, float radius);
	IBuilderTask* EnqueueMexUpgrade(CCircuitUnit* builder, CCircuitUnit* target);
	IBuilderTask* EnqueueLocalMexUpgrade(CCircuitUnit* builder, float radius);
	bool ClaimFieldSite(metal_field::Key& key, CCircuitDef* def, const springai::AIFloat3& pos, int targetId = -1);
	bool OwnsFieldSite(metal_field::Key key) const;
	void ReleaseFieldSite(metal_field::Key key);
	bool SyncFieldUnits();
	int GetEffectiveUnitLimit() const;
	int GetMexSpotCountWithin(CCircuitUnit* builder, const springai::AIFloat3& center, float radius, int maxSpots);
	// D-086: the centroid of the maxSpots metal spots nearest center within radius
	// (0 = all); center itself when there is none. Known from the map at setup.
	springai::AIFloat3 GetMexCentroidWithin(const springai::AIFloat3& center, float radius, int maxSpots) const;

	// D-106: the latest economic state of every allied team (human or AI), kept
	// per team from the ally team's list (CAllyTeam::GetTeamIds, our own team
	// excluded) and refreshed on demand before a decision that needs it
	enum class TeamEcoField: int { CURRENT = 0, STORAGE, INCOME, USAGE, PULL, SHARE, SENT, RECEIVED, EXCESS, FREE, _SIZE_ };
	struct STeamRes {
		float v[static_cast<int>(TeamEcoField::_SIZE_)] = {};
	};
	struct STeamEco {
		int teamId = -1;
		int frame = -1;   // the frame of the last update, -1 never
		bool alive = false;   // metal income above 0 (the engine has no dead-team query for an AI)
		STeamRes metal, energy;
	};
	bool UpdateTeamEconomy(int teamId);   // false: not an ally, or our own team
	int UpdateAllTeamEconomy();           // how many teammates were updated
	int GetAllyTeamCount();               // teammates, our own team excluded
	int GetAllyTeamIdAt(int index);       // -1 out of range
	float GetTeamEco(int teamId, int resource, int field) const;   // resource 0 metal, 1 energy; -1 unknown
	int GetTeamEcoFrame(int teamId) const;
	bool IsTeamAlive(int teamId) const;
	bool SendResourceTo(int resource, float amount, int teamId);   // resource 0 metal, 1 energy
	// our own economy's fields the script lacked (D-106)
	float GetOwnEco(int resource, int field);
	int GetClaimedMexCountWithin(CCircuitUnit* builder, const springai::AIFloat3& center, float radius, int maxSpots);
	// D-357: an optional caller predicate narrows the candidate spots (the FRONT
	// commander's corridor window); an empty predicate is the exact old path.
	using MexAccept = std::function<bool(const springai::AIFloat3&)>;
	IBuilderTask* EnqueueMexWithin(CCircuitUnit* builder, const springai::AIFloat3& center, float radius, int maxSpots, bool allyAware = false, const std::vector<springai::AIFloat3>& excluded = {}, const MexAccept& accept = {});
	// The dry form of EnqueueMexWithin's new-spot admission: open, reachable,
	// allowed, buildable spots the builder could be offered now; no claim is made.
	int CountOpenMexWithin(CCircuitUnit* builder, const springai::AIFloat3& center, float radius, bool allyAware, const MexAccept& accept = {});
	// D-357: a FRONT ally's published coverage corridor (its lane polyline and
	// half-width). Clusters inside it are that ally's lane clusters during the
	// land window (resource/MexTerritory.h rule 2); an empty polyline clears it.
	struct SMexCorridor {
		std::vector<springai::AIFloat3> points;
		float halfWidth = 384.f, length = 0.f;
	};
	void SetMexCorridor(int team, const std::vector<springai::AIFloat3>& points, float halfWidth);
	// Owner 2026-12-16 (sea-lane islands): the map's SEA start spots, both sides.
	// A dry spot on an island no walking unit reaches, within laneDistance of
	// the sea lane between an allied SEA seat's harbour and an enemy SEA spot,
	// is that seat's all game (rule SEA_LANE); capture gives it there. Empty
	// spots or laneDistance <= 0 switch it off. maxIsland (elmos squared, 0 = no
	// cap) leaves bigger islands to the other rules (Erebos Lakes' centre, 4.9M).
	// More than maxSpots lane islands (0 = no cap) marks an archipelago: off.
	void SetMexSeaLane(const std::vector<springai::AIFloat3>& seaSpots, float laneDistance, float slack, float homeRadius, float maxIsland, int maxSpots, bool archipelago = false, int mirror = -1);
	// Owner 2026-12-17 (Serene Caldera): island spots this close to these points (the AIR starts) stay out of the rule.
	void SetMexSeaLaneKeep(const std::vector<springai::AIFloat3>& points, float radius);
	int MexSeaLaneSpotCount() const { return mexSeaLaneSpots; }
	// D-072: a metal spot belongs to the team whose start position is nearest
	// to it; the script feeds the allies' starts (the roster) and the ally-aware
	// mex enqueue leaves the others' spots alone.
	void ClearAllyStarts() { allyStarts.clear(); allyStartTeams.clear(); }
	// team -1: an older caller without the team id; the spot is then refused
	// as before and never captured (no recipient to give it to).
	void AddAllyStart(const springai::AIFloat3& pos, int team = -1) { allyStarts.push_back(pos); allyStartTeams.push_back(team); }
	bool IsOwnSpot(const springai::AIFloat3& pos);
	// D-387: capture for the owner. With capture on, a spot another allied
	// claimant owns is admitted for any builder; the finished extractor is
	// given to that owner (MexBuilt). Ownership still names the recipient.
	void SetMexCapture(bool enabled) { mexCaptureEnabled = enabled; }
	bool IsMexCaptureEnabled() const { return mexCaptureEnabled; }
	// The spot's owner team under the active rule, ignoring our in-flight
	// precedence: -1 nobody, -2 an ally whose team is unknown.
	int MexOwnerTeam(const springai::AIFloat3& pos);
	// The ally a new extractor here is built for, or -1 when we keep it.
	int MexCaptureOwner(const springai::AIFloat3& pos);
	// Ours, unowned, or capturable: the admission every mex order checks.
	bool IsMexSpotAdmissible(const springai::AIFloat3& pos) { return IsOwnSpot(pos) || MexCaptureOwner(pos) >= 0; }
	// A new extractor (BuildType::MEX, not an upgrade) finished: give it to
	// its spot's owner one frame later when capture names one.
	void MexBuilt(CCircuitUnit* unit);
	void SetMexOwnership(bool enabled, float seconds);
	void SetMexAllyStart(int team, const springai::AIFloat3& pos, int commander);
	bool CanReachMex(CCircuitUnit* builder, const springai::AIFloat3& pos);
	// Mex safety (owner 2026-11-02): a T1/T2 constructor commits to a mex or
	// mex upgrade only where its own threat layer is clear and no known enemy
	// armed structure (seen or a ghost not yet seen empty) reaches the spot.
	// Commanders are exempt. why (optional): 1 threat map, 2 enemy porc.
	bool IsMexSpotSafe(CCircuitUnit* builder, const springai::AIFloat3& pos, int* why = nullptr);
	// Log a refusal at most every 10 s per builder kind (diagnostic).
	void LogMexUnsafe(CCircuitUnit* builder, const springai::AIFloat3& pos, int why, const char* where, const char* kind = "MEX");
	// Construction vehicle porc safety (owner 2026-11-04): a T1/T2 construction
	// vehicle (economy.con_porc_safety.units) takes no build, repair, guard or
	// reclaim job whose spot lies in reach of a known enemy armed structure
	// (seen, or a ghost not yet seen empty) - the porc list of mex safety.
	bool IsConPorcGuarded(const CCircuitUnit* unit);
	// Distance from pos to the nearest porc reach edge (negative: inside a
	// reach). +inf without porc. Refreshes the porc list at most once a second.
	float EnemyPorcClearance(const springai::AIFloat3& pos);
	// Same, skipping the porc whose definition `skip` accepts (drone AA: carriers).
	float EnemyPorcClearance(const springai::AIFloat3& pos, const std::function<bool (CCircuitDef*)>& skip);
	// Rez bot porc keep-out (owner 2026-11-15): a rez bot
	// (economy.rez_porc_keepout.units, default armrectr cornecro legrezbot)
	// takes no reclaim or resurrect target, and walks no straight path to one,
	// deeper than range_fraction (0.9) of the weapon range of a known enemy
	// armed structure (seen, or a ghost not yet seen empty). Rez bots count as
	// porc guarded, so every construction vehicle check applies to them too,
	// with this keep-out in place of reach + porc_margin.
	bool IsRezPorcGuarded(const CCircuitUnit* unit);
	// IsConPorcGuarded || IsRezPorcGuarded
	bool IsPorcGuarded(const CCircuitUnit* unit);
	// The clearance for this unit: the rez keep-out for a rez bot, the porc
	// reach for a construction vehicle, +inf for any other unit.
	float EnemyPorcClearance(const CCircuitUnit* unit, const springai::AIFloat3& pos);
	// Porc guarded units (rez bots; since 2026-11-18 construction vehicles and
	// T2 cons too): the straight leg from `from` to `to` cuts a keep-out disc.
	// A disc that already holds `from` is skipped (the unit may walk out of it).
	// extra: elmos added to every disc (a rez bot picking a new job, owner 2026-12-12).
	bool IsPorcPathBlocked(const CCircuitUnit* unit, const springai::AIFloat3& from, const springai::AIFloat3& to, float extra = 0.f);
	// Owner 2026-12-12 (King's Assault, min 12: ~9 rez bots of two FRONTs idle, re-ordered and
	// interrupted for seconds at a time): the enemy-sight discs move every second, so a job just
	// outside one was taken, refused on the next update (patrol fallback), and taken again.
	// A rez bot picking a job needs pick_margin of clearance (path included), and skips for
	// refuse_seconds any spot within refuse_radius of one it was pulled off. Others: the plain check.
	bool IsPorcPickBlocked(const CCircuitUnit* unit, const springai::AIFloat3& from, const springai::AIFloat3& at);
	void NotePorcRefused(const CCircuitUnit* unit, const springai::AIFloat3& spot);
	bool IsPorcRefused(const CCircuitUnit* unit, const springai::AIFloat3& spot);
	// Porc guarded units: the unit stands inside a keep-out disc; moves it out
	// (150 past the edge, away from the porc whose disc it is deepest in).
	bool MoveOutOfPorc(CCircuitUnit* unit);
	// Owner 2026-11-18: a point `extra` past the keep-out edge of every known
	// enemy porc whose disc holds pos (away from the deepest; toward our start
	// when on top of it). unit null: reach (range + porc_margin). False: pos
	// lies in no disc.
	bool PorcEscapePoint(const CCircuitUnit* unit, const springai::AIFloat3& pos, float extra, springai::AIFloat3& out);
	void LogConPorc(const CCircuitUnit* unit, const springai::AIFloat3& pos, const char* where, const char* what);
	// D-465: a geothermal vent no claimant ground start reaches (build stance, 3D).
	bool IsGeoAirOnly(const springai::AIFloat3& pos);
	// D-488: forward vents (a fortified geo there reaches mid map or beyond),
	// chosen by script (ForwardGeo) once per match; empty when no role sets them.
	void SetGeoForward(int spot, bool value);
	bool IsGeoForward(int spot) const;
	int GeoSpotAt(const springai::AIFloat3& pos) const;  // vent within GEO_PLANT_RADIUS, or -1
	// D-488: our finished geo plant standing on a vent, or nullptr.
	CCircuitUnit* OwnGeoAt(int spot) const;
	// D-488: the plant's energy can go: not stalling, and income without it still covers the pull.
	bool CanSpareGeo(CCircuitUnit* plant);
	// D-488: where def can go at a vent. A geo stacks on the plant below only
	// with the yardmaps aligned, so a standing plant's own position is tried
	// first, then the vent; the first facing the engine accepts. false: refused.
	bool FindGeoSite(CCircuitDef* def, int spot, springai::AIFloat3& site, int& facing) const;
	// D-488: whether def can be ordered at a forward vent for builder, as a
	// GeoFortify code; site and facing are set for READY.
	enum class GeoFortify : int { READY = 0, BUILT, ALLY, UNREACHABLE, BUSY, REFUSED_PLANT, REFUSED, UNAVAILABLE, ENEMY };
	// frameOut (optional): our own unfinished fortified frame at the vent, set
	// with READY when the order is to resume it (owner 2026-12-06).
	GeoFortify CheckGeoFortify(CCircuitUnit* builder, CCircuitDef* def, int spot, float maxThreat,
			springai::AIFloat3& site, int& facing, CCircuitUnit** frameOut = nullptr);
	// The fortified geo order for a READY vent; frameUnit: the frame it resumes.
	IBuilderTask* EnqueueGeoFortify(CCircuitDef* def, int spot, const springai::AIFloat3& site, int facing,
			CCircuitUnit* frameUnit);
	bool IsMexExpansionAllowed(const springai::AIFloat3& pos, bool allyAware);
	bool IsMexNavigationEnabled() const { return mexNavigationEnabled; }
	bool IsMexOwnershipActive() const;
	// D-352: mex ownership by theatre (home, sea, lanes, the reach-and-secure
	// race), policy announced per ally by script from the roster. See
	// resource/MexTerritory.h for the rules and MexOwnership.cpp for the fields.
	void SetMexTheatres(bool enabled, float theatreSeconds, float homeRadius);
	void SetMexLaneSettings(float mergeRadius, float mergeShare, float bandRadius);
	void SetMexAllyClaim(int team, const springai::AIFloat3& start, const springai::AIFloat3& anchor,
			const char* groundDef, const char* classDef, int readyFrame, float secureSeconds,
			const char* combatDef, int combatReadyFrame, bool laneSpots);
	void RemoveMexAllyClaim(int team);
	void SetMexEnemyClass(const char* classDef, float readySeconds);
	bool IsMexTheatresEnabled() const { return mexTheatresEnabled; }
	int MexTheatre(const springai::AIFloat3& pos);
	int MexSpotOwner(const springai::AIFloat3& pos);
	int MexSpotRule(const springai::AIFloat3& pos);
	float MexSpotEnemySeconds(const springai::AIFloat3& pos);
	float MexSpotValue(const springai::AIFloat3& pos, int team);
	// Why EnqueueMexWithin would admit or refuse this builder on this spot: a mask
	// (1 a spot, 2 open in MetalManager, 4 open here, 8 reachable, 16 allowed by
	// ownership, 32 a mex def of this builder fits the terrain; 64 a live MEX task
	// of ours is parked on it, 128 that task has an assignee, 256 its target
	// exists, 512 an assignee flies). Diagnostic; one spot per call, the same
	// checks the admission runs.
	int MexSpotAdmission(CCircuitUnit* builder, const springai::AIFloat3& pos);
	int MexLaneCount();
	int MexLane(const springai::AIFloat3& pos);
	springai::AIFloat3 MexLaneChoke(int lane);
	springai::AIFloat3 MexLaneMidpoint(int lane);
	float MexLaneWidth(int lane);
	bool MexLaneMember(int lane, int team);
	// D-478: a lane no FRONT or SUPPORT seat stands on (the lane traced from an
	// AIR or TECH start), and a spot of such a lane that this AI owns: the
	// nearest FRONT seat's adopted lane territory.
	bool MexLaneOrphan(int lane);
	bool IsAdoptedLaneSpot(const springai::AIFloat3& pos);
	// D-485: whether any spot we own lies on an orphan lane (none: the
	// commander's adopted search is skipped).
	bool HasAdoptedLaneSpots();
	std::vector<springai::AIFloat3> MexLaneSpine(int lane, int step);
	std::string DescribeMexTerritory();
	void DumpMexTerritory(const char* why);
	// Live mex tasks (assigned or queued) whose spot lies within radius of center (D-063).
	int GetMexTaskCountWithin(const springai::AIFloat3& center, float radius) const;
	CCircuitDef* GetLowEnergy(const springai::AIFloat3& pos, float& outMake, const CCircuitUnit* builder = nullptr) const;
	void AddEconomyDefs(const std::set<CCircuitDef*>& buildDefs);  // add available economy defs
	void RemoveEconomyDefs(const std::set<CCircuitDef*>& buildDefs);

	const SSideInfo& GetSideInfo() const;
	const std::vector<SSideInfo>& GetSideInfos() const { return sideInfos; }

	CCircuitDef* GetDefaultDef(CCircuitDef* conDef) { return defaultDefs[conDef->GetId()]; }
	CCircuitDef* GetPylonDef() const { return pylonDef; }

	void AddAssistDef(CCircuitDef* cdef) { assistDefs.AddDef(cdef); cdef->SetIsAssist(true); }
	void AddFactoryDef(CCircuitDef* cdef) { factoryDefs.AddDef(cdef); }
	bool IsFactoryDefAvail(CCircuitDef* buildDef) const { return factoryDefs.IsAvail(buildDef); }

	float GetAvgMetalIncome() const { return metal.income; }
	float GetAvgEnergyIncome() const { return energy.income; }
	float GetEcoFactor() const { return ecoFactor; }
	float GetEcoEM() const { return ecoEMRatio; }
	float GetPullMtoS() const { return pullMtoS; }
	float GetMetalCur();
	float GetMetalStore();
	float GetMetalPull();
	float GetEnergyCur();
	float GetEnergyStore();
	float GetEnergyPull();
	bool IsMetalEmpty() const { return isMetalEmpty; }
	bool IsMetalFull() const { return isMetalFull; }
	bool IsEnergyStalling() const { return isEnergyStalling; }
	// D-493: the one energy state every "energy is low" caller reads (EnergyState.h).
	economy::EnergyState GetEnergyState();
	bool IsEnergyLow(float share) { return economy::EnergyLow(GetEnergyState(), share); }
	bool IsEnergyEmpty() const { return isEnergyEmpty; }
	bool IsEnergyFull() const { return isEnergyFull; }
//	bool IsEnergyRequired() const { return isEnergyRequired; }
	void ClearEnergyRequired() { isEnergyRequired = false; }
	bool IsExcessed() const { return metalProduced > metalUsed; }
	int GetBuildDelay() const { return buildDelay; }

	bool IsAllyOpenMexSpot(int spotId) const;
	bool IsOpenMexSpot(int spotId) const;
	void SetOpenMexSpot(int spotId, bool value);
	bool IsUpgradingMexSpot(int spotId) const { return spotId >= 0 && std::size_t(spotId) < mexSpots.size() && mexSpots[spotId].isUp; }
	void SetUpgradingMexSpot(int spotId, bool value) { if (spotId >= 0 && std::size_t(spotId) < mexSpots.size()) mexSpots[spotId].isUp = value; }
	// Owner 2026-11-04: script GEO tasks made with TaskB::Common carry spotId -1;
	// an unchecked index wrote outside geoSpots on every such task's start/cancel.
	bool IsOpenGeoSpot(int spotId) const { return (spotId >= 0) && (static_cast<size_t>(spotId) < geoSpots.size()) && geoSpots[spotId].isOpen; }
	void SetOpenGeoSpot(int spotId, bool value) { if ((spotId >= 0) && (static_cast<size_t>(spotId) < geoSpots.size())) geoSpots[spotId].isOpen = value; }
	bool IsUpgradingGeoSpot(int spotId) const { return geoSpots[spotId].isUp; }
	void SetUpgradingGeoSpot(int spotId, bool value) { geoSpots[spotId].isUp = value; }
	bool IsIgnorePull(const IBuilderTask* task) const;
	bool IsIgnoreStallingPull(const IBuilderTask* task) const;
	void CorrectResourcePull(float metal, float energy);
	float GetMetalPullCor() const { return metal.pull - metalPullCor; }
	float GetEnergyPullCor() const { return energy.pull - energyPullCor; }
	bool IsEnoughEnergy(IBuilderTask const* task, CCircuitDef const* conDef, float mod = 1.f) const;
	bool IsEnoughEnergyIncome(CCircuitDef const* buildDef, CCircuitDef const* conDef) const;

	IBuilderTask* MakeEconomyTasks(const springai::AIFloat3& position, CCircuitUnit* unit);
	IBuilderTask* UpdateMetalTasks(const springai::AIFloat3& position, CCircuitUnit* unit);
	IBuilderTask* UpdateReclaimTasks(const springai::AIFloat3& position, CCircuitUnit* unit, bool isNear = true);
	IBuilderTask* UpdateEnergyTasks(const springai::AIFloat3& position, CCircuitUnit* unit = nullptr, bool buildableOnly = false);
	IBuilderTask* UpdateGeoTasks(const springai::AIFloat3& position, CCircuitUnit* unit = nullptr);
	IBuilderTask* UpdateFactoryTasks(const springai::AIFloat3& position, CCircuitUnit* unit = nullptr);
	IBuilderTask* UpdateFactoryTasks();
	IBuilderTask* UpdateStorageTasks();
	IBuilderTask* UpdatePylonTasks();
	IBuilderTask* CheckMobileAssistRequired(const springai::AIFloat3& position, CCircuitUnit* unit);
	void StartFactoryJob();
	CBFactoryTask* PickNextFactory(const springai::AIFloat3& position, bool isStart);

	void AddMorphee(CCircuitUnit* unit);
	void RemoveMorphee(CCircuitUnit* unit) { morphees.erase(unit); }
	void UpdateMorph();

	void AddFactoryInfo(CCircuitUnit* unit);
	void DelFactoryInfo(CCircuitUnit* unit);

private:
	bool CheckAirpadRequired(const springai::AIFloat3& position, CCircuitUnit* unit, IBuilderTask*& outTask);
	bool CheckAssistRequired(const springai::AIFloat3& position, CCircuitUnit* unit, IBuilderTask*& outTask);
	float GetStorage(springai::Resource* res);
	void UpdateResourceIncome();
	void UpdateEconomy();

	Handlers2 createdHandler;
	bool metalMap = false;
	float fieldLegacyEnergyRatio = 25.f, fieldHomeRadius = 2400.f;
	int fieldCandidateBudget = 96, fieldCellBudget = 16384;
	float fieldMinYieldFraction = 0.8f;
	std::map<int, int> fieldCursors;
	std::vector<int> fieldCells;
	std::set<int> fieldConverters;
	Handlers1 finishedHandler;
	EHandlers destroyedHandler;

	std::map<int, STeamEco> teamEco;   // D-106
	std::vector<int> allyTeamIds;      // D-106: sorted, our own team excluded
	void RefreshAllyTeamIds();
	springai::Resource* metalRes;
	springai::Resource* energyRes;
	springai::Economy* economy;
	CEnergyGrid* energyGrid;

	struct SClusterInfo {
		CCircuitUnit* factory;
		int metalFrame;
	};
	std::vector<SClusterInfo> clusterInfos;
	float clusterRange = 0.f;
	float pylonRange = 0.f;
	float pylonLinkInc = 0.f;
	CCircuitDef* pylonDef;  // TODO: Move into CEnergyGrid?

	std::unordered_map<CCircuitDef*, SEnergyCond> engyLimits;
	std::vector<SSideInfo> sideInfos;

	// FIXME: finished/destroyed handler is still a single function per DefId
	struct SPurpose {
		int count;  // economy role usage count
	};
	std::unordered_map<CCircuitDef::Id, SPurpose> purposes;
	void IncPurpose(const CCircuitDef::Id defId);
	void DecPurpose(const CCircuitDef::Id defId);
	bool HasNoPurpose(const CCircuitDef::Id defId) const;

	struct SStoreExt {
		float storage;
	};
	CAvailList<SStoreExt> storeMDefs, storeEDefs;

	std::unordered_map<CCircuitDef::Id, CCircuitDef*> defaultDefs;  // builder: default

	// NOTE: MetalManager::SetOpenSpot used by whole allyTeam. Therefore
	//       local spot's state descriptor needed for better expansion
	struct SResSpot {
		bool isOpen : 1;
		bool isUp : 1;  // spot being upgraded
	};
	std::vector<SResSpot> mexSpots;  // AI-local metal info
	int mexCount;
	std::vector<SResSpot> geoSpots;
	std::vector<char> geoForward;  // D-488: per vent, set by script; sized on first set

	struct SMetalExt {
		float speed;
	};
	CAvailList<SMetalExt> metalDefs;

	struct SConvertExt {
		float energyUse;
		float make;
		bool isOld;  // clear space, don't build anymore
	};
	CAvailList<SConvertExt> convertDefs;
	void ReclaimOldConvert(const SConvertExt* convertExt);

	struct SGeoExt {
		float make;
	};
	CAvailList<SGeoExt> geoDefs;

	float costRatio = 0.f;
	struct SEnergyExt {
		float make;
		SEnergyCond cond;  // condition
		bool isOld;  // clear space, don't build anymore
	};
	CAvailList<SEnergyExt> energyDefs;
	void ReclaimOldEnergy(const SEnergyExt* energyExt);
	/*
	 * Script lever on the energy table (D-047). economy.json is shared by every
	 * role; a role that wants a different cap or income gate on one energy def
	 * sets it here after setup and nobody else is affected. -1 leaves a field.
	 */
public:
	void SetEnergyCondition(CCircuitDef* cdef, int limit, float metalIncome, float energyIncome);
	int GetEnergyLimit(CCircuitDef* cdef) const;
private:

	float ecoStep = 0.f;
	float ecoFactor = 0.f;
	float ecoEMRatio = 0.f;  // energy to metal ratio

	struct SEnergyFactorInfo {
		float startFactor;
		float endFactor;
		int startFrame;
		int endFrame;
		float fraction;
	} efInfo;
	float energyFactor = 0.f;

	struct SBuildDelayInfo {
		int startDelay;
		int endDelay;
		int startFrame;
		int endFrame;
		float fraction;
	} bdInfo;
	int buildDelay = 0;  // frames

	std::vector<float> metalIncomes;
	std::vector<float> energyIncomes;
	int indexRes;
	float metalProduced;
	float metalUsed;
	float metalMod = 0.f;
	int mexMax = 0;
	bool isAllyMexMax = false;
	unsigned numMexUp = 0;

	struct SPullMtoS {
		float pull;
		int mex;
		float fraction;
		inline bool operator< (const SPullMtoS& rhs) const { return mex < rhs.mex; }
		inline bool operator() (const SPullMtoS& lhs, const int rhs) const { return lhs.mex < rhs; }
	};
	std::vector<SPullMtoS> mspInfos;
	float pullMtoS = 0.f;  // mobile to static metal pull ratio

	bool isMetalEmpty;
	bool isMetalFull;
	bool isEnergyStalling;
	bool isEnergyEmpty;
	bool isEnergyFull;
	bool isEnergyRequired;
	float reclConvertEff;
	float reclEnergyEff;
	// Native assist nanos (CheckAssistRequired): a factory that "needs upgrade"
	// gets a HIGH-priority construction turret whenever income covers it. Per
	// instance, so a role can hand nano policy to its script (D-051).
	bool assistNanoEnabled = true;
	float assistNanoIncomeMod = 1.f;  // multiplies the income a new assist nano must be covered by
	bool holdStartFactory = false;  // TECH bootstrap: native factory scheduling waits
	bool autoStorageEnabled = true;  // TECH owns storage ordering in script
	bool reclaimOldConvertersAlways = false;  // TECH recycles T1 converters into advanced economy
	float startMexTravel;

	struct SResourceInfo {
		int pullFrame;
		float current;
		float storage;
		float pull;
		float income;
	} metal, energy;
	int metalPullCorFrame;
	float metalPullCor;
	int energyPullCorFrame;
	float energyPullCor;

	struct SAirpadExt {
	};
	CAvailList<SAirpadExt> airpadDefs;
	int airpadCount;

	struct SAssistExt {
	};
	CAvailList<SAssistExt> assistDefs;

	struct SFactoryExt {
	};
	CAvailList<SFactoryExt> factoryDefs;

	std::shared_ptr<IMainJob> startFactory;
	CBFactoryTask* factoryTask;

	std::shared_ptr<IMainJob> morph;
	std::set<CCircuitUnit*> morphees;
	std::vector<springai::AIFloat3> allyStarts;  // D-072
	std::vector<int> allyStartTeams;              // D-387: parallel to allyStarts, -1 unknown
	bool mexCaptureEnabled = false;               // D-387
	bool mexNavigationEnabled = false;
	struct SMexSafety {
		bool enabled = true;
		float porcMargin = 96.f;     // elmos past an enemy structure's ground range
		float porcMaxRange = 1800.f; // longer-ranged structures (LRPC) are not counted
		float threat = 1.f;          // THREAT_MIN; builder's threat layer at the spot above this is unsafe
	} mexSafety;
	struct SMexPorc { springai::AIFloat3 pos; float reachSq; float reach; CCircuitDef* def; float range; float keep = 0.f; };  // keep > 0: a rez bot's sight keep-out around an enemy unit (owner 2026-12-11)
	float PorcKeepRadius(const CCircuitUnit* unit, const SMexPorc& porc);
	struct SRezPorcKeepout {
		bool enabled = true;
		float fraction = .9f;  // of the porc's weapon range
		// Owner 2026-12-11: rez bots stay out of armed enemy units' sight (not only
		// porc reach) and wait outside until the enemy dies or leaves.
		bool sight = true;
		float sightMargin = 100.f;  // elmos past max(sight, weapon range)
		bool sightRadar = true;     // radar blips of known type count too
		// Owner 2026-12-12: hysteresis against pick / refuse churn (IsPorcPickBlocked)
		float pickMargin = 200.f;   // elmos of clearance a new job needs
		int refuseFrames = 30 * 30; // a refused spot stays off for this long
		float refuseRadius = 250.f;
		std::unordered_set<std::string> units;
		std::unordered_map<int, bool> byDef;  // circuit def id -> listed (cache)
	} rezPorcKeepout;
	struct SConPorcSafety {
		bool enabled = true;
		std::unordered_set<std::string> units;
		std::unordered_map<int, bool> byDef;  // circuit def id -> listed (cache)
	} conPorcSafety;
	int conPorcLogFrame = -1000;
	int conPorcCount = 0;
	std::vector<SMexPorc> mexPorc;
	int mexPorcFrame = -1000;
	int mexUnsafeLogFrame = -1000;
	int mexUnsafeCount = 0;
	void RefreshMexPorc();
	// Rez bots: mexPorc plus armed enemy units' sight discs (owner 2026-12-11)
	std::vector<SMexPorc> rezKeep;
	struct SPorcRefused { springai::AIFloat3 pos; int until; };
	std::unordered_map<int, std::vector<SPorcRefused>> porcRefused;  // unit id -> spots it was pulled off
	int rezKeepFrame = -1000;
	const std::vector<SMexPorc>& KeepList(const CCircuitUnit* unit);
	int mexOwnershipUntil = 0;
	struct SMexStart {
		springai::AIFloat3 pos;
		int definition = -1;
		std::uint64_t revision = 0;
		std::vector<float> distance;
	};
	// Stable start/definition values survive commander loss; never retain SArea
	// pointers across a terrain publication. Roster reconstructs these after load.
	std::map<int, SMexStart> mexStarts;
	std::vector<int> mexOwners;
	std::uint64_t mexOwnerRevision = 0;
	bool mexOwnersDirty = true;
	float MexStartDistance(SMexStart& start, const springai::AIFloat3& pos);
	void EnsureOwnMexStart();

	// D-352 theatres. One terrain field per (class, seed set), rebuilt on a
	// terrain publication; every number the rules read is broadcast roster
	// data or the grid, so allies agree (resource/MexTerritory.h).
	struct SMexField {
		int definition = -1;
		int seed = -1;                 // connector sector, -1 none
		float initial = 0.f;
		std::uint64_t revision = 0;
		std::vector<float> distance;
	};
	struct SMexClaim {
		springai::AIFloat3 start, anchor;
		int groundDef = -1, classDef = -1, combatDef = -1;
		int readyFrame = 0, combatReadyFrame = 0;
		float secureSeconds = 0.f;
		bool laneSpots = false;
		SMexField ground, cls, combat;
		int lane = -1;
	};
	struct SMexEnemy {
		int definition = -1;
		float readySeconds = 0.f;
		SMexField field;
	};
	struct SMexResolved {
		int mask = 8, rule = 0, owner = -1, lane = -1;
		float arrive = 0.f, secure = 0.f, enemy = 0.f;
	};
	std::map<int, SMexClaim> mexClaims;
	// D-357: published FRONT corridors by team; resolved per spot in RebuildMexTerritory
	// (O(spots x corridors x points), a few times per game, never per frame).
	std::map<int, SMexCorridor> mexCorridors;
	// Owner 2026-12-16: sea-lane islands (SetMexSeaLane). Enemy sailing fields by
	// naval class, rebuilt with the territory; per-spot SEA_LANE owner.
	std::vector<springai::AIFloat3> mexSeaSpots;
	float mexSeaLaneDistance = 0.f, mexSeaLaneSlack = 0.15f, mexSeaLaneHome = 900.f, mexSeaLaneMaxIsland = 0.f;
	std::map<int, SMexField> mexSeaEnemyFields;
	int mexSeaLaneSpots = 0, mexSeaLaneMaxSpots = 0;
	bool mexSeaLaneArchipelago = false;
	int mexSeaLaneMirror = -1;  // -1 = auto, 0 = z flip, 1 = x flip, 2 = through the centre
	std::vector<springai::AIFloat3> mexSeaLaneKeep;
	float mexSeaLaneKeepRadius = 0.f;  // owner 2026-12-17 Serene Caldera: nearest lane, no distance cap, no guard
	std::string mexSeaLaneLogged, mexSeaLaneRoutesLogged;
	std::string mexSeaLaneDiag;
	void ComputeMexSeaLanes(std::vector<int>& owner);
	std::vector<SMexEnemy> mexEnemies;
	std::vector<std::pair<int, float>> mexEnemySeeds;
	std::uint64_t mexEnemySeedRevision = 0;
	std::size_t mexEnemySeedClaims = 0;
	std::vector<SMexResolved> mexResolved;
	std::vector<int> mexSpotCluster;
	std::vector<int> mexLaneTeams;        // claim team per lane-partition start index
	// D-358: the partition over the field's corridor table of the own claim's
	// ground class; rebuilt when the table arrives or the claims change.
	mex_lanes::Partition mexLanes;
	// D-485: orphan lanes (no FRONT/SUPPORT seat, some start joined) and the
	// count of our resolved spots on them, recomputed lazily once per
	// territory rebuild (mexRebuildCount); O(lanes x claims + spots).
	unsigned mexRebuildCount = 0, mexOrphanRevision = ~0u;
	std::vector<char> mexOrphanLanes;
	int mexAdoptedSpots = 0;
	void RefreshOrphanLanes();
	std::shared_ptr<const field::SModel> mexField;   // the table the partition was built from (null: none yet)
	int mexLaneClass = -1;                // field class of the own ground claim
	int mexLaneSide = -1;                 // this team's side index in the table
	float mexLaneBandRadius = 1200.f;     // a cluster this close to a corridor centre is a lane cluster
	bool mexTheatresEnabled = false;
	bool mexTerritoryDirty = true;
	bool mexResolvedLandWindow = false, mexResolvedTheatreWindow = false;
	std::uint64_t mexResolvedRevision = 0;
	std::size_t mexResolvedClusters = 0;
	int mexTheatreUntil = -1;             // -1: the land window; 0: the whole game
	float mexHomeRadius = 900.f;
	bool IsMexTheatreWindow() const;
	int MexTheatreKind(int definition) const;
	void BuildMexField(SMexField& field, int definition, const std::vector<std::pair<int, float>>& seeds);
	int MexConnector(int definition, const springai::AIFloat3& pos, const SMexField* walk, float walkLimit, float& initial);
	float MexStance(const SMexField& field, int definition, const springai::AIFloat3& pos, float range);
	void EnsureMexEnemySeeds();
	void RebuildMexTerritory();
	int MexSpotIndex(const springai::AIFloat3& pos) const;
	const field::SCorridor* MexLaneCorridor(int lane) const;   // D-358: the corridor a lane is, null when none
	const SMexResolved* MexResolvedAt(const springai::AIFloat3& pos);
};

} // namespace circuit

#endif // SRC_CIRCUIT_MODULE_ECONOMYMANAGER_H_
