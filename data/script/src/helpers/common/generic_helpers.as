#include "../../define.as"
#include "../../global.as"
#include "../../types/ai_role.as"
#include "../../types/start_spot.as" // for StartSpot & AIFloat3

namespace GenericHelpers {
    void RecordStart(const AIFloat3& in pos, AiRole role) {
        if (!Global::Map::HasStart) {
            Global::Map::StartPos = pos;
            Global::Map::StartRole = role;
            Global::Map::HasStart = true;
            LogUtil("Captured start position (" + pos.x + "," + pos.z + ") role=" + role, 1);
        }
    }

    // Level-1 lines that repeat thousands of times a game (per-unit or per-tick status traces).
    // They print only at LOG_LEVEL 2: each infolog line also costs LuaUI chat memory, and
    // BAR reads the whole infolog into Lua at game start. Keep errors, stuck states and
    // one-off decisions out of this list.
    const array<string> VERBOSE_PREFIXES = {
        "[AIR][Bay]", "[AIR][Rule]", "[AIR][NanoGate]", "[AIR][BaseResponse]", "[AIR][Produce]",
        "[FrontLayout] support", "[FrontLayout] fill", "[FrontConstructors] assigned",
        "[RezRep] stat", "[RezRep] trigger", "[MexUpT2] status",
        "[CommanderEnergy] transfer dispatched", "[CommanderEnergy] sent=", "[Rule] ", "[SpamJoin]", "[ScoutRaid] route",
        "[IdleReclaim] site", "[FrontRadar] ghosts", "[FrontRadar] census", "[FrontRadar] forward why",
        "[GameDetails:ModOptions]", "Registered MapConfig", "getMapConfig() mapConfigs[i]:",
        "[SEA][SubTarget]", "[SEA][LaneOpponent]", "[SEA][Squad] team=",
        "[SEA][SquadStage]", "[SEA][Wave6]", "[SEA][State]", "[SEA][StateIdle]",
        "[SEA][PacketWave]", "[SEA][Packet] forward-rally", "[SEA][Packet] gathering"
    };

    int EffectiveLevel(const string &in message, int level) {
        if (level != 1 || LOG_LEVEL >= 2 || message.isEmpty()) {
            return level;
        }
        const uint8 first = message[0];
        for (uint i = 0; i < VERBOSE_PREFIXES.length(); ++i) {
            const string p = VERBOSE_PREFIXES[i];
            if (p[0] == first && message.length() >= p.length() && message.substr(0, p.length()) == p) {
                return 2;
            }
        }
        return level;
    }

    void LogUtil(string message, int level) {
        if (LOG_LEVEL >= EffectiveLevel(message, level)) {
            AiLog(":::AI LOG:S:" + ai.skirmishAIId + ":T:" + ai.teamId + ":F:" + ai.frame + ":L:" + ":" + message);
        } 
    }

    void LogUtil(string message, AiRole aiRole, int level) {
        if (LOG_LEVEL >= EffectiveLevel(message, level)) {
            AiLog(":::AI LOG:S:" + ai.skirmishAIId + ":T:" + ai.teamId + ":F:" + ai.frame + ":L:" + ":R:" + aiRole + ":" + message);
        } 
    }


  
}