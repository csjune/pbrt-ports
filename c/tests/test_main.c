// c/tests/test_main.c — Phase 0 freestanding Zero-CRT C23 unit tests.
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"
#include "sys/thread.h"
#include "sys/types.h"

static void test_sys_types_and_half(void) {
    EXPECT_EQ_I64(sizeof(SysStat), 144);
    EXPECT_EQ_I64(f32_to_u32(1.0f), 0x3F800000u);
    EXPECT_NEAR_F32(u32_to_f32(0x40490FDBu), PBRT_PI, 1e-6f);

    // Half-float roundtrip across normal, zero, subnormal, negative, Inf
    f32 vals[] = {0.0f, -0.0f, 1.0f, -2.5f, 65504.0f, 0.00006103515625f, 0.000000059604645f};
    for (usize i = 0; i < ARRAY_LEN(vals); ++i) {
        u16 h = f32_to_half(vals[i]);
        f32 back = half_to_f32(h);
        EXPECT_NEAR_F32(back, vals[i], 1e-6f + 1e-3f * c_fabsf(vals[i]));
    }
    EXPECT_TRUE(c_isinff(half_to_f32(f32_to_half(1e10f))));
}

static void test_sys_mem_and_arena(void) {
    // Slab allocations + realloc + free
    u8 *p = (u8 *)sys_alloc(100);
    EXPECT_TRUE(p != nullptr);
    memset(p, 0xAB, 100);
    p = (u8 *)sys_realloc(p, 40000); // promote slab -> mmap
    EXPECT_TRUE(p != nullptr);
    for (int i = 0; i < 100; ++i)
        EXPECT_EQ_I64(p[i], 0xAB);
    p = (u8 *)sys_realloc(p, 200000); // mremap grow
    EXPECT_TRUE(p != nullptr);
    EXPECT_EQ_I64(p[99], 0xAB);
    sys_free(p);

    // 64-byte aligned allocation
    void *ap = sys_alloc_aligned(1024, 64);
    EXPECT_TRUE(ap != nullptr);
    EXPECT_EQ_I64((uintptr_t)ap & 63u, 0);
    sys_free(ap);

    // Arena
    SysArena arena;
    sys_arena_init(&arena, 8192);
    for (int i = 0; i < 200; ++i) {
        u32 *x = (u32 *)sys_arena_alloc(&arena, 64, 32);
        EXPECT_TRUE(x != nullptr && (((uintptr_t)x & 31u) == 0));
        *x = (u32)i;
    }
    sys_arena_reset(&arena);
    sys_arena_destroy(&arena);

    // Path normalization
    char *n1 = c_path_normalize("/a/b/../c/./d//e.pbrt");
    EXPECT_TRUE(c_streq(n1, "/a/c/d/e.pbrt"));
    sys_free(n1);
    char *n2 = c_path_normalize("sub/../cyc_b.pbrt");
    EXPECT_TRUE(c_streq(n2, "cyc_b.pbrt"));
    sys_free(n2);
}

static void test_exp4_matches_scalar(void) {
    const f32x4 cases[] = {
        {-103.972077f, -100.f, -87.5f, 88.72283905f},
        {-104.f, 89.f, -0.f, 0.f},
        {-PBRT_INF, PBRT_INF, u32_to_f32(0x7fc01234u), 1.f},
        {-0x1p-149f, 0x1p-149f, -0.0001f, -0.001f},
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        f32x4 y = c_exp4f(cases[i]);
        for (int j = 0; j < 4; ++j)
            EXPECT_EQ_I64(f32_to_u32(y[j]), f32_to_u32(c_expf(cases[i][j])));
    }
    // Check both sides of each range-reduction boundary, including the
    // subnormal tail. No tolerance: scalar and SIMD must round identically.
    for (int k = -150; k <= 127; ++k) {
        f32 x = (f32)((k + 0.5) * 0.69314718055994530942);
        u32 b = f32_to_u32(x);
        f32x4 v = {u32_to_f32(b - 1), x, u32_to_f32(b + 1), x * 0.5f};
        f32x4 y = c_exp4f(v);
        for (int j = 0; j < 4; ++j)
            EXPECT_EQ_I64(f32_to_u32(y[j]), f32_to_u32(c_expf(v[j])));
    }
}

static void test_sys_math(void) {
    // Trig
    for (int i = -20; i <= 20; ++i) {
        f64 x = (f64)i * 0.37;
        f64 s, c;
        c_sincos(x, &s, &c);
        EXPECT_NEAR_F64(s * s + c * c, 1.0, 1e-14);
        EXPECT_NEAR_F64(c_sin(x), s, 1e-15);
        EXPECT_NEAR_F64(c_cos(x), c, 1e-15);
    }
    EXPECT_NEAR_F64(c_sin(PBRT_PI_D * 0.5), 1.0, 1e-15);
    EXPECT_NEAR_F64(c_cos(PBRT_PI_D), -1.0, 1e-15);
    EXPECT_NEAR_F64(c_atan(1.0), PBRT_PI_D * 0.25, 1e-14);
    EXPECT_NEAR_F64(c_atan2(-1.0, -1.0), -0.75 * PBRT_PI_D, 1e-14);
    EXPECT_NEAR_F64(c_acos(0.5), PBRT_PI_D / 3.0, 1e-14);
    EXPECT_NEAR_F64(c_asin(0.5), PBRT_PI_D / 6.0, 1e-14);

    // Exp / Log / Pow / Cbrt
    EXPECT_NEAR_F64(c_exp(1.0), 2.718281828459045, 1e-14);
    EXPECT_NEAR_F64(c_log(c_exp(3.7)), 3.7, 1e-14);
    EXPECT_NEAR_F64(c_pow(2.5, 3.2), c_exp(3.2 * c_log(2.5)), 1e-13);
    EXPECT_NEAR_F64(c_cbrt(-27.0), -3.0, 1e-14);
    f32x4 x = { -0.0001f, -0.001f, -0.1f, -100.0f };
    f32x4 exp4 = c_exp4f(x);
    for (i32 i = 0; i < 4; ++i)
        EXPECT_TRUE(exp4[i] == (f32)c_exp((f64)x[i]));
    EXPECT_TRUE(exp4[3] > 0.0f);
    EXPECT_NEAR_F32(c_fast_logf(3.5f), c_logf(3.5f), 2e-5f);

    // Erf / ErfInv roundtrip
    f64 erfs[] = {-0.95, -0.5, 0.0, 0.25, 0.8, 0.99};
    for (usize i = 0; i < ARRAY_LEN(erfs); ++i) {
        f64 y = c_erfinv(erfs[i]);
        EXPECT_NEAR_F64(c_erf(y), erfs[i], 1e-12);
    }
    EXPECT_NEAR_F64(c_tanh(1.0), 0.7615941559557649, 1e-14);
    EXPECT_NEAR_F64(c_atanh(c_tanh(0.7)), 0.7, 1e-14);
}

static void test_sys_fmt_and_parse(void) {
    char buf[128];
    c_snprintf(buf, sizeof(buf), "%d %.4f %s 0x%x", -42, 3.14159, "c23", 0xBEEFu);
    EXPECT_TRUE(c_streq(buf, "-42 3.1416 c23 0xbeef"));

    const char *end = nullptr;
    EXPECT_EQ_I64(c_strtoll("-2147483648", &end, 10), -2147483648ll);
    EXPECT_EQ_I64(c_strtoll("10000000000", &end, 10), 10000000000ll);
    EXPECT_NEAR_F64(c_strtod("-5e-51", &end), -5e-51, 1e-64);
    EXPECT_NEAR_F64(c_strtod("2.66612", &end), 2.66612, 1e-12);
    EXPECT_NEAR_F64(c_strtod("10000000000", &end), 1e10, 1.0);
}

typedef struct {
    _Atomic i64 sum;
    _Atomic i32 seen_mask;
} ParTestCtx;

static void par_sum_fn(i64 s, i64 e, i32 tid, void *raw) {
    ParTestCtx *c = (ParTestCtx *)raw;
    i64 local = 0;
    for (i64 i = s; i < e; ++i)
        local += i;
    atomic_fetch_add_explicit(&c->sum, local, memory_order_relaxed);
    if (tid < 31)
        atomic_fetch_or_explicit(&c->seen_mask, 1 << tid, memory_order_relaxed);
}

static void test_sys_thread_pool(void) {
    i32 ncpu = sys_num_cpus();
    EXPECT_TRUE(ncpu >= 1);
    sys_parallel_init(ncpu >= 4 ? 4 : ncpu);
    EXPECT_EQ_I64(sys_parallel_nthreads(), ncpu >= 4 ? 4 : ncpu);

    ParTestCtx ctx = {0, 0};
    constexpr i64 N = 100000;
    sys_parallel_for(0, N, 256, par_sum_fn, &ctx);
    EXPECT_EQ_I64(atomic_load(&ctx.sum), N * (N - 1) / 2);

    // Atomic f32 add check
    _Atomic u32 fsum = f32_to_u32(0.0f);
    for (int i = 0; i < 100; ++i)
        sys_atomic_add_f32(&fsum, 0.25f);
    EXPECT_NEAR_F32(u32_to_f32(atomic_load(&fsum)), 25.0f, 1e-5f);

    sys_parallel_cleanup();
}

static void test_sys_file_io(void) {
    const char *path = "/tmp/c23_pbrt_phase0_io.tmp";
    const char *msg  = "Zero-CRT C23 file test\n";
    EXPECT_TRUE(sys_write_entire_file(path, msg, strlen(msg)));
    EXPECT_TRUE(sys_file_exists(path));
    EXPECT_EQ_I64(sys_file_size(path), (i64)strlen(msg));
    usize sz = 0;
    u8 *data = sys_read_entire_file(path, &sz);
    EXPECT_TRUE(data != nullptr);
    EXPECT_EQ_I64((i64)sz, (i64)strlen(msg));
    EXPECT_TRUE(memcmp(data, msg, sz) == 0);
    sys_free(data);
    EXPECT_EQ_I64(sys_unlinkat(AT_FDCWD, path, 0), 0);
}

int c_main(int argc, char **argv, char **envp) {
    (void)argc; (void)argv; (void)envp;
    f64 t0 = sys_time_sec();
    c_printf("=== c23 Zero-CRT pbrt unit tests (Phase 0) ===\n");
    TEST_RUN(sys_types_and_half);
    TEST_RUN(sys_mem_and_arena);
    TEST_RUN(sys_math);
    TEST_RUN(exp4_matches_scalar);
    TEST_RUN(sys_fmt_and_parse);
    TEST_RUN(sys_thread_pool);
    TEST_RUN(sys_file_io);
    f64 dt = sys_time_sec() - t0;
    c_printf("Summary: %d passed, %d failed (%.4fs, Peak RSS %.2f MB)\n",
             g_test_passed, g_test_failed, dt, sys_peak_rss_mb());
    return g_test_failed == 0 ? 0 : 1;
}
