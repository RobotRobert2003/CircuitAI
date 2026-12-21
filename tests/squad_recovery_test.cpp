#include "task/fighter/SquadRecovery.h"
#include "task/fighter/NavalFormation.h"
#include "task/fighter/StaticDefencePolicy.h"

#include <cassert>
#include <utility>
#include <vector>

int main()
{
	using namespace circuit::squad_recovery;
	using namespace circuit::static_defence;

	assert(!LossExceeded(20, 15, .75f));
	assert(LossExceeded(20, 16, .75f));
	assert(!LossExceeded(4, 3, .75f));
	assert(LossExceeded(4, 4, .75f));
	assert(!LossExceeded(0, 0, .75f));
	assert(!LossExceeded(20, 16, 0.f));

	assert(RecoveryTarget(0, .10f) == 0);
	assert(RecoveryTarget(5, .10f) == 6);
	assert(RecoveryTarget(10, .10f) == 11);
	assert(RecoveryTarget(20, .10f) == 22);
	assert(RecoveryTarget(10, -1.f) == 10);

	SPolicy first;
	first.enabled = true;
	first.lossShare = .75f;
	first.largeFleetShips = 30;
	first.largeFleetLossShare = .50f;
	first.overfillShare = .10f;
	first.regroupRadius = 256.f;
	first.moveSeconds = 12;
	first.quietSeconds = 45;
	SPolicy same = first;
	SPolicy different = first;
	different.moveSeconds = 15;
	SPolicy differentLargeFleet = first;
	differentLargeFleet.largeFleetShips = 40;
	SPolicy differentQuiet = first;
	differentQuiet.quietSeconds = 60;
	assert(first.SameAs(same));
	assert(!first.SameAs(different));
	assert(first.SameAs(differentLargeFleet));
	assert(!first.SameAs(differentQuiet));

	assert(EffectiveLossShare(first,30)==.75f);
	assert(EffectiveLossShare(first,31)==.50f);
	SPolicy largeFleet=first;
	assert(!LossExceeded(31,15,EffectiveLossShare(largeFleet,31)));
	assert(LossExceeded(31,16,EffectiveLossShare(largeFleet,31)));

	SState fleet;
	fleet.policy = first;
	for (int id = 1; id <= 12; ++id) fleet.Add(id);
	for (int id = 1; id <= 9; ++id) fleet.Destroy(id);
	assert(!fleet.active);
	fleet.Destroy(10);
	fleet.NoteContact(300);
	assert(fleet.active);
	assert(fleet.target == 14);
	for (int id = 13; id <= 24; ++id) fleet.Add(id);
	fleet.Add(25);
	assert(fleet.members.size() == 14);
	fleet.rallyX=500.f; fleet.rallyZ=700.f; fleet.rallyMemberCount=14;
	assert(!fleet.TryResume(false));
	assert(fleet.active);
	assert(!fleet.RebuiltLongEnough(400));
	fleet.NoteContact(1749);
	assert(!fleet.RebuiltLongEnough(1749));
	assert(fleet.RebuiltLongEnough(1750));
	fleet.Remove(24);
	assert(!fleet.RebuiltLongEnough(1751));
	fleet.Add(24);
	assert(!fleet.RebuiltLongEnough(1752));
	assert(fleet.TryResume(true));
	assert(!fleet.active);
	assert(fleet.committed == 14);
	assert(fleet.rallyX<0.f && fleet.rallyZ<0.f && fleet.rallyMemberCount==0);
	assert(!QuietElapsed(-1, 2000, 45));
	assert(!QuietElapsed(300, 1649, 45));
	assert(QuietElapsed(300, 1650, 45));

	SState quietFallback;
	quietFallback.policy = first;
	quietFallback.policy.overfillShare = 0.f;
	for (int id = 1; id <= 10; ++id) quietFallback.Add(id);
	for (int id = 1; id <= 8; ++id) quietFallback.Destroy(id);
	assert(quietFallback.active);
	assert(quietFallback.target == 10);
	assert(!quietFallback.TryResume(true));
	assert(quietFallback.TryResume(true,true));
	assert(!quietFallback.active && quietFallback.committed == 2);

	assert(RequiresPack(460.f,700.f,6,7,128.f));
	assert(!RequiresPack(460.f,700.f,7,7,128.f));
	assert(!RequiresPack(900.f,700.f,1,7,128.f));
	assert(!RequiresPack(460.f,700.f,1,0,128.f));
	assert(!AttackPackReady(2,3));
	assert(AttackPackReady(3,3));
	assert(AttackPackReady(0,0));

	assert(circuit::naval_formation::Columns(1,5)==1);
	assert(circuit::naval_formation::Columns(7,5)==5);
	assert(circuit::naval_formation::Columns(30,0)==1);
	assert(circuit::naval_formation::ScriptOwnsCohesion(2,false,0.f));
	assert(circuit::naval_formation::ScriptOwnsCohesion(0,true,1200.f));
	assert(!circuit::naval_formation::ScriptOwnsCohesion(0,false,1200.f));
	assert(!circuit::naval_formation::ScriptOwnsCohesion(0,true,0.f));
	assert(circuit::naval_formation::AdvanceFraction(0.f,500.f)==1.f);
	assert(circuit::naval_formation::AdvanceFraction(400.f,500.f)==1.f);
	assert(circuit::naval_formation::AdvanceFraction(1000.f,500.f)==.5f);
	assert(circuit::naval_formation::AdvanceFraction(1000.f,0.f)==1.f);
	const circuit::naval_formation::SSlot firstRowLeft=
		circuit::naval_formation::Slot(0,7,5,72.f,96.f);
	const circuit::naval_formation::SSlot firstRowRight=
		circuit::naval_formation::Slot(4,7,5,72.f,96.f);
	const circuit::naval_formation::SSlot secondRowLeft=
		circuit::naval_formation::Slot(5,7,5,72.f,96.f);
	const circuit::naval_formation::SSlot secondRowRight=
		circuit::naval_formation::Slot(6,7,5,72.f,96.f);
	assert(firstRowLeft.across==-144.f && firstRowLeft.behind==0.f);
	assert(firstRowRight.across==144.f && firstRowRight.behind==0.f);
	assert(secondRowLeft.across==-36.f && secondRowLeft.behind==96.f);
	assert(secondRowRight.across==36.f && secondRowRight.behind==96.f);
	const std::vector<std::pair<float,float>> spread={{0,0},{400,0},{800,0}};
	const auto rendezvous=circuit::squad_recovery::EasiestRendezvous(spread);
	assert(rendezvous.first==400 && rendezvous.second==0);
	const auto forward=LimitRecoveryRally(0,0,1000,0,200,0);
	assert(forward.first==500 && forward.second==0);
	const auto alreadyForward=LimitRecoveryRally(0,0,1000,0,700,0);
	assert(alreadyForward.first==700 && alreadyForward.second==0);
	assert(circuit::squad_recovery::ChainConnected({{0,0},{80,0},{160,0}},100.f));
	assert(circuit::squad_recovery::ChainConnected({{0,0},{60,80},{120,160}},100.f));
	assert(!circuit::squad_recovery::ChainConnected(
		{{0,0},{80,0},{1000,0},{1080,0}},100.f));
	assert(!circuit::squad_recovery::ChainConnected({{0,0},{60,0},{200,0}},100.f));
	return 0;
}
