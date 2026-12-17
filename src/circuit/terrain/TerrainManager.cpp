#include "terrain/ReservationCandidates.h"
/*
 * TerrainManager.cpp
 *
 *  Created on: Dec 6, 2014
 *      Author: rlcevg
 */

#include "terrain/TerrainManager.h"
#include "terrain/MovementDestination.h"
#include "terrain/ReachDestination.h"
#include "terrain/LayoutRanking.h"
#include "terrain/EconomySpine.h"
#include "terrain/EconomyPad.h"
#include "terrain/AirPadGeometry.h"
#include "terrain/ReservationClaim.h"
#include "terrain/CoastalSupport.h"
#include "terrain/NavalGeometry.h"
#include "Sim/MoveTypes/MoveDefHandler.h"
#include "terrain/BlockRectangle.h"
#include "terrain/BlockCircle.h"
#include "terrain/path/PathFinder.h"
#include "terrain/path/QueryPathWide.h"
#include "map/ThreatMap.h"
#include "map/MapManager.h"
#include "map/InfluenceMap.h"
#include "module/EconomyManager.h"
#include "module/BuilderManager.h"  // UpdateAreaUsers, DescribeBuildIntents
#include "module/FactoryManager.h"
#include "resource/MetalManager.h"
#include "resource/EnergyManager.h"
#include "scheduler/Scheduler.h"
#include "setup/SetupManager.h"
#include "unit/CircuitUnit.h"
#include "unit/ally/AllyUnit.h"
#include "CircuitAI.h"
#include "util/Utils.h"
#include "util/Profiler.h"
#include "util/Performance.h"
#include "json/json.h"

#include "spring/SpringMap.h"
#include "spring/SpringCallback.h"

#include "OOAICallback.h"
#include "WeaponDef.h"
#include "Pathing.h"
#include "MoveData.h"
#include "Log.h"

#include <algorithm>
#include <array>
#include <limits>
#include <cmath>
#include <chrono>
#include <cstdlib>

// D-083 diagnosis (KI-419): any layout call over SLOW_CALL_MS is logged with its
// cost, so a sim stall names the function that caused it.
namespace {
inline circuit::layout_rank::Pt ToPt(const springai::AIFloat3& p) { return circuit::layout_rank::Pt{p.x, p.z}; }  // D-094
// D-314 / KI-591: the destination guard now lives in terrain/ReachDestination.h.
using circuit::ValidReachDestination;
constexpr double SLOW_CALL_MS = 20.0;
struct SSlowCall {
	const char* name; circuit::CCircuitAI* ai; std::chrono::steady_clock::time_point t0;
	SSlowCall(const char* n, circuit::CCircuitAI* a) : name(n), ai(a), t0(std::chrono::steady_clock::now()) {}
	~SSlowCall() {
		const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
		if (ms > SLOW_CALL_MS) { ai->LOG("SLOW: %s took %.0f ms", name, ms); }
	}
};
}
#include <cstdio>
#include <string_view>

namespace circuit {

// D-074: the exit a factory keeps clear, in elmos (the first lab's exit cone: 320 long, 32 margin)
static constexpr float EXIT_CLEAR_LENGTH = 320.f;
static constexpr float EXIT_CLEAR_MARGIN = 32.f;
// D-501: IsDirectPassable samples every half sector along the line.
static constexpr float DIRECT_STEP_SECTORS = .5f;
// D-502: a run of off-area samples up to this many sectors long (a steep
// 64-elmo patch on a walkable hillside) is not an obstacle; a mountain is wider.
static constexpr float DIRECT_GAP_SECTORS = 2.f;


using namespace springai;
using namespace terrain;

namespace {

void WriteLayoutString(std::ostream& os, const std::string& value)
{
	const uint32_t size = static_cast<uint32_t>(value.size());
	utils::binary_write(os, size);
	os.write(value.data(), size);
}

bool ReadLayoutString(std::istream& is, std::string& value)
{
	uint32_t size = 0;
	utils::binary_read(is, size);
	if (!is.good() || (size > 4096)) {
		return false;
	}
	value.resize(size);
	if (size > 0) {
		is.read(value.data(), size);
	}
	return is.good();
}

} // namespace

CTerrainManager::CTerrainManager(CCircuitAI* circuit, CTerrainData* terrainData)
		: circuit(circuit)
		, allyZoneCells(9)
		, areaData(nullptr)
		, terrainData(terrainData)
		, minLandPercent(0.f)
#ifdef DEBUG_VIS
		, dbgTextureId(-1)
		, sdlWindowId(-1)
		, dbgMap(nullptr)
#endif
{
	ResetBuildFrame();

	CMap* map = circuit->GetMap();
	int mapWidth = map->GetWidth();
	int mapHeight = map->GetHeight();
	blockingMap.columns = mapWidth / 2;  // build-step = 2 * SQUARE_SIZE
	blockingMap.rows = mapHeight / 2;
	SBlockingMap::SBlockCell cell = {0};
	blockingMap.grid.resize(blockingMap.columns * blockingMap.rows, cell);

	blockingMap.columnsLow = mapWidth / (GRID_RATIO_LOW * 2);
	blockingMap.rowsLow = mapHeight / (GRID_RATIO_LOW * 2);
	SBlockingMap::SBlockCellLow cellLow = {0};
	blockingMap.gridLow.resize(blockingMap.columnsLow * blockingMap.rowsLow, cellLow);

	blockingMap.columnsAlly = mapWidth / (GRID_RATIO_ALLY * 2);
	blockingMap.rowsAlly = mapHeight / (GRID_RATIO_ALLY * 2);
	SBlockingMap::SBlockCellAlly cellAlly = {0};
	blockingMap.gridAlly.resize(blockingMap.columnsAlly * blockingMap.rowsAlly, cellAlly);
}

CTerrainManager::~CTerrainManager()
{
	if (circuit->GetAllyTeam() != nullptr) circuit->GetAllyTeam()->GetLayoutReservations().RemoveOwner(circuit->GetTeamId());
	for (auto& kv : blockInfos) {
		delete kv.second;
	}

#ifdef DEBUG_VIS
	if (dbgTextureId >= 0) {
		circuit->GetDebugDrawer()->DelOverlayTexture(dbgTextureId);
		circuit->GetDebugDrawer()->DelSDLWindow(sdlWindowId);
		delete[] dbgMap;
	}
#endif
}

void CTerrainManager::InitAnalyzer()
{
	assert(terrainData->IsInitialized());
	terrainData->AnalyzeMap(circuit);

	areaData = terrainData->GetAreaData();

	ReadConfig();
}

void CTerrainManager::ReadConfig()
{
	/*
	 * Building masks
	 */
	struct SBlockDesc {
		SBlockingMap::StructType structType;
		int structIdx;
		int2 offset;
		int2 yard;
		int radius;
		int radIdx;
		int2 ssize;
		int sizeIdx;
		int ignoreMask;
	};

	const Json::Value& root = circuit->GetSetupManager()->GetConfig();
	const std::string& cfgName = circuit->GetSetupManager()->GetConfigName();
	const Json::Value& block = root["building"];
	SBlockingMap::StructTypes& structTypes = SBlockingMap::GetStructTypes();
	SBlockingMap::StructMasks& structMasks = SBlockingMap::GetStructMasks();
	const std::array<std::string, 2> blockNames = {"rectangle", "circle"};
	enum {RECTANGLE = 0, CIRCLE};
	const std::array<std::string, 2> radNames = {"explosion", "expl_ally"};
	enum {EXPLOSION = 0, EXPL_ALLY};
	minLandPercent = root["select"].get("min_land", 40.0f).asFloat();
	// JSON permits the mechanism; a role must still opt its own AI instance in.
	layoutConfigured = root["layout"].get("enabled", false).asBool();
	layoutEnabled = false;
	const bool isWaterMap = IsWaterMap();

	const Json::Value& clLand = block["class_land"];
	const Json::Value& clWater = block["class_water"];
	const Json::Value& instance = block["instance"];

	auto readBlockDesc = [this, &cfgName, &structTypes, &structMasks, &blockNames, &radNames]
						 (const char* clName, const Json::Value& cls, SBlockDesc& outDesc)
	{
		const Json::Value& type = cls["type"];
		const std::string& strST = type.get((unsigned)1, "").asString();
		auto it = structTypes.find(strST);
		if (it == structTypes.end()) {
			circuit->LOG("CONFIG %s: '%s' has unknown struct type '%s'", cfgName.c_str(), clName, strST.c_str());
			return false;
		}
		outDesc.structType = it->second;

		outDesc.structIdx = -1;
		const std::string& strBT = type.get((unsigned)0, "").asString();
		for (unsigned i = 0; i < blockNames.size(); ++i) {
			if (strBT == blockNames[i]) {
				outDesc.structIdx = i;
				break;
			}
		}
		if (outDesc.structIdx < 0) {
			circuit->LOG("CONFIG %s: '%s' has unknown block type '%s'", cfgName.c_str(), clName, strBT.c_str());
			return false;
		}

		const Json::Value& offs = cls["offset"];
		outDesc.offset = int2(offs.get((unsigned)0, 0).asInt(), offs.get((unsigned)1, 0).asInt());

		outDesc.radIdx = -1;
		switch (outDesc.structIdx) {
			default:
			case RECTANGLE: {
				const Json::Value& rd = cls["yard"];
				outDesc.yard = int2(rd.get((unsigned)0, 0).asInt(), rd.get((unsigned)1, 0).asInt());
			} break;
			case CIRCLE: {
				const Json::Value& rad = cls["radius"];
				if (rad.empty()) {
					outDesc.radIdx = EXPLOSION;
				} else if (rad.isString()) {
					const std::string& strRad = rad.asString();
					for (unsigned i = 0; i < radNames.size(); ++i) {
						if (strRad == radNames[i]) {
							outDesc.radIdx = i;
							break;
						}
					}
					if (outDesc.radIdx < 0) {
						circuit->LOG("CONFIG %s: '%s' has unknown radius '%s'", cfgName.c_str(), clName, strRad.c_str());
						outDesc.radIdx = EXPLOSION;
					}
				} else {
					outDesc.radius = rad.asInt();
				}
			} break;
		}

		outDesc.sizeIdx = -1;
		const Json::Value& size = cls["size"];
		if (!size.empty()) {
			outDesc.ssize = int2(size.get((unsigned)0, 0).asInt(), size.get((unsigned)1, 0).asInt());
			outDesc.sizeIdx = 0;
		}

		outDesc.ignoreMask = STRUCT_BIT(NONE);
		const Json::Value& ignore = cls["ignore"];
		if (!ignore.empty()) {
			for (const Json::Value& mask : ignore) {
				auto it = structMasks.find(mask.asString());
				if (it == structMasks.end()) {
					circuit->LOG("CONFIG %s: '%s' has unknown ignore type '%s'", cfgName.c_str(), clName, mask.asCString());
				} else {
					outDesc.ignoreMask |= static_cast<SBlockingMap::SM>(it->second);
				}
			}
		} else {
			const Json::Value& notIgnore = cls["not_ignore"];
			if (!notIgnore.empty()) {
				int notIgnoreMask = STRUCT_BIT(NONE);
				for (const Json::Value& mask : notIgnore) {
					auto it = structMasks.find(mask.asString());
					if (it == structMasks.end()) {
						circuit->LOG("CONFIG %s: '%s' has unknown not_ignore type '%s'", cfgName.c_str(), clName, mask.asCString());
					} else {
						notIgnoreMask |= static_cast<SBlockingMap::SM>(it->second);
					}
				}
				outDesc.ignoreMask = STRUCT_BIT(ALL) & ~notIgnoreMask;
			}
		}

		return true;
	};

	auto createBlockInfo = [this](SBlockDesc& blockDesc, UnitDef* def) {
		if (blockDesc.sizeIdx < 0) {
			blockDesc.ssize = int2(def->GetXSize() / 2, def->GetZSize() / 2);
		}

		IBlockMask* blocker;
		switch (blockDesc.structIdx) {
			default:
			case RECTANGLE: {
				int2 bsize = blockDesc.ssize + blockDesc.yard;
				blocker = new CBlockRectangle(blockDesc.offset, bsize, blockDesc.ssize, blockDesc.structType, blockDesc.ignoreMask);
			} break;
			case CIRCLE: {
				switch (blockDesc.radIdx) {
					case EXPLOSION: {
						WeaponDef* wpDef = def->GetDeathExplosion();
						blockDesc.radius = wpDef->GetAreaOfEffect() / (SQUARE_SIZE * 2);
						delete wpDef;
					} break;
					case EXPL_ALLY: {
						WeaponDef* wpDef = def->GetDeathExplosion();
						blockDesc.radius = wpDef->GetAreaOfEffect() / (SQUARE_SIZE * 2);
						// [radius ~ 1 player ; radius/2 ~ 4+ players]
						blockDesc.radius -= blockDesc.radius / 6 * (std::min(circuit->GetAllyTeam()->GetSize(), 4) - 1);
						delete wpDef;
					} break;
					default: break;
				}
				blocker = new CBlockCircle(blockDesc.offset, blockDesc.radius, blockDesc.ssize, blockDesc.structType, blockDesc.ignoreMask);
			} break;
		}
		return blocker;
	};

	for (const std::string& clName : instance.getMemberNames()) {
		Json::Value cls = isWaterMap ? clWater[clName] : Json::Value::nullSingleton();
		if (cls.empty()) {
			cls = clLand[clName];
			if (cls.empty()) {
				circuit->LOG("CONFIG %s: unknown instances of class '%s'", cfgName.c_str(), clName.c_str());
				continue;
			}
		}

		SBlockDesc blockDesc;
		if (!readBlockDesc(clName.c_str(), cls, blockDesc)) {
			continue;
		}

		const Json::Value& defNames = instance[clName];
		for (const Json::Value& def : defNames) {
			CCircuitDef* cdef = circuit->GetCircuitDef(def.asCString());
			if (cdef == nullptr) {
				circuit->LOG("CONFIG %s: has unknown UnitDef '%s'", cfgName.c_str(), def.asCString());
				continue;
			}

			if (blockInfos.find(cdef->GetId()) != blockInfos.end()) {
				circuit->LOG("CONFIG %s: ignored block_map duplicate of '%s'", cfgName.c_str(), def.asCString());
				continue;
			}

			blockInfos[cdef->GetId()] = createBlockInfo(blockDesc, cdef->GetDef());
		}
	}

	SBlockDesc blockDesc;
	const char* defName = "_default_";
	if (readBlockDesc(defName, clLand[defName], blockDesc)) {
		for (CCircuitDef& cdef : circuit->GetCircuitDefs()) {
			if (!cdef.IsMobile() && (blockInfos.find(cdef.GetId()) == blockInfos.end())) {
				blockInfos[cdef.GetId()] = createBlockInfo(blockDesc, cdef.GetDef());
			}
		}
	}
}

void CTerrainManager::Init()
{
    resourceLayout.clear();
    const auto describeResource = [this](const char* kind, const int2& a, const int2& b) {
        char entry[128];
        snprintf(entry, sizeof(entry), "resource:%s:%i:%i:0:%i:%i:r;", kind,
            (a.x + b.x) * SQUARE_SIZE, (a.y + b.y) * SQUARE_SIZE,
            (b.x - a.x) * SQUARE_SIZE * 2, (b.y - a.y) * SQUARE_SIZE * 2);
        resourceLayout += entry;
    };
	const CMetalData::Metals& mspots = circuit->GetMetalManager()->GetSpots();
	CCircuitDef* cdef = circuit->GetEconomyManager()->GetSideInfo().mexDef;
	int xsize, zsize;
	auto it = blockInfos.find(cdef->GetId());
	if (it != blockInfos.end()) {
		xsize = it->second->GetXSize();
		zsize = it->second->GetZSize();
	} else {
		xsize = cdef->GetDef()->GetXSize() / 2;
		zsize = cdef->GetDef()->GetZSize() / 2;
	}
	int notIgnoreMask = ~STRUCT_BIT(MEX);  // all except mex
	resourceKeepOut.assign(std::size_t(blockingMap.columns) * blockingMap.rows, 0);
	for (auto& spot : mspots) {
		if (circuit->GetEconomyManager()->IsMetalMap()) break;
		MarkResourceKeepOut(spot.position, cdef->GetDef()->GetXSize(), cdef->GetDef()->GetZSize());
		const AIFloat3 pos = Pos2BuildPos(cdef, spot.position, UNIT_FACING_SOUTH);
		const int x1 = int(pos.x / (SQUARE_SIZE << 1)) - (xsize >> 1), x2 = x1 + xsize;
		const int z1 = int(pos.z / (SQUARE_SIZE << 1)) - (zsize >> 1), z2 = z1 + zsize;
		int2 m1(x1, z1);
		int2 m2(x2, z2);
		blockingMap.Bound(m1, m2);
        describeResource("metal", m1, m2);
		for (int z = m1.y; z < m2.y; ++z) {
			for (int x = m1.x; x < m2.x; ++x) {
				blockingMap.MarkBlocker(x, z, SBlockingMap::StructType::MEX, notIgnoreMask);
			}
		}
	}

	const CEnergyData::Geos& espots = circuit->GetEnergyManager()->GetSpots();
	cdef = circuit->GetEconomyManager()->GetSideInfo().geoDef;
	it = blockInfos.find(cdef->GetId());
	if (it != blockInfos.end()) {
		xsize = it->second->GetXSize();
		zsize = it->second->GetZSize();
	} else {
		xsize = cdef->GetDef()->GetXSize() / 2;
		zsize = cdef->GetDef()->GetZSize() / 2;
	}
	notIgnoreMask = ~STRUCT_BIT(GEO);  // all except geo
	for (auto& spot : espots) {
		MarkResourceKeepOut(spot, cdef->GetDef()->GetXSize(), cdef->GetDef()->GetZSize());
		const AIFloat3 pos = Pos2BuildPos(cdef, spot, UNIT_FACING_SOUTH);
		const int x1 = int(pos.x / (SQUARE_SIZE << 1)) - (xsize >> 1), x2 = x1 + xsize;
		const int z1 = int(pos.z / (SQUARE_SIZE << 1)) - (zsize >> 1), z2 = z1 + zsize;
		int2 m1(x1, z1);
		int2 m2(x2, z2);
		blockingMap.Bound(m1, m2);
        describeResource("geo", m1, m2);
		for (int z = m1.y; z < m2.y; ++z) {
			for (int x = m1.x; x < m2.x; ++x) {
				blockingMap.MarkBlocker(x, z, SBlockingMap::StructType::GEO, notIgnoreMask);
			}
		}
	}

	// Mark edges of the map
	notIgnoreMask = STRUCT_BIT(NONE);
	for (int j = 0; j < 4; ++j) {
		for (int i = 5; i < blockingMap.columns - 5; ++i) {
			blockingMap.MarkBlocker(i, j, SBlockingMap::StructType::TERRA, notIgnoreMask);
			blockingMap.MarkBlocker(i, blockingMap.rows - j - 1, SBlockingMap::StructType::TERRA, notIgnoreMask);
		}
	}
	for (int j = 5; j < blockingMap.rows - 5; ++j) {
		for (int i = 0; i < 4; ++i) {
			blockingMap.MarkBlocker(i, j, SBlockingMap::StructType::TERRA, notIgnoreMask);
			blockingMap.MarkBlocker(blockingMap.columns - i - 1, j, SBlockingMap::StructType::TERRA, notIgnoreMask);
		}
	}
}

void CTerrainManager::AddBlocker(CCircuitDef* cdef, const AIFloat3& pos, int facing, bool isOffset)
{
	AIFloat3 newPos = pos;
	if (isOffset) {
		newPos += cdef->GetMidPosOffset(facing);
	}

	SStructure building = {-1, cdef, newPos, facing};
	MarkBlocker(building, true);

#ifdef DEBUG_VIS
	UpdateVis();
#endif
}

void CTerrainManager::DelBlocker(CCircuitDef* cdef, const AIFloat3& pos, int facing, bool isOffset)
{
	AIFloat3 newPos = pos;
	if (isOffset) {
		newPos += cdef->GetMidPosOffset(facing);
	}

	SStructure building = {-1, cdef, newPos, facing};
	MarkBlocker(building, false);

	if (!zones.empty()) {
		// Zone ground under a structure that went is held again, and the slot
		// it stood on is restored (final def) or forgotten (tenant).
		int2 c1, c2;
		if (ReservationCells(cdef, newPos, facing, c1, c2)) {
			RemarkZoneCells(int2(c1.x - 8, c1.y - 8), int2(c2.x + 8, c2.y + 8));
		}
		OnStructureGone(cdef, newPos);
	}

#ifdef DEBUG_VIS
	UpdateVis();
#endif
}

bool CTerrainManager::IsObstruct(const AIFloat3& pos) const
{
	const int x = int(pos.x + 0.5f) / (SQUARE_SIZE * 2);
	const int z = int(pos.z + 0.5f) / (SQUARE_SIZE * 2);

	return blockingMap.IsStruct(x, z);
}

//AIFloat3 CTerrainManager::CheckObstruct(CCircuitUnit* unit) const
//{
//	/*
//	 * Check 4 directions WRT unit radius and find shortest direction out of struct
//	 */
//	// FIXME: false positives on solars: no way to distinguish between plan and building.
//	//        Short path out of struct isn't towards build-target or in free space -
//	//        may stuck going back and forth between 2 close buildings.
//	if (unit->GetCircuitDef()->GetMobileId() < 0) {
//		return -RgtVector;
//	}
//
//	const AIFloat3& pos = unit->GetPos(circuit->GetLastFrame());
//	const int2 c(int(pos.x + 0.5f) / (SQUARE_SIZE * 2), int(pos.z + 0.5f) / (SQUARE_SIZE * 2));
//	const int radius = unit->GetCircuitDef()->GetRadius() / (SQUARE_SIZE * 2);
//	const std::array<int2, 4> exts = {
//		int2(0, radius),  // UNIT_FACING_SOUTH
//		int2(radius, 0),  // UNIT_FACING_EAST
//		int2(0, -radius),  // UNIT_FACING_NORTH
//		int2(-radius, 0)  // UNIT_FACING_WEST
//	};
//	const std::array<int2, 4> dirs = {
//		int2(0, -1),  // UNIT_FACING_SOUTH
//		int2(-1, 0),  // UNIT_FACING_EAST
//		int2(0, 1),  // UNIT_FACING_NORTH
//		int2(1, 0)  // UNIT_FACING_WEST
//	};
//
//	std::array<int2, 4> cs = {
//		c + exts[UNIT_FACING_SOUTH],
//		c + exts[UNIT_FACING_EAST],
//		c + exts[UNIT_FACING_NORTH],
//		c + exts[UNIT_FACING_WEST]
//	};
//	std::vector<int> facings;
//	facings.reserve(4);
//	for (int facing = 0; facing < 4; ++facing) {
//		const int2 t = cs[facing];
//		if (blockingMap.IsInBounds(t.x, t.y) && blockingMap.IsStruct(t.x, t.y)) {
//			facings.push_back(facing);
//		}
//	}
//	if (facings.empty()) {
//		return -RgtVector;
//	}
//
//	int facing = UNIT_NO_FACING;
//	int numTry = 0;
//	constexpr int NUM_TRIES = 32;
//	do {
//		for (int f : facings) {
//			const int2 t = (cs[f] += dirs[f]);
//			if (blockingMap.IsInBounds(t.x, t.y) && !blockingMap.IsStruct(t.x, t.y)) {
//				facing = f;
//				break;
//			}
//		}
//	} while ((facing == UNIT_NO_FACING) && (++numTry < NUM_TRIES));
//
//	const int2 t = cs[facing] - exts[facing] + dirs[facing];  // +dirs[facing] is slack, engine ignores short move-order
//	if ((numTry >= NUM_TRIES) || !blockingMap.IsInBounds(t.x, t.y)) {
//		return geom::get_radial_pos(pos, 64.f);
//	}
//
//	return AIFloat3(t.x * (SQUARE_SIZE * 2) + SQUARE_SIZE, 0, t.y * (SQUARE_SIZE * 2) + SQUARE_SIZE);
//}

void CTerrainManager::AddBusPath(CCircuitUnit* unit, const AIFloat3& toPos, CCircuitDef* mobileDef)
{
	AIFloat3 startPos = unit->GetPos(circuit->GetLastFrame());
	bool isOK;
	SArea* area;
	std::tie(area, isOK) = GetCurrentMapArea(mobileDef, startPos);
	if (!isOK) {
		return;
	}
	const int iS = GetSectorIndex(toPos);
	// FIXME: altitude works only for armcom (amphibious) move-type;
	//        create additional for land, and for water?
	constexpr int altitude = 4 * 2 * ALTITUDE_SCALE;  // 4 - tiles in sector, side
	SAreaSector* CAS = GetClosestSectorWithAltitude(area, iS, altitude);
	if (CAS == nullptr) {
		return;
	}

	AIFloat3 sectorStep;
	switch (unit->GetUnit()->GetBuildingFacing()) {
		default:
		case UNIT_FACING_SOUTH: {
			// FIXME: startPos is aimpoint, not center
			const int edgeZH = unit->GetCircuitDef()->GetDef()->GetZSize() * (SQUARE_SIZE / 2) + SQUARE_SIZE * 5;
			sectorStep = AIFloat3(0.f, 0.f, GetConvertStoP());
			startPos += AIFloat3(0.f, 0.f, edgeZH);
		} break;
		case UNIT_FACING_EAST: {
			const int edgeXH = unit->GetCircuitDef()->GetDef()->GetXSize() * (SQUARE_SIZE / 2) + SQUARE_SIZE * 5;
			sectorStep = AIFloat3(GetConvertStoP(), 0.f, 0.f);
			startPos += AIFloat3(edgeXH, 0.f, 0.f);
		} break;
		case UNIT_FACING_NORTH: {
			const int edgeZH = unit->GetCircuitDef()->GetDef()->GetZSize() * (SQUARE_SIZE / 2) + SQUARE_SIZE * 5;
			sectorStep = AIFloat3(0.f, 0.f, -GetConvertStoP());
			startPos += AIFloat3(0.f, 0.f, -edgeZH);
		} break;
		case UNIT_FACING_WEST: {
			const int edgeXH = unit->GetCircuitDef()->GetDef()->GetXSize() * (SQUARE_SIZE / 2) + SQUARE_SIZE * 5;
			sectorStep = AIFloat3(-GetConvertStoP(), 0.f, 0.f);
			startPos += AIFloat3(-edgeXH, 0.f, 0.f);
		} break;
	}
	if (!geom::is_in_map(startPos) || !CanMoveToPos(area, startPos)) {
		startPos -= sectorStep;
	}

	const AIFloat3& endPos = CAS->S->position;

	// NOTE: heuristic in micropather may lead not to closest node, but a bit further,
	//       as it tests only single end-node.
	//       Reduce end-nodes in half (interleave) and test manhattan distance to each?
	IndexVec targets;
	for (const auto& kv : busPath) {
		if (kv.second.pPath != nullptr) {
			// targets will have many duplicates, but performance hit shouldn't
			// worth an effort to store additional array of only unique sectors
			// @see FillParentBusNodes
			auto startIt = kv.second.pPath->path.begin();
			const int dist = 1024 / GetConvertStoP();  // 1024 / 32|64|128
			// TODO: Better to advance from closest point, then dist can be halved
			std::advance(startIt, std::min<int>(dist, kv.second.pPath->path.size()));
			targets.insert(targets.end(), startIt, kv.second.pPath->path.end());
		}
	}

	FactoryPathQuery& fpq = busQueries[unit];
	fpq.mobileDef = mobileDef;
	fpq.startPos = startPos;
	fpq.endPos = endPos;
	fpq.targets = std::move(targets);
	busPath[unit] = {nullptr, 0};
}

void CTerrainManager::DelBusPath(CCircuitUnit* unit)
{
	auto it = busPath.find(unit);
	if (it == busPath.end()) {
		return;
	}

	if (it->second.pPath != nullptr) {
		// TODO: Path for new factories contains only part that connects to 1st built path.
		//       Hence removing it leaves others with short leftover.
		//       Place it to AllyTeam and count or copy common path nodes.
		CPathFinder* pathfinder = circuit->GetPathfinder();
		const int granularity = pathfinder->GetSquareSize() / (SQUARE_SIZE * 2);
		const int howWide = it->second.howWide;
		const int squares = howWide * granularity;
		for (int index : it->second.pPath->path) {
			int ix, iz;
			pathfinder->PathIndex2PathXY(index, &ix, &iz);

			ix = ix * granularity + granularity / 2;
			iz = iz * granularity + granularity / 2;
			int2 m1 = (howWide & 1) ? int2(ix - squares / 2, iz - squares / 2)
					: int2(ix - (squares - granularity) / 2, iz - (squares - granularity) / 2);
			int2 m2 = (howWide & 1) ? int2(ix + squares / 2, iz + squares / 2)
					: int2(ix + (squares + granularity) / 2, iz + (squares + granularity) / 2);
			blockingMap.Bound(m1, m2);
			for (int z = m1.y; z < m2.y; ++z) {
				for (int x = m1.x; x < m2.x; ++x) {
					blockingMap.DelBlocker(x, z, SBlockingMap::StructType::TERRA);
				}
			}
		}
	}
	busPath.erase(it);
	busQueries.erase(unit);
}

AIFloat3 CTerrainManager::GetBusPos(CCircuitDef* facDef, const AIFloat3& pos, int& outFacing)
{
	outFacing = UNIT_NO_FACING;

	CCircuitUnit* unit = nullptr;
	CPathInfo* pathInfo = nullptr;
	const int frame = circuit->GetLastFrame();
	float minSqDist = std::numeric_limits<float>::max();
	for (auto& kv : busPath) {
		const float sqDist = kv.first->GetPos(frame).SqDistance2D(pos);
		if ((minSqDist > sqDist) && (kv.second.pPath != nullptr)) {
			minSqDist = sqDist;
			unit = kv.first;
			pathInfo = kv.second.pPath.get();
		}
	}
	if ((unit == nullptr) || pathInfo->path.empty()) {
		return pos;
	}

	// TODO: make sorted offsets pattern for this specific case, instead of circle.
	// After reclaiming old eco there could be blocked position for T3 in the back.
	// a) use max howWide all the time?
	// b) pre-occupy place for T2 and T3, as current "build along path" moves factory closer to front?
	CPathFinder* pathfinder = circuit->GetPathfinder();
	const int incr = std::max(1, 128 / GetConvertStoP());  // convertStoP ~= 32, 64, 128
	const int maxIdx = std::min<int>(pathInfo->path.size(), 32 * incr);
	AIFloat3 prevPos = pathfinder->PathIndex2Pos(pathInfo->path[0]);
	const int zElmoSize = facDef->GetDef()->GetZSize() * SQUARE_SIZE;
	const float searchRadius = std::max(zElmoSize / 2 + SQUARE_SIZE * 2, GetConvertStoP());
	const std::array<AIFloat3, 4> faceOffs = {
		AIFloat3(0, 0, -(GetConvertStoP() * incr + zElmoSize) / 2),  // UNIT_FACING_SOUTH
		AIFloat3(-(GetConvertStoP() * incr + zElmoSize) / 2, 0, 0),  // UNIT_FACING_EAST
		AIFloat3(0, 0, (GetConvertStoP() * incr + zElmoSize) / 2),  // UNIT_FACING_NORTH
		AIFloat3((GetConvertStoP() * incr + zElmoSize) / 2, 0, 0)  // UNIT_FACING_WEST
	};
	for (int index = incr; index < maxIdx; index += incr) {
		const AIFloat3& pathPos = pathfinder->PathIndex2Pos(pathInfo->path[index]);
		std::array<int, 2> testFaces;
		if (std::fabs(pathPos.x - prevPos.x) > std::fabs(pathPos.z - prevPos.z)) {
			testFaces = {UNIT_FACING_SOUTH, UNIT_FACING_NORTH};
		} else {
			testFaces = {UNIT_FACING_EAST, UNIT_FACING_WEST};
		}
		for (int facing : testFaces) {
			AIFloat3 buildPos = pathPos + faceOffs[facing];
			CTerrainManager::CorrectPosition(buildPos);
			buildPos = FindBuildSite(facDef, buildPos, searchRadius, facing, false, true);
			if (geom::is_valid(buildPos)) {
				outFacing = facing;
				return buildPos;
			}
		}
		prevPos = pathPos;
	}
	return pos;
}

// D-460 (KI-744): the extractor footprint (in squares, rounded outward to
// blocking cells) plus kResourceKeepOutCells on every side. The obstacle mark
// above covers only the footprint's integer half-size (a 5x5 geothermal plant
// got two cells), so roads could touch the ground the extractor needs.
// O(spots x footprint) once; read by the factory corridors and the lane road.
void CTerrainManager::MarkResourceKeepOut(const AIFloat3& centre, int xSquares, int zSquares)
{
	constexpr int kResourceKeepOutCells = 1;
	constexpr int kCellElmos = SQUARE_SIZE * 2;
	if (resourceKeepOut.empty() || xSquares <= 0 || zSquares <= 0) return;
	const float hx = xSquares * SQUARE_SIZE * 0.5f, hz = zSquares * SQUARE_SIZE * 0.5f;
	const int x1 = std::max(0, int(std::floor((centre.x - hx) / kCellElmos)) - kResourceKeepOutCells);
	const int z1 = std::max(0, int(std::floor((centre.z - hz) / kCellElmos)) - kResourceKeepOutCells);
	const int x2 = std::min(blockingMap.columns - 1, int(std::floor((centre.x + hx - 1.f) / kCellElmos)) + kResourceKeepOutCells);
	const int z2 = std::min(blockingMap.rows - 1, int(std::floor((centre.z + hz - 1.f) / kCellElmos)) + kResourceKeepOutCells);
	for (int z = z1; z <= z2; ++z)
		for (int x = x1; x <= x2; ++x) resourceKeepOut[std::size_t(z) * blockingMap.columns + x] = 1;
}

AIFloat3 CTerrainManager::FindPlannedSite(CCircuitDef* cdef, const AIFloat3& pos, TerrainPredicate& predicate)
{
	// The same reserved branch as FindBuildSite, without a facing filter and
	// without the spiral fallback: O(this def's slots log slots).
	lastReservedId = -1;
	lastReservedFacing = -1;
	pinnedReservation = -1;
	pinnedReservationRequired = false;
	reservationFacingFilter = -1;
	reservationSearch = false;
	if (!layoutEnabled || reservations.empty()) return -RgtVector;
	if (circuit->IsAllyAware()) {
		MarkAllyBuildings();
	}
	AIFloat3 rpos;
	int rfacing, rid;
	if (!FindReservedSite(cdef, pos, predicate, rpos, rfacing, rid, -1)) return -RgtVector;
	lastReservedId = rid;
	lastReservedFacing = rfacing;
	return rpos;
}

AIFloat3 CTerrainManager::FindBuildSite(CCircuitDef* cdef, const AIFloat3& pos,
		float searchRadius, int facing, bool isIgnore, bool isHighRes)
{
	TerrainPredicate predicate = [](const AIFloat3& p) {
		return true;
	};
	return FindBuildSite(cdef, pos, searchRadius, facing, predicate, isIgnore, isHighRes);
}

AIFloat3 CTerrainManager::FindBuildSite(CCircuitDef* cdef, const AIFloat3& pos,
		float searchRadius, int facing, TerrainPredicate& requested, bool isIgnore, bool isHighRes)
{
	ZoneScoped;
	TerrainPredicate predicate = [this, cdef, facing, &requested](const AIFloat3& p) {
		return !IsResourceFootprintBlocked(cdef, p, facing)
			&& (cdef->IsMobile() || !IsAllyLayoutBlocked(cdef, p, facing)) && requested(p);
	};

	if (circuit->IsAllyAware()) {
		MarkAllyBuildings();
	}

	// A planned site for this def wins over the spiral; see the header. Only a
	// builder task's search may take one (BeginReservedSearch), and the hand-off
	// is cleared first so a stale id never reaches the next task (CR-002).
	lastReservedId = -1;
	lastReservedFacing = -1;
	const bool serve = reservationSearch;
	const bool required = pinnedReservationRequired;
	const int facingFilter = reservationSearch ? reservationFacingFilter : -1;
	reservationFacingFilter = -1;
	reservationSearch = false;
	if (!serve) {
		pinnedReservation = -1;
		pinnedReservationRequired = false;
	}
	// A required pin is served with the layout gate shut too: FRONT runs no layout but
	// opens the gate to reserve its silo grid (front_silo_grid.as, owner 2026-10-30).
	if ((layoutEnabled || required) && serve && !reservations.empty()) {
		AIFloat3 rpos;
		int rfacing, rid;
		if (FindReservedSite(cdef, pos, predicate, rpos, rfacing, rid, facingFilter)) {
			lastReservedId = rid;
			lastReservedFacing = rfacing;
			return rpos;
		}
	}
	if (required) {
		// A task explicitly pinned to the layout must never build elsewhere.
		pinnedReservation = -1;
		pinnedReservationRequired = false;
		return -RgtVector;
	}
    predicate = [this, cdef, facing, &requested](const AIFloat3& p) {
        if (IsResourceFootprintBlocked(cdef, p, facing)) return false;
        if (!cdef->IsMobile() && !IsResourceBuildingSite(cdef, p, facing)) {
            if (IsAllyLayoutBlocked(cdef, p, facing)) return false;
            int2 a, b;
            if (ReservationCells(cdef, Pos2BuildPos(cdef, p, facing), facing, a, b)) {
                // Exact zone envelopes already maintained by ShareZone/release/load.
                // O(footprint cells), independent of the number of planned zones.
                if (localReservations.OverlapsZone({a.x,a.y,b.x,b.y}) || FactoryCorridorBlocked(a,b)) return false;
            }
        }
        return requested(p) && EnsureFactoryCorridor(cdef,p,facing);
    };
	if (circuit->GetBuilderManager()->IsExperimentalBuild() && !cdef->IsMobile()) {
		// D-066: never the stock spiral for this instance. The site is the
		// free footprint nearest the asked anchor, reserved and served.
		// Structures only (D-068): a recruit, rally or retreat asks for a free
		// spot for a mobile unit, and a packed reservation for one is never
		// forgotten (no structure ever stands on it) - 21 of them blocked the
		// turret box on 2026-09-21. Those asks take the stock search below.
		const float radius = std::min(searchRadius, circuit->GetBuilderManager()->GetExperimentalSearchRadius());
		return PackNearPoint(cdef, pos, radius, facing, predicate);
	}

	auto search = blockInfos.find(cdef->GetId());
	if (search != blockInfos.end()) {
		IBlockMask* mask = search->second;
		int xmsize = mask->GetXSize();
		int zmsize = mask->GetZSize();
		if (!isHighRes && (searchRadius > SQUARE_SIZE * 2 * 100 || xmsize * zmsize > GRID_RATIO_LOW * GRID_RATIO_LOW * 4)) {
			return FindBuildSiteByMaskLow(cdef, pos, searchRadius, facing, mask, predicate);
		}
		return FindBuildSiteByMask(cdef, pos, searchRadius, facing, mask, predicate);
	}

	if (searchRadius > SQUARE_SIZE * 2 * 100) {
		return FindBuildSiteLow(cdef, pos, searchRadius, facing, predicate);  // isIgnore = false
	}

	/*
	 * Default FindBuildSite
	 */
	UnitDef* unitDef = cdef->GetDef();
	const int xsize = (((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	const int zsize = (((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;

	const SBlockingMap::SM notIgnore = static_cast<SBlockingMap::SM>(
		isIgnore ? SBlockingMap::StructMask::NONE : SBlockingMap::StructMask::ALL
	);
	auto isOpenSite = [this, notIgnore](const int2& s1, const int2& s2) {
		for (int z = s1.y; z < s2.y; ++z) {
			for (int x = s1.x; x < s2.x; ++x) {
				if (blockingMap.IsBlocked(x, z, notIgnore)) {
					return false;
				}
			}
		}
		return true;
	};

	const int endr = (int)(searchRadius / (SQUARE_SIZE * 2));
	const std::vector<SSearchOffset>& ofs = GetSearchOffsetTable(endr);

	const int cornerX1 = int(pos.x / (SQUARE_SIZE * 2)) - (xsize / 2);
	const int cornerZ1 = int(pos.z / (SQUARE_SIZE * 2)) - (zsize / 2);

	AIFloat3 probePos(ZeroVector);
	CMap* map = circuit->GetMap();

	for (int so = 0; so < endr * endr * 4; so++) {
		int2 s1(cornerX1 + ofs[so].dx, cornerZ1 + ofs[so].dy);
		int2 s2(    s1.x + xsize,          s1.y + zsize);
		if (!blockingMap.IsInBounds(s1, s2) || !isOpenSite(s1, s2)) {
			continue;
		}

		probePos.x = (s1.x + s2.x) * SQUARE_SIZE;
		probePos.z = (s1.y + s2.y) * SQUARE_SIZE;
		if (CanBeBuiltAtSafe(cdef, probePos) && map->IsPossibleToBuildAt(unitDef, probePos, facing)) {
			probePos.y = map->GetElevationAt(probePos.x, probePos.z);
			if (predicate(probePos)) {
				return probePos;
			}
		}
	}

	return -RgtVector;
}

/*
 * Reservations
 */
bool CTerrainManager::ReservationCells(CCircuitDef* cdef, const AIFloat3& pos, int facing, int2& c1, int2& c2) const
{
	const base_layout::Footprint footprint{cdef->GetDef()->GetXSize() / 2, cdef->GetDef()->GetZSize() / 2};
	const base_layout::Point centre{
		int(std::lround(pos.x / base_layout::HALF_CELL_ELMOS)),
		int(std::lround(pos.z / base_layout::HALF_CELL_ELMOS))
	};
	if (!base_layout::IsAligned(centre, footprint, facing)) {
		return false;
	}
	const base_layout::Rect rect = base_layout::RectFromCentre(centre, footprint, facing);
	c1.x = rect.minX;
	c1.y = rect.minZ;
	c2.x = rect.maxX;
	c2.y = rect.maxZ;
	return base_layout::InBounds(rect, blockingMap.columns, blockingMap.rows);
}

bool CTerrainManager::IsReservationFree(const int2& c1, const int2& c2) const
{
	if (FactoryCorridorBlocked(c1,c2)) return false;
	if (IsAllyLayoutRectBlocked(c1, c2)) return false;
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (blockingMap.IsBlocked(x, z, all)) {
				return false;
			}
		}
	}
	return true;
}

void CTerrainManager::MarkReservation(const int2& c1, const int2& c2, bool mark)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (mark) {
				if (!blockingMap.IsReserved(x, z)) {  // AddStruct twice would drift the low-res counts
					blockingMap.AddStruct(x, z, SBlockingMap::StructType::RESERVED, all);
				}
			} else if (blockingMap.IsReserved(x, z)) {
				blockingMap.DelStruct(x, z, SBlockingMap::StructType::RESERVED, all);
			}
		}
	}
}

AIFloat3 CTerrainManager::CanonicalBuildPosition(const CCircuitDef* cdef, const AIFloat3& position, int facing) const
{
    if (!cdef || !cdef->GetDef() || !std::isfinite(position.x) || !std::isfinite(position.z)) return -RgtVector;
    if (facing < 0 || facing > 3) facing = UNIT_FACING_SOUTH;
    AIFloat3 pos = position;
    CorrectPosition(pos);
    pos = Pos2BuildPos(const_cast<CCircuitDef*>(cdef), pos, facing);
    pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
    return pos;
}

int CTerrainManager::ReserveBuilding(CCircuitDef* cdef, const AIFloat3& position, int facing, int ttlFrames, int group)
{
	return ReserveBuildingEx(cdef, position, facing, ttlFrames, group, true, false, false, 0, false);
}

int CTerrainManager::ReserveBuildingEx(CCircuitDef* cdef, const AIFloat3& position, int facing, int ttlFrames, int group,
		bool armed, bool anyReach, bool tenant, int zone, bool quiet, bool exitsPreflighted)
{
	SSlowCall slow("ReserveBuildingEx", circuit);
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return -1;
	}
	if (!layoutEnabled) {
		if (!layoutRefusalLogged) {
			layoutRefusalLogged = true;
			circuit->LOG("RESERVE: refused: layout is off for this AI (behaviour.json layout.enabled, aiTerrainMgr.layoutEnabled)");
		}
		return -1;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	AIFloat3 pos = position;
	CorrectPosition(pos);
	pos = Pos2BuildPos(cdef, pos, facing);
	pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
	int2 c1, c2;
	if (!ReservationCells(cdef, pos, facing, c1, c2)) {
		circuit->LOG("RESERVE: refused %s at (%.0f, %.0f): off map", cdef->GetDef()->GetName(), pos.x, pos.z);
		return -1;
	}
	if (!CanBeBuiltAt(cdef, pos)) {
		if (!quiet) {
			circuit->LOG("RESERVE: refused %s at (%.0f, %.0f): terrain", cdef->GetDef()->GetName(), pos.x, pos.z);
		}
		return -1;
	}
	// D-116: CanBeBuiltAt is a sector test (the footprint's centre sector is in a
	// usable area); it never sees the footprint's own cells. The engine's test
	// decides at build time, so it decides here too (played on All That Glitters:
	// an advanced lab footprint across a 161-elmo cliff was reserved, then refused
	// by the engine at every order for 15 minutes). A zone band or a tenant slot
	// is laid over our own structures on purpose, so they skip it.
	if ((zone == 0) && !tenant && !IsEngineBuildable(cdef, pos, facing)) {
		if (!quiet) {
			circuit->LOG("RESERVE: refused %s at (%.0f, %.0f) facing %i: the engine refuses the ground (slope, water or a structure)",
					cdef->GetDef()->GetName(), pos.x, pos.z, facing);
		}
		return -1;
	}
	if (zone > 0) {
		const int existing = FindSlotAt(cdef, pos);
		if (existing >= 0) {
			return -2;  // already laid (idempotent bands)
		}
	}
	if (!IsSlotFree(c1, c2, zone, -1)) {
		if (quiet) {
			return -1;
		}
		// Say which cell and what holds it: a mex spot, a map edge, another
		// reservation. The plan can slide the footprint; the log says how far.
		int bx = c1.x, bz = c1.y;
		unsigned blocker = 0, structed = 0;
		for (int z = c1.y; z < c2.y; ++z) {
			for (int x = c1.x; x < c2.x; ++x) {
				const SBlockingMap::SBlockCell& cell = blockingMap.grid[z * blockingMap.columns + x];
				if ((cell.blockerMask != 0) || (static_cast<SBlockingMap::SM>(cell.structMask) != 0)) {
					bx = x; bz = z;
					blocker = cell.blockerMask;
					structed = static_cast<SBlockingMap::SM>(cell.structMask);
					z = c2.y;
					break;
				}
			}
		}
		circuit->LOG("RESERVE: refused %s at (%.0f, %.0f): cell (%i, %i) blocked (blocker 0x%x, struct 0x%x)",
				cdef->GetDef()->GetName(), pos.x, pos.z, bx * (SQUARE_SIZE * 2), bz * (SQUARE_SIZE * 2), blocker, structed);
		return -1;
	}
	if (FactoryCorridorBlocked(c1,c2)) return -1;
	// D-099 (played: the first lab reserved at the commander stood in the
	// advanced lab's planned exit): no reservation of the layout in a planned or
	// standing factory's exit lane, whoever asks
	if (!exitsPreflighted && layout_rank::OverlapsAny(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y}, FactoryExitLanes())) {
		if (!quiet) {
			circuit->LOG("RESERVE: refused %s at (%.0f, %.0f): in a factory's exit lane", cdef->GetDef()->GetName(), pos.x, pos.z);
		}
		return -1;
	}
	MarkReservation(c1, c2, true);
	const int id = nextReservationId++;
	const int frame = circuit->GetLastFrame();
	const int order = (group == 0) ? 0 : GetGroupCount(group, false);
	reservations[id] = SReservation{id, cdef, pos, facing, group, (ttlFrames > 0) ? frame + ttlFrames : 0, false,
			armed, anyReach, tenant, zone, 0, order, false};
	IndexReservation(id);
	ShareSlot(id);
	if (!EnsureFactoryCorridor(cdef,pos,facing,true)) {
		ReleaseReservation(id);
		return -1;
	}
	if (group == 0) {
		circuit->LOG("RESERVE: %s at (%.0f, %.0f) facing %i (id %i)", cdef->GetDef()->GetName(), pos.x, pos.z, facing, id);
	}
	return id;
}

int CTerrainManager::ReserveGrid(CCircuitDef* cdef, const AIFloat3& frontCentre, int facing, int cols, int rows, int gap, int ttlFrames)
{
	return ReserveGridEx(cdef, frontCentre, facing, cols, rows, gap, ttlFrames, true, false, false, 0, 0);
}

int CTerrainManager::ReserveGridEx(CCircuitDef* cdef, const AIFloat3& frontCentre, int facing, int cols, int rows, int gap,
		int ttlFrames, bool armed, bool anyReach, bool tenant, int zone, int groupIn)
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr) || (cols <= 0) || (rows <= 0)) {
		return 0;
	}
	if (!layoutEnabled) {
		ReserveBuildingEx(cdef, frontCentre, facing, 0, 0, true, false, false, 0, false);  // logs the refusal once
		return 0;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	UnitDef* unitDef = cdef->GetDef();
	const float cell = SQUARE_SIZE * 2;
	// extent across the facing (w) and along it (d), in elmos
	const float w = ((((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2) * cell;
	const float d = ((((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2) * cell;
	const float g = std::max(0, gap) * cell;
	AIFloat3 fwd, side;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: fwd = AIFloat3(0.f, 0.f, 1.f);  side = AIFloat3(1.f, 0.f, 0.f);  break;
		case UNIT_FACING_EAST:  fwd = AIFloat3(1.f, 0.f, 0.f);  side = AIFloat3(0.f, 0.f, -1.f); break;
		case UNIT_FACING_NORTH: fwd = AIFloat3(0.f, 0.f, -1.f); side = AIFloat3(-1.f, 0.f, 0.f); break;
		case UNIT_FACING_WEST:  fwd = AIFloat3(-1.f, 0.f, 0.f); side = AIFloat3(0.f, 0.f, 1.f);  break;
	}
	const int group = (groupIn > 0) ? groupIn : nextGroupId++;
	const bool quiet = (zone > 0);  // a band is laid again and again; a refused slot is a hole, not news
	int placed = 0, existing = 0;
	for (int r = 0; r < rows; ++r) {
		const float back = r * (d + g) + d * 0.5f;  // centre of row r, behind the front line
		for (int c = 0; c < cols; ++c) {
			const float lat = (c - (cols - 1) * 0.5f) * (w + g);
			const AIFloat3 p = frontCentre - fwd * back + side * lat;
			const int id = ReserveBuildingEx(cdef, p, facing, ttlFrames, group, armed, anyReach, tenant, zone, quiet);
			if (id >= 0) {
				++placed;
			} else if (id == -2) {
				++existing;
			}
		}
	}
	if ((placed > 0) || (zone == 0)) {
		circuit->LOG("RESERVE: grid of %s %ix%i gap %i behind (%.0f, %.0f) facing %i: %i of %i slots%s (group %i%s%s%s)",
				unitDef->GetName(), cols, rows, gap, frontCentre.x, frontCentre.z, facing, placed, cols * rows,
				(existing > 0) ? " new" : "", group, armed ? "" : ", held", tenant ? ", tenant" : "", (zone > 0) ? ", zone" : "");
	}
	return ((placed > 0) || (groupIn > 0)) ? group : 0;
}

bool CTerrainManager::CanReserveNanoBlockAt(CCircuitDef* nanoDef, CCircuitDef* facDef,
        const AIFloat3& facPos, int facing, int cols, int rows, int gap)
{
    // Pure preflight for CrampedLabSite: simulate the future factory footprint
    // and the support band's insertion order without allocating IDs, changing
    // allied reservations or dirtying the blocker grids. Final commit keeps its
    // existing checks. O(rows*columns*footprint + existing exit lanes).
    if (!layoutEnabled || !nanoDef || !facDef || !nanoDef->GetDef() || !facDef->GetDef()
        || cols <= 0 || rows <= 0) return false;
    if (facing < 0 || facing > 3) facing = UNIT_FACING_SOUTH;
    UnitDef* factory = facDef->GetDef();
    UnitDef* turret = nanoDef->GetDef();
    const float cell = SQUARE_SIZE * 2;
    const float depth = (factory->GetZSize() / 2) * cell;
    const float width = (turret->GetXSize() / 2) * cell;
    const float length = (turret->GetZSize() / 2) * cell;
    const float spacing = std::max(0, gap) * cell;
    const AIFloat3 forwards[] = {{0,0,1},{1,0,0},{0,0,-1},{-1,0,0}};
    const AIFloat3 sides[] = {{1,0,0},{0,0,-1},{-1,0,0},{0,0,1}};
    const AIFloat3 front = facPos - forwards[facing] * (depth * .5f);
    const float blockWidth = cols * width + (cols - 1) * spacing;
    const float blockDepth = rows * length + (rows - 1) * spacing;
    AIFloat3 factoryPosition = facPos;
    CorrectPosition(factoryPosition);
    factoryPosition = Pos2BuildPos(facDef, factoryPosition, facing);
    int2 zoneFirst, zoneLast, factoryFirst, factoryLast;
    if (!RectCells(front - forwards[facing] * (blockDepth * .5f), facing,
            blockWidth * .5f, blockDepth * .5f, zoneFirst, zoneLast)
        || IsAllyLayoutRectBlocked(zoneFirst, zoneLast)
        || !ReservationCells(facDef, factoryPosition, facing, factoryFirst, factoryLast)) return false;
    std::vector<layout_rank::CellRect> occupied{{factoryFirst.x,factoryFirst.y,factoryLast.x,factoryLast.y}};
    auto exits = FactoryExitLanes();
    int2 exitFirst, exitLast;
    if (!facDef->IsMobile() && facDef->IsBuilder()
        && ExitLaneCells(facDef, factoryPosition, facing,
            EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN, exitFirst, exitLast))
        exits.push_back({exitFirst.x,exitFirst.y,exitLast.x,exitLast.y});
    const auto all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
    bool heldCell = false;
    for (int z=zoneFirst.y; z<zoneLast.y && !heldCell; ++z)
        for (int x=zoneFirst.x; x<zoneLast.x; ++x)
            if (!blockingMap.IsBlocked(x,z,all)
                && !(x>=factoryFirst.x && x<factoryLast.x && z>=factoryFirst.y && z<factoryLast.y)) {
                heldCell=true; break;
            }
    if (!heldCell) return false;
    bool reachable = false;
    for (int row=0; row<rows; ++row) for (int column=0; column<cols; ++column) {
        const float back = row*(length+spacing)+length*.5f;
        const float lateral = (column-(cols-1)*.5f)*(width+spacing);
        AIFloat3 point = front-forwards[facing]*back+sides[facing]*lateral;
        CorrectPosition(point);
        point=Pos2BuildPos(nanoDef,point,facing);
        int2 first,last;
        if (!ReservationCells(nanoDef,point,facing,first,last) || !CanBeBuiltAt(nanoDef,point)
            || FindSlotAt(nanoDef,point)>=0 || IsAllyLayoutRectBlocked(first,last)) continue;
        const layout_rank::CellRect rectangle{first.x,first.y,last.x,last.y};
        if (layout_rank::OverlapsAny(rectangle,occupied) || layout_rank::OverlapsAny(rectangle,exits)
            || localReservations.OverlapsSlot({first.x,first.y,last.x,last.y})) continue;
        bool free = true;
        for (int z=first.y; z<last.y && free; ++z) for (int x=first.x; x<last.x; ++x)
            if (blockingMap.IsResourceSite(x,z) || blockingMap.IsBlocked(x,z,all)) { free=false; break; }
        // ReserveZone claims only initially free cells. Existing blocked cells
        // never become owned by the hypothetical zone, including another zone.
        if (!free) continue;
        occupied.push_back(rectangle);
        if (point.SqDistance2D(facPos)<=SQUARE(nanoDef->GetBuildDistance())) reachable=true;
    }
    return reachable;
}

int CTerrainManager::ReserveNanoBlockAt(CCircuitDef* nanoDef, CCircuitDef* facDef, const AIFloat3& facPos, int facing, int cols, int rows, int gap)
{
	if ((nanoDef == nullptr) || (facDef == nullptr) || (facDef->GetDef() == nullptr)) {
		return 0;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	UnitDef* unitDef = facDef->GetDef();
	const float depth = (unitDef->GetZSize() / 2) * (SQUARE_SIZE * 2);
	AIFloat3 fwd;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: fwd = AIFloat3(0.f, 0.f, 1.f);  break;
		case UNIT_FACING_EAST:  fwd = AIFloat3(1.f, 0.f, 0.f);  break;
		case UNIT_FACING_NORTH: fwd = AIFloat3(0.f, 0.f, -1.f); break;
		case UNIT_FACING_WEST:  fwd = AIFloat3(-1.f, 0.f, 0.f); break;
	}
	const AIFloat3 frontCentre = facPos - fwd * (depth * 0.5f);  // the factory's back edge
	// The block is laid in a zone of its own, not as plain slots: a plain slot
	// refuses the cells of the factory's own yard, and the Cortex and Legion
	// labs (block class fac_bot_pass) have a yard behind them - every plain
	// block behind one was refused ("blocked (blocker 0x1)"). A zone slot
	// tolerates the yard; the engine's own test still decides buildability.
	if (!layoutEnabled) {
		return ReserveGrid(nanoDef, frontCentre, facing, cols, rows, gap, 0);  // logs the refusal once
	}
	UnitDef* nanoUd = nanoDef->GetDef();
	if (nanoUd == nullptr) {
		return 0;
	}
	const float cell = SQUARE_SIZE * 2;
	const float w = (nanoUd->GetXSize() / 2) * cell;
	const float d = (nanoUd->GetZSize() / 2) * cell;
	const float g = std::max(0, gap) * cell;
	const float blockW = cols * w + (cols - 1) * g;
	const float blockD = rows * d + (rows - 1) * g;
	const int zone = ReserveZone(frontCentre - fwd * (blockD * 0.5f), facing, blockW * 0.5f, blockD * 0.5f, false);
	if (zone == 0) {
		return 0;
	}
	const int group = LayBand(zone, nanoDef, frontCentre, facing, cols, rows, gap, true, false, false, 0);
	if (group <= 0 || GetGroupCount(group, false) == 0) {
		// A failed support probe must not leave an empty zone blocking the next
		// candidate. Successful groups retain their zone for future construction.
		if (group > 0) ReleaseGroup(group);
		ReleaseZone(zone);
		return 0;
	}
	return group;
}


void CTerrainManager::IndexLocalSlot(int id)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
    const auto it = reservations.find(id);
    int2 a, b;
    if (it == reservations.end() || it->second.consumed
            || !ReservationCells(it->second.def, it->second.pos, it->second.facing, a, b)) {
        localReservations.EraseSlot(id);
        return;
    }
    localReservations.PutSlot(id, {a.x, a.y, b.x, b.y});
}

void CTerrainManager::ShareSlot(int id)
{
    IndexLocalSlot(id);
    const auto it = reservations.find(id);
    if (it == reservations.end()) return;
    int2 a, b;
    const auto& r = it->second;
    // Once work starts, protect the entire campus, not only its first frame.
    // AIR cannot relocate its remaining bays after activation. This lease lasts
    // until ReleaseZone and persists through the existing named-int save data.
    if (r.zone > 0 && (r.claimed || r.consumed || r.unitId != 0)) {
        if (activeLayoutZones.insert(r.zone).second) {
            layoutInts["native.activeZone." + std::to_string(r.zone)] = 1;
            ShareZone(r.zone);
        }
    }
    if (ReservationCells(r.def, r.pos, r.facing, a, b)) {
        if (IsAllyLayoutRectBlocked(a, b)) circuit->LOG("[INVARIANT] INV-088: reservation %i overlaps an allied plan", id);
        circuit->GetAllyTeam()->GetLayoutReservations().Put(circuit->GetTeamId(),
            r.claimed || r.consumed || r.unitId != 0 ? allied_layout::Reservations::COMMITTED_SLOT : allied_layout::Reservations::SLOT,
            id, {a.x, a.y, b.x, b.y});
    }
}

void CTerrainManager::ShareZone(int id)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
    const auto it = zones.find(id);
    if (it == zones.end()) return;
    const auto& z = it->second;
    if (GetLayoutInt("native.activeZone." + std::to_string(id), 0) != 0) activeLayoutZones.insert(id);
    if (GetLayoutInt("native.clearingZone." + std::to_string(id), 0) != 0) clearingZones.insert(id);
    localReservations.PutZone(id, {z.c1.x, z.c1.y, z.c2.x, z.c2.y});
    if (GetLayoutInt("native.clearingZone." + std::to_string(id), 0) == 0 && IsAllyLayoutRectBlocked(z.c1, z.c2)) circuit->LOG("[INVARIANT] INV-088: zone %i overlaps an allied plan", id);
    circuit->GetAllyTeam()->GetLayoutReservations().Put(circuit->GetTeamId(),
        activeLayoutZones.count(id) != 0
            ? allied_layout::Reservations::COMMITTED_ZONE : allied_layout::Reservations::ZONE,
        id, {z.c1.x, z.c1.y, z.c2.x, z.c2.y});
    if (z.corridor) {
        circuit->GetAllyTeam()->GetLayoutReservations().Put(circuit->GetTeamId(), allied_layout::Reservations::EXIT,
            id, {z.c1.x, z.c1.y, z.c2.x, z.c2.y});
    }
}

// Ordinary builders participate in shared exclusion without enabling layout packing.
// Toggle/load is O(own units + pending tasks); normal updates touch one footprint.
void CTerrainManager::SetBuildSiteReservations(bool enabled)
{
    layoutInts["native.ordinarySites"] = enabled ? 1 : 0;
    if (buildSiteReservations == enabled) return;
    buildSiteReservations = enabled;
    auto& shared = circuit->GetAllyTeam()->GetLayoutReservations();
    shared.RemoveKind(circuit->GetTeamId(), allied_layout::Reservations::TASK);
    shared.RemoveKind(circuit->GetTeamId(), allied_layout::Reservations::STRUCTURE);
    if (enabled) for (const auto& entry : circuit->GetTeamUnits()) ObserveBuildStructure(entry.second);
    for (int type = 0; type < int(IBuilderTask::BuildType::REPAIR); ++type) {
        for (auto* task : circuit->GetBuilderManager()->GetTasks(IBuilderTask::BuildType(type))) {
            task->RefreshBuildSiteClaim();
        }
    }
}

bool CTerrainManager::ReserveBuildSite(int& claim, CCircuitDef* def, const AIFloat3& pos, int facing)
{
    if (!geom::is_valid(pos)) return false;
    if (facing < 0 || facing > 3) facing = UNIT_FACING_SOUTH;
    if (def == nullptr || def->IsMobile() || IsResourceBuildingSite(def, pos, facing)) {
        ReleaseBuildSite(claim);
        return true;
    }
    int2 a, b;
    if (!ReservationCells(def, Pos2BuildPos(def, pos, facing), facing, a, b)) return false;
    // A clearing lease also excludes this team's ordinary tasks. The project
    // releases it synchronously into exact slots before dispatching builders.
    for (int id : clearingZones) {
        const auto it = zones.find(id);
        if (it != zones.end() && allied_layout::Rect{a.x,a.y,b.x,b.y}.Overlaps(
            {it->second.c1.x,it->second.c1.y,it->second.c2.x,it->second.c2.y})) return false;
    }
    if (FactoryCorridorBlocked(a,b) || !EnsureFactoryCorridor(def,pos,facing)) return false;
    auto& shared = circuit->GetAllyTeam()->GetLayoutReservations();
    // ClaimTask performs admission itself; do not query the same cells twice.
    if (buildSiteReservations) {
        const bool accepted=shared.ClaimTask(circuit->GetTeamId(), claim, {a.x,a.y,b.x,b.y});
        if (accepted && circuit->GetFactoryManager()->GetFactoryDef(def)) factoryCorridors.TaskClaimed(claim);
        return accepted;
    }
    ReleaseBuildSite(claim);
    return !shared.OverlapsOther(circuit->GetTeamId(), {a.x,a.y,b.x,b.y});
}

void CTerrainManager::ReleaseBuildSite(int& claim)
{
    factoryCorridors.TaskReleased(claim);
    if (claim != 0) circuit->GetAllyTeam()->GetLayoutReservations().ReleaseTask(circuit->GetTeamId(), claim);
}

void CTerrainManager::ObserveBuildStructure(CCircuitUnit* unit)
{
    if (!buildSiteReservations || unit->GetCircuitDef()->IsMobile()) return;
    auto* def = unit->GetCircuitDef();
    const int facing = unit->GetUnit()->GetBuildingFacing();
    const auto pos = unit->GetPos(circuit->GetLastFrame()) + def->GetMidPosOffset(facing);
    if (circuit->GetFactoryManager()->GetFactoryDef(def)) {
        factoryCorridors.ObserveFactory(unit->GetId(), def, pos, facing, circuit->GetFactoryManager()->IsT1Factory(def));
    }
    int2 a, b;
    if (!IsResourceBuildingSite(def, pos, facing) && ReservationCells(def, Pos2BuildPos(def, pos, facing), facing, a, b)) {
        circuit->GetAllyTeam()->GetLayoutReservations().Put(circuit->GetTeamId(), allied_layout::Reservations::STRUCTURE,
            unit->GetId(), {a.x,a.y,b.x,b.y});
    }
}

void CTerrainManager::ForgetBuildStructure(int unitId)
{
    factoryCorridors.ForgetFactory(unitId);
    if (buildSiteReservations) circuit->GetAllyTeam()->GetLayoutReservations().Erase(
        circuit->GetTeamId(), allied_layout::Reservations::STRUCTURE, unitId);
}

bool CTerrainManager::IsAllyLayoutRectBlocked(const int2& c1, const int2& c2) const
{
    return circuit->GetAllyTeam() != nullptr && circuit->GetAllyTeam()->GetLayoutReservations().OverlapsOther(
        circuit->GetTeamId(), {c1.x, c1.y, c2.x, c2.y});
}

bool CTerrainManager::IsAllyLayoutBlocked(CCircuitDef* cdef, const AIFloat3& pos, int facing) const
{
    int2 a, b;
    if (cdef == nullptr || cdef->IsMobile()) return false;
    if (facing < 0 || facing > 3) facing = UNIT_FACING_SOUTH;
    // Zone rectangles enclose holes. A genuine resource building wholly on its
    // matching immutable site may use that cutout; no other footprint may.
    // Metal maps have no MEX site markers, so their dense field reservations
    // continue to respect allied cluster ownership exactly as before.
    if (IsResourceBuildingSite(cdef, pos, facing)) return false;
    return ReservationCells(cdef, Pos2BuildPos(cdef, pos, facing), facing, a, b) && IsAllyLayoutRectBlocked(a, b);
}

bool CTerrainManager::CanActivateZone(int id) const
{
    if (id <= 0 || activeLayoutZones.count(id) != 0) return true;
    const auto zone = zones.find(id);
    return zone == zones.end() || !IsAllyLayoutRectBlocked(zone->second.c1, zone->second.c2);
}

bool CTerrainManager::IsReservationBuildable(int id) const
{
    const auto it = reservations.find(id);
    if (it == reservations.end()) return false;
    const auto& r = it->second;
    return !r.consumed && !r.claimed && r.unitId == 0 && !IsSlotDead(id)
        && StrictReservationAllowed(id) && CanActivateZone(r.zone) && !IsAllyLayoutBlocked(r.def, r.pos, r.facing) && IsEngineBuildable(r.def, r.pos, r.facing);
}

bool CTerrainManager::IsAlliedSpaceFree(const CCircuitDef* def, const AIFloat3& pos, int facing) const
{
    if (!def || facing < 0 || facing > 3) return false;
    int2 a, b;
    return ReservationCells(const_cast<CCircuitDef*>(def), Pos2BuildPos(const_cast<CCircuitDef*>(def),pos,facing),facing,a,b)
        && (!circuit->GetAllyTeam() || !circuit->GetAllyTeam()->GetLayoutReservations().OverlapsAnyOther(
            circuit->GetTeamId(), {a.x,a.y,b.x,b.y}));
}

bool CTerrainManager::StrictReservationAllowed(int id) const
{
    if (GetLayoutInt("strict.slot." + std::to_string(id), 0) == 0) return true;
    const auto it = reservations.find(id);
    return it != reservations.end() && IsAlliedSpaceFree(it->second.def,it->second.pos,it->second.facing);
}

bool CTerrainManager::CanReserveArea(const AIFloat3& centre, int facing, float halfAcross, float halfAlong) const
{
    int2 a, b;
    const float hx = ((facing & 1) == 0) ? halfAcross : halfAlong;
    const float hz = ((facing & 1) == 0) ? halfAlong : halfAcross;
    return layoutEnabled && halfAcross > 0.f && halfAlong > 0.f
        && centre.x >= hx && centre.z >= hz && centre.x + hx <= GetTerrainWidth() && centre.z + hz <= GetTerrainHeight()
        && RectCells(centre, facing, halfAcross, halfAlong, a, b)
        && IsRectFree(base_layout::Rect{a.x, a.y, b.x, b.y});
}

int CTerrainManager::GetGroupActivationState(int group) const
{
    bool found = false, blocked = false;
    if (group <= 0) return -1;
    for (const auto& entry : reservations) {
        const auto& r = entry.second;
        if (r.group != group) continue;
        found = true;
        if (r.claimed || r.consumed || r.unitId != 0) return 2;
        if (!IsReservationBuildable(r.id)) blocked = true;
    }
    return !found ? -1 : blocked ? 1 : 0;
}

int CTerrainManager::GetZoneActivationState(int zone) const
{
    if (zones.find(zone) == zones.end()) return -1;
    bool blocked = false;
    for (const auto& entry : reservations) {
        const auto& r = entry.second;
        if (r.zone != zone) continue;
        if (r.claimed || r.consumed || r.unitId != 0) return 2;
        if (!IsReservationBuildable(r.id)) blocked = true;
    }
    return blocked ? 1 : 0;
}

int CTerrainManager::GetGroupZone(int group) const
{
    for (const auto& r : reservations) if (group > 0 && r.second.group == group) return r.second.zone;
    return 0;
}

int CTerrainManager::ReserveClusterEnvelope(int slot, int group)
{
    int2 low(blockingMap.columns, blockingMap.rows), high(0, 0);
    for (const auto& entry : reservations) {
        const auto& r = entry.second;
        if (r.id != slot && (group <= 0 || r.group != group)) continue;
        int2 a, b;
        if (!ReservationCells(r.def, r.pos, r.facing, a, b)) continue;
        low.x = std::min(low.x, a.x); low.y = std::min(low.y, a.y);
        high.x = std::max(high.x, b.x); high.y = std::max(high.y, b.y);
    }
    if (low.x >= high.x || low.y >= high.y) return 0;
    return ReserveZone(AIFloat3((low.x + high.x) * SQUARE_SIZE, 0.f, (low.y + high.y) * SQUARE_SIZE),
        0, (high.x - low.x) * SQUARE_SIZE, (high.y - low.y) * SQUARE_SIZE, false);
}

bool CTerrainManager::CanReserveBuilding(CCircuitDef* cdef, const AIFloat3& position, int facing)
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return false;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	AIFloat3 pos = position;
	CorrectPosition(pos);
	pos = Pos2BuildPos(cdef, pos, facing);
	int2 c1, c2;
	return layoutEnabled && ReservationCells(cdef, pos, facing, c1, c2) && CanBeBuiltAt(cdef, pos) && IsSlotFree(c1, c2, 0, -1)
			&& !layout_rank::OverlapsAny(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y}, FactoryExitLanes())  // D-099
			&& IsEngineBuildable(cdef, pos, facing);  // D-116: last, the one engine call
}

// Lolcannon site clearing (owner 2026-11-24, lolcannon_clear.as): 17 live rounds reclaimed their
// blockers and none reserved its site, because the footprint was held by ground reclaim cannot free.
// This answers, before a round, what would still refuse the footprint once the round's own
// structures (ownIds) and the allied structures on it are gone. Their blocker marks are lifted for
// the test and put back (counted marks, exact); nothing else changes. Reasons, in CanReserveBuilding's
// order: factory corridor / exit lane, an allied plan (zone, slot, exit, task; a structure only when
// !allyStructuresGo), one of our layout zones, a metal/geo spot, one of our reservations (named, and
// whether it is the slot of a structure the round reclaims: MarkSlotRecycled frees that one), a
// structure we keep. The engine's ground test is not run: the structures still stand.
// O(footprint cells + allied entries + ownIds marks); planning time only, never per frame.
std::string CTerrainManager::ClearedReserveBlock(CCircuitDef* cdef, const AIFloat3& position, int facing,
	const std::vector<int>& ownIds, bool allyStructuresGo, std::string& allyDefs)
{
	allyDefs.clear();
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) return "no def";
	if ((facing < 0) || (facing > 3)) facing = UNIT_FACING_SOUTH;
	AIFloat3 pos = position;
	CorrectPosition(pos);
	pos = Pos2BuildPos(cdef, pos, facing);
	int2 c1, c2;
	if (!ReservationCells(cdef, pos, facing, c1, c2)) return "off map";
	if (FactoryCorridorBlocked(c1, c2)) return "a factory corridor";
	if (layout_rank::OverlapsAny(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y}, FactoryExitLanes())) return "a factory exit lane";
	const int frame = circuit->GetLastFrame();
	std::string why;
	if (circuit->GetAllyTeam() != nullptr) {
		const allied_layout::Rect rect{c1.x, c1.y, c2.x, c2.y};
		circuit->GetAllyTeam()->GetLayoutReservations().ForEachBlockingOther(circuit->GetTeamId(), rect,
			[&](int owner, int kind, int id, const allied_layout::Rect&) {
				if (kind == allied_layout::Reservations::STRUCTURE) {
					CAllyUnit* u = circuit->GetFriendlyUnit(id);
					const bool standing = (u != nullptr) && (u->GetCircuitDef() != nullptr) && (u->GetUnit()->GetTeam() == owner);
					if (standing) {
						if (!allyDefs.empty()) allyDefs += ",";
						allyDefs += u->GetCircuitDef()->GetDef()->GetName() + std::string(":") + std::to_string(id);
						if (allyStructuresGo) return;
						if (why.empty()) why = "team " + std::to_string(owner) + "'s " + u->GetCircuitDef()->GetDef()->GetName();
						return;
					}
					// a record whose structure left that team (given away) or is gone: stale ground
					if (why.empty()) why = "team " + std::to_string(owner) + "'s record of structure " + std::to_string(id)
						+ ((u == nullptr) ? " (gone)" : " (now team " + std::to_string(u->GetUnit()->GetTeam()) + "'s)");
					return;
				}
				if (why.empty()) {
					static const char* names[] = {"slot", "zone", "exit corridor", "build task", "structure", "slot", "zone"};
					why = "team " + std::to_string(owner) + "'s planned " + names[std::clamp(kind, 0, 6)] + " " + std::to_string(id);
				}
			});
	}
	if (!why.empty()) return why;
	if (localReservations.OverlapsZone({c1.x, c1.y, c2.x, c2.y})) {
		int zone = 0;
		for (int z = c1.y; z < c2.y && zone == 0; ++z) for (int x = c1.x; x < c2.x && zone == 0; ++x) zone = ZoneAt(x, z);
		std::string name;
		for (const auto& kv : layoutZones) if (kv.second == zone) { name = " (" + kv.first + ")"; break; }
		return "our layout zone " + std::to_string(zone) + name;
	}
	// lift the round's own structures (and, allyStructuresGo, the allied ones we mark) for the test
	std::vector<SStructure> lifted;
	if (allyStructuresGo) {
		if (circuit->IsAllyAware()) MarkAllyBuildings();
		for (const SStructure& s : markedAllies) {
			int2 a, b;
			if (!ReservationCells(s.cdef, s.pos, s.facing, a, b) || a.x >= c2.x + 8 || c1.x >= b.x + 8 || a.y >= c2.y + 8 || c1.y >= b.y + 8) continue;
			MarkBlocker(s, false);
			lifted.push_back(s);
		}
	}
	for (int id : ownIds) {
		CCircuitUnit* u = circuit->GetTeamUnit(id);
		if ((u == nullptr) || (u->GetCircuitDef() == nullptr) || u->GetCircuitDef()->IsMobile()) continue;
		const int f = u->GetUnit()->GetBuildingFacing();
		SStructure s = {-1, u->GetCircuitDef(), u->GetPos(frame) + u->GetCircuitDef()->GetMidPosOffset(f), f};
		MarkBlocker(s, false);
		lifted.push_back(s);
	}
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y && why.empty(); ++z) {
		for (int x = c1.x; x < c2.x && why.empty(); ++x) {
			if (!blockingMap.IsInBounds(x, z)) { why = "the map edge"; break; }
			if (blockingMap.IsResourceSite(x, z)) { why = "a metal/geo spot"; break; }
			if (!blockingMap.IsBlocked(x, z, all)) continue;
			if (!blockingMap.IsReserved(x, z)) {
				why = "a structure we keep (cell " + std::to_string(x * SQUARE_SIZE * 2) + ", " + std::to_string(z * SQUARE_SIZE * 2) + ")";
				break;
			}
			// one of our reservations: which, and is it a round blocker's own slot
			why = "our reservation";
			for (const auto& kv : reservations) {
				const SReservation& r = kv.second;
				int2 r1, r2;
				if (!ReservationCells(r.def, r.pos, r.facing, r1, r2) || x < r1.x || x >= r2.x || z < r1.y || z >= r2.y) continue;
				// a round blocker's own slot: the round's reclaim marks it recycled (MarkSlotRecycled), so
				// it is erased, not restored, when its structure goes
				if ((r.unitId != 0) && (std::find(ownIds.begin(), ownIds.end(), r.unitId) != ownIds.end())) { why.clear(); break; }
				why = std::string("our reservation ") + r.def->GetDef()->GetName() + " " + std::to_string(r.id)
					+ (r.unitId != 0 ? " (a standing structure's slot)" : (layoutInts.count("native.lost." + std::to_string(r.id)) > 0
						? " (a lost structure's slot, kept to be rebuilt)" : ""));
				break;
			}
		}
	}
	for (const SStructure& s : lifted) MarkBlocker(s, true);
	return why;
}

bool CTerrainManager::IsEngineBuildable(CCircuitDef* cdef, const AIFloat3& buildPos, int facing) const
{
	// The engine's own build test: false for ground it will not build on (slope
	// past the def's maxHeightDif, water or land the def cannot stand on, a
	// structure); units standing there and reclaimable features pass (the
	// builder moves them / reclaims them first)
	return !IsResourceFootprintBlocked(cdef, buildPos, facing)
		&& circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), buildPos, facing);
}

bool CTerrainManager::IsResourceAreaBlocked(const AIFloat3& centre, int facing, float halfAcross, float halfAlong) const
{
	int2 a, b;
	if (!RectCells(centre, facing, halfAcross, halfAlong, a, b)) return true;
	for (int z = a.y; z < b.y; ++z) for (int x = a.x; x < b.x; ++x) {
		if (blockingMap.IsResourceSite(x, z)) return true;
	}
	return false;
}

bool CTerrainManager::IsResourceFootprintBlocked(CCircuitDef* cdef, const AIFloat3& pos, int facing) const
{
	if (cdef == nullptr || cdef->IsMobile()) return false;
	// Resource buildings retain their normal site/upgrade path; first-factory
	// placement exceptions may ignore layouts, but never steal resource ground.
	SBlockingMap::SM mask = STRUCT_BIT(ALL);
	if (cdef->GetExtractsM() > 0.f) mask &= ~STRUCT_BIT(MEX);
	if (cdef->GetDef()->IsNeedGeo()) mask &= ~STRUCT_BIT(GEO);
	int2 a, b;
	if (!ReservationCells(cdef, Pos2BuildPos(cdef, pos, facing), facing, a, b)) return true;
	for (int z = a.y; z < b.y; ++z) for (int x = a.x; x < b.x; ++x) {
		if (blockingMap.IsResourceSite(x, z, mask)) return true;
	}
	return false;
}

bool CTerrainManager::IsResourceBuildingSite(CCircuitDef* cdef, const AIFloat3& pos, int facing) const
{
	if (cdef == nullptr || cdef->IsMobile()) return false;
	const auto mask = cdef->GetExtractsM() > 0.f ? STRUCT_BIT(MEX)
		: cdef->GetDef()->IsNeedGeo() ? STRUCT_BIT(GEO) : STRUCT_BIT(NONE);
	if (mask == STRUCT_BIT(NONE)) return false;
	int2 a, b;
	if (!ReservationCells(cdef, Pos2BuildPos(cdef, pos, facing), facing, a, b)) return false;
	for (int z = a.y; z < b.y; ++z) for (int x = a.x; x < b.x; ++x) {
		if (!blockingMap.IsResourceSite(x, z, mask)) return false;
	}
	return true;
}

float CTerrainManager::BuildableFraction(CCircuitDef* cdef, const AIFloat3& centre, float halfAcross, float halfAlong, int facing)
{
	SSlowCall slow("BuildableFraction", circuit);
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return 0.f;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	AIFloat3 fwd, side;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: fwd = AIFloat3(0.f, 0.f, 1.f);  side = AIFloat3(1.f, 0.f, 0.f);  break;
		case UNIT_FACING_EAST:  fwd = AIFloat3(1.f, 0.f, 0.f);  side = AIFloat3(0.f, 0.f, -1.f); break;
		case UNIT_FACING_NORTH: fwd = AIFloat3(0.f, 0.f, -1.f); side = AIFloat3(-1.f, 0.f, 0.f); break;
		case UNIT_FACING_WEST:  fwd = AIFloat3(-1.f, 0.f, 0.f); side = AIFloat3(0.f, 0.f, 1.f);  break;
	}
	CMap* map = circuit->GetMap();
	UnitDef* unitDef = cdef->GetDef();
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	const float step = SQUARE_SIZE * 4;
	int total = 0, ok = 0;
	for (float a = -halfAlong; a <= halfAlong; a += step) {
		for (float s = -halfAcross; s <= halfAcross; s += step) {
			++total;
			const AIFloat3 p = centre + fwd * a + side * s;
			if ((p.x < 0.f) || (p.z < 0.f) || (p.x >= GetTerrainWidth()) || (p.z >= GetTerrainHeight())) {
				continue;  // off the map counts against the site
			}
			const int x = int(p.x) / (SQUARE_SIZE * 2);
			const int z = int(p.z) / (SQUARE_SIZE * 2);
			if (!blockingMap.IsInBounds(x, z) || blockingMap.IsBlocked(x, z, all)) {
				continue;
			}
			if (!CanBeBuiltAt(cdef, p) || !map->IsPossibleToBuildAt(unitDef, p, facing)) {
				continue;
			}
			++ok;
		}
	}
	return (total > 0) ? float(ok) / float(total) : 0.f;
}

bool CTerrainManager::SetLayoutEnabled(bool enabled)
{
	++packingRevision;
	if (enabled && !layoutConfigured) {
		if (!layoutRefusalLogged) {
			layoutRefusalLogged = true;
			circuit->LOG("RESERVE: layout opt-in refused: behaviour.json layout.enabled is false");
		}
		layoutEnabled = false;
		return false;
	}
	layoutEnabled = enabled;
	return layoutEnabled;
}

bool CTerrainManager::IsRectFree(const base_layout::Rect& rect) const
{
	if (FactoryCorridorBlocked(int2(rect.minX,rect.minZ),int2(rect.maxX,rect.maxZ))) return false;
	if (IsAllyLayoutRectBlocked(int2(rect.minX, rect.minZ), int2(rect.maxX, rect.maxZ))) return false;
	if (!base_layout::InBounds(rect, blockingMap.columns, blockingMap.rows)) {
		return false;
	}
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = rect.minZ; z < rect.maxZ; ++z) {
		for (int x = rect.minX; x < rect.maxX; ++x) {
			if (blockingMap.IsBlocked(x, z, all)) {
				return false;
			}
		}
	}
	return true;
}

int CTerrainManager::ReserveExactZone(const std::string& name, const base_layout::Rect& rect, bool corridor)
{
	const auto found = layoutZones.find(name);
	if (found != layoutZones.end()) {
		return found->second;
	}
	if (!layoutEnabled || !IsRectFree(rect)) {
		return 0;
	}
	if (zoneMap.size() != blockingMap.grid.size()) {
		zoneMap.assign(blockingMap.grid.size(), 0);
	}
	const int id = nextZoneId++;
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = rect.minZ; z < rect.maxZ; ++z) {
		for (int x = rect.minX; x < rect.maxX; ++x) {
			blockingMap.AddReservationUnderlay(x, z, all);
			zoneMap[z * blockingMap.columns + x] = id;
		}
	}
	zones[id] = SZone{id, int2(rect.minX, rect.minZ), int2(rect.maxX, rect.maxZ), corridor,
			rect.Width() * rect.Depth()};
	ShareZone(id);
	layoutZones[name] = id;
	return id;
}

int CTerrainManager::EnsureLayoutGroup(const std::string& name)
{
	const auto found = layoutGroups.find(name);
	if (found != layoutGroups.end()) {
		return found->second;
	}
	const int id = nextGroupId++;
	layoutGroups[name] = id;
	return id;
}

int CTerrainManager::GetLayoutGroupId(const std::string& name) const
{
	const auto found = layoutGroups.find(name);
	return (found == layoutGroups.end()) ? 0 : found->second;
}

bool CTerrainManager::HasLayoutGroup(const std::string& name) const
{
	return GetLayoutGroupId(name) > 0;
}

int CTerrainManager::GetLayoutGroupTotal(const std::string& name) const
{
	const int group = GetLayoutGroupId(name);
	return (group == 0) ? 0 : GetGroupCount(group, false);
}

int CTerrainManager::GetLayoutGroupBuilt(const std::string& name) const
{
	const int group = GetLayoutGroupId(name);
	if (group == 0) {
		return 0;
	}
	int count = 0;
	for (const auto& kv : reservations) {
		if ((kv.second.group == group) && (kv.second.unitId != 0)) {
			CCircuitUnit* unit = circuit->GetTeamUnit(kv.second.unitId);
			if ((unit != nullptr) && !unit->GetUnit()->IsBeingBuilt()) {
				++count;
			}
		}
	}
	return count;
}

int CTerrainManager::GetLayoutGroupStarted(const std::string& name) const
{
	const int group = GetLayoutGroupId(name);
	if (group == 0) {
		return 0;
	}
	int count = 0;
	for (const auto& kv : reservations) {
		if ((kv.second.group == group) && (kv.second.claimed || kv.second.consumed)) {
			++count;
		}
	}
	return count;
}

int CTerrainManager::GetLayoutGroupAvailable(const std::string& name) const
{
	const int group = GetLayoutGroupId(name);
	if (group == 0) {
		return 0;
	}
	int count = 0;
	for (const auto& kv : reservations) {
		if ((kv.second.group == group) && !kv.second.claimed && !kv.second.consumed) {
			++count;
		}
	}
	return count;
}

int CTerrainManager::GetLayoutInt(const std::string& name, int fallback) const
{
	const auto found = layoutInts.find(name);
	return (found == layoutInts.end()) ? fallback : found->second;
}

AIFloat3 CTerrainManager::GetLayoutGroupCenter(const std::string& name) const
{
	const int group = GetLayoutGroupId(name);
	if (group == 0) {
		return AIFloat3(-RgtVector);
	}
	AIFloat3 center(ZeroVector);
	int count = 0;
	for (const auto& kv : reservations) {
		if (kv.second.group == group) {
			center += kv.second.pos;
			++count;
		}
	}
	return (count > 0) ? center / float(count) : AIFloat3(-RgtVector);
}

int CTerrainManager::GetNextLayoutSlot(const std::string& name, CCircuitUnit* builder, CCircuitDef* buildDef)
{
	const int group = GetLayoutGroupId(name);
	return GetNextLayoutSlot(group, builder, buildDef);
}

int CTerrainManager::GetNextLayoutSlot(int group, CCircuitUnit* builder, CCircuitDef* buildDef)
{
	if ((group == 0) || (builder == nullptr) || (buildDef == nullptr)) {
		return -1;
	}
	int best = -1;
	int bestOrder = std::numeric_limits<int>::max();
	for (const auto& kv : reservations) {
		const SReservation& reservation = kv.second;
		if ((reservation.group != group) || (reservation.def != buildDef)
				|| reservation.claimed || reservation.consumed) {
			continue;
		}
		if (!CanReachAtSafe(builder, reservation.pos, builder->GetCircuitDef()->GetBuildDistance())) {
			continue;
		}
		if ((reservation.order < bestOrder) || ((reservation.order == bestOrder) && (reservation.id < best))) {
			best = reservation.id;
			bestOrder = reservation.order;
		}
	}
	return best;
}

std::vector<int> CTerrainManager::GetCompletedFactoryNanoGroups() const
{
	std::vector<int> groups;
	for (const auto& named : layoutGroups) {
		static constexpr std::string_view suffix = ".factory";
		if ((named.first.size() <= suffix.size())
				|| (named.first.compare(named.first.size() - suffix.size(), suffix.size(), suffix) != 0)) {
			continue;
		}
		bool complete = false;
		for (const auto& kv : reservations) {
			const SReservation& reservation = kv.second;
			if ((reservation.group != named.second) || (reservation.unitId == 0)) {
				continue;
			}
			CCircuitUnit* factory = circuit->GetTeamUnit(reservation.unitId);
			complete = (factory != nullptr) && !factory->GetUnit()->IsBeingBuilt();
			break;
		}
		if (!complete) {
			continue;
		}
		const std::string nanoName = named.first.substr(0, named.first.size() - suffix.size()) + ".nano";
		const int group = GetLayoutGroupId(nanoName);
		if ((group > 0) && (std::find(groups.begin(), groups.end(), group) == groups.end())) {
			groups.push_back(group);
		}
	}
	return groups;
}

int CTerrainManager::GetFactoryNanoAvailable() const
{
	int count = 0;
	for (int group : GetCompletedFactoryNanoGroups()) {
		for (const auto& kv : reservations) {
			const SReservation& reservation = kv.second;
			if ((reservation.group == group) && !reservation.claimed && !reservation.consumed) {
				++count;
			}
		}
	}
	return count;
}

int CTerrainManager::GetFactoryNanoActive() const
{
	int started = 0;
	int built = 0;
	for (int group : GetCompletedFactoryNanoGroups()) {
		for (const auto& kv : reservations) {
			const SReservation& reservation = kv.second;
			if (reservation.group != group) {
				continue;
			}
			if (reservation.claimed || reservation.consumed) {
				++started;
			}
			if (reservation.unitId != 0) {
				CCircuitUnit* unit = circuit->GetTeamUnit(reservation.unitId);
				if ((unit != nullptr) && !unit->GetUnit()->IsBeingBuilt()) {
					++built;
				}
			}
		}
	}
	return started - built;
}

bool CTerrainManager::PinLayoutTask(IBuilderTask* task, const std::string& groupName, CCircuitUnit* builder)
{
	if (!layoutEnabled || (task == nullptr) || (builder == nullptr)) {
		return false;
	}
	const int id = GetNextLayoutSlot(groupName, builder, task->GetBuildDef());
	return (id >= 0) && task->PinReservation(id);
}

bool CTerrainManager::PinFactoryNanoTask(IBuilderTask* task, CCircuitUnit* builder)
{
	if (!layoutEnabled || (task == nullptr) || (builder == nullptr)) {
		return false;
	}
	int best = -1;
	int bestOrder = std::numeric_limits<int>::max();
	for (int group : GetCompletedFactoryNanoGroups()) {
		const int id = GetNextLayoutSlot(group, builder, task->GetBuildDef());
		if (id < 0) {
			continue;
		}
		const SReservation& reservation = reservations.at(id);
		if ((reservation.order < bestOrder) || ((reservation.order == bestOrder) && (id < best))) {
			best = id;
			bestOrder = reservation.order;
		}
	}
	return (best >= 0) && task->PinReservation(best);
}

bool CTerrainManager::CanReserveFactoryCluster(const base_layout::FactoryCluster& cluster,
		CCircuitDef* factoryDef, CCircuitDef* nanoDef)
{
	if (!cluster.valid || (factoryDef == nullptr) || (nanoDef == nullptr)) {
		return false;
	}
	const base_layout::Rect factoryRect = base_layout::RectFromCentre(
			cluster.factory.centre, cluster.factory.footprint, cluster.factory.facing);
	if (!IsRectFree(factoryRect) || !IsRectFree(cluster.nanoBounds) || !IsRectFree(cluster.exit)) {
		return false;
	}
	CMap* map = circuit->GetMap();
	const auto canBuild = [this, map](CCircuitDef* def, const base_layout::Slot& slot) {
		const AIFloat3 pos(slot.centre.x2 * base_layout::HALF_CELL_ELMOS, 0.f,
				slot.centre.z2 * base_layout::HALF_CELL_ELMOS);
		return CanBeBuiltAt(def, pos) && map->IsPossibleToBuildAt(def->GetDef(), pos, slot.facing);
	};
	if (!canBuild(factoryDef, cluster.factory)) {
		return false;
	}
	for (const base_layout::Slot& slot : cluster.nanos) {
		if (!canBuild(nanoDef, slot)) {
			return false;
		}
	}
	return true;
}

void CTerrainManager::ReleaseLayoutPrefix(const std::string& prefix)
{
	std::vector<int> groupIds;
	for (auto it = layoutGroups.begin(); it != layoutGroups.end();) {
		if (it->first.rfind(prefix, 0) == 0) {
			groupIds.push_back(it->second);
			it = layoutGroups.erase(it);
		} else {
			++it;
		}
	}
	for (int group : groupIds) {
		ReleaseGroup(group);
	}
	std::vector<int> zoneIds;
	for (auto it = layoutZones.begin(); it != layoutZones.end();) {
		if (it->first.rfind(prefix, 0) == 0) {
			zoneIds.push_back(it->second);
			it = layoutZones.erase(it);
		} else {
			++it;
		}
	}
	for (int zone : zoneIds) {
		ReleaseZone(zone);
	}
	for (auto it = layoutInts.begin(); it != layoutInts.end();) {
		if (it->first.rfind(prefix, 0) == 0) {
			it = layoutInts.erase(it);
		} else {
			++it;
		}
	}
}


bool CTerrainManager::ReserveFactoryCluster(const std::string& name, const base_layout::FactoryCluster& cluster,
		CCircuitDef* factoryDef, CCircuitDef* nanoDef, int& factoryReservation)
{
	factoryReservation = -1;
	if (!CanReserveFactoryCluster(cluster, factoryDef, nanoDef)) {
		return false;
	}
	const base_layout::Rect factoryRect = base_layout::RectFromCentre(
			cluster.factory.centre, cluster.factory.footprint, cluster.factory.facing);
	const int factoryZone = ReserveExactZone(name + ".factory.zone", factoryRect, false);
	const int nanoZone = ReserveExactZone(name + ".nano.zone", cluster.nanoBounds, false);
	const int exitZone = ReserveExactZone(name + ".exit", cluster.exit, true);
	if ((factoryZone == 0) || (nanoZone == 0) || (exitZone == 0)) {
		ReleaseLayoutPrefix(name);
		return false;
	}
	const int factoryGroup = EnsureLayoutGroup(name + ".factory");
	const int nanoGroup = EnsureLayoutGroup(name + ".nano");
	const AIFloat3 factoryPos(cluster.factory.centre.x2 * base_layout::HALF_CELL_ELMOS, 0.f,
			cluster.factory.centre.z2 * base_layout::HALF_CELL_ELMOS);
	factoryReservation = ReserveBuildingEx(factoryDef, factoryPos, cluster.factory.facing, 0,
			factoryGroup, false, false, false, factoryZone, true);
	if (factoryReservation < 0) {
		ReleaseLayoutPrefix(name);
		return false;
	}
	reservations[factoryReservation].order = 0;
	for (const base_layout::Slot& slot : cluster.nanos) {
		const AIFloat3 pos(slot.centre.x2 * base_layout::HALF_CELL_ELMOS, 0.f,
				slot.centre.z2 * base_layout::HALF_CELL_ELMOS);
		const int id = ReserveBuildingEx(nanoDef, pos, slot.facing, 0, nanoGroup,
				false, false, false, nanoZone, true);
		if (id < 0) {
			ReleaseLayoutPrefix(name);
			factoryReservation = -1;
			return false;
		}
		reservations[id].order = slot.order;
	}
	layoutInts[name + ".factory_slot"] = factoryReservation;
	layoutInts[name + ".exit_zone"] = exitZone;
	return true;
}


bool CTerrainManager::PlanFactoryPair(const std::string& name, CCircuitDef* firstFactory, CCircuitDef* secondFactory,
		CCircuitDef* nanoDef, const AIFloat3& base, int facing, int sideOffsetCells, int forwardOffsetCells)
{
	if (!layoutEnabled || (firstFactory == nullptr) || (secondFactory == nullptr) || (nanoDef == nullptr)
			|| (firstFactory->GetDef() == nullptr) || (secondFactory->GetDef() == nullptr)
			|| (nanoDef->GetDef() == nullptr) || !base_layout::IsFacingValid(facing)) {
		return false;
	}
	if (HasLayoutGroup(name + ".t1.factory") && HasLayoutGroup(name + ".t2.factory")) {
		return true;
	}
	const base_layout::Footprint firstFp{firstFactory->GetDef()->GetXSize() / 2, firstFactory->GetDef()->GetZSize() / 2};
	const base_layout::Footprint secondFp{secondFactory->GetDef()->GetXSize() / 2, secondFactory->GetDef()->GetZSize() / 2};
	const base_layout::Footprint nanoFp{nanoDef->GetDef()->GetXSize() / 2, nanoDef->GetDef()->GetZSize() / 2};
	base_layout::Point rear{
		int(std::lround(base.x / base_layout::HALF_CELL_ELMOS)),
		int(std::lround(base.z / base_layout::HALF_CELL_ELMOS))
	};
	rear = base_layout::Offset(rear, facing, 2 * forwardOffsetCells, 2 * sideOffsetCells);
	const base_layout::FactoryPair pair = base_layout::MakeFactoryPair(
			rear, facing, firstFp, base_layout::FactoryTier::T1,
			secondFp, base_layout::FactoryTier::T2, nanoFp,
			base_layout::FACTORY_EXIT_MARGIN * 2);
	if (!pair.valid
			|| !CanReserveFactoryCluster(pair.first, firstFactory, nanoDef)
			|| !CanReserveFactoryCluster(pair.second, secondFactory, nanoDef)) {
		return false;
	}
	int firstId = -1;
	int secondId = -1;
	if (!ReserveFactoryCluster(name + ".t1", pair.first, firstFactory, nanoDef, firstId)
			|| !ReserveFactoryCluster(name + ".t2", pair.second, secondFactory, nanoDef, secondId)) {
		ReleaseLayoutPrefix(name);
		return false;
	}
	factoryLineReady = true;
	factoryLineFacing = facing;
	factoryRearCentre = pair.rearEdgeCentre;
	factoryLineLeft2 = pair.sideMin2;
	factoryLineRight2 = pair.sideMax2;
	layoutNanoDefId = nanoDef->GetId();
	nextFactoryCluster = 1;
	layoutInts[name + ".facing"] = facing;
	layoutInts[name + ".t1_slot"] = firstId;
	layoutInts[name + ".t2_slot"] = secondId;
	circuit->LOG("RESERVE: factory pair '%s' committed atomically facing %i", name.c_str(), facing);
	return true;
}

bool CTerrainManager::PlanMexCluster(const std::string& name, CCircuitDef* def,
        const AIFloat3& origin, int facing, int cols, int rows)
{
    auto* economy = circuit->GetEconomyManager();
    if (!layoutEnabled || !economy->IsMetalMap() || name.empty() || def == nullptr
        || def->GetExtractsM() <= 0 || !geom::is_valid(origin)
        || !base_layout::IsFacingValid(facing) || cols < 1 || rows < 1 || cols > 8 || rows > 8) return false;
    const base_layout::Footprint fp{def->GetDef()->GetXSize() / 2, def->GetDef()->GetZSize() / 2};
    // Dense without overlapping extraction circles; rounding follows the same
    // build lattice as factories and economy modules. Policy chooses membership.
    const int pitch = int(std::ceil(def->GetExtrRangeM() * 2.f / BUILD_SQUARE_SIZE));
    const int gap = std::max(0, pitch - std::min(fp.x, fp.z));
    base_layout::Point anchor{int(std::lround(origin.x / 8.f)), int(std::lround(origin.z / 8.f))};
    anchor.x2 -= anchor.x2 & 1; anchor.z2 -= anchor.z2 & 1;
    auto slots = base_layout::GridBehind(anchor,
        facing, fp, cols, rows, gap, false, 0);
    for (auto& slot : slots) {
        const auto snapped = Pos2BuildPos(def, AIFloat3(slot.centre.x2 * 8.f, 0.f, slot.centre.z2 * 8.f), facing);
        slot.centre = {int(std::lround(snapped.x / 8.f)), int(std::lround(snapped.z / 8.f))};
    }
    const auto bounds = base_layout::BoundsOf(slots);
    if (slots.size() != std::size_t(cols * rows) || !IsRectFree(bounds)
        || layout_rank::OverlapsAny({bounds.minX, bounds.minZ, bounds.maxX, bounds.maxZ}, FactoryExitLanes())) return false;
    const auto position = [](const base_layout::Slot& s) {
        return AIFloat3(s.centre.x2 * 8.f, 0.f, s.centre.z2 * 8.f);
    };
    for (const auto& slot : slots) {
        const auto pos = position(slot);
        if (!economy->IsOwnSpot(pos) || !CanBeBuiltAt(def, pos)
            || !IsEngineBuildable(def, pos, facing) || economy->GetFieldYield(def, pos) <= .001f) return false;
    }
    std::vector<int> ids;
    for (const auto& slot : slots) {
        const int id = ReservePersistentBuilding(def, position(slot), facing);
        if (id < 0) {
            for (int old : ids) ReleasePersistentBuilding(old);
            return false;
        }
        ids.push_back(id);
    }
    const auto centre = base_layout::CentreOf(bounds);
    const int envelope = ReserveZone(AIFloat3(centre.x2 * 8.f, 0.f, centre.z2 * 8.f), 0,
        bounds.Width() * 8.f, bounds.Depth() * 8.f, false);
    for (std::size_t i = 0; i < ids.size(); ++i) layoutInts[name + ".slot." + std::to_string(i)] = ids[i];
    layoutInts[name + ".n"] = int(ids.size());
    layoutInts[name + ".zone"] = envelope;
    layoutInts[name + ".started"] = 0;
    circuit->LOG("METAL_CLUSTER: team=%i name=%s slots=%i pitch=%i", circuit->GetTeamId(), name.c_str(), int(ids.size()), (std::min(fp.x, fp.z) + gap) * BUILD_SQUARE_SIZE);
    return true;
}

bool CTerrainManager::PlanAirFactoryCluster(const std::string& name, CCircuitDef* firstFactory,
		CCircuitDef* repeatedFactory, CCircuitDef* nanoDef, const AIFloat3& origin,
		int facing, int count, int columns, int firstNanos, bool centerFirst, bool centerRepeated)
{
	if (!layoutEnabled || name.empty() || !MakesAircraft(circuit, firstFactory)
			|| !MakesAircraft(circuit, repeatedFactory) || nanoDef == nullptr || nanoDef->GetDef() == nullptr) return false;
	const auto footprint = [](CCircuitDef* d) {
		return base_layout::Footprint{d->GetDef()->GetXSize() / 2, d->GetDef()->GetZSize() / 2};
	};
	const auto plan = base_layout::MakeAirFactoryCluster(
			{int(std::lround(origin.x / 8.f)), int(std::lround(origin.z / 8.f))}, facing,
			footprint(firstFactory), footprint(repeatedFactory), footprint(nanoDef), count, columns, firstNanos, 20, centerFirst, centerRepeated);
	if (!plan.valid || !IsRectFree(plan.bounds)) return false;
	// Existing corridors are checked once; flying output needs no internal
	// ground lanes. Every other reservation caller retains its original policy.
	if (layout_rank::OverlapsAny({plan.bounds.minX, plan.bounds.minZ, plan.bounds.maxX, plan.bounds.maxZ}, FactoryExitLanes())) return false;
	const auto position = [](const base_layout::Slot& s) {
		return AIFloat3(s.centre.x2 * base_layout::HALF_CELL_ELMOS, 0.f, s.centre.z2 * base_layout::HALF_CELL_ELMOS);
	};
	const auto canBuild = [this, &position](CCircuitDef* d, const base_layout::Slot& s) {
		const auto p = position(s);
		return CanBeBuiltAt(d, p) && IsEngineBuildable(d, p, s.facing);
	};
	for (int b = 0; b < count; ++b) {
		if (!canBuild(b == 0 ? firstFactory : repeatedFactory, plan.factories[b])) return false;
		for (const auto& slot : plan.nanos[b]) {
			if (!canBuild(nanoDef, slot)
					|| position(slot).SqDistance2D(position(plan.factories[b])) > SQUARE(nanoDef->GetBuildDistance())) return false;
		}
	}
	std::vector<int> ids;
	std::vector<std::pair<std::string, int>> values;
	const auto reserve = [this, &position, &ids](CCircuitDef* d, const base_layout::Slot& s) {
		const auto p = position(s);
		const int zone = ReserveZone(p, s.facing, s.footprint.x * 8.f, s.footprint.z * 8.f, false);
		if (zone <= 0) return -1;
		const int id = ReserveBuildingEx(d, p, s.facing, 0, 0, true, false, false, zone, true, true);
		if (id < 0) ReleaseZone(zone);
		else ids.push_back(id);
		return id;
	};
	bool success = true;
	for (int b = 0; b < count && success; ++b) {
		const std::string key = name + ".bay." + std::to_string(b);
		const int id = reserve(b == 0 ? firstFactory : repeatedFactory, plan.factories[b]);
		values.emplace_back(key + ".slot", id);
		success = id >= 0;
		for (std::size_t n = 0; n < plan.nanos[b].size() && success; ++n) {
			const int nano = reserve(nanoDef, plan.nanos[b][n]);
			values.emplace_back(key + ".nano." + std::to_string(n), nano);
			success = nano >= 0;
		}
		values.emplace_back(key + ".n", int(plan.nanos[b].size()));
	}
	if (success) {
		const auto centre = base_layout::CentreOf(plan.bounds);
		const int envelope = ReserveZone(AIFloat3(centre.x2 * 8.f, 0.f, centre.z2 * 8.f), 0,
				plan.bounds.Width() * 8.f, plan.bounds.Depth() * 8.f, false);
		values.emplace_back(name + ".envelope", envelope);
		values.emplace_back(name + ".count", count);
		for (const auto& value : values) layoutInts[value.first] = value.second;
		return true;
	}
	for (int id : ids) ReleasePersistentBuilding(id);
	return false;
}

int CTerrainManager::AcquireFactoryReservation(CCircuitDef* factoryDef)
{
	if (!layoutEnabled || !factoryLineReady || (factoryDef == nullptr)) {
		return -1;
	}
	for (const auto& named : layoutGroups) {
		if ((named.first.rfind("tech.factory.", 0) != 0)
				|| (named.first.size() < 8)
				|| (named.first.compare(named.first.size() - 8, 8, ".factory") != 0)) {
			continue;
		}
		for (const auto& kv : reservations) {
			const SReservation& reservation = kv.second;
			if ((reservation.group == named.second) && (reservation.def == factoryDef)
					&& !reservation.claimed && !reservation.consumed) {
				return reservation.id;
			}
		}
	}
	CCircuitDef* nanoDef = circuit->GetCircuitDefSafe(layoutNanoDefId);
	if (nanoDef == nullptr) {
		return -1;
	}
	const base_layout::Footprint factoryFp{factoryDef->GetDef()->GetXSize() / 2, factoryDef->GetDef()->GetZSize() / 2};
	const base_layout::Footprint nanoFp{nanoDef->GetDef()->GetXSize() / 2, nanoDef->GetDef()->GetZSize() / 2};
	const int width = base_layout::Across(factoryFp, factoryLineFacing);
	const int depth = base_layout::Along(factoryFp, factoryLineFacing);
	const base_layout::FactoryTier tier = (width >= 9) ? base_layout::FactoryTier::T2 : base_layout::FactoryTier::T1;
	const bool leftFirst = (-factoryLineLeft2) <= factoryLineRight2;
	for (int step = 0; step <= 8; ++step) {
		for (int pass = 0; pass < 2; ++pass) {
			const bool left = (pass == 0) ? leftFirst : !leftFirst;
			const int gap2 = 2 * (base_layout::FACTORY_EXIT_MARGIN * 2 + step * 2);
			const int side2 = left
					? factoryLineLeft2 - gap2 - width
					: factoryLineRight2 + gap2 + width;
			const base_layout::Point centre = base_layout::Offset(factoryRearCentre, factoryLineFacing, depth, side2);
			const base_layout::FactoryCluster cluster = base_layout::MakeFactoryCluster(
					centre, factoryLineFacing, factoryFp, nanoFp, tier);
			const std::string name = "tech.factory.auto." + std::to_string(nextFactoryCluster);
			int reservation = -1;
			if (!ReserveFactoryCluster(name, cluster, factoryDef, nanoDef, reservation)) {
				continue;
			}
			if (left) {
				factoryLineLeft2 = side2 - width;
			} else {
				factoryLineRight2 = side2 + width;
			}
			++nextFactoryCluster;
			return reservation;
		}
	}
	circuit->LOG("RESERVE: no atomic factory cluster fits for %s; required factory task will abort",
			factoryDef->GetDef()->GetName());
	return -1;
}

int CTerrainManager::ReserveNanoBlock(CCircuitUnit* factory, CCircuitDef* nanoDef, int cols, int rows, int gap)
{
	if ((factory == nullptr) || (nanoDef == nullptr)) {
		return 0;
	}
	CCircuitDef* facDef = factory->GetCircuitDef();
	const int facing = factory->GetUnit()->GetBuildingFacing();
	const AIFloat3 pos = factory->GetPos(circuit->GetLastFrame()) + facDef->GetMidPosOffset(facing);
	return ReserveNanoBlockAt(nanoDef, facDef, pos, facing, cols, rows, gap);
}

void CTerrainManager::ReleaseReservation(int id)
{
    layoutInts.erase("strict.slot." + std::to_string(id));
	auto it = reservations.find(id);
	if (it == reservations.end()) {
		return;
	}
	SReservation& r = it->second;
	// FRONT mini eco pad (headless 12-02): its blueprint slots disappeared mid-game; name every release
	if (r.group > 0 && layoutInts.count("pad.group." + std::to_string(r.group)) > 0) {
		circuit->LOG("[Layout][Pad] slot %i %s released (group %i consumed=%i claimed=%i unit=%i serveFails=%i)", id,
			r.def->GetDef()->GetName(), r.group, r.consumed ? 1 : 0, r.claimed ? 1 : 0, r.unitId, r.serveFails);
	}
	if (!r.consumed) {
		int2 c1, c2;
		if (ReservationCells(r.def, r.pos, r.facing, c1, c2)) {
			UnmarkSlot(c1, c2);
		}
	}
	circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::SLOT, it->first);
	localReservations.EraseSlot(it->first);
	EraseReservation(it->first);
}

void CTerrainManager::ReleaseGroup(int group)
{
	if (group == 0) {
		return;
	}
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		if (kv.second.group == group) {
			ids.push_back(kv.first);
		}
	}
	for (int id : ids) {
		ReleaseReservation(id);
	}
}

bool CTerrainManager::IsReserved(const AIFloat3& pos) const
{
	const int x = int(pos.x + 0.5f) / (SQUARE_SIZE * 2);
	const int z = int(pos.z + 0.5f) / (SQUARE_SIZE * 2);
	return blockingMap.IsInBounds(x, z) && blockingMap.IsReserved(x, z);
}

int CTerrainManager::GetReservationCount(CCircuitDef* cdef) const
{
	int count = 0;
	for (const auto& kv : reservations) {
		if (!kv.second.consumed && (kv.second.def == cdef)) {
			++count;
		}
	}
	return count;
}

void CTerrainManager::RestoreReservation(int id)
{
    // Restore is also used by a live task retrying its pinned footprint.
    // Temporary ownership ends on UnclaimReservation, never on retry restore.
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	auto it = reservations.find(id);
	if (it == reservations.end()) {
		return;
	}
	SReservation& r = it->second;
	if (!r.consumed && !(circuit->GetEconomyManager()->IsMetalMap() && r.def->GetExtractsM() > 0)) {
		return;
	}
	int2 c1, c2;
	if (ReservationCells(r.def, r.pos, r.facing, c1, c2) && IsSlotFree(c1, c2, r.zone, id)) {
		MarkReservation(c1, c2, true);
		r.consumed = false;
		r.unitId = 0;
		r.claimed = false;
        ShareSlot(r.id);
		circuit->LOG("RESERVE: restored %s at (%.0f, %.0f) (id %i)", r.def->GetDef()->GetName(), r.pos.x, r.pos.z, id);
	} else {
		circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::SLOT, it->first);
		localReservations.EraseSlot(it->first);
		EraseReservation(it->first);  // something took the ground meanwhile
	}
}

void CTerrainManager::FinishReservation(int id, int unitId)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	auto it = reservations.find(id);
	if (it == reservations.end()) {
		return;
	}
	if ((it->second.zone == 0) || (unitId == 0)) {
		circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::SLOT, it->first);
		localReservations.EraseSlot(it->first);
		EraseReservation(it->first);  // a plain reservation is met and forgotten
		return;
	}
	it->second.claimed = false;
	it->second.unitId = unitId;  // a zone slot remembers its structure (restore or forget when it goes)
    ShareSlot(id);
    ClearLostReservation(id);
}

bool CTerrainManager::CanNavalRoute(CCircuitDef* cdef, const AIFloat3& from, const AIFloat3& to)
{
	if (cdef == nullptr || !geom::is_in_map(from) || !geom::is_in_map(to)) return false;
	auto* mt = GetMobileTypeById(cdef->GetMobileId());
	if (mt == nullptr) return false;
	// Strict membership: GetCurrentMapArea deliberately snaps impossible spawns,
	// which is inappropriate evidence for a new production berth.
	// is_in_map admits the far map edge, whose sector index can lie past the
	// table (Shore to Shore crashed here from SeaLayout::Search); bound both.
	const int iFrom = GetSectorIndex(from), iTo = GetSectorIndex(to);
	const int sectors = static_cast<int>(mt->sector.size());
	if (iFrom < 0 || iFrom >= sectors || iTo < 0 || iTo >= sectors) return false;
	const auto* a = mt->sector[iFrom].area;
	return a != nullptr && a == mt->sector[iTo].area;
}

bool CTerrainManager::PlanNavalBerth(const std::string& key, CCircuitDef* cdef,
        const AIFloat3& pos, int facing, float length, float margin)
{
	return PlanNavalBerthEx(key, cdef, pos, facing, length, margin, -1.f, 0.f);
}

bool CTerrainManager::PlanNavalBerthLane(const std::string& key, CCircuitDef* cdef,
        const AIFloat3& pos, int facing, float length, float clearance, float escape)
{
	if ((clearance < 0.f) || (clearance > 256.f) || (escape < 0.f) || (escape > 2400.f)) return false;
	return PlanNavalBerthEx(key, cdef, pos, facing, length, 0.f, clearance, escape);
}

bool CTerrainManager::PlanNavalBerthEx(const std::string& key, CCircuitDef* cdef,
        const AIFloat3& pos, int facing, float length, float margin, float clearance, float escape)
{
	if (!layoutEnabled || cdef == nullptr || facing < 0 || facing > 3 || length <= 0.f
	    || length > 2048.f || margin < 0.f || margin > 256.f
	    || !CanReserveBuilding(cdef, pos, facing)) return false;
	const AIFloat3 p = Pos2BuildPos(cdef, pos, facing);
	const float halfDepth = cdef->GetDef()->GetZSize() * SQUARE_SIZE * .5f;
	const AIFloat3 forward(facing == 1 ? 1.f : facing == 3 ? -1.f : 0.f, 0.f,
	                      facing == 0 ? 1.f : facing == 2 ? -1.f : 0.f);
	bool hasShip = false;
	float hullHalf = 0.f, draft = 0.f;
	CCircuitDef* biggest = nullptr;
	for (const auto id : cdef->GetBuildOptions()) {
		auto* product = circuit->GetCircuitDef(id);
		if (product == nullptr || !product->IsMobile() || product->GetDef()->IsAbleToFly()) continue;
		std::unique_ptr<MoveData> move(product->GetDef()->GetMoveData());
		if (!move || move->GetSpeedModClass() != MoveDef::Ship) continue;
		hasShip = true;
		const float half = float(std::max(move->GetXSize(), move->GetZSize())) * SQUARE_SIZE * .5f;
		if ((biggest == nullptr) || (half > hullHalf)) biggest = product;
		hullHalf = std::max(hullHalf, half);
		draft = std::max(draft, move->GetDepth());
		if (!CanNavalRoute(product, p, p + forward * (halfDepth + length))) return false;
	}
	// Legacy berth: the yard's width plus margin. Lane berth (owner 2026-12-15,
	// narrow sea spawns): the biggest hull this yard builds plus `clearance`
	// each side, e.g. a flagship's 136-elmo move footprint + 12 = 160 wide.
	const bool lane = clearance >= 0.f;
	const float halfWidth = lane ? hullHalf + clearance
	    : cdef->GetDef()->GetXSize() * SQUARE_SIZE * .5f + margin;
	if (!hasShip || hullHalf > halfWidth) return false;
	const auto elevation = [this](float x, float z) {
		return geom::is_in_map(AIFloat3(x,0.f,z)) ? areaData->GetElevationAt(x,z)
		    : std::numeric_limits<float>::quiet_NaN();
	};
	if (!naval::Corridor(p.x,p.z,facing,halfDepth+length,hullHalf,draft,elevation)) return false;
	int2 low, high;
	if (lane) {
		if (!RectCells(p + forward * (halfDepth + length * .5f), facing, halfWidth, length * .5f, low, high)
		    || !IsLaneCellsClear(low, high)) return false;
	} else if (!IsExitClear(cdef,p,facing,length,margin)
	    || !ExitLaneCells(cdef,p,facing,length,margin,low,high)) return false;
	if (IsAllyLayoutRectBlocked(low,high)) return false;
	const int slot = ReservePersistentBuilding(cdef,p,facing);
	if (slot < 0) return false;
	const int exit = ReserveZone(p + forward * (halfDepth + length*.5f), facing, halfWidth, length*.5f, true);
	if (exit <= 0) { ReleasePersistentBuilding(slot); return false; }
	// The flagship must still leave the base with the yard standing: terrain
	// lets it out, so the yard's own footprint or an earlier reservation must
	// not wall the escape. A pocket the hull cannot leave at all is refused.
	if (lane && (escape > 0.f) && (biggest != nullptr)) {
		const AIFloat3 mouth = p + forward * (halfDepth + length);
		if (!NavalEscape(biggest, mouth, p, escape, true)) {
			ReleaseZone(exit); ReleasePersistentBuilding(slot);
			return false;
		}
	}
	circuit->LOG("[SEA][EscapeRoute] berth %s planned lane=%i escape=%.0f hull=%s", key.c_str(), int(lane), escape,
		(biggest != nullptr) ? biggest->GetDef()->GetName() : "-");
	SetLayoutInt(key+".slot",slot);
	SetLayoutInt(key+".exit",exit);
	SetLayoutInt(key+".facing",facing);
	SetLayoutInt(key+".x",int(p.x)); SetLayoutInt(key+".z",int(p.z));
	return true;
}

bool CTerrainManager::IsAreaVisible(const AIFloat3& pos, float radius) const
{
	return circuit->GetMapManager()->IsAreaInLOS(pos,radius);
}

int CTerrainManager::PlanNavalSupport(const std::string& key, CCircuitDef* nano, CCircuitDef* factory,
        const AIFloat3& pos, int facing, int maximum, int minimum, float margin)
{
	SSlowCall slow("PlanNavalSupport", circuit);
	if (!layoutEnabled || nano==nullptr || factory==nullptr || facing<0 || facing>3
	    || minimum<1 || maximum<minimum || maximum>128 || margin<0 || margin>256) return 0;
	const float reach=nano->GetBuildDistance();
	const auto sites=naval::SupportSites(nano->GetDef()->GetXSize()*SQUARE_SIZE,
	    nano->GetDef()->GetZSize()*SQUARE_SIZE, factory->GetDef()->GetXSize()*SQUARE_SIZE,
	    factory->GetDef()->GetZSize()*SQUARE_SIZE,reach,margin);
	const AIFloat3 forward(facing==1 ? 1.f : facing==3 ? -1.f : 0.f,0.f,facing==0 ? 1.f : facing==2 ? -1.f : 0.f);
	const AIFloat3 across(forward.z,0.f,-forward.x);
	std::vector<int> slots; slots.reserve(maximum);
	// Native private footprint reservations consult the existing allied index.
	// A single owner-thread call reserves the usable cluster before any ally or
	// economy callback can interleave. Partial terrain fits are intentional;
	// an unsuccessful minimum is rolled back, never left as an orphan bank.
	for (const auto& site: sites) {
		const auto p=Pos2BuildPos(nano,pos+across*site.across+forward*site.along,facing);
		if (p.SqDistance2D(pos)>reach*reach) continue;
		const int id=ReservePersistentBuilding(nano,p,facing);
		if (id>=0) slots.push_back(id);
		if (int(slots.size())>=maximum) break;
	}
	if (int(slots.size())<minimum) { for (int id:slots) ReleasePersistentBuilding(id); return 0; }
	for (size_t i=0;i<slots.size();++i) SetLayoutInt(key+".slot."+std::to_string(i),slots[i]);
	return int(slots.size());
}

int CTerrainManager::ReservePackedBuilding(CCircuitDef* cdef, const AIFloat3& position, int facing)
{
	if (!layoutEnabled || cdef == nullptr || cdef->GetDef() == nullptr || facing < 0 || facing > 3) return -1;
	const auto mask = blockInfos.find(cdef->GetId());
	if (mask == blockInfos.end()) return ReservePersistentBuilding(cdef, position, facing);
	const auto pos = Pos2BuildPos(cdef, position, facing);
	int2 low, high;
	if (!ReservationCells(cdef, pos, facing, low, high) || !CanBeBuiltAt(cdef, pos)) return -1;
	const layout_rank::CellRect footprint{low.x, low.y, high.x, high.y};
	if (IsAllyLayoutRectBlocked(low, high) || localReservations.OverlapsZone({low.x,low.y,high.x,high.y})
		|| localReservations.OverlapsSlot({low.x,low.y,high.x,high.y}, -1)
		|| layout_rank::OverlapsAny(footprint, FactoryExitLanes())) return -1;
	// Explicit script opt-in honours the JSON spacing mask, as ordinary build
	// search does. Ignore only permitted soft yards: real structure cells,
	// resources, allied plans and factory exits remain hard exclusions. The
	// soft-yard check visits only footprint cells; exit/index checks above keep
	// their existing cost. No additional building census is needed.
	const auto blocking = static_cast<SBlockingMap::SM>(~mask->second->GetIgnoreMask());
	for (int z=low.y; z<high.y; ++z) for (int x=low.x; x<high.x; ++x)
		if (blockingMap.IsResourceSite(x,z) || blockingMap.IsBlocked(x,z,blocking)) return -1;
	if (!IsEngineBuildable(cdef,pos,facing)) return -1;
	auto* definition=cdef->GetDef();
	const int zone=ReserveZoneMasked(pos,facing,float(definition->GetXSize()/2)*SQUARE_SIZE,
		float(definition->GetZSize()/2)*SQUARE_SIZE,false,blocking);
	if (zone<=0) return -1;
	const int slot=ReserveBuildingEx(cdef,pos,facing,0,0,true,false,false,zone,true);
	if (slot<0) ReleaseZone(zone);
	return slot;
}

int CTerrainManager::ReservePersistentBuilding(CCircuitDef* cdef, const AIFloat3& pos, int facing)
{
	if (!CanReserveBuilding(cdef, pos, facing)) return -1;
	const AIFloat3 snapped = Pos2BuildPos(cdef, pos, facing);
	auto* def = cdef->GetDef();
	// ReserveZone rotates local across/along dimensions itself.
	const float halfAcross = float(def->GetXSize() / 2) * SQUARE_SIZE;
	const float halfAlong = float(def->GetZSize() / 2) * SQUARE_SIZE;
	const int zone = ReserveZone(snapped, facing, halfAcross, halfAlong, false);
	if (zone <= 0) return -1;
	const int id = ReserveBuildingEx(cdef, snapped, facing, 0, 0, true, false, false, zone, true);
	if (id < 0) ReleaseZone(zone);
	return id;
}

void CTerrainManager::ReleasePersistentBuilding(int id)
{
	const auto it = reservations.find(id);
	if (it == reservations.end()) return;
	const int zone = it->second.zone;
	ReleaseReservation(id);
	if (zone > 0) ReleaseZone(zone);
}

int CTerrainManager::GetReservationState(int id) const
{
	const auto it = reservations.find(id);
	if (it == reservations.end()) return -1;
	const SReservation& slot = it->second;
	if (slot.unitId != 0) {
		const CCircuitUnit* unit = circuit->GetTeamUnit(slot.unitId);
		if (unit != nullptr) return unit->GetUnit()->IsBeingBuilt() ? 2 : 3;
	}
	if (slot.serveFails >= kDeadSlotFails) return 4;
	return slot.consumed ? 2 : slot.claimed ? 1 : 0;
}

bool CTerrainManager::ClaimReservation(int id)
{
	auto it = reservations.find(id);
	if ((it == reservations.end()) || it->second.claimed || it->second.consumed) {
		return false;
	}
    const auto& slot = it->second;
    if (!StrictReservationAllowed(id) || !CanActivateZone(slot.zone) || IsAllyLayoutBlocked(slot.def, slot.pos, slot.facing)) return false;
	it->second.claimed = true;
    ShareSlot(id);
	return true;
}

void CTerrainManager::UnclaimReservation(int id)
{
    // A direct task owns this new footprint, unlike a persistent layout slot.
    // Cancel/replacement returns it completely; saved named state preserves
    // the distinction across load without changing the reservation wire format.
    if (GetLayoutInt("native.transient." + std::to_string(id), 0)) {
        ReleaseReservation(id);
        return;
    }
	auto it = reservations.find(id);
	if ((it != reservations.end()) && !it->second.consumed) {
		it->second.claimed = false;
        ShareSlot(id);
	}
}

void CTerrainManager::ExpireReservations()
{
	const int frame = circuit->GetLastFrame();
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		if ((kv.second.untilFrame > 0) && (frame > kv.second.untilFrame)) {
			ids.push_back(kv.first);
		}
	}
	for (int id : ids) {
		ReleaseReservation(id);
	}
}

bool CTerrainManager::FindReservedSite(CCircuitDef* cdef, const AIFloat3& pos, TerrainPredicate& predicate,
		AIFloat3& outPos, int& outFacing, int& outId, int facingFilter)
{
	const int pinned = pinnedReservation;
	const bool required = pinnedReservationRequired;
	pinnedReservation = -1;
	pinnedReservationRequired = false;
	if (!layoutEnabled && !(required && (pinned >= 0))) {
		return false;
	}
	ExpireReservations();
	// Reservations whose ground is no longer ours to serve: something was built
	// on it by a teammate, or it was reserved off the current map state.
	std::vector<int> dead;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if (r.consumed || (r.def != cdef)) {
			continue;
		}
		int2 c1, c2;
		bool held = ReservationCells(cdef, r.pos, r.facing, c1, c2);
		if (held && (r.zone > 0)) {
			const bool free = IsSlotFree(c1, c2, r.zone, r.id);  // zone marks stay; a structure on the cells is what takes it
			if (free) {
				continue;
			}
			// D-099: a ring site stands (partly) outside its zone; those cells carry
			// only this reservation's own mark, so it is held as a zone-less one is
			// (played: 542 reserve-drop cycles at one ring site, "ground taken")
			auto zit = zones.find(r.zone);
			const bool inZone = (zit == zones.end()) || layout_rank::Inside(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y},
					layout_rank::CellRect{zit->second.c1.x, zit->second.c1.y, zit->second.c2.x, zit->second.c2.y});
			held = !inZone;
		}
		for (int z = c1.y; held && (z < c2.y); ++z) {
			for (int x = c1.x; x < c2.x; ++x) {
				if (!blockingMap.IsReserved(x, z)) {
					held = false;
					break;
				}
			}
		}
		if (!held) {
			dead.push_back(r.id);
			if (r.group > 0 && layoutInts.count("pad.group." + std::to_string(r.group)) > 0) {
				int2 a, b;
				const bool cells = ReservationCells(cdef, r.pos, r.facing, a, b);
				circuit->LOG("[Layout][Pad] dead slot %i %s at (%.0f,%.0f): corridor=%i ally=%i free=%i",
					r.id, cdef->GetDef()->GetName(), r.pos.x, r.pos.z, cells && FactoryCorridorBlocked(a, b) ? 1 : 0,
					cells && IsAllyLayoutRectBlocked(a, b) ? 1 : 0, cells && IsSlotFreeIndexed(a, b, r.zone, r.id) ? 1 : 0);
			}
		}
	}
	for (int id : dead) {
		circuit->LOG("RESERVE: dropped %s reservation %i: ground taken", cdef->GetDef()->GetName(), id);
		ReleaseReservation(id);
	}

	CMap* map = circuit->GetMap();
	float maxSq = (reservationMatchRadius > 0.f) ? SQUARE(reservationMatchRadius) : std::numeric_limits<float>::max();
	// A construction turret is only worth its slot if it reaches what it was
	// asked to assist: the anchor of a nano task is the factory it is for.
	// Serving a nano for the air plant a block slot behind the bot labs put
	// it out of range of both. The slack covers the task's position shake.
	// D-459: construction turrets only. A factory is an immobile builder too
	// (BAR leaves its builddistance at the engine default), and this clamp
	// refused every factory slot more than ~256 elmos from the asking
	// position, sending the T2 lab out of its district.
	const bool isFactory = circuit->GetFactoryManager()->GetFactoryDef(cdef) != nullptr;
	if (!cdef->IsMobile() && !isFactory && (cdef->GetBuildDistance() > 0.f)) {
		const float reach = cdef->GetBuildDistance() + SQUARE_SIZE * 16;
		maxSq = std::min(maxSq, SQUARE(reach));
	}
	SReservation* best = nullptr;
	if (pinned >= 0) {
		// An exact layout task: this slot or nothing. The caller aborts a
		// required-pin failure instead of silently falling through to the spiral.
		auto it = reservations.find(pinned);
		const char* why = (it == reservations.end()) ? "gone"
			: it->second.consumed ? "consumed"
			: (it->second.def != cdef) ? "another def"
			: (it->second.serveFails >= kDeadSlotFails) ? "dead"
			: !map->IsPossibleToBuildAt(cdef->GetDef(), it->second.pos, it->second.facing) ? "the engine refuses the ground"
			: (!StrictReservationAllowed(pinned) || !CanActivateZone(it->second.zone) || IsAllyLayoutBlocked(cdef, it->second.pos, it->second.facing)) ? "allied reservation"
			: !predicate(it->second.pos) ? "out of the builder's reach"
			: !EnsureFactoryCorridor(cdef, it->second.pos, it->second.facing) ? "no connected factory corridor"
			: nullptr;
		if (why != nullptr) {
			// D-108 (played: one held advanced-fusion slot the engine refused was
			// offered again after every abort, and no advanced fusion went up for
			// the last nine minutes): a slot refused kDeadSlotFails times is dead;
			// its ground stays held so it is not packed again, and it is not offered
			if ((it != reservations.end()) && (std::string(why) == "the engine refuses the ground")
				&& (++it->second.serveFails == kDeadSlotFails))
			{
				circuit->LOG("RESERVE: slot %i for %s at (%.0f, %.0f) is dead after %i refusals: its ground stays held, the set moves on",
						pinned, cdef->GetDef()->GetName(), it->second.pos.x, it->second.pos.z, kDeadSlotFails);
			}
			circuit->LOG("RESERVE: pinned slot %i for %s cannot be served: %s", pinned, cdef->GetDef()->GetName(), why);
			return false;
		}
		best = &it->second;
	}
	if (pinned < 0) {
		// C2 (D-452, D-459): candidates in distance order, id breaking ties
		// exactly as the old strict "<" over id-ordered slots did. The first
		// candidate that admits its corridor is the nearest valid slot, so
		// bounded corridor probes go to the nearest candidates rather than to
		// whichever slot was reserved first. O(R log R) over this def's slots.
		// No walking test here: the opening site was walk-tested when FRONT
		// planned it, and a later factory (the T2 lab) keeps its district slot
		// whoever asks; builder assignment already ranks by path cost.
		reservedCandidates.clear();
		// D-459: why a factory's free slots were all refused, logged once per
		// failed factory search (rare; no cost for other structures).
		int open = 0, unarmed = 0, otherFacing = 0, allied = 0, engine = 0, reach = 0, range = 0;
		for (auto& kv : reservations) {
			SReservation& r = kv.second;
			if (r.consumed || r.claimed || (r.def != cdef)) {
				continue;
			}
			++open;
			if (!r.armed) { ++unarmed; continue; }
			if (!layout_rank::MatchesFacingPass(r.facing, facingFilter)) { ++otherFacing; continue; }
			// The engine's own test: a wreck or a standing structure keeps the slot
			// unserved for now (a mobile unit on it does not - that is OCCUPIED, not
			// BLOCKED, and it will move). The builder must be able to reach it.
			if (!StrictReservationAllowed(r.id) || !CanActivateZone(r.zone) || IsAllyLayoutBlocked(cdef, r.pos, r.facing)) { ++allied; continue; }
			if (!map->IsPossibleToBuildAt(cdef->GetDef(), r.pos, r.facing)) { ++engine; continue; }
			if (!predicate(r.pos)) { ++reach; continue; }
			const float sq = pos.SqDistance2D(r.pos);
			const float limit = r.anyReach ? std::numeric_limits<float>::max() : maxSq;
			if (sq < limit) {
				reservedCandidates.emplace_back(sq, &r);
			} else {
				++range;
			}
		}
		const int candidates = static_cast<int>(reservedCandidates.size());
		const auto nearer = [](const auto& a, const auto& b) {
			return (a.first != b.first) ? (a.first < b.first) : (a.second->id < b.second->id);
		};
		if (isFactory && factoryCorridors.IsEnabled()) {
			std::sort(reservedCandidates.begin(), reservedCandidates.end(), nearer);
		} else if (!reservedCandidates.empty()) {
			// Only a factory can be refused by its corridor; anything else takes
			// the nearest candidate: O(R), as before D-452.
			std::iter_swap(reservedCandidates.begin(), std::min_element(reservedCandidates.begin(), reservedCandidates.end(), nearer));
			reservedCandidates.resize(1);
		}
		for (const auto& candidate : reservedCandidates) {
			SReservation* r = candidate.second;
			if (!EnsureFactoryCorridor(cdef, r->pos, r->facing)) {
				continue;
			}
			best = r;
			break;
		}
		reservedCandidates.clear();
		if ((best == nullptr) && (open > 0) && isFactory) {
			circuit->LOG("RESERVE: no %s slot served: %i open, %i unarmed, %i other facing, %i allied, %i engine, %i reach, %i range, %i no corridor",
					cdef->GetDef()->GetName(), open, unarmed, otherFacing, allied, engine, reach, range, candidates);
		}
	}
	if (best == nullptr) {
		if (required) {
			circuit->LOG("RESERVE: required slot for %s cannot be served", cdef->GetDef()->GetName());
		}
		return false;
	}
	int2 c1, c2;
	if (ReservationCells(cdef, best->pos, best->facing, c1, c2)) {
		UnmarkSlot(c1, c2);
	}
	best->consumed = true;
	best->claimed = true;
    ShareSlot(best->id);
	outPos = best->pos;
	outFacing = best->facing;
	outId = best->id;
	circuit->LOG("RESERVE: served %s at (%.0f, %.0f) facing %i (id %i, %i of this def still held)",
			cdef->GetDef()->GetName(), outPos.x, outPos.z, outFacing, outId, GetReservationCount(cdef));
	return true;
}

/*
 * Layout: zones, corridors, bands (D-053)
 */

bool CTerrainManager::RectCells(const AIFloat3& centre, int facing, float halfAcross, float halfAlong, int2& c1, int2& c2) const
{
	const float hx = ((facing & 1) == 0) ? halfAcross : halfAlong;
	const float hz = ((facing & 1) == 0) ? halfAlong : halfAcross;
	const float cell = SQUARE_SIZE * 2;
	c1.x = int(std::floor((centre.x - hx) / cell));
	c1.y = int(std::floor((centre.z - hz) / cell));
	c2.x = int(std::ceil((centre.x + hx) / cell));
	c2.y = int(std::ceil((centre.z + hz) / cell));
	c1.x = std::max(0, c1.x); c1.y = std::max(0, c1.y);
	c2.x = std::min(blockingMap.columns, c2.x); c2.y = std::min(blockingMap.rows, c2.y);
	return (c2.x > c1.x) && (c2.y > c1.y);
}

int CTerrainManager::ZoneAt(int x, int z) const
{
	if (zoneMap.empty() || !blockingMap.IsInBounds(x, z)) {
		return 0;
	}
	return zoneMap[z * blockingMap.columns + x];
}

bool CTerrainManager::IsSlotFree(const int2& c1, const int2& c2, int zone, int ignoreId) const
{
	if (FactoryCorridorBlocked(c1,c2)) return false;
    const bool result = IsSlotFreeIndexed(c1, c2, zone, ignoreId);
    // D-199: opt-in differential runtime oracle; never changes the answer.
    static const bool verify = std::getenv("CIRCUIT_VERIFY_LOCAL_LAYOUT") != nullptr;
    if (verify) {
        ++localOracleQueries;
        if (result != IsSlotFreeLegacy(c1, c2, zone, ignoreId)) {
            ++localOracleMismatches;
            circuit->LOG("[INVARIANT] INV-144: local occupancy differs from legacy scan team=%i zone=%i ignore=%i rect=%i,%i,%i,%i",
                circuit->GetTeamId(), zone, ignoreId, c1.x, c1.y, c2.x, c2.y);
        }
        if (localOracleQueries == 1 || localOracleQueries % 100000 == 0)
            circuit->LOG("[LocalOracle] team=%i frame=%i queries=%llu mismatches=%llu cell_bytes=%llu",
                circuit->GetTeamId(), circuit->GetLastFrame(),
                static_cast<unsigned long long>(localOracleQueries), static_cast<unsigned long long>(localOracleMismatches),
                static_cast<unsigned long long>(localReservations.CellStorageBytes()));
    }
    return result;
}

bool CTerrainManager::IsSlotFreeIndexed(const int2& c1, const int2& c2, int zone, int ignoreId) const
{
	if (IsAllyLayoutRectBlocked(c1, c2)) return false;
	// Fresh unscoped reservations cannot fill holes inside a planned rectangle
	// (for example after a wreck or old structure disappears). Zone packing and
	// restoring an existing exact slot retain their explicit authority.
	if (zone == 0 && ignoreId < 0 && localReservations.OverlapsZone({c1.x, c1.y, c2.x, c2.y})) return false;
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (!blockingMap.IsInBounds(x, z)) {
				return false;
			}
			// A zone only grants permission to overlap its reservation marks and
			// building yards, never an unoccupied resource node (including load).
			if (blockingMap.IsResourceSite(x, z)) return false;
			if (!blockingMap.IsBlocked(x, z, all)) {
				continue;
			}
			// Inside its own zone a slot may stand on the zone's marks and in the
			// yards of the zone's other structures (converters are stacked, the
			// spine sits in the fusions' circle); a structure's own cells refuse.
			// Exact slots can refill reclaimed holes that never had zone underlay.
			// O(1) per cell; other slots, resources and engine buildability still
			// validate independently. See reservation_claim_test.cpp.
			if (blockingMap.IsReserved(x, z)
					&& reservation::AllowsReservedCell(zone, ZoneAt(x, z), ignoreId >= 0)) {
				continue;
			}
			return false;
		}
	}
	if (zone > 0 && localReservations.OverlapsSlot({c1.x, c1.y, c2.x, c2.y}, ignoreId)) return false;
	return true;
}

bool CTerrainManager::IsSlotFreeLegacy(const int2& c1, const int2& c2, int zone, int ignoreId) const
{
	if (IsAllyLayoutRectBlocked(c1, c2)) return false;
	// Fresh unscoped reservations cannot fill holes inside a planned rectangle
	// (for example after a wreck or old structure disappears). Zone packing and
	// restoring an existing exact slot retain their explicit authority.
	if (zone == 0 && ignoreId < 0) {
		for (const auto& entry : zones) {
			const SZone& z = entry.second;
			if (c1.x < z.c2.x && z.c1.x < c2.x && c1.y < z.c2.y && z.c1.y < c2.y) return false;
		}
	}
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (!blockingMap.IsInBounds(x, z)) {
				return false;
			}
			if (blockingMap.IsResourceSite(x, z)) return false;
			if (!blockingMap.IsBlocked(x, z, all)) {
				continue;
			}
			// Inside its own zone a slot may stand on the zone's marks and in the
			// yards of the zone's other structures (converters are stacked, the
			// spine sits in the fusions' circle); a structure's own cells refuse.
			if (blockingMap.IsReserved(x, z)
					&& reservation::AllowsReservedCell(zone, ZoneAt(x, z), ignoreId >= 0)) {
				continue;
			}
			return false;
		}
	}
	if (zone > 0) {
		for (const auto& kv : reservations) {
			const SReservation& r = kv.second;
			if ((r.id == ignoreId) || r.consumed) {
				continue;
			}
			int2 r1, r2;
			if (!ReservationCells(r.def, r.pos, r.facing, r1, r2)) {
				continue;
			}
			if ((r1.x < c2.x) && (c1.x < r2.x) && (r1.y < c2.y) && (c1.y < r2.y)) {
				return false;  // another unserved slot holds these cells
			}
		}
	}
	return true;
}

void CTerrainManager::UnmarkSlot(const int2& c1, const int2& c2)
{
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (blockingMap.IsReserved(x, z) && (ZoneAt(x, z) == 0)) {
				blockingMap.DelStruct(x, z, SBlockingMap::StructType::RESERVED, all);
			}
		}
	}
}

int CTerrainManager::FindSlotAt(CCircuitDef* cdef, const AIFloat3& pos) const
{
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.def == cdef) && (r.pos.SqDistance2D(pos) < SQUARE(SQUARE_SIZE))) {
			return r.id;
		}
	}
	return -1;
}

void CTerrainManager::RemarkZoneCells(int2 c1, int2 c2)
{
	blockingMap.Bound(c1, c2);
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if ((ZoneAt(x, z) != 0) && !blockingMap.IsStruct(x, z)) {
				blockingMap.ReStruct(x, z, SBlockingMap::StructType::RESERVED, all);  // the zone's own count still stands
			}
		}
	}
}

void CTerrainManager::MarkSlotRecycled(CCircuitDef* cdef, const AIFloat3& pos)
{
	if (!layoutEnabled || (cdef == nullptr)) {
		return;
	}
	int best = -1;
	float bestSq = SQUARE(SQUARE_SIZE * 4);
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.def != cdef) || !r.consumed) {
			continue;
		}
		const float sq = r.pos.SqDistance2D(pos);
		if (sq <= bestSq) {
			bestSq = sq;
			best = r.id;
		}
	}
	if ((best >= 0) && recycledSlots.insert(best).second) {
		circuit->LOG("RESERVE: %s at (%.0f, %.0f) is being reclaimed: its slot will be freed (id %i)",
				cdef->GetDef()->GetName(), pos.x, pos.z, best);
	}
}

int CTerrainManager::EdgeGapToGroup(CCircuitDef* cdef, const AIFloat3& pos, int facing, int group) const
{
	if (cdef == nullptr) {
		return -1;
	}
	int2 c1, c2;
	if (!ReservationCells(cdef, pos, facing, c1, c2)) {
		// D-104: a standing unit's position need not be grid-aligned: its footprint from its size
		UnitDef* ud = cdef->GetDef();
		const float cell = SQUARE_SIZE * 2;
		const float hx = (((facing & 1) == 0) ? ud->GetXSize() : ud->GetZSize()) * SQUARE_SIZE * 0.5f;
		const float hz = (((facing & 1) == 0) ? ud->GetZSize() : ud->GetXSize()) * SQUARE_SIZE * 0.5f;
		c1 = int2(int(std::floor((pos.x - hx) / cell)), int(std::floor((pos.z - hz) / cell)));
		c2 = int2(int(std::ceil((pos.x + hx) / cell)), int(std::ceil((pos.z + hz) / cell)));
	}
	std::vector<layout_rank::CellRect> turrets;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		int2 r1, r2;
		if ((r.group == group) && (r.def != nullptr) && ReservationCells(r.def, r.pos, r.facing, r1, r2)) {
			turrets.push_back(layout_rank::CellRect{r1.x, r1.y, r2.x, r2.y});
		}
	}
	return turrets.empty() ? -1 : layout_rank::NearestEdgeGap(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y}, turrets);
}

bool CTerrainManager::PickFlushSite(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const AIFloat3& anchor, bool needExit,
		AIFloat3& outPos, int& outGap, AIFloat3& outTouch, int* outServedGap, bool ring, int maximumGapCells)
{
	if (cdef == nullptr) {
		return false;
	}
	// D-104: factories scan the ring round the zone (the block's open front side,
	// the factory line, lies there); economy sets stay in the zone, so the front
	// is left to the factories (played: the sets took it, the rebuilt lab found
	// no ground against a built turret)
	const auto cands = PackCandidates(zone, cdef, nanoGroup, facing, anchor, 0.f, 0.f, ring);
	if (cands.empty()) {
		return false;
	}
	struct STurret { layout_rank::CellRect rect; AIFloat3 pos; };
	std::vector<STurret> turrets;
	std::vector<layout_rank::CellRect> turretRects, servedRects;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		int2 r1, r2;
		if ((r.group == nanoGroup) && (r.def != nullptr) && ReservationCells(r.def, r.pos, r.facing, r1, r2)) {
			turrets.push_back(STurret{layout_rank::CellRect{r1.x, r1.y, r2.x, r2.y}, r.pos});
			turretRects.push_back(turrets.back().rect);
			if (r.consumed) {
				servedRects.push_back(turrets.back().rect);  // a turret built or going up
			}
		}
	}
	if (turrets.empty()) {
		return false;
	}
	// flush first (gap 0 to a turret slot), then the packer's own order (served
	// turrets first, nearest the anchor): a stable sort keeps it among equals
	// D-104: touching a turret that stands (or is going up) first, then touching a
	// planned one (played: a rebuilt advanced lab flush against a planned slot,
	// its nearest built turret 258 elmos away)
	struct SRanked { const SPackCandidate* c; int gap; int servedGap; };
	std::vector<SRanked> ranked;
	ranked.reserve(cands.size());
	for (const SPackCandidate& c : cands) {
		int2 c1, c2;
		if (!ReservationCells(cdef, c.pos, facing, c1, c2)) {
			continue;
		}
		const layout_rank::CellRect cr{c1.x, c1.y, c2.x, c2.y};
		ranked.push_back(SRanked{&c, layout_rank::NearestEdgeGap(cr, turretRects), layout_rank::NearestEdgeGap(cr, servedRects)});
	}
	std::stable_sort(ranked.begin(), ranked.end(), [](const SRanked& a, const SRanked& b) {
		const bool aServed = (a.servedGap == 0), bServed = (b.servedGap == 0);
		if (aServed != bServed) {
			return aServed;
		}
		return a.gap < b.gap;
	});
	constexpr int POCKET_TESTS_MAX = 40;  // D-090
	int pocketTests = 0, tried = 0;
	for (const SRanked& rk : ranked) {
		if (maximumGapCells >= 0 && rk.gap > maximumGapCells) continue;
		if (++tried > 400) {
			break;
		}
		AIFloat3 pos = rk.c->pos;
		pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
		if (!circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), pos, facing)) {
			continue;
		}
		if (needExit && !IsExitClear(cdef, pos, facing, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN)) {
			continue;  // D-104: a ground factory's units walk out
		}
		if ((++pocketTests <= POCKET_TESTS_MAX) && LeavesPocket(zone, cdef, pos, facing)) {
			continue;
		}
		int2 f1, f2;
		ReservationCells(cdef, pos, facing, f1, f2);
		const layout_rank::CellRect fr{f1.x, f1.y, f2.x, f2.y};
		int touchGap = 1 << 20;
		for (const STurret& tt : turrets) {
			const int g = layout_rank::EdgeGap(fr, tt.rect);
			if (g < touchGap) {
				touchGap = g;
				outTouch = tt.pos;
			}
		}
		outPos = pos;
		outGap = rk.gap;
		if (outServedGap != nullptr) {
			*outServedGap = rk.servedGap;
		}
		return true;
	}
	return false;
}

int CTerrainManager::PackSet(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const AIFloat3& anchor, int count, bool ring, int maximumGapCells)
{
	SSlowCall slow("PackSet", circuit);
	if ((cdef == nullptr) || (count < 1)) {
		return -1;
	}
	AIFloat3 pos, touch;
	int gap = 0;
	if (!PickFlushSite(zone, cdef, nanoGroup, facing, anchor, false, pos, gap, touch, nullptr, ring, maximumGapCells)) {
		return -1;
	}
	// PickFlushSite checks the seed. Previously the remaining line could grow
	// beyond build range. Gather immutable local geometry
	// once, then validate each extension before reserving it. This runs only at
	// set allocation, not per frame; occupancy remains indexed per footprint.
	std::vector<layout_rank::SupportReach> support;
	for (const auto& entry : reservations) {
		const auto& reservation = entry.second;
		if (reservation.group == nanoGroup && reservation.def != nullptr)
			support.push_back({ToPt(reservation.pos), reservation.def->GetBuildDistance()});
	}
	if (!layout_rank::WithinSupport(ToPt(pos), support)) return -1;
	const int group = nextGroupId++;
	const int first = ReserveBuildingEx(cdef, pos, facing, 0, group, true, true, false, zone, true);
	if (first < 0) {
		--nextGroupId;
		return -1;
	}
	setGroups.insert(group);
	// the rest of the set: lined up away from the turret the first touches
	int2 f1, f2;
	ReservationCells(cdef, pos, facing, f1, f2);
	int sx = 0, sz = 0;
	layout_rank::SetStep(pos.x, pos.z, touch.x, touch.z, f2.x - f1.x, f2.y - f1.y, sx, sz);
	int laid = 1;
	for (int k = 1; (k < count) && ((sx != 0) || (sz != 0)); ++k) {
		AIFloat3 p(pos.x + float(sx * k) * SQUARE_SIZE * 2, 0.f, pos.z + float(sz * k) * SQUARE_SIZE * 2);
		p.y = circuit->GetMap()->GetElevationAt(p.x, p.z);
		if (!layout_rank::WithinSupport(ToPt(p), support)) break;
		// ReserveBuildingEx below already validates the footprint and all exits.
		// Do not duplicate that scan for every extension.
		if (!circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), p, facing) || LeavesPocket(zone, cdef, p, facing)) {
			break;
		}
		if (ReserveBuildingEx(cdef, p, facing, 0, group, true, true, false, zone, true) < 0) {
			break;
		}
		++laid;
	}
	circuit->LOG("RESERVE: set of %i %s from (%.0f, %.0f), %i cell(s) from a turret, growing (%i, %i) cells a step (group %i, id %i)",
			laid, cdef->GetDef()->GetName(), pos.x, pos.z, gap, sx, sz, group, first);
	return first;
}

bool CTerrainManager::MakesAircraft(CCircuitAI* circuit, CCircuitDef* cdef)
{
	if (cdef == nullptr) {
		return false;
	}
	for (CCircuitDef::Id id : cdef->GetBuildOptions()) {
		CCircuitDef* o = circuit->GetCircuitDef(id);
		if ((o != nullptr) && o->IsMobile() && o->IsAbleToFly()) {
			return true;
		}
	}
	return false;
}

int CTerrainManager::PackFactoryFlush(CCircuitDef* cdef, const AIFloat3& anchor)
{
	SSlowCall slow("PackFactoryFlush", circuit);
	if (!layoutEnabled || (cdef == nullptr) || factoryZones.empty()) {
		return -1;
	}
	// the owner's rule (D-101): with no turret of ours standing a factory goes anywhere
	bool turretStands = false;
	for (const auto& kv : reservations) {
		for (const auto& zg : factoryZones) {
			if ((kv.second.group == zg.second) && kv.second.consumed) {
				turretStands = true;
				break;
			}
		}
		if (turretStands) {
			break;
		}
	}
	if (!turretStands) {
		return -1;
	}
	const bool air = MakesAircraft(circuit, cdef);
	const int front = ((factoryFront >= 0) && (factoryFront <= 3)) ? factoryFront : UNIT_FACING_SOUTH;
	std::vector<int> facings = {front, (front + 1) % 4, (front + 3) % 4};
	if (air) {
		facings.push_back((front + 2) % 4);  // D-104: an air factory's units fly out; any facing
	}
	// over every cluster and facing: touching a turret that stands first, then
	// the smallest gap; the front facing and the main cluster first among equals
	// (played: a rebuilt advanced lab flush against the forward cluster's planned
	// slots, 592 elmos from any built turret)
	int bestGap = 1 << 20, bestZone = 0, bestFacing = front;
	bool bestServed = false;
	AIFloat3 bestPos;
	for (int f : facings) {
		for (const auto& zg : factoryZones) {
			AIFloat3 pos, touch;
			int gap = 0, servedGap = 1 << 20;
			if (!PickFlushSite(zg.first, cdef, zg.second, f, anchor, !air, pos, gap, touch, &servedGap, true)) {
				continue;
			}
			const bool served = (servedGap == 0);
			if ((served && !bestServed) || ((served == bestServed) && (gap < bestGap))) {
				bestGap = gap;
				bestServed = served;
				bestZone = zg.first;
				bestFacing = f;
				bestPos = pos;
			}
		}
		if (bestServed && !air) {
			break;  // touching a built turret in the preferred facing: no need to turn it
		}
	}
	if (bestZone == 0) {
		return -1;
	}
	const int id = ReserveBuildingEx(cdef, bestPos, bestFacing, 0, 0, true, true, false, bestZone, true);
	if (id >= 0) {
		circuit->LOG("RESERVE: factory %s flush at (%.0f, %.0f) facing %i, %i cell(s) from a turret%s%s (id %i)",
				cdef->GetDef()->GetName(), bestPos.x, bestPos.z, bestFacing, bestGap, bestServed ? ", touching a built one" : ", planned slots only",
				air ? ", air: any facing" : "", id);
	}
	return id;
}

void CTerrainManager::AddCoreFootprint(CCircuitDef* cdef, const AIFloat3& pos, int facing)
{
	int2 r1, r2;
	if ((cdef == nullptr) || !ReservationCells(cdef, pos, facing, r1, r2)) return;
	const layout_rank::CellRect rect{r1.x, r1.y, r2.x, r2.y};
	for (const auto& r : coreRects) {
		if ((r.x1 == rect.x1) && (r.z1 == rect.z1) && (r.x2 == rect.x2) && (r.z2 == rect.z2)) return;
	}
	coreRects.push_back(rect);
}

int CTerrainManager::CoreEdgeGap(CCircuitDef* cdef, const AIFloat3& pos, int facing) const
{
	if ((cdef == nullptr) || coreRects.empty()) return -1;
	int best = -1;
	for (int f : {facing < 0 ? 0 : facing, facing < 0 ? 1 : facing}) {
		int2 c1, c2;
		if (!ReservationCells(cdef, pos, f, c1, c2)) continue;
		// The member itself (a core footprint it overlaps) is skipped: the gap is to the others.
		const layout_rank::CellRect own{c1.x, c1.y, c2.x, c2.y};
		for (const auto& r : coreRects) {
			if (layout_rank::Overlaps(own, r)) continue;
			const int gap = layout_rank::EdgeGap(own, r);
			if ((best < 0) || (gap < best)) best = gap;
		}
	}
	return best;
}

int CTerrainManager::PackBesideCore(int zone, CCircuitDef* cdef, int nanoGroup, int facing, bool anyFacing,
		int maxGapCells, float minNanoDist)
{
	performance::Scope measured(circuit, performance::PACK_GROUP);
	SSlowCall slow("PackBesideCore", circuit);
	if (!layoutEnabled || (cdef == nullptr) || (maxGapCells < 0) || coreRects.empty()) {
		return -1;
	}
	// Cost: candidates (zone plus its reach ring) x facings x core members, a
	// few times a game.
	const std::vector<layout_rank::CellRect>& core = coreRects;
	AIFloat3 centre(0.f, 0.f, 0.f);
	for (const auto& r : core) {
		centre.x += (r.x1 + r.x2) * base_layout::HALF_CELL_ELMOS;
		centre.z += (r.z1 + r.z2) * base_layout::HALF_CELL_ELMOS;
	}
	centre /= float(core.size());
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	std::vector<int> facings = {facing};
	if (anyFacing) {
		facings = {facing, (facing + 1) % 4, (facing + 3) % 4, (facing + 2) % 4};
	}
	struct SCorePick {
		AIFloat3 pos;
		int facing;
		layout_rank::CoreKey key;
	};
	std::vector<SCorePick> picks;
	for (int f : facings) {
		for (const SPackCandidate& c : PackCandidates(zone, cdef, nanoGroup, f, centre, 0.f, minNanoDist, true)) {
			int2 c1, c2;
			if (!ReservationCells(cdef, c.pos, f, c1, c2)) {
				continue;
			}
			const int gap = layout_rank::NearestEdgeGap(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y}, core);
			if (gap <= maxGapCells) {
				picks.push_back(SCorePick{c.pos, f, layout_rank::CoreKey{gap, c.nanoSq, c.anchorSq}});
			}
		}
	}
	std::sort(picks.begin(), picks.end(), [](const SCorePick& a, const SCorePick& b) {
		return layout_rank::CoreBefore(a.key, b.key);
	});
	constexpr int CORE_TRIES_MAX = 400;   // the zone is full of refused ground beyond this
	constexpr int CORE_POCKET_TESTS_MAX = 40;  // D-090: flood fills a call
	const bool air = MakesAircraft(circuit, cdef);
	int tried = 0, pocketTests = 0;
	for (const SCorePick& p : picks) {
		if (++tried > CORE_TRIES_MAX) {
			break;
		}
		AIFloat3 pos = p.pos;
		pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
		if (!circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), pos, p.facing)) {
			continue;
		}
		if (!air && !cdef->IsMobile() && cdef->IsBuilder() && !IsExitClear(cdef, p.pos, p.facing, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN)) {
			continue;
		}
		if ((++pocketTests <= CORE_POCKET_TESTS_MAX) && LeavesPocket(zone, cdef, pos, p.facing)) {
			continue;
		}
		const int id = ReserveBuildingEx(cdef, pos, p.facing, 0, 0, true, true, false, zone, true);
		if (id >= 0) {
			circuit->LOG("RESERVE: core %s at (%.0f, %.0f) facing %i, %i cell(s) from the core (id %i, %i candidates)",
					cdef->GetDef()->GetName(), pos.x, pos.z, p.facing, p.key.gap, id, int(picks.size()));
			return id;
		}
	}
	circuit->LOG("RESERVE: no core site for %s within %i cell(s) (%i candidates, %i tried)",
			cdef->GetDef()->GetName(), maxGapCells, int(picks.size()), tried);
	return -1;
}

void CTerrainManager::IndexReservation(int id)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
    const auto& r = reservations.at(id);
    groupSlots[r.group].insert(id);
    if (GetLayoutInt("native.refill." + std::to_string(id), 0)) refilledSlots[r.group].ids.insert(id);
    // Persist in the existing named-int section: no binary layout change.
    // Load reads that section before indexing slots; the index itself is derived.
    if (GetLayoutInt("native.lost." + std::to_string(id), 0) != 0)
        lostSlots[r.def->GetId()].ids.insert(id);
    for (int scope : {r.zone, -r.group}) {
        if (!scope) continue;
        auto& bucket = scopedSlots[{scope, r.def->GetId()}];
        bucket.ids.insert(id); bucket.visited=0; bucket.sawFree=false;
    }
}

void CTerrainManager::EraseReservation(int id)
{
    layoutInts.erase("native.transient." + std::to_string(id));
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
    auto found = reservations.find(id);
    if (found == reservations.end()) return;
    const auto& r = found->second;
    layoutInts.erase("native.refill." + std::to_string(id));
    auto refill = refilledSlots.find(r.group);
    if (refill != refilledSlots.end()) {
        refill->second.ids.erase(id);
        if (refill->second.ids.empty()) refilledSlots.erase(refill);
    }
    ClearLostReservation(id);
    auto group = groupSlots.find(r.group);
    if (group != groupSlots.end()) {
        group->second.erase(id);
        if (group->second.empty()) groupSlots.erase(group);
    }
    for (int scope : {r.zone, -r.group}) {
        if (!scope) continue;
        auto bucket = scopedSlots.find({scope, r.def->GetId()});
        if (bucket == scopedSlots.end()) continue;
        bucket->second.ids.erase(id);
        bucket->second.visited=0; bucket->second.sawFree=false;
        if (bucket->second.ids.empty()) scopedSlots.erase(bucket);
    }
    const bool factory = circuit->GetFactoryManager()->GetFactoryDef(r.def) != nullptr;
    reservations.erase(found);
    if (factory) factoryCorridors.ReservationErased();
}

int CTerrainManager::NextReachableSlot(CCircuitUnit* builder, const CCircuitDef* cdef, int zone, int group, int budget)
{
    if (!builder || !cdef || (zone <= 0 && group <= 0)) return -1;
    auto scope = scopedSlots.find({group > 0 ? -group : zone, cdef->GetId()});
    if (scope == scopedSlots.end()) return -1;
    auto& bucket = scope->second;
    // All creation, release, expiry and load paths maintain this index. States
    // (claimed/framed/dead) are read fresh. O(log scopes + B log reservations),
    // at most B reach/build callbacks. The cursor advances even on rejection:
    // a blocked prefix cannot starve later slots on successive idle asks.
    // IDs, not iterators, survive mutation. Shared rotation is fair to different
    // builders without retaining per-unit cursors after transfer/destruction.
    const int result = reservation_candidates::Next(bucket.ids, bucket.after, budget, [&](int id) {
        ++bucket.visited;
        const auto& r = reservations.at(id);
        if (r.consumed || r.claimed || r.serveFails >= kDeadSlotFails || (zone > 0 && r.zone != zone)) return false;
        bucket.sawFree = true;
        return CanReachAtSafe(builder, r.pos, builder->GetCircuitDef()->GetBuildDistance()) && IsReservationBuildable(id);
    });
    if (result >= 0) { bucket.visited=0; bucket.sawFree=false; return result; }
    if (bucket.visited < int(bucket.ids.size())) return -2;
    // Only grow the pack after a full cycle proves all existing slots occupied.
    // Free but unreachable/blocked slots must not cause endless new packs.
    const bool free = bucket.sawFree; bucket.visited=0; bucket.sawFree=false;
    return free ? -2 : -1;
}

const std::set<int>& CTerrainManager::GetScopedReservationIds(int zone, int group, const CCircuitDef* def) const
{
    static const std::set<int> empty;
    if (!def || (zone <= 0 && group <= 0)) return empty;
    const auto it = scopedSlots.find({group > 0 ? -group : zone, def->GetId()});
    return it == scopedSlots.end() ? empty : it->second.ids;
}

int CTerrainManager::ReserveCoastalSupport(CCircuitUnit* builder, const CCircuitDef* support, int zone, int group,
    const AIFloat3& anchor, float radius, int budget, int maximum)
{
    if (!builder || !support || !builder->GetCircuitDef()->CanBuild(support)
        || builder->GetUnit()->IsBeingBuilt() || zones.find(zone) == zones.end() || group <= 0) return -1;
    budget = std::clamp(budget, 1, 32);
    maximum = std::clamp(maximum, 0, 32);
    radius = std::clamp(radius, 0.f, 2048.f);
    std::vector<int> targets;
    int count = 0;
    // Demand-only, script-throttled survey: O(R + B), B<=32 engine probes.
    // Keep only usable land projects, never arbitrary shoreline or other zones.
    for (const auto& kv : reservations) {
        const auto& r = kv.second;
        if (r.group == group && r.def == support && !IsSlotDead(r.id)) ++count;
        if (r.zone != zone || r.group == group || IsSlotDead(r.id) || !r.def
            || r.def->GetBuildSpeed() > 0 || r.pos.SqDistance2D(anchor) > SQUARE(radius)
            || circuit->GetMap()->GetElevationAt(r.pos.x,r.pos.z) < 0) continue;
        targets.push_back(r.id);
    }
    if (count >= maximum || targets.empty()) return -1;
    const std::string key = "coastal.cursor." + std::to_string(group);
    int cursor = GetLayoutInt(key,0);
    for (int trial=0; trial<budget; ++trial) {
        const int index = cursor++ % (int(targets.size()) * 32);
        const auto& project = reservations.at(targets[index / 32]);
        const auto& target = project.pos;
        if (project.unitId == 0 && !IsEngineBuildable(project.def,target,project.facing)) continue;
        const int bearing = index % 16;
        const float distance = (support->GetBuildDistance()-64.f) * (index % 32 < 16 ? .5f : .85f);
        if (distance <= 0) continue;
        const float angle = bearing * 6.2831853f / 16.f;
        AIFloat3 p(target.x + std::cos(angle)*distance,0.f,target.z + std::sin(angle)*distance);
        p = Pos2BuildPos(const_cast<CCircuitDef*>(support),p,0);
        int2 a,b;
        if (!coastal_support::ReachesLand(circuit->GetMap()->GetElevationAt(p.x,p.z),
                circuit->GetMap()->GetElevationAt(target.x,target.z),p.SqDistance2D(target),support->GetBuildDistance())
            || !ReservationCells(const_cast<CCircuitDef*>(support),p,0,a,b)
            || !IsAlliedSpaceFree(support,p,0) || !IsSlotFree(a,b,zone,-1)
            || !IsEngineBuildable(const_cast<CCircuitDef*>(support),p,0)
            || !CanReachAtSafe(builder,p,builder->GetCircuitDef()->GetBuildDistance())) continue;
        const int slot = ReserveBuildingEx(const_cast<CCircuitDef*>(support),p,0,0,group,true,true,false,zone,true);
        if (slot < 0) continue;
        SetLayoutInt("strict.slot." + std::to_string(slot),1);
        SetLayoutInt(key,cursor);
        circuit->LOG("[Layout][Coastal] support=%i target=(%.0f,%.0f) site=(%.0f,%.0f)",slot,target.x,target.z,p.x,p.z);
        return slot;
    }
    SetLayoutInt(key,cursor % (int(targets.size())*32));
    return -1;
}

int CTerrainManager::NextRefilledSupportSlot(CCircuitUnit* builder, const CCircuitDef* def, int group, int budget)
{
    if (!builder || !def || !builder->GetCircuitDef()->CanBuild(def) || group <= 0) return -1;
    auto refill = refilledSlots.find(group);
    if (refill != refilledSlots.end()) {
        auto& bucket = refill->second;
        const int id = reservation_candidates::Next(bucket.ids, bucket.after, std::clamp(budget,1,32), [&](int candidate) {
            const auto& r = reservations.at(candidate);
            return r.def == def && !r.consumed && !r.claimed && r.serveFails < kDeadSlotFails
                && IsReservationBuildable(candidate)
                && CanReachAtSafe(builder,r.pos,builder->GetCircuitDef()->GetBuildDistance());
        });
        if (id >= 0) return id;
    }
    return -1;
}

int CTerrainManager::NextSupportSlot(CCircuitUnit* builder, const CCircuitDef* def, int group, const AIFloat3& seed, int budget)
{
    if (!builder || !def || !builder->GetCircuitDef()->CanBuild(def) || group <= 0) return -1;
    const int refill = NextRefilledSupportSlot(builder,def,group,budget);
    if (refill >= 0) return refill;
    const int preferred = NextSlotConnected(group,seed);
    const auto it = reservations.find(preferred);
    if (it != reservations.end() && it->second.def == def && IsReservationBuildable(preferred)
        && CanReachAtSafe(builder,it->second.pos,builder->GetCircuitDef()->GetBuildDistance())) return preferred;
    // A bad preferred slot must not starve valid candidates across a ridge.
    // Existing indexed cursor bounds callback work and rotates on rejection.
    return NextReachableSlot(builder,def,0,group,std::clamp(budget,1,32));
}

int CTerrainManager::PackReachable(CCircuitUnit* builder, const CCircuitDef* definition, int zone,
    int supportGroup, int facing, const AIFloat3& seed, int budget)
{
    if (!builder || !definition || !builder->GetCircuitDef()->CanBuild(definition)) return -1;
    auto* def = const_cast<CCircuitDef*>(definition);
    const auto candidates = PackCandidates(zone,def,supportGroup,facing,seed,0.f,0.f);
    if (candidates.empty()) return -1;
    const std::string key = "reachable.pack."+std::to_string(zone)+"."+std::to_string(def->GetId())+"."+std::to_string(facing);
    int cursor = GetLayoutInt(key,0) % int(candidates.size());
    // Retain existing packing geometry and a rotating bounded admission scan.
    // No reachable result is cached across builders, terrain or claim changes.
    for (int i=0;i<std::min(int(candidates.size()),std::clamp(budget,1,32));++i) {
        const auto& p=candidates[cursor++ % candidates.size()].pos;
        if (!CanReachAtSafe(builder,p,builder->GetCircuitDef()->GetBuildDistance())
            || !IsEngineBuildable(def,p,facing) || !IsAlliedSpaceFree(def,p,facing)) continue;
        if (def->IsBuilder() && !IsExitClear(def,p,facing,EXIT_CLEAR_LENGTH,EXIT_CLEAR_MARGIN)) continue;
        if (LeavesPocket(zone,def,p,facing)) continue;
        const int slot=ReserveBuildingEx(def,p,facing,0,0,true,true,false,zone,true);
        if(slot<0) continue;
        SetLayoutInt(key,cursor % int(candidates.size()));
        return slot;
    }
    SetLayoutInt(key,cursor % int(candidates.size()));
    return -1;
}

void CTerrainManager::ClearLostReservation(int id)
{
    const auto found = reservations.find(id);
    if (found != reservations.end()) {
        auto bucket = lostSlots.find(found->second.def->GetId());
        if (bucket != lostSlots.end()) {
            bucket->second.ids.erase(id);
            if (bucket->second.ids.empty()) lostSlots.erase(bucket);
        }
    }
    layoutInts.erase("native.lost." + std::to_string(id));
}

int CTerrainManager::GetLostReservationCount(const CCircuitDef* cdef) const
{
    if (cdef == nullptr) return 0;
    const auto bucket = lostSlots.find(cdef->GetId());
    return bucket == lostSlots.end() ? 0 : int(bucket->second.ids.size());
}

int CTerrainManager::NextLostReservation(CCircuitUnit* builder, const CCircuitDef* cdef, int budget)
{
    if (builder == nullptr || cdef == nullptr) return -1;
    auto bucket = lostSlots.find(cdef->GetId());
    if (bucket == lostSlots.end()) return -1;
    // Lifecycle maintained IDs, O(log D + B log R), at most B reach/build
    // queries per decision (B <= 32). No unit scan or recurring polling. A
    // wreck can outlive three failed starts: only lost capacity gets a fresh
    // failure budget once its original footprint is safe and buildable again.
    return reservation_candidates::Next(bucket->second.ids, bucket->second.after, budget, [&](int id) {
        auto& r = reservations.at(id);
        if (r.consumed || r.claimed || r.unitId != 0) return false;
        if (!CanReachAtSafe(builder, r.pos, builder->GetCircuitDef()->GetBuildDistance())) return false;
        const int failures = r.serveFails;
        r.serveFails = 0;
        if (IsReservationBuildable(id)) return true;
        r.serveFails = failures;
        return false;
    });
}

int CTerrainManager::NextSetSlot(CCircuitDef* cdef) const
{
	int best = -1, bestOrder = 1 << 20;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.def != cdef) || r.consumed || r.claimed || (setGroups.count(r.group) == 0) || (r.serveFails >= kDeadSlotFails)) {
			continue;
		}
		// the set's own order: the footprint nearest the turret first
		const int key = r.group * 64 + r.order;
		if (key < bestOrder) {
			bestOrder = key;
			best = r.id;
		}
	}
	return best;
}

int CTerrainManager::ReleaseSetSlots(CCircuitDef* cdef)
{
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.def == cdef) && !r.consumed && !r.claimed && (setGroups.count(r.group) > 0) && (r.serveFails < kDeadSlotFails)
            && GetLayoutInt("native.lost." + std::to_string(r.id), 0) == 0) {
			ids.push_back(r.id);
		}
	}
	for (int id : ids) {
		ReleaseReservation(id);
	}
	if (!ids.empty()) {
		circuit->LOG("RESERVE: %i unused %s set slot(s) released", int(ids.size()), cdef->GetDef()->GetName());
	}
	return int(ids.size());
}

void CTerrainManager::OnStructureGone(CCircuitDef* cdef, const AIFloat3& pos)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	const int id = FindSlotAt(cdef, pos);
	if (id < 0) {
		return;
	}
	auto it = reservations.find(id);
	SReservation& r = it->second;
	if ((r.unitId == 0) || (r.zone == 0)) {
		return;  // a pending task's blocker, not a structure
	}
	if (r.tenant) {
		circuit->LOG("RESERVE: tenant %s at (%.0f, %.0f) gone; its ground goes to the successor band (id %i)",
				cdef->GetDef()->GetName(), pos.x, pos.z, id);
		circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::SLOT, it->first);
		localReservations.EraseSlot(it->first);
		EraseReservation(it->first);
		return;
	}
	if (recycledSlots.erase(id) > 0) {
		// D-101 (played: 38 turbines, 10 converters and the T1 lab reclaimed, each
		// slot restored for its own def; the advanced fusions went elsewhere and the
		// rebuilt lab went back into the old footprint)
		circuit->LOG("RESERVE: %s at (%.0f, %.0f) reclaimed; its ground is free again (id %i)",
				cdef->GetDef()->GetName(), pos.x, pos.z, id);
		circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::SLOT, it->first);
		localReservations.EraseSlot(it->first);
		EraseReservation(it->first);
		return;
	}
	r.unitId = 0;
	r.consumed = false;
    r.claimed = false;
    ShareSlot(id);
    layoutInts["native.lost." + std::to_string(id)] = 1;
    lostSlots[cdef->GetId()].ids.insert(id);
	int2 c1, c2;
	if (ReservationCells(cdef, pos, r.facing, c1, c2)) {
		MarkReservation(c1, c2, true);
	}
	circuit->LOG("RESERVE: %s at (%.0f, %.0f) lost; slot restored (id %i)", cdef->GetDef()->GetName(), pos.x, pos.z, id);
}

AIFloat3 CTerrainManager::GetZoneCorner(int id, bool upper) const
{
    const auto found = zones.find(id);
    if (found == zones.end()) return {-1.f, 0.f, -1.f};
    const int2& cell = upper ? found->second.c2 : found->second.c1;
    return {float(cell.x * SQUARE_SIZE * 2), 0.f, float(cell.y * SQUARE_SIZE * 2)};
}

void CTerrainManager::SetLayoutPriority(int priority)
{
    priority = std::clamp(priority, 0, 2);
    layoutInts["native.priority"] = priority;
    circuit->GetAllyTeam()->GetLayoutReservations().SetPriority(circuit->GetTeamId(), priority);
}

int CTerrainManager::RestoreSpineSupport(const std::string& name, const CCircuitDef* definition, int budget, int retryFrames)
{
    if (!layoutEnabled || !definition || budget <= 0 || retryFrames <= 0) return 0;
    const int zone = GetLayoutInt(name + ".zone", 0), group = GetLayoutInt(name + ".support", 0);
    if (zones.find(zone) == zones.end() || group <= 0) return 0;
    const int frame = circuit->GetLastFrame();
    const int opening = GetReservationState(GetLayoutInt(name + ".opening_slot", -1));
    const std::string key = name + ".refill";
    // Cheap asks read scalars only. Opening removal wakes the bounded survey
    // immediately; other temporary blockers are retried at the script cadence.
    const bool changed = opening != GetLayoutInt(key + ".opening", -2);
    if (!changed && frame < GetLayoutInt(key + ".next", 0)) return 0;
    SetLayoutInt(key + ".opening", opening);
    SetLayoutInt(key + ".next", frame + retryFrames);
    auto* nano = const_cast<CCircuitDef*>(definition);
    const int facing = GetLayoutInt(name + ".facing", -1);
    const auto grid = economy_spine::SupportGrid({GetLayoutInt(name + ".x", -8) / 8,
        GetLayoutInt(name + ".z", -8) / 8}, facing,
        {nano->GetDef()->GetXSize()/2,nano->GetDef()->GetZSize()/2},
        GetLayoutInt(name + ".columns", 0),GetLayoutInt(name + ".rows", 0));
    if (grid.empty()) return 0;
    // O(N log N + G log N) bookkeeping, N existing group slots, G<=192.
    // At most B<=32 missing footprints probe the engine per retry. Only when
    // a hole exists, one existing exit snapshot scans R reservations/U owned
    // units. Reuse it for the batch. Named grid/cursor/markers survive load.
    std::set<std::pair<int,int>> occupied;
    const auto members = groupSlots.find(group);
    if (members != groupSlots.end()) for (int id : members->second) {
        const auto& r = reservations.at(id);
        if (r.def == nano) occupied.emplace(int(std::lround(r.pos.x)),int(std::lround(r.pos.z)));
    }
    std::vector<layout_rank::CellRect> exits;
    bool exitsRead = false;
    int cursor = std::max(0,GetLayoutInt(key + ".cursor", 0)) % int(grid.size());
    int restored = 0, probes = 0;
    const auto& bounds = zones.at(zone);
    for (size_t visited = 0; visited < grid.size() && probes < std::min(budget,32); ++visited) {
        const auto& slot = grid[cursor]; cursor = (cursor + 1) % int(grid.size());
        AIFloat3 pos(slot.centre.x2*8.f,0.f,slot.centre.z2*8.f);
        pos = Pos2BuildPos(nano,pos,facing);
        if (occupied.count({int(std::lround(pos.x)),int(std::lround(pos.z))})) continue;
        ++probes;
        if (!exitsRead) { exits = FactoryExitLanes(); exitsRead = true; }
        int2 a,b;
        if (!ReservationCells(nano,pos,facing,a,b) || a.x<bounds.c1.x || a.y<bounds.c1.y
            || b.x>bounds.c2.x || b.y>bounds.c2.y || !IsSlotFree(a,b,zone,-1)
            || layout_rank::OverlapsAny({a.x,a.y,b.x,b.y},exits) || !IsEngineBuildable(nano,pos,facing)) continue;
        const int id = ReserveBuildingEx(nano,pos,facing,0,group,false,true,false,zone,true,true);
        if (id < 0) continue;
        SetLayoutInt("native.refill." + std::to_string(id),1);
        refilledSlots[group].ids.insert(id);
        ++restored;
    }
    SetLayoutInt(key + ".cursor",cursor);
    if (restored) circuit->LOG("[Layout][Spine] restored=%i group=%i deferred support slots",restored,group);
    return restored;
}

bool CTerrainManager::PlanEconomySpine(const std::string& name, CCircuitDef* nano,
    CCircuitDef* reactor, CCircuitDef* converter, const AIFloat3& origin, int initialFacing,
    int maximumRows, int serviceDepth, int candidateLimit, float searchRadius, float neighbourClearance, int reactorLimit,
    const std::vector<AIFloat3>& preferences, float preferenceRadius)
{
    SSlowCall slow("PlanEconomySpine", circuit);
    if (!layoutEnabled || nano == nullptr || reactor == nullptr || converter == nullptr
        || !base_layout::IsFacingValid(initialFacing)) return false;
    if (GetLayoutInt(name + ".zone", 0) > 0) return true;
    // FRONT mini pad (owner 2026-11-30): below six rows the support block is a
    // fixed four-column square (4 x 4 turrets) with TECH's wings around it.
    // TECH (24) and AIR (12) pass six or more and keep the size ladder below.
    maximumRows = std::clamp(maximumRows, 4, 24);
    const bool compact = maximumRows < 6;
    serviceDepth = std::clamp(serviceDepth, 6, 32);
    candidateLimit = std::clamp(candidateLimit, 1, 192);
    searchRadius = std::clamp(searchRadius, 0.f, 768.f);
    neighbourClearance = std::clamp(neighbourClearance, 0.f, 512.f);
    reactorLimit = std::clamp(reactorLimit, 1, 64);
    const std::array<CCircuitDef*, 3> defs{nano, reactor, converter};
    const auto footprint = [](CCircuitDef* d) {
        return base_layout::Footprint{d->GetDef()->GetXSize() / 2, d->GetDef()->GetZSize() / 2};
    };
    economy_spine::Plan best;
    const auto& starts = circuit->GetSetupManager()->GetScriptTeams();
    AIFloat3 bestOrigin;
    int bestScore = -1, tested = 0;
    // This memo belongs only to this synchronous planning transaction. Terrain,
    // occupancy and claims cannot change between its reads. At most 192 bounded
    // templates; no persistent buildability cache or per-builder resurvey.
    std::map<std::tuple<int,int,int,int>, bool> buildable;
    std::vector<unsigned char> allowed;
    std::vector<base_layout::Point> neighbours, samples;
    preferenceRadius = std::clamp(preferenceRadius, 0.f, 1024.f);
    // Synchronous, startup-only survey: <=16*81 engine probes, then O(C*S)
    // arithmetic. No persistent cache, recurring scan or script callback per
    // candidate. Test: economy_spine_test ranking/overlap/offset contracts.
    for (const auto& p : preferences) {
        if (neighbours.size() >= 16) break;
        if (!std::isfinite(p.x) || !std::isfinite(p.z) || preferenceRadius <= 0) continue;
        neighbours.push_back({int(std::lround(p.x / 8.f)), int(std::lround(p.z / 8.f))});
        for (int z = -4; z <= 4; ++z) for (int x = -4; x <= 4; ++x) {
            if (x*x + z*z > 16) continue;
            const AIFloat3 q(p.x + x * preferenceRadius / 4.f, 0.f, p.z + z * preferenceRadius / 4.f);
            if (CanReserveBuilding(nano, q, initialFacing))
                samples.push_back({int(std::lround(q.x / 8.f)), int(std::lround(q.z / 8.f))});
        }
    }
    const bool prefer = !samples.empty();
    const base_layout::Point home{int(std::lround(origin.x / 8.f)), int(std::lround(origin.z / 8.f))};
    std::vector<base_layout::Point> offsets;
    if (prefer) offsets = economy_spine::PreferenceOffsets(home, neighbours, int(searchRadius / 8.f));
    else for (const int2& p : {int2(0,0),int2(1,0),int2(-1,0),int2(0,1),int2(0,-1),
                              int2(1,1),int2(-1,1),int2(1,-1),int2(-1,-1)})
        offsets.push_back({p.x, p.y});
    economy_spine::CandidateRank bestRank;
    // AIR-aware ordering visits every offset for the largest templates before
    // smaller shapes; legacy ordering is preserved when no useful AIR space exists.
    const auto order = prefer ? economy_spine::CandidateOrder(int(offsets.size()), candidateLimit)
                              : std::vector<economy_spine::CandidateIndex>{};
    const int combinations = prefer ? int(order.size()) : int(offsets.size()) * 24;
    for (int index = 0; index < std::min(candidateLimit, combinations); ++index) {
        ++tested;
        const int oi = prefer ? order[index].offset : index / 24;
        const int turn = prefer ? order[index].turn : (index / 6) % 4;
        const int shape = prefer ? order[index].shape : index % 6;
        const int size = 2 - shape / 2, wings = 2 - shape % 2;
        const auto& offset = offsets[oi];
        const int rows = compact ? maximumRows / 2 * 2 : (6 + size * (maximumRows - 6) / 2) / 2 * 2;
        // Grow capacity along the spine, not by widening the early support
        // block. Four columns keep both economy banks close to shared build
        // power; extra rows provide the late-game reservation capacity.
        const int columns = compact || size != 0 ? 4 : 2;
        const int face = (initialFacing + turn) % 4;
        const base_layout::Point anchor{
            int(std::lround((origin.x + offset.x2 * (prefer ? 8.f : searchRadius)) / 16.f)) * 2,
            int(std::lround((origin.z + offset.z2 * (prefer ? 8.f : searchRadius)) / 16.f)) * 2};
        auto plan = economy_spine::Generate(anchor, face, footprint(nano), footprint(reactor),
            footprint(converter), columns, rows, size == 0 ? 1 : 3, wings == 2,
            serviceDepth, nano->GetBuildDistance());
        if (plan.sites.empty() || !base_layout::InBounds(plan.bounds, blockingMap.columns, blockingMap.rows)
            || IsAllyLayoutRectBlocked(int2(plan.bounds.minX,plan.bounds.minZ), int2(plan.bounds.maxX,plan.bounds.maxZ))) continue;
        bool neighbour = false;
        for (const auto& start : starts) {
            if (!start.known || start.team == circuit->GetTeamId() || start.allyTeam != circuit->GetAllyTeamId()) continue;
            if (economy_spine::TouchesStart(plan.bounds, start.pos.x, start.pos.z, neighbourClearance)) { neighbour = true; break; }
        }
        if (neighbour) continue;
        allowed.resize(plan.sites.size());
        for (size_t i = 0; i < plan.sites.size(); ++i) {
            const auto& site = plan.sites[i];
            const auto& slot = site.slot;
            const auto key = std::make_tuple(int(site.family),slot.centre.x2,slot.centre.z2,face);
            auto [it, inserted] = buildable.try_emplace(key, false);
            if (inserted) it->second = CanReserveBuilding(defs[site.family],
                AIFloat3(slot.centre.x2 * 8.f,0.f,slot.centre.z2 * 8.f),face);
            allowed[i] = it->second;
        }
        if (!economy_spine::RetainBuildable(plan, allowed, anchor, nano->GetBuildDistance(), reactorLimit)) continue;
        int score = 0;
        economy_spine::CandidateRank rank;
        for (const auto& site : plan.sites) {
            rank.reactors += site.family == economy_spine::REACTOR;
            rank.converters += site.family == economy_spine::CONVERTER;
            rank.support += site.family == economy_spine::SUPPORT;
            score += site.family == economy_spine::REACTOR ? 1000 : site.family == economy_spine::CONVERTER ? 10 : 1;
        }
        rank.overlap = economy_spine::ExpansionOverlap(plan.bounds, samples);
        rank.travel2 = economy_spine::DistanceSquared(anchor, home);
        score -= (offset.x2 != 0 || offset.z2 != 0) ? 25 : 0;
        if (prefer ? (!best.sites.empty() && !economy_spine::BetterCandidate(rank, bestRank)) : score <= bestScore) continue;
        bestScore = score; bestRank = rank; best = std::move(plan);
        bestOrigin = AIFloat3(anchor.x2 * 8.f,0.f,anchor.z2 * 8.f);
    }
    if (best.sites.empty()) return false;
    circuit->LOG("RESERVE: economy preference neighbours=%d samples=%d overlap=%d candidates=%d centre=(%.0f,%.0f)",
        int(neighbours.size()), int(samples.size()), bestRank.overlap, tested, bestOrigin.x, bestOrigin.z);
    const auto centre = base_layout::CentreOf(best.bounds);
    const int zone = ReserveZone(AIFloat3(centre.x2 * 8.f,0.f,centre.z2 * 8.f),0,
        best.bounds.Width() * 8.f,best.bounds.Depth() * 8.f,false);
    if (zone == 0) return false;
    std::array<int,3> groups{nextGroupId++,nextGroupId++,nextGroupId++};
    for (const auto& site : best.sites) {
        const auto& slot = site.slot;
        const int id = ReserveBuildingEx(defs[site.family],AIFloat3(slot.centre.x2*8.f,0.f,slot.centre.z2*8.f),
            slot.facing,0,groups[site.family],false,true,false,zone,true);
        if (id < 0) { ReleaseZone(zone); return false; }
    }
    // One early district protects both expansion directions and service bays.
    // The existing slot lifecycle provides pinning, completion, loss and load.
    SetLayoutInt(name + ".zone",zone);
    SetLayoutInt(name + ".support",groups[0]);
    SetLayoutInt(name + ".reactor",groups[1]);
    SetLayoutInt(name + ".converter",groups[2]);
    SetLayoutInt(name + ".facing",best.facing);
    SetLayoutInt(name + ".columns",best.columns);
    SetLayoutInt(name + ".rows",best.rows);
    SetLayoutInt(name + ".x",int(bestOrigin.x)); SetLayoutInt(name + ".z",int(bestOrigin.z));
    circuit->LOG("[Layout][Spine] columns=%i rows=%i facing=%i sites=%i candidates=%i at=(%.0f,%.0f)",
        best.columns,best.rows,best.facing,int(best.sites.size()),std::min(tested,candidateLimit),bestOrigin.x,bestOrigin.z);
    return true;
}

// FRONT mini eco pad (owner 2026-12-02): economy_pad::Generate blueprints (a 4 x 4 or 2 x 8 turret block, a
// 2 x 2 reactor block flush against it, converter layers flush against the turret block's other edges) are
// searched like the economy spine: offsets round the origin, both shapes, four facings, both mirror sides.
// Every turret site must be buildable; the best plan keeps the most reactor bays, then the most buildable
// converter sites among the first `converters` in priority order, then the 4 x 4 shape, then the least
// allied expansion overlap and the shortest travel. Blocked blueprint sites (the opening's T1 eco) are
// re-reserved later by RestoreEconomyPad once their ground is free.
// Cost: synchronous; at most candidateLimit (<= 160) templates of <= 16 + 4 + 64 sites, one memoised engine
// probe per distinct site, no persistent cache. Test: tests/economy_pad_test.cpp.
namespace {
economy_pad::Plan PadPlanFromLayout(const CTerrainManager& mgr, const std::string& name, CCircuitDef* nano,
    CCircuitDef* reactor, CCircuitDef* converter)
{
    const auto fp = [](CCircuitDef* d) { return base_layout::Footprint{d->GetDef()->GetXSize() / 2, d->GetDef()->GetZSize() / 2}; };
    const int columns = mgr.GetLayoutInt(name + ".columns", 0), rows = mgr.GetLayoutInt(name + ".rows", 0);
    const base_layout::Point origin{mgr.GetLayoutInt(name + ".x2", 0), mgr.GetLayoutInt(name + ".z2", 0)};
    return economy_pad::Generate(origin, mgr.GetLayoutInt(name + ".facing", 0), mgr.GetLayoutInt(name + ".mirror", 0) != 0,
        fp(nano), fp(reactor), fp(converter), columns, rows, 2, 2, mgr.GetLayoutInt(name + ".layers", 2),
        nano->GetBuildDistance(), mgr.GetLayoutInt(name + ".minSupport", 8));
}
// The blueprint's sites that belong to the plan: every turret and reactor site, the first `converters`
// converter sites in priority order.
std::vector<const economy_pad::Site*> PadBlueprint(const economy_pad::Plan& plan, int converters)
{
    std::vector<const economy_pad::Site*> out;
    int c = 0;
    for (const auto& s : plan.sites) {
        if (s.family == economy_pad::CONVERTER && c++ >= converters) continue;
        out.push_back(&s);
    }
    return out;
}
} // namespace

bool CTerrainManager::PlanEconomyPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor,
    CCircuitDef* converter, const AIFloat3& origin, int initialFacing, int shapes, int converters, int convLayers,
    int minReactors, int minSupport, int candidateLimit, float searchRadius, float neighbourClearance,
    const std::vector<AIFloat3>& preferences, float preferenceRadius)
{
    SSlowCall slow("PlanEconomyPad", circuit);
    if (!layoutEnabled || nano == nullptr || reactor == nullptr || converter == nullptr
        || !base_layout::IsFacingValid(initialFacing) || (shapes & 3) == 0) return false;
    if (GetLayoutInt(name + ".zone", 0) > 0) return true;
    converters = std::clamp(converters, 0, 64);
    convLayers = std::clamp(convLayers, 1, 3);
    minReactors = std::clamp(minReactors, 1, 4);
    minSupport = std::clamp(minSupport, 1, 16);
    candidateLimit = std::clamp(candidateLimit, 1, 160);
    searchRadius = std::clamp(searchRadius, 0.f, 768.f);
    neighbourClearance = std::clamp(neighbourClearance, 0.f, 512.f);
    preferenceRadius = std::clamp(preferenceRadius, 0.f, 1024.f);
    const std::array<CCircuitDef*, 3> defs{nano, reactor, converter};
    const auto fp = [](CCircuitDef* d) { return base_layout::Footprint{d->GetDef()->GetXSize() / 2, d->GetDef()->GetZSize() / 2}; };
    const float reach = nano->GetBuildDistance();
    std::vector<base_layout::Point> neighbours, samples;
    for (const auto& p : preferences) {
        if (neighbours.size() >= 16) break;
        if (!std::isfinite(p.x) || !std::isfinite(p.z) || preferenceRadius <= 0) continue;
        neighbours.push_back({int(std::lround(p.x / 8.f)), int(std::lround(p.z / 8.f))});
        for (int z = -4; z <= 4; ++z) for (int x = -4; x <= 4; ++x) {
            if (x * x + z * z > 16) continue;
            const AIFloat3 q(p.x + x * preferenceRadius / 4.f, 0.f, p.z + z * preferenceRadius / 4.f);
            if (CanReserveBuilding(nano, q, initialFacing))
                samples.push_back({int(std::lround(q.x / 8.f)), int(std::lround(q.z / 8.f))});
        }
    }
    const base_layout::Point home{int(std::lround(origin.x / 8.f)), int(std::lround(origin.z / 8.f))};
    std::vector<base_layout::Point> offsets;
    for (const int2& p : {int2(0,0),int2(1,0),int2(-1,0),int2(0,1),int2(0,-1),int2(1,1),int2(-1,1),int2(1,-1),int2(-1,-1)})
        offsets.push_back({p.x, p.y});
    const auto& starts = circuit->GetSetupManager()->GetScriptTeams();
    std::map<std::tuple<int,int,int,int>, bool> buildable;   // this transaction only
    economy_pad::Plan best;
    base_layout::Point bestAnchor;
    int bestReactors = -1, bestConverters = -1, bestShape = 9, bestOverlap = 0, tested = 0;
    float bestTravel = 0;
    const int perOffset = 16;   // 2 shapes x 4 facings x 2 sides
    for (int index = 0; index < int(offsets.size()) * perOffset && tested < candidateLimit; ++index) {
        const int oi = index / perOffset, rest = index % perOffset;
        const int shape = rest / 8, turn = (rest / 2) % 4;
        const bool mirror = (rest & 1) != 0;
        if ((shapes & (1 << shape)) == 0) continue;
        ++tested;
        const int face = (initialFacing + turn) % 4;
        const base_layout::Point anchor{
            int(std::lround((origin.x + offsets[oi].x2 * searchRadius) / 16.f)) * 2,
            int(std::lround((origin.z + offsets[oi].z2 * searchRadius) / 16.f)) * 2};
        const int columns = shape == 0 ? 4 : 2, rows = shape == 0 ? 4 : 8;
        auto plan = economy_pad::Generate(anchor, face, mirror, fp(nano), fp(reactor), fp(converter),
            columns, rows, 2, 2, convLayers, reach, minSupport);
        if (plan.sites.empty()) continue;
        const auto blueprint = PadBlueprint(plan, converters);
        base_layout::Rect bounds;
        bool first = true;
        for (const auto* s : blueprint) {
            const auto r = base_layout::RectFromCentre(s->slot.centre, s->slot.footprint, face);
            if (first) { bounds = r; first = false; continue; }
            bounds.minX = std::min(bounds.minX, r.minX); bounds.minZ = std::min(bounds.minZ, r.minZ);
            bounds.maxX = std::max(bounds.maxX, r.maxX); bounds.maxZ = std::max(bounds.maxZ, r.maxZ);
        }
        if (!base_layout::InBounds(bounds, blockingMap.columns, blockingMap.rows)
            || IsAllyLayoutRectBlocked(int2(bounds.minX, bounds.minZ), int2(bounds.maxX, bounds.maxZ))) continue;
        bool neighbour = false;
        for (const auto& start : starts) {
            if (!start.known || start.team == circuit->GetTeamId() || start.allyTeam != circuit->GetAllyTeamId()) continue;
            if (economy_spine::TouchesStart(bounds, start.pos.x, start.pos.z, neighbourClearance)) { neighbour = true; break; }
        }
        if (neighbour) continue;
        int support = 0, reactors = 0, convs = 0;
        for (const auto* s : blueprint) {
            const auto key = std::make_tuple(int(s->family), s->slot.centre.x2, s->slot.centre.z2, face);
            auto [it, inserted] = buildable.try_emplace(key, false);
            if (inserted) it->second = CanReserveBuilding(defs[s->family],
                AIFloat3(s->slot.centre.x2 * 8.f, 0.f, s->slot.centre.z2 * 8.f), face);
            if (!it->second) continue;
            support += s->family == economy_pad::SUPPORT;
            reactors += s->family == economy_pad::REACTOR;
            convs += s->family == economy_pad::CONVERTER;
        }
        if (support < columns * rows || reactors < minReactors) continue;
        const int overlap = economy_spine::ExpansionOverlap(bounds, samples);
        const float travel = economy_spine::DistanceSquared(anchor, home);
        const bool better = best.sites.empty() || reactors > bestReactors
            || (reactors == bestReactors && (convs > bestConverters
            || (convs == bestConverters && (shape < bestShape
            || (shape == bestShape && (overlap < bestOverlap || (overlap == bestOverlap && travel < bestTravel)))))));
        if (!better) continue;
        best = std::move(plan); bestAnchor = anchor;
        bestReactors = reactors; bestConverters = convs; bestShape = shape; bestOverlap = overlap; bestTravel = travel;
    }
    if (best.sites.empty()) {
        circuit->LOG("[Layout][Pad] %s: no plan in %i candidates", name.c_str(), tested);
        return false;
    }
    const auto blueprint = PadBlueprint(best, converters);
    base_layout::Rect bounds;
    bool first = true;
    for (const auto* s : blueprint) {
        const auto r = base_layout::RectFromCentre(s->slot.centre, s->slot.footprint, best.facing);
        if (first) { bounds = r; first = false; continue; }
        bounds.minX = std::min(bounds.minX, r.minX); bounds.minZ = std::min(bounds.minZ, r.minZ);
        bounds.maxX = std::max(bounds.maxX, r.maxX); bounds.maxZ = std::max(bounds.maxZ, r.maxZ);
    }
    const auto centre = base_layout::CentreOf(bounds);
    const int zone = ReserveZone(AIFloat3(centre.x2 * 8.f, 0.f, centre.z2 * 8.f), 0, bounds.Width() * 8.f, bounds.Depth() * 8.f, false);
    if (zone == 0) return false;
    std::array<int,3> groups{nextGroupId++, nextGroupId++, nextGroupId++};
    for (int g : groups) SetLayoutInt("pad.group." + std::to_string(g), 1);
    int held[3] = {0, 0, 0};
    for (const auto* s : blueprint) {
        const AIFloat3 pos(s->slot.centre.x2 * 8.f, 0.f, s->slot.centre.z2 * 8.f);
        const int id = ReserveBuildingEx(defs[s->family], pos, s->slot.facing, 0, groups[s->family], false, true, false, zone, true);
        if (id >= 0) ++held[s->family];
        else if (s->family == economy_pad::SUPPORT) { ReleaseZone(zone); return false; }
    }
    // Headless 12-02 round 2: before any work starts a zone is only a ZONE claim, which allied layouts on higher
    // tiers (AIR, TECH) may overlay; their overlap then killed the pad's turret slots and made every other bay
    // unbuildable (CanActivateZone). The pad is committed at once, as a zone is when its first slot is claimed.
    if (activeLayoutZones.insert(zone).second) {
        layoutInts["native.activeZone." + std::to_string(zone)] = 1;
        ShareZone(zone);
    }
    SetLayoutInt(name + ".zone", zone);
    SetLayoutInt(name + ".support", groups[0]);
    SetLayoutInt(name + ".reactor", groups[1]);
    SetLayoutInt(name + ".converter", groups[2]);
    SetLayoutInt(name + ".facing", best.facing);
    SetLayoutInt(name + ".mirror", best.mirrored ? 1 : 0);
    SetLayoutInt(name + ".columns", best.columns);
    SetLayoutInt(name + ".rows", best.rows);
    SetLayoutInt(name + ".layers", convLayers);
    SetLayoutInt(name + ".minSupport", minSupport);
    SetLayoutInt(name + ".converters", converters);
    SetLayoutInt(name + ".x2", bestAnchor.x2); SetLayoutInt(name + ".z2", bestAnchor.z2);
    SetLayoutInt(name + ".x", bestAnchor.x2 * 8); SetLayoutInt(name + ".z", bestAnchor.z2 * 8);
    // the blueprint's defs, for the overlay's not-yet-held bays (DescribeLayout)
    SetLayoutInt(name + ".defS", nano->GetId()); SetLayoutInt(name + ".defR", reactor->GetId());
    SetLayoutInt(name + ".defC", converter->GetId());
    SetLayoutInt(name + ".minX", bounds.minX); SetLayoutInt(name + ".minZ", bounds.minZ);
    SetLayoutInt(name + ".maxX", bounds.maxX); SetLayoutInt(name + ".maxZ", bounds.maxZ);
    circuit->LOG("[Layout][Pad] %s columns=%i rows=%i facing=%i mirror=%i turrets=%i reactors=%i converters=%i/%i candidates=%i at=(%i,%i)",
        name.c_str(), best.columns, best.rows, best.facing, best.mirrored ? 1 : 0, held[0], held[1], held[2], converters,
        tested, bestAnchor.x2 * 8, bestAnchor.z2 * 8);
    return true;
}

int CTerrainManager::RestoreEconomyPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor,
    CCircuitDef* converter, int budget)
{
    if (!layoutEnabled || nano == nullptr || reactor == nullptr || converter == nullptr || budget <= 0) return 0;
    const int zone = GetLayoutInt(name + ".zone", 0);
    const auto zit = zones.find(zone);
    if (zit == zones.end()) return 0;
    const auto plan = PadPlanFromLayout(*this, name, nano, reactor, converter);
    if (plan.sites.empty()) return 0;
    const std::array<CCircuitDef*, 3> defs{nano, reactor, converter};
    const std::array<int,3> groups{GetLayoutInt(name + ".support", 0), GetLayoutInt(name + ".reactor", 0), GetLayoutInt(name + ".converter", 0)};
    // O(S + B): S <= 84 blueprint sites, at most `budget` (<= 32) engine probes per call
    const auto& bounds = zit->second;
    int restored = 0, probes = 0;
    for (const auto* s : PadBlueprint(plan, GetLayoutInt(name + ".converters", 0))) {
        if (probes >= std::min(budget, 32)) break;
        CCircuitDef* def = defs[s->family];
        AIFloat3 pos(s->slot.centre.x2 * 8.f, 0.f, s->slot.centre.z2 * 8.f);
        pos = Pos2BuildPos(def, pos, s->slot.facing);
        if (FindSlotAt(def, pos) >= 0) continue;   // already held
        int2 a, b;
        if (!ReservationCells(def, pos, s->slot.facing, a, b) || a.x < bounds.c1.x || a.y < bounds.c1.y
            || b.x > bounds.c2.x || b.y > bounds.c2.y || !IsSlotFree(a, b, zone, -1)) continue;
        ++probes;
        if (!IsEngineBuildable(def, pos, s->slot.facing)) continue;
        const int id = ReserveBuildingEx(def, pos, s->slot.facing, 0, groups[s->family], false, true, false, zone, true, true);
        if (id >= 0) ++restored;
    }
    if (restored) circuit->LOG("[Layout][Pad] %s restored=%i blueprint slots", name.c_str(), restored);
    return restored;
}

int CTerrainManager::ReserveInZone(CCircuitDef* def, const AIFloat3& pos, int facing, int zone, int group)
{
    if (!layoutEnabled || def == nullptr || zones.find(zone) == zones.end()) return -1;
    return ReserveBuildingEx(def, pos, facing, 0, group, false, true, false, zone, true);
}

// AIR eco pad v13 (owner 2026-12-04): partial-fit pad search. air_pad::Generate blueprints (a 4 x rows turret block,
// rows minRows..maxRows, twelve reactors flush against it, converters on the edges left) are searched over a grid of
// anchors round the origin (nearest first), largest block first, two turns x two mirror sides. Each blueprint site is
// classed FREE (CanReserveBuilding), CLEARABLE (only friendly structures we may reclaim stand on it: no extractor,
// geo, factory or anything over clearCost metal, which keeps fusions and AFUS) or BLOCKED; blocked sites are dropped
// one by one (the 80% rules of air_pad), so a few rocks, a slope corner or one allied plan no longer reject the pad.
// Allied plans are honoured per site (CanReserveBuilding sees them), never by refusing the whole bounds.
// The chosen sites are stored (name.s<i>) so restore, the script and the reclaim hand-over read one blueprint.
// Zones: one committed zone over the bounds when no allied plan touches them, else one committed zone per site
// (a site with an allied structure on it gets its zone once that structure is gone, in RestoreAirEcoPad).
// Committed zones are seen by every tier: FRONT, TECH and the spam labs keep off the pad; AIR's own unscoped
// placements keep off it too (IsSlotFreeIndexed), only ReserveInZone (transitory eco, the pad itself) may build.
// Cost: synchronous, planning time only; <= candidateLimit (<= 256) blueprints of <= 64 + 24 + 96 sites, one
// memoised classification per distinct site and at most AirPadProbeLimit engine probes in all; no persistent
// cache, no per-frame work. Test: tests/air_pad_test.cpp.
namespace {
constexpr int AirPadProbeLimit = 6000;
constexpr int AirPadMaxSites = 184;
int PackAirPadSite(int family, int fit, int x2, int z2) { return family + 4 * fit + 16 * (x2 + 4096 * z2); }
void UnpackAirPadSite(int v, int& family, int& fit, int& x2, int& z2)
{
    family = v & 3; fit = (v >> 2) & 3;
    const int p = v >> 4;
    x2 = p % 4096; z2 = p / 4096;
}
base_layout::Footprint AirPadFootprint(CCircuitDef* d) { return {d->GetDef()->GetXSize() / 2, d->GetDef()->GetZSize() / 2}; }
} // namespace

// A structure the pad may reclaim: not mobile, not a factory, not an extractor or geo plant, at most clearCost metal
// (wind, solar, T1 converters, light porc, construction turrets; never a fusion or AFUS).
bool CTerrainManager::IsAirPadClearableKind(CCircuitDef* d, float clearCost) const
{
    return d != nullptr && d->GetDef() != nullptr && !d->IsMobile() && !d->IsBuilder() && d->GetExtractsM() <= 0.f
        && !d->GetDef()->IsNeedGeo() && d->GetCostM() <= clearCost;
}

bool CTerrainManager::IsAirPadSiteClearable(CCircuitDef* cdef, const AIFloat3& position, int facing, float clearCost)
{
    if (cdef == nullptr || clearCost <= 0.f) return false;
    const AIFloat3 pos = Pos2BuildPos(cdef, position, facing);
    int2 c1, c2;
    if (!ReservationCells(cdef, pos, facing, c1, c2)) return false;
    for (int z = c1.y; z < c2.y; ++z) for (int x = c1.x; x < c2.x; ++x)
        if (!blockingMap.IsInBounds(x, z) || blockingMap.IsResourceSite(x, z)) return false;
    const float radius = std::max(c2.x - c1.x, c2.y - c1.y) * SQUARE_SIZE * 2.f + 96.f;
    const int frame = circuit->GetLastFrame();
    std::vector<int> own;
    bool ally = false;
    for (int id : circuit->GetCallback()->GetFriendlyUnitIdsIn(pos, radius, false)) {
        CAllyUnit* u = circuit->GetFriendlyUnit(id);
        if (u == nullptr || u->GetCircuitDef() == nullptr || u->GetCircuitDef()->IsMobile()) continue;
        const int f = u->GetUnit()->GetBuildingFacing();
        int2 a, b;
        if (!ReservationCells(u->GetCircuitDef(), u->GetPos(frame) + u->GetCircuitDef()->GetMidPosOffset(f), f, a, b)
            || a.x >= c2.x || c1.x >= b.x || a.y >= c2.y || c1.y >= b.y) continue;
        if (!IsAirPadClearableKind(u->GetCircuitDef(), clearCost)) return false;
        if (u->GetUnit()->GetTeam() == circuit->GetTeamId()) own.push_back(id); else ally = true;
    }
    if (own.empty() && !ally) return false;   // terrain, a plan or a reservation: nothing to reclaim
    std::string allyDefs;
    return ClearedReserveBlock(cdef, pos, facing, own, ally, allyDefs).empty() && CanBeBuiltAt(cdef, pos);
}

bool CTerrainManager::PlanAirEcoPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor,
    CCircuitDef* converter, const AIFloat3& origin, int initialFacing, int minRows, int maxRows, int reactors,
    int converters, int candidateLimit, float searchRadius, float neighbourClearance, float clearCost, int reactorLead,
    int converterLead)
{
    SSlowCall slow("PlanAirEcoPad", circuit);
    if (!layoutEnabled || nano == nullptr || reactor == nullptr || converter == nullptr
        || !base_layout::IsFacingValid(initialFacing)) return false;
    if (GetLayoutInt(name + ".zone", 0) > 0) return true;
    maxRows = std::clamp(maxRows, 4, 16);
    minRows = std::clamp(minRows, 4, maxRows);
    candidateLimit = std::clamp(candidateLimit, 1, 256);
    searchRadius = std::clamp(searchRadius, 0.f, 1536.f);
    neighbourClearance = std::clamp(neighbourClearance, 0.f, 512.f);
    const std::array<CCircuitDef*, 3> defs{nano, reactor, converter};
    air_pad::Params params;
    params.nano = AirPadFootprint(nano); params.reactor = AirPadFootprint(reactor); params.converter = AirPadFootprint(converter);
    params.columns = 4;
    params.reactors = std::clamp(reactors, 1, 24);
    params.converters = std::clamp(converters, 0, 96);
    params.reach = nano->GetBuildDistance();
    // Anchors: a 5 x 5 grid at half the search radius, inside the radius, nearest first.
    const base_layout::Point home{int(std::lround(origin.x / 8.f)), int(std::lround(origin.z / 8.f))};
    std::vector<base_layout::Point> anchors;
    const float step = searchRadius / 2.f;
    for (int j = -2; j <= 2; ++j) for (int i = -2; i <= 2; ++i) {
        if (i * i + j * j > 5 || (step <= 0.f && (i != 0 || j != 0))) continue;
        anchors.push_back({int(std::lround((origin.x + i * step) / 16.f)) * 2, int(std::lround((origin.z + j * step) / 16.f)) * 2});
    }
    std::stable_sort(anchors.begin(), anchors.end(), [&](const base_layout::Point& a, const base_layout::Point& b) {
        return air_pad::DistanceSquared(a, home) < air_pad::DistanceSquared(b, home);
    });
    const auto& starts = circuit->GetSetupManager()->GetScriptTeams();
    std::map<std::tuple<int,int,int,int>, air_pad::Fit> memo;   // this transaction only
    int probes = 0, tested = 0;
    air_pad::Plan best;
    air_pad::Rank bestRank;
    base_layout::Point bestAnchor;
    bool done = false;
    for (const auto& anchor : anchors) {
        for (int rows = maxRows / 2 * 2; rows >= minRows && !done; rows -= 2) {
            for (int orient = 0; orient < 4 && !done; ++orient) {
                if (tested >= candidateLimit || probes >= AirPadProbeLimit) { done = true; break; }
                ++tested;
                const int face = (initialFacing + orient / 2) % 4;
                const bool mirror = (orient & 1) != 0;
                params.rows = rows;
                auto classify = [&](air_pad::Family f, const base_layout::Slot& s) {
                    const auto key = std::make_tuple(int(f), s.centre.x2, s.centre.z2, face);
                    auto it = memo.find(key);
                    if (it != memo.end()) return it->second;
                    ++probes;
                    const AIFloat3 pos(s.centre.x2 * 8.f, 0.f, s.centre.z2 * 8.f);
                    air_pad::Fit fit = air_pad::BLOCKED;
                    if (CanReserveBuilding(defs[f], pos, face)) fit = air_pad::FREE;
                    else if (IsAirPadSiteClearable(defs[f], pos, face, clearCost)) fit = air_pad::CLEARABLE;
                    memo.emplace(key, fit);
                    return fit;
                };
                auto plan = air_pad::Generate(anchor, face, mirror, params, classify);
                if (!plan.accepted || !base_layout::InBounds(plan.bounds, blockingMap.columns, blockingMap.rows)) continue;
                bool neighbour = false;
                for (const auto& start : starts) {
                    if (!start.known || start.team == circuit->GetTeamId() || start.allyTeam != circuit->GetAllyTeamId()) continue;
                    if (economy_spine::TouchesStart(plan.bounds, start.pos.x, start.pos.z, neighbourClearance)) { neighbour = true; break; }
                }
                if (neighbour) continue;
                const auto rank = air_pad::RankOf(plan, air_pad::DistanceSquared(anchor, home));
                if (best.accepted && !air_pad::Better(rank, bestRank)) continue;
                best = std::move(plan); bestRank = rank; bestAnchor = anchor;
                // a whole largest block with every reactor and converter and nothing to clear cannot be beaten
                // by anything farther away
                if (rows == maxRows / 2 * 2 && best.turrets == best.turretsPlanned && best.reactors == params.reactors
                    && best.converters == params.converters && best.clearable == 0) done = true;
            }
        }
        if (done) break;
    }
    if (!best.accepted) {
        circuit->LOG("[Layout][AirPad] %s: no plan in %i candidates (%i probes)", name.c_str(), tested, probes);
        return false;
    }
    if (int(best.sites.size()) > AirPadMaxSites) best.sites.resize(AirPadMaxSites);
    std::array<int,3> groups{nextGroupId++, nextGroupId++, nextGroupId++};
    for (int g : groups) SetLayoutInt("pad.group." + std::to_string(g), 1);
    // Zones: the bounds when nothing allied touches them, else one per run of sites.
    std::vector<int> made;
    auto commit = [&](int zone) {
        if (activeLayoutZones.insert(zone).second) {
            layoutInts["native.activeZone." + std::to_string(zone)] = 1;
            ShareZone(zone);
        }
        made.push_back(zone);
    };
    const auto centre = base_layout::CentreOf(best.bounds);
    const int whole = IsAllyLayoutRectBlocked(int2(best.bounds.minX, best.bounds.minZ), int2(best.bounds.maxX, best.bounds.maxZ))
        ? 0 : ReserveZone(AIFloat3(centre.x2 * 8.f, 0.f, centre.z2 * 8.f), 0, best.bounds.Width() * 8.f, best.bounds.Depth() * 8.f, false);
    if (whole != 0) commit(whole);
    // An allied entry touches the bounds: hold runs of consecutive sites (the planner emits them block by block)
    // under one zone each, grown while the run's rect stays clear of allies and tight (area <= 2x its sites),
    // instead of one zone per site (Glitters 2026-12-04: 71 zones for one pad).
    std::vector<int> siteZone(best.sites.size(), whole);
    if (whole == 0) {
        auto rectOf = [&](size_t k) { return base_layout::RectFromCentre(best.sites[k].slot.centre, best.sites[k].slot.footprint, best.facing); };
        auto area = [](const base_layout::Rect& r) { return r.Width() * r.Depth(); };
        for (size_t i = 0; i < best.sites.size();) {
            base_layout::Rect run = rectOf(i);
            if (IsAllyLayoutRectBlocked(int2(run.minX, run.minZ), int2(run.maxX, run.maxZ))) { ++i; continue; }
            int sum = area(run);
            size_t j = i + 1;
            for (; j < best.sites.size() && j - i < 24; ++j) {
                const auto r = rectOf(j);
                const base_layout::Rect u{std::min(run.minX, r.minX), std::min(run.minZ, r.minZ), std::max(run.maxX, r.maxX), std::max(run.maxZ, r.maxZ)};
                if (area(u) > 2 * (sum + area(r)) || IsAllyLayoutRectBlocked(int2(u.minX, u.minZ), int2(u.maxX, u.maxZ))) break;
                run = u;
                sum += area(r);
            }
            const auto c = base_layout::CentreOf(run);
            const int zone = ReserveZone(AIFloat3(c.x2 * 8.f, 0.f, c.z2 * 8.f), 0, run.Width() * 8.f, run.Depth() * 8.f, false);
            if (zone != 0) {
                commit(zone);
                for (size_t k = i; k < j; ++k) siteZone[k] = zone;
            }
            i = j;
        }
    }
    int held[3] = {0, 0, 0}, deferred = 0;
    for (size_t i = 0; i < best.sites.size(); ++i) {
        const auto& s = best.sites[i];
        SetLayoutInt(name + ".s" + std::to_string(i), PackAirPadSite(int(s.family), int(s.fit), s.slot.centre.x2, s.slot.centre.z2));
        const int zone = siteZone[i];
        if (zone == 0) { ++deferred; continue; }   // an allied structure stands there: RestoreAirEcoPad
        SetLayoutInt(name + ".sz" + std::to_string(i), zone);
        if (s.fit != air_pad::FREE) continue;   // clearable: reserved once its blockers are reclaimed
        // Reactor and converter bays are held only `lead` ahead of construction: the rest of the pad's ground stays
        // open (inside the zone) for AIR's transitory wind, solar and T1 converters, which are reclaimed and replaced
        // bay by bay (RestoreAirEcoPad). Turret sites are all held at once.
        if ((s.family == air_pad::REACTOR && held[1] >= reactorLead) || (s.family == air_pad::CONVERTER && held[2] >= converterLead)) continue;
        const AIFloat3 pos(s.slot.centre.x2 * 8.f, 0.f, s.slot.centre.z2 * 8.f);
        if (ReserveBuildingEx(defs[s.family], pos, s.slot.facing, 0, groups[s.family], false, true, false, zone, true) >= 0)
            ++held[s.family];
    }
    if (made.empty()) {
        circuit->LOG("[Layout][AirPad] %s: no zone could be held", name.c_str());
        return false;
    }
    SetLayoutInt(name + ".zone", made.front());
    SetLayoutInt(name + ".zones", int(made.size()));
    SetLayoutInt(name + ".sites", int(best.sites.size()));
    SetLayoutInt(name + ".support", groups[0]);
    SetLayoutInt(name + ".reactor", groups[1]);
    SetLayoutInt(name + ".converter", groups[2]);
    SetLayoutInt(name + ".facing", best.facing);
    SetLayoutInt(name + ".mirror", best.mirrored ? 1 : 0);
    SetLayoutInt(name + ".columns", best.columns);
    SetLayoutInt(name + ".rows", best.rows);
    SetLayoutInt(name + ".x2", bestAnchor.x2); SetLayoutInt(name + ".z2", bestAnchor.z2);
    SetLayoutInt(name + ".x", bestAnchor.x2 * 8); SetLayoutInt(name + ".z", bestAnchor.z2 * 8);
    SetLayoutInt(name + ".minX", best.bounds.minX); SetLayoutInt(name + ".minZ", best.bounds.minZ);
    SetLayoutInt(name + ".maxX", best.bounds.maxX); SetLayoutInt(name + ".maxZ", best.bounds.maxZ);
    circuit->LOG("[Layout][AirPad] %s %ix%i facing=%i mirror=%i turrets=%i/%i reactors=%i converters=%i clearable=%i "
        "held=%i/%i/%i zones=%i deferred=%i candidates=%i probes=%i at=(%i,%i)",
        name.c_str(), best.columns, best.rows, best.facing, best.mirrored ? 1 : 0, best.turrets, best.turretsPlanned,
        best.reactors, best.converters, best.clearable, held[0], held[1], held[2], int(made.size()), deferred, tested, probes,
        bestAnchor.x2 * 8, bestAnchor.z2 * 8);
    return true;
}

// Blueprint site i of an AIR pad: family (0 turret, 1 reactor, 2 converter) + 4 when it was clearable at planning
// time, its centre in pos, the pad slot holding it (-1 none) and its zone (0 none yet); -1 past the end. O(log S).
int CTerrainManager::AirEcoPadSite(const std::string& name, int index, AIFloat3& pos, int& slot, int& zone,
    CCircuitDef* def)
{
    slot = -1; zone = 0;
    if (index < 0 || index >= GetLayoutInt(name + ".sites", 0)) return -1;
    const int v = GetLayoutInt(name + ".s" + std::to_string(index), -1);
    if (v < 0) return -1;
    int family, fit, x2, z2;
    UnpackAirPadSite(v, family, fit, x2, z2);
    pos = AIFloat3(x2 * 8.f, 0.f, z2 * 8.f);
    zone = GetLayoutInt(name + ".sz" + std::to_string(index), 0);
    if (zone != 0 && zones.find(zone) == zones.end()) zone = 0;
    if (def != nullptr) slot = FindSlotAt(def, Pos2BuildPos(def, pos, GetLayoutInt(name + ".facing", 0)));
    return family + (fit == air_pad::CLEARABLE ? 4 : 0);
}

// Re-reserves blueprint sites that hold no slot: a deferred site zone is taken once nothing allied stands there,
// a site whose transitory eco or allied blocker was reclaimed is reserved once the engine accepts it.
// O(S) layout reads, at most min(budget, 32) engine probes per call.
int CTerrainManager::RestoreAirEcoPad(const std::string& name, CCircuitDef* nano, CCircuitDef* reactor,
    CCircuitDef* converter, int budget, int reactorLead, int converterLead)
{
    if (!layoutEnabled || nano == nullptr || reactor == nullptr || converter == nullptr || budget <= 0) return 0;
    const int sites = GetLayoutInt(name + ".sites", 0);
    if (sites <= 0 || GetLayoutInt(name + ".zone", 0) <= 0) return 0;
    const std::array<CCircuitDef*, 3> defs{nano, reactor, converter};
    const std::array<int,3> groups{GetLayoutInt(name + ".support", 0), GetLayoutInt(name + ".reactor", 0), GetLayoutInt(name + ".converter", 0)};
    const int facing = GetLayoutInt(name + ".facing", 0);
    // Free (held, unbuilt) bays per family: a reactor or converter bay is taken only while fewer than its lead wait.
    std::array<int,3> lead{1 << 20, std::max(0, reactorLead), std::max(0, converterLead)}, waiting{0, 0, 0};
    std::vector<int> open;   // site indices without a slot, in priority order
    for (int i = 0; i < sites; ++i) {
        const int v = GetLayoutInt(name + ".s" + std::to_string(i), -1);
        if (v < 0) continue;
        int family, fit, x2, z2;
        UnpackAirPadSite(v, family, fit, x2, z2);
        CCircuitDef* def = defs[family];
        const int id = FindSlotAt(def, Pos2BuildPos(def, AIFloat3(x2 * 8.f, 0.f, z2 * 8.f), facing));
        if (id < 0) { open.push_back(i); continue; }
        const auto rit = reservations.find(id);
        if (rit != reservations.end() && rit->second.unitId == 0 && !rit->second.consumed) ++waiting[family];
    }
    int restored = 0, probes = 0;
    for (int i : open) {
        if (probes >= std::min(budget, 32)) break;
        const int v = GetLayoutInt(name + ".s" + std::to_string(i), -1);
        int family, fit, x2, z2;
        UnpackAirPadSite(v, family, fit, x2, z2);
        if (waiting[family] >= lead[family]) continue;
        CCircuitDef* def = defs[family];
        const AIFloat3 pos = Pos2BuildPos(def, AIFloat3(x2 * 8.f, 0.f, z2 * 8.f), facing);
        int2 a, b;
        if (!ReservationCells(def, pos, facing, a, b)) continue;
        const std::string zkey = name + ".sz" + std::to_string(i);
        int zone = GetLayoutInt(zkey, 0);
        if (zone == 0 || zones.find(zone) == zones.end()) {
            ++probes;
            if (IsAllyLayoutRectBlocked(a, b)) continue;
            zone = ReserveZone(AIFloat3(x2 * 8.f, 0.f, z2 * 8.f), 0, (b.x - a.x) * 8.f, (b.y - a.y) * 8.f, false);
            if (zone == 0) continue;
            if (activeLayoutZones.insert(zone).second) {
                layoutInts["native.activeZone." + std::to_string(zone)] = 1;
                ShareZone(zone);
            }
            SetLayoutInt(zkey, zone);
            SetLayoutInt(name + ".zones", GetLayoutInt(name + ".zones", 0) + 1);
        }
        if (!IsSlotFree(a, b, zone, -1)) continue;
        ++probes;
        if (!IsEngineBuildable(def, pos, facing)) continue;
        if (ReserveBuildingEx(def, pos, facing, 0, groups[family], false, true, false, zone, true, true) >= 0) {
            ++restored; ++waiting[family];
        }
    }
    if (restored) circuit->LOG("[Layout][AirPad] %s restored=%i blueprint slots", name.c_str(), restored);
    return restored;
}

int CTerrainManager::ReserveZone(const AIFloat3& centre, int facing, float halfAcross, float halfAlong, bool corridor)
{
	return ReserveZoneMasked(centre,facing,halfAcross,halfAlong,corridor,static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL));
}

int CTerrainManager::ReserveClearingZone(const AIFloat3& centre, int facing, float halfAcross, float halfAlong)
{
    return ReserveZoneMasked(centre, facing, halfAcross, halfAlong, false,
        static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL), false, true);
}

int CTerrainManager::ReserveClearingBuilding(CCircuitDef* def, const AIFloat3& position, int facing, int zone)
{
    const auto it = zones.find(zone);
    if (it == zones.end() || GetLayoutInt("native.clearingZone." + std::to_string(zone), 0) == 0
        || def == nullptr || facing < 0 || facing > 3) return -1;
    const auto pos = Pos2BuildPos(def, position, facing);
    int2 a, b;
    if (!ReservationCells(def, pos, facing, a, b) || a.x < it->second.c1.x || a.y < it->second.c1.y
        || b.x > it->second.c2.x || b.y > it->second.c2.y || !IsEngineBuildable(def, pos, facing)) return -1;
    return ReserveBuildingEx(def, pos, facing, 0, 0, true, false, false, zone, true);
}

int CTerrainManager::ReserveZoneAroundAllies(const AIFloat3& centre, int facing, float halfAcross, float halfAlong)
{
	return ReserveZoneMasked(centre, facing, halfAcross, halfAlong, false,
		static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL), true);
}

int CTerrainManager::ReserveZoneMasked(const AIFloat3& centre, int facing, float halfAcross, float halfAlong,
	bool corridor, SBlockingMap::SM blockingMask, bool allyHoles, bool clearing)
{
	SSlowCall slow("ReserveZone", circuit);
	if (!layoutEnabled) {
		return 0;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	if (zoneMap.size() != blockingMap.grid.size()) {
		zoneMap.assign(blockingMap.grid.size(), 0);
	}
	int2 c1, c2;
	if (!RectCells(centre, facing, halfAcross, halfAlong, c1, c2)) {
		circuit->LOG("RESERVE: %s refused at (%.0f, %.0f): off map", corridor ? "corridor" : "zone", centre.x, centre.z);
		return 0;
	}
	// A rectangle touching any teammate's reservation is refused whole. With
	// allyHoles (D-343, SEA on shared coasts) it is first shrunk, edge by edge,
	// until it touches none: the zone is shared with allies as one rectangle,
	// so it must never cover their ground (INV-088). Each step moves every
	// edge whose strip holds allied cells inward by one cell, or all four when
	// only the interior does. At most min(w, h) / 2 steps; each step costs one
	// page-indexed overlap test per edge.
	if (allyHoles && (circuit->GetAllyTeam() != nullptr)) {
		while ((c1.x < c2.x) && (c1.y < c2.y) && IsAllyLayoutRectBlocked(c1, c2)) {
			const bool west = IsAllyLayoutRectBlocked(c1, int2(c1.x + 1, c2.y));
			const bool east = IsAllyLayoutRectBlocked(int2(c2.x - 1, c1.y), c2);
			const bool north = IsAllyLayoutRectBlocked(c1, int2(c2.x, c1.y + 1));
			const bool south = IsAllyLayoutRectBlocked(int2(c1.x, c2.y - 1), c2);
			const bool any = west || east || north || south;
			if (west || !any) ++c1.x;
			if (east || !any) --c2.x;
			if (north || !any) ++c1.y;
			if (south || !any) --c2.y;
		}
		if ((c1.x >= c2.x) || (c1.y >= c2.y)) return 0;
	}
	if (clearing ? !circuit->GetAllyTeam()->GetLayoutReservations().CanClear({c1.x,c1.y,c2.x,c2.y})
                 : IsAllyLayoutRectBlocked(c1, c2)) return 0;
    // A later district from this owner must not take the clearing rectangle.
    for (int lease : clearingZones) {
        const auto it = zones.find(lease);
        if (it != zones.end() && allied_layout::Rect{c1.x,c1.y,c2.x,c2.y}.Overlaps(
            {it->second.c1.x,it->second.c1.y,it->second.c2.x,it->second.c2.y})) return 0;
    }
    if (FactoryCorridorBlocked(c1,c2)) return 0;
    // Keep immutable resource sites as holes, even when their surrounding
    // envelope is shared with allies. IsAllyLayoutBlocked admits only the
    // matching resource building on the whole protected plot; IsSlotFree and
    // the ordinary placement predicate still reject all unrelated buildings.

	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	const int id = nextZoneId++;
	int cells = 0;
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			if (blockingMap.IsBlocked(x, z, blockingMask)) {
				continue;  // a hole: a mex, a structure, another plan's ground
			}
			blockingMap.AddReservationUnderlay(x, z, all);
			zoneMap[z * blockingMap.columns + x] = id;
			++cells;
		}
	}
	const int total = (c2.x - c1.x) * (c2.y - c1.y);
	circuit->LOG("RESERVE: %s %i at (%.0f, %.0f) facing %i, %ix%i cells: %i of %i held",
			corridor ? "corridor" : "zone", id, centre.x, centre.z, facing, c2.x - c1.x, c2.y - c1.y, cells, total);
	if (cells == 0 && !clearing) {
		--nextZoneId;
		return 0;
	}
	zones[id] = SZone{id, c1, c2, corridor, cells};
    if (clearing) {
        layoutInts["native.clearingZone." + std::to_string(id)] = 1;
        layoutInts["native.activeZone." + std::to_string(id)] = 1;
    }
	ShareZone(id);
	return id;
}

int CTerrainManager::ReserveExitCone(CCircuitUnit* factory, float length, float margin)
{
	if (!layoutEnabled || (factory == nullptr) || (factory->GetCircuitDef()->GetDef() == nullptr)) {
		return 0;
	}
	CCircuitDef* facDef = factory->GetCircuitDef();
	const int facing = factory->GetUnit()->GetBuildingFacing();
	const AIFloat3 pos = factory->GetPos(circuit->GetLastFrame()) + facDef->GetMidPosOffset(facing);
	UnitDef* unitDef = facDef->GetDef();
	const float width = (unitDef->GetXSize() / 2) * (SQUARE_SIZE * 2);
	const float depth = (unitDef->GetZSize() / 2) * (SQUARE_SIZE * 2);
	AIFloat3 fwd;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: fwd = AIFloat3(0.f, 0.f, 1.f);  break;
		case UNIT_FACING_EAST:  fwd = AIFloat3(1.f, 0.f, 0.f);  break;
		case UNIT_FACING_NORTH: fwd = AIFloat3(0.f, 0.f, -1.f); break;
		case UNIT_FACING_WEST:  fwd = AIFloat3(-1.f, 0.f, 0.f); break;
	}
	const AIFloat3 centre = pos + fwd * (depth * 0.5f + length * 0.5f);
	return ReserveZone(centre, facing, width * 0.5f + margin, length * 0.5f, true);
}

void CTerrainManager::ReleaseZone(int id)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	auto it = zones.find(id);
	if (it == zones.end()) {
		return;
	}
	if (GetLayoutInt("native.route." + std::to_string(id) + ".n", 0) > 0) {
		ReleaseEscapeRoute(id);  // a berth's exit owns its escape route zones
		it = zones.find(id);
		if (it == zones.end()) return;
	}
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		if (kv.second.zone == id) {
			ids.push_back(kv.first);
		}
	}
	for (int rid : ids) {
		// Scoped slots can occupy former structure holes with no zone underlay.
        // Release normally so those exact cells do not remain RESERVED forever.
        ReleaseReservation(rid);
	}
	const SZone& zn = it->second;
	for (int z = zn.c1.y; z < zn.c2.y; ++z) {
		for (int x = zn.c1.x; x < zn.c2.x; ++x) {
			const int i = z * blockingMap.columns + x;
			if (zoneMap[i] != id) {
				continue;
			}
			zoneMap[i] = 0;
			blockingMap.DelReservationUnderlay(x, z);
		}
	}
	circuit->LOG("RESERVE: %s %i released", zn.corridor ? "corridor" : "zone", id);
	circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::ZONE, id);
	circuit->GetAllyTeam()->GetLayoutReservations().Erase(circuit->GetTeamId(), allied_layout::Reservations::EXIT, id);
	localReservations.EraseZone(it->first);
    layoutInts.erase("native.activeZone." + std::to_string(id));
    activeLayoutZones.erase(id);
    clearingZones.erase(id);
    layoutInts.erase("native.clearingZone." + std::to_string(id));
	zones.erase(it);
}

bool CTerrainManager::IsZoneClear(int id) const
{
	auto it = zones.find(id);
	if (it == zones.end()) {
		return false;
	}
	const SZone& zn = it->second;
	for (int z = zn.c1.y; z < zn.c2.y; ++z) {
		for (int x = zn.c1.x; x < zn.c2.x; ++x) {
			if ((zoneMap[z * blockingMap.columns + x] == id) && blockingMap.IsStruct(x, z) && !blockingMap.IsReserved(x, z)) {
				return false;
			}
		}
	}
	return true;
}

int CTerrainManager::LayBand(int zone, CCircuitDef* cdef, const AIFloat3& frontCentre, int facing, int cols, int rows, int gap,
		bool armed, bool anyReach, bool tenant, int group)
{
	SSlowCall slow("LayBand", circuit);
	auto it = zones.find(zone);
	if ((it == zones.end()) || it->second.corridor) {
		return 0;
	}
	return ReserveGridEx(cdef, frontCentre, facing, cols, rows, gap, 0, armed, anyReach, tenant, zone, group);
}

void CTerrainManager::ArmGroup(int group, bool armed)
{
	if (group == 0) {
		return;
	}
	int n = 0;
	for (auto& kv : reservations) {
		if ((kv.second.group == group) && (kv.second.armed != armed)) {
			kv.second.armed = armed;
			++n;
		}
	}
	if (n > 0) {
		circuit->LOG("RESERVE: group %i %s (%i slots)", group, armed ? "armed" : "held", n);
	}
}

void CTerrainManager::ReleaseUnconsumed(int group)
{
	if (group == 0) {
		return;
	}
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		if ((kv.second.group == group) && !kv.second.consumed && !kv.second.claimed) {
			ids.push_back(kv.first);
		}
	}
	for (int id : ids) {
		ReleaseReservation(id);
	}
	if (!ids.empty()) {
		circuit->LOG("RESERVE: group %i: %i unserved slots released", group, (int)ids.size());
	}
}

int CTerrainManager::GetGroupCount(int group, bool unconsumedOnly) const
{
	int count = 0;
	for (const auto& kv : reservations) {
		if ((kv.second.group == group) && (!unconsumedOnly || (!kv.second.consumed && (kv.second.serveFails < kDeadSlotFails)))) {
			++count;
		}
	}
	return count;
}

int CTerrainManager::NextSlot(int group, const AIFloat3& anchor) const
{
	int best = -1;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.group != group) || r.consumed || !r.armed || (r.serveFails >= kDeadSlotFails)) {
			continue;
		}
		const float sq = anchor.SqDistance2D(r.pos);
		if (sq < bestSq) {
			bestSq = sq;
			best = r.id;
		}
	}
	return best;
}

int CTerrainManager::NextBuilt(int group, const AIFloat3& anchor) const
{
	int best = -1;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.group != group) || (r.unitId == 0)) {
			continue;
		}
		const float sq = anchor.SqDistance2D(r.pos);
		if (sq < bestSq) {
			bestSq = sq;
			best = r.id;
		}
	}
	return best;
}

static constexpr int PACK_NEAR_POINT_TRIES = 2000;

AIFloat3 CTerrainManager::PackNearPoint(CCircuitDef* cdef, const AIFloat3& pos, float radius, int facing, TerrainPredicate& predicate)
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return -RgtVector;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	UnitDef* unitDef = cdef->GetDef();
	const int dx = (((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	const int dz = (((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	if ((dx <= 0) || (dz <= 0)) {
		return -RgtVector;
	}
	// A def with a block mask (a factory's yard) needs that much free ground;
	// only the footprint is reserved.
	int mx = dx, mz = dz;
	auto search = blockInfos.find(cdef->GetId());
	if (search != blockInfos.end()) {
		mx = std::max(mx, search->second->GetXSize());
		mz = std::max(mz, search->second->GetZSize());
	}
	const float cell = SQUARE_SIZE * 2;
	const float half = base_layout::HALF_CELL_ELMOS;
	const int r = std::max(1, int(std::ceil(std::max(0.f, radius) / cell)));
	const int cx0 = int(pos.x / cell) - r, cx1 = int(pos.x / cell) + r;
	const int cz0 = int(pos.z / cell) - r, cz1 = int(pos.z / cell) + r;
	struct SCand { AIFloat3 pos; float sq; };
	std::vector<SCand> cands;
	const float radiusSq = SQUARE(std::max(radius, cell));
	for (int cz = std::max(0, cz0); cz + dz <= blockingMap.rows && cz <= cz1; ++cz) {
		for (int cx = std::max(0, cx0); cx + dx <= blockingMap.columns && cx <= cx1; ++cx) {
			const AIFloat3 p((2 * cx + dx) * half, 0.f, (2 * cz + dz) * half);
			const float sq = p.SqDistance2D(pos);
			if (sq > radiusSq) {
				continue;
			}
			const int ox = (mx - dx) / 2, oz = (mz - dz) / 2;
			const int2 m1(std::max(0, cx - ox), std::max(0, cz - oz));
			const int2 m2(std::min(blockingMap.columns, cx - ox + mx), std::min(blockingMap.rows, cz - oz + mz));
			if (!IsReservationFree(m1, m2)) {
				continue;
			}
			cands.push_back(SCand{p, sq});
		}
	}
	std::sort(cands.begin(), cands.end(), [](const SCand& a, const SCand& b) { return a.sq < b.sq; });
	CMap* map = circuit->GetMap();
	int tried = 0;
	for (const SCand& c : cands) {
		if (++tried > PACK_NEAR_POINT_TRIES) {  // D-121: was 400 (Tundra: the 400 nearest free cells were all slopes)
			break;
		}
		AIFloat3 p = c.pos;
		p.y = map->GetElevationAt(p.x, p.z);
		if (!CanBeBuiltAt(cdef, p) || !map->IsPossibleToBuildAt(unitDef, p, facing) || !predicate(p)) {
			continue;
		}
		if (!cdef->IsMobile() && cdef->IsBuilder() && !IsExitClear(cdef, p, facing, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN)) {
			continue;  // D-074
		}
		const int id = ReserveBuildingEx(cdef, p, facing, 0, 0, true, true, false, 0, true);
		if (id < 0) {
			continue;
		}
		// Served at once, like a planned slot: the task takes the id and the
		// registry forgets it when the structure stands.
		auto it = reservations.find(id);
		int2 c1, c2;
		if ((it != reservations.end()) && ReservationCells(cdef, it->second.pos, it->second.facing, c1, c2)) {
			UnmarkSlot(c1, c2);
			it->second.consumed = true;
			it->second.claimed = true;
            ShareSlot(id);
			lastReservedId = id;
			lastReservedFacing = it->second.facing;
			circuit->LOG("RESERVE: packed %s near (%.0f, %.0f) at (%.0f, %.0f), %.0f away (id %i, %i candidates)",
					unitDef->GetName(), pos.x, pos.z, it->second.pos.x, it->second.pos.z, std::sqrt(c.sq), id, int(cands.size()));
			return it->second.pos;
		}
	}
	circuit->LOG("RESERVE: no site for %s within %.0f of (%.0f, %.0f) (%i candidates, %i tried)",
			unitDef->GetName(), radius, pos.x, pos.z, int(cands.size()), tried);
	return -RgtVector;
}

AIFloat3 CTerrainManager::FindDropSpot(CCircuitUnit* cargo, const AIFloat3& around, float maxRadius,
		const std::vector<AIFloat3>& avoid, float avoidRadius, float maxSurfaceThreat, float maxAirThreat, bool walkOnly)
{
	if (cargo == nullptr) {
		return -RgtVector;
	}
	// walkOnly: a unit walking out of the way may stand on planned ground
	const SBlockingMap::SM solid = walkOnly
			? static_cast<SBlockingMap::SM>(static_cast<unsigned short>(SBlockingMap::StructMask::ALL)
				& ~static_cast<unsigned short>(SBlockingMap::StructMask::RESERVED))
			: static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	CMap* map = circuit->GetMap();
	SMobileType* cargoMove = GetMobileTypeById(cargo->GetCircuitDef()->GetMobileId());
	std::vector<layout_rank::Pt> refused;  // D-091 via D-094
	for (const AIFloat3& q : avoid) {
		refused.push_back(ToPt(q));
	}
	// rings every 32 elmos, 16 bearings a ring: the nearest acceptable point wins
	for (const layout_rank::Pt& rp : layout_rank::RingOrder(ToPt(around), maxRadius, 32.f, 16)) {
		{
			AIFloat3 p(rp.x, 0.f, rp.z);
			CorrectPosition(p);
			p.y = map->GetElevationAt(p.x, p.z);
			if ((maxSurfaceThreat >= 0.f && circuit->GetThreatMap()->GetSurfThreatAtPos(p) > maxSurfaceThreat)
					|| (maxAirThreat >= 0.f && circuit->GetThreatMap()->GetAirThreatAtPos(p) > maxAirThreat)) {
				continue;
			}
			if (!layout_rank::ClearOf(ToPt(p), refused, avoidRadius)) {
				continue;
			}
			// the cell and its neighbours free of structures and reservations (a
			// unit set down needs room; the engine refused spots between buildings)
			const int cx = int(p.x) / (SQUARE_SIZE * 2), cz = int(p.z) / (SQUARE_SIZE * 2);
			bool blocked = false;
			for (int dz = -1; dz <= 1 && !blocked; ++dz) {
				for (int dx = -1; dx <= 1 && !blocked; ++dx) {
					if (!blockingMap.IsInBounds(cx + dx, cz + dz) || blockingMap.IsBlocked(cx + dx, cz + dz, solid)) {
						blocked = true;
					}
				}
			}
			if (blocked) {
				continue;
			}
			// A ferry can cross disconnected land areas. Test standing room for
			// the cargo's move type, not reachability from its pre-flight area.
			const int sector = GetSectorIndex(p);
			if (!terrainData->IsSectorValid(sector)
					|| (cargoMove != nullptr && cargoMove->sector[sector].area == nullptr)) {
				continue;
			}
			if (!cargo->GetCircuitDef()->IsAbleToSwim() && !cargo->GetCircuitDef()->IsAmphibious() && (p.y < 0.f)) {
				continue;  // a land unit is not set down in water
			}
			// 12-02 (Nuclear Winter test: every area unload near the drop was refused
			// at once): the engine's own test for where this unit can stand - slope
			// for its move type, cliffs, buildings - the one a transport unload uses
			if (!map->IsPossibleToBuildAt(cargo->GetCircuitDef()->GetDef(), p, UNIT_NO_FACING)) {
				continue;
			}
			return p;
		}
	}
	return -RgtVector;
}

namespace {
// A factory's yard: footprint plus the lane in front of its door. dx/dz the door
// direction, hx/hz half sizes after facing (CFactoryManager::ClearYards' box).
struct SYardBox {
	float x1, x2, z1, z2, hx, hz, dx, dz;
};
SYardBox YardBoxOf(CCircuitUnit* factory, const AIFloat3& fp)
{
	UnitDef* def = factory->GetCircuitDef()->GetDef();
	const int facing = factory->GetUnit()->GetBuildingFacing();
	float hx = def->GetXSize() * SQUARE_SIZE * 0.5f;
	float hz = def->GetZSize() * SQUARE_SIZE * 0.5f;
	if ((facing == UNIT_FACING_EAST) || (facing == UNIT_FACING_WEST)) std::swap(hx, hz);
	float dx = 0.f, dz = 1.f;  // south +z, east +x, north -z, west -x
	switch (facing) {
		case UNIT_FACING_EAST:  dx = 1.f;  dz = 0.f;  break;
		case UNIT_FACING_NORTH: dx = 0.f;  dz = -1.f; break;
		case UNIT_FACING_WEST:  dx = -1.f; dz = 0.f;  break;
		default: break;
	}
	const float lane = SQUARE_SIZE * 6;
	SYardBox b{fp.x - hx, fp.x + hx, fp.z - hz, fp.z + hz, hx, hz, dx, dz};
	if (dx > 0.f) b.x2 += lane; else if (dx < 0.f) b.x1 -= lane;
	if (dz > 0.f) b.z2 += lane; else if (dz < 0.f) b.z1 -= lane;
	return b;
}
}  // namespace

CCircuitUnit* CTerrainManager::FactoryYardOf(CCircuitUnit* unit, int frame)
{
	if (unit == nullptr) return nullptr;
	CFactoryManager* factoryMgr = circuit->GetFactoryManager();
	const AIFloat3& p = unit->GetPos(frame);
	// the biggest factory (a gantry) reaches ~120 elmos from its centre to its lane end
	const std::vector<int> ids = circuit->GetCallback()->GetFriendlyUnitIdsIn(p, SQUARE_SIZE * 24, false);
	for (int id : ids) {
		CCircuitUnit* f = circuit->GetTeamUnit(id);
		if ((f == nullptr) || (f == unit) || f->IsDead() || f->GetCircuitDef()->IsMobile()
			|| (factoryMgr->GetFactoryDef(f->GetCircuitDef()) == nullptr) || f->GetUnit()->IsBeingBuilt()) continue;
		const SYardBox b = YardBoxOf(f, f->GetPos(frame));
		if ((p.x >= b.x1) && (p.x <= b.x2) && (p.z >= b.z1) && (p.z <= b.z2)) return f;
	}
	return nullptr;
}

AIFloat3 CTerrainManager::FindYardExit(CCircuitUnit* unit, CCircuitUnit* factory, int frame)
{
	if ((unit == nullptr) || (factory == nullptr)) return -RgtVector;
	const AIFloat3& fp = factory->GetPos(frame);
	const AIFloat3& p = unit->GetPos(frame);
	const SYardBox b = YardBoxOf(factory, fp);
	// to the side of the door nearer the unit, clear of the exit lane
	const float sx = -b.dz, sz = b.dx;
	const float side = ((p.x - fp.x) * sx + (p.z - fp.z) * sz) >= 0.f ? 1.f : -1.f;
	const float halfLen = (b.dx != 0.f) ? b.hx : b.hz;
	const float halfWid = (b.dx != 0.f) ? b.hz : b.hx;
	const float r = unit->GetCircuitDef()->GetRadius();
	const AIFloat3 wants[2] = {
		AIFloat3(fp.x + b.dx * (halfLen + SQUARE_SIZE * 4 + r) + sx * side * (halfWid + SQUARE_SIZE * 4 + r), p.y,
				 fp.z + b.dz * (halfLen + SQUARE_SIZE * 4 + r) + sz * side * (halfWid + SQUARE_SIZE * 4 + r)),
		AIFloat3(fp.x + sx * side * (halfWid + SQUARE_SIZE * 6 + r), p.y,
				 fp.z + sz * side * (halfWid + SQUARE_SIZE * 6 + r)),
	};
	SArea* area = unit->GetArea();
	// strict, then planned ground allowed
	for (int pass = 0; pass < 2; ++pass) {
		for (const AIFloat3& want : wants) {
			const AIFloat3 out = FindDropSpot(unit, want, SQUARE_SIZE * 24, {}, 0.f, -1.f, -1.f, pass == 1);
			if (geom::is_valid(out) && CanMoveToPos(area, out)) return out;
		}
	}
	// last: the lane-side point itself, the engine's pathing finds the way
	AIFloat3 last = wants[0];
	CorrectPosition(last);
	last.y = circuit->GetMap()->GetElevationAt(last.x, last.z);
	if (CanMoveToPos(area, last)) return last;
	return -RgtVector;
}

AIFloat3 CTerrainManager::FindApproachPoint(CCircuitUnit* unit, const AIFloat3& site, float radius)
{
	if ((unit == nullptr) || (radius <= 0.f)) {
		return -RgtVector;
	}
	const int frame = circuit->GetLastFrame();
	const AIFloat3& from = unit->GetPos(frame);
	float dx = from.x - site.x, dz = from.z - site.z;
	const float len = std::sqrt(dx * dx + dz * dz);
	if (len < 1.f) {
		dx = 1.f; dz = 0.f;
	} else {
		dx /= len; dz /= len;
	}
	const SBlockingMap::SM walkable = static_cast<SBlockingMap::SM>(
			static_cast<unsigned short>(SBlockingMap::StructMask::ALL) & ~static_cast<unsigned short>(SBlockingMap::StructMask::RESERVED));
	// D-109 (played: builders parked on the neighbouring planned turret slots
	// of a spam lab, and the engine dropped every build command there): off
	// reserved ground first; reserved ground only when nothing else is in reach
	const SBlockingMap::SM solid = static_cast<SBlockingMap::SM>(static_cast<unsigned short>(SBlockingMap::StructMask::ALL));
	CMap* map = circuit->GetMap();
	for (int pass = 0; pass < 2; ++pass) {
		const SBlockingMap::SM mask = (pass == 0) ? solid : walkable;
		for (int k = 0; k < 16; ++k) {
			// 0, +22.5, -22.5, +45, -45, ... degrees off the unit's own bearing
			const float a = 0.3926991f * float((k + 1) / 2) * ((k % 2 == 0) ? 1.f : -1.f);
			const float c = std::cos(a), s = std::sin(a);
			AIFloat3 p(site.x + (dx * c - dz * s) * radius, 0.f, site.z + (dx * s + dz * c) * radius);
			CorrectPosition(p);
			p.y = map->GetElevationAt(p.x, p.z);
			const int cx = int(p.x) / (SQUARE_SIZE * 2), cz = int(p.z) / (SQUARE_SIZE * 2);
			if (!blockingMap.IsInBounds(cx, cz) || blockingMap.IsBlocked(cx, cz, mask)) {
				continue;
			}
			if (!CanMoveToPos(unit->GetArea(), p)) {
				continue;
			}
			return p;
		}
	}
	return -RgtVector;
}

int CTerrainManager::NextSlotConnected(int group, const AIFloat3& centre) const
{
	SSlowCall slow("NextSlotConnected", circuit);
	// D-077/D-081, ranked by layout_rank::NextConnected (D-094)
	std::vector<layout_rank::Pt> taken, freeSlots;
	std::vector<int> freeIds;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if (r.group != group) {
			continue;
		}
		if (r.consumed || r.claimed || (r.serveFails >= kDeadSlotFails)) {
			taken.push_back(ToPt(r.pos));
		} else {
			freeSlots.push_back(ToPt(r.pos));
			freeIds.push_back(r.id);
		}
	}
	const int k = layout_rank::NextConnected(freeSlots, taken, ToPt(centre));
	return (k < 0) ? -1 : freeIds[k];
}

int CTerrainManager::NextSlotAny(int group, const AIFloat3& anchor) const
{
	int best = -1;
	float bestSq = std::numeric_limits<float>::max();
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.group != group) || r.consumed || r.claimed || (r.serveFails >= kDeadSlotFails)) {
			continue;
		}
		const float sq = anchor.SqDistance2D(r.pos);
		if (sq < bestSq) {
			bestSq = sq;
			best = r.id;
		}
	}
	return best;
}

/*
 * Turret box packing (D-063). Every candidate footprint inside the zone,
 * nearest to the turret rows first, so the base grows outward from its
 * construction turrets and never beyond their reach.
 */
bool CTerrainManager::RefreshPackFacings() const
{
    // Recoil MobileCAI::AllowedCommand can rotate transported buildings during
    // an unload command. Match FactoryExitLanes' nonempty-build-options filter.
    // Live facing is not covered by frame or membership. Definition metadata stays
    // fixed for this AI lifetime; only these T units need callbacks per query.
    // O(D) once, then O(D_t log D + T log U) reads, reused O(T) scratch.
    if (!packFacingDefsReady) {
        for (auto& def : circuit->GetCircuitDefs()) {
            if (!def.IsMobile() && def.IsBuilder() && def.GetDef() && !def.GetDef()->IsNotTransportable())
                packFacingDefs.push_back(&def);
        }
        packFacingDefsReady = true;
    }
    packFacingScratch.clear();
    for (const auto* def : packFacingDefs) {
        for (int id : circuit->GetOwnedUnitIdsForDef(def)) {
            const auto* unit = circuit->GetTeamUnit(id);
            if (unit && !unit->IsDead()) packFacingScratch.emplace_back(id, unit->GetUnit()->GetBuildingFacing());
        }
    }
    const bool changed = packFacings != packFacingScratch;
    packFacings.swap(packFacingScratch);
    return changed;
}

CTerrainManager::PackLease CTerrainManager::PackCandidates(int zone, CCircuitDef* cdef, int nanoGroup,
        int facing, const AIFloat3& anchor, float maxReach, float minNanoDist, bool alwaysRing) const
{
    // Reuse ranked geometry, never terrain/threat, pocket or builder admission.
    // Positions are frame-cached; transportable static-builder facings are live.
    // Reservation/blocking/zone writes, allies and membership invalidate.
    // Each caller retains an immutable lease across callbacks and cache clears.
    // Max retained candidate capacity is 65536 (~1.5 MiB), at most 32 queries/AI.
    const auto allyRevision = circuit->GetAllyTeam()->GetLayoutReservations().Revision();
    const auto ownedRevision = circuit->GetOwnedUnitRevision();
    const int frame = circuit->GetLastFrame();
    const bool facingChanged = RefreshPackFacings();
    if (facingChanged || emptyPackFrame != frame || emptyPackRevision != packingRevision
        || emptyPackAllyRevision != allyRevision || emptyPackOwnedRevision != ownedRevision) {
        packQueries.Clear(); emptyPackQueries.clear(); emptyPackFrame=frame; emptyPackRevision=packingRevision;
        emptyPackAllyRevision=allyRevision; emptyPackOwnedRevision=ownedRevision;
    }
    if (!cdef || !std::isfinite(maxReach) || !std::isfinite(minNanoDist)
        || !std::isfinite(anchor.x) || !std::isfinite(anchor.z))
        return ComputePackCandidates(zone,cdef,nanoGroup,facing,anchor,maxReach,minNanoDist,alwaysRing);
    // Anchor only sorts nonempty results and cannot affect emptiness.
    const EmptyPackKey key{zone,cdef->GetId(),nanoGroup,facing,maxReach,minNanoDist,alwaysRing,layoutEnabled};
    if (emptyPackQueries.count(key)) {
        static const bool verify = std::getenv("CIRCUIT_VERIFY_EMPTY_PACK") != nullptr;
        // Correctness runs re-evaluate cache hits against the original search.
        // Never enable this oracle in timing runs: it deliberately repeats work.
        if (verify) {
            auto oracle = ComputePackCandidates(zone,cdef,nanoGroup,facing,anchor,maxReach,minNanoDist,alwaysRing,false);
            if (!oracle.empty()) {
                circuit->LOG("[INVARIANT] empty packing cache diverged");
                return PackLease(std::move(oracle));
            }
        }
        return {};
    }
    const PackKey rankedKey{key, anchor.x, anchor.z, layoutEnabled};
    static const bool verifyRanked = std::getenv("CIRCUIT_VERIFY_PACK_CANDIDATES") != nullptr;
    if (auto hit = packQueries.Find(rankedKey)) {
        if (verifyRanked) {
            auto oracle = ComputePackCandidates(zone,cdef,nanoGroup,facing,anchor,maxReach,minNanoDist,alwaysRing,false);
            if (oracle != *hit) {
                circuit->LOG("[INVARIANT] ranked packing cache diverged");
                return PackLease(std::move(oracle));
            }
        }
        return PackLease(std::move(hit));
    }
    auto result=ComputePackCandidates(zone,cdef,nanoGroup,facing,anchor,maxReach,minNanoDist,alwaysRing);
    if (verifyRanked) {
        auto oracle = ComputePackCandidates(zone,cdef,nanoGroup,facing,anchor,maxReach,minNanoDist,alwaysRing,false);
        if (oracle != result) {
            circuit->LOG("[INVARIANT] indexed packing candidates diverged");
            return PackLease(std::move(oracle));
        }
    }
    if (result.empty()) {
        if (emptyPackQueries.size() >= 256) emptyPackQueries.clear();
        emptyPackQueries.insert(key);
    }
    return PackLease(packQueries.Insert(rankedKey, std::move(result)));
}

std::vector<CTerrainManager::SPackCandidate> CTerrainManager::ComputePackCandidates(int zone, CCircuitDef* cdef, int nanoGroup,
		int facing, const AIFloat3& anchor, float maxReach, float minNanoDist, bool alwaysRing, bool indexed) const
{
	performance::Scope measured(circuit, performance::PACK_CANDIDATES);
	std::vector<SPackCandidate> out;
	if (!layoutEnabled || (cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return out;
	}
	auto zit = zones.find(zone);
	if ((zit == zones.end()) || zit->second.corridor) {
		return out;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	// D-083 (owner's rule): a structure goes in range of a turret that stands or
	// is being built first, and only then where a turret is merely planned: a
	// planned slot counts as PLANNED_SLOT_PENALTY elmos further than it is.
	constexpr float PLANNED_SLOT_PENALTY = 256.f;
	std::vector<std::pair<AIFloat3, bool>> nanos;  // slot position, served (consumed)
	// Each zone is a separate block: do not bridge the space between campuses.
	// On packing asks only, O(N log Z) for N support slots in Z zones, then
	// O(Z) per candidate. Derive from live slots so loss/load/group release need
	// no additional cache lifetime. Consumed slots still define the formation.
	layout_rank::SupportInteriors supportInteriors;
	float reach = maxReach;
    auto addNano = [&](const SReservation& r) {
		if (protectSupportRows && r.def != cdef) {
			int2 a, b;
			if (ReservationCells(r.def, r.pos, r.facing, a, b)) {
				supportInteriors.Include(r.zone, {a.x, a.y, b.x, b.y});
			}
		}
		nanos.emplace_back(r.pos, r.consumed);
		if ((maxReach <= 0.f) && (r.def != nullptr)) {
            // Mixed land/naval support groups use the conservative shared reach.
            // Never promise a land project a longer radius than its support has.
			reach = reach <= 0.f ? r.def->GetBuildDistance() : std::min(reach,r.def->GetBuildDistance());
		}
	};
    if (indexed) {
        const auto group = groupSlots.find(nanoGroup);
        if (group != groupSlots.end()) for (int id : group->second) addNano(reservations.at(id));
    } else {
        for (const auto& [id, r] : reservations) if (r.group == nanoGroup) addNano(r);
    }
	if (nanos.empty() || (reach <= 0.f)) {
		return out;
	}
	const SZone& z = zit->second;
	UnitDef* unitDef = cdef->GetDef();
	const int dx = (((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	const int dz = (((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	if ((dx <= 0) || (dz <= 0)) {
		return out;
	}
	const float reachSq = SQUARE(reach);
	const float minSq = SQUARE(std::max(0.f, minNanoDist));
	const float half = base_layout::HALF_CELL_ELMOS;
	// Same-def grouping (D-066 follow-up): the winds go next to the winds, the
	// converters next to the converters. The group's members are the standing
	// structures of this def and its planned slots inside the zone.
	std::vector<AIFloat3> same;
    if (indexed) {
        const auto scope = scopedSlots.find({zone, cdef->GetId()});
        if (scope != scopedSlots.end()) for (int id : scope->second.ids) same.push_back(reservations.at(id).pos);
    } else {
        for (const auto& [id, r] : reservations) if (r.def == cdef && r.zone == zone) same.push_back(r.pos);
    }
	{
		const int frame = circuit->GetLastFrame();
        auto addUnit = [&](CCircuitUnit* unit) {
			if ((unit != nullptr) && !unit->IsDead() && (unit->GetCircuitDef() == cdef)) {
				const AIFloat3& p = unit->GetPos(frame);
				if (ZoneAt(int(p.x) / (SQUARE_SIZE * 2), int(p.z) / (SQUARE_SIZE * 2)) == zone) {
					same.push_back(p);
				}
			}
		};
        if (indexed) {
            for (int id : circuit->GetOwnedUnitIdsForDef(cdef)) addUnit(circuit->GetTeamUnit(id));
        } else {
            for (const auto& [id, unit] : circuit->GetTeamUnits()) addUnit(unit);
        }
	}
	std::vector<layout_rank::Pt> samePts;  // D-088 via D-094
	for (const AIFloat3& s : same) {
		samePts.push_back(ToPt(s));
	}
	const layout_rank::Pt sameCentroid = layout_rank::Centroid(samePts, layout_rank::Pt{});
	// D-096 (played: windmills packed across the advanced lab's exit): no footprint
	// in a planned or standing factory's exit lane; the zone's corridor could not
	// hold these cells, the zone already does
	const std::vector<layout_rank::CellRect> lanes = FactoryExitLanes();
	// D-099 (owner: the box need not grow, there is buildable ground around the
	// turrets): the zone first; when nothing in it is left, the ring of ground
	// around it within a turret's reach of a slot (free ground only: another
	// plan's zone, a structure or a factory's exit refuse, as inside)
	auto scan = [&](const int2& a1, const int2& a2, bool ring) {
		for (int cz = a1.y; cz + dz <= a2.y; ++cz) {
			for (int cx = a1.x; cx + dx <= a2.x; ++cx) {
				if (ring && layout_rank::Inside(layout_rank::CellRect{cx, cz, cx + dx, cz + dz},
						layout_rank::CellRect{z.c1.x, z.c1.y, z.c2.x, z.c2.y})) {
					continue;  // scanned with the zone
				}
				const AIFloat3 pos((2 * cx + dx) * half, 0.f, (2 * cz + dz) * half);
				float nearSq = std::numeric_limits<float>::max();   // the nearest slot of any kind: the reach test
				float builtSq = std::numeric_limits<float>::max();  // the nearest served slot
				float plannedSq = std::numeric_limits<float>::max();
				bool tooClose = false;
				for (const auto& n : nanos) {
					const float sq = pos.SqDistance2D(n.first);
					if (sq < minSq) {
						tooClose = true;
						break;
					}
					nearSq = std::min(nearSq, sq);
					if (n.second) {
						builtSq = std::min(builtSq, sq);
					} else {
						plannedSq = std::min(plannedSq, sq);
					}
				}
				if (tooClose || (nearSq > reachSq)) {
					continue;
				}
				nearSq = layout_rank::TurretDistanceSq(builtSq, plannedSq, PLANNED_SLOT_PENALTY);  // D-083 via D-094
				const layout_rank::CellRect footprint{cx, cz, cx + dx, cz + dz};
				if (supportInteriors.OverlapsInterior(footprint)) continue;
				if (!IsSlotFree(int2(cx, cz), int2(cx + dx, cz + dz), zone, -1)) {
					continue;
				}
				if (layout_rank::OverlapsAny(layout_rank::CellRect{cx, cz, cx + dx, cz + dz}, lanes)) {
					continue;  // D-096
				}
				// D-088: nearest the centroid of the group, not nearest any member: nearest
				// member grows a line (played: the turbines formed an L); the centroid grows
				// a filled block whose free edge cells are always the nearest
				const float sameSq = same.empty() ? std::numeric_limits<float>::max() : layout_rank::Sq(ToPt(pos), sameCentroid);
				out.push_back(SPackCandidate{pos, nearSq, anchor.SqDistance2D(pos), sameSq});
			}
		}
	};
	scan(z.c1, z.c2, false);
	// D-104: a flush pick scans the ring always (played: the turret block's open
	// front side lies outside its zone and was never offered to a factory)
	if (out.empty() || alwaysRing) {
		const int r = int(std::ceil(reach / (SQUARE_SIZE * 2)));
		const int2 r1(std::max(0, z.c1.x - r), std::max(0, z.c1.y - r));
		const int2 r2(std::min(blockingMap.columns, z.c2.x + r), std::min(blockingMap.rows, z.c2.y + r));
		scan(r1, r2, true);
	}
	const bool grouped = !same.empty();
	std::sort(out.begin(), out.end(), [grouped](const SPackCandidate& a, const SPackCandidate& b) {
		return layout_rank::PackBefore(layout_rank::PackKey{a.nanoSq, a.anchorSq, a.sameSq},
				layout_rank::PackKey{b.nanoSq, b.anchorSq, b.sameSq}, grouped);  // D-066/D-088 via D-094
	});
	return out;
}

bool CTerrainManager::LeavesPocket(int zone, CCircuitDef* cdef, const AIFloat3& pos, int facing) const
{
	performance::Scope measured(circuit, performance::POCKET);
	SSlowCall slow("LeavesPocket", circuit);
	// D-072: a constructor was walled in by a turbine cluster. Every free cell
	// of the zone must stay connected to the zone's edge once this footprint
	// stands; planned slots count as standing (they will).
	auto zit = zones.find(zone);
	if ((zit == zones.end()) || (cdef == nullptr)) {
		return false;
	}
	const SZone& zone0 = zit->second;
	int2 f1, f2;
	if (!ReservationCells(cdef, pos, facing, f1, f2)) {
		return false;
	}
	// D-090: a footprint can only cut off cells near it; the flood fill runs in a
	// window of POCKET_WINDOW cells around the footprint (clipped to the zone),
	// the window's border counting as open ground (played: 1,100 whole-zone
	// fills of a halo zone at 37 ms each, the stutter)
	constexpr int POCKET_WINDOW = 8;
	struct { int2 c1, c2; } z;
	// D-099: clipped to the map, not the zone: a site in the ring around the zone
	// stands outside it, and ground outside the zone can be walled in too
	(void)zone0;
	z.c1 = int2(std::max(0, f1.x - POCKET_WINDOW), std::max(0, f1.y - POCKET_WINDOW));
	z.c2 = int2(std::min(blockingMap.columns, f2.x + POCKET_WINDOW), std::min(blockingMap.rows, f2.y + POCKET_WINDOW));
	const int w = z.c2.x - z.c1.x;
	const int h = z.c2.y - z.c1.y;
	if ((w <= 0) || (h <= 0)) {
		return false;
	}
	std::vector<char> open(w * h, 0);
	for (int cz = z.c1.y; cz < z.c2.y; ++cz) {
		for (int cx = z.c1.x; cx < z.c2.x; ++cx) {
			const bool inFoot = (cx >= f1.x) && (cx < f2.x) && (cz >= f1.y) && (cz < f2.y);
			open[(cz - z.c1.y) * w + (cx - z.c1.x)] = (!inFoot && IsSlotFree(int2(cx, cz), int2(cx + 1, cz + 1), zone, -1)) ? 1 : 0;
		}
	}
	return layout_rank::LeavesPocket(open, w, h);  // D-072/D-090 via D-094
}

bool CTerrainManager::IsNavalPathClear(CCircuitDef* hull, const AIFloat3& from, const AIFloat3& to) const
{
	return NavalPath(hull, from, to, true);
}

bool CTerrainManager::IsNavalPathReservationBlocked(CCircuitDef* hull, const AIFloat3& from, const AIFloat3& to) const
{
	// D-343: only a path that terrain allows can be blamed on reservations.
	// Land between the points, or a dry probe, is never a placement failure.
	return NavalPath(hull, from, to, false) && !NavalPath(hull, from, to, true);
}

bool CTerrainManager::NavalWindow(CCircuitDef* hull, int x1, int z1, int x2, int z2, bool withReservations,
	std::vector<char>& open, int& clearance) const
{
	// D-343: SEA reserves turrets and economy anywhere on flat water, so a new
	// footprint must not cut the flagship off between its yard mouth and the
	// sea lane (or the rear repair area). CanNavalRoute only compares terrain
	// areas; this also counts structures, own reserved slots and allied slots.
	// Zone envelopes and exit corridors are open water: ships sail through them.
	if ((hull == nullptr) || (hull->GetDef() == nullptr) || (areaData == nullptr)) {
		return false;
	}
	const auto* mobile = GetMobileType(hull->GetId());
	if ((mobile == nullptr) || !mobile->canFloat) {
		return false;
	}
	const int w = x2 - x1, h = z2 - z1;
	// A planning query spans one harbor (a few thousand elmos). Refuse a
	// map-sized window rather than spend tens of milliseconds on it.
	constexpr int MAX_CELLS = 384 * 384;
	if ((w <= 0) || (h <= 0) || (w * h > MAX_CELLS)) {
		return false;
	}
	// Ships: their negative draft. Hovers: water only (D-340's rule).
	const float elevationLimit = std::min(mobile->maxElevation, 0.f);
	constexpr float CELL = float(base_layout::CELL_ELMOS);
	clearance = (std::max(hull->GetDef()->GetXSize(), hull->GetDef()->GetZSize()) + 3) / 4;
	open.assign(std::size_t(w) * h, 0);
	for (int z = 0; z < h; ++z) {
		for (int x = 0; x < w; ++x) {
			const int cx = x1 + x, cz = z1 + z;
			const float elevation = areaData->GetElevationAt((cx + .5f) * CELL, (cz + .5f) * CELL);
			const bool structure = withReservations && blockingMap.IsStruct(cx, cz) && !blockingMap.IsReserved(cx, cz);
			open[z * w + x] = (std::isfinite(elevation) && (elevation <= elevationLimit) && !structure) ? 1 : 0;
		}
	}
	if (!withReservations) {
		return true;
	}
	const auto close = [&](int ax1, int az1, int ax2, int az2) {
		for (int z = std::max(az1, z1); z < std::min(az2, z2); ++z) {
			for (int x = std::max(ax1, x1); x < std::min(ax2, x2); ++x) {
				open[(z - z1) * w + (x - x1)] = 0;
			}
		}
	};
	// Own slots, planned or served: each becomes a footprint. O(reservations).
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		int2 c1, c2;
		if ((r.def != nullptr) && ReservationCells(r.def, r.pos, r.facing, c1, c2)) {
			close(c1.x, c1.y, c2.x, c2.y);
		}
	}
	// Teammates' slots (never their zone envelopes). O(allied entries).
	if (circuit->GetAllyTeam() != nullptr) {
		circuit->GetAllyTeam()->GetLayoutReservations().ForEachOther(circuit->GetTeamId(),
			allied_layout::Reservations::SLOT, {x1, z1, x2, z2},
			[&](const allied_layout::Rect& r) { close(r.x1, r.z1, r.x2, r.z2); });
	}
	return true;
}

bool CTerrainManager::NavalPath(CCircuitDef* hull, const AIFloat3& from, const AIFloat3& to, bool withReservations) const
{
	performance::Scope measured(circuit, performance::POCKET);
	SSlowCall slow("IsNavalPathClear", circuit);
	if ((hull == nullptr) || (hull->GetDef() == nullptr)) {
		return false;
	}
	constexpr float CELL = float(base_layout::CELL_ELMOS);
	const int fromX = int(from.x / CELL), fromZ = int(from.z / CELL);
	const int toX = int(to.x / CELL), toZ = int(to.z / CELL);
	const int hullCells = (std::max(hull->GetDef()->GetXSize(), hull->GetDef()->GetZSize()) + 3) / 4;
	const int snap = hullCells + 4;
	const int pad = 2 * hullCells + 24;  // 384+ elmos of water beside the straight line
	const int x1 = std::max(0, std::min(fromX, toX) - pad), z1 = std::max(0, std::min(fromZ, toZ) - pad);
	const int x2 = std::min(blockingMap.columns, std::max(fromX, toX) + pad + 1);
	const int z2 = std::min(blockingMap.rows, std::max(fromZ, toZ) + pad + 1);
	std::vector<char> open;
	int clearance = 0;
	if (!NavalWindow(hull, x1, z1, x2, z2, withReservations, open, clearance)) {
		return false;
	}
	return layout_rank::HullPathClear(open, x2 - x1, z2 - z1, fromX - x1, fromZ - z1, toX - x1, toZ - z1, clearance, snap);
}

bool CTerrainManager::NavalEscape(CCircuitDef* hull, const AIFloat3& mouth, const AIFloat3& centre, float radius,
	bool withReservations) const
{
	// Owner 2026-12-15 (narrow sea spawns): the flagship must be able to sail
	// from the yard mouth out of its base, past any channel the harbour opens
	// on, not only 800 elmos straight ahead. One window of (radius + pad) round
	// the base; O(window cells), at most MAX_CELLS. Planning-time only.
	performance::Scope measured(circuit, performance::POCKET);
	SSlowCall slow("NavalEscape", circuit);
	if ((hull == nullptr) || (hull->GetDef() == nullptr) || (radius <= 0.f)) {
		return false;
	}
	constexpr float CELL = float(base_layout::CELL_ELMOS);
	const int hullCells = (std::max(hull->GetDef()->GetXSize(), hull->GetDef()->GetZSize()) + 3) / 4;
	const int snap = hullCells + 4;
	const int r = int(radius / CELL);
	const int pad = 2 * hullCells + 4;
	const int cx = int(centre.x / CELL), cz = int(centre.z / CELL);
	const int x1 = std::max(0, cx - r - pad), z1 = std::max(0, cz - r - pad);
	const int x2 = std::min(blockingMap.columns, cx + r + pad + 1);
	const int z2 = std::min(blockingMap.rows, cz + r + pad + 1);
	std::vector<char> open;
	int clearance = 0;
	if (!NavalWindow(hull, x1, z1, x2, z2, withReservations, open, clearance)) {
		return false;
	}
	// The map edge is not open sea: a window clipped by it simply has no cell
	// beyond the radius on that side.
	return layout_rank::HullEscapeClear(open, x2 - x1, z2 - z1, int(mouth.x / CELL) - x1, int(mouth.z / CELL) - z1,
		cx - x1, cz - z1, r, clearance, snap);
}

bool CTerrainManager::NavalEscapeRoute(CCircuitDef* hull, const AIFloat3& mouth, const AIFloat3& centre, float radius,
	std::vector<AIFloat3>& route) const
{
	// NavalEscape's window and rules; the cells of the shortest escape as
	// elmo points. O(window cells). Planning-time only.
	route.clear();
	if ((hull == nullptr) || (hull->GetDef() == nullptr) || (radius <= 0.f)) {
		return false;
	}
	constexpr float CELL = float(base_layout::CELL_ELMOS);
	const int hullCells = (std::max(hull->GetDef()->GetXSize(), hull->GetDef()->GetZSize()) + 3) / 4;
	const int snap = hullCells + 4;
	const int r = int(radius / CELL);
	const int pad = 2 * hullCells + 4;
	const int cx = int(centre.x / CELL), cz = int(centre.z / CELL);
	const int x1 = std::max(0, cx - r - pad), z1 = std::max(0, cz - r - pad);
	const int x2 = std::min(blockingMap.columns, cx + r + pad + 1);
	const int z2 = std::min(blockingMap.rows, cz + r + pad + 1);
	std::vector<char> open;
	int clearance = 0;
	if (!NavalWindow(hull, x1, z1, x2, z2, true, open, clearance)) {
		return false;
	}
	std::vector<int> cells;
	const int w = x2 - x1;
	if (!layout_rank::HullEscapeRoute(open, w, z2 - z1, int(mouth.x / CELL) - x1, int(mouth.z / CELL) - z1,
		cx - x1, cz - z1, r, clearance, snap, cells)) {
		return false;
	}
	route.reserve(cells.size());
	for (const int i : cells) {
		route.push_back(AIFloat3((x1 + i % w + .5f) * CELL, 0.f, (z1 + i / w + .5f) * CELL));
	}
	return true;
}

int CTerrainManager::ReserveEscapeRoute(int exit, const std::vector<AIFloat3>& route, float half)
{
	// Owner 2026-12-15 (8 Horses arena: our native defence placement built a
	// Harpoon just past the lane and walled the flagship in at 16:53): hold the
	// flagship's way out as plain zones, which every placer already avoids
	// (FindBuildSite's zone test, CanReserveBuilding, the SEA layout). Zones
	// hold only free cells and skip ground touching allied plans; mex sites
	// stay buildable (resource sites skip the zone test). At most 64 squares.
	if ((exit <= 0) || route.empty() || (half <= 0.f)) {
		return 0;
	}
	const std::string key = "native.route." + std::to_string(exit);
	int count = 0, squares = 0, ally = 0, corridor = 0, other = 0;
	int refusedCells = 0, blockedCells = 0, zonedCells = 0, structCells = 0;
	std::map<int, int> owners;  // zone id -> refused cells it holds
	float walked = 64.f;
	AIFloat3 last = route.front();
	for (const AIFloat3& p : route) {
		walked += std::sqrt(p.SqDistance2D(last));
		last = p;
		if ((walked < 64.f) || (count >= 64)) continue;
		walked = 0.f;
		++squares;
		int2 c1, c2;
		// A factory's own corridor already keeps every placer off its cells.
		if (RectCells(p, UNIT_FACING_SOUTH, half, half, c1, c2) && FactoryCorridorBlocked(c1, c2)) {
			++corridor;
		}
		const int id = ReserveZone(p, UNIT_FACING_SOUTH, half, half, false);
		if (id <= 0) {
			if (RectCells(p, UNIT_FACING_SOUTH, half, half, c1, c2) && IsAllyLayoutRectBlocked(c1, c2)) ++ally;
			else ++other;
			if (RectCells(p, UNIT_FACING_SOUTH, half, half, c1, c2)) {
				const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
				for (int z = c1.y; z < c2.y; ++z) {
					for (int x = c1.x; x < c2.x; ++x) {
						++refusedCells;
						if (blockingMap.IsBlocked(x, z, all)) ++blockedCells;
						if (blockingMap.IsStruct(x, z) && !blockingMap.IsReserved(x, z)) ++structCells;
						const int owner = zoneMap[z * blockingMap.columns + x];
						if (owner != 0) { ++zonedCells; ++owners[owner]; }
					}
				}
			}
			continue;
		}
		SetLayoutInt(key + "." + std::to_string(count), id);
		++count;
	}
	SetLayoutInt(key + ".n", count);
	// SEA re-holds the route each second while its eco block search sweeps:
	// log a route at most once a minute, or when what it holds changes.
	const int frame = circuit->GetLastFrame();
	const std::string logKey = "native.routelog." + std::to_string(exit);
	const int lastHeld = GetLayoutInt(logKey + ".held", -1), lastFrame = GetLayoutInt(logKey + ".frame", -100000);
	if ((lastHeld == count) && (frame - lastFrame < 60 * FRAMES_PER_SEC)) return count;
	SetLayoutInt(logKey + ".held", count);
	SetLayoutInt(logKey + ".frame", frame);
	std::string who;
	for (const auto& kv : owners) {
		if (who.size() > 160) break;
		const auto z = zones.find(kv.first);
		who += " " + std::to_string(kv.first) + ":" + std::to_string(kv.second)
		    + ((z == zones.end()) ? "gone" : z->second.corridor ? "c" : "z")
		    + ((z == zones.end()) ? std::string() : std::to_string(z->second.c2.x - z->second.c1.x) + "x" + std::to_string(z->second.c2.y - z->second.c1.y));
	}
	circuit->LOG("[SEA][EscapeRoute] exit %i: %i cells, %i squares, %i held, %i in a factory corridor, %i allied, %i other refusals"
		" (refused cells %i: blocked %i, zoned %i, structures %i; zones%s)",
		exit, int(route.size()), squares, count, corridor, ally, other, refusedCells, blockedCells, zonedCells, structCells, who.c_str());
	return count;
}

void CTerrainManager::ReleaseEscapeRoute(int exit)
{
	const std::string key = "native.route." + std::to_string(exit);
	const int n = GetLayoutInt(key + ".n", 0);
	layoutInts.erase(key + ".n");
	for (int k = 0; k < n; ++k) {
		const int route = GetLayoutInt(key + "." + std::to_string(k), 0);
		layoutInts.erase(key + "." + std::to_string(k));
		if ((route > 0) && (route != exit)) ReleaseZone(route);
	}
}

int CTerrainManager::HoldNavalEscapeRoute(const std::string& key, float clearance, float escape)
{
	// Owner 2026-12-15: (re)hold the planned berth `key`'s flagship escape
	// route from its current state. Called by SEA once its eco block stands or
	// its yard is ordered, then each minute, so the route bends round what SEA
	// itself placed and native placers (defences) never cut it. -1 when the
	// berth has no route now (old route kept). O(window cells + zones).
	const int slot = GetLayoutInt(key + ".slot", -1), exit = GetLayoutInt(key + ".exit", 0);
	const int facing = GetLayoutInt(key + ".facing", -1);
	const auto it = reservations.find(slot);
	if ((exit <= 0) || (facing < 0) || (facing > 3) || (escape <= 0.f) || (clearance < 0.f)) {
		return -1;
	}
	if ((it == reservations.end()) || (it->second.def == nullptr)) return -2;
	if (zones.find(exit) == zones.end()) return -3;
	CCircuitDef* cdef = it->second.def;
	const AIFloat3 p = it->second.pos;
	const auto ez = zones.find(exit)->second;
	CCircuitDef* biggest = nullptr;
	float hullHalf = 0.f;
	for (const auto id : cdef->GetBuildOptions()) {
		auto* product = circuit->GetCircuitDef(id);
		if (product == nullptr || !product->IsMobile() || product->GetDef()->IsAbleToFly()) continue;
		std::unique_ptr<MoveData> move(product->GetDef()->GetMoveData());
		if (!move || move->GetSpeedModClass() != MoveDef::Ship) continue;
		const float half = float(std::max(move->GetXSize(), move->GetZSize())) * SQUARE_SIZE * .5f;
		if ((biggest == nullptr) || (half > hullHalf)) { biggest = product; hullHalf = half; }
	}
	if (biggest == nullptr) return -4;
	// The lane end: the exit zone's far edge along the facing.
	const float cx = (ez.c1.x + ez.c2.x) * .5f * SQUARE_SIZE * 2, cz = (ez.c1.y + ez.c2.y) * .5f * SQUARE_SIZE * 2;
	const float halfAlong = ((facing & 1) ? (ez.c2.x - ez.c1.x) : (ez.c2.y - ez.c1.y)) * SQUARE_SIZE;
	const AIFloat3 forward(facing == 1 ? 1.f : facing == 3 ? -1.f : 0.f, 0.f, facing == 0 ? 1.f : facing == 2 ? -1.f : 0.f);
	const AIFloat3 mouth = AIFloat3(cx, 0.f, cz) + forward * halfAlong;
	// Our own route zones are open water to the flood (NavalWindow), so the
	// new route is found with the old one still held; no route keeps the old.
	std::vector<AIFloat3> route;
	if (!NavalEscapeRoute(biggest, mouth, p, escape, route)) {
		circuit->LOG("[SEA][EscapeRoute] berth %s no escape route from (%.0f, %.0f) yard (%.0f, %.0f) exit cells %i,%i-%i,%i open=%i",
			key.c_str(), mouth.x, mouth.z, p.x, p.z, ez.c1.x, ez.c1.y, ez.c2.x, ez.c2.y,
			int(NavalEscape(biggest, mouth, p, escape, true)));
		return -5;
	}
	ReleaseEscapeRoute(exit);
	return ReserveEscapeRoute(exit, route, hullHalf + clearance);
}

int CTerrainManager::ReleaseNavalEscapeRoute(const std::string& key)
{
	const int exit = GetLayoutInt(key + ".exit", 0);
	if (exit <= 0) return 0;
	const int n = GetLayoutInt("native.route." + std::to_string(exit) + ".n", 0);
	ReleaseEscapeRoute(exit);
	return n;
}

bool CTerrainManager::IsNavalEscapeBlocked(CCircuitDef* hull, const AIFloat3& mouth, const AIFloat3& centre, float radius) const
{
	// Only an escape that terrain allows can be blamed on reservations (D-343's rule).
	return NavalEscape(hull, mouth, centre, radius, false) && !NavalEscape(hull, mouth, centre, radius, true);
}

bool CTerrainManager::IsNavalFactoryDef(CCircuitDef* def) const
{
	// A static builder of floating or submarine units (PlanNavalBerth's rule).
	if ((def == nullptr) || def->IsMobile() || def->GetBuildOptions().empty()) {
		return false;
	}
	for (const auto id : def->GetBuildOptions()) {
		const CCircuitDef* product = circuit->GetCircuitDef(id);
		if ((product != nullptr) && product->IsMobile() && !product->IsAbleToFly()
			&& (product->IsFloater() || product->IsSubmarine())) {
			return true;
		}
	}
	return false;
}

AIFloat3 CTerrainManager::NearestFriendlyNavalYard(const AIFloat3& pos, float radius)
{
	// D-343: a teammate's finished harbor counts as home for admitting a
	// first T2 yard beside it. O(friendly units); planning-time only.
	const int frame = circuit->GetLastFrame();
	float best = SQUARE(radius);
	AIFloat3 result(-1.f, 0.f, -1.f);
	for (const auto& kv : circuit->GetFriendlyUnits()) {
		CAllyUnit* unit = kv.second;
		CCircuitDef* def = (unit != nullptr) ? unit->GetCircuitDef() : nullptr;
		if (!IsNavalFactoryDef(def) || (unit->GetUnit() == nullptr) || (unit->GetUnit()->GetBuildProgress() < 1.f)) {
			continue;
		}
		const AIFloat3 p = unit->GetPos(frame);
		const float sq = p.SqDistance2D(pos);
		if (sq <= best) { best = sq; result = p; }
	}
	return result;
}

int CTerrainManager::NavalYardBlockMask(CCircuitDef* hull, const AIFloat3& centre, float radius,
	float exitLength, float lane, float rear)
{
	// D-343: two bits per finished naval yard (own or allied, in unit-id
	// order) within `radius` of `centre`: bit 2k the forward lane probe, bit
	// 2k+1 the rear probe, set when terrain lets the flagship through but
	// reservations do not. The caller compares the mask before and after a
	// new reservation, so only newly cut paths refuse it; land and paths
	// already blocked by earlier layouts never veto every later placement.
	// O(friendly units) to find yards; at most four bounded flood fills each.
	if ((hull == nullptr) || (areaData == nullptr)) {
		return 0;
	}
	const auto* mobile = GetMobileType(hull->GetId());
	if ((mobile == nullptr) || !mobile->canFloat) {
		return 0;
	}
	const float limit = std::min(mobile->maxElevation, 0.f);
	const auto wet = [&](const AIFloat3& p) {
		if (!geom::is_in_map(p)) return false;
		const float e = areaData->GetElevationAt(p.x, p.z);
		return std::isfinite(e) && (e <= limit);
	};
	const int frame = circuit->GetLastFrame();
	const float radiusSq = SQUARE(radius);
	int mask = 0, yard = 0;
	for (const auto& kv : circuit->GetFriendlyUnits()) {
		if (yard >= 8) break;  // bits 0-15; a harbor never has more nearby yards
		CAllyUnit* unit = kv.second;
		CCircuitDef* def = (unit != nullptr) ? unit->GetCircuitDef() : nullptr;
		if (!IsNavalFactoryDef(def) || (def->GetDef() == nullptr) || (unit->GetUnit() == nullptr)) {
			continue;
		}
		const AIFloat3 pos = unit->GetPos(frame);
		if (pos.SqDistance2D(centre) > radiusSq) {
			continue;
		}
		const int bit = 2 * yard++;
		const int facing = unit->GetUnit()->GetBuildingFacing();
		const AIFloat3 forward(facing == 1 ? 1.f : facing == 3 ? -1.f : 0.f, 0.f,
		                       facing == 0 ? 1.f : facing == 2 ? -1.f : 0.f);
		const AIFloat3 side(forward.z, 0.f, -forward.x);
		const float halfDepth = def->GetDef()->GetZSize() * SQUARE_SIZE * .5f;
		const AIFloat3 mouth = pos + forward * (halfDepth + exitLength);
		if (!wet(mouth)) {
			continue;  // a dry mouth is the yard's own exit problem
		}
		for (float d = lane; d >= 128.f; d -= 128.f) {
			const AIFloat3 out = mouth + forward * d;
			if (wet(out)) {
				if (IsNavalPathReservationBlocked(hull, mouth, out)) mask |= 1 << bit;
				break;
			}
		}
		const float across[3] = {0.f, 400.f, -400.f};
		for (const float a : across) {
			const AIFloat3 back = pos - forward * rear + side * a;
			if (wet(back) && NavalPath(hull, mouth, back, false)) {
				if (!NavalPath(hull, mouth, back, true)) mask |= 1 << (bit + 1);
				break;
			}
		}
	}
	// Exit corridors, own and allied, including those of yards not built yet
	// (a teammate's planned berth was walled in by our dynamic block, D-343).
	// One end of a corridor is the yard; the bit is set when terrain lets the
	// hull past either end but reservations let it past neither. Bits 16-29.
	int exitBit = 16;
	const auto corridor = [&](int x1, int z1, int x2, int z2) {
		if (exitBit >= 30) return;
		const float cx = (x1 + x2) * .5f * SQUARE_SIZE * 2, cz = (z1 + z2) * .5f * SQUARE_SIZE * 2;
		const AIFloat3 mid(cx, 0.f, cz);
		if ((mid.SqDistance2D(centre) > radiusSq) || !wet(mid)) return;
		const bool alongX = (x2 - x1) > (z2 - z1);
		const float half = (alongX ? (x2 - x1) : (z2 - z1)) * SQUARE_SIZE;  // cells are 16 elmos
		const AIFloat3 axis(alongX ? 1.f : 0.f, 0.f, alongX ? 0.f : 1.f);
		bool terrain = false, open = false;
		for (const float sign : {1.f, -1.f}) {
			const AIFloat3 end = mid + axis * (sign * (half + lane));
			if (!wet(end) || !NavalPath(hull, mid, end, false)) continue;
			terrain = true;
			if (NavalPath(hull, mid, end, true)) { open = true; break; }
		}
		if (terrain && !open) mask |= 1 << exitBit;
		++exitBit;
	};
	for (const auto& kv : zones) {
		if (kv.second.corridor) corridor(kv.second.c1.x, kv.second.c1.y, kv.second.c2.x, kv.second.c2.y);
	}
	if (circuit->GetAllyTeam() != nullptr) {
		const int r = int(radius / (SQUARE_SIZE * 2)) + 1;
		const int cx = int(centre.x / (SQUARE_SIZE * 2)), cz = int(centre.z / (SQUARE_SIZE * 2));
		circuit->GetAllyTeam()->GetLayoutReservations().ForEachOther(circuit->GetTeamId(),
			allied_layout::Reservations::EXIT, {std::max(0, cx - r), std::max(0, cz - r), cx + r, cz + r},
			[&](const allied_layout::Rect& e) { corridor(e.x1, e.z1, e.x2, e.z2); });
	}
	return mask;
}

bool CTerrainManager::IsNavalEscapeClear(CCircuitDef* hull, const AIFloat3& mouth, const AIFloat3& centre, float radius) const
{
	return NavalEscape(hull, mouth, centre, radius, true);
}

int CTerrainManager::CountGroupSlotsReachingGroups(int group, int targetA, int targetB, float reach) const
{
	// Owner 2026-12-15 (T2 eco blueprints): how many slots of `group` reach
	// every slot of targetA and targetB (2D centre distance <= reach; the
	// engine also adds the buildee's radius, which covers a seabed fusion's
	// depth). O(G*T) for G group slots and T target slots; planning-time only.
	if ((group == 0) || (reach <= 0.f)) {
		return 0;
	}
	std::vector<AIFloat3> targets;
	std::vector<AIFloat3> members;
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if (r.group == group) {
			members.push_back(r.pos);
		} else if ((r.group != 0) && ((r.group == targetA) || (r.group == targetB))) {
			targets.push_back(r.pos);
		}
	}
	const float sq = SQUARE(reach);
	int n = 0;
	for (const AIFloat3& m : members) {
		bool all = true;
		for (const AIFloat3& t : targets) {
			if (m.SqDistance2D(t) > sq) { all = false; break; }
		}
		n += all ? 1 : 0;
	}
	return n;
}

int CTerrainManager::CountGroupSlotsWithin(int group, const AIFloat3& pos, float radius) const
{
	int n = 0;
	const float sq = SQUARE(radius);
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.group == group) && (r.pos.SqDistance2D(pos) <= sq)) {
			++n;
		}
	}
	return n;
}

bool CTerrainManager::ExitLaneCells(CCircuitDef* cdef, const AIFloat3& pos, int facing, float length, float margin, int2& c1, int2& c2) const
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return false;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	UnitDef* unitDef = cdef->GetDef();
	const float width = (unitDef->GetXSize() / 2) * (SQUARE_SIZE * 2);
	const float depth = (unitDef->GetZSize() / 2) * (SQUARE_SIZE * 2);
	const layout_rank::Pt f = layout_rank::FacingForward(facing);
	const AIFloat3 fwd(f.x, 0.f, f.z);
	const AIFloat3 centre = pos + fwd * (depth * 0.5f + length * 0.5f);
	return RectCells(centre, facing, width * 0.5f + margin, length * 0.5f, c1, c2);
}

std::vector<layout_rank::CellRect> CTerrainManager::FactoryExitLanes() const
{
	std::vector<layout_rank::CellRect> lanes;
	auto add = [&](CCircuitDef* d, const AIFloat3& p, int f) {
		int2 c1, c2;
		if (ExitLaneCells(d, p, f, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN, c1, c2)) {
			lanes.push_back(layout_rank::CellRect{c1.x, c1.y, c2.x, c2.y});
		}
	};
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if ((r.def != nullptr) && !r.def->IsMobile() && r.def->IsBuilder()) {
			add(r.def, r.pos, r.facing);
		}
	}
	const int frame = circuit->GetLastFrame();
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* u = kv.second;
		if ((u == nullptr) || u->IsDead() || (u->GetCircuitDef() == nullptr)) {
			continue;
		}
		CCircuitDef* d = u->GetCircuitDef();
		if (!d->IsMobile() && d->IsBuilder()) {
			add(d, u->GetPos(frame), u->GetUnit()->GetBuildingFacing());
		}
	}
	return lanes;
}

int CTerrainManager::GetBuildingFacing(CCircuitUnit* unit) const
{
	return (unit == nullptr) ? -1 : unit->GetUnit()->GetBuildingFacing();
}

int CTerrainManager::CountStructuresInExit(CCircuitUnit* factory) const
{
	if ((factory == nullptr) || (factory->GetCircuitDef() == nullptr)) {
		return 0;
	}
	const int frame = circuit->GetLastFrame();
	int2 c1, c2;
	if (!ExitLaneCells(factory->GetCircuitDef(), factory->GetPos(frame), factory->GetUnit()->GetBuildingFacing(),
			EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN, c1, c2)) {
		return 0;
	}
	const layout_rank::CellRect lane{c1.x, c1.y, c2.x, c2.y};
	int n = 0;
	for (const auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* u = kv.second;
		if ((u == nullptr) || (u == factory) || u->IsDead() || (u->GetCircuitDef() == nullptr) || u->GetCircuitDef()->IsMobile()) {
			continue;
		}
		if (u->GetCircuitDef()->IsMex() || (u->GetCircuitDef()->GetExtractsM() > 0.f)) {
			continue;  // D-099: an extractor stands where the map's metal spot is, and a 3x3 does not wall a lab in
		}
		const int f = u->GetUnit()->GetBuildingFacing();
		// Use the same snapped footprint as placement. Animated model centres
		// (e.g. Legion wind) have sub-cell offsets; floor/ceil of the raw centre
		// spuriously grows a touching footprint into the protected exit.
		CCircuitDef* def = u->GetCircuitDef();
		const AIFloat3 p = Pos2BuildPos(def, u->GetPos(frame) + def->GetMidPosOffset(f), f);
		int2 lo, hi;
		if (!ReservationCells(def, p, f, lo, hi)) continue;
		const layout_rank::CellRect r{lo.x, lo.y, hi.x, hi.y};
		if (layout_rank::Overlaps(r, lane)) {
			++n;
		}
	}
	return n;
}

bool CTerrainManager::IsExitClear(CCircuitDef* cdef, const AIFloat3& pos, int facing, float length, float margin) const
{
	SSlowCall slow("IsExitClear", circuit);
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr)) {
		return true;
	}
	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	int2 c1, c2;
	if (!ExitLaneCells(cdef, pos, facing, length, margin, c1, c2)) {
		return false;
	}
	if (!IsLaneCellsClear(c1, c2)) {
		return false;
	}
	// Owner 2026-12-08: a gantry's exit must also be walkable ground for its largest units
	// (Swirly Rock: gantry 9593's lane dropped off the plateau rim); last, the dearest test
	return IsExitWalkable(cdef, pos, facing, length);
}

bool CTerrainManager::IsLaneCellsClear(const int2& c1, const int2& c2) const
{
	for (int z = c1.y; z < c2.y; ++z) {
		for (int x = c1.x; x < c2.x; ++x) {
			// D-092: a layout zone marks every cell RESERVED; that mark alone is open
			// ground (planned slots are tested below by their reservations). Played:
			// no advanced lab inside the block's halo ever had a clear exit, so it went
			// to the pair's slot away from the turrets.
			if (!blockingMap.IsInBounds(x, z) || (blockingMap.IsStruct(x, z) && !blockingMap.IsReserved(x, z))) {
				return false;
			}
			// Owner, 2026-11-20 (Swirly Rock: TECH AI 8's gantry sited at 0:25 with an
			// ally's mex spot 100 elmos in front; the ally's T2 mex there walled in a
			// Sol and an Astraeus): a metal or geo spot in the exit counts as a standing
			// extractor, like unbuildable terrain, built on or not. The spot mark is the
			// permanent 2*BLOCK_VAL blocker count Init seeds (IsResourceSite), so a
			// struct mark that a later DelStruct wiped cannot hide a standing mex either.
			// Same test the factory corridors use (FactoryCorridors.cpp, D-460). O(1)
			// per cell; no metal map has spot marks.
			if (blockingMap.IsResourceSite(x, z)) {
				return false;
			}
		}
	}
	// planned slots (any group) whose footprint overlaps the exit
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		if (r.def == nullptr) {
			continue;
		}
		int2 r1, r2;
		if (!ReservationCells(r.def, r.pos, r.facing, r1, r2)) {
			continue;
		}
		if ((r1.x < c2.x) && (r2.x > c1.x) && (r1.y < c2.y) && (r2.y > c1.y)) {
			return false;
		}
	}
	return true;
}

int CTerrainManager::PickMost(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float reach, float flush, const AIFloat3& seed, AIFloat3& outPos) const
{
	constexpr int SERVED_SLOT_WEIGHT = 3;  // D-085
	// D-085 (played): with every slot planned, the count alone sent the lab to the
	// far edge; a planned slot counts only within SEED_SLOT_RADIUS of the seed, the
	// slots the block fills first. When none is, every planned slot counts.
	constexpr float SEED_SLOT_RADIUS = 560.f;
	// D-087: enough build power is enough; past LAB_SLOTS_ENOUGH the site nearest
	// the seed wins (played: the most-reached site was 1,139 elmos from the seed)
	constexpr int LAB_SLOTS_ENOUGH = 8;
	auto zit = zones.find(zone);
	if ((zit == zones.end()) || (cdef == nullptr)) {
		return -1;
	}
	const SZone& z = zit->second;
	const float half = base_layout::HALF_CELL_ELMOS;
	const AIFloat3 centre((z.c1.x + z.c2.x) * half, 0.f, (z.c1.y + z.c2.y) * half);
	// every free footprint in the zone within a slot's reach of some slot: the candidates the packer would consider
	const auto cands = PackCandidates(zone, cdef, nanoGroup, facing, centre, 0.f, 0.f);
	if (cands.empty()) {
		return -1;
	}
	std::vector<layout_rank::Slot> slots;  // D-085 via D-094
	std::vector<layout_rank::Pt> slotPts;  // D-095
	for (const auto& kv : reservations) {
		if (kv.second.group == nanoGroup) {
			slots.push_back(layout_rank::Slot{ToPt(kv.second.pos), kv.second.consumed});
			slotPts.push_back(ToPt(kv.second.pos));
		}
	}
	// KI-419 (D-083): the cheap score first for every candidate, the dear tests
	// (the engine's build test, the pocket flood fill, the exit cone) only down
	// the ranked list until one passes (played: 8.5 s for one advanced lab).
	std::vector<layout_rank::SiteKey> ranked;
	ranked.reserve(cands.size());
	for (const SPackCandidate& c : cands) {
		const int n = layout_rank::WeightedSlots(ToPt(c.pos), slots, reach, ToPt(seed), SEED_SLOT_RADIUS, SERVED_SLOT_WEIGHT);
		ranked.push_back(layout_rank::MakeSiteKey(ToPt(c.pos), n, LAB_SLOTS_ENOUGH, ToPt(seed), c.nanoSq,
				layout_rank::NearestSq(ToPt(c.pos), slotPts), flush,  // D-095: flush with a slot before nearer the seed
				layout_rank::AheadOf(ToPt(c.pos), slotPts, layout_rank::FacingForward(facing))));  // D-096: the front side first
	}
	std::sort(ranked.begin(), ranked.end(), layout_rank::SiteBefore);
	// no try cap (played: the best-ranked sites inside the block all face planned
	// slots and fail the exit test; 400 of them exhausted the cap and the lab
	// fell back to the pair's slot); the exit test is cheap and the flood fill
	// runs only for sites that pass it
	for (const layout_rank::SiteKey& r : ranked) {
		const AIFloat3 site(r.pos.x, 0.f, r.pos.z);
		AIFloat3 cp = site;
		cp.y = circuit->GetMap()->GetElevationAt(cp.x, cp.z);
		if (!circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), cp, facing)) {
			continue;
		}
		if (!cdef->IsMobile() && cdef->IsBuilder() && !IsExitClear(cdef, site, facing, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN)) {
			continue;  // D-074: a factory's exit stays clear of structures and planned slots (cheap: before the flood fill)
		}
		if (LeavesPocket(zone, cdef, site, facing)) {
			continue;
		}
		outPos = site;
		return r.slots;
	}
	return -1;
}

int CTerrainManager::PackNearGroupMost(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float reach, float flush, int group, const AIFloat3& seed)
{
	SSlowCall slow("PackNearGroupMost", circuit);
	AIFloat3 pos;
	const int score = PickMost(zone, cdef, nanoGroup, facing, reach, flush, seed, pos);
	if (score < 0) {
		return -1;
	}
	pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
	// like PackNearGroup: the slot stays armed for the pinned task's own search
	const int id = ReserveBuildingEx(cdef, pos, facing, 0, group, true, true, false, zone, true);
	if (id < 0) {
		return -1;
	}
	circuit->LOG("RESERVE: packed %s at (%.0f, %.0f) facing %i in zone %i where %i slots of group %i reach (id %i)",
			cdef->GetDef()->GetName(), pos.x, pos.z, facing, zone, score, nanoGroup, id);
	return id;
}

int CTerrainManager::PackNearBuiltPower(int zone, CCircuitDef* cdef, int nanoGroup, int facing,
		const AIFloat3& anchor, float margin)
{
	// Opt-in mechanism: policy chooses the project and safety margin. Existing
	// placement callers and ranking are untouched. Snapshot owned completed
	// static assistants once, on the AI thread; never query wrappers per candidate.
	if (cdef == nullptr || !std::isfinite(margin) || margin < 0.f
			|| !std::isfinite(anchor.x) || !std::isfinite(anchor.z)) return -1;
	performance::Scope measured(circuit, performance::PACK_GROUP);
	SSlowCall slow("PackNearBuiltPower", circuit);
	std::vector<layout_rank::BuiltPower> power;
	const int frame = circuit->GetLastFrame();
	for (const auto& [id, unit] : circuit->GetTeamUnits()) {
		if (unit == nullptr || unit->IsDead()) continue;
		const auto* def = unit->GetCircuitDef();
		if (def == nullptr || def->IsMobile() || !def->IsAbleToAssist()
				|| unit->GetUnit()->IsBeingBuilt() || def->GetBuildDistance() <= margin) continue;
		const AIFloat3 pos = unit->GetPos(frame);
		power.push_back({{pos.x, pos.z}, SQUARE(def->GetBuildDistance() - margin), def->GetBuildSpeed()});
	}
	if (power.empty()) return -1;
	// Reuse authoritative zone, reservations, allied-space and exit exclusions.
	// O(N + C*T + C log C), only on a new placement attempt, not per frame.
	const auto candidates = PackCandidates(zone, cdef, nanoGroup, facing, anchor, 0.f, 0.f, true);
	struct Site { AIFloat3 pos; float power; float distance; };
	std::vector<Site> sites;
	sites.reserve(candidates.size());
	for (const auto& candidate : candidates) {
		const float sum = layout_rank::PowerAt({candidate.pos.x, candidate.pos.z}, power);
		if (sum > 0.f) sites.push_back({candidate.pos, sum, candidate.anchorSq});
	}
	std::stable_sort(sites.begin(), sites.end(), [](const Site& a, const Site& b) {
		return layout_rank::BuiltPowerBefore(a.power, a.distance, b.power, b.distance);
	});
	int tried = 0;
	for (auto& site : sites) {
		if (++tried > 400) break;
		site.pos.y = circuit->GetMap()->GetElevationAt(site.pos.x, site.pos.z);
		if (!IsEngineBuildable(cdef, site.pos, facing) || LeavesPocket(zone, cdef, site.pos, facing)) continue;
		const int slot = ReserveBuildingEx(cdef, site.pos, facing, 0, 0, true, true, false, zone, true);
		if (slot >= 0) {
			circuit->LOG("RESERVE: live power %s at (%.0f, %.0f), %.0f BP/s (id %i)",
					cdef->GetDef()->GetName(), site.pos.x, site.pos.z, site.power * FRAMES_PER_SEC, slot);
			return slot;
		}
	}
	return -1;
}

int CTerrainManager::PackNearGroup(int zone, CCircuitDef* cdef, int nanoGroup, int facing, const AIFloat3& anchor,
		float maxReach, float minNanoDist, int group)
{
	performance::Scope measured(circuit, performance::PACK_GROUP);
	SSlowCall slow("PackNearGroup", circuit);
	constexpr int POCKET_TESTS_MAX = 40;  // D-090
	int pocketTests = 0;
	const auto candidates = PackCandidates(zone, cdef, nanoGroup, facing, anchor, maxReach, minNanoDist);
	int tried = 0;
	for (const SPackCandidate& c : candidates) {
		if (++tried > 400) {
			break;  // the zone is full of refused ground; say so below
		}
		AIFloat3 pos = c.pos;
		pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
		if (!circuit->GetMap()->IsPossibleToBuildAt(cdef->GetDef(), pos, facing)) {
			continue;  // D-073: the engine's own test; a box's unflat part refused an advanced fusion at serve time
		}
		if (!cdef->IsMobile() && cdef->IsBuilder() && !IsExitClear(cdef, c.pos, facing, EXIT_CLEAR_LENGTH, EXIT_CLEAR_MARGIN)) {
			continue;  // D-086: a factory packed nearest a turret keeps its exit clear (D-074)
		}
		if ((++pocketTests <= POCKET_TESTS_MAX) && LeavesPocket(zone, cdef, pos, facing)) {
			continue;  // D-072: never wall off free cells inside the box (D-090: at most POCKET_TESTS_MAX tests a call)
		}
		const int id = ReserveBuildingEx(cdef, pos, facing, 0, group, true, true, false, zone, true);
		if (id >= 0) {
			if (protectSupportRows) {
				// Audit the admitted, snapped footprint against live group slots.
				// Once per successful placement, not for every candidate/callback.
				layout_rank::SupportInteriors interiors;
				const auto members=groupSlots.find(nanoGroup);
				if (members!=groupSlots.end()) for (int slot : members->second) {
					const auto& support=reservations.at(slot);
					int2 a,b;
					if (support.def!=cdef && ReservationCells(support.def,support.pos,support.facing,a,b))
						interiors.Include(support.zone,{a.x,a.y,b.x,b.y});
				}
				int2 a,b;
				if (ReservationCells(cdef,reservations.at(id).pos,facing,a,b)
					&& interiors.OverlapsInterior({a.x,a.y,b.x,b.y}))
					circuit->LOG("[INVARIANT] INV-271 utility packing interrupted a support block slot=%i",id);
			}
			circuit->LOG("RESERVE: packed %s at (%.0f, %.0f) facing %i in zone %i, %.0f from a turret (id %i, group %i, %i candidates)",
					cdef->GetDef()->GetName(), pos.x, pos.z, facing, zone, std::sqrt(c.nanoSq), id, group, int(candidates.size()));
			return id;
		}
	}
	circuit->LOG("RESERVE: no room for %s in zone %i (%i candidates, %i tried)",
			cdef->GetDef()->GetName(), zone, int(candidates.size()), tried);
	return -1;
}

bool CTerrainManager::CanPackNearGroup(int zone, CCircuitDef* cdef, int nanoGroup, int facing, float maxReach, float minNanoDist)
{
	performance::Scope measured(circuit, performance::CAN_PACK);
	SSlowCall slow("CanPackNearGroup", circuit);
	const auto candidates = PackCandidates(zone, cdef, nanoGroup, facing, ZeroVector, maxReach, minNanoDist);
	int tried = 0;
	for (const SPackCandidate& c : candidates) {
		if (++tried > 40) {  // D-083: a yes/no asked many times a second; forty tries answer it
			break;
		}
		AIFloat3 pos = c.pos;
		pos.y = circuit->GetMap()->GetElevationAt(pos.x, pos.z);
		if (CanBeBuiltAt(cdef, pos)) {
			return true;
		}
	}
	return false;
}

AIFloat3 CTerrainManager::GetReservationPos(int id) const
{
	auto it = reservations.find(id);
	return (it == reservations.end()) ? AIFloat3(-RgtVector) : it->second.pos;
}

bool CTerrainManager::IsSlotDead(int id) const
{
	auto it = reservations.find(id);
	return (it != reservations.end()) && (it->second.serveFails >= kDeadSlotFails);
}

int CTerrainManager::GetReservationFacing(int id) const
{
	auto it = reservations.find(id);
	return (it == reservations.end()) ? -1 : it->second.facing;
}

CCircuitUnit* CTerrainManager::GetReservationUnit(int id) const
{
	auto it = reservations.find(id);
	if ((it == reservations.end()) || (it->second.unitId == 0)) {
		return nullptr;
	}
	return circuit->GetTeamUnit(it->second.unitId);
}

float CTerrainManager::FlatFraction(const AIFloat3& centre, int facing, float halfAcross, float halfAlong, float maxSlope) const
{
	SSlowCall slow("FlatFraction", circuit);
	const auto& slopes = terrainData->GetSlopeMap();
	const int xsize = terrainData->GetSlopeMapXSize();
	if (slopes.empty() || (xsize <= 0)) {
		return 1.f;
	}
	const int zsize = int(slopes.size()) / xsize;
	const float hx = ((facing & 1) == 0) ? halfAcross : halfAlong;
	const float hz = ((facing & 1) == 0) ? halfAlong : halfAcross;
	const float step = SQUARE_SIZE * 2;
	int total = 0, flat = 0;
	for (float dz = -hz; dz <= hz; dz += step) {
		for (float dx = -hx; dx <= hx; dx += step) {
			++total;
			const int xs = int(centre.x + dx) / (SQUARE_SIZE * 2);
			const int zs = int(centre.z + dz) / (SQUARE_SIZE * 2);
			if ((xs < 0) || (zs < 0) || (xs >= xsize) || (zs >= zsize)) {
				continue;  // off the map is not flat
			}
			if (slopes[zs * xsize + xs] <= maxSlope) {
				++flat;
			}
		}
	}
	return (total > 0) ? float(flat) / float(total) : 0.f;
}

std::string CTerrainManager::DescribeLayout() const
{
	std::string out = resourceLayout;
	char buf[160];
	const int cell = SQUARE_SIZE * 2;
	factoryCorridors.Describe(out);
	for (const auto& kv : zones) {
		const SZone& zn = kv.second;
		snprintf(buf, sizeof(buf), "%s:%i:%i:%i:0:%i:%i:z;", zn.corridor ? "corridor" : "zone", zn.id,
				(zn.c1.x + zn.c2.x) * cell / 2, (zn.c1.y + zn.c2.y) * cell / 2, (zn.c2.x - zn.c1.x) * cell, (zn.c2.y - zn.c1.y) * cell);
		out += buf;
	}
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		UnitDef* unitDef = r.def->GetDef();
		// Only the opt-in observer pays for this independent footprint audit.
		// It also detects incompatible saved plans without silently moving an
		// active construction task. The played probe separately verifies allied
		// resource cutout access inside the surrounding zone envelopes.
		if (IsResourceFootprintBlocked(r.def, r.pos, r.facing)) {
			circuit->LOG("[INVARIANT] INV-172 reserved footprint overlaps a resource site: %i", r.id);
		}
		const int w = (((r.facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2 * cell;
		const int d = (((r.facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2 * cell;
		const char state = (r.unitId != 0) ? 'b' : (r.consumed ? 's' : (r.claimed ? 'c' : (r.armed ? 'p' : 'h')));
		snprintf(buf, sizeof(buf), "slot:%s:%i:%i:%i:%i:%i:%c%s;", unitDef->GetName(), int(r.pos.x), int(r.pos.z), r.facing, w, d,
				state, r.tenant ? "t" : "");
		out += buf;
	}
	// Eco pads (PlanEconomyPad, FRONT's mini TECH pad): blueprint bays not held yet, because the
	// opening's T1 eco or a unit still stands there (RestoreEconomyPad takes them later), as state
	// 'q'. Without them the overlay shows a pad with holes. Only the opt-in observer pays:
	// O(pads x <=84 sites x log R), no engine calls.
	static const std::string padTag = ".minSupport";
	for (const auto& kv : layoutInts) {
		const std::string& key = kv.first;
		if (key.size() <= padTag.size() || key.compare(key.size() - padTag.size(), padTag.size(), padTag) != 0) {
			continue;
		}
		const std::string name = key.substr(0, key.size() - padTag.size());
		if (GetLayoutInt(name + ".zone", 0) <= 0) {
			continue;
		}
		CCircuitDef* defs[3] = {circuit->GetCircuitDefSafe(GetLayoutInt(name + ".defS", -1)),
			circuit->GetCircuitDefSafe(GetLayoutInt(name + ".defR", -1)), circuit->GetCircuitDefSafe(GetLayoutInt(name + ".defC", -1))};
		if (defs[0] == nullptr || defs[1] == nullptr || defs[2] == nullptr) {
			continue;
		}
		const auto plan = PadPlanFromLayout(*this, name, defs[0], defs[1], defs[2]);
		for (const auto* s : PadBlueprint(plan, GetLayoutInt(name + ".converters", 0))) {
			CCircuitDef* def = defs[s->family];
			const AIFloat3 pos = Pos2BuildPos(def, AIFloat3(s->slot.centre.x2 * 8.f, 0.f, s->slot.centre.z2 * 8.f), s->slot.facing);
			if (FindSlotAt(def, pos) >= 0) {
				continue;  // held: listed above
			}
			UnitDef* ud = def->GetDef();
			const int w = (((s->slot.facing & 1) == 0) ? ud->GetXSize() : ud->GetZSize()) / 2 * cell;
			const int d = (((s->slot.facing & 1) == 1) ? ud->GetXSize() : ud->GetZSize()) / 2 * cell;
			snprintf(buf, sizeof(buf), "slot:%s:%i:%i:%i:%i:%i:q;", ud->GetName(), int(pos.x), int(pos.z), s->slot.facing, w, d);
			out += buf;
		}
	}
	return out;
}

std::string CTerrainManager::DescribeBuildIntents(int maxEntries) const
{
	// Build jobs placed when queued (script Enqueue at a chosen spot, native placement) that hold no
	// registry slot: FRONT's eco ladder, converters, porc, tactical sites, AA and the like. TECH and AIR
	// plan such sites ahead as registry slots; these only hold the ordinary site claim every job takes
	// (ReserveBuildSite, shared with allies). State i = claim held, x = claim refused (the ground is
	// taken by an ally's plan, a corridor or a clearing lease), so the job waits. Only jobs with a
	// decided spot, not started (a started one stands on the map). Mex/geo spots are listed as
	// resources already. Only the opt-in observer pays: O(tasks x log R), no engine calls.
	std::string out;
	if (maxEntries <= 0) {
		return out;
	}
	char buf[160];
	const int cell = SQUARE_SIZE * 2;
	int count = 0;
	CBuilderManager* builderMgr = circuit->GetBuilderManager();
	for (int t = static_cast<int>(IBuilderTask::BuildType::FACTORY); t <= static_cast<int>(IBuilderTask::BuildType::CONVERT); ++t) {
		const IBuilderTask::BuildType type = static_cast<IBuilderTask::BuildType>(t);
		if (type == IBuilderTask::BuildType::GEO || type == IBuilderTask::BuildType::GEOUP) {
			continue;
		}
		for (const IBuilderTask* task : builderMgr->GetTasks(type)) {
			CCircuitDef* def = task->GetBuildDef();
			const AIFloat3& pos = task->GetBuildPos();
			if (def == nullptr || task->GetTarget() != nullptr || !geom::is_valid(pos) || FindSlotAt(def, pos) >= 0) {
				continue;
			}
			UnitDef* ud = def->GetDef();
			const int facing = task->GetFacing();
			const int w = (((facing & 1) == 0) ? ud->GetXSize() : ud->GetZSize()) / 2 * cell;
			const int d = (((facing & 1) == 1) ? ud->GetXSize() : ud->GetZSize()) / 2 * cell;
			snprintf(buf, sizeof(buf), "slot:%s:%i:%i:%i:%i:%i:%c;", ud->GetName(), int(pos.x), int(pos.z), facing, w, d,
					task->HasBuildSiteClaim() ? 'i' : 'x');
			out += buf;
			if (++count >= maxEntries) {
				return out;
			}
		}
	}
	return out;
}

void CTerrainManager::ResetLayout()
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	// A task may already own a consumed or merely claimed slot. Stop those
	// tasks before deleting the registry so none can build from a stale pin
	// after a runtime role change.
	circuit->GetBuilderManager()->AbortLayoutTasks();
	std::vector<int> ids;
	for (const auto& kv : reservations) {
		ids.push_back(kv.first);
	}
	for (int id : ids) {
		ReleaseReservation(id);
	}
	std::vector<int> zids;
	for (const auto& kv : zones) {
		zids.push_back(kv.first);
	}
	for (int id : zids) {
		ReleaseZone(id);
	}
	pinnedReservation = -1;
	pinnedReservationRequired = false;
	reservationSearch = false;
	lastReservedId = -1;
	lastReservedFacing = -1;
	layoutGroups.clear();
	layoutZones.clear();
	const int corridorPromoted = GetLayoutInt("native.factoryRoutes.promoted", 0);
	layoutInts.clear();
	layoutInts["native.factoryRoutes.promoted"] = corridorPromoted;
	SavePlacementPolicy();
	factoryCorridors.OnLayoutReset();
    if (buildSiteReservations) layoutInts["native.ordinarySites"] = 1;
	factoryLineReady = false;
	factoryLineFacing = UNIT_FACING_SOUTH;
	factoryRearCentre = {};
	factoryLineLeft2 = 0;
	factoryLineRight2 = 0;
	layoutNanoDefId = -1;
	nextFactoryCluster = 1;
	circuit->LOG("RESERVE: layout reset (%i reservations, %i zones released)", (int)ids.size(), (int)zids.size());
}

/*
 * Save/load (CR-003). The registry, the zones and the cells they own, the
 * counters and the flag. Blocking marks are rebuilt on load: zone cells and
 * unserved plain slots are marked again, a cell under a structure is left to
 * the structure (its blocker was added when the unit was re-registered).
 */
void CTerrainManager::SaveLayout(std::ostream& os) const
{
	utils::binary_write(os, layoutEnabled);
	utils::binary_write(os, nextReservationId);
	utils::binary_write(os, nextGroupId);
	utils::binary_write(os, nextZoneId);
	utils::binary_write(os, reservationMatchRadius);
	utils::binary_write(os, factoryLineReady);
	utils::binary_write(os, factoryLineFacing);
	utils::binary_write(os, factoryRearCentre.x2);
	utils::binary_write(os, factoryRearCentre.z2);
	utils::binary_write(os, factoryLineLeft2);
	utils::binary_write(os, factoryLineRight2);
	utils::binary_write(os, layoutNanoDefId);
	utils::binary_write(os, nextFactoryCluster);
	uint32_t groupNameCount = static_cast<uint32_t>(layoutGroups.size());
	utils::binary_write(os, groupNameCount);
	for (const auto& named : layoutGroups) {
		WriteLayoutString(os, named.first);
		utils::binary_write(os, named.second);
	}
	uint32_t zoneNameCount = static_cast<uint32_t>(layoutZones.size());
	utils::binary_write(os, zoneNameCount);
	for (const auto& named : layoutZones) {
		WriteLayoutString(os, named.first);
		utils::binary_write(os, named.second);
	}
	uint32_t intCount = static_cast<uint32_t>(layoutInts.size());
	utils::binary_write(os, intCount);
	for (const auto& named : layoutInts) {
		WriteLayoutString(os, named.first);
		utils::binary_write(os, named.second);
	}
	uint32_t zcount = zones.size();
	utils::binary_write(os, zcount);
	for (const auto& kv : zones) {
		const SZone& zn = kv.second;
		utils::binary_write(os, zn.id);
		utils::binary_write(os, zn.c1.x);
		utils::binary_write(os, zn.c1.y);
		utils::binary_write(os, zn.c2.x);
		utils::binary_write(os, zn.c2.y);
		utils::binary_write(os, zn.corridor);
		utils::binary_write(os, zn.cells);
		for (int z = zn.c1.y; z < zn.c2.y; ++z) {
			for (int x = zn.c1.x; x < zn.c2.x; ++x) {
				const uint8_t owned = (ZoneAt(x, z) == zn.id) ? 1 : 0;
				utils::binary_write(os, owned);
			}
		}
	}
	uint32_t rcount = reservations.size();
	utils::binary_write(os, rcount);
	for (const auto& kv : reservations) {
		const SReservation& r = kv.second;
		const CCircuitDef::Id defId = r.def->GetId();
		utils::binary_write(os, r.id);
		utils::binary_write(os, defId);
		utils::binary_write(os, r.pos.x);
		utils::binary_write(os, r.pos.y);
		utils::binary_write(os, r.pos.z);
		utils::binary_write(os, r.facing);
		utils::binary_write(os, r.group);
		utils::binary_write(os, r.untilFrame);
		utils::binary_write(os, r.consumed);
		utils::binary_write(os, r.armed);
		utils::binary_write(os, r.anyReach);
		utils::binary_write(os, r.tenant);
		utils::binary_write(os, r.zone);
		utils::binary_write(os, r.unitId);
		utils::binary_write(os, r.order);
		utils::binary_write(os, r.claimed);
	}
#ifdef DEBUG_SAVELOAD
	circuit->LOG("%s | zones=%i | reservations=%i", __PRETTY_FUNCTION__, zcount, rcount);
#endif
}

void CTerrainManager::LoadLayout(std::istream& is)
{
	factoryCorridors.Clear();
	ResetLayout();
	bool savedEnabled = false;
	utils::binary_read(is, savedEnabled);
	layoutEnabled = savedEnabled && layoutConfigured;
	utils::binary_read(is, nextReservationId);
	utils::binary_read(is, nextGroupId);
	utils::binary_read(is, nextZoneId);
	utils::binary_read(is, reservationMatchRadius);
	utils::binary_read(is, factoryLineReady);
	utils::binary_read(is, factoryLineFacing);
	utils::binary_read(is, factoryRearCentre.x2);
	utils::binary_read(is, factoryRearCentre.z2);
	utils::binary_read(is, factoryLineLeft2);
	utils::binary_read(is, factoryLineRight2);
	utils::binary_read(is, layoutNanoDefId);
	utils::binary_read(is, nextFactoryCluster);
	layoutGroups.clear();
	layoutZones.clear();
	layoutInts.clear();
	for (auto kind : {allied_layout::Reservations::SLOT, allied_layout::Reservations::ZONE, allied_layout::Reservations::EXIT})
        circuit->GetAllyTeam()->GetLayoutReservations().RemoveKind(circuit->GetTeamId(), kind);
	zones.clear();
	reservations.clear();
	scopedSlots.clear();
    groupSlots.clear();
    activeLayoutZones.clear();
    clearingZones.clear();
    lostSlots.clear();
    refilledSlots.clear();
	localReservations.Clear();
	uint32_t groupNameCount = 0;
	utils::binary_read(is, groupNameCount);
	for (uint32_t i = 0; i < groupNameCount; ++i) {
		std::string name;
		int id = 0;
		if (!ReadLayoutString(is, name)) {
			return;
		}
		utils::binary_read(is, id);
		layoutGroups[name] = id;
	}
	uint32_t zoneNameCount = 0;
	utils::binary_read(is, zoneNameCount);
	for (uint32_t i = 0; i < zoneNameCount; ++i) {
		std::string name;
		int id = 0;
		if (!ReadLayoutString(is, name)) {
			return;
		}
		utils::binary_read(is, id);
		layoutZones[name] = id;
	}
	uint32_t intCount = 0;
	utils::binary_read(is, intCount);
	for (uint32_t i = 0; i < intCount; ++i) {
		std::string name;
		int value = 0;
		if (!ReadLayoutString(is, name)) {
			return;
		}
		utils::binary_read(is, value);
		layoutInts[name] = value;
	}
	if (zoneMap.size() != blockingMap.grid.size()) {
		zoneMap.assign(blockingMap.grid.size(), 0);
	} else {
		std::fill(zoneMap.begin(), zoneMap.end(), 0);
	}
    SetLayoutPriority(GetLayoutInt("native.priority", 0));
	const SBlockingMap::SM all = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	uint32_t zcount = 0;
	utils::binary_read(is, zcount);
	for (uint32_t i = 0; i < zcount; ++i) {
		SZone zn;
		utils::binary_read(is, zn.id);
		utils::binary_read(is, zn.c1.x);
		utils::binary_read(is, zn.c1.y);
		utils::binary_read(is, zn.c2.x);
		utils::binary_read(is, zn.c2.y);
		utils::binary_read(is, zn.corridor);
		utils::binary_read(is, zn.cells);
		for (int z = zn.c1.y; z < zn.c2.y; ++z) {
			for (int x = zn.c1.x; x < zn.c2.x; ++x) {
				uint8_t owned = 0;
				utils::binary_read(is, owned);
				if ((owned == 0) || !blockingMap.IsInBounds(x, z)) {
					continue;
				}
				zoneMap[z * blockingMap.columns + x] = zn.id;
				blockingMap.AddReservationUnderlay(x, z, all);
			}
		}
		zones[zn.id] = zn;
		ShareZone(zn.id);
	}
	uint32_t rcount = 0;
	utils::binary_read(is, rcount);
	for (uint32_t i = 0; i < rcount; ++i) {
		SReservation r;
		CCircuitDef::Id defId;
		utils::binary_read(is, r.id);
		utils::binary_read(is, defId);
		utils::binary_read(is, r.pos.x);
		utils::binary_read(is, r.pos.y);
		utils::binary_read(is, r.pos.z);
		utils::binary_read(is, r.facing);
		utils::binary_read(is, r.group);
		utils::binary_read(is, r.untilFrame);
		utils::binary_read(is, r.consumed);
		utils::binary_read(is, r.armed);
		utils::binary_read(is, r.anyReach);
		utils::binary_read(is, r.tenant);
		utils::binary_read(is, r.zone);
		utils::binary_read(is, r.unitId);
		utils::binary_read(is, r.order);
		utils::binary_read(is, r.claimed);
		r.def = circuit->GetCircuitDef(defId);
		if (r.def == nullptr) {
			continue;
		}
		reservations[r.id] = r;
		IndexReservation(r.id);
		ShareSlot(r.id);
		if (!r.consumed && (r.zone == 0)) {
			int2 c1, c2;
			if (ReservationCells(r.def, r.pos, r.facing, c1, c2)) {
				MarkReservation(c1, c2, true);
			}
		}
	}
    // Reuse the named state format; task claims rebuild as tasks load next.
    const auto ordinary = layoutInts.find("native.ordinarySites");
    SetBuildSiteReservations(ordinary != layoutInts.end() && ordinary->second != 0);
	LoadPlacementPolicy();
	factoryCorridors.Load();
	circuit->LOG("RESERVE: layout loaded: %i zones, %i reservations, %s", (int)zones.size(), (int)reservations.size(), layoutEnabled ? "on" : "off");
}

//AIFloat3 CTerrainManager::FindSpringBuildSite(CCircuitDef* cdef, const AIFloat3& pos, float searchRadius, int facing)
//{
//	return circuit->GetMap()->FindClosestBuildSite(cdef->GetDef(), pos, searchRadius, 0, facing);
//}

void CTerrainManager::DoLineOfDef(const AIFloat3& start, const AIFloat3& end, CCircuitDef* buildDef,
		std::function<void (const AIFloat3& pos, CCircuitDef* buildDef)> exec) const
{
	const AIFloat3 delta = end - start;
	float xsize, zsize;

	auto search = blockInfos.find(buildDef->GetId());
	if (search != blockInfos.end()) {
		xsize = search->second->GetXSize() * 2 * SQUARE_SIZE;
		zsize = search->second->GetZSize() * 2 * SQUARE_SIZE;
	} else {
		xsize = buildDef->GetDef()->GetXSize() * SQUARE_SIZE;
		zsize = buildDef->GetDef()->GetZSize() * SQUARE_SIZE;
	}
	// NOTE: Ignore facing for simplicity, hence turn rectangles into squares
	xsize = zsize = std::max(xsize, zsize);

	const int xnum = (int)((math::fabs(delta.x) + xsize * 1.4f) / xsize);
	const int znum = (int)((math::fabs(delta.z) + zsize * 1.4f) / zsize);

	float xstep = (int)((0 < delta.x) ? xsize : -xsize);
	float zstep = (int)((0 < delta.z) ? zsize : -zsize);

	const bool xDominatesZ = (math::fabs(delta.x) > math::fabs(delta.z));

	if (xDominatesZ) {
		zstep = xstep * delta.z / (delta.x ? delta.x : 1);
	} else {
		xstep = zstep * delta.x / (delta.z ? delta.z : 1);
	}

	int n = xDominatesZ ? xnum : znum, x = start.x, z = start.z;
	for (int i = 0; i < n; ++i) {
		exec(AIFloat3(x, 0.f, z), buildDef);

		x += xstep;
		z += zstep;
	}
}

AIFloat3 CTerrainManager::GetRandomMovePosition(CCircuitUnit* unit)
{
	float x = rand() % GetTerrainWidth();
	float z = rand() % GetTerrainHeight();
	AIFloat3 pos(x, circuit->GetMap()->GetElevationAt(x, z), z);
	return GetMovePosition(unit->GetArea(), pos);
}

const SBlockingMap& CTerrainManager::GetBlockingMap()
{
	if (circuit->IsAllyAware()) {
		MarkAllyBuildings();
	}
	return blockingMap;
}

bool CTerrainManager::IsZoneAlly(const AIFloat3& pos) const
{
	// Forward layout searches can approach or cross the map edge. Invalid
	// positions are excluded by callers, so never index a negative/coerced
	// low-resolution ally cell.
	if (!geom::is_in_map(pos)) {
		return true;
	}
	const int x = int(pos.x) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE);
	const int z = int(pos.z) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE);
	// A position off the map has no ally cell; unchecked, the lookup read outside gridAlly
	// (access violation from a layout candidate past the map edge, Starwatcher 2026-10-26)
	if (x < 0 || z < 0 || x >= blockingMap.columnsAlly || z >= blockingMap.rowsAlly) return false;
	return blockingMap.IsZoneAlly(x, z);
}

float CTerrainManager::SetAllyZoneRange(float range)
{
	allyZoneCells = circuit->IsAllyBaseAvoid() ? int(range * 2) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE) : 0;
	return allyZoneCells * GRID_RATIO_ALLY * BUILD_SQUARE_SIZE / 2;
}

bool CTerrainManager::ResignAllyBuilding(CCircuitUnit* unit)
{
	auto it = markedAllies.cbegin();
	while (it != markedAllies.cend()) {
		if (it->unitId == unit->GetId()) {
			markedAllies.erase(it);
			return true;
		}
		++it;
	}
	return false;
}

void CTerrainManager::ApplyAuthority()
{
	for (SStructure& building : markedAllies) {
		building.cdef = circuit->GetCircuitDef(building.cdef->GetId());
	}
}

void CTerrainManager::MarkAllyBuildings()
{
	if (markFrame /*+ FRAMES_PER_SEC*/ >= circuit->GetLastFrame()) {
		return;
	}
	markFrame = circuit->GetLastFrame();

	circuit->UpdateFriendlyUnits();
	const auto& friendlies = circuit->GetAllyTeam()->GetFriendlyStructures();
	const int teamId = circuit->GetTeamId();
	const int frame = circuit->GetLastFrame();

	decltype(markedAllies) prevUnits = std::move(markedAllies);
	markedAllies.clear();
	auto first1  = friendlies.begin();
	auto last1   = friendlies.end();
	auto first2  = prevUnits.begin();
	auto last2   = prevUnits.end();
	auto d_first = std::back_inserter(markedAllies);
	auto addStructure = [this, &d_first, frame](CAllyUnit* unit) {
		SStructure building;
		building.unitId = unit->GetId();
		building.cdef = unit->GetCircuitDef();
		building.facing = unit->GetUnit()->GetBuildingFacing();
		building.pos = unit->GetPos(frame) + building.cdef->GetMidPosOffset(building.facing);
		*d_first++ = building;
//		if (!building.cdef->IsMex()) {  // mex positions are marked on start and must not change
			MarkBlocker(building, true);
//		}
		if (building.cdef->IsBuilder()) {
			MarkZoneAlly(building.pos, true);
		}
	};
	auto delStructure = [this](const SStructure& building) {
//		if (!building.cdef->IsMex()) {  // mex positions are marked on start and must not change
			MarkBlocker(building, false);
//		}
		if (building.cdef->IsBuilder()) {
			MarkZoneAlly(building.pos, false);
		}
	};

	// @see std::set_symmetric_difference + std::set_intersection
	while (first1 != last1) {
		CAllyUnit* unit = first1->second;
		if (unit->GetCircuitDef()->IsMobile() || (unit->GetUnit()->GetTeam() == teamId)) {
			++first1;
			continue;
		}
		if (first2 == last2) {
			addStructure(unit);  // everything else in first1..last1 is new units
			while (++first1 != last1) {
				CAllyUnit* unit = first1->second;
				if (unit->GetCircuitDef()->IsMobile() || (unit->GetUnit()->GetTeam() == teamId)) {
					continue;
				}
				addStructure(unit);
			}
			break;
		}

		if (first1->first < first2->unitId) {
			addStructure(unit);  // new unit
			++first1;  // advance friendlies
		} else {
			if (first2->unitId < first1->first) {
				delStructure(*first2);  // dead unit
			} else {
				*d_first++ = *first2;  // old unit
				++first1;  // advance friendlies
			}
			++first2;  // advance prevUnits
		}
	}
	while (first2 != last2) {  // everything else in first2..last2 is dead units
		delStructure(*first2++);
	}
}

const CTerrainManager::SearchOffsets& CTerrainManager::GetSearchOffsetTable(int radius)
{
	static std::vector<SSearchOffset> searchOffsets;
	unsigned int size = radius * radius * 4;
	if (size > searchOffsets.size()) {
		searchOffsets.resize(size);

		for (int y = 0; y < radius * 2; y++) {
			for (int x = 0; x < radius * 2; x++) {
				SSearchOffset& i = searchOffsets[y * radius * 2 + x];

				i.dx = x - radius;
				i.dy = y - radius;
				i.qdist = i.dx * i.dx + i.dy * i.dy;
			}
		}

		auto searchOffsetComparator = [](const SSearchOffset& a, const SSearchOffset& b) {
			return a.qdist < b.qdist;
		};
		std::sort(searchOffsets.begin(), searchOffsets.end(), searchOffsetComparator);
	}

	return searchOffsets;
}

const CTerrainManager::SearchOffsetsLow& CTerrainManager::GetSearchOffsetTableLow(int radius)
{
	static SearchOffsetsLow searchOffsetsLow;
	int radiusLow = radius / GRID_RATIO_LOW;
	unsigned int sizeLow = radiusLow * radiusLow * 4;
	if (sizeLow > searchOffsetsLow.size()) {
		searchOffsetsLow.resize(sizeLow);

		SearchOffsets searchOffsets;
		searchOffsets.resize(radius * radius * 4);
		for (int y = 0; y < radius * 2; y++) {
			for (int x = 0; x < radius * 2; x++) {
				SSearchOffset& i = searchOffsets[y * radius * 2 + x];
				i.dx = x - radius + GRID_RATIO_LOW / 2;
				i.dy = y - radius + GRID_RATIO_LOW / 2;
				i.qdist = i.dx * i.dx + i.dy * i.dy;  // from corner low-res cell
//				i.qdist = SQUARE(x - radius) + SQUARE(y - radius);  // from center of low-res cell
			}
		}

		auto searchOffsetComparator = [](const SSearchOffset& a, const SSearchOffset& b) {
			return a.qdist < b.qdist;
		};
		for (int yl = 0; yl < radiusLow * 2; yl++) {
			for (int xl = 0; xl < radiusLow * 2; xl++) {
				SSearchOffsetLow& il = searchOffsetsLow[yl * radiusLow * 2 + xl];
				il.dx = xl - radiusLow;
				il.dy = yl - radiusLow;
				il.qdist = il.dx * il.dx + il.dy * il.dy;

				il.ofs.reserve(GRID_RATIO_LOW * GRID_RATIO_LOW);
				const int xi = xl * GRID_RATIO_LOW;
				for (int y = yl * GRID_RATIO_LOW; y < (yl + 1) * GRID_RATIO_LOW; y++) {
					for (int x = xi; x < xi + GRID_RATIO_LOW; x++) {
						il.ofs.push_back(searchOffsets[y * radius * 2 + x]);
					}
				}

				std::sort(il.ofs.begin(), il.ofs.end(), searchOffsetComparator);
			}
		}

		auto searchOffsetLowComparator = [](const SSearchOffsetLow& a, const SSearchOffsetLow& b) {
			return a.qdist < b.qdist;
		};
		std::sort(searchOffsetsLow.begin(), searchOffsetsLow.end(), searchOffsetLowComparator);
	}

	return searchOffsetsLow;
}

AIFloat3 CTerrainManager::FindBuildSiteLow(CCircuitDef* cdef, const AIFloat3& pos,
		float searchRadius, int facing, TerrainPredicate& predicate)
{
	UnitDef* unitDef = cdef->GetDef();
	const int xsize = (((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	const int zsize = (((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;

	const SBlockingMap::SM notIgnore = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);
	auto isOpenSite = [this, notIgnore](const int2& s1, const int2& s2) {
		for (int z = s1.y; z < s2.y; z++) {
			for (int x = s1.x; x < s2.x; x++) {
				if (blockingMap.IsBlocked(x, z, notIgnore)) {
					return false;
				}
			}
		}
		return true;
	};

	const int endr = (int)(searchRadius / (SQUARE_SIZE * 2));
	const SearchOffsetsLow& ofsLow = GetSearchOffsetTableLow(endr);
	const int endrLow = endr / GRID_RATIO_LOW;

	const int centerX = int(pos.x / (SQUARE_SIZE * 2 * GRID_RATIO_LOW));
	const int centerZ = int(pos.z / (SQUARE_SIZE * 2 * GRID_RATIO_LOW));

	const int cornerX1 = int(pos.x / (SQUARE_SIZE * 2)) - (xsize / 2);
	const int cornerZ1 = int(pos.z / (SQUARE_SIZE * 2)) - (zsize / 2);

	AIFloat3 probePos(ZeroVector);
	CMap* map = circuit->GetMap();

	for (int soLow = 0; soLow < endrLow * endrLow * 4; soLow++) {
		int xlow = centerX + ofsLow[soLow].dx;
		int zlow = centerZ + ofsLow[soLow].dy;
		if (!blockingMap.IsInBoundsLow(xlow, zlow) || blockingMap.IsBlockedLow(xlow, zlow, notIgnore)) {
			continue;
		}

		probePos.x = (xlow * 2 + 1) * SQUARE_SIZE * GRID_RATIO_LOW;
		probePos.z = (zlow * 2 + 1) * SQUARE_SIZE * GRID_RATIO_LOW;
		if (!CanBeBuiltAtSafe(cdef, probePos)) {
			continue;
		}

		const SearchOffsets& ofs = ofsLow[soLow].ofs;
		for (int so = 0; so < GRID_RATIO_LOW * GRID_RATIO_LOW; so++) {
			int2 s1(cornerX1 + ofs[so].dx, cornerZ1 + ofs[so].dy);
			int2 s2(    s1.x + xsize,          s1.y + zsize);
			if (!blockingMap.IsInBounds(s1, s2) || !isOpenSite(s1, s2)) {
				continue;
			}

			probePos.x = (s1.x + s2.x) * SQUARE_SIZE;
			probePos.z = (s1.y + s2.y) * SQUARE_SIZE;
			if (CanBeBuiltAtSafe(cdef, probePos) && map->IsPossibleToBuildAt(unitDef, probePos, facing)) {
				probePos.y = map->GetElevationAt(probePos.x, probePos.z);
				if (predicate(probePos)) {
					return probePos;
				}
			}
		}
	}

	return -RgtVector;
}

AIFloat3 CTerrainManager::FindBuildSiteByMask(CCircuitDef* cdef, const AIFloat3& pos,
		float searchRadius, int facing, IBlockMask* mask, TerrainPredicate& predicate)
{
	int xmsize = mask->GetXSize();
	int zmsize = mask->GetZSize();

	UnitDef* unitDef = cdef->GetDef();
	int xssize, zssize;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH:
		case UNIT_FACING_NORTH: {
			xssize = unitDef->GetXSize() / 2;
			zssize = unitDef->GetZSize() / 2;
		} break;
		case UNIT_FACING_EAST:
		case UNIT_FACING_WEST: {
			xmsize = mask->GetZSize();
			zmsize = mask->GetXSize();
			xssize = unitDef->GetZSize() / 2;
			zssize = unitDef->GetXSize() / 2;
		} break;
	}

#define DECLARE_TEST(testName, facingType)																	\
	auto testName = [this, mask, notIgnore, structMask](const int2& m1, const int2& m2, const int2& om) {	\
		for (int z = m1.y, zm = om.y; z < m2.y; z++, zm++) {												\
			for (int x = m1.x, xm = om.x; x < m2.x; x++, xm++) {											\
				switch (mask->facingType(xm, zm)) {															\
					case IBlockMask::BlockType::BLOCK: {													\
						if (blockingMap.IsStructed(x, z, structMask)) {										\
							return false;																	\
						}																					\
					} break;																				\
					case IBlockMask::BlockType::STRUCT: {													\
						if (blockingMap.IsBlocked(x, z, notIgnore)) {										\
							return false;																	\
						}																					\
					} break;																				\
					case IBlockMask::BlockType::OPEN: {														\
					} break;																				\
				}																							\
			}																								\
		}																									\
		return true;																						\
	};

	const int endr = (int)(searchRadius / (SQUARE_SIZE * 2));
	const SearchOffsets& ofs = GetSearchOffsetTable(endr);

	int2 structCorner;
	structCorner.x = int(pos.x / (SQUARE_SIZE * 2)) - (xssize / 2);
	structCorner.y = int(pos.z / (SQUARE_SIZE * 2)) - (zssize / 2);

	const int2& offset = mask->GetStructOffset(facing);
	int2 maskCorner = structCorner - offset;

	const int notIgnore = ~mask->GetIgnoreMask();
	SBlockingMap::StructMask structMask = SBlockingMap::GetStructMask(mask->GetStructType());

	AIFloat3 probePos(ZeroVector);
	CMap* map = circuit->GetMap();

#define DO_TEST(testName)																				\
	for (int so = 0; so < endr * endr * 4; so++) {														\
		int2 s1(structCorner.x + ofs[so].dx, structCorner.y + ofs[so].dy);								\
		int2 s2(          s1.x + xssize,               s1.y + zssize);									\
		if (!blockingMap.IsInBounds(s1, s2)) {															\
			continue;																					\
		}																								\
																										\
		probePos.x = (s1.x + s2.x) * SQUARE_SIZE;														\
		probePos.z = (s1.y + s2.y) * SQUARE_SIZE;														\
		if (!CanBeBuiltAtSafe(cdef, probePos)) {														\
			continue;																					\
		}																								\
																										\
		int2 m1(maskCorner.x + ofs[so].dx, maskCorner.y + ofs[so].dy);									\
		int2 m2(        m1.x + xmsize,             m1.y + zmsize);										\
		int2 om = m1;																					\
		blockingMap.Bound(m1, m2);																		\
		om = m1 - om;																					\
		if (!testName(m1, m2, om)) {																	\
			continue;																					\
		}																								\
																										\
		if (map->IsPossibleToBuildAt(unitDef, probePos, facing)) {										\
			probePos.y = map->GetElevationAt(probePos.x, probePos.z);									\
			if (predicate(probePos)) {																	\
				return probePos;																		\
			}																							\
		}																								\
	}

	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: {
			DECLARE_TEST(isOpenSouth, GetTypeSouth);
			DO_TEST(isOpenSouth);
		} break;
		case UNIT_FACING_EAST: {
			DECLARE_TEST(isOpenEast, GetTypeEast);
			DO_TEST(isOpenEast);
		} break;
		case UNIT_FACING_NORTH: {
			DECLARE_TEST(isOpenNorth, GetTypeNorth);
			DO_TEST(isOpenNorth);
		} break;
		case UNIT_FACING_WEST: {
			DECLARE_TEST(isOpenWest, GetTypeWest);
			DO_TEST(isOpenWest);
		} break;
	}
#undef DO_TEST
#undef DECLARE_TEST

	return -RgtVector;
}

AIFloat3 CTerrainManager::FindBuildSiteByMaskLow(CCircuitDef* cdef, const AIFloat3& pos,
		float searchRadius, int facing, IBlockMask* mask, TerrainPredicate& predicate)
{
	UnitDef* unitDef = cdef->GetDef();
	int xmsize, zmsize, xssize, zssize;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH:
		case UNIT_FACING_NORTH: {
			xmsize = mask->GetXSize();
			zmsize = mask->GetZSize();
			xssize = unitDef->GetXSize() / 2;
			zssize = unitDef->GetZSize() / 2;
		} break;
		case UNIT_FACING_EAST:
		case UNIT_FACING_WEST: {
			xmsize = mask->GetZSize();
			zmsize = mask->GetXSize();
			xssize = unitDef->GetZSize() / 2;
			zssize = unitDef->GetXSize() / 2;
		} break;
	}

#define DECLARE_TEST_LOW(testName, facingType)																\
	auto testName = [this, mask, notIgnore, structMask](const int2& m1, const int2& m2, const int2& om) {	\
		for (int z = m1.y, zm = om.y; z < m2.y; z++, zm++) {												\
			for (int x = m1.x, xm = om.x; x < m2.x; x++, xm++) {											\
				switch (mask->facingType(xm, zm)) {															\
					case IBlockMask::BlockType::BLOCK: {													\
						if (blockingMap.IsStructed(x, z, structMask)) {										\
							return false;																	\
						}																					\
						break;																				\
					}																						\
					case IBlockMask::BlockType::STRUCT: {													\
						if (blockingMap.IsBlocked(x, z, notIgnore)) {										\
							return false;																	\
						}																					\
						break;																				\
					}																						\
					case IBlockMask::BlockType::OPEN: {														\
					} break;																				\
				}																							\
			}																								\
		}																									\
		return true;																						\
	};

	const int endr = (int)(searchRadius / (SQUARE_SIZE * 2));
	const SearchOffsetsLow& ofsLow = GetSearchOffsetTableLow(endr);
	const int endrLow = endr / GRID_RATIO_LOW;

	int2 structCorner;
	structCorner.x = int(pos.x / (SQUARE_SIZE * 2)) - (xssize / 2);
	structCorner.y = int(pos.z / (SQUARE_SIZE * 2)) - (zssize / 2);

	const int2& offset = mask->GetStructOffset(facing);
	int2 maskCorner = structCorner - offset;

	int2 structCenter;
	structCenter.x = int(pos.x / (SQUARE_SIZE * 2 * GRID_RATIO_LOW));
	structCenter.y = int(pos.z / (SQUARE_SIZE * 2 * GRID_RATIO_LOW));

	const int notIgnore = ~mask->GetIgnoreMask();
	SBlockingMap::StructMask structMask = SBlockingMap::GetStructMask(mask->GetStructType());

	AIFloat3 probePos(ZeroVector);
	CMap* map = circuit->GetMap();

#define DO_TEST_LOW(testName)																					\
	for (int soLow = 0; soLow < endrLow * endrLow * 4; soLow++) {												\
		int2 low(structCenter.x + ofsLow[soLow].dx, structCenter.y + ofsLow[soLow].dy);							\
		if (!blockingMap.IsInBoundsLow(low.x, low.y) || blockingMap.IsBlockedLow(low.x, low.y, notIgnore)) {	\
			continue;																							\
		}																										\
																												\
		probePos.x = (low.x * 2 + 1) * SQUARE_SIZE * GRID_RATIO_LOW;											\
		probePos.z = (low.y * 2 + 1) * SQUARE_SIZE * GRID_RATIO_LOW;											\
		if (!CanBeBuiltAtSafe(cdef, probePos)) {																\
			continue;																							\
		}																										\
																												\
		const SearchOffsets& ofs = ofsLow[soLow].ofs;															\
		for (int so = 0; so < GRID_RATIO_LOW * GRID_RATIO_LOW; so++) {											\
			int2 s1(structCorner.x + ofs[so].dx, structCorner.y + ofs[so].dy);									\
			int2 s2(          s1.x + xssize,               s1.y + zssize);										\
			if (!blockingMap.IsInBounds(s1, s2)) {																\
				continue;																						\
			}																									\
																												\
			probePos.x = (s1.x + s2.x) * SQUARE_SIZE;															\
			probePos.z = (s1.y + s2.y) * SQUARE_SIZE;															\
			if (!CanBeBuiltAtSafe(cdef, probePos)) {															\
				continue;																						\
			}																									\
																												\
			int2 m1(maskCorner.x + ofs[so].dx, maskCorner.y + ofs[so].dy);										\
			int2 m2(        m1.x + xmsize,             m1.y + zmsize);											\
			int2 om = m1;																						\
			blockingMap.Bound(m1, m2);																			\
			om = m1 - om;																						\
			if (!testName(m1, m2, om)) {																		\
				continue;																						\
			}																									\
																												\
			if (map->IsPossibleToBuildAt(unitDef, probePos, facing)) {											\
				probePos.y = map->GetElevationAt(probePos.x, probePos.z);										\
				if (predicate(probePos)) {																		\
					return probePos;																			\
				}																								\
			}																									\
		}																										\
	}

	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: {
			DECLARE_TEST_LOW(isOpenSouth, GetTypeSouth);
			DO_TEST_LOW(isOpenSouth);
		} break;
		case UNIT_FACING_EAST: {
			DECLARE_TEST_LOW(isOpenEast, GetTypeEast);
			DO_TEST_LOW(isOpenEast);
		} break;
		case UNIT_FACING_NORTH: {
			DECLARE_TEST_LOW(isOpenNorth, GetTypeNorth);
			DO_TEST_LOW(isOpenNorth);
		} break;
		case UNIT_FACING_WEST: {
			DECLARE_TEST_LOW(isOpenWest, GetTypeWest);
			DO_TEST_LOW(isOpenWest);
		} break;
	}
#undef DO_TEST_LOW
#undef DECLARE_TEST_LOW

	return -RgtVector;
}

void CTerrainManager::MarkBlockerByMask(const SStructure& building, bool block, IBlockMask* mask)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	UnitDef* unitDef = building.cdef->GetDef();
	int facing = building.facing;
	const AIFloat3& pos = building.pos;

	int xmsize, zmsize, xssize, zssize;
	switch (facing) {
		default:
		case UNIT_FACING_SOUTH:
		case UNIT_FACING_NORTH: {
			xmsize = mask->GetXSize();
			zmsize = mask->GetZSize();
			xssize = unitDef->GetXSize() / 2;
			zssize = unitDef->GetZSize() / 2;
		} break;
		case UNIT_FACING_EAST:
		case UNIT_FACING_WEST: {
			xmsize = mask->GetZSize();
			zmsize = mask->GetXSize();
			xssize = unitDef->GetZSize() / 2;
			zssize = unitDef->GetXSize() / 2;
		} break;
	}

#define DECLARE_MARKER(typeName, blockerOp, structOp)					\
	for (int z = m1.y, zm = om.y; z < m2.y; z++, zm++) {				\
		for (int x = m1.x, xm = om.x; x < m2.x; x++, xm++) {			\
			switch (mask->typeName(xm, zm)) {							\
				case IBlockMask::BlockType::BLOCK: {					\
					blockingMap.blockerOp(x, z, structType);			\
				} break;												\
				case IBlockMask::BlockType::STRUCT: {					\
					blockingMap.structOp(x, z, structType, notIgnore);	\
				} break;												\
				case IBlockMask::BlockType::OPEN: {						\
				} break;												\
			}															\
		}																\
	}

	int2 corner;
	corner.x = int(pos.x + 0.5f) / (SQUARE_SIZE * 2) - (xssize / 2);
	corner.y = int(pos.z + 0.5f) / (SQUARE_SIZE * 2) - (zssize / 2);

	int2 m1 = corner - mask->GetStructOffset(facing);	// top-left mask corner
	int2 m2(m1.x + xmsize, m1.y + zmsize);				// bottom-right mask corner
	int2 om = m1;										// store original mask corner
	blockingMap.Bound(m1, m2);							// corners bounded by map
	om = m1 - om;										// shift original mask corner

	const int notIgnore = ~mask->GetIgnoreMask();
	SBlockingMap::StructType structType = mask->GetStructType();

#define DO_MARK(facingType)												\
	if (block) {														\
		DECLARE_MARKER(facingType, AddBlocker, AddStruct);				\
	} else {															\
		DECLARE_MARKER(facingType, DelBlocker, DelStruct);				\
	}

	switch (facing) {
		default:
		case UNIT_FACING_SOUTH: {
			DO_MARK(GetTypeSouth);
		} break;
		case UNIT_FACING_EAST: {
			DO_MARK(GetTypeEast);
		} break;
		case UNIT_FACING_NORTH: {
			DO_MARK(GetTypeNorth);
		} break;
		case UNIT_FACING_WEST: {
			DO_MARK(GetTypeWest);
		} break;
	}
#undef DO_MARK
#undef DECLARE_MARKER
}

void CTerrainManager::MarkBlocker(const SStructure& building, bool block)
{
    ++packingRevision; // invalidate exact empty-geometry reuse on mutation
	CCircuitDef* cdef = building.cdef;
	auto search = blockInfos.find(cdef->GetId());
	if (search != blockInfos.end()) {
		MarkBlockerByMask(building, block, search->second);
		return;
	}

	/*
	 * Default marker
	 */
	int facing = building.facing;
	const AIFloat3& pos = building.pos;

	UnitDef* unitDef = cdef->GetDef();
	const int xsize = (((facing & 1) == 0) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;
	const int zsize = (((facing & 1) == 1) ? unitDef->GetXSize() : unitDef->GetZSize()) / 2;

	const int x1 = int(pos.x + 0.5f) / (SQUARE_SIZE * 2) - (xsize / 2), x2 = x1 + xsize;
	const int z1 = int(pos.z + 0.5f) / (SQUARE_SIZE * 2) - (zsize / 2), z2 = z1 + zsize;

	int2 m1(x1, z1);
	int2 m2(x2, z2);
	blockingMap.Bound(m1, m2);

	const SBlockingMap::StructType structType = SBlockingMap::StructType::UNKNOWN;
	const SBlockingMap::SM notIgnore = static_cast<SBlockingMap::SM>(SBlockingMap::StructMask::ALL);

	if (block) {
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.AddStruct(x, z, structType, notIgnore);
			}
		}
	} else {
		// NOTE: This can mess up things if unit is inside factory :/
		// SOLUTION: Do not mark movable units
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.DelStruct(x, z, structType, notIgnore);
			}
		}
	}
}

void CTerrainManager::MarkZoneAlly(const AIFloat3& pos, bool block)
{
	++packingRevision;
	const int xsize = allyZoneCells;
	const int zsize = allyZoneCells;

	const int x1 = int(pos.x + 0.5f) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE) - (xsize / 2), x2 = x1 + xsize;
	const int z1 = int(pos.z + 0.5f) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE) - (zsize / 2), z2 = z1 + zsize;

	int2 m1(x1, z1);
	int2 m2(x2, z2);
	blockingMap.BoundAlly(m1, m2);

	if (block) {
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.AddZoneAlly(x, z);
			}
		}
	} else {
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.DelZoneAlly(x, z);
			}
		}
	}
}

void CTerrainManager::MarkZoneOwn(const AIFloat3& pos, bool block)
{
	++packingRevision;
	const int xsize = allyZoneCells;
	const int zsize = allyZoneCells;

	const int x1 = int(pos.x + 0.5f) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE) - (xsize / 2), x2 = x1 + xsize;
	const int z1 = int(pos.z + 0.5f) / (GRID_RATIO_ALLY * BUILD_SQUARE_SIZE) - (zsize / 2), z2 = z1 + zsize;

	int2 m1(x1, z1);
	int2 m2(x2, z2);
	blockingMap.BoundAlly(m1, m2);

	if (block) {
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.AddZoneOwn(x, z);
			}
		}
	} else {
		for (int x = m1.x; x < m2.x; ++x) {
			for (int z = m1.y; z < m2.y; ++z) {
				blockingMap.DelZoneOwn(x, z);
			}
		}
	}
}

void CTerrainManager::MarkBusPath()
{
	++packingRevision;
	for (auto& kv : busQueries) {
		FactoryPathQuery& fpq = kv.second;
		std::shared_ptr<IPathQuery>& pQuery = fpq.query;
		if (pQuery != nullptr) {
			continue;
		}
		// FIXME: Sometimes creates path through factory structure
		// (structure sectors have high cost but don't block path, for future reclaiming).
		// Also late-game fpq.targets for T3 may contain nodes from T1/T2 thin path (not wide enough).
		pQuery = circuit->GetPathfinder()->CreatePathWideQuery(kv.first, fpq.mobileDef, fpq.startPos, fpq.endPos, fpq.targets);

		circuit->GetPathfinder()->RunQuery(circuit->GetScheduler().get(), pQuery, [this](const IPathQuery* query) {
			auto it = busPath.find(query->GetUnit());
			if (it == busPath.end()) {
				return;
			}
			const CQueryPathWide* q = static_cast<const CQueryPathWide*>(query);
			FillParentBusNodes(q->GetPathInfo().get());
			CPathFinder* pathfinder = circuit->GetPathfinder();
			const int granularity = pathfinder->GetSquareSize() / (SQUARE_SIZE * 2);
			const int howWide = q->GetHowWide();
			const int squares = howWide * granularity;
			for (int index : q->GetPathInfo()->path) {  // path can be empty
				int ix, iz;
				pathfinder->PathIndex2PathXY(index, &ix, &iz);

				ix = ix * granularity + granularity / 2;
				iz = iz * granularity + granularity / 2;
				int2 m1 = (howWide & 1) ? int2(ix - squares / 2, iz - squares / 2)
						: int2(ix - (squares - granularity) / 2, iz - (squares - granularity) / 2);
				int2 m2 = (howWide & 1) ? int2(ix + squares / 2, iz + squares / 2)
						: int2(ix + (squares + granularity) / 2, iz + (squares + granularity) / 2);
				blockingMap.Bound(m1, m2);
				for (int z = m1.y; z < m2.y; ++z) {
					for (int x = m1.x; x < m2.x; ++x) {
						blockingMap.AddBlocker(x, z, SBlockingMap::StructType::TERRA);
					}
				}
			}
			it->second.pPath = q->GetPathInfo();
			it->second.howWide = q->GetHowWide();
			busQueries.erase(query->GetUnit());
		});

		/*
		 * Example of engine's Pathing usage.
		 * Alas no threading and missing node extra-cost setters.
		 */
//		MoveData* moveData = fpq.mobileDef->GetDef()->GetMoveData();
//		const int pathType = moveData->GetPathType();
//		delete moveData;
//		Pathing* pathing = circuit->GetPathing();
//		// Error here: pathing->SetPathNodeCost();  For metal points. Doesn't exist!!!
//		const int pathId = pathing->InitPath(fpq.startPos, fpq.endPos, pathType, circuit->GetPathfinder()->GetSquareSize());
//		AIFloat3 point = pathing->GetNextWaypoint(pathId);
//		AIFloat3 prevPoint = -RgtVector;
//		while (point != prevPoint) {
//			circuit->GetDrawer()->AddPoint(point, "");
//			prevPoint = point;
//			point = pathing->GetNextWaypoint(pathId);
//		}
//		pathing->FreePath(pathId);
	}
}

void CTerrainManager::FillParentBusNodes(CPathInfo* pathInfo)
{
	if (pathInfo->path.empty()) {
		return;
	}
	for (const auto& kv : busPath) {
		if (kv.second.pPath == nullptr) {
			continue;
		}
		const IndexVec& path = kv.second.pPath->path;
		auto it = path.begin();
		while ((it != path.end()) && (pathInfo->path.back() != *it)) {
			++it;
		}
		if ((it != path.end()) && (++it != path.end())) {
			pathInfo->path.insert(pathInfo->path.end(), it, path.end());
			return;
		}
	}
}

void CTerrainManager::SnapPosition(AIFloat3& position)
{
	// NOTE: Build-cells have size of (SQURE_SIZE * 2)=16 elmos.
	//       Build-position in engine is footprint's center, and depends on (size/2)'s oddity.
	//       With !(size & 2) => !(size/2 & 1) engine treats [0..8) as cell_0, [8..24) as cell_1.
	//       But CircuitAI treats [0..16) as cell_0, [16..32) as cell_1.
	//       Hence snap source position to multiples of (SQUARE_SIZE * 2) to avoid further oddity hussle.
	// @see rts/Sim/Units/CommandAI/BuilderCAI.cpp:CBuilderCAI::ExecuteBuildCmd()
	// @see rts/Game/GameHelper.cpp:CGameHelper::Pos2BuildPos()
	position.x = int(position.x / (SQUARE_SIZE * 2)) * SQUARE_SIZE * 2;
	position.z = int(position.z / (SQUARE_SIZE * 2)) * SQUARE_SIZE * 2;
}

AIFloat3 CTerrainManager::Pos2BuildPos(CCircuitDef* cdef, const AIFloat3& position, int facing)
{
	AIFloat3 pos;
	int xsize = cdef->GetDef()->GetXSize();
	int zsize = cdef->GetDef()->GetZSize();
	if ((facing & 1) == 1) {
		std::swap(xsize, zsize);
	}

	// snap build-positions to 16-elmo grid
	if (xsize & 2) {
		pos.x = math::floor((position.x              ) / BUILD_SQUARE_SIZE) * BUILD_SQUARE_SIZE + SQUARE_SIZE;
	} else {
		pos.x = math::floor((position.x + SQUARE_SIZE) / BUILD_SQUARE_SIZE) * BUILD_SQUARE_SIZE;
	}

	if (zsize & 2) {
		pos.z = math::floor((position.z              ) / BUILD_SQUARE_SIZE) * BUILD_SQUARE_SIZE + SQUARE_SIZE;
	} else {
		pos.z = math::floor((position.z + SQUARE_SIZE) / BUILD_SQUARE_SIZE) * BUILD_SQUARE_SIZE;
	}

	pos.y = position.y;
	return pos;
}

std::pair<SArea*, bool> CTerrainManager::GetCurrentMapArea(CCircuitDef* cdef, const AIFloat3& position)
{
	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	if (mobileType == nullptr) {  // flying units & buildings
		return std::make_pair(nullptr, true);
	}

	// other mobile units & their factories
	AIFloat3 pos = position;
//	CorrectPosition(pos);
	const int iS = GetSectorIndex(pos);

	SArea* area = mobileType->sector[iS].area;
	if (area == nullptr) {
		// Case: 1) unit spawned/pushed/transported outside of valid area
		//       2) factory terraformed height around and became non-valid area
		SAreaSector* sector = GetAlternativeSector(nullptr, iS, mobileType);
		if (sector != nullptr) {
			area = sector->area;
		}
	}
	return std::make_pair(area, area != nullptr);
}

std::pair<SArea*, bool> CTerrainManager::GetCurrentMapArea(CCircuitDef* cdef, const int iS)
{
	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	if (mobileType == nullptr) {  // flying units & buildings
		return std::make_pair(nullptr, true);
	}

	// other mobile units & their factories
	SArea* area = mobileType->sector[iS].area;
	if (area == nullptr) {
		// Case: 1) unit spawned/pushed/transported outside of valid area
		//       2) factory terraformed height around and became non-valid area
		SAreaSector* sector = GetAlternativeSector(nullptr, iS, mobileType);
		if (sector != nullptr) {
			area = sector->area;
		}
	}
	return std::make_pair(area, area != nullptr);
}

bool CTerrainManager::IsMovementDestinationFree(CCircuitDef* def, const AIFloat3& destination) const
{
    // Read the existing lifecycle-maintained footprint raster, not yard spacing
    // or planned layout slots. O(footprint cells), no army scan/engine callback.
    // Own tasks/structures update synchronously; allied marks retain the existing
    // placement refresh contract. Recoil remains authoritative for live traffic.
    const float half=std::max(def->GetDef()->GetXSize(),def->GetDef()->GetZSize())*4.f;
    return movement_destination::Free(destination.x,destination.z,half,BUILD_SQUARE_SIZE,
        blockingMap.columns,blockingMap.rows,[&](int x,int z) {
            return static_cast<unsigned>(blockingMap.grid[z*blockingMap.columns+x].structMask)
                & ~unsigned(SBlockingMap::StructMask::RESERVED);
        });
}

bool CTerrainManager::CanMoveToPos(SArea* area, const AIFloat3& destination)
{
	if (!ValidReachDestination(destination)) return false;
	const int iS = GetSectorIndex(destination);
	if (!terrainData->IsSectorValid(iS)) {
		return false;
	}
	if (area == nullptr) {  // either a flying unit or a unit was somehow created at an impossible position
		return true;
	}
	if (area == GetSectorList(area)[iS].area) {
		return true;
	}
	return false;
}

bool CTerrainManager::IsDirectPassable(SArea* area, const AIFloat3& from, const AIFloat3& to)
{
	if (area == nullptr) return true;  // a flying unit, as CanMoveToPos
	const std::vector<SAreaSector>& sectors = GetSectorList(area);
	const float dx = to.x - from.x, dz = to.z - from.z;
	const float length = std::sqrt(dx * dx + dz * dz);
	const float step = std::max(1.f, float(CTerrainData::convertStoP) * DIRECT_STEP_SECTORS);
	const int steps = std::max(1, int(std::ceil(length / step)));
	const int gapLimit = std::max(1, int(DIRECT_GAP_SECTORS / DIRECT_STEP_SECTORS));
	int gap = 0;
	for (int i = 0; i <= steps; ++i) {
		const float t = float(i) / float(steps);
		const int iS = GetSectorIndex(AIFloat3(from.x + dx * t, 0.f, from.z + dz * t));
		if (!terrainData->IsSectorValid(iS)) return false;
		if (sectors[iS].area != area) { if (++gap > gapLimit) return false; }
		else gap = 0;
	}
	return true;
}

AIFloat3 CTerrainManager::GetBuildPosition(CCircuitDef* cdef, const AIFloat3& position)
{
	AIFloat3 pos = position;
//	CorrectPosition(pos);
	const int iS = GetSectorIndex(pos);

	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	SImmobileType* immobileType = GetImmobileTypeById(cdef->GetImmobileId());
	if (mobileType != nullptr) {  // a factory or mobile unit
		SAreaSector* AS = GetAlternativeSector(nullptr, iS, mobileType);
		if (AS == nullptr || AS->S == nullptr) return -RgtVector;
		if (immobileType != nullptr) {  // a factory
			SSector* sector = GetAlternativeSector(AS->area, iS, immobileType);
			return (sector == nullptr) ? -RgtVector : sector->position;
		} else {
			return AS->S->position;
		}
	} else if (immobileType != nullptr) {  // buildings
		SSector* sector = GetClosestSector(immobileType, iS);
		return sector == nullptr ? -RgtVector : sector->position;
	} else {
		return pos;  // flying units
	}
}

AIFloat3 CTerrainManager::GetMovePosition(SArea* sourceArea, const AIFloat3& position)
{
	AIFloat3 pos = position;
//	CorrectPosition(pos);
	const int iS = GetSectorIndex(pos);

	return (sourceArea == nullptr) ? pos : GetClosestSector(sourceArea, iS)->S->position;
}

AIFloat3 CTerrainManager::ShiftPos(CCircuitDef* cdef, const AIFloat3& position, float range, bool isOrtho)
{
	int clusterId = circuit->GetMetalManager()->FindNearestCluster(position);
	return ShiftPos(cdef, position, clusterId, range, isOrtho);
}

AIFloat3 CTerrainManager::ShiftPos(CCircuitDef* cdef, const AIFloat3& position, int clusterId, float range, bool isOrtho)
{
	AIFloat3 newPos;
	if (clusterId < 0) {
		newPos = geom::get_radial_pos(position, range);
	} else {
		const CMetalData::Clusters& clusters = circuit->GetMetalManager()->GetClusters();
		const CMetalData::SCluster& cluster = clusters[clusterId];
		if (cluster.idxSpots.size() == 1) {
			newPos = geom::get_radial_pos(position, range);
		} else {
			if (isOrtho) {
				const AIFloat3 shift = (cluster.position - position).Normalize2D();
				const AIFloat3 shifts[2] = {AIFloat3(shift.z, shift.y, -shift.x), AIFloat3(-shift.z, shift.y, shift.x)};
				int index = 0;
				if (shifts[0].dot2D(GetTerrainCenter() - position) < 0.f) {
					index = 1;
				}
				newPos = position + shifts[index] * range;
				CorrectPosition(newPos);
				if (CanBeBuiltAt(cdef, newPos)) {
					return newPos;
				} else {
					newPos = position + shifts[++index & 1] * range;
				}
			} else {
				if (cluster.position.SqDistance2D(position) < SQUARE(SQUARE_SIZE)) {
					newPos = geom::get_radial_pos(position, range);
				} else {
					newPos = position + (cluster.position - position).Normalize2D() * range;
				}
			}
		}
	}
	CorrectPosition(newPos);
	return CanBeBuiltAt(cdef, newPos) ? newPos : GetBuildPosition(cdef, newPos);
}

std::vector<SAreaSector>& CTerrainManager::GetSectorList(SArea* sourceArea)
{
	if ((sourceArea == nullptr) || (sourceArea->mobileType == nullptr)) {  // It flies or it's immobile
		return areaData->sectorAirType;
	}
	return sourceArea->mobileType->sector;
}

SAreaSector* CTerrainManager::GetClosestSectorWithAltitude(SArea* sourceArea, const int destinationSIndex, const int altitude)
{
	std::vector<SAreaSector>& TMSectors = GetSectorList(sourceArea);
	if (sourceArea == TMSectors[destinationSIndex].area) {
		return &TMSectors[destinationSIndex];
	}

	const AIFloat3& destination = TMSectors[destinationSIndex].S->position;
	SAreaSector* SClosest = nullptr;
	float sqDisClosest = std::numeric_limits<float>::max();
	for (auto& iS : sourceArea->sector) {
		float sqDist = iS.second->S->position.SqDistance2D(destination);
		if ((sqDist < sqDisClosest) && (terrainData->GetTASector(iS.first).GetMinAltitude() >= altitude)) {
			SClosest = iS.second;
			sqDisClosest = sqDist;
		}
	}
	return SClosest;
}

SAreaSector* CTerrainManager::GetClosestSector(SArea* sourceArea, const int destinationSIndex)
{
	if (sourceArea == nullptr) return nullptr;
	std::vector<SAreaSector>& TMSectors = GetSectorList(sourceArea);
	if (destinationSIndex < 0 || size_t(destinationSIndex) >= TMSectors.size()
			|| TMSectors[destinationSIndex].S == nullptr) return nullptr;
	auto iAS = sourceArea->sectorClosest.find(destinationSIndex);
	if (iAS != sourceArea->sectorClosest.end()) {  // It's already been determined
		return iAS->second;
	}

	if (sourceArea == TMSectors[destinationSIndex].area) {
		sourceArea->sectorClosest[destinationSIndex] = &TMSectors[destinationSIndex];
		return &TMSectors[destinationSIndex];
	}

	const AIFloat3& destination = TMSectors[destinationSIndex].S->position;
	SAreaSector* SClosest = nullptr;
	float sqDisClosest = std::numeric_limits<float>::max();
	for (auto& iS : sourceArea->sector) {
		float sqDist = iS.second->S->position.SqDistance2D(destination);  // TODO: Consider SqDistance() instead of 2D
		if (sqDist < sqDisClosest) {
			SClosest = iS.second;
			sqDisClosest = sqDist;
		}
	}
	sourceArea->sectorClosest[destinationSIndex] = SClosest;
	return SClosest;
}

SSector* CTerrainManager::GetClosestSector(SImmobileType* sourceIT, const int destinationSIndex)
{
	auto iS = sourceIT->sectorClosest.find(destinationSIndex);
	if (iS != sourceIT->sectorClosest.end()) {  // It's already been determined
		return iS->second;
	}

	if (sourceIT->sector.find(destinationSIndex) != sourceIT->sector.end()) {
		SSector* SClosest = &areaData->sector[destinationSIndex];
		sourceIT->sectorClosest[destinationSIndex] = SClosest;
		return SClosest;
	}

	const AIFloat3& destination = areaData->sector[destinationSIndex].position;
	SSector* SClosest = nullptr;
	float sqDisClosest = std::numeric_limits<float>::max();
	for (auto& iS : sourceIT->sector) {
		float sqDist = iS.second->position.SqDistance2D(destination);  // TODO: Consider SqDistance() instead of 2D
		if (sqDist < sqDisClosest) {
			SClosest = iS.second;
			sqDisClosest = sqDist;
		}
	}
	sourceIT->sectorClosest[destinationSIndex] = SClosest;
	return SClosest;
}

SAreaSector* CTerrainManager::GetAlternativeSector(SArea* sourceArea, const int sourceSIndex, SMobileType* destinationMT)
{
	std::vector<SAreaSector>& TMSectors = GetSectorList(sourceArea);
	if (sourceSIndex < 0 || size_t(sourceSIndex) >= TMSectors.size()) return nullptr;
	SAreaSector& sourceSector = TMSectors[sourceSIndex];
	if (sourceSector.S == nullptr) return nullptr;
	auto iMS = sourceSector.sectorAlternativeM.find(destinationMT);
	if (iMS != sourceSector.sectorAlternativeM.end()) {  // It's already been determined
		return iMS->second;
	}

	if (destinationMT == nullptr) {  // flying unit movetype
		return &sourceSector;
	}

	if ((sourceArea != nullptr) && (sourceArea != sourceSector.area)) {
		SAreaSector* closest = GetClosestSector(sourceArea, sourceSIndex);
		return closest == nullptr || closest->S == nullptr ? nullptr
			: GetAlternativeSector(sourceArea, GetSectorIndex(closest->S->position), destinationMT);
	}

	const AIFloat3& position = sourceSector.S->position;
	SAreaSector* bestAS = nullptr;
	SArea* largestArea = destinationMT->areaLargest;
	float bestDistance = -1.0;
	float bestMidDistance = -1.0;
	const std::vector<SArea>& TMAreas = destinationMT->area;
	for (auto& area : TMAreas) {
		if (area.areaUsable || largestArea == nullptr || !largestArea->areaUsable) {
			SAreaSector* CAS = GetClosestSector(const_cast<SArea*>(&area), sourceSIndex);
			if (CAS == nullptr || CAS->S == nullptr) continue;
			float midDistance; // how much of a gap exists between the two areas (source & destination)
			const int closestIndex = GetSectorIndex(CAS->S->position);
			if (closestIndex < 0 || size_t(closestIndex) >= TMSectors.size()) continue;
			if ((sourceArea == nullptr) || (sourceArea == TMSectors[closestIndex].area)) {
				midDistance = 0.0;
			} else {
				SAreaSector* sourceClosest = GetClosestSector(sourceArea, closestIndex);
				if (sourceClosest == nullptr || sourceClosest->S == nullptr) continue;
				midDistance = CAS->S->position.distance2D(sourceClosest->S->position);
			}
			if ((bestMidDistance < 0) || (midDistance < bestMidDistance)) {
				bestMidDistance = midDistance;
				bestAS = nullptr;
				bestDistance = -1.0;
			}
			if (midDistance == bestMidDistance) {
				float distance = position.distance2D(CAS->S->position);
				if ((bestAS == nullptr) || (distance * area.percentOfMap < bestDistance * bestAS->area->percentOfMap)) {
					bestAS = CAS;
					bestDistance = distance;
				}
			}
		}
	}

	sourceSector.sectorAlternativeM[destinationMT] = bestAS;
	return bestAS;
}

SSector* CTerrainManager::GetAlternativeSector(SArea* destinationArea, const int sourceSIndex, SImmobileType* destinationIT)
{
	std::vector<SAreaSector>& TMSectors = GetSectorList(destinationArea);
	if (sourceSIndex < 0 || size_t(sourceSIndex) >= TMSectors.size()) return nullptr;
	SAreaSector& sourceSector = TMSectors[sourceSIndex];
	auto iMS = sourceSector.sectorAlternativeI.find(destinationIT);
	if (iMS != sourceSector.sectorAlternativeI.end()) {  // It's already been determined
		return iMS->second;
	}

	SSector* closestS = nullptr;
	if (destinationArea != nullptr) {
		if (destinationArea != sourceSector.area) {
			SAreaSector* closest = GetClosestSector(destinationArea, sourceSIndex);
			closestS = closest == nullptr || closest->S == nullptr ? nullptr
				: GetAlternativeSector(destinationArea, GetSectorIndex(closest->S->position), destinationIT);
		} else {
			if (size_t(sourceSIndex) >= areaData->sector.size()) return nullptr;
			const AIFloat3& position = areaData->sector[sourceSIndex].position;
			float closestDistance = std::numeric_limits<float>::max();
			for (auto& iS : destinationArea->sector) {
				if (iS.second == nullptr || iS.second->S == nullptr) continue;
				float sqDist = iS.second->S->position.SqDistance2D(position);  // TODO: Consider SqDistance() instead of 2D
				if (sqDist < closestDistance) {
					closestS = iS.second->S;
					closestDistance = sqDist;
				}
			}
		}
	}

	sourceSector.sectorAlternativeI[destinationIT] = closestS;
	return closestS;
}

// NOTE: Slow after terra-update with many calls in single frame
bool CTerrainManager::CanBeBuiltAt(CCircuitDef* cdef, const AIFloat3& position, const float range)
{
	const int iS = GetSectorIndex(position);
	SSector* sector;
	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	SImmobileType* immobileType = GetImmobileTypeById(cdef->GetImmobileId());
	if (mobileType != nullptr) {  // a factory or mobile unit
		SAreaSector* AS = GetAlternativeSector(nullptr, iS, mobileType);
		if (AS == nullptr) {
			return false;  // FIXME: do not use units with typeUsable=false
		}
		if (immobileType != nullptr) {  // a factory
			sector = GetAlternativeSector(AS->area, iS, immobileType);
			if (sector == nullptr) {
				return false;
			}
		} else {
			sector = AS->S;
		}
	} else if (immobileType != nullptr) {  // buildings
		sector = GetClosestSector(immobileType, iS);
		if (sector == nullptr) {
			return false;  // FIXME: do not use buildings with typeUsable=false
		}
	} else {
		return true;  // flying units
	}

	if (sector == &GetSector(iS)) {  // the current sector is the best sector
		return true;
	}
	return sector->position.distance2D(GetSector(iS).position) < range;
}

bool CTerrainManager::CanBeBuiltAt(CCircuitDef* cdef, const AIFloat3& position)
{
	const int iS = GetSectorIndex(position);
	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	SImmobileType* immobileType = GetImmobileTypeById(cdef->GetImmobileId());
	if (mobileType != nullptr) {  // a factory or mobile unit
		const SArea* area = mobileType->sector[iS].area;
		if (area == nullptr) {
			return false;
		}
		/*
		 * NOTE: `areaUsable` means "this connected area covers at least 16% of
		 *       the map" - a relative test with no absolute floor. On Eight
		 *       Horses the water is two ~4% pools (boat9: "2 Map-Area(s)
		 *       occupying 8.26%"), so no naval area is ever usable, this vetoed
		 *       every shipyard site, and the SEA role re-picked a shipyard every
		 *       240 frames for the whole game without ever building one.
		 *
		 *       GetAlternativeSector and the (cdef, pos, range) overload already
		 *       degrade this same test - `area.areaUsable || !largestArea->
		 *       areaUsable` - taking a usable area when one exists and dropping
		 *       the requirement when the move type has none anywhere on the map.
		 *       This overload is the only one that treated it as an absolute
		 *       veto. Match the rest.
		 *
		 *       This does not let a shipyard onto dry land: the sector must
		 *       still belong to an area of the move type, the immobile type must
		 *       still accept it below, and the caller still checks the engine's
		 *       own buildability. Nor does it make the AI choose navy on a land
		 *       map - CFactoryData::GetFactoryToBuild still refuses a factory
		 *       whose mobile type is unusable, so the only way here is an
		 *       explicit AngelScript SelectFactoryHandler choice.
		 */
		if (!area->areaUsable && mobileType->typeUsable) {
			return false;
		}
		if (immobileType != nullptr) {  // a factory
			if (immobileType->sector.find(iS) == immobileType->sector.end()) {
				return false;
			}
		}
	} else if (immobileType != nullptr) {  // buildings
		if (immobileType->sector.find(iS) == immobileType->sector.end()) {
			// Geo-footprint: a vent's 128-elmo sector can dip below the plant's
			// minimum elevation while the plant's own footprint stands above it
			// (All That Simmers: lava pools 40-60 elmos from each vent; the AI
			// listed "0 geos" while players built there). Geothermal defs only;
			// costs one callback on this refusal path.
			return cdef->GetDef()->IsNeedGeo() && IsFootprintInElevation(cdef, immobileType, position);
		}
	}
	return true;
}

// Geo-footprint: the exact footprint (heightmap squares under the def at
// position) lies within the immobile type's elevation band, the same rule
// CTerrainData applies to a whole sector. O(footprint squares).
bool CTerrainManager::IsFootprintInElevation(CCircuitDef* cdef, const terrain::SImmobileType* immobileType,
		const AIFloat3& position) const
{
	const int width = areaData->heightMapXSize;
	if (width <= 0) {
		return false;
	}
	const int height = static_cast<int>(areaData->heightMap.size()) / width;
	const int xsize = cdef->GetDef()->GetXSize(), zsize = cdef->GetDef()->GetZSize();
	const int x1 = int(position.x) / SQUARE_SIZE - xsize / 2, z1 = int(position.z) / SQUARE_SIZE - zsize / 2;
	const int x2 = x1 + xsize, z2 = z1 + zsize;
	if ((x1 < 0) || (z1 < 0) || (x2 > width) || (z2 > height)) {
		return false;
	}
	float minElevation = std::numeric_limits<float>::max(), maxElevation = std::numeric_limits<float>::lowest();
	for (int z = z1; z < z2; ++z) {
		for (int x = x1; x < x2; ++x) {
			const float elevation = areaData->heightMap[z * width + x];
			minElevation = std::min(minElevation, elevation);
			maxElevation = std::max(maxElevation, elevation);
		}
	}
	return (immobileType->minElevation <= minElevation) && (immobileType->maxElevation >= maxElevation)
		&& (!terrainData->waterIsHarmful || (minElevation >= 0.f));
}

bool CTerrainManager::CanBeBuiltAtSafe(CCircuitDef* cdef, const AIFloat3& position)
{
	if (circuit->GetThreatMap()->GetBuilderThreatAt(position) > THREAT_MIN) {
		return false;
	}
	return CanBeBuiltAt(cdef, position);
}

bool CTerrainManager::CanReachAt(CCircuitUnit* unit, const AIFloat3& destination, const float range)
{
	if (unit == nullptr || !ValidReachDestination(destination, range)) return false;
	if (unit->GetCircuitDef()->GetImmobileId() != -1) {  // A hub or factory
		return unit->GetPos(circuit->GetLastFrame()).SqDistance2D(destination) < SQUARE(range);
	}
	SArea* area = unit->GetArea();
	if (area == nullptr) {  // A flying unit
		return true;
	}
	const int iS = GetSectorIndex(destination);
	// KI-612: an off-map destination (SEA replacement-line candidates) has no
	// sector; GetClosestSector indexed past the table and crashed the engine.
	if (!terrainData->IsSectorValid(iS)) {
		return false;
	}
	if (area->sector.find(iS) != area->sector.end()) {
		return true;
	}
	const SAreaSector* closest = GetClosestSector(area, iS);
	return closest != nullptr && closest->S != nullptr
		&& closest->S->position.SqDistance2D(destination) < SQUARE(range);
}

bool CTerrainManager::CanReachAtSafe(CCircuitUnit* unit, const AIFloat3& destination, const float range, const float threat)
{
	if (unit == nullptr || !ValidReachDestination(destination, range)) return false;
	// The unit's own layer: callers (script policy above all) run before or
	// without SetThreatType, so the shared layer was whoever set it last.
	if (circuit->GetThreatMap()->GetThreatAt(unit, destination) > threat) {
		return false;
	}
	return CanReachAt(unit, destination, range);
}

bool CTerrainManager::CanReachAtSafe2(CCircuitUnit* unit, const AIFloat3& destination, const float range)
{
	if (unit == nullptr || !ValidReachDestination(destination, range)) return false;
	if (circuit->GetInflMap()->GetInfluenceAt(destination) < -INFL_EPS) {
		return false;
	}
	return CanReachAt(unit, destination, range);
}

bool CTerrainManager::CanMobileReachAt(SArea* area, const AIFloat3& destination, const float range)
{
	if (!ValidReachDestination(destination, range)) return false;
	if (area == nullptr) {  // A flying unit
		return true;
	}
	const int iS = GetSectorIndex(destination);
	// KI-612: an off-map destination (SEA replacement-line candidates) has no
	// sector; GetClosestSector indexed past the table and crashed the engine.
	if (!terrainData->IsSectorValid(iS)) {
		return false;
	}
	if (area->sector.find(iS) != area->sector.end()) {
		return true;
	}
	const SAreaSector* closest = GetClosestSector(area, iS);
	return closest != nullptr && closest->S != nullptr
		&& closest->S->position.SqDistance2D(destination) < SQUARE(range);
}

bool CTerrainManager::CanMobileReachAtSafe(SArea* area, const AIFloat3& destination, const float range, const float threat)
{
	if (!ValidReachDestination(destination, range)) return false;
	if (circuit->GetThreatMap()->GetBuilderThreatAt(destination) > threat) {
		return false;
	}
	return CanMobileReachAt(area, destination, range);
}

const bwem::CArea* CTerrainManager::GetTAArea(const springai::AIFloat3& pos) const
{
	const int iS = terrainData->GetSectorIndex(pos);
	const int id = terrainData->GetTASector(iS).GetAreaId();
	if (id <= 0) {
		return nullptr;
	}
	return const_cast<const CTerrainData*>(terrainData)->GetArea(id);
}

void CTerrainManager::UpdateAreaUsers(int interval)
{
	ZoneScopedN(__PRETTY_FUNCTION__);

	areaData = terrainData->GetNextAreaData();
	const int frame = circuit->GetLastFrame();
	for (auto& kv : circuit->GetTeamUnits()) {
		CCircuitUnit* unit = kv.second;

		// Similar to GetCurrentMapArea
		SArea* area = nullptr;  // flying units & buildings
		SMobileType* mobileType = GetMobileTypeById(unit->GetCircuitDef()->GetMobileId());
		if (mobileType != nullptr) {
			// other mobile units & their factories
			AIFloat3 pos = unit->GetPos(frame);
//			CorrectPosition(pos);
			const int iS = GetSectorIndex(pos);

			area = mobileType->sector[iS].area;
			if (area == nullptr) {  // unit outside of valid area
				// TODO: Rescue operation
				SAreaSector* sector = GetAlternativeSector(nullptr, iS, mobileType);
				if (sector != nullptr) {
					area = sector->area;
				} else {
					circuit->Garbage(unit, "helpless");
				}
			}
		}
		unit->SetArea(area);
	}

	circuit->GetEnemyManager()->UpdateAreaUsers(circuit);  // AllyTeam
	enemyAreas = circuit->GetEnemyManager()->GetEnemyAreas();

	circuit->GetBuilderManager()->UpdateAreaUsers();

	// stagger area update
	circuit->GetScheduler()->RunJobAfter(CScheduler::GameJob([this]() {
		circuit->GetPathfinder()->UpdateAreaUsers(this);
		MarkBusPath();

		OnAreaUsersUpdated();
	}), interval);
}

float CTerrainManager::GetOriginalElevationAt(float x, float z) const
{
	const FloatVec& orig = terrainData->GetOriginalHeightMap();
	const int width = areaData->heightMapXSize;
	if ((width <= 0) || orig.empty()) {
		return circuit->GetMap()->GetElevationAt(x, z);
	}
	const int height = int(orig.size()) / width;
	const int cx = std::clamp(int(x) / SQUARE_SIZE, 0, width - 1);
	const int cz = std::clamp(int(z) / SQUARE_SIZE, 0, height - 1);
	return orig[cz * width + cx];
}

// At most (2 * 200 / 8 + 1)^2 = 2601 cells for the engine's largest restore.
CTerrainManager::STerrainDamage CTerrainManager::GetTerrainDamage(const AIFloat3& pos, float radius,
		const SDamageQuery& query) const
{
	STerrainDamage damage;
	const FloatVec& orig = terrainData->GetOriginalHeightMap();
	const FloatVec& cur = areaData->heightMap;
	const int width = areaData->heightMapXSize;
	if ((width <= 0) || orig.empty() || (orig.size() != cur.size())) {
		return damage;
	}
	const int height = int(orig.size()) / width;
	const int step = std::max(1, query.step);
	const int x1 = std::max(0, int((pos.x - radius) / SQUARE_SIZE));
	const int x2 = std::min(width - 1, int((pos.x + radius) / SQUARE_SIZE));
	const int z1 = std::max(0, int((pos.z - radius) / SQUARE_SIZE));
	const int z2 = std::min(height - 1, int((pos.z + radius) / SQUARE_SIZE));
	CMap* map = circuit->GetMap();
	for (int z = z1; z <= z2; z += step) {
		const float wz = z * SQUARE_SIZE + SQUARE_SIZE / 2;
		for (int x = x1; x <= x2; x += step) {
			const float wx = x * SQUARE_SIZE + SQUARE_SIZE / 2;
			if (query.skip && query.skip(wx, wz)) {
				continue;
			}
			const int i = z * width + x;
			const float o = orig[i];
			const float c = query.live ? map->GetElevationAt(wx, wz) : cur[i];
			const float delta = c - o;
			damage.raised = std::max(damage.raised, delta);
			damage.dug = std::max(damage.dug, -delta);
			const bool isLava = (c < query.lavaLevel) && (o >= query.lavaLevel + query.lavaMargin);
			if (!isLava && (std::fabs(delta) < query.threshold)) {
				continue;
			}
			if (isLava) {
				++damage.lavaCells;
			}
			if (damage.cells++ == 0) {
				damage.minX = damage.maxX = wx;
				damage.minZ = damage.maxZ = wz;
			} else {
				damage.minX = std::min(damage.minX, wx);
				damage.maxX = std::max(damage.maxX, wx);
				damage.minZ = std::min(damage.minZ, wz);
				damage.maxZ = std::max(damage.maxZ, wz);
			}
		}
	}
	return damage;
}

void CTerrainManager::FindDamagedSectors(const AIFloat3& center, float radius, float threshold, float lavaLevel,
		std::vector<int>& out) const
{
	const int size = terrainData->convertStoP;
	const int sx1 = std::max(0, int((center.x - radius) / size));
	const int sx2 = std::min(terrainData->sectorXSize - 1, int((center.x + radius) / size));
	const int sz1 = std::max(0, int((center.z - radius) / size));
	const int sz2 = std::min(terrainData->sectorZSize - 1, int((center.z + radius) / size));
	const float sqRadius = SQUARE(radius);
	for (int z = sz1; z <= sz2; ++z) {
		for (int x = sx1; x <= sx2; ++x) {
			const int i = z * terrainData->sectorXSize + x;
			const terrain::SSector& sector = areaData->sector[i];
			if (sector.position.SqDistance2D(center) > sqRadius) {
				continue;
			}
			if ((sector.dug >= threshold) || (sector.raised >= threshold)
				|| ((sector.dug > 1.f) && (sector.minElevation < lavaLevel)))
			{
				out.push_back(i);
			}
		}
	}
}

#ifdef DEBUG_VIS
void CTerrainManager::UpdateVis()
{
	if (isWidgetDrawing) {
		std::ostringstream cmd;
		cmd << "ai_blk_data:";
		for (int z = 0; z < blockingMap.rows; ++z) {
			for (int x = 0; x < blockingMap.columns; ++x) {
				const char value = blockingMap.IsBlocked(x, z, STRUCT_BIT(ALL));
				cmd.write(&value, 1);
			}
		}
		std::string s = cmd.str();
		circuit->GetLua()->CallRules(s.c_str(), s.size());
	}

	if (dbgTextureId < 0) {
		return;
	}

	for (unsigned i = 0; i < blockingMap.gridLow.size(); ++i) {
		dbgMap[i] = (blockingMap.gridLow[i].blockerMask > 0) ? 1.0f : 0.0f;
	}
	circuit->GetDebugDrawer()->UpdateOverlayTexture(dbgTextureId, dbgMap, 0, 0, blockingMap.columnsLow, blockingMap.rowsLow);
	circuit->GetDebugDrawer()->DrawMap(sdlWindowId, dbgMap, {220, 220, 0, 0});
}

void CTerrainManager::ToggleVis()
{
	if (dbgTextureId < 0) {
		// /cheat
		// /debugdrawai
		// /team N
		// /spectator
		// "~block"
		dbgMap = new float [blockingMap.gridLow.size()];
		for (unsigned i = 0; i < blockingMap.gridLow.size(); ++i) {
			dbgMap[i] = (blockingMap.gridLow[i].blockerMask > 0) ? 1.0f : 0.0f;
		}
		dbgTextureId = circuit->GetDebugDrawer()->AddOverlayTexture(dbgMap, blockingMap.columnsLow, blockingMap.rowsLow);
		circuit->GetDebugDrawer()->SetOverlayTexturePos(dbgTextureId, 0.50f, 0.25f);
		circuit->GetDebugDrawer()->SetOverlayTextureSize(dbgTextureId, 0.40f, 0.40f);
		circuit->GetDebugDrawer()->SetOverlayTextureLabel(dbgTextureId, "Blocking Map");

		std::string label = utils::int_to_string(circuit->GetSkirmishAIId(), "Circuit AI [%i] :: Blocking Map (low)");
		sdlWindowId = circuit->GetDebugDrawer()->AddSDLWindow(blockingMap.columnsLow, blockingMap.rowsLow, label.c_str());
		circuit->GetDebugDrawer()->DrawMap(sdlWindowId, dbgMap, {220, 220, 0, 0});
	} else {
		circuit->GetDebugDrawer()->DelOverlayTexture(dbgTextureId);
		circuit->GetDebugDrawer()->DelSDLWindow(sdlWindowId);
		dbgTextureId = sdlWindowId = -1;
		delete[] dbgMap;
	}
}

void CTerrainManager::ToggleWidgetDraw()
{
	std::string cmd("ai_thr_draw:");
	std::string result = circuit->GetLua()->CallRules(cmd.c_str(), cmd.size());

	isWidgetDrawing = (result == "1");
	if (isWidgetDrawing) {
		cmd = utils::int_to_string(16, "ai_thr_size:%i");
		cmd += utils::float_to_string(0, " %f");
		circuit->GetLua()->CallRules(cmd.c_str(), cmd.size());

		UpdateVis();
	}
}

void CTerrainManager::LogTerrainAt(CCircuitDef* cdef, const AIFloat3& position)
{
	const int iS = GetSectorIndex(position);
	SMobileType* mobileType = GetMobileTypeById(cdef->GetMobileId());
	SImmobileType* immobileType = GetImmobileTypeById(cdef->GetImmobileId());
	circuit->LOG("TerrainData for %s", cdef->GetDef()->GetName());
	circuit->LOG("mobileType %p", mobileType);
	if (mobileType != nullptr) {  // a factory or mobile unit
		circuit->LOG("mobileType area: %p", mobileType->sector[iS].area);
		circuit->LOG("mobileType->sector[iS].S: %p", mobileType->sector[iS].S);
		if (mobileType->sector[iS].area != nullptr) {
			circuit->LOG("mobile area usable = %i | percentOfMap = %f", mobileType->sector[iS].area->areaUsable, mobileType->sector[iS].area->percentOfMap);
		}
	}
	circuit->LOG("immobileType %p", immobileType);
	if (immobileType != nullptr) {  // buildings
		circuit->LOG("immobile sector present = %i", immobileType->sector.find(iS) != immobileType->sector.end());
	}
}
#endif


/*
 * Owner 2026-11-23 (Pawn Retreat, AI 13 Boreas): fine ground reach. The area map
 * (CanMoveToPos) is 128 elmo per cell, so a cliff face or a cliff-locked plateau
 * top beside open ground passes it; the engine then stops the unit at the cliff
 * foot and the AI re-sends the same MOVE every few seconds. This works on the
 * engine slope map (16 elmo, 1 - cos slope, the unit of MoveDef maxSlope).
 */
namespace {
constexpr int GR_CELL = SQUARE_SIZE * 2;      // slope map cell, elmo
constexpr int GR_POCKET_R = 40;               // pocket test window half-size, cells (640 elmo)
constexpr float GR_PAIR_MAX = 1200.f;         // cut test only for goals this near, elmo
constexpr int GR_PAIR_MARGIN = 16;            // cut test window margin, cells (256 elmo)
constexpr int GR_BUDGET = 24;                 // flood fills per frame per AI
inline std::uint64_t GrKey(int kind, int mid, int a, int b, int c = 0, int d = 0) {
	// kind 3 bits | mobile 7 | a 12 | b 12 | c 15 | d 15
	return (std::uint64_t(kind & 7) << 61) | (std::uint64_t(mid & 127) << 54)
			| (std::uint64_t(a & 4095) << 42) | (std::uint64_t(b & 4095) << 30)
			| (std::uint64_t(c & 32767) << 15) | std::uint64_t(d & 32767);
}
}

const char* CTerrainManager::GroundReachName(GroundReach r)
{
	switch (r) {
		case GroundReach::OK:     return "ok";
		case GroundReach::STEEP:  return "steep";
		case GroundReach::POCKET: return "pocket";
		case GroundReach::CUT:    return "cut";
		case GroundReach::COARSE: return "area";
	}
	return "?";
}

bool CTerrainManager::GroundCellOk(const SMobileType* mt, int cx, int cz) const
{
	const FloatVec& slope = terrainData->GetSlopeMap();
	const int sx = terrainData->GetSlopeMapXSize();
	if ((sx <= 0) || slope.empty()) return true;
	const int sz = int(slope.size()) / sx;
	if ((cx < 0) || (cz < 0) || (cx >= sx) || (cz >= sz)) return false;
	const float h = areaData->GetElevationAt(cx * GR_CELL + GR_CELL / 2, cz * GR_CELL + GR_CELL / 2);
	if (h > mt->maxElevation) return false;
	if (h < 0.f) {
		if (mt->canHover || mt->canFloat) return true;  // on the water surface slope does not count
		if (h < mt->minElevation) return false;
	}
	return slope[cz * sx + cx] <= mt->maxSlope;
}

bool CTerrainManager::CanStandAt(const CCircuitDef* cdef, const AIFloat3& pos) const
{
	if ((cdef == nullptr) || cdef->IsAbleToFly()) return true;
	const SMobileType* mt = GetMobileTypeById(cdef->GetMobileId());
	if ((mt == nullptr) || terrainData->GetSlopeMap().empty()) return true;
	return GroundCellOk(mt, int(pos.x) / GR_CELL, int(pos.z) / GR_CELL);
}

/*
 * Owner 2026-12-08 (Swirly Rock, TECH AI 8's Legion gantry 9593 at (10032,4368) facing west):
 * the near pass took a site on the plateau rim whose exit drops ~80 elmos to the lowland inside
 * its 320-elmo lane. IsExitClear saw no structure or spot there and ReachableBattlefield only
 * asked the 128-elmo area map whether the probe point ahead connects to the front (it does,
 * from the lowland), so nothing asked whether the pad itself reaches that point. Its mechs and
 * heavy tanks stood at the lip for minutes (T3Unstick rounds at (9840..9890, 4300..4440)).
 *
 * Here: the largest ground units the gantry builds (every move type at the biggest footprint
 * among its build options, e.g. Legion's HBOT7 mech and HTANK7 tank) must walk from the door
 * row to `length` ahead on the engine's 16-elmo slope map (GroundCellOk: the engine checks only
 * a unit's centre square for slope and depth), through cells whose whole neighbourhood within
 * the unit's half width passes too (a ramp at least as wide as the unit, not a 16-elmo sliver).
 * The search stays in front of the door: the lane plus `length` to each side, never behind it.
 *
 * Cost: building defs and move types are fixed, so the walker list is a scan of the build
 * options (~10). Fast path O(lane cells, ~20x8) when every lane cell passes; otherwise one
 * flood per walker over (len/16) x ((width + 2 len)/16) cells (~1,000 for 320 elmos), into
 * reused member buffers. Called only for techlevel >= 3 factories, from IsExitClear.
 */
bool CTerrainManager::IsExitWalkable(CCircuitDef* cdef, const AIFloat3& pos, int facing, float length) const
{
	if ((cdef == nullptr) || (cdef->GetDef() == nullptr) || cdef->IsMobile() || (cdef->GetTechLevel() < 3.f)) {
		return true;
	}
	const FloatVec& slope = terrainData->GetSlopeMap();
	const int mapX = terrainData->GetSlopeMapXSize();
	if ((mapX <= 0) || slope.empty()) {
		return true;
	}
	const int mapZ = int(slope.size()) / mapX;

	// the largest ground units it builds: every move type at the biggest footprint
	struct SWalker { const SMobileType* mt; CCircuitDef* def; };
	std::array<SWalker, 8> walkers;
	int nWalkers = 0, bigFoot = 0;
	for (const CCircuitDef::Id id : cdef->GetBuildOptions()) {
		CCircuitDef* b = circuit->GetCircuitDef(id);
		if ((b == nullptr) || (b->GetDef() == nullptr) || !b->IsMobile() || b->IsAbleToFly()) {
			continue;
		}
		const SMobileType* mt = GetMobileTypeById(b->GetMobileId());
		if (mt == nullptr) {
			continue;
		}
		const int foot = std::max(b->GetDef()->GetXSize(), b->GetDef()->GetZSize());
		if (foot > bigFoot) {
			bigFoot = foot;
			nWalkers = 0;
		}
		if (foot < bigFoot) {
			continue;
		}
		bool seen = false;
		for (int i = 0; i < nWalkers; ++i) {
			seen = seen || (walkers[i].mt == mt);
		}
		if (!seen && (nWalkers < int(walkers.size()))) {
			walkers[nWalkers++] = SWalker{mt, b};
		}
	}
	if (nWalkers == 0) {
		return true;
	}

	if ((facing < 0) || (facing > 3)) {
		facing = UNIT_FACING_SOUTH;
	}
	UnitDef* unitDef = cdef->GetDef();
	// ExitLaneCells' footprint halves
	const float halfW = float(unitDef->GetXSize() / 2) * SQUARE_SIZE;
	const float halfD = float(unitDef->GetZSize() / 2) * SQUARE_SIZE;
	const layout_rank::Pt f = layout_rank::FacingForward(facing);
	const float fx = f.x, fz = f.z, sx = -fz, sz = fx;
	const float len = std::max(length, 4.f * GR_CELL);
	const float sideRoom = len;  // a ramp may turn aside as far as the lane is long
	const float halfSpan = halfW + sideRoom;
	const float doorX = pos.x + fx * halfD, doorZ = pos.z + fz * halfD;
	// cardinal facing: the window is an axis-aligned rectangle
	const float wx0 = std::min(doorX, doorX + fx * len) - std::fabs(sx) * halfSpan;
	const float wx1 = std::max(doorX, doorX + fx * len) + std::fabs(sx) * halfSpan;
	const float wz0 = std::min(doorZ, doorZ + fz * len) - std::fabs(sz) * halfSpan;
	const float wz1 = std::max(doorZ, doorZ + fz * len) + std::fabs(sz) * halfSpan;
	const int x0 = std::max(0, int(wx0) / GR_CELL), x1 = std::min(mapX - 1, int(wx1) / GR_CELL);
	const int z0 = std::max(0, int(wz0) / GR_CELL), z1 = std::min(mapZ - 1, int(wz1) / GR_CELL);
	if ((x1 < x0) || (z1 < z0)) {
		return false;  // the lane leaves the map
	}
	const int w = x1 - x0 + 1, h = z1 - z0 + 1;
	// erosion: a cell counts when every cell within the unit's half width (less half a square) passes
	const int ero = std::max(0, (bigFoot * SQUARE_SIZE / 2 - SQUARE_SIZE) / GR_CELL);
	const int rw = w + 2 * ero, rh = h + 2 * ero;
	if (int(exitWalkRaw.size()) < rw * rh) exitWalkRaw.resize(rw * rh);
	if (int(exitWalkCell.size()) < w * h) exitWalkCell.resize(w * h);

	auto along = [&](int cx, int cz, float& u, float& v) {
		const float px = float(cx * GR_CELL + GR_CELL / 2) - doorX, pz = float(cz * GR_CELL + GR_CELL / 2) - doorZ;
		u = px * fx + pz * fz;
		v = px * sx + pz * sz;
	};
	for (int k = 0; k < nWalkers; ++k) {
		const SMobileType* mt = walkers[k].mt;
		for (int rz = 0; rz < rh; ++rz) {
			for (int rx = 0; rx < rw; ++rx) {
				exitWalkRaw[rz * rw + rx] = GroundCellOk(mt, x0 - ero + rx, z0 - ero + rz) ? 1 : 0;
			}
		}
		bool laneAll = true;
		for (int cz = z0; cz <= z1; ++cz) {
			for (int cx = x0; cx <= x1; ++cx) {
				float u, v;
				along(cx, cz, u, v);
				std::uint8_t& c = exitWalkCell[(cz - z0) * w + (cx - x0)];
				if ((u < 0.f) || (u > len) || (std::fabs(v) > halfSpan)) {
					c = 0;
					continue;
				}
				bool ok = true;
				for (int dz = -ero; ok && (dz <= ero); ++dz) {
					for (int dx = -ero; ok && (dx <= ero); ++dx) {
						ok = exitWalkRaw[(cz - z0 + ero + dz) * rw + (cx - x0 + ero + dx)] != 0;
					}
				}
				c = ok ? 1 : 2;
				if (!ok && (std::fabs(v) <= halfW)) {
					laneAll = false;
				}
			}
		}
		if (laneAll) {
			continue;  // straight out: every lane cell walkable
		}
		// flood from the door row (the first two cells ahead, across the door's width)
		exitWalkQueue.clear();
		for (int cz = z0; cz <= z1; ++cz) {
			for (int cx = x0; cx <= x1; ++cx) {
				const int i = (cz - z0) * w + (cx - x0);
				if (exitWalkCell[i] != 1) continue;
				float u, v;
				along(cx, cz, u, v);
				if ((u < 2.f * GR_CELL) && (std::fabs(v) <= halfW)) {
					exitWalkCell[i] = 3;
					exitWalkQueue.push_back(i);
				}
			}
		}
		const char* why = exitWalkQueue.empty() ? "no walkable ground at its door" : "no way from its door to the lane end";
		bool out = false;
		for (size_t q = 0; (q < exitWalkQueue.size()) && !out; ++q) {
			const int i = exitWalkQueue[q];
			const int cx = x0 + i % w, cz = z0 + i / w;
			float u, v;
			along(cx, cz, u, v);
			if (u >= len - GR_CELL) {
				out = true;
				break;
			}
			auto push = [&](int nx, int nz) {
				if ((nx < x0) || (nx > x1) || (nz < z0) || (nz > z1)) return;
				const int j = (nz - z0) * w + (nx - x0);
				if (exitWalkCell[j] != 1) return;
				exitWalkCell[j] = 3;
				exitWalkQueue.push_back(j);
			};
			push(cx - 1, cz);
			push(cx + 1, cz);
			push(cx, cz - 1);
			push(cx, cz + 1);
		}
		if (!out) {
			++exitWalkRejects;
			const int frame = circuit->GetLastFrame();
			if ((exitWalkLogFrame < 0) || (frame - exitWalkLogFrame >= FRAMES_PER_SEC * 2)) {
				exitWalkLogFrame = frame;
				circuit->LOG("EXITWALK: %s at (%.0f, %.0f) facing %i refused: %s (max slope %.2f, footprint %i) has %s, %.0f elmos ahead (%i refused so far)",
						unitDef->GetName(), pos.x, pos.z, facing, walkers[k].def->GetDef()->GetName(), mt->maxSlope, bigFoot,
						why, len, exitWalkRejects);
			}
			return false;
		}
	}
	return true;
}

bool CTerrainManager::GroundFlood(const CCircuitDef* cdef, const AIFloat3& from, const AIFloat3& centre, float radius)
{
	floodW = floodH = 0;
	if ((cdef == nullptr) || cdef->IsAbleToFly()) return false;
	const SMobileType* mt = GetMobileTypeById(cdef->GetMobileId());
	const int mapX = terrainData->GetSlopeMapXSize();
	if ((mt == nullptr) || (mapX <= 0) || terrainData->GetSlopeMap().empty()) return false;
	const int mapZ = int(terrainData->GetSlopeMap().size()) / mapX;
	const int cx = int(centre.x) / GR_CELL, cz = int(centre.z) / GR_CELL, r = std::max(2, int(radius) / GR_CELL);
	const int x0 = std::max(0, cx - r), z0 = std::max(0, cz - r);
	const int x1 = std::min(mapX - 1, cx + r), z1 = std::min(mapZ - 1, cz + r);
	if ((x1 < x0) || (z1 < z0)) return false;
	// the seed: our own cell, or where the line from the centre to us leaves the window
	AIFloat3 seed = from;
	const float dx = from.x - centre.x, dz = from.z - centre.z, d = std::sqrt(dx * dx + dz * dz);
	const float inner = float(r - 1) * GR_CELL;
	if ((std::fabs(dx) > inner) || (std::fabs(dz) > inner)) {
		const float k = inner / std::max(std::fabs(dx), std::fabs(dz));
		seed = AIFloat3(centre.x + dx * k, 0.f, centre.z + dz * k);
	}
	(void)d;
	int sx = std::clamp(int(seed.x) / GR_CELL, x0, x1), sz = std::clamp(int(seed.z) / GR_CELL, z0, z1);
	bool found = GroundCellOk(mt, sx, sz);
	for (int rr = 1; (rr <= 4) && !found; ++rr) {
		for (int oz = -rr; (oz <= rr) && !found; ++oz) {
			for (int ox = -rr; (ox <= rr) && !found; ++ox) {
				const int nx = sx + ox, nz = sz + oz;
				if ((nx < x0) || (nx > x1) || (nz < z0) || (nz > z1)) continue;
				if (GroundCellOk(mt, nx, nz)) { sx = nx; sz = nz; found = true; }
			}
		}
	}
	if (!found) return false;
	floodX0 = x0; floodZ0 = z0; floodW = x1 - x0 + 1; floodH = z1 - z0 + 1;
	if (floodMark.size() < size_t(floodW * floodH)) floodMark.assign(floodW * floodH, 0);
	if (++floodStamp >= (1 << 30)) { std::fill(floodMark.begin(), floodMark.end(), 0); floodStamp = 1; }
	floodQueue.clear();
	auto push = [&](int x, int z) {
		const int i = (z - floodZ0) * floodW + (x - floodX0);
		if ((floodMark[i] == floodStamp) || (floodMark[i] == -floodStamp)) return;
		if (!GroundCellOk(mt, x, z)) { floodMark[i] = -floodStamp; return; }
		floodMark[i] = floodStamp;
		floodQueue.push_back(i);
	};
	push(sx, sz);
	for (size_t q = 0; q < floodQueue.size(); ++q) {
		const int i = floodQueue[q];
		const int x = floodX0 + i % floodW, z = floodZ0 + i / floodW;
		if (x > x0) push(x - 1, z);
		if (x < x1) push(x + 1, z);
		if (z > z0) push(x, z - 1);
		if (z < z1) push(x, z + 1);
	}
	return true;
}

bool CTerrainManager::FloodReached(const AIFloat3& pos) const
{
	if ((floodW <= 0) || (floodH <= 0)) return false;
	const int x = int(pos.x) / GR_CELL - floodX0, z = int(pos.z) / GR_CELL - floodZ0;
	if ((x < 0) || (z < 0) || (x >= floodW) || (z >= floodH)) return false;
	return floodMark[z * floodW + x] == floodStamp;
}

// Played (All That Simmers 12-16): lava pools beside every geo vent leave the
// vent's 128-elmo sector, and often every sector centre within build range,
// out of the builder's area, so CanReachAt / CanReachMex refused vents players
// walk up to. Fine test with the builder's move type on the 16-elmo slope map:
// flood the standable cells (never below 0 where water is harmful) in a window
// of range + GEO_REACH_MARGIN round position, seeded from the builder's cell
// when inside and from every window-edge cell on the builder's area (the area
// map carries it the rest of the way); true when a flooded cell centre lies
// within range of position. Cost O(window cells), (2 (range + margin) / 16)^2,
// about 1,400 for a T1 constructor, with two local buffers; callers run it only
// for a vent the coarse tests refused, a handful per map.
bool CTerrainManager::CanReachBuildSpotFineSafe(CCircuitUnit* unit, const AIFloat3& position, const float range, const float threat)
{
	constexpr float GEO_REACH_MARGIN = 160.f;
	if ((unit == nullptr) || !ValidReachDestination(position, range)) return false;
	if (circuit->GetThreatMap()->GetThreatAt(unit, position) > threat) return false;  // the unit's own layer, as CanReachAtSafe
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (cdef->IsAbleToFly()) return true;
	SArea* area = unit->GetArea();
	const SMobileType* mt = GetMobileTypeById(cdef->GetMobileId());
	const int mapX = terrainData->GetSlopeMapXSize();
	if ((area == nullptr) || (mt == nullptr) || (mapX <= 0) || terrainData->GetSlopeMap().empty()) return false;
	const int mapZ = int(terrainData->GetSlopeMap().size()) / mapX;
	const int r = int(range + GEO_REACH_MARGIN) / GR_CELL + 1;
	const int cx = int(position.x) / GR_CELL, cz = int(position.z) / GR_CELL;
	const int x0 = std::max(0, cx - r), z0 = std::max(0, cz - r);
	const int x1 = std::min(mapX - 1, cx + r), z1 = std::min(mapZ - 1, cz + r);
	if ((x1 < x0) || (z1 < z0)) return false;
	const int w = x1 - x0 + 1, h = z1 - z0 + 1;
	const bool harmful = terrainData->waterIsHarmful;
	auto centre = [](int x, int z) { return AIFloat3(float(x * GR_CELL + GR_CELL / 2), 0.f, float(z * GR_CELL + GR_CELL / 2)); };
	auto standable = [&](int x, int z) {
		if (!GroundCellOk(mt, x, z)) return false;
		const AIFloat3 c = centre(x, z);
		return !harmful || (areaData->GetElevationAt(c.x, c.z) >= 0.f);
	};
	const float rangeSq = SQUARE(range);
	std::vector<std::uint8_t> mark(size_t(w) * size_t(h), 0);  // 1 = queued, 2 = refused
	std::vector<int> queue;
	queue.reserve(size_t(w) * size_t(h));
	auto push = [&](int x, int z) {
		std::uint8_t& m = mark[size_t(z - z0) * size_t(w) + size_t(x - x0)];
		if (m != 0) return;
		if (!standable(x, z)) { m = 2; return; }
		m = 1;
		queue.push_back((z - z0) * w + (x - x0));
	};
	const AIFloat3 from = unit->GetPos(circuit->GetLastFrame());
	const int fx = int(from.x) / GR_CELL, fz = int(from.z) / GR_CELL;
	if ((fx >= x0) && (fx <= x1) && (fz >= z0) && (fz <= z1)) push(fx, fz);
	for (int x = x0; x <= x1; ++x) {
		for (int z : {z0, z1}) {
			if (CanMoveToPos(area, centre(x, z))) push(x, z);
		}
	}
	for (int z = z0 + 1; z < z1; ++z) {
		for (int x : {x0, x1}) {
			if (CanMoveToPos(area, centre(x, z))) push(x, z);
		}
	}
	for (size_t q = 0; q < queue.size(); ++q) {
		const int x = x0 + queue[q] % w, z = z0 + queue[q] / w;
		if (centre(x, z).SqDistance2D(position) <= rangeSq) return true;
		if (x > x0) push(x - 1, z);
		if (x < x1) push(x + 1, z);
		if (z > z0) push(x, z - 1);
		if (z < z1) push(x, z + 1);
	}
	return false;
}

// Played (All That Simmers 12-17, team 1): a vent on an island in a lava lake, dry shore
// 136-150 elmos away, the engine's build range for a geo 130 + 38. The engine walked an
// Armada construction vehicle into the lava toward the vent; slowed and burning, its order
// failed three times and the vent stayed a frame. This finds a dry stand inside the real
// range that the unit reaches without wading, so the builder parks there and builds.
// Same window and walk as CanReachBuildSpotFineSafe, but any cell below 0 is refused
// (lava or water: a geo never needs a wet stand). O(w*h) cells, w = h ~ 2 * (range + 160) / 16;
// called only from a geo task's Execute (start and idle), never per frame.
// Pass 2 (g10, 12-17): the stand nearest the unit sat at the very edge of the range (152 of
// 152) and the builders stopped 20-70 elmos short of it, outside the engine's range, where the
// engine's own walk failed. The range is now 3D (the engine measures 3D; the vent island
// stands ~10 elmos above the shore), the stand nearest the vent wins in 16-elmo bands (the
// first 96 elmos count as one band; ties: nearer the unit), and stands within 32 elmos of
// `avoid` (spots the engine failed to reach) are skipped.
AIFloat3 CTerrainManager::FindDryBuildStand(CCircuitUnit* unit, const AIFloat3& position, const float range,
		const std::vector<AIFloat3>* avoid)
{
	constexpr float GEO_REACH_MARGIN = 160.f;
	if ((unit == nullptr) || !ValidReachDestination(position, range)) return -RgtVector;
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (cdef->IsAbleToFly()) return -RgtVector;
	SArea* area = unit->GetArea();
	const SMobileType* mt = GetMobileTypeById(cdef->GetMobileId());
	const int mapX = terrainData->GetSlopeMapXSize();
	if ((area == nullptr) || (mt == nullptr) || (mapX <= 0) || terrainData->GetSlopeMap().empty()) return -RgtVector;
	const int mapZ = int(terrainData->GetSlopeMap().size()) / mapX;
	const int r = int(range + GEO_REACH_MARGIN) / GR_CELL + 1;
	const int cx = int(position.x) / GR_CELL, cz = int(position.z) / GR_CELL;
	const int x0 = std::max(0, cx - r), z0 = std::max(0, cz - r);
	const int x1 = std::min(mapX - 1, cx + r), z1 = std::min(mapZ - 1, cz + r);
	if ((x1 < x0) || (z1 < z0)) return -RgtVector;
	const int w = x1 - x0 + 1, h = z1 - z0 + 1;
	auto centre = [](int x, int z) { return AIFloat3(float(x * GR_CELL + GR_CELL / 2), 0.f, float(z * GR_CELL + GR_CELL / 2)); };
	auto standable = [&](int x, int z) {
		if (!GroundCellOk(mt, x, z)) return false;
		const AIFloat3 c = centre(x, z);
		return areaData->GetElevationAt(c.x, c.z) >= 0.f;
	};
	const float rangeSq = SQUARE(range);
	std::vector<std::uint8_t> mark(size_t(w) * size_t(h), 0);  // 1 = queued, 2 = refused
	std::vector<int> queue;
	queue.reserve(size_t(w) * size_t(h));
	auto push = [&](int x, int z) {
		std::uint8_t& m = mark[size_t(z - z0) * size_t(w) + size_t(x - x0)];
		if (m != 0) return;
		if (!standable(x, z)) { m = 2; return; }
		m = 1;
		queue.push_back((z - z0) * w + (x - x0));
	};
	const AIFloat3 from = unit->GetPos(circuit->GetLastFrame());
	const int fx = int(from.x) / GR_CELL, fz = int(from.z) / GR_CELL;
	if ((fx >= x0) && (fx <= x1) && (fz >= z0) && (fz <= z1)) push(fx, fz);
	for (int x = x0; x <= x1; ++x) {
		for (int z : {z0, z1}) {
			if (CanMoveToPos(area, centre(x, z))) push(x, z);
		}
	}
	for (int z = z0 + 1; z < z1; ++z) {
		for (int x : {x0, x1}) {
			if (CanMoveToPos(area, centre(x, z))) push(x, z);
		}
	}
	const float siteY = std::max(0.f, areaData->GetElevationAt(position.x, position.z));
	auto avoided = [&](const AIFloat3& c) {
		if (avoid == nullptr) return false;
		for (const AIFloat3& a : *avoid) {
			if (c.SqDistance2D(a) < SQUARE(32.f)) return true;
		}
		return false;
	};
	AIFloat3 best = -RgtVector;
	float bestScore = std::numeric_limits<float>::max();
	for (size_t q = 0; q < queue.size(); ++q) {
		const int x = x0 + queue[q] % w, z = z0 + queue[q] / w;
		const AIFloat3 c = centre(x, z);
		const float dy = std::max(0.f, areaData->GetElevationAt(c.x, c.z)) - siteY;
		const float site3Sq = c.SqDistance2D(position) + dy * dy;
		if ((site3Sq <= rangeSq) && !avoided(c)) {
			// nearest the vent first (16-elmo bands; all of the first 96 elmos is one band, so a
			// plain vent keeps a stand on the unit's side and off the plant), then nearest the unit
			const float band = std::max(6.f, std::floor(std::sqrt(site3Sq) / GR_CELL));
			const float score = band * 1e7f + c.SqDistance2D(from);
			if (score < bestScore) { bestScore = score; best = c; }
		}
		if (x > x0) push(x - 1, z);
		if (x < x1) push(x + 1, z);
		if (z > z0) push(x, z - 1);
		if (z < z1) push(x, z + 1);
	}
	if (geom::is_valid(best)) best.y = areaData->GetElevationAt(best.x, best.z);
	return best;
}

bool CTerrainManager::GroundReachBudget()
{
	const int frame = circuit->GetLastFrame();
	if (frame != groundBudgetFrame) { groundBudgetFrame = frame; groundBudgetUsed = 0; }
	if (groundBudgetUsed >= GR_BUDGET) return false;
	++groundBudgetUsed;
	return true;
}

int CTerrainManager::GroundBfs(const SMobileType* mt, int sx, int sz, int x0, int z0, int x1, int z1,
		int gx, int gz, bool& touchedBorder)
{
	touchedBorder = false;
	const int mapX = terrainData->GetSlopeMapXSize();
	const int mapZ = int(terrainData->GetSlopeMap().size()) / std::max(1, mapX);
	// The window edge counts as "ground goes on" only where it is not the map edge.
	const bool openW = x0 > 0, openE = x1 < mapX - 1, openN = z0 > 0, openS = z1 < mapZ - 1;
	x0 = std::max(0, x0); z0 = std::max(0, z0);
	x1 = std::min(mapX - 1, x1); z1 = std::min(mapZ - 1, z1);
	if ((sx < x0) || (sx > x1) || (sz < z0) || (sz > z1)) return 0;
	const int w = x1 - x0 + 1, hgt = z1 - z0 + 1;
	if (groundBfsMark.size() < size_t(w * hgt)) groundBfsMark.assign(w * hgt, 0);
	if (++groundBfsStamp == 0) { std::fill(groundBfsMark.begin(), groundBfsMark.end(), 0); groundBfsStamp = 1; }
	groundBfsQueue.clear();
	auto push = [&](int x, int z) {
		const int i = (z - z0) * w + (x - x0);
		if (groundBfsMark[i] == groundBfsStamp) return;
		groundBfsMark[i] = groundBfsStamp;
		if (!GroundCellOk(mt, x, z)) return;
		groundBfsQueue.push_back(i);
	};
	push(sx, sz);
	for (size_t q = 0; q < groundBfsQueue.size(); ++q) {
		const int i = groundBfsQueue[q];
		const int x = x0 + i % w, z = z0 + i / w;
		if ((x == gx) && (z == gz)) return 1;
		if (((x == x0) && openW) || ((x == x1) && openE) || ((z == z0) && openN) || ((z == z1) && openS)) touchedBorder = true;
		if (x > x0) push(x - 1, z);
		if (x < x1) push(x + 1, z);
		if (z > z0) push(x, z - 1);
		if (z < z1) push(x, z + 1);
	}
	return 0;
}

CTerrainManager::GroundReach CTerrainManager::CheckGroundReach(CCircuitUnit* unit, const AIFloat3& from, const AIFloat3& to, bool coarse)
{
	if (unit == nullptr) return GroundReach::OK;
	const CCircuitDef* cdef = unit->GetCircuitDef();
	if (cdef->IsAbleToFly()) return GroundReach::OK;
	const SMobileType* mt = GetMobileTypeById(cdef->GetMobileId());
	if ((mt == nullptr) || terrainData->GetSlopeMap().empty()) return GroundReach::OK;
	if (coarse && !CanMoveToPos(unit->GetArea(), to)) return GroundReach::COARSE;
	const int frame = circuit->GetLastFrame();
	const int mid = cdef->GetMobileId();
	if (IsGroundGoalBad(unit, to)) return GroundReach::STEEP;

	const int gx = int(to.x) / GR_CELL, gz = int(to.z) / GR_CELL;
	if (!GroundCellOk(mt, gx, gz)) return GroundReach::STEEP;
	int fx = int(from.x) / GR_CELL, fz = int(from.z) / GR_CELL;
	if ((fx == gx) && (fz == gz)) return GroundReach::OK;
	if (!GroundCellOk(mt, fx, fz)) {  // standing on a slope edge: start from a passable neighbour
		bool found = false;
		for (int r = 1; (r <= 2) && !found; ++r) {
			for (int dz = -r; (dz <= r) && !found; ++dz) {
				for (int dx = -r; (dx <= r) && !found; ++dx) {
					if (GroundCellOk(mt, fx + dx, fz + dz)) { fx += dx; fz += dz; found = true; }
				}
			}
		}
		if (!found) return GroundReach::OK;  // unknown: keep the old behaviour
	}

	if (frame - groundPurgeFrame > FRAMES_PER_SEC * 30) {
		groundPurgeFrame = frame;
		for (auto it = groundPairCache.begin(); it != groundPairCache.end(); ) it = (it->second.first < frame) ? groundPairCache.erase(it) : std::next(it);
		for (auto it = groundPocketCache.begin(); it != groundPocketCache.end(); ) it = (it->second.first < frame) ? groundPocketCache.erase(it) : std::next(it);
		for (auto it = groundBadGoals.begin(); it != groundBadGoals.end(); ) it = (it->second < frame) ? groundBadGoals.erase(it) : std::next(it);
	}

	// 1) near goal: the unit's own ground reaches it, or is closed off without it
	if (from.SqDistance2D(to) <= SQUARE(GR_PAIR_MAX)) {
		const std::uint64_t key = GrKey(1, mid, fx / 4, fz / 4, gx, gz);
		auto it = groundPairCache.find(key);
		if ((it != groundPairCache.end()) && (it->second.first >= frame)) {
			if (it->second.second != int(GroundReach::OK)) return GroundReach(it->second.second);
		} else {
			if (!GroundReachBudget()) return GroundReach::OK;
			bool border = false;
			const int reached = GroundBfs(mt, fx, fz,
					std::min(fx, gx) - GR_PAIR_MARGIN, std::min(fz, gz) - GR_PAIR_MARGIN,
					std::max(fx, gx) + GR_PAIR_MARGIN, std::max(fz, gz) + GR_PAIR_MARGIN, gx, gz, border);
			if (reached == 1) {
				groundPairCache[key] = {frame + FRAMES_PER_SEC * 15, std::int8_t(GroundReach::OK)};
				return GroundReach::OK;
			}
			if (!border) {  // the unit's ground is closed inside the window and the goal is not on it
				groundPairCache[key] = {frame + FRAMES_PER_SEC * 15, std::int8_t(GroundReach::CUT)};
				return GroundReach::CUT;
			}
			// the way round leaves the window: the pocket test decides
			groundPairCache[key] = {frame + FRAMES_PER_SEC * 15, std::int8_t(GroundReach::OK)};
		}
	}

	// 2) the goal's own patch: a closed pocket (cliff-locked) the unit is not in
	const std::uint64_t pkey = GrKey(2, mid, 0, 0, gx, gz);
	auto pit = groundPocketCache.find(pkey);
	std::int8_t enclosed;
	if ((pit != groundPocketCache.end()) && (pit->second.first >= frame)) {
		enclosed = pit->second.second;
	} else {
		if (!GroundReachBudget()) return GroundReach::OK;
		bool border = false;
		GroundBfs(mt, gx, gz, gx - GR_POCKET_R, gz - GR_POCKET_R, gx + GR_POCKET_R, gz + GR_POCKET_R, -1, -1, border);
		enclosed = border ? 0 : 1;
		groundPocketCache[pkey] = {frame + FRAMES_PER_SEC * 120, enclosed};
	}
	if (enclosed == 0) return GroundReach::OK;
	// closed: OK only when the unit stands in the same patch
	if ((std::abs(fx - gx) > GR_POCKET_R) || (std::abs(fz - gz) > GR_POCKET_R)) return GroundReach::POCKET;
	if (!GroundReachBudget()) return GroundReach::OK;
	bool border = false;
	return (GroundBfs(mt, gx, gz, gx - GR_POCKET_R, gz - GR_POCKET_R, gx + GR_POCKET_R, gz + GR_POCKET_R, fx, fz, border) == 1)
			? GroundReach::OK : GroundReach::POCKET;
}

bool CTerrainManager::SnapGroundGoal(CCircuitUnit* unit, const AIFloat3& from, AIFloat3& to, float radius, bool coarse)
{
	if (CheckGroundReach(unit, from, to, coarse) == GroundReach::OK) return false;
	const SMobileType* mt = GetMobileTypeById(unit->GetCircuitDef()->GetMobileId());
	if (mt == nullptr) return false;
	const int gx = int(to.x) / GR_CELL, gz = int(to.z) / GR_CELL;
	const int rmax = std::max(1, int(radius) / GR_CELL);
	AIFloat3 best;
	bool found = false;
	int checks = 0;
	for (int r = 1; (r <= rmax) && !found && (checks < 16); ++r) {
		if ((r > 2) && (r % 2)) continue;  // past 32 elmo, rings 32 elmo apart
		// candidates on this ring, best (near the goal, toward the unit) first
		std::vector<std::pair<float, AIFloat3>> ring;
		for (int dz = -r; dz <= r; ++dz) {
			for (int dx = -r; dx <= r; ++dx) {
				if ((std::abs(dx) != r) && (std::abs(dz) != r)) continue;
				if (!GroundCellOk(mt, gx + dx, gz + dz)) continue;
				AIFloat3 p((gx + dx) * GR_CELL + GR_CELL / 2, to.y, (gz + dz) * GR_CELL + GR_CELL / 2);
				if (!geom::is_in_map(p)) continue;
				ring.emplace_back(std::sqrt(p.SqDistance2D(to)) + 0.25f * std::sqrt(p.SqDistance2D(from)), p);
			}
		}
		std::sort(ring.begin(), ring.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
		for (const auto& c : ring) {
			if (++checks > 16) break;
			if (CheckGroundReach(unit, from, c.second, coarse) == GroundReach::OK) { best = c.second; found = true; break; }
		}
	}
	if (!found) return false;
	to = best;
	return true;
}

bool CTerrainManager::SnapSteepGoal(CCircuitUnit* unit, const AIFloat3& from, AIFloat3& to, float radius)
{
	if ((unit == nullptr) || unit->GetCircuitDef()->IsAbleToFly() || terrainData->GetSlopeMap().empty()) return false;
	const SMobileType* mt = GetMobileTypeById(unit->GetCircuitDef()->GetMobileId());
	if (mt == nullptr) return false;
	const int gx = int(to.x) / GR_CELL, gz = int(to.z) / GR_CELL;
	if (GroundCellOk(mt, gx, gz)) return false;
	const int rmax = std::max(1, int(radius) / GR_CELL);
	for (int r = 1; r <= rmax; ++r) {
		float bestScore = std::numeric_limits<float>::max();
		AIFloat3 best;
		for (int dz = -r; dz <= r; ++dz) {
			for (int dx = -r; dx <= r; ++dx) {
				if ((std::abs(dx) != r) && (std::abs(dz) != r)) continue;
				if (!GroundCellOk(mt, gx + dx, gz + dz)) continue;
				AIFloat3 p((gx + dx) * GR_CELL + GR_CELL / 2, to.y, (gz + dz) * GR_CELL + GR_CELL / 2);
				if (!geom::is_in_map(p)) continue;
				const float score = p.SqDistance2D(to) + 0.0625f * p.SqDistance2D(from);
				if (score < bestScore) { bestScore = score; best = p; }
			}
		}
		if (bestScore < std::numeric_limits<float>::max()) {
			to = best;
			return true;
		}
	}
	return false;
}

const CTerrainManager::SGroundIslands* CTerrainManager::GetGroundIslands(int mobileId)
{
	const SMobileType* mt = GetMobileTypeById(mobileId);
	const FloatVec& slope = terrainData->GetSlopeMap();
	const int w = terrainData->GetSlopeMapXSize();
	if ((mt == nullptr) || slope.empty() || (w <= 0)) return nullptr;
	const int h = int(slope.size()) / w;
	const int frame = circuit->GetLastFrame();
	SGroundIslands& gi = groundIslands[mobileId];
	if ((gi.builtFrame >= 0) && (frame - gi.builtFrame < FRAMES_PER_SEC * 180)
			&& (gi.label.size() == size_t(w) * size_t(h))) {
		return &gi;
	}
	gi.builtFrame = frame;
	gi.label.assign(size_t(w) * size_t(h), 0);
	gi.size.assign(1, 0);
	std::vector<std::uint8_t> ok(size_t(w) * size_t(h));
	for (int z = 0; z < h; ++z) {
		for (int x = 0; x < w; ++x) ok[z * w + x] = GroundCellOk(mt, x, z) ? 1 : 0;
	}
	int next = 1;
	for (int i0 = 0; i0 < w * h; ++i0) {
		if (!ok[i0] || (gi.label[i0] != 0)) continue;
		const std::uint16_t id = (next < 65535) ? std::uint16_t(next++) : std::uint16_t(65535);
		if (gi.size.size() <= id) gi.size.resize(size_t(id) + 1, 0);
		groundIslandQueue.clear();
		groundIslandQueue.push_back(i0);
		gi.label[i0] = id;
		for (size_t q = 0; q < groundIslandQueue.size(); ++q) {
			const int i = groundIslandQueue[q];
			const int x = i % w, z = i / w;
			auto push = [&](int j) {
				if (ok[j] && (gi.label[j] == 0)) { gi.label[j] = id; groundIslandQueue.push_back(j); }
			};
			if (x > 0) push(i - 1);
			if (x < w - 1) push(i + 1);
			if (z > 0) push(i - w);
			if (z < h - 1) push(i + w);
		}
		gi.size[id] += int(groundIslandQueue.size());
	}
	return &gi;
}

float CTerrainManager::FootprintHalf(const CCircuitDef* cdef)
{
	// unitdef footprint in heightmap squares (8 elmo); half of the larger side
	return 0.5f * float(std::max(cdef->GetDef()->GetXSize(), cdef->GetDef()->GetZSize())) * SQUARE_SIZE;
}

std::uint16_t CTerrainManager::HomeIsland(CCircuitUnit* unit, const SGroundIslands*& gi)
{
	gi = nullptr;
	if ((unit == nullptr) || unit->GetCircuitDef()->IsAbleToFly()) return 65535;
	const SMobileType* mt = GetMobileTypeById(unit->GetCircuitDef()->GetMobileId());
	if ((mt == nullptr) || (!mt->canHover && (mt->maxElevation < 0.f))) return 65535;  // ships: not for them
	gi = GetGroundIslands(unit->GetCircuitDef()->GetMobileId());
	if (gi == nullptr) return 65535;
	const std::vector<std::uint16_t>& lab = gi->label;
	const int w = terrainData->GetSlopeMapXSize(), h = int(lab.size()) / std::max(1, w);
	auto at = [&](int x, int z) -> std::uint16_t {
		return ((x < 0) || (z < 0) || (x >= w) || (z >= h)) ? std::uint16_t(0) : lab[z * w + x];
	};
	const AIFloat3& from = unit->GetPos(circuit->GetLastFrame());
	const int fx = int(from.x) / GR_CELL, fz = int(from.z) / GR_CELL;
	std::uint16_t home = at(fx, fz);
	for (int r = 1; (r <= 2) && (home == 0); ++r) {
		for (int dz = -r; (dz <= r) && (home == 0); ++dz) {
			for (int dx = -r; (dx <= r) && (home == 0); ++dx) home = at(fx + dx, fz + dz);
		}
	}
	return home;
}

bool CTerrainManager::FootprintOnIsland(const SGroundIslands* gi, std::uint16_t home, float x, float z, float half) const
{
	const std::vector<std::uint16_t>& lab = gi->label;
	const int w = terrainData->GetSlopeMapXSize(), h = int(lab.size()) / std::max(1, w);
	const int x0 = int(x - half) / GR_CELL, x1 = int(x + half - 1.f) / GR_CELL;
	const int z0 = int(z - half) / GR_CELL, z1 = int(z + half - 1.f) / GR_CELL;
	if ((x0 < 0) || (z0 < 0) || (x1 >= w) || (z1 >= h)) return false;
	for (int cz = z0; cz <= z1; ++cz) {
		for (int cx = x0; cx <= x1; ++cx) {
			if (lab[cz * w + cx] != home) return false;
		}
	}
	return true;
}

bool CTerrainManager::FootprintClear(CCircuitUnit* unit, const AIFloat3& pos)
{
	const SGroundIslands* gi;
	const std::uint16_t home = HomeIsland(unit, gi);
	if ((gi == nullptr) || (home == 0) || (home == 65535)) return true;
	return FootprintOnIsland(gi, home, pos.x, pos.z, FootprintHalf(unit->GetCircuitDef()));
}

bool CTerrainManager::SnapFootprintGoal(CCircuitUnit* unit, const AIFloat3& from, AIFloat3& to, float radius)
{
	const SGroundIslands* gi;
	const std::uint16_t home = HomeIsland(unit, gi);
	if ((gi == nullptr) || (home == 0) || (home == 65535)) return false;
	const float half = FootprintHalf(unit->GetCircuitDef());
	if (FootprintOnIsland(gi, home, to.x, to.z, half)) return false;
	// candidates on a 16-elmo lattice through the goal, ring by ring; the first ring with a
	// clear footprint wins (nearest the goal, toward the unit on ties)
	const int rmax = std::max(1, int(radius) / GR_CELL);
	for (int r = 1; r <= rmax; ++r) {
		float bestScore = std::numeric_limits<float>::max();
		AIFloat3 best;
		for (int dz = -r; dz <= r; ++dz) {
			for (int dx = -r; dx <= r; ++dx) {
				if ((std::abs(dx) != r) && (std::abs(dz) != r)) continue;
				const AIFloat3 p(to.x + dx * GR_CELL, to.y, to.z + dz * GR_CELL);
				if (!geom::is_in_map(p) || !FootprintOnIsland(gi, home, p.x, p.z, half)) continue;
				const float score = p.SqDistance2D(to) + 0.0625f * p.SqDistance2D(from);
				if (score < bestScore) { bestScore = score; best = p; }
			}
		}
		if (bestScore < std::numeric_limits<float>::max()) {
			to = best;
			return true;
		}
	}
	return false;
}

std::uint16_t CTerrainManager::GroundIslandAt(const CCircuitDef* cdef, const AIFloat3& pos)
{
	if ((cdef == nullptr) || cdef->IsAbleToFly()) return 65535;
	const SGroundIslands* gi = GetGroundIslands(cdef->GetMobileId());
	if (gi == nullptr) return 65535;
	const std::vector<std::uint16_t>* lab = &gi->label;
	const int w = terrainData->GetSlopeMapXSize(), h = int(lab->size()) / std::max(1, w);
	const int x = int(pos.x) / GR_CELL, z = int(pos.z) / GR_CELL;
	if ((x < 0) || (z < 0) || (x >= w) || (z >= h)) return 0;
	return (*lab)[z * w + x];
}

bool CTerrainManager::SnapIslandGoal(CCircuitUnit* unit, const AIFloat3& from, AIFloat3& to, float radius, const char*& why)
{
	why = "";
	if ((unit == nullptr) || unit->GetCircuitDef()->IsAbleToFly()) return false;
	// Ships and submarines keep the steep-only snap (caller fallback): their "islands" are
	// water bodies, and the island snap is for land units at cliffs (owner 2026-12-02).
	const SMobileType* mt = GetMobileTypeById(unit->GetCircuitDef()->GetMobileId());
	if ((mt == nullptr) || (!mt->canHover && (mt->maxElevation < 0.f))) return false;
	const SGroundIslands* gi = GetGroundIslands(unit->GetCircuitDef()->GetMobileId());
	if (gi == nullptr) return false;
	const std::vector<std::uint16_t>& lab = gi->label;
	const int w = terrainData->GetSlopeMapXSize(), h = int(lab.size()) / std::max(1, w);
	auto at = [&](int x, int z) -> std::uint16_t {
		return ((x < 0) || (z < 0) || (x >= w) || (z >= h)) ? std::uint16_t(0) : lab[z * w + x];
	};
	// the unit's island: its own cell, or a standable neighbour when it stands on a slope edge
	const int fx = int(from.x) / GR_CELL, fz = int(from.z) / GR_CELL;
	std::uint16_t home = at(fx, fz);
	for (int r = 1; (r <= 2) && (home == 0); ++r) {
		for (int dz = -r; (dz <= r) && (home == 0); ++dz) {
			for (int dx = -r; (dx <= r) && (home == 0); ++dx) home = at(fx + dx, fz + dz);
		}
	}
	if ((home == 0) || (home == 65535)) return false;  // unknown: keep the order
	const int gx = int(to.x) / GR_CELL, gz = int(to.z) / GR_CELL;
	const std::uint16_t goal = at(gx, gz);
	if (goal == home) return false;
	// The unit stands on a small island (wedged on a ledge, or the slope model is stricter
	// than the engine here), or the goal's island is the bigger one: do not trap it; the
	// steep-only snap (caller fallback) handles it as before.
	const int homeSize = (home < gi->size.size()) ? gi->size[home] : 0;
	const int goalSize = (goal < gi->size.size()) ? gi->size[goal] : 0;
	if ((homeSize < 256) || ((goal != 0) && (goalSize >= homeSize))) return false;
	why = (goal == 0) ? "steep" : "island";
	// nearest cell of the unit's island around the goal, ring by ring
	const int rmax = std::max(1, int(radius) / GR_CELL);
	for (int r = 1; r <= rmax; ++r) {
		float bestScore = std::numeric_limits<float>::max();
		AIFloat3 best;
		for (int dz = -r; dz <= r; ++dz) {
			for (int dx = -r; dx <= r; ++dx) {
				if ((std::abs(dx) != r) && (std::abs(dz) != r)) continue;
				if (at(gx + dx, gz + dz) != home) continue;
				AIFloat3 p((gx + dx) * GR_CELL + GR_CELL / 2, to.y, (gz + dz) * GR_CELL + GR_CELL / 2);
				if (!geom::is_in_map(p)) continue;
				const float score = p.SqDistance2D(to) + 0.0625f * p.SqDistance2D(from);
				if (score < bestScore) { bestScore = score; best = p; }
			}
		}
		if (bestScore < std::numeric_limits<float>::max()) {
			to = best;
			return true;
		}
	}
	// none near: walk the straight line from the goal back toward the unit
	const float dist = std::sqrt(from.SqDistance2D(to));
	const int steps = std::min(1024, int(dist / (GR_CELL / 2)) + 1);
	for (int k = 1; k <= steps; ++k) {
		const float t = float(k) / steps;
		const AIFloat3 p(to.x + (from.x - to.x) * t, to.y, to.z + (from.z - to.z) * t);
		const int px = int(p.x) / GR_CELL, pz = int(p.z) / GR_CELL;
		if (at(px, pz) == home) {
			to = AIFloat3(px * GR_CELL + GR_CELL / 2, to.y, pz * GR_CELL + GR_CELL / 2);
			return true;
		}
	}
	return false;
}

void CTerrainManager::MarkGroundGoalBad(CCircuitUnit* unit, const AIFloat3& to)
{
	if (unit == nullptr) return;
	const int mid = unit->GetCircuitDef()->GetMobileId();
	groundBadGoals[GrKey(3, mid, int(to.x) / 96, int(to.z) / 96)] = circuit->GetLastFrame() + FRAMES_PER_SEC * 60;
}

bool CTerrainManager::IsGroundGoalBad(CCircuitUnit* unit, const AIFloat3& to)
{
	if ((unit == nullptr) || groundBadGoals.empty()) return false;
	const int mid = unit->GetCircuitDef()->GetMobileId();
	auto it = groundBadGoals.find(GrKey(3, mid, int(to.x) / 96, int(to.z) / 96));
	return (it != groundBadGoals.end()) && (it->second >= circuit->GetLastFrame());
}

} // namespace circuit
