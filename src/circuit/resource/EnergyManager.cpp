/*
 * EnergyManager.cpp
 *
 *  Created on: Jun 25, 2021
 *      Author: rlcevg
 */

#include "resource/EnergyManager.h"
#include "module/EconomyManager.h"
#include "terrain/TerrainManager.h"
#include "CircuitAI.h"
#include "util/Utils.h"

#include "spring/SpringCallback.h"
#include "spring/SpringMap.h"

#include "Feature.h"
#include "FeatureDef.h"
#include "Log.h"

namespace circuit {

using namespace springai;

CEnergyManager::CEnergyManager(CCircuitAI* circuit, CEnergyData* energyData)
		: circuit(circuit)
		, energyData(energyData)
{
	if (!energyData->IsInitialized()) {
		ParseGeoSpots("init");
	}
}

CEnergyManager::~CEnergyManager()
{
}

bool CEnergyManager::RescanIfEmpty(int frame)
{
	if (!energyData->IsEmpty() || (energyData->GetScanFrame() == frame)) {
		return false;
	}
	energyData->SetScanFrame(frame);
	ParseGeoSpots("rescan");
	return !energyData->IsEmpty();
}

void CEnergyManager::ParseGeoSpots(const char* when)
{
	std::vector<AIFloat3> spots;
	int geoCount = 0, outside = 0, terrain = 0;

	CCircuitDef* geoDef = circuit->GetEconomyManager()->GetSideInfo().geoDef;
	CTerrainManager* terrainMgr = circuit->GetTerrainManager();
	const unsigned width = circuit->GetMap()->GetWidth();
	const unsigned height = circuit->GetMap()->GetHeight();
	const int xsize = geoDef->GetDef()->GetXSize();
	const int zsize = geoDef->GetDef()->GetZSize();
	std::vector<Feature*> features = circuit->GetCallback()->GetFeatures();
	for (Feature* feature : features) {
		FeatureDef* featDef = feature->GetDef();
		const bool isGeo = featDef->IsGeoThermal();
		delete featDef;
		if (!isGeo) {
			continue;
		}
		++geoCount;
		// TODO: if( !TM->waterIsHarmful || cb->GetElevation(position.x,position.z) >= 0 ) ?
		AIFloat3 pos = feature->GetPosition();
//		CTerrainManager::SnapPosition(pos);  // IBuilderTask::SetBuildPos uses CTerrainManager::Pos2BuildPos(cdef, position)
		const unsigned x1 = int(pos.x) / SQUARE_SIZE - (xsize / 2), x2 = x1 + xsize;
		const unsigned z1 = int(pos.z) / SQUARE_SIZE - (zsize / 2), z2 = z1 + zsize;
		if (!((x1 < x2) && (x2 < width) && (z1 < z2) && (z2 < height))) {
			++outside;
			circuit->LOG("[GeoScan] %s: vent %i,%i outside the map", when, int(pos.x), int(pos.z));
		} else if (!terrainMgr->CanBeBuiltAt(geoDef, pos)) {
			++terrain;
			circuit->LOG("[GeoScan] %s: vent %i,%i refused by terrain", when, int(pos.x), int(pos.z));
		} else {
			spots.push_back(pos);
		}
	}
	const int featureCount = static_cast<int>(features.size());
	utils::free_clear(features);

	// One line per scan (init once per process, rescan at most a few times):
	// tells a map whose vents the engine has not yet created from one whose
	// vents the terrain check refuses.
	circuit->LOG("[GeoScan] %s frame %i: %i features, %i geo vents, %i outside, %i refused by terrain, %i spots",
			when, circuit->GetLastFrame(), featureCount, geoCount, outside, terrain, static_cast<int>(spots.size()));
	energyData->Init(std::move(spots));
}

bool CEnergyManager::IsSpotValid(int index, const AIFloat3& pos) const
{
	if ((index < 0) || ((size_t)index >= GetSpots().size())) {
		return false;
	}
	return geom::is_equal_pos(GetSpots()[index], pos);
}

} // namespace circuit
