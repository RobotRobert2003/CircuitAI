/*
 * LogLevel.h
 *
 * Level gate for the DLL's LOG() lines, the native half of the AI's infolog output.
 *
 * Every LOG() format string gets a level from its leading tag (longest matching
 * prefix in the table below; anything not listed is level 1). A line prints only
 * when its level <= Current(). Current() defaults to 1 and can be set per game with
 * "log_level" at the top of the AI's config JSON (2 turns the verbose traces back on,
 * 0 keeps only the lines with an explicit level 0 here).
 *
 * Level 2 holds the per-unit / per-placement traces that repeat thousands of times a
 * game (layout reservations, nano swaps, ranged march halts, mex territory, shot reach,
 * ghost cleanup ...). Problem signals inside those families
 * (aborts, watchdogs, failed moves, dead slots, lost commanders) are listed back at 1.
 * The filter runs before string formatting, so a gated line costs a prefix scan only.
 *
 * Script lines (":::AI LOG", LogUtil in the AngelScript) have their own table in
 * data/script/src/helpers/common/generic_helpers.as.
 */

#ifndef SRC_CIRCUIT_UTIL_LOGLEVEL_H_
#define SRC_CIRCUIT_UTIL_LOGLEVEL_H_

#include <cstring>
#include <string>

namespace circuit {
namespace loglevel {

constexpr int DEFAULT_LEVEL = 1;

inline int& Current()
{
	static int level = DEFAULT_LEVEL;
	return level;
}

struct SRule {
	const char* prefix;
	int level;
};

// Longest matching prefix wins.
inline constexpr SRule RULES[] = {
	// Construction layout and builder traces
	{"RESERVE: ", 2},
	{"RESERVE: aborting", 1},
	{"RESERVE: no atomic", 1},
	{"RESERVE: pinned", 1},
	{"RESERVE: required", 1},
	{"RESERVE: slot ", 1},
	{"RESERVE: layout", 1},
	{"RESERVE: refused: layout", 1},
	{"RESERVE: replacement", 1},
	{"EXP: ", 2},
	{"EXP: move failed", 1},
	{"EXP: watchdog", 1},
	{"EXP: idle", 1},
	{"[MexTerritory]", 2},
	// Fighters, artillery, reach
	{"RANGED: ", 2},
	{"RANGED: lost commander", 1},
	{"RANGED: march push", 1},
	{"RANGED: outrange assault", 1},
	{"RANGEDTIME: ", 2},
	{"SHOTREACH: ", 2},
	{"ENEMY: ghost ", 2},
};

inline int Of(const char* fmt)
{
	if (fmt == nullptr) {
		return DEFAULT_LEVEL;
	}
	int level = DEFAULT_LEVEL;
	size_t bestLen = 0;
	for (const SRule& r : RULES) {
		if (r.prefix[0] != fmt[0]) {
			continue;
		}
		const size_t len = std::strlen(r.prefix);
		if ((len > bestLen) && (std::strncmp(fmt, r.prefix, len) == 0)) {
			bestLen = len;
			level = r.level;
		}
	}
	return level;
}

inline bool Pass(const char* fmt) { return Of(fmt) <= Current(); }
inline bool Pass(const std::string& fmt) { return Of(fmt.c_str()) <= Current(); }

} // namespace loglevel
} // namespace circuit

#endif // SRC_CIRCUIT_UTIL_LOGLEVEL_H_
