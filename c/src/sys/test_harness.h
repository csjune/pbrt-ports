// c/src/sys/test_harness.h — Lightweight Zero-CRT C23 unit test harness.
#pragma once

#include "io_fmt.h"
#include "math.h"
#include "mem.h"
#include "syscall.h"
#include "types.h"

static i32 g_test_passed = 0;
static i32 g_test_failed = 0;
static bool g_cur_failed = false;

static inline void test_ensure_tmp_dir(void) {
    (void)sys_mkdir("build");
    (void)sys_mkdir("build/test_tmp");
}

static inline const char *test_tmp_path(char *buf, usize cap, const char *name) {
    test_ensure_tmp_dir();
    c_snprintf(buf, cap, "build/test_tmp/%s", name);
    return buf;
}

static inline const char *test_scenes_dir(void) {
    const char *dir = sys_getenv("PBRT_SCENES_DIR");
    return (dir && dir[0]) ? dir : nullptr;
}

static inline bool test_scene_path(char *buf, usize cap, const char *rel) {
    const char *dir = test_scenes_dir();
    if (!dir || !buf || cap == 0 || !rel || !rel[0]) {
        if (buf && cap > 0)
            buf[0] = '\0';
        return false;
    }
    usize dlen = strlen(dir);
    usize rlen = strlen(rel);
    bool need_slash = (dir[dlen - 1] != '/');
    usize total = dlen + (need_slash ? 1u : 0u) + rlen;
    if (total + 1u > cap) {
        buf[0] = '\0';
        return false;
    }
    memcpy(buf, dir, dlen);
    usize pos = dlen;
    if (need_slash)
        buf[pos++] = '/';
    memcpy(buf + pos, rel, rlen);
    buf[pos + rlen] = '\0';
    return true;
}

/* Optional scene inputs must be visible in the log even when a test
 * also has synthetic cases or other assets that can still run. */
static inline bool test_scene_asset(char *buf, usize cap, const char *rel) {
    if (test_scene_path(buf, cap, rel)) {
        if (sys_file_exists(buf))
            return true;
    } else if (test_scenes_dir()) {
        c_eprintf("    FAIL asset path too long: %s\n", rel);
        g_cur_failed = true;
        return false;
    }
    c_printf("    [SKIP] missing %s\n", rel);
    return false;
}

#define TEST_RUN(name)                                             \
    do {                                                           \
        g_cur_failed = false;                                      \
        test_##name();                                             \
        if (!g_cur_failed) {                                       \
            ++g_test_passed;                                       \
            c_printf("  [PASS] %s\n", #name);                      \
        } else {                                                   \
            ++g_test_failed;                                       \
            c_printf("  [FAIL] %s\n", #name);                      \
        }                                                          \
    } while (0)

#define EXPECT_TRUE(cond)                                                            \
    do {                                                                             \
        if (!(cond)) {                                                               \
            c_eprintf("    FAIL %s:%d: expected true: %s\n", __FILE__, __LINE__, #cond); \
            g_cur_failed = true;                                                     \
        }                                                                            \
    } while (0)

#define EXPECT_EQ_I64(a, b)                                                                  \
    do {                                                                                     \
        i64 _va = (i64)(a), _vb = (i64)(b);                                                  \
        if (_va != _vb) {                                                                    \
            c_eprintf("    FAIL %s:%d: %s (%lld) != %s (%lld)\n",                            \
                      __FILE__, __LINE__, #a, (long long)_va, #b, (long long)_vb);           \
            g_cur_failed = true;                                                             \
        }                                                                                    \
    } while (0)

#define EXPECT_NEAR_F32(a, b, tol)                                                           \
    do {                                                                                     \
        f32 _va = (a), _vb = (b), _vt = (tol);                                               \
        if (c_isnanf(_va) || c_isnanf(_vb) || c_fabsf(_va - _vb) > _vt) {                    \
            c_eprintf("    FAIL %s:%d: %s (%g) != %s (%g) tol=%g\n",                         \
                      __FILE__, __LINE__, #a, (f64)_va, #b, (f64)_vb, (f64)_vt);             \
            g_cur_failed = true;                                                             \
        }                                                                                    \
    } while (0)

#define EXPECT_NEAR_F64(a, b, tol)                                                           \
    do {                                                                                     \
        f64 _va = (a), _vb = (b), _vt = (tol);                                               \
        if (c_isnan(_va) || c_isnan(_vb) || c_fabs(_va - _vb) > _vt) {                       \
            c_eprintf("    FAIL %s:%d: %s (%g) != %s (%g) tol=%g\n",                         \
                      __FILE__, __LINE__, #a, _va, #b, _vb, _vt);                            \
            g_cur_failed = true;                                                             \
        }                                                                                    \
    } while (0)
