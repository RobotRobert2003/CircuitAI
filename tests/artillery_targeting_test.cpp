// D-493: the artillery fire-control rules (src/circuit/control/kernel/ArtilleryTargeting.h),
// one test per owner rule.
#include "control/kernel/ArtilleryTargeting.h"
#include <cstdio>
#include <string>
#include <vector>
using namespace circuit::artillery;

static int failures = 0;
static void Check(bool ok, const std::string& what)
{
	if (!ok) { ++failures; std::printf("FAIL: %s\n", what.c_str()); }
}

static DefFacts Nano() { DefFacts d; d.assist = true; return d; }
static DefFacts Rez() { DefFacts d; d.mobile = true; d.resurrect = true; d.costM = 120; return d; }
static DefFacts Tank(float cost, bool heavy = false) { DefFacts d; d.mobile = true; d.costM = cost; d.heavyRole = heavy; d.range = 400; return d; }
static DefFacts Turret(float range) { DefFacts d; d.range = range; d.costM = 300; return d; }
static DefFacts Factory() { DefFacts d; d.assist = true; d.buildOptions = true; return d; }

static void SupportBeforeEverything()
{
	Check(Classify(Nano(), 600) == Kind::Support, "a construction turret is support");
	Check(Classify(Rez(), 600) == Kind::Support, "a resurrection bot is support");
	Check(Classify(Factory(), 600) != Kind::Support, "a factory is not a construction turret");
	Check(Classify(Turret(1245), 600) == Kind::Static, "an armed structure is static");
	Check(Classify(DefFacts{}, 600) == Kind::None, "an unarmed structure is none");
	const std::vector<Contact> c = {{1, Kind::Static, 1600, 100}, {2, Kind::Heavy, 400, 50}, {3, Kind::Support, 0, 900}};
	Check(Choose(-1, c) == 2, "support is chosen over heavy and static");
}

static void HeavyOnlyWithinHalfRange()
{
	const float gun = 1380.f;
	Check(InReach({1, Kind::Heavy, 400, 600.f * 600.f}, gun, .5f), "a heavy at 600 is within half of 1380");
	Check(!InReach({1, Kind::Heavy, 400, 800.f * 800.f}, gun, .5f), "a heavy at 800 is not");
	Check(InReach({1, Kind::Static, 400, 1300.f * 1300.f}, gun, .5f), "a static at 1300 is in reach");
}

static void SpamNeverChosen()
{
	Check(Classify(Tank(50), 600) == Kind::None, "a cheap mobile unit is spam: never a target");
	Check(Classify(Tank(50, true), 600) == Kind::Heavy, "the heavy role makes it heavy");
	Check(Classify(Tank(900), 600) == Kind::Heavy, "cost at or over heavy_cost makes it heavy");
	Check(Classify(Tank(900), 0) == Kind::None, "heavy_cost 0: only the heavy role counts");
	Check(!InReach({1, Kind::None, 0, 0}, 1380, .5f), "a none contact is never in reach");
}

static void LongestRangeStaticFirst()
{
	const std::vector<Contact> c = {{1, Kind::Static, 430, 100}, {2, Kind::Static, 1245, 1000000}, {3, Kind::Static, 800, 10}};
	Check(Choose(-1, c) == 1, "the longest-range static first, however far");
	const std::vector<Contact> tie = {{1, Kind::Static, 800, 900}, {2, Kind::Static, 800, 100}};
	Check(Choose(-1, tie) == 1, "equal range: the nearer");
}

static void StaticKeptUntilDead()
{
	const std::vector<Contact> c = {{7, Kind::Static, 430, 100}, {8, Kind::Static, 1245, 100}};
	Check(Choose(7, c) == 0, "a static aim is kept while it lives, even with a longer-range static in reach");
	const std::vector<Contact> gone = {{8, Kind::Static, 1245, 100}};
	Check(Choose(7, gone) == 0, "once it is gone the next static is taken");
}

static void HigherKindPreempts()
{
	const std::vector<Contact> c = {{7, Kind::Static, 1245, 100}, {9, Kind::Support, 0, 100}};
	Check(Choose(7, c) == 1, "support preempts a static aim");
	const std::vector<Contact> h = {{9, Kind::Support, 0, 100}, {4, Kind::Heavy, 400, 100}};
	Check(Choose(9, h) == 0, "a heavy does not preempt support");
	Check(AimChangeAllowed(true, Kind::Static, Kind::Support), "INV-265: static to support is lawful");
	Check(!AimChangeAllowed(true, Kind::Static, Kind::Static), "INV-265: static to another static while the first is in reach is not");
	Check(AimChangeAllowed(false, Kind::Static, Kind::Static), "INV-265: after the first is gone it is");
}

static void HeavyAcrossTheWholeRange()
{
	// Owner 2026-11-30: heavy_share 1.0, a Banisher at 800 and a Sharpshooter at 900 count for an Eviscerator.
	Check(InReach({1, Kind::Heavy, 800, 800.f * 800.f}, 1380, 1.f), "a Banisher at 800 is in reach at share 1");
	Check(InReach({1, Kind::Heavy, 900, 1370.f * 1370.f}, 1380, 1.f), "a heavy at 1370 is in reach at share 1");
	Check(!InReach({1, Kind::Heavy, 900, 1400.f * 1400.f}, 1380, 1.f), "a heavy beyond the range is not");
	const std::vector<Contact> c = {{1, Kind::Heavy, 800, 800.f * 800.f}, {2, Kind::Heavy, 900, 900.f * 900.f}, {3, Kind::Mid, 0, 100, 400}};
	Check(c[Choose(-1, c)].id == 2, "the longer-range heavy (Sharpshooter 900) before the Banisher (800)");
}

static void MidBeforeEngine()
{
	Check(Classify(Tank(350), 600, 300) == Kind::Mid, "a mobile of 300-599 metal is mid");
	Check(Classify(Tank(250), 600, 300) == Kind::None, "cheaper is spam");
	Check(Classify(Tank(350), 600, 0) == Kind::None, "mid_cost 0: no mid");
	Check(Classify(Tank(900), 600, 300) == Kind::Heavy, "heavy stays heavy");
	Check(Classify(Turret(400), 600, 300) == Kind::Static, "a turret stays static");
	const std::vector<Contact> m = {{1, Kind::Mid, 400, 100, 320}, {2, Kind::Mid, 400, 900, 550}};
	Check(m[Choose(-1, m)].id == 2, "the more expensive mid first, however far");
	const std::vector<Contact> s = {{1, Kind::Mid, 400, 100, 550}, {2, Kind::Static, 400, 900, 300}};
	Check(s[Choose(-1, s)].id == 2, "a static before a mid");
	const std::vector<Contact> h = {{1, Kind::Mid, 400, 100, 550}, {2, Kind::Heavy, 800, 900, 1000}};
	Check(h[Choose(1, h)].id == 2, "a heavy preempts a mid aim");
	Check(CloseUnderFire(Kind::Mid, false), "a mid aim is dropped when a pop-up closes");
}

static void NoneReleasesToEngine()
{
	Check(Choose(7, {}) == -1, "nothing in reach: release to engine targeting");
}

static void CrowdingHoldsTheBlock()
{
	Check(!Crowded(1, 0, 2), "one gun: build");
	Check(Crowded(2, 0, 2), "two guns, no statics: hold");
	Check(Crowded(2, 2, 2), "two guns, two statics: hold");
	Check(!Crowded(2, 3, 2), "more statics than guns: more are called for");
	Check(!Crowded(9, 0, 0), "max 0 turns the rule off");
}

static void PopupClosesUnderFire()
{
	Check(CloseUnderFire(Kind::Static, false), "a structure aim is dropped under fire it cannot answer");
	Check(CloseUnderFire(Kind::None, false), "an idle gun stays closed");
	Check(!CloseUnderFire(Kind::Static, true), "an attacker in reach is answered");
	Check(!CloseUnderFire(Kind::Support, false), "a support aim keeps the gun open");
	Check(!CloseUnderFire(Kind::Heavy, false), "a heavy aim keeps the gun open");
}

static void CounterBeforeEverything()
{
	// Owner 2026-11-23: support > counter (enemy artillery gun or commander, marked by the controller) > heavy > static.
	const std::vector<Contact> c = {{3, Kind::Support, 0, 100}, {5, Kind::Counter, 1245, 900000}, {2, Kind::Heavy, 400, 50}, {6, Kind::Static, 1600, 10}};
	Check(c[Choose(-1, c)].id == 3, "a construction turret stays first");
	const std::vector<Contact> n = {{5, Kind::Counter, 1245, 900000}, {2, Kind::Heavy, 400, 50}, {6, Kind::Static, 1600, 10}};
	Check(n[Choose(-1, n)].id == 5, "a counter gun or commander is aimed before heavy and static");
	Check(n[Choose(2, n)].id == 5, "a counter gun preempts a heavy aim");
	Check(c[Choose(5, c)].id == 3, "support preempts a counter aim");
	Check(AimChangeAllowed(true, Kind::Heavy, Kind::Counter), "INV-265: heavy to counter is lawful");
	Check(InReach({5, Kind::Counter, 1245, 1300.f * 1300.f}, 1380, .5f), "a counter gun counts at full range");
	Check(!CloseUnderFire(Kind::Counter, false), "a counter aim keeps a pop-up open");
}

int main()
{
	SupportBeforeEverything();
	CounterBeforeEverything();
	HeavyOnlyWithinHalfRange();
	SpamNeverChosen();
	LongestRangeStaticFirst();
	StaticKeptUntilDead();
	HigherKindPreempts();
	NoneReleasesToEngine();
	HeavyAcrossTheWholeRange();
	MidBeforeEngine();
	CrowdingHoldsTheBlock();
	PopupClosesUnderFire();
	if (failures > 0) { std::printf("artillery_targeting_test: %d failure(s)\n", failures); return 1; }
	std::printf("artillery_targeting_test: OK\n");
	return 0;
}
