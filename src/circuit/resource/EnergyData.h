/*
 * EnergyData.h
 *
 *  Created on: Jun 25, 2021
 *      Author: rlcevg
 */

#ifndef SRC_CIRCUIT_RESOURCE_ENERGYDATA_H_
#define SRC_CIRCUIT_RESOURCE_ENERGYDATA_H_

#include "AIFloat3.h"

#include <vector>

namespace circuit {

class CEnergyData final {
public:
	using Geos = std::vector<springai::AIFloat3>;

	CEnergyData();
	~CEnergyData();
	void Init(const Geos&& spots);

	bool IsInitialized() const { return isInitialized; }
	bool IsEmpty() const { return spots.empty(); }
	// Geo-rescan: a map script (LuaGaia featureplacer, e.g. All That Simmers) may
	// place its vents after the first scan; the frame of the last rescan keeps it
	// to one scan per frame for every AI sharing this data.
	int GetScanFrame() const { return scanFrame; }
	void SetScanFrame(int frame) { scanFrame = frame; }

	const Geos& GetSpots() const { return spots; }

private:
	bool isInitialized;
	int scanFrame = -1;
	Geos spots;
};

} // namespace circuit

#endif // SRC_CIRCUIT_RESOURCE_ENERGYDATA_H_
