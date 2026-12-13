#include "../define.as"
#include "../types/start_spot.as"
#include "../types/map_config.as"

namespace RedRiverEstuary {
	// NOTE: This map file intentionally holds only static data (start spots & MapConfig).
	// Role determination and factory selection now occur in Main::AiMain using shared helpers.

	// landLocked heuristic (initial): none flagged yet on this map; future pass may mark
	// isolated peninsulas requiring hover/amph first. Pass false for all for now.
	// Start spots for Eight Horses map (converted from YAML, roles matched to AiRole enum)
	//
	// Start spots (2026-12-10): the exported spawn points of the map list (StartPos column, 2026-11-24
	// export) in P1-P16 order, each with its exported role, so the start pick sends every AI to the
	// map's own spawn point and the AI there plays that spawn's role (sea -> SEA, front -> FRONT,
	// air -> AIR, tech -> TECH). Coordinates are the export's x / y fed in as AIFloat3(x, 0, y).
	StartSpot@[] spots = {
		// Team 1
		StartSpot(AIFloat3(  2219, 0,    811), AiRole::FRONT,  false), // P1  front
		StartSpot(AIFloat3(  2169, 0,   2375), AiRole::FRONT,  false), // P2  front
		StartSpot(AIFloat3(  1996, 0,   4626), AiRole::FRONT,  false), // P3  front
		StartSpot(AIFloat3(   596, 0,   5131), AiRole::TECH,   false), // P4  tech
		StartSpot(AIFloat3(  1997, 0,   7208), AiRole::FRONT,  false), // P5  front
		StartSpot(AIFloat3(   342, 0,   7889), AiRole::AIR,    false), // P6  air
		StartSpot(AIFloat3(  1842, 0,   9119), AiRole::SEA,    false), // P7  sea
		StartSpot(AIFloat3(   403, 0,   9732), AiRole::SEA,    false), // P8  sea
		// Team 2
		StartSpot(AIFloat3(  7872, 0,    768), AiRole::FRONT,  false), // P9  front
		StartSpot(AIFloat3(  7909, 0,   2203), AiRole::FRONT,  false), // P10 front
		StartSpot(AIFloat3(  8253, 0,   4846), AiRole::FRONT,  false), // P11 front
		StartSpot(AIFloat3(  9518, 0,   4534), AiRole::TECH,   false), // P12 tech
		StartSpot(AIFloat3(  8048, 0,   7960), AiRole::FRONT,  false), // P13 front
		StartSpot(AIFloat3(  9846, 0,   7100), AiRole::AIR,    false), // P14 air
		StartSpot(AIFloat3(  8337, 0,   9211), AiRole::SEA,    false), // P15 sea
		StartSpot(AIFloat3(  9797, 0,   9730), AiRole::SEA,    false)  // P16 sea
	};

	// Base per-map unit limits
	dictionary getMapUnitLimits() {
		dictionary limits; // add per-map unit restrictions here if needed
		limits.set("armthor", 0);
		return limits;
	}

	MapConfig config = MapConfig("Red River Estuary", getMapUnitLimits(), spots, getFactoryWeights());

	// (Replaced getMaxUnits() with mapUnitLimits dictionary above)

	// Example factory weights per role (higher weight = more likely).
	// New v2 schema: role -> ( side -> (factory -> weight) )
	dictionary getFactoryWeights() {
		dictionary root; // role -> sideDict

		// FRONT role: side specific dictionaries
		dictionary frontArm; frontArm.set("armlab",2); frontArm.set("armvp",5);
		dictionary frontCor; frontCor.set("corlab",2); frontCor.set("corvp",5);
		dictionary frontLeg; frontLeg.set("leglab",2); frontLeg.set("legvp",5);
		dictionary frontRole; frontRole.set("armada", @frontArm); frontRole.set("cortex", @frontCor); frontRole.set("legion", @frontLeg);
		root.set("FRONT", @frontRole);

		// AIR role
		dictionary airArm; airArm.set("armap",3); 
		dictionary airCor; airCor.set("corap",3); 
		dictionary airLeg; airLeg.set("legap",3);

		dictionary airRole; airRole.set("armada", @airArm); airRole.set("cortex", @airCor); airRole.set("legion", @airLeg);
		root.set("AIR", @airRole);

		// SEA role
		dictionary seaArm; seaArm.set("armsy",4); 
		dictionary seaCor; seaCor.set("corsy",4); 
		dictionary seaLeg; seaLeg.set("legsy",4);

		dictionary seaRole; seaRole.set("armada", @seaArm); seaRole.set("cortex", @seaCor); seaRole.set("legion", @seaLeg);
		root.set("SEA", @seaRole);

		// HOVER_SEA role
		dictionary hoverSeaArm; hoverSeaArm.set("armfhp",4);  hoverSeaArm.set("armhp",4);  hoverSeaArm.set("armsy",4);
		dictionary hoverSeaCor; hoverSeaCor.set("corfhp",4);  hoverSeaCor.set("corhp",4);  hoverSeaCor.set("corsy",4);
		dictionary hoverSeaLeg; hoverSeaLeg.set("legfhp",4);  hoverSeaLeg.set("leghp",4);  hoverSeaLeg.set("legsy",4);

		dictionary hoverSeaRole; hoverSeaRole.set("armada", @hoverSeaArm); hoverSeaRole.set("cortex", @hoverSeaCor); hoverSeaRole.set("legion", @hoverSeaLeg);
		root.set("TACTICAL", @hoverSeaRole);

		// TECH role
		dictionary techArm; techArm.set("armlab",4);
		dictionary techCor; techCor.set("corlab",4);
		dictionary techLeg; techLeg.set("leglab",4);

		dictionary techRole; techRole.set("armada", @techArm); techRole.set("cortex", @techCor); techRole.set("legion", @techLeg);
		
		root.set("TECH", @techRole); 

		// SUPPORT roles
		dictionary frontTechHybridArm; frontTechHybridArm.set("armlab",4);
		dictionary frontTechHybridCor; frontTechHybridCor.set("corlab",4);
		dictionary frontTechHybridLeg; frontTechHybridLeg.set("leglab",4);

		dictionary frontTechHybridRole; frontTechHybridRole.set("armada", @frontTechHybridArm); frontTechHybridRole.set("cortex", @frontTechHybridCor); frontTechHybridRole.set("legion", @frontTechHybridLeg);

		root.set("SUPPORT", @frontTechHybridRole); // reuse

		return root;
	}

} 
