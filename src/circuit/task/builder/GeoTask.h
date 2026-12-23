/*
 * GeoTask.h
 *
 *  Created on: Jun 25, 2021
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_TASK_BUILDER_GEOTASK_H_
#define SRC_CIRCUIT_TASK_BUILDER_GEOTASK_H_

#include "task/builder/BuilderTask.h"

#include <map>
#include <vector>

namespace circuit {

class CBGeoTask final: public IBuilderTask {
public:
	CBGeoTask(ITaskModule* mgr, Priority priority,
			  CCircuitDef* buildDef, int spotId, const springai::AIFloat3& position,
			  SResource cost, int timeout);
	CBGeoTask(ITaskModule* mgr);  // Load
	virtual ~CBGeoTask();

protected:
	virtual void Cancel() override;

	virtual bool Execute(CCircuitUnit* unit) override;
	// Vent beside lava: move to a dry stand in range first; returns the build order's options.
	short ParkOnDryStand(CCircuitUnit* unit, int frame);
	// 3D distance from pos to the site (the engine's build range is 3D)
	float SiteDist3(const springai::AIFloat3& pos) const;
	// Build (or repair the frame) now, from where the unit stands; false: the site is refused
	bool OrderBuildHere(CCircuitUnit* unit, short options, int frame);
	// In the engine's range: no obstruct nudge and no re-task (see the .cpp)
	virtual bool Reevaluate(CCircuitUnit* unit) override;

public:
	virtual void RemoveAssignee(CCircuitUnit* unit) override;
	virtual void OnUnitIdle(CCircuitUnit* unit) override;
	virtual void OnUnitMoveFailed(CCircuitUnit* unit) override;
	virtual void SetBuildPos(const springai::AIFloat3& pos) override;

private:
	virtual bool Load(std::istream& is) override;
	virtual void Save(std::ostream& os) const override;

	int spotId;
	// Stand mode (lava vents, see ParkOnDryStand): each builder's current stand, the stands
	// the engine failed to reach, and a cap on the in-range re-orders / re-parks per task.
	std::map<CCircuitUnit*, springai::AIFloat3> stands;
	std::map<CCircuitUnit*, std::vector<springai::AIFloat3>> badStands;
	int standKicks = 0;
};

} // namespace circuit

#endif // SRC_CIRCUIT_TASK_BUILDER_GEOTASK_H_
