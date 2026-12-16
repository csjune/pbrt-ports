// c/src/sys/test_harness.h — Lightweight Zero-CRT C23 unit test harness.
#pragma once

#include "io_fmt.h"
#include "math.h"
#include "types.h"

static i32 g_test_passed = 0;
static i32 g_test_failed = 0;
static bool g_cur_failed = false;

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
