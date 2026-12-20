/*
 * EnemyUnit.h
 *
 *  Created on: Aug 30, 2015
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_UNIT_ENEMY_ENEMYUNIT_H_
#define SRC_CIRCUIT_UNIT_ENEMY_ENEMYUNIT_H_

#include "unit/CoreUnit.h"
#include "unit/CircuitDef.h"

#include <cstdint>
#include <set>

namespace springai {
	class Weapon;
}

namespace circuit {

class IFighterTask;

/*
 * Data only structure ease of copy (double-buffer)
 */
#undef IGNORE  // FIXME: mingw64-gcc5.4 workaround
struct SEnemyData {
	using RangeArray = std::array<int, static_cast<CCircuitDef::ThreatT>(CCircuitDef::ThreatType::_SIZE_)>;

	enum LosMask: char {NONE   = 0x00,
						LOS    = 0x01, RADAR = 0x02, HIDDEN = 0x04, NEUTRAL = 0x08,
						IGNORE = 0x10, DYING = 0x20, DEAD   = 0x40};
	using LM = std::underlying_type<LosMask>::type;

	CCircuitDef* cdef;

	float shieldPower;
	float health;
	bool isBeingBuilt;
	bool isParalyzed;
	bool isDisarmed;

	springai::AIFloat3 pos;
	springai::AIFloat3 vel;  // elmos per frame
	springai::AIFloat3 thrPos;  // pos shifted by vel, used only for threat drawing
	float thrHealth;  // health-based part
	RangeArray range;
	float influence;

	float GetDefDamage() const;
	float GetAirDamage(CCircuitDef::RoleT type) const;
	float GetSurfDamage(CCircuitDef::RoleT type) const;
	float GetWaterDamage(CCircuitDef::RoleT type) const;

	void SetRange(CCircuitDef::ThreatType type, int value) {
		range[static_cast<CCircuitDef::ThreatT>(type)] = value;
	}
	int GetRange(CCircuitDef::ThreatType type) const {
		return range[static_cast<CCircuitDef::ThreatT>(type)];
	}

	bool IsFake() const { return id == -1; }

	ICoreUnit::Id id;  // FIXME: duplicate
	float cost;
	LM losStatus;
	// The owner team, cached the first time the unit is in LOS (the engine
	// reads an enemy's team only then); -1 never seen. Debug strikes by team.
	int team;

	void SetInLOS()     { losStatus |= LosMask::LOS; }
	void SetInRadar()   { losStatus |= LosMask::RADAR; }
	void SetHidden()    { losStatus |= LosMask::HIDDEN; }
	void SetNeutral()   { losStatus |= LosMask::NEUTRAL; }
	void SetIgnore()    { losStatus |= LosMask::IGNORE; }
	void SetDying()     { losStatus |= LosMask::DYING | LosMask::HIDDEN; }
	void SetDead()      { losStatus |= LosMask::DEAD | LosMask::HIDDEN; }
	void ClearInLOS()   { losStatus &= ~LosMask::LOS; }
	void ClearInRadar() { losStatus &= ~LosMask::RADAR; }
	void ClearHidden()  { losStatus &= ~LosMask::HIDDEN; }
	void ClearNeutral() { losStatus &= ~LosMask::NEUTRAL; };
	void ClearIgnore()  { losStatus &= ~LosMask::IGNORE; }

	bool IsInLOS()          const { return losStatus & LosMask::LOS; }
	bool IsInRadar()        const { return losStatus & LosMask::RADAR; }
	bool IsInRadarOrLOS()   const { return losStatus & (LosMask::RADAR | LosMask::LOS); }
	bool NotInRadarAndLOS() const { return (losStatus & (LosMask::RADAR | LosMask::LOS)) == 0; }
	bool IsHidden()         const { return losStatus & (LosMask::HIDDEN | LosMask::NEUTRAL | LosMask::IGNORE); }
	bool IsNeutral()        const { return losStatus & LosMask::NEUTRAL; }
	bool IsIgnore()         const { return losStatus & (LosMask::IGNORE | LosMask::NEUTRAL); }
	bool IsDying()          const { return losStatus & LosMask::DYING; }
	bool IsDead()           const { return losStatus & LosMask::DEAD; }
};

/*
 * Per AllyTeam common enemy information
 */
class CEnemyUnit: public ICoreUnit {
	friend class CEnemyManager;  // FIXME: HAX to re-create WrappUnit::GetInstance by authority AI
public:
	CEnemyUnit(const CEnemyUnit& that) = delete;
	CEnemyUnit& operator=(const CEnemyUnit&) = delete;
	CEnemyUnit(Id unitId, springai::Unit* unit, CCircuitDef* cdef);
	CEnemyUnit(CCircuitDef* cdef, const springai::AIFloat3& pos);
	virtual ~CEnemyUnit();

	void SetCircuitDef(CCircuitDef* cdef);
	CCircuitDef* GetCircuitDef() const { return data.cdef; }

	void SetKnown(int frame) { knownFrame = (knownFrame != -1) ? knownFrame : frame; }
	bool IsKnown(int frame) const { return (knownFrame != -1) && (knownFrame != frame); }

	void SetLastSeen(int frame) { lastSeen = frame; }
	int GetLastSeen() const { return lastSeen; }
	// Owner 2026-11-04 20:08Z: frame it last went out of both radar and LOS (a
	// ghost's current dark period); any re-sighting, radar or LOS, starts a new one.
	void SetDarkSince(int frame) { darkSince = frame; }
	int GetDarkSince() const { return darkSince; }

	// artyfield (unit/enemy/ArtyField.h): this unit's position and layer (0 static, 1 ground, 2 air) in the ally
	// team's artillery snapshot. Every later position write (UpdateInRadarData, the one writer of data.pos) records
	// the squared distance from it in the manager's per-layer maximum, which is the snapshot's exact staleness pad.
	// `moved` points into the CEnemyManager that owns this unit (set at registration; null for a fake).
	void SetArtyMoved(float* moved) { artyMoved = moved; }
	void SetArtySnap(float x, float z, int layer) { artySnapX = x; artySnapZ = z; artySnapLayer = int8_t(layer); }

	void SetCost(float value) { data.cost = value; }
	float GetCost() const { return data.cost; }

	float GetRadius() const;
	float GetHealth() const { return data.health; }
	bool IsBeingBuilt() const { return data.isBeingBuilt; }
	bool IsParalyzed() const { return data.isParalyzed; }
	bool IsDisarmed() const { return data.isDisarmed; }
	// Next functions used by FakeEnemy system
	void SetHealth(float value) { data.health = value; }
	void SetBeingBuilt(bool value) { data.isBeingBuilt = value; }

	bool IsAttacker() const;
	float GetDefDamage() const { return data.GetDefDamage(); }
	float GetShieldPower() const { return data.shieldPower; }

	const springai::AIFloat3& GetPos() const { return data.pos; }
	const springai::AIFloat3& GetVel() const { return data.vel; }

	void SetInfluence(float value) { data.influence = value; }
	float GetInfluence() const { return data.influence; }
	void SetThrHealth(float value) { data.thrHealth = value; }
	void ClearThreat();
//	float GetThreat(CCircuitDef::RoleT type) const { return data.GetDamage(type) * data.thrMod; }

	void SetRange(CCircuitDef::ThreatType type, int value) { data.SetRange(type, value); }
	int GetRange(CCircuitDef::ThreatType type) const { return data.GetRange(type); }

	bool IsFake() const { return data.IsFake(); }

	void UpdateInRadarData(const springai::AIFloat3& p);
	void UpdateInLosData(int frame);

	// Owner 2026-12-04 (Bismuth: a Persecutor seen under construction): a structure first
	// spotted being built stays unfinished for every routine for 20 s from that sighting.
	// In LOS the engine's build state is the truth; out of LOS the stale "being built" flag
	// is kept only for the grace, after which it is assumed finished (AssumeBuilt).
	static constexpr int BUILD_GRACE_FRAMES = 30 * 20;
	int GetBuildSeenFrame() const { return buildSeenFrame; }
	bool BuildGraceOver(int frame) const {
		return data.isBeingBuilt && !data.IsInLOS() && (buildSeenFrame >= 0) && (frame - buildSeenFrame >= BUILD_GRACE_FRAMES);
	}
	void AssumeBuilt();

	// Owner 2026-12-12: a popup seen switched off (closed, armored) is no target and no threat while
	// closed (CEnemyInfo::IsHidden, threat snapshot, ranged contacts); seen open it is cleared at once.
	// Out of LOS the ignore lapses 10 s after the last closed sighting.
	static constexpr int CLOSED_IGNORE_FRAMES = 30 * 10;
	void SetClosedUntil(int frame) { closedUntil = frame; }
	void RefreshClosed(int frame) { closedIgnore = (closedUntil >= 0) && (frame < closedUntil); }
	bool IsClosedIgnored() const { return closedIgnore; }

private:
	void Init();

	int closedUntil = -1;
	bool closedIgnore = false;

	int knownFrame;
	int lastSeen;
	float* artyMoved = nullptr;
	float artySnapX = 0.f, artySnapZ = 0.f;
	int8_t artySnapLayer = -1;  // -1: not in the snapshot yet (it is on the manager's fresh list)
	int darkSince = -1;
	int buildSeenFrame = -1;  // first LOS frame it was seen being built; -1 when finished or never seen building

	springai::Weapon* shield;

	SEnemyData data;

public:
	void SetInLOS()     { data.SetInLOS(); }
	void SetInRadar()   { data.SetInRadar(); }
	void SetHidden()    { data.SetHidden(); }
	void SetNeutral()   { data.SetNeutral(); }
	void SetIgnore()    { data.SetIgnore(); }
	void SetDying()     { data.SetDying(); }
	void SetDead()      { data.SetDead(); }
	void ClearInLOS()   { data.ClearInLOS(); }
	void ClearInRadar() { data.ClearInRadar(); }
	void ClearHidden()  { data.ClearHidden(); }
	void ClearNeutral() { data.ClearNeutral(); }
	void ClearIgnore()  { data.ClearIgnore(); }  // on decoy identification

	bool IsInLOS()          const { return data.IsInLOS(); }
	bool IsInRadar()        const { return data.IsInRadar(); }
	bool IsInRadarOrLOS()   const { return data.IsInRadarOrLOS(); }
	bool NotInRadarAndLOS() const { return data.NotInRadarAndLOS(); }
	bool IsHidden()         const { return data.IsHidden(); }
	bool IsNeutral()        const { return data.IsNeutral(); }
	bool IsIgnore()         const { return data.IsIgnore(); }
	bool IsDying()          const { return data.IsDying(); }
	bool IsDead()           const { return data.IsDead(); }

	// Return an owned snapshot for threat/worker inputs, not a live mutable view.
	// cppcheck-suppress returnByReference
	const SEnemyData GetData() const { return data; }
};

/*
 * Per AI enemy information, bridge to connect tasks and common enemy data
 */
class CEnemyInfo final {
public:
	CEnemyInfo(const CEnemyInfo& that) = delete;
	CEnemyInfo& operator=(const CEnemyInfo&) = delete;
	CEnemyInfo(CEnemyUnit* data);
	~CEnemyInfo();

	void BindTask(IFighterTask* task) { tasks.insert(task); }
	void UnbindTask(IFighterTask* task) { tasks.erase(task); }
	const std::set<IFighterTask*>& GetTasks() const { return tasks; }

	ICoreUnit::Id GetId() const { return data->GetId(); }
	springai::Unit* GetUnit() const { return data->GetUnit(); }
	CCircuitDef* GetCircuitDef() const { return data->GetCircuitDef(); }

	float GetCost() const { return data->GetCost(); }

	float GetHealth() const { return data->GetHealth(); }
	bool IsBeingBuilt() const { return data->IsBeingBuilt(); }
	bool IsParalyzed() const { return data->IsParalyzed(); }
	bool IsDisarmed() const { return data->IsDisarmed(); }

	bool IsAttacker() const { return data->IsAttacker(); }
	float GetShieldPower() const { return data->GetShieldPower(); }

	const springai::AIFloat3& GetPos() const { return data->GetPos(); }
	const springai::AIFloat3& GetVel() const { return data->GetVel(); }

	float GetInfluence() const { return data->GetInfluence(); }
//	float GetThreat(CCircuitDef::RoleT type, float surfMod) const { return data->GetThreat(type) * surfMod; }

	bool IsInLOS()          const { return data->IsInLOS(); }
	bool IsInRadarOrLOS()   const { return data->IsInRadarOrLOS(); }
	bool NotInRadarAndLOS() const { return data->NotInRadarAndLOS(); }
	// Task view: a closed armored popup (CEnemyUnit::IsClosedIgnored) counts as hidden, so no
	// target pick takes it (CEnemyUnit::IsHidden, used by the map manager, is unchanged).
	bool IsHidden()         const { return data->IsHidden() || data->IsClosedIgnored(); }

	CEnemyUnit* GetData() const { return data; }

private:
	std::set<IFighterTask*> tasks;

	CEnemyUnit* data;
};

/*
 * Per AllyTeam fake ghost enemy
 */
class CEnemyFake final: public CEnemyUnit {
public:
	CEnemyFake(const CEnemyInfo& that) = delete;
	CEnemyFake& operator=(const CEnemyFake&) = delete;
	CEnemyFake(CCircuitDef* cdef, const springai::AIFloat3& pos, int timeout);
	virtual ~CEnemyFake();

	// Intentionally hide the base mutator: a fake's definition is immutable.
	// cppcheck-suppress duplInheritedMember
	void SetCircuitDef(CCircuitDef* cdef) = delete;

	int GetTimeout() const { return timeout; }

private:
	int timeout;
};

} // namespace circuit

#endif // SRC_CIRCUIT_UNIT_ENEMY_ENEMYUNIT_H_
