// Debug/showcase only: shifts the process's WALL clock so records made by the real app
// carry a chosen date (scripts/seed_showcase.sh, scripts/capture_showcase.sh). Loaded with
// DYLD_INSERT_LIBRARIES into the Debug build (hardened runtime off); never shipped.
// SHOWCASE_NOW=2026-06-02T10:20:00-07:00 makes "now" that instant at process start;
// time then runs at normal speed. Monotonic clocks are untouched, so stream timing,
// gap detection and latency measurements are real.
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include <stdint.h>

static int64_t offset_ns = 0;

static int64_t real_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);   // not interposed inside this image
    return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

__attribute__((constructor)) static void init(void) {
    const char *s = getenv("SHOWCASE_NOW");
    if (!s) return;
    struct tm tm; memset(&tm, 0, sizeof tm);
    const char *rest = strptime(s, "%Y-%m-%dT%H:%M:%S", &tm);
    if (!rest) return;
    int sign = 0, hh = 0, mm = 0;
    if (rest[0] == '+' || rest[0] == '-') { sign = rest[0] == '-' ? -1 : 1; hh = atoi(rest + 1); mm = atoi(rest + 4); }
    time_t target = timegm(&tm) - sign * (hh * 3600 + mm * 60);
    offset_ns = (int64_t)target * 1000000000LL - real_ns();
}

static int my_gettimeofday(struct timeval *tv, void *tz) {
    int r = gettimeofday(tv, tz);
    if (r == 0 && tv) {
        int64_t us = (int64_t)tv->tv_sec * 1000000LL + tv->tv_usec + offset_ns / 1000;
        tv->tv_sec = us / 1000000; tv->tv_usec = us % 1000000;
    }
    return r;
}
static int my_clock_gettime(clockid_t id, struct timespec *ts) {
    int r = clock_gettime(id, ts);
    if (r == 0 && ts && id == CLOCK_REALTIME) {
        int64_t ns = (int64_t)ts->tv_sec * 1000000000LL + ts->tv_nsec + offset_ns;
        ts->tv_sec = ns / 1000000000LL; ts->tv_nsec = ns % 1000000000LL;
    }
    return r;
}
static uint64_t my_clock_gettime_nsec_np(clockid_t id) {
    uint64_t v = clock_gettime_nsec_np(id);
    return id == CLOCK_REALTIME ? (uint64_t)((int64_t)v + offset_ns) : v;
}
static time_t my_time(time_t *t) {
    time_t v = time(NULL) + (time_t)(offset_ns / 1000000000LL);
    if (t) *t = v;
    return v;
}

#define INTERPOSE(r, o) __attribute__((used)) static struct { const void *a, *b; } \
    _i_##o __attribute__((section("__DATA,__interpose"))) = { (const void *)(r), (const void *)(o) };
INTERPOSE(my_gettimeofday, gettimeofday)
INTERPOSE(my_clock_gettime, clock_gettime)
INTERPOSE(my_clock_gettime_nsec_np, clock_gettime_nsec_np)
INTERPOSE(my_time, time)
