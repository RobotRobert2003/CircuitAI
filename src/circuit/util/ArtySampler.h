/*
 * ArtySampler.h
 *
 * Owner 2026-12-19 (artyfield): "Do custom CPU and hooks on a BAR client to measure costly CPU lookups or
 * calculations. Act like a cpu profiler on this new client."
 *
 * A sampling CPU profiler inside the AI library, off unless CIRCUIT_ARTY_SAMPLE=<output file> is set (Windows).
 * A helper thread wakes about once a millisecond, suspends the engine thread that runs the AIs, reads where it is
 * (its instruction pointer, then up to three return addresses inside this library, found with the system unwinder),
 * resumes it and counts the sample. Every sample is tagged with the game's ten-minute era and the innermost active
 * artyprof scope (unit/enemy/ArtyField.h), so "what runs inside the artillery mode" and "what else is hot in the
 * AI" both come out of one run, with no code instrumented beyond the scopes that already exist.
 *
 * Output (first written 5 s after the start, then rewritten about once a minute, cumulative): one header line with the library's load address and the
 * totals (all samples, in the library, in the engine called from the library, elsewhere), then one line per
 * distinct (era, site, leaf-in-library, address 0..2) with its count and the CPU cycles the engine thread ran
 * since the previous sample (so the profile can be weighted by CPU time instead of wall time). Addresses are offsets from the library's
 * load address; tools/playtest/arty_samples.py turns them into functions and source lines with addr2line on the
 * unstripped library.
 *
 * Cost when on: one suspend/resume of the engine thread per sample (a few microseconds), nothing on the engine
 * thread itself. Cost when off: none. Nothing is allocated or locked while the engine thread is suspended.
 */

#ifndef SRC_CIRCUIT_UTIL_ARTYSAMPLER_H_
#define SRC_CIRCUIT_UTIL_ARTYSAMPLER_H_

#include <cstdint>

namespace circuit {
namespace artyprof {

// The engine thread's innermost active profiler scope (a Site, or Site + SITE_COUNT for the old implementation in
// verify mode), -1 none; and the game minute. Written by the engine thread, read by the sampler.
extern volatile int samplerSite;
extern volatile int samplerMinute;

// Starts the sampler for the calling (engine) thread when CIRCUIT_ARTY_SAMPLE names a file; only the first call does
// anything. Returns 1 when it started the sampler, 0 otherwise (off, already started, or it could not start).
// CCircuitAI::Update calls it, so the sampled thread is the one that runs the AIs' frame updates.
int SamplerStart();
// The output file, empty when off.
const char* SamplerPath();

// CPU cycles the calling thread has actually run (QueryThreadCycleTime): time pre-empted or blocked (a log line
// waiting on the console, a low-priority thread waiting for a core) is not in it, unlike the wall clock. 0 off Windows.
// Headless tests run at low priority on a busy machine, where wall time per call is mostly waiting; CPU time is the
// cost that carries over to a real game.
uint64_t ThreadCycles();
// Cycles per millisecond of that counter, measured against the wall clock since the first call; 0 until 100 ms passed.
double CyclesPerMs();

// Exact cost of AI log lines (owner 2026-12-20, follow-up "cut the CPU cost of AI log lines"). Every line the AI hands
// to the engine is timed with the thread cycle counter and the wall clock (two cheap reads each, far below the cost of
// one line) and added to process-wide totals. CCircuitAI::Update prints them as one "[LogCost]" line every ten game
// minutes (every minute while CIRCUIT_ARTY_PROFILE=1), so the cost can be read from any game's infolog, a live one
// included. Found with it: spring-headless copies each line to its hidden console at about 4 ms of CPU; the live
// client has no console.
struct SLogCost {
	uint64_t lines = 0;
	uint64_t cycles = 0;  // thread CPU cycles inside the engine's log call
	uint64_t ns = 0;      // wall time inside it
	uint64_t maxNs = 0;   // slowest single line (wall)
};
void LogCostAdd(uint64_t cycles, uint64_t ns);
// True once per new bucket number (process-wide, the first AI to ask gets it): fills out with the totals since the
// previous take and clears them.
bool LogCostTake(int bucket, SLogCost& out);

}  // namespace artyprof
}  // namespace circuit

#endif  // SRC_CIRCUIT_UTIL_ARTYSAMPLER_H_
