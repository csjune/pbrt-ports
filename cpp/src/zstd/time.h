#pragma once
#include <stdint.h>
#include <stddef.h>
typedef int64_t time_t;
typedef int64_t clock_t;
typedef int clockid_t;
#define CLOCK_REALTIME 0
#define CLOCK_MONOTONIC 1
struct timespec { time_t tv_sec; long tv_nsec; };
struct tm {
    int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst;
};
#ifdef __cplusplus
extern "C" {
#endif
time_t time(time_t *);
int nanosleep_cpp(const void *, void *);
static inline int nanosleep(const struct timespec *req, struct timespec *rem) {
    return nanosleep_cpp(req, rem);
}
#ifdef __cplusplus
}
#endif
