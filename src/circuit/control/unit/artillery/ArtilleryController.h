#pragma once
// D-493 (refactor of D-492): the artillery controller. One per AI, controlling
// every static artillery turret of ours whose type behaviour.json binds to an
// artillery preset ("controller": "artillery_battery" | "artillery_popup" |
// "artillery_fortified"). The registry attaches each unit when it is added,
// built by anyone, given by an ally or restored after a load.
//
// Once per aim_period per gun (staggered by id), it reads the side's combat
// snapshot (shared by allies, rebuilt once a second) around the gun and asks
// the kernel (control/kernel/ArtilleryTargeting.h) what to fire at. Orders only
// on a change or every reissue_seconds. Design: d489-d492-refactor-proposal.md.

#include "control/core/UnitController.h"
#include "control/kernel/ArtilleryTargeting.h"
#include "AIFloat3.h"

#include <utility>
#include <vector>

namespace circuit {

class CCircuitAI;
class CCircuitDef;

// What the commander group's tactical queue may ask about our artillery
// (crowding): a count of finished guns, and of known enemy structures, near a site.
class IArtilleryCensus {
public:
	virtual ~IArtilleryCensus() = default;
	virtual int CountNear(const springai::AIFloat3& site, float radius) const = 0;
	virtual int EnemyStaticsNear(const springai::AIFloat3& site, float radius) const = 0;
};

struct ArtilleryConfig {
	float enabled = 1.f;          // 0: the controller orders nothing
	float aimPeriod = 1.f;        // seconds between a gun's decisions
	float reissueSeconds = 15.f;  // an unchanged aim is ordered again after this
	float orderSeconds = 60.f;    // an attack order's engine timeout
	float heavyCost = 0.f;        // a mobile enemy at this metal cost is heavy (0: the heavy role only)
	float heavyShare = .5f;       // heavies count within this share of the gun's range
	float closeUnderFire = 0.f;   // pop-up guns: drop a structure aim under fire it cannot answer
	float closeSeconds = 6.f;     // ... and stay closed this long
	float hitSeconds = 2.f;       // "under fire": hit within this many seconds
	float ghostFire = 0.f;        // owner 2026-11-19: 0 never aims at a structure out of LOS and radar (a ghost image)
	float noShotSeconds = 10.f;   // an aim with no shot fired this long is released to the engine (0: off)
	float skipSeconds = 60.f;     // ... and that target is not aimed at again for this long
	float counterSnipe = 1.f;     // owner 2026-11-23: enemy counter-artillery guns in reach first (0: off)
	float midCost = 0.f;          // owner 2026-11-30: else the priciest mobile of this metal cost before the engine (0: off)
	float outLogSeconds = 30.f;   // log heavies just out of reach while none is aimed, at most this often (0: off)
	float outShare = 1.5f;        // ... "just out of reach": within this multiple of the gun's range
	float log = 1.f;              // aim, release and close lines
};

namespace control {
struct ArtilleryState : ControlledState {
	int next = 0;           // next decision frame
	int target = -1;        // aimed enemy id, -1 engine targeting
	int kind = 0;           // artillery::Kind of the aim
	int issued = 0;         // frame of the last order
	int closedUntil = 0;    // pop-up: no structure aim before this frame
	int aimed = 0;          // frame the current target was first aimed at
	int outLogged = -1;     // frame of the last "heavies out of reach" line
	std::vector<std::pair<int, int>> skip;  // (enemy id, until frame): aims released for no shot
};
}

class CArtilleryController final
	: public CUnitControllerBase<ArtilleryConfig, control::ArtilleryState>
	, public IArtilleryCensus {
public:
	explicit CArtilleryController(CCircuitAI* ai);
	const char* Name() const override { return "artillery"; }

	void Attach(CCircuitUnit* unit) override;
	void Detach(int unitId) override;
	bool Owns(CCircuitUnit* unit) const override;
	void Update() override;
	void RestoreAfterLease(CCircuitUnit*, int, int) override {}

	int CountNear(const springai::AIFloat3& site, float radius) const override;
	int EnemyStaticsNear(const springai::AIFloat3& site, float radius) const override;

protected:
	void OnPresetAssigned(int defId, int preset) override;

private:
	void Decide(CCircuitUnit* unit, control::ArtilleryState& s, int frame);
	void Order(CCircuitUnit* unit, control::ArtilleryState& s, int targetId, artillery::Kind kind,
		const springai::AIFloat3& pos, bool mobile, int frame);
	void Release(CCircuitUnit* unit, control::ArtilleryState& s, const char* why);
	artillery::DefFacts Facts(const CCircuitDef* def) const;
	const std::vector<int>* CountersFor(const CCircuitDef* def);

	CCircuitAI* ai;
	std::vector<artillery::Contact> scratch;  // reused per decision
	std::vector<springai::AIFloat3> scratchPos;
	std::vector<char> scratchMobile;
	bool countersBuilt = false;   // owner 2026-11-23: counter-artillery def ids (sorted)
	std::vector<int> t1Ids, t2Ids, counterT1, counterT2;
};

} // namespace circuit
