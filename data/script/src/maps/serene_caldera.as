#include "../define.as"
#include "../types/start_spot.as"
#include "../types/map_config.as"

namespace SereneCaldera {
	// NOTE: This map file intentionally holds only static data (start spots & MapConfig).
	// Role determination and factory selection now occur in Main::AiMain using shared helpers.

	// landLocked heuristic (initial): none flagged yet on this map; future pass may mark
	// isolated peninsulas requiring hover/amph first. Pass false for all for now.
	//
	// Start spots (2026-12-10): the exported spawn points of the map list (StartPos column, 2026-11-24
	// export) in P1-P16 order, each with its exported role, so the start pick sends every AI to the
	// map's own spawn point and the AI there plays that spawn's role (sea -> SEA, front -> FRONT,
	// air -> AIR, tech -> TECH). Coordinates are the export's x / y fed in as AIFloat3(x, 0, y).
    StartSpot@[] spots = {
		// Team 1
		StartSpot(AIFloat3(  2824, 0,   2838), AiRole::SEA,    false), // P1  sea
		StartSpot(AIFloat3(  4667, 0,   1404), AiRole::SEA,    false), // P2  sea
		StartSpot(AIFloat3(  6618, 0,   1093), AiRole::AIR,    false), // P3  air
		StartSpot(AIFloat3(  8802, 0,   1090), AiRole::TECH,   false), // P4  tech
		StartSpot(AIFloat3( 10934, 0,   1638), AiRole::SEA,    false), // P5  sea
		StartSpot(AIFloat3( 12814, 0,   2732), AiRole::SEA,    false), // P6  sea
		StartSpot(AIFloat3( 10163, 0,   3147), AiRole::SEA,    false), // P7  sea
		StartSpot(AIFloat3(  5563, 0,   2772), AiRole::SEA,    false), // P8  sea
		// Team 2
		StartSpot(AIFloat3(  2583, 0,  12527), AiRole::SEA,    false), // P9  sea
		StartSpot(AIFloat3(  4022, 0,  14079), AiRole::SEA,    false), // P10 sea
		StartSpot(AIFloat3(  6770, 0,  14399), AiRole::TECH,   false), // P11 tech
		StartSpot(AIFloat3(  9004, 0,  14492), AiRole::AIR,    false), // P12 air
		StartSpot(AIFloat3( 10934, 0,  13965), AiRole::SEA,    false), // P13 sea
		StartSpot(AIFloat3( 12591, 0,  12645), AiRole::SEA,    false), // P14 sea
		StartSpot(AIFloat3(  5466, 0,  12255), AiRole::SEA,    false), // P15 sea
		StartSpot(AIFloat3(  9879, 0,  12451), AiRole::SEA,    false)  // P16 sea
    };

	// Base per-map unit limits
	dictionary getMapUnitLimits() {
		dictionary limits; // add per-map unit restrictions here if needed
		limits.set("armvp", 0);
		limits.set("armavp", 0);
		limits.set("corvp", 0);
		limits.set("coravp", 0);
		limits.set("legvp", 0);
		limits.set("legavp", 0);
		limits.set("armlab", 0);
		limits.set("corlab", 0);
		limits.set("leglab", 0);
		return limits;
	}

	MapConfig config = MakeConfig();
	MapConfig MakeConfig() {
		MapConfig result("Serene Caldera", getMapUnitLimits(), spots, getFactoryWeights());
		// Owner 2026-12-17: the atoll mexes go to SEA, each to the SEA whose lane to its mirror is nearest;
		// AIR (P3, P12) builds them, spots on a start's own islet stay with that start.
		result.SeaLaneArchipelago = true;
		result.SeaLaneMirror = 0;  // straight across: P1-P9, P2-P10, P5-P13, P6-P14, P7-P16, P8-P15 (the starts also fit a rotation)
		result.SeaLaneAirKeep = 2000.0f;  // the two atolls beside each AIR stay AIR's
		return result;
	}

	// (Replaced getMaxUnits() with mapUnitLimits dictionary above)

	// Example factory weights per role (higher weight = more likely).
	// New v2 schema: role -> ( side -> (factory -> weight) )
	dictionary getFactoryWeights() {
		dictionary root; // role -> sideDict
		// AIR role
		dictionary airArm; airArm.set("armap",3); 
		dictionary airCor; airCor.set("corap",3); 
		dictionary airLeg; airLeg.set("legap",3);

		dictionary airRole; airRole.set("armada", @airArm); airRole.set("cortex", @airCor); airRole.set("legion", @airLeg);
		root.set("AIR", @airRole);

		// SEA role
		dictionary seaArm; seaArm.set("armsy",5); seaArm.set("armhp",1); 
		dictionary seaCor; seaCor.set("corsy",5); seaCor.set("corhp",1); 
		dictionary seaLeg; seaLeg.set("legsy",5); seaLeg.set("leghp",1);

		dictionary seaRole; seaRole.set("armada", @seaArm); seaRole.set("cortex", @seaCor); seaRole.set("legion", @seaLeg);
		root.set("SEA", @seaRole);

		// TECH role (P4, P11): every start is on water and the bot labs are limited to 0 above,
		// so TECH opens with a shipyard like SEA.
		dictionary techArm; techArm.set("armsy",4);
		dictionary techCor; techCor.set("corsy",4);
		dictionary techLeg; techLeg.set("legsy",4);

		dictionary techRole; techRole.set("armada", @techArm); techRole.set("cortex", @techCor); techRole.set("legion", @techLeg);
		
		root.set("TECH", @techRole); 

		return root;
	}

} 
