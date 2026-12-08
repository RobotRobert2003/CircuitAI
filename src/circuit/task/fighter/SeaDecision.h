#ifndef SRC_CIRCUIT_TASK_FIGHTER_SEADECISION_H_
#define SRC_CIRCUIT_TASK_FIGHTER_SEADECISION_H_

#include <limits>
#include <string>
#include <vector>

namespace circuit {

struct SSeaGroupInput {
	int id = -1, flags = 0;
	float x = 0.f, z = 0.f, cost = 0.f, influence = 0.f;
};

// Values only: task-owned snapshots. Evaluation flags distinguish unvisited
// operands from an actual non-finite result; neither is zero threat.
struct SSeaCandidate {
	int id = -1;
	int group = -1;
	const char* reason = "not evaluated";
	float x = 0.f, z = 0.f;
	float cost = 0.f;
	float influence = std::numeric_limits<float>::quiet_NaN();
	float scale = std::numeric_limits<float>::quiet_NaN();
	float allyInfluence = std::numeric_limits<float>::quiet_NaN();
	float metric = std::numeric_limits<float>::quiet_NaN();
	float checkPower = std::numeric_limits<float>::quiet_NaN();
	bool influenceEvaluated = false, scaleEvaluated = false;
	bool allyInfluenceEvaluated = false, metricEvaluated = false, checkPowerEvaluated = false;
	int ownHull = -1;
	const char* phase = "";
	float weaponRange = 0.f;
	bool rangeEvaluated = false;
	int observedFrame = -1;
	float enemyBaseDistance = 0.f;
	bool enemyBaseDistanceEvaluated = false;
	int groupInputFrame = -1;
	std::vector<SSeaGroupInput> groupInputs;
	std::vector<int> members;
};

struct SSeaDecision {
	int frame = -1;
	const char* status = "not evaluated";
	const char* activity = "not observed";
	int activityFrame = -1;
	float baseDistanceSq = 0.f;
	std::vector<SSeaCandidate> candidates;
	int microFrame = -1;
	std::vector<SSeaCandidate> microCandidates;
	const char* gate = "not evaluated";
	float power = 0.f, modifier = 0.f, allyInfluenceSafe = 0.f;
	bool baseDistanceEvaluated = false, allySafeEvaluated = false;
};

} // namespace circuit
#endif
