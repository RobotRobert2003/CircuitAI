/*
 * ArtySampler.cpp
 *
 * See ArtySampler.h (owner 2026-12-19, artyfield).
 */

#include "util/ArtySampler.h"

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <string>
#include <tuple>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <x86intrin.h>
#endif

namespace circuit {
namespace artyprof {

volatile int samplerSite = -1;
volatile int samplerMinute = 0;

#if defined(_WIN32) && defined(_WIN64)

namespace {

constexpr int FRAMES = 3;  // addresses inside this library kept per sample: the leaf (or its first caller here) and two more

struct SRaw {
	int site = -1;
	int minute = 0;
	int n = 0;            // library addresses found
	bool leafIn = false;  // the instruction pointer itself was inside the library
	bool valid = false;
	DWORD64 pc[FRAMES] = {0, 0, 0};
};

HANDLE target = nullptr;
DWORD64 modBase = 0, modEnd = 0;
std::string outPath;

inline bool InLib(DWORD64 pc) { return (pc >= modBase) && (pc < modEnd); }

// Runs while the engine thread is suspended: no allocation, no locks of ours.
void Capture(SRaw& r)
{
	CONTEXT ctx;
	ctx.ContextFlags = CONTEXT_CONTROL | CONTEXT_INTEGER;
	if (!GetThreadContext(target, &ctx)) return;
	r.valid = true;
	r.site = samplerSite;
	r.minute = samplerMinute;
	DWORD64 pc = ctx.Rip;
	r.leafIn = InLib(pc);
	for (int depth = 0; (depth < 64) && (r.n < FRAMES); ++depth) {
		if (InLib(pc)) r.pc[r.n++] = pc;
		DWORD64 imageBase = 0;
		PRUNTIME_FUNCTION fn = RtlLookupFunctionEntry(pc, &imageBase, nullptr);
		if (fn == nullptr) {
			// No unwind data. A true leaf function keeps its return address at [rsp]; anything deeper (generated
			// code) cannot be walked safely, so the walk ends there.
			if (depth != 0) break;
			ctx.Rip = *reinterpret_cast<const DWORD64*>(ctx.Rsp);
			ctx.Rsp += 8;
		} else {
			void* handlerData = nullptr;
			DWORD64 establisher = 0;
			RtlVirtualUnwind(UNW_FLAG_NHANDLER, imageBase, pc, fn, &ctx, &handlerData, &establisher, nullptr);
		}
		pc = ctx.Rip;
		if (pc == 0) break;
	}
}

using Key = std::tuple<int, int, int, uint32_t, uint32_t, uint32_t>;  // era, site, leafIn, offsets 0..2

struct SCount {
	uint64_t n = 0, cyc = 0;  // samples; CPU cycles the engine thread ran in the intervals that ended in them
};

struct STotals {
	uint64_t all = 0, inLib = 0, viaLib = 0, elsewhere = 0, failed = 0;
	uint64_t cycAll = 0, cycInLib = 0, cycViaLib = 0, cycElsewhere = 0;
};

void Write(const std::map<Key, SCount>& counts, const std::map<int, STotals>& eras, double wallMs)
{
	const std::string tmp = outPath + ".tmp";
	FILE* f = std::fopen(tmp.c_str(), "w");
	if (f == nullptr) return;
	std::fprintf(f, "# artysampler base=0x%llx size=0x%llx wallMs=%.0f cycPerMs=%.0f\n", (unsigned long long)modBase,
			(unsigned long long)(modEnd - modBase), wallMs, CyclesPerMs());
	for (const auto& kv : eras) {
		const STotals& t = kv.second;
		std::fprintf(f, "# era=%d all=%llu inLib=%llu viaLib=%llu elsewhere=%llu failed=%llu cycAll=%llu cycInLib=%llu cycViaLib=%llu cycElsewhere=%llu\n", kv.first,
				(unsigned long long)t.all, (unsigned long long)t.inLib, (unsigned long long)t.viaLib,
				(unsigned long long)t.elsewhere, (unsigned long long)t.failed, (unsigned long long)t.cycAll,
				(unsigned long long)t.cycInLib, (unsigned long long)t.cycViaLib, (unsigned long long)t.cycElsewhere);
	}
	for (const auto& kv : counts) {
		std::fprintf(f, "%d %d %d %x %x %x %llu %llu\n", std::get<0>(kv.first), std::get<1>(kv.first), std::get<2>(kv.first),
				std::get<3>(kv.first), std::get<4>(kv.first), std::get<5>(kv.first), (unsigned long long)kv.second.n,
				(unsigned long long)kv.second.cyc);
	}
	std::fclose(f);
	MoveFileExA(tmp.c_str(), outPath.c_str(), MOVEFILE_REPLACE_EXISTING);
}

DWORD WINAPI SamplerMain(LPVOID)
{
	std::map<Key, SCount> counts;
	std::map<int, STotals> eras;
	ULONG64 lastCyc = 0;
	QueryThreadCycleTime(target, &lastCyc);
	// 1 ms waits need the high-resolution timer (Windows 10 1803+); Sleep(1) otherwise (up to 15.6 ms)
	HANDLE timer = CreateWaitableTimerExW(nullptr, nullptr, 0x00000002 /* CREATE_WAITABLE_TIMER_HIGH_RESOLUTION */, TIMER_ALL_ACCESS);
	const ULONGLONG t0 = GetTickCount64();
	ULONGLONG lastWrite = t0 - 55000;  // first file after 5 s (shows that it runs), then once a minute
	for (;;) {
		if (timer != nullptr) {
			LARGE_INTEGER due;
			due.QuadPart = -10000LL;  // 1 ms, in 100 ns units
			if (!SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE) || (WaitForSingleObject(timer, 100) == WAIT_FAILED)) {
				CloseHandle(timer);
				timer = nullptr;
			}
		} else {
			Sleep(1);
		}
		SRaw r;
		if (SuspendThread(target) == DWORD(-1)) break;  // the engine thread is gone
		Capture(r);
		// CPU the engine thread used since the previous sample; charged to where this sample found it. A sample that
		// finds the thread blocked or pre-empted adds (almost) nothing, so waiting does not count as cost.
		ULONG64 nowCyc = lastCyc;
		QueryThreadCycleTime(target, &nowCyc);
		ResumeThread(target);
		const uint64_t cyc = (nowCyc > lastCyc) ? uint64_t(nowCyc - lastCyc) : 0;
		lastCyc = nowCyc;

		const int era = r.minute / 10;
		STotals& t = eras[era];
		++t.all;
		t.cycAll += cyc;
		if (!r.valid) {
			++t.failed;
		} else if (r.n == 0) {
			++t.elsewhere;
			t.cycElsewhere += cyc;
		} else {
			if (r.leafIn) { ++t.inLib; t.cycInLib += cyc; } else { ++t.viaLib; t.cycViaLib += cyc; }
			SCount& c = counts[Key(era, r.site, r.leafIn ? 1 : 0, uint32_t(r.pc[0] - modBase),
					(r.n > 1) ? uint32_t(r.pc[1] - modBase) : 0u, (r.n > 2) ? uint32_t(r.pc[2] - modBase) : 0u)];
			++c.n;
			c.cyc += cyc;
		}
		const ULONGLONG now = GetTickCount64();
		if (now - lastWrite >= 60000) {
			lastWrite = now;
			Write(counts, eras, double(now - t0));
		}
	}
	Write(counts, eras, double(GetTickCount64() - t0));
	return 0;
}

}  // namespace

const char* SamplerPath() { return outPath.c_str(); }

uint64_t ThreadCycles()
{
	ULONG64 c = 0;
	return QueryThreadCycleTime(GetCurrentThread(), &c) ? uint64_t(c) : 0;
}

double CyclesPerMs()
{
	// thread cycle time counts the processor's time stamp counter while the thread runs
	static LARGE_INTEGER freq, q0;
	static uint64_t tsc0 = 0;
	static bool started = false;
	if (!started) {
		QueryPerformanceFrequency(&freq);
		QueryPerformanceCounter(&q0);
		tsc0 = __rdtsc();
		started = true;
		return 0.0;
	}
	LARGE_INTEGER q;
	QueryPerformanceCounter(&q);
	const double ms = double(q.QuadPart - q0.QuadPart) * 1000.0 / double(freq.QuadPart);
	return (ms >= 100.0) ? double(__rdtsc() - tsc0) / ms : 0.0;
}

int SamplerStart()
{
	static bool tried = false;
	if (tried) return 0;
	tried = true;
	const char* path = std::getenv("CIRCUIT_ARTY_SAMPLE");
	if ((path == nullptr) || (path[0] == '\0')) return 0;
	outPath = path;
	CyclesPerMs();  // start the calibration on the engine thread, before the sampler thread reads it
	// this library's address range: the module holding this function. PIN keeps the library loaded until the process
	// exits: the engine unloads it after the last AI is destroyed, and the sampler thread would then run unloaded code
	// (seen 2026-12-19: access violation in "SkirmishAI.dll_unloaded" at the end of a sampled game).
	HMODULE self = nullptr;
	if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
			reinterpret_cast<LPCSTR>(&SamplerStart), &self) || (self == nullptr)) return 0;
	const auto* dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(self);
	const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(reinterpret_cast<const char*>(self) + dos->e_lfanew);
	modBase = reinterpret_cast<DWORD64>(self);
	modEnd = modBase + nt->OptionalHeader.SizeOfImage;
	if (!DuplicateHandle(GetCurrentProcess(), GetCurrentThread(), GetCurrentProcess(), &target,
			THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT | THREAD_QUERY_INFORMATION, FALSE, 0)) return 0;
	HANDLE th = CreateThread(nullptr, 0, &SamplerMain, nullptr, 0, nullptr);
	if (th == nullptr) return 0;
	SetThreadPriority(th, THREAD_PRIORITY_HIGHEST);
	CloseHandle(th);
	return 1;
}

#else

const char* SamplerPath() { return ""; }
int SamplerStart() { return 0; }
uint64_t ThreadCycles() { return 0; }
double CyclesPerMs() { return 0.0; }

#endif

namespace {
std::atomic<uint64_t> logLines{0}, logCycles{0}, logNs{0}, logMaxNs{0};
std::atomic<int> logBucket{0};
}  // namespace

void LogCostAdd(uint64_t cycles, uint64_t ns)
{
	// relaxed atomics: lines can come from worker threads too; the slowest-line value may lose a race, which is fine
	logLines.fetch_add(1, std::memory_order_relaxed);
	logCycles.fetch_add(cycles, std::memory_order_relaxed);
	logNs.fetch_add(ns, std::memory_order_relaxed);
	if (ns > logMaxNs.load(std::memory_order_relaxed)) logMaxNs.store(ns, std::memory_order_relaxed);
}

bool LogCostTake(int bucket, SLogCost& out)
{
	int last = logBucket.load(std::memory_order_relaxed);
	if ((bucket <= last) || !logBucket.compare_exchange_strong(last, bucket)) return false;
	out.lines = logLines.exchange(0);
	out.cycles = logCycles.exchange(0);
	out.ns = logNs.exchange(0);
	out.maxNs = logMaxNs.exchange(0);
	return true;
}

}  // namespace artyprof
}  // namespace circuit
