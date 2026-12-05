#ifndef SRC_CIRCUIT_TASK_FIGHTER_SQUADRECOVERY_H_
#define SRC_CIRCUIT_TASK_FIGHTER_SQUADRECOVERY_H_

#include <algorithm>
#include <cmath>
#include <limits>
#include <set>
#include <utility>
#include <vector>

namespace circuit::squad_recovery {

struct SPolicy {
	bool enabled = false;
	float lossShare = 0.f;
	float overfillShare = 0.f;
	float regroupRadius = 0.f;
	int moveSeconds = 0;
	int largeFleetShips = 0;
	float largeFleetLossShare = 0.f;

	bool SameAs(const SPolicy& other) const
	{
		return enabled == other.enabled
			&& lossShare == other.lossShare
			&& largeFleetShips == other.largeFleetShips
			&& largeFleetLossShare == other.largeFleetLossShare
			&& overfillShare == other.overfillShare
			&& regroupRadius == other.regroupRadius
			&& moveSeconds == other.moveSeconds;
	}
};

inline float EffectiveLossShare(const SPolicy& policy, int committed)
{
	return policy.largeFleetShips>0 && policy.largeFleetLossShare>0.f
		&& committed>policy.largeFleetShips
		? policy.largeFleetLossShare
		: policy.lossShare;
}

inline bool LossExceeded(int committed, int destroyed, float lossShare)
{
	return committed > 0 && destroyed > 0 && std::isfinite(lossShare)
		&& lossShare > 0.f && lossShare <= 1.f
		&& double(destroyed) > double(committed) * double(lossShare);
}

inline int RecoveryTarget(int committed, float overfillShare)
{
	if (committed <= 0) return 0;
	const float share = std::isfinite(overfillShare) ? std::max(0.f, overfillShare) : 0.f;
	const double rawTarget = double(committed) * (1.0 + double(share));
	const double nearest = std::round(rawTarget);
	const double target = std::abs(rawTarget - nearest) < 1e-6
		? nearest : std::ceil(rawTarget);
	return target >= double(std::numeric_limits<int>::max())
		? std::numeric_limits<int>::max()
		: int(target);
}

inline bool CloselyGrouped(const std::vector<std::pair<float,float>>& positions,
	float radius)
{
	const float sqRadius=radius*radius;
	if (positions.empty() || !std::isfinite(radius) || radius<0.f) return false;
	if (positions.size()==1) return true;
	for (size_t i=0;i<positions.size();++i) {
		bool connected=false;
		for (size_t j=0;j<positions.size();++j) {
			if (i==j) continue;
			const float dx=positions[i].first-positions[j].first;
			const float dz=positions[i].second-positions[j].second;
			if (dx*dx+dz*dz<=sqRadius) { connected=true; break; }
		}
		if (!connected) return false;
	}
	return true;
}

inline std::pair<float,float> EasiestRendezvous(
	const std::vector<std::pair<float,float>>& positions)
{
	if (positions.empty()) return {};
	size_t best=0;
	double bestCost=std::numeric_limits<double>::max();
	for (size_t candidate=0;candidate<positions.size();++candidate) {
		double cost=0;
		for (const auto& p:positions) {
			const double dx=double(p.first)-double(positions[candidate].first);
			const double dz=double(p.second)-double(positions[candidate].second);
			cost+=dx*dx+dz*dz;
		}
		if (cost<bestCost) { bestCost=cost; best=candidate; }
	}
	return positions[best];
}

inline std::pair<float,float> LimitRecoveryRally(
	float homeX,float homeZ,float frontX,float frontZ,float rallyX,float rallyZ)
{
	const double homeToFrontX=double(frontX)-homeX;
	const double homeToFrontZ=double(frontZ)-homeZ;
	const double homeToRallyX=double(rallyX)-homeX;
	const double homeToRallyZ=double(rallyZ)-homeZ;
	const double frontDistance=homeToFrontX*homeToFrontX+homeToFrontZ*homeToFrontZ;
	if (frontDistance<=1.0
		|| homeToRallyX*homeToRallyX+homeToRallyZ*homeToRallyZ>=frontDistance*.25)
		return {rallyX,rallyZ};
	return {homeX+frontX*.0f+float(homeToFrontX*.5),
		homeZ+frontZ*.0f+float(homeToFrontZ*.5)};
}

struct SState {
	SPolicy policy;
	float homeX = -1.f, homeZ = -1.f;
	float rallyX = -1.f, rallyZ = -1.f;
	std::set<int> members;
	std::set<int> definitions;
	int committed = 0;
	int destroyed = 0;
	int target = 0;
	bool active = false;
	bool triggered = false;
	int nextDiagnosticFrame = -1;
	int nextReconcileFrame = -1;
	size_t rallyMemberCount = 0;

	void Add(int unit)
	{
		members.insert(unit);
		if (!active) committed = std::max(committed, int(members.size()));
	}

	void Remove(int unit)
	{
		members.erase(unit);
	}

	void Destroy(int unit)
	{
		const bool present = members.erase(unit) > 0;
		if (!present || !policy.enabled) return;
		++destroyed;
		if (!active && LossExceeded(committed, destroyed,
			EffectiveLossShare(policy, committed))) {
			active = true;
			triggered = true;
			target = RecoveryTarget(committed, policy.overfillShare);
			rallyX = -1.f;
			rallyZ = -1.f;
			rallyMemberCount = 0;
		}
	}

	bool TryResume(bool compact)
	{
		if (!active || !compact || int(members.size()) < target) return false;
		active = false;
		committed = int(members.size());
		destroyed = 0;
		target = 0;
		rallyX = -1.f;
		rallyZ = -1.f;
		rallyMemberCount = 0;
		return true;
	}
};

} // namespace circuit::squad_recovery

#endif // SRC_CIRCUIT_TASK_FIGHTER_SQUADRECOVERY_H_
