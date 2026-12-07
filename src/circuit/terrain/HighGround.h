/*
 * HighGround.h
 *
 * Owner 2026-11-30: static artillery (T1 Agitator / Amputator / Gauntlet, T2 Persecutor /
 * Rattlesnake / Eviscerator) goes onto nearby higher ground when there is a buildable spot
 * within `radius` of the planned site that the builder can reach: a ballistic gun up high
 * gets extra range. Otherwise the planned site stands.
 */

#ifndef SRC_CIRCUIT_TERRAIN_HIGHGROUND_H_
#define SRC_CIRCUIT_TERRAIN_HIGHGROUND_H_

#include "AIFloat3.h"

namespace circuit {

class CCircuitAI;
class CCircuitDef;
class CCircuitUnit;

/*
 * The highest sample at least minGain elmos above `site` within `radius` of it (rings of
 * 48 elmos, ~48 elmos apart round each ring: at most ~130 cached-grid height reads), that
 * the def can be built on, that `builder` reaches within its build distance, that lies
 * outside known enemy porc reach (when `site` does), and that is no more than maxForward
 * elmos further along `forward` (a unit vector; zero = no limit) than `site`. Only the 8
 * highest samples get the engine checks. Returns `site` when none qualifies. A builder reaches a site
 * only from a walkable standing spot within its build distance in 3D. airOnly (optional) receives the
 * highest buildable candidate no ground standing spot reaches (x < 0: none), for an air-constructor fallback.
 *
 * Owner 2026-12-04 (All That Glitters, AI 10: Rattlesnake on a slope at ~314 with a ~525 plateau 280 elmos
 * ahead): with airPrefer >= 0 the air search also takes samples up to airForward elmos ahead (air-only: one a
 * ground spot reaches there still is not a ground candidate), and when the best air-only spot stands at least
 * airPrefer above the best ground candidate, `site` is returned so the caller asks AIR for the higher ground.
 * airPrefer < 0: the old behaviour (a reachable ground spot always wins, air only within maxForward).
 *
 * Owner 2026-12-04 (Stronghold, AI 14: Gauntlet moved +31 within 300 while a ~455 plateau stood 430 elmos to
 * the side): with farRadius > radius, rings out to farRadius also count, needing minGain + farGain there.
 */
springai::AIFloat3 HighGroundSite(CCircuitAI* ai, CCircuitDef* def, const springai::AIFloat3& site,
	CCircuitUnit* builder, const springai::AIFloat3& forward, float radius, float minGain, float maxForward,
	springai::AIFloat3* airOnly = nullptr, float airForward = -1.f, float airPrefer = -1.f,
	float farRadius = -1.f, float farGain = 0.f);

} // namespace circuit

#endif // SRC_CIRCUIT_TERRAIN_HIGHGROUND_H_
