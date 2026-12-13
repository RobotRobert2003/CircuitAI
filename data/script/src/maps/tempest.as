#include "../define.as"
#include "../types/start_spot.as"
#include "../types/map_config.as"

namespace Tempest {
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
		StartSpot(AIFloat3(   554, 0,    601), AiRole::FRONT,  false), // P1  front
		StartSpot(AIFloat3(  4498, 0,    310), AiRole::AIR,    false), // P2  air
		StartSpot(AIFloat3(  5654, 0,    275), AiRole::TECH,   false), // P3  tech
		StartSpot(AIFloat3(  2906, 0,   2744), AiRole::FRONT,  false), // P4  front
		StartSpot(AIFloat3(  4177, 0,   2539), AiRole::SEA,    false), // P5  sea
		StartSpot(AIFloat3(  5733, 0,   2588), AiRole::SEA,    false), // P6  sea
		StartSpot(AIFloat3(  7195, 0,   3022), AiRole::FRONT,  false), // P7  front
		StartSpot(AIFloat3(  9605, 0,    414), AiRole::FRONT,  false), // P8  front
		// Team 2
		StartSpot(AIFloat3(   571, 0,   9830), AiRole::FRONT,  false), // P9  front
		StartSpot(AIFloat3(  2984, 0,   7194), AiRole::FRONT,  false), // P10 front
		StartSpot(AIFloat3(  4479, 0,   7637), AiRole::SEA,    false), // P11 sea
		StartSpot(AIFloat3(  6057, 0,   7676), AiRole::SEA,    false), // P12 sea
		StartSpot(AIFloat3(  4529, 0,   9988), AiRole::TECH,   false), // P13 tech
		StartSpot(AIFloat3(  5711, 0,   9875), AiRole::AIR,    false), // P14 air
		StartSpot(AIFloat3(  9626, 0,   9634), AiRole::FRONT,  false), // P15 front
		StartSpot(AIFloat3(  7227, 0,   7556), AiRole::FRONT,  false)  // P16 front
	};

	// Role-specific unit limit overlays: for HOVER_SEA, disallow vehicle labs
	dictionary getRoleUnitLimits() {
		dictionary roleUnitLimits; // roleKey -> (unitName -> cap)
		dictionary hoverSeaLimits;
		hoverSeaLimits.set("armvp", 0);
		hoverSeaLimits.set("corvp", 0);
		hoverSeaLimits.set("legvp", 0);
		roleUnitLimits.set("TACTICAL", @hoverSeaLimits);
		return roleUnitLimits;
	}

	// Base per-map unit limits
	dictionary getMapUnitLimits() {
		dictionary limits; // add per-map unit restrictions here if needed
		//limits.set("armthor", 0);
		return limits;
	}

	MapConfig config = MapConfig("Tempest", getMapUnitLimits(), spots, getFactoryWeights(), getRoleUnitLimits());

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

		// SUPPORT role
		dictionary frontTechHybridArm; frontTechHybridArm.set("armlab",4);
		dictionary frontTechHybridCor; frontTechHybridCor.set("corlab",4);
		dictionary frontTechHybridLeg; frontTechHybridLeg.set("leglab",4);

		dictionary frontTechHybridRole; frontTechHybridRole.set("armada", @frontTechHybridArm); frontTechHybridRole.set("cortex", @frontTechHybridCor); frontTechHybridRole.set("legion", @frontTechHybridLeg);

		root.set("SUPPORT", @frontTechHybridRole); // reuse

		return root;
	}

} 
