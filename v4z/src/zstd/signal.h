#pragma once
typedef int sig_atomic_t;
#define SIGINT 2
#define SIGTERM 15
#define SIGSEGV 11
#define SIGABRT 6
#define SIG_DFL ((void (*)(int))0)
#define SIG_IGN ((void (*)(int))1)
#ifdef __cplusplus
extern "C" {
#endif
static inline void (*signal(int, void (*)(int)))(int) { return SIG_DFL; }
#ifdef __cplusplus
}
#endif
