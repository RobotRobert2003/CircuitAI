// Engine-free tests of src/circuit/control/kernel/NavalStaticRule.h (owner 2026-12-16, Deeploria
// Fields: Argonauts must not take on Urchins that outrange them unless 5 attack together).
#include "../src/circuit/control/kernel/NavalStaticRule.h"

#include <cmath>
#include <cstdio>

using namespace circuit::naval_static;

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #cond); ++failures; } } while (0)

static bool Inside(float x, float z, const SCircle& c)
{
	const float dx = x - c.x, dz = z - c.z;
	return dx * dx + dz * dz < c.r * c.r;
}

// Samples the leg here -> goal and reports whether any point enters a circle.
static bool LegEnters(float hx, float hz, float gx, float gz, const SCircle* cs, int n)
{
	for (int s = 0; s <= 200; ++s) {
		const float t = s / 200.f;
		const float x = hx + (gx - hx) * t, z = hz + (gz - hz) * t;
		for (int i = 0; i < n; ++i) if (Inside(x, z, cs[i])) return true;
	}
	return false;
}

static void TestOutranges()
{
	SPolicy p;
	// Argonaut torpedo 460 vs Urchin / Harpoon / Stheno torpedo launchers 500: outranged.
	CHECK(!Outranges(460.f, 500.f, p));
	// Destroyer cannon 700 vs a 500 torpedo launcher: 686 >= 532.
	CHECK(Outranges(700.f, 500.f, p));
	// Destroyer 700 vs floating HLT 630: 686 >= 662.
	CHECK(Outranges(700.f, 630.f, p));
	// Destroyer 700 vs Moray 915: outranged.
	CHECK(!Outranges(700.f, 915.f, p));
	CHECK(!Outranges(0.f, 100.f, p));
	CHECK(!Outranges(NAN, 100.f, p));
}

static void TestPack()
{
	SPolicy p;
	CHECK(!PackAllowed(4, p));
	CHECK(PackAllowed(5, p));
	CHECK(TaskMayTarget(1, 0, p));
	CHECK(!TaskMayTarget(0, 4, p));
	CHECK(TaskMayTarget(0, 5, p));
	p.packShips = 0;
	CHECK(!PackAllowed(100, p));
}

static void TestKeepOut()
{
	const SCircle urchin{1000.f, 1000.f, 532.f};
	// Goal on the static: stops at the edge, outside.
	{
		float gx = 1000.f, gz = 1000.f;
		CHECK(KeepOut(0.f, 1000.f, gx, gz, &urchin, 1));
		CHECK(!Inside(gx, gz, urchin));
		CHECK(!LegEnters(0.f, 1000.f, gx, gz, &urchin, 1));
	}
	// Leg passing through: truncated before entry.
	{
		float gx = 2000.f, gz = 1000.f;
		CHECK(KeepOut(0.f, 1000.f, gx, gz, &urchin, 1));
		CHECK(!LegEnters(0.f, 1000.f, gx, gz, &urchin, 1));
		CHECK(gx > 400.f && gx < 1000.f - 532.f + 1.f);
	}
	// Leg clear of the circle: unchanged.
	{
		float gx = 2000.f, gz = 0.f;
		CHECK(!KeepOut(0.f, 0.f, gx, gz, &urchin, 1));
		CHECK(gx == 2000.f && gz == 0.f);
	}
	// Hull inside: steps out radially past the edge.
	{
		float gx = 1000.f, gz = 1000.f;
		CHECK(KeepOut(1200.f, 1000.f, gx, gz, &urchin, 1));
		CHECK(!Inside(gx, gz, urchin));
		CHECK(gx > 1000.f + 532.f);
	}
	// Two circles: result never inside either and the leg is clear.
	{
		const SCircle two[2] = {{1000.f, 1000.f, 532.f}, {1700.f, 1000.f, 532.f}};
		float gx = 1350.f, gz = 1000.f;
		KeepOut(0.f, 1000.f, gx, gz, two, 2);
		CHECK(!Inside(gx, gz, two[0]) && !Inside(gx, gz, two[1]));
		CHECK(!LegEnters(0.f, 1000.f, gx, gz, two, 2));
	}
}

static void TestGhostVolleys()
{
	CHECK(!GhostVolleysDone(-1, -1, 2, 39));
	CHECK(!GhostVolleysDone(100, 100, 2, 39));
	CHECK(GhostVolleysDone(100, 136, 2, 39));   // 36 >= 39 * 0.9
	CHECK(GhostVolleysDone(100, 100, 1, 39));
	CHECK(GhostVolleysDone(-1, -1, 0, 39));
}

static void TestPackWave()
{
	SPolicy p;   // packShips 5
	// fewer than packShips at the ring: hold, whatever else
	CHECK(PackWaveRelease(4, 0, true, 100000, 600, p) == WaveGo::HOLD);
	// all of them at the ring, none sailing in: go
	CHECK(PackWaveRelease(5, 0, false, 0, 600, p) == WaveGo::ALL);
	// one more sailing in: wait for it, unless one was hit or the wait ran out
	CHECK(PackWaveRelease(6, 1, false, 30, 600, p) == WaveGo::HOLD);
	CHECK(PackWaveRelease(6, 1, true, 30, 600, p) == WaveGo::HIT);
	CHECK(PackWaveRelease(6, 1, false, 600, 600, p) == WaveGo::WAITED);
	p.packShips = 0;   // no pack ever
	CHECK(PackWaveRelease(9, 0, false, 0, 600, p) == WaveGo::HOLD);
}

int main()
{
	TestOutranges();
	TestPack();
	TestKeepOut();
	TestGhostVolleys();
	TestPackWave();
	if (failures == 0) std::printf("naval_static_rule_test: all passed\n");
	return failures == 0 ? 0 : 1;
}
