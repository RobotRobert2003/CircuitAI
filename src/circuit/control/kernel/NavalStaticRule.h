/*
 * NavalStaticRule.h
 *
 * Owner 2026-12-16 (Deeploria Fields, AI 11 Argonauts lost to Urchins): the engine-free rule
 * for a naval hull and an enemy armed static defence.
 *
 * - A hull outranges a static when it can stand at `standoff` x its true (height-aware) reach
 *   and still be outside the static's true reach plus `keepOutMargin`.
 * - A hull that does not outrange a static never takes it as a target and never moves into its
 *   reach, unless its task attacks that static with at least `packShips` such hulls at once.
 * - A hull that outranges a static engages it from `standoff` x its true reach, and fires
 *   `ghostVolleys` volleys at its ghost image (out of radar and LOS) like artillery does.
 * - A pack gathers outside the reach first and goes in with one attack command each, in one frame.
 *
 * KeepOut bends one MOVE leg so it never enters a forbidden reach circle. No engine calls,
 * no allocation: O(passes x circles). Test: tests/naval_static_rule_test.cpp.
 */

#ifndef SRC_CIRCUIT_CONTROL_KERNEL_NAVALSTATICRULE_H_
#define SRC_CIRCUIT_CONTROL_KERNEL_NAVALSTATICRULE_H_

#include <algorithm>
#include <cmath>
#include <cstddef>

namespace circuit::naval_static {

struct SPolicy {
	bool enabled = false;        // off unless a profile script turns it on (SetNavalStaticPolicy)
	bool seaOnly = true;         // only statics standing in water count (owner: "sea static")
	float standoff = 0.98f;      // fraction of true reach an outranging hull fires from
	float keepOutMargin = 32.f;  // elmos added to a static's true reach for the keep-out circle
	int packShips = 5;           // outranged hulls that may attack a static together at once
	int ghostVolleys = 2;        // volleys at a ghost image, per dark period
	float ghostApproach = 600.f; // unused since 2026-12-17 (a ghost is picked only from a firing position); kept for the script API
	// Owner 2026-12-17: the pack attacks like rocket artillery on a heavy (ArtySnipeStep synced volley):
	// outranged hulls gather at a ring packHoldBand outside the keep-out circle, then all get one attack
	// command in the same frame.
	float packHoldBand = 150.f;  // the gathering ring: static reach + keepOutMargin + this
	float packWaveBand = 500.f;  // a hull within ring + this is sailing in: the wave waits for it
	int packWaitSeconds = 20;    // packShips at the ring go after this long even with more sailing in
	int packJoinEngaged = 2;     // a hull reaching the ring later joins once this many fired hulls fight
	int packAttackSeconds = 30;  // the wave's attack order lasts this long, then is renewed or the pack falls back
};

// Why a gathered wave goes now (ArtySnipeStep stage 2: all at the ring, one was hit, or the wait ran out).
enum class WaveGo { HOLD, ALL, HIT, WAITED };
inline WaveGo PackWaveRelease(int atRing, int sailingIn, bool hit, int heldFrames, int waitFrames, const SPolicy& policy)
{
	if ((policy.packShips <= 0) || (atRing < policy.packShips)) return WaveGo::HOLD;   // PackAllowed
	if (sailingIn <= 0) return WaveGo::ALL;
	if (hit) return WaveGo::HIT;
	if (heldFrames >= waitFrames) return WaveGo::WAITED;
	return WaveGo::HOLD;
}

inline bool Outranges(float ownReach, float staticReach, const SPolicy& policy)
{
	if (!(ownReach > 0.f) || !std::isfinite(ownReach) || !std::isfinite(staticReach)) return false;
	return ownReach * policy.standoff >= staticReach + std::max(0.f, policy.keepOutMargin);
}

// Outranged hulls may attack the static only as a pack of at least packShips at once.
inline bool PackAllowed(int outrangedShooters, const SPolicy& policy)
{
	return policy.packShips > 0 && outrangedShooters >= policy.packShips;
}

// A task may take a static as its target when some member outranges it, or the outranged
// members that can shoot it form a pack.
inline bool TaskMayTarget(int outrangingShooters, int outrangedShooters, const SPolicy& policy)
{
	return outrangingShooters > 0 || PackAllowed(outrangedShooters, policy);
}

struct SCircle {
	float x = 0.f, z = 0.f, r = 0.f;
};

// Bends the leg here -> goal (x, z only) so it stays outside every circle:
// 1. here inside a circle: step straight out of it (exitStep past the edge), away from its centre;
// 2. goal inside a circle: the goal moves to that circle's edge on the side facing the goal;
// 3. the leg crosses a circle: the goal stops short where the leg would enter it.
// Repeats while a fix entered another circle (at most `passes`); if the leg still is not clear,
// the goal is here (hold), or the step out when here is inside. Returns true if the goal changed.
inline bool KeepOut(float hx, float hz, float& gx, float& gz,
	const SCircle* circles, std::size_t count, float exitStep = 48.f, int passes = 4)
{
	if (circles == nullptr || count == 0) return false;
	const float ox = gx, oz = gz;
	const auto inside = [](float x, float z, const SCircle& c) {
		const float dx = x - c.x, dz = z - c.z;
		return dx * dx + dz * dz < c.r * c.r;
	};
	// 1. already inside: leave by the shortest way out of the deepest circle
	for (std::size_t i = 0; i < count; ++i) {
		const SCircle& c = circles[i];
		if (!inside(hx, hz, c)) continue;
		float dx = hx - c.x, dz = hz - c.z;
		float len = std::sqrt(dx * dx + dz * dz);
		if (len < 1.f) {   // on the centre: away along the leg's reverse, else +x
			dx = hx - gx; dz = hz - gz;
			len = std::sqrt(dx * dx + dz * dz);
			if (len < 1.f) { dx = 1.f; dz = 0.f; len = 1.f; }
		}
		gx = c.x + dx / len * (c.r + exitStep);
		gz = c.z + dz / len * (c.r + exitStep);
		return true;
	}
	for (int pass = 0; pass < passes; ++pass) {
		bool changed = false;
		for (std::size_t i = 0; i < count; ++i) {
			const SCircle& c = circles[i];
			// 2. goal inside: to the edge (plus one elmo)
			if (inside(gx, gz, c)) {
				float dx = gx - c.x, dz = gz - c.z;
				float len = std::sqrt(dx * dx + dz * dz);
				if (len < 1.f) { dx = hx - c.x; dz = hz - c.z; len = std::sqrt(dx * dx + dz * dz); }
				if (len < 1.f) { dx = 1.f; dz = 0.f; len = 1.f; }
				gx = c.x + dx / len * (c.r + 1.f);
				gz = c.z + dz / len * (c.r + 1.f);
				changed = true;
			}
			// 3. leg crosses: first entry parameter t of |h + t (g - h) - c| = r
			const float vx = gx - hx, vz = gz - hz;
			const float a = vx * vx + vz * vz;
			if (a < 1.f) continue;
			const float fx = hx - c.x, fz = hz - c.z;
			const float b = 2.f * (fx * vx + fz * vz);
			const float cc = fx * fx + fz * fz - c.r * c.r;
			const float disc = b * b - 4.f * a * cc;
			if (disc <= 0.f) continue;
			const float root = std::sqrt(disc);
			const float t1 = (-b - root) / (2.f * a);
			const float t2 = (-b + root) / (2.f * a);
			if (t2 <= 0.f || t1 >= 1.f) continue;   // circle behind or beyond the leg
			const float stop = std::max(0.f, t1 - 2.f / std::sqrt(a));   // two elmos short of the edge
			gx = hx + vx * stop;
			gz = hz + vz * stop;
			changed = true;
		}
		if (!changed) break;
		if (pass == passes - 1) {   // still bending after the last pass: hold
			gx = hx; gz = hz;
		}
	}
	return (gx != ox) || (gz != oz);
}

// Ghost volleys: the hull is done with a ghost once its fire events span (volleys - 1)
// reloads from the first shot after the order (sampled, so a missed middle shot still counts).
inline bool GhostVolleysDone(int firstShot, int lastShot, int volleys, int reloadFrames)
{
	if (volleys <= 0) return true;
	if (firstShot < 0 || lastShot < firstShot) return false;
	if (volleys == 1) return true;
	const int span = (volleys - 1) * std::max(1, reloadFrames);
	return lastShot - firstShot >= span * 9 / 10;
}

} // namespace circuit::naval_static

#endif // SRC_CIRCUIT_CONTROL_KERNEL_NAVALSTATICRULE_H_
