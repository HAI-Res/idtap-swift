// debug_alloc.cpp — a malloc counter for the real-time-safety test.
//
// The render callback must not allocate. Asserting that needs a hook underneath the whole
// process, not inside the engine, or a std::vector growing somewhere unexpected would go
// unnoticed. On Apple platforms libmalloc exports `malloc_logger`, the function pointer the
// leaks tooling installs; setting it makes every allocation and free on every thread call us.
// The hook only bumps a counter and only for the thread that asked to watch, so it cannot
// itself allocate and cannot be confused by background work.
//
// This is debug scaffolding: no allocation happens while nothing is watching, and the pointer
// is restored on `end`. It is in the shipping target rather than the test target only because
// SwiftPM test targets cannot contain C++.

#include "idtap_dsp.h"

#include <atomic>

#if defined(__APPLE__)
#include <pthread.h>
#include <stdint.h>

extern "C" {
typedef void (malloc_logger_t)(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3,
                               uintptr_t result, uint32_t num_hot_frames_to_skip);
extern malloc_logger_t* malloc_logger;
}

namespace {
malloc_logger_t* g_previousLogger = nullptr;
std::atomic<int64_t> g_count{0};
std::atomic<bool> g_watching{false};
pthread_t g_thread{};

void countingLogger(uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t) {
    if (g_watching.load(std::memory_order_relaxed) && pthread_equal(pthread_self(), g_thread))
        g_count.fetch_add(1, std::memory_order_relaxed);
}
} // namespace

extern "C" void idtap_debug_alloc_watch_begin(void) {
    g_thread = pthread_self();
    g_count.store(0, std::memory_order_relaxed);
    g_previousLogger = malloc_logger;
    malloc_logger = countingLogger;
    g_watching.store(true, std::memory_order_relaxed);
}

extern "C" int64_t idtap_debug_alloc_watch_end(void) {
    g_watching.store(false, std::memory_order_relaxed);
    malloc_logger = g_previousLogger;
    return g_count.load(std::memory_order_relaxed);
}

#else

extern "C" void idtap_debug_alloc_watch_begin(void) {}
extern "C" int64_t idtap_debug_alloc_watch_end(void) { return -1; }

#endif

// Renders `blocks` blocks inside a C loop and returns how many allocations the engine made.
//
// The loop has to be here rather than in the test: a Swift `for` in a debug build allocates a
// couple of times per iteration all by itself, which would swamp the measurement. Installing
// the hook costs a constant couple of events too, so an empty watch is run first and subtracted.
extern "C" int64_t idtap_debug_render_blocks(idtap_engine* e, float* left, float* right,
                                             int32_t frames, int32_t blocks) {
    idtap_debug_alloc_watch_begin();
    const int64_t floorCount = idtap_debug_alloc_watch_end();
    idtap_debug_alloc_watch_begin();
    for (int32_t i = 0; i < blocks; ++i) idtap_engine_render(e, left, right, frames);
    return idtap_debug_alloc_watch_end() - floorCount;
}
