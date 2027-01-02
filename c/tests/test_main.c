// c/tests/test_main.c — Phase 0 freestanding Zero-CRT C23 unit tests.
#include "sys/display.h"
#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/syscall.h"
#include "sys/test_harness.h"
#include "sys/thread.h"
#include "sys/types.h"
#include "../../tools/memory_cases.h"
#include "cpu_math.h"
#include "number.h"

static void test_sys_types_and_half(void) {
#if defined(__linux__) && defined(__x86_64__)
    EXPECT_EQ_I64(sizeof(SysStat), 144);
#elif defined(__linux__) && defined(__aarch64__)
    EXPECT_EQ_I64(sizeof(SysStat), 128);
#endif
    const FloatMask4 m4 = (Float4){-1, 0, 1, 2} > (Float4){};
    const FloatMask8 m8 = (Float8){-1, 0, 1, 2, 3, 4, -2, 0} <= (Float8){};
    static_assert(sizeof(m4) == 4 * sizeof(Float));
    static_assert(sizeof(m8) == 8 * sizeof(Float));
    for (int i = 0; i < 4; ++i) EXPECT_EQ_I64(m4[i], i < 2 ? 0 : -1);
    for (int i = 0; i < 8; ++i) EXPECT_EQ_I64(m8[i], i < 2 || i >= 6 ? -1 : 0);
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

static void test_mapping_size_overflow(void) {
    // These requests pass the small-block header check but cannot be mapped.
    const usize limit = (usize)-1;
    EXPECT_TRUE(sys_alloc(limit - 32) == nullptr);
    EXPECT_TRUE(sys_alloc_zero(limit - 32) == nullptr);
    EXPECT_TRUE(sys_alloc_aligned(limit - 4096, 4096) == nullptr);
    EXPECT_TRUE(sys_alloc(limit - 128) == nullptr); // page rounding alone
    u8 *p = sys_alloc(65537);
    EXPECT_TRUE(p != nullptr);
    if (!p) return;
    p[0] = 13;
    p[65536] = 71;
    void *resized = sys_realloc(p, limit);
    EXPECT_TRUE(resized == nullptr);
    if (!resized) {
        EXPECT_TRUE(p[0] == 13 && p[65536] == 71);
        sys_free(p);
    } else {
        sys_free(resized);
    }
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

    // Exhaustive memcpy / memset / memmove regression test (lengths 0..256, offsets 0..15)
    u8 src_buf[300];
    u8 dst_buf[300];
    u8 ref_buf[300];
    for (usize i = 0; i < sizeof(src_buf); ++i)
        src_buf[i] = (u8)((i * 37u + 13u) & 0xFFu);
    for (usize off = 0; off < 16; ++off) {
        for (usize len = 0; len <= 256; ++len) {
            // memset with sentinel guards before & after
            for (usize i = 0; i < sizeof(dst_buf); ++i) dst_buf[i] = 0xCCu;
            memset(dst_buf + off, 0x5Au, len);
            for (usize i = 0; i < off; ++i)
                EXPECT_EQ_I64(dst_buf[i], 0xCC);
            for (usize i = off; i < off + len; ++i)
                EXPECT_EQ_I64(dst_buf[i], 0x5A);
            for (usize i = off + len; i < sizeof(dst_buf); ++i)
                EXPECT_EQ_I64(dst_buf[i], 0xCC);

            // memcpy with sentinel guards before & after
            for (usize i = 0; i < sizeof(dst_buf); ++i) dst_buf[i] = 0xA5u;
            memcpy(dst_buf + off, src_buf + off, len);
            for (usize i = 0; i < off; ++i)
                EXPECT_EQ_I64(dst_buf[i], 0xA5);
            for (usize i = 0; i < len; ++i)
                EXPECT_EQ_I64(dst_buf[off + i], src_buf[off + i]);
            for (usize i = off + len; i < sizeof(dst_buf); ++i)
                EXPECT_EQ_I64(dst_buf[i], 0xA5);

            // memmove forward & backward overlap
            if (off + len + 16 <= sizeof(dst_buf)) {
                for (usize i = 0; i < sizeof(dst_buf); ++i) dst_buf[i] = ref_buf[i] = src_buf[i];
                memmove(dst_buf + off + 5, dst_buf + off, len);
                for (usize i = len; i-- > 0;) ref_buf[off + 5 + i] = ref_buf[off + i];
                for (usize i = 0; i < sizeof(dst_buf); ++i)
                    EXPECT_EQ_I64(dst_buf[i], ref_buf[i]);

                for (usize i = 0; i < sizeof(dst_buf); ++i) dst_buf[i] = ref_buf[i] = src_buf[i];
                memmove(dst_buf + off, dst_buf + off + 5, len);
                for (usize i = 0; i < len; ++i) ref_buf[off + i] = ref_buf[off + 5 + i];
                for (usize i = 0; i < sizeof(dst_buf); ++i)
                    EXPECT_EQ_I64(dst_buf[i], ref_buf[i]);
            }
        }
    }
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

    // Avoid cancellation in the small arguments used by visible wavelength sampling.
    EXPECT_TRUE(c_atanhf(0x1p-28f) == 0x1p-28f);
    EXPECT_TRUE(c_atanhf(-0x1p-28f) == -0x1p-28f);
    EXPECT_TRUE(c_copysignf(1.0f, c_atanhf(-0.0f)) == -1.0f);
    EXPECT_NEAR_F32(c_atanhf(0.25f), 0.25541282f, 3e-8f);
    EXPECT_NEAR_F32(c_atanhf(-0.75f), -0.97295505f, 6e-8f);
    EXPECT_TRUE(c_atanhf(1.0f) == PBRT_INF);
    EXPECT_TRUE(c_atanhf(-1.0f) == -PBRT_INF);
    EXPECT_TRUE(c_isnanf(c_atanhf(1.25f)));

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

    // ISS-59: exact 17-significant-digit formatting and bit-exact FP64 round-trip
    const f64 gamma7 = (7.0 * 0x1p-53) / (1.0 - 7.0 * 0x1p-53);
    const f64 iss59_v = 100.0 + 0.5 * gamma7 * 100.0;
    c_snprintf(buf, sizeof(buf), "%.17g", iss59_v);
    EXPECT_TRUE(c_streq(buf, "100.00000000000004"));
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod(buf, &end)), (i64)f64_to_u64(iss59_v));

    const f64 rt_vals[] = {
        0.0, -0.0, 1.0, -1.0,
        1.0 + 0x1p-52, 1.0 - 0x1p-53,
        PBRT_PI_D, 1.0 / 3.0,
        9.9999999999999982e-5, 1e-5,
        1e16 + 2.0,
        -1.2345678901234567e-100, 1.2345678901234567e+200,
        1.7976931348623157e+308, // DBL_MAX
        2.2250738585072014e-308, // DBL_MIN
        4.9406564584124654e-324, // DBL_TRUE_MIN
        iss59_v
    };
    for (usize i = 0; i < ARRAY_LEN(rt_vals); ++i) {
        c_snprintf(buf, sizeof(buf), "%.17g", rt_vals[i]);
        f64 parsed = c_strtod(buf, &end);
        EXPECT_EQ_I64((i64)f64_to_u64(parsed), (i64)f64_to_u64(rt_vals[i]));
        c_snprintf(buf, sizeof(buf), "%.17e", rt_vals[i]);
        parsed = c_strtod(buf, &end);
        EXPECT_EQ_I64((i64)f64_to_u64(parsed), (i64)f64_to_u64(rt_vals[i]));
    }

    // Round-half-to-even, %g post-rounding switch, flags, and special values
    c_snprintf(buf, sizeof(buf), "%.0f %.0f %.0f", 0.5, 1.5, 2.5);
    EXPECT_TRUE(c_streq(buf, "0 2 2"));
    c_snprintf(buf, sizeof(buf), "%.6g", 9.999999e-5);
    EXPECT_TRUE(c_streq(buf, "0.0001"));
    c_snprintf(buf, sizeof(buf), "%+010.3f", 1.25);
    EXPECT_TRUE(c_streq(buf, "+00001.250"));
    c_snprintf(buf, sizeof(buf), "%-10.2e", -12.34);
    EXPECT_TRUE(c_streq(buf, "-1.23e+01 "));
    c_snprintf(buf, sizeof(buf), "%g %g %g %g", PBRT_NAN_D, PBRT_INF_D, -PBRT_INF_D, -0.0);
    EXPECT_TRUE(c_streq(buf, "nan inf -inf -0"));

    // ISS-76: fast_sincosf(-0.0f) preserves -0.0f sign bit
    {
        f32 sn = 1.0f, cs = 0.0f;
        c_fast_sincosf(-0.0f, &sn, &cs);
        EXPECT_EQ_I64((i64)f32_to_u32(sn), (i64)0x80000000u);
        EXPECT_EQ_I64((i64)f32_to_u32(cs), (i64)0x3f800000u);
    }

    // ISS-77: dynamic page size is a valid power of two >= 4096
    {
        usize ps = sys_page_size();
        EXPECT_TRUE(ps >= 4096u && (ps & (ps - 1u)) == 0);
    }

    // ISS-78: case-insensitive INFINITY and single-rounded c_strtof (no f64->f32 double rounding)
    {
        const char *e1 = nullptr;
        f64 inf_u = c_strtod("INFINITY", &e1);
        EXPECT_TRUE(c_isinf(inf_u) && inf_u > 0.0 && e1 && *e1 == '\0');
        f64 inf_m = c_strtod("-Infinity", &e1);
        EXPECT_TRUE(c_isinf(inf_m) && inf_m < 0.0 && e1 && *e1 == '\0');
        // Exact midpoint between 0x3f800001 and 0x3f800002 is 1.000000178813934326171875;
        // 1.000000178813934326171874 is strictly below midpoint so nearest f32 is 0x3f800001,
        // whereas naive (f32)strtod double-rounds up to 0x3f800002.
        f32 f_below = c_strtof("1.000000178813934326171874", &e1);
        EXPECT_EQ_I64((i64)f32_to_u32(f_below), (i64)0x3f800001u);
        f32 f_tie = c_strtof("1.000000178813934326171875", &e1);
        EXPECT_EQ_I64((i64)f32_to_u32(f_tie), (i64)0x3f800002u);
        f32 f_above = c_strtof("1.000000178813934326171876", &e1);
        EXPECT_EQ_I64((i64)f32_to_u32(f_above), (i64)0x3f800002u);
        f32 f_even_tie = c_strtof("1.000000059604644775390625", &e1);
        EXPECT_EQ_I64((i64)f32_to_u32(f_even_tie), (i64)0x3f800000u);
        f32 f_even_up = c_strtof("1.000000059604644775390625000000000001", &e1);
        EXPECT_EQ_I64((i64)f32_to_u32(f_even_up), (i64)0x3f800001u);
    }
}

typedef struct {
    _Atomic i64 sum;
    _Atomic i32 seen_mask;
    u32 fp_mode;
    _Atomic i32 changed_mode;
} ParTestCtx;

static void par_sum_fn(i64 s, i64 e, i32 tid, void *raw) {
    ParTestCtx *c = (ParTestCtx *)raw;
    if (sys_get_fp_env() != c->fp_mode)
        atomic_store_explicit(&c->changed_mode, 1, memory_order_relaxed);
    // Test the arithmetic too. Volatile inputs prevent constant folding;
    // preserve an explicitly non-default mode inherited from the caller.
    if (!c->fp_mode) {
        volatile f32 smallest = 0x1p-126f, half = 0x1p-127f;
        if (f32_to_u32(smallest * .5f) != 0x00400000u ||
            f32_to_u32(half * 2.f) != 0x00800000u)
            atomic_store_explicit(&c->changed_mode, 1, memory_order_relaxed);
    }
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
    /* Pool creation must not enable flush-to-zero or denormals-are-zero. */
    const u32 fp_mode = sys_get_fp_env();
    sys_parallel_init(ncpu >= 4 ? 4 : ncpu);
    EXPECT_EQ_I64(sys_parallel_nthreads(), ncpu >= 4 ? 4 : ncpu);

    EXPECT_EQ_I64(sys_get_fp_env(), fp_mode);
    ParTestCtx ctx = {.fp_mode = fp_mode};
    constexpr i64 N = 100000;
    sys_parallel_for(0, N, 256, par_sum_fn, &ctx);
    EXPECT_EQ_I64(atomic_load(&ctx.changed_mode), 0);
    EXPECT_EQ_I64(atomic_load(&ctx.sum), N * (N - 1) / 2);

    // Atomic f32 add check
    _Atomic u32 fsum = f32_to_u32(0.0f);
    for (int i = 0; i < 100; ++i)
        sys_atomic_add_f32(&fsum, 0.25f);
    EXPECT_NEAR_F32(u32_to_f32(atomic_load(&fsum)), 25.0f, 1e-5f);

    sys_parallel_cleanup();
}

static void test_sys_getenv(void) {
    char **saved = g_sys_envp;
    char *fake_env[] = {
        "PBRT_SCENES=wrong",
        "PBRT_SCENES_DIR=/tmp/scenes",
        "EMPTY_VAL=",
        "DUP=first",
        "DUP=second",
        nullptr,
    };
    g_sys_envp = fake_env;
    EXPECT_TRUE(c_streq(sys_getenv("PBRT_SCENES_DIR"), "/tmp/scenes"));
    EXPECT_TRUE(c_streq(sys_getenv("PBRT_SCENES"), "wrong"));
    EXPECT_TRUE(c_streq(sys_getenv("EMPTY_VAL"), ""));
    EXPECT_TRUE(c_streq(sys_getenv("DUP"), "first"));
    EXPECT_TRUE(sys_getenv("PBRT_SCENES_DI") == nullptr);
    EXPECT_TRUE(sys_getenv("MISSING_KEY") == nullptr);
    EXPECT_TRUE(sys_getenv("") == nullptr);
    EXPECT_TRUE(sys_getenv(nullptr) == nullptr);

    char path[64];
    EXPECT_TRUE(test_scene_path(path, sizeof(path), "a/b.pbrt"));
    EXPECT_TRUE(c_streq(path, "/tmp/scenes/a/b.pbrt"));
    EXPECT_TRUE(!test_scene_path(path, 12, "a/b.pbrt"));
    EXPECT_EQ_I64(path[0], '\0');

    g_sys_envp = nullptr;
    EXPECT_TRUE(sys_getenv("PBRT_SCENES_DIR") == nullptr);
    EXPECT_TRUE(!test_scene_path(path, sizeof(path), "a/b.pbrt"));
    g_sys_envp = saved;
}

static void test_sys_file_io(void) {
    char path[128];
    test_tmp_path(path, sizeof(path), "c23_pbrt_phase0_io.tmp");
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
    EXPECT_EQ_I64(sys_unlink(path), 0);
}

static void test_display_parse_hostport(void) {
    u32 ip = 0;
    u16 port = 0;
    EXPECT_TRUE(pbrt_display_parse_hostport("localhost:14158", &ip, &port));
    EXPECT_EQ_I64(ip, (i64)(127u | (1u << 24)));
    EXPECT_EQ_I64(port, 14158);
    EXPECT_TRUE(pbrt_display_parse_hostport("LOCALHOST:80", &ip, &port));
    EXPECT_EQ_I64(port, 80);
    EXPECT_TRUE(pbrt_display_parse_hostport("127.0.0.1:65535", &ip, &port));
    EXPECT_EQ_I64(ip, (i64)(127u | (1u << 24)));
    EXPECT_EQ_I64(port, 65535);
    EXPECT_TRUE(pbrt_display_parse_hostport("192.168.1.42:9000", &ip, &port));
    EXPECT_EQ_I64(ip, (i64)(192u | (168u << 8) | (1u << 16) | (42u << 24)));
    EXPECT_EQ_I64(port, 9000);
    EXPECT_TRUE(!pbrt_display_parse_hostport("", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("localhost", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("localhost:0", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("localhost:65536", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("256.0.0.1:14158", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("127.0.0.1:14158:extra", &ip, &port));
    EXPECT_TRUE(!pbrt_display_parse_hostport("example.com:14158", &ip, &port));
}

static void test_fp64_math_and_strtod(void) {
    /* 1. c_sincos near multiples of pi/2 and Payne-Hanek large arguments up to DBL_MAX (<= 2 ULP) */
    EXPECT_NEAR_F64(c_sin(PBRT_PI_D), 1.2246467991473532e-16, 1e-30);
    EXPECT_NEAR_F64(c_cos(PBRT_PI_D * 0.5), 6.123233995736766e-17, 1e-30);
    EXPECT_NEAR_F64(c_sin(1e7), 0.4205477931907825, 1e-15);
    EXPECT_NEAR_F64(c_cos(1e7), -0.9072703861817396, 1e-15);
    EXPECT_NEAR_F64(c_sin(1e8), 0.93163902710972601, 1e-15);
    EXPECT_NEAR_F64(c_cos(1e8), -0.36338508935569053, 1e-15);
    EXPECT_NEAR_F64(c_sin(1e12), -0.61123870237688949, 1e-15);
    EXPECT_NEAR_F64(c_cos(1e12), 0.79144630185289022, 1e-15);
    EXPECT_NEAR_F64(c_sin(1e20), -0.64525128526578079, 1e-15);
    EXPECT_NEAR_F64(c_cos(1e20), 0.76397040444172826, 1e-15);
    EXPECT_NEAR_F64(c_sin(-1e100), 0.38063773100502868, 1e-15);
    EXPECT_NEAR_F64(c_cos(-1e100), 0.92472423875193377, 1e-15);
    EXPECT_NEAR_F64(c_sin(1.7976931348623157e308), 0.004961954789184062, 1e-15);
    EXPECT_NEAR_F64(c_cos(1.7976931348623157e308), -0.99998768942655991, 1e-15);
    EXPECT_TRUE(c_copysign(1.0, c_sin(-0.0)) == -1.0 && c_cos(-0.0) == 1.0);

    /* 2. c_sinh / c_cosh (cancellation-free small x, overflow-free [709.78, 710.47]) */
    EXPECT_NEAR_F64(c_sinh(1.0001e-4), 0.00010001000016671668, 1e-19);
    EXPECT_TRUE(c_isfinite(c_sinh(710.0)) && c_isfinite(c_cosh(710.0)));
    EXPECT_NEAR_F64(c_sinh(710.0) / 1.1169973830808557e+308, 1.0, 1e-14);
    EXPECT_NEAR_F64(c_cosh(710.0) / 1.1169973830808557e+308, 1.0, 1e-14);

    /* 3. c_tanh / c_atanh (small arguments, sign of -0.0, poles) */
    EXPECT_TRUE(c_tanh(1e-17) == 1e-17);
    EXPECT_TRUE(c_copysign(1.0, c_tanh(-0.0)) == -1.0);
    EXPECT_TRUE(c_tanh(30.0) == 1.0 && c_tanh(-30.0) == -1.0);
    EXPECT_TRUE(c_copysign(1.0, c_atanh(-0.0)) == -1.0);
    EXPECT_NEAR_F64(c_atanh(1e-12), 1e-12, 1e-26);
    EXPECT_NEAR_F64(c_atanh(0.9999), 4.951718775643098, 1e-14);
    EXPECT_TRUE(c_atanh(1.0) == PBRT_INF_D && c_atanh(-1.0) == -PBRT_INF_D);
    EXPECT_TRUE(c_isnan(c_atanh(1.25)));

    /* 4. c_cbrt across full IEEE-754 double range (subnormal to DBL_MAX) */
    EXPECT_NEAR_F64(c_cbrt(7.9999999), 1.9999999916666664, 1e-15);
    EXPECT_NEAR_F64(c_cbrt(1.7976931348623157e308) / 5.643803094122362e+102, 1.0, 1e-15);
    EXPECT_NEAR_F64(c_cbrt(4.9406564584124654e-324) / 1.7031839360032601e-108, 1.0, 1e-15);
    EXPECT_NEAR_F64(c_cbrt(-8.0), -2.0, 1e-15);

    /* 5. c_atan / c_asin / c_acos near tan(pi/8) & +-1, and c_atan2 IEEE-754 signed zeros / Infs */
    EXPECT_NEAR_F64(c_atan(0.41421343177206016), 0.39269897022376288, 1e-15);
    EXPECT_NEAR_F64(c_asin(-0.38267996), -0.39269532324076001, 1e-15);
    EXPECT_NEAR_F64(c_acos(0.92386113), 0.39274716698709239, 1e-15);
    EXPECT_NEAR_F64(c_asin(1.0 - 1e-14), 1.5707961854300692, 1e-15);
    EXPECT_NEAR_F64(c_acos(1.0 - 1e-14), 1.4136482746161737e-07, 1e-15);
    EXPECT_TRUE(c_copysign(1.0, c_atan2(-0.0, 1.0)) == -1.0);
    EXPECT_NEAR_F64(c_atan2(-0.0, -1.0), -PBRT_PI_D, 1e-15);
    EXPECT_NEAR_F64(c_atan2(PBRT_INF_D, PBRT_INF_D), 0.25 * PBRT_PI_D, 1e-15);
    EXPECT_NEAR_F64(c_atan2(-PBRT_INF_D, -PBRT_INF_D), -0.75 * PBRT_PI_D, 1e-15);

    /* 6. c_log2 exact powers of 2 & c_pow double-double precision / signed-zero edge cases */
    EXPECT_TRUE(c_log2(8.0) == 3.0 && c_log2(1024.0) == 10.0 && c_log2(0x1p50) == 50.0);
    EXPECT_NEAR_F64(c_pow(1.0001, 100000.0) / 22015.456048527954, 1.0, 1e-14);
    EXPECT_NEAR_F64(c_pow(11834675.238, -28.69) / 1.1779977754053535e-203, 1.0, 1e-15);
    EXPECT_NEAR_F64(c_pow(0.00016941690072030499, 29.775654439502688) / 5.1846422290195352e-113, 1.0, 1e-15);
    EXPECT_TRUE(c_pow(-0.0, 3.0) == 0.0 && c_copysign(1.0, c_pow(-0.0, 3.0)) == -1.0);
    EXPECT_TRUE(c_isinf(c_pow(-0.0, -3.0)) && c_pow(-0.0, -3.0) < 0.0);
    EXPECT_TRUE(c_pow(-0.0, 2.0) == 0.0 && c_copysign(1.0, c_pow(-0.0, 2.0)) == 1.0);
    EXPECT_TRUE(c_pow(-0.0, 0.5) == 0.0 && c_copysign(1.0, c_pow(-0.0, 0.5)) == 1.0);
    EXPECT_TRUE(c_isinf(c_pow(-2.0, 9007199254740992.0)) && c_pow(-2.0, 9007199254740992.0) > 0.0);
    EXPECT_TRUE(c_pow(-1.0, 9007199254740992.0) == 1.0);
    EXPECT_TRUE(c_pow(-0.5, PBRT_INF_D) == 0.0);
    EXPECT_TRUE(c_isinf(c_pow(-2.0, PBRT_INF_D)) && c_pow(-2.0, PBRT_INF_D) > 0.0);

    /* 7. c_erf & c_erfinv transition + extreme tails (no 1 - erf(y) cancellation) */
    EXPECT_NEAR_F64(c_erf(2.10547), 0.99709470196802752, 1e-15);
    EXPECT_NEAR_F64(c_erfinv(0.9979), 2.1748573935324638, 1e-15);
    EXPECT_NEAR_F64(c_erfinv(1.0 - 1e-12), 5.0420318985726968, 1e-14);
    EXPECT_NEAR_F64(c_erfinv(-(1.0 - 1e-12)), -5.0420318985726968, 1e-14);
    EXPECT_NEAR_F64(c_erfinv(0x1.fffffffffffffp-1), 5.8635847487551676, 1e-14);

    /* 8. c_strtod full FP64 dynamic range & subnormals */
    const char *end = nullptr;
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod("1.7976931348623157e+308", &end)), (i64)0x7fefffffffffffffull);
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod("2.2250738585072014e-308", &end)), (i64)0x0010000000000000ull);
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod("4.9406564584124654e-324", &end)), (i64)0x0000000000000001ull);
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod("1.000000000000000000e-323", &end)), (i64)0x0000000000000002ull);
    EXPECT_EQ_I64((i64)f64_to_u64(c_strtod("3.141592653589793", &end)), (i64)f64_to_u64(3.141592653589793));
}

static i32 f32_ulp_diff(f32 a, f32 b) {
    u32 ua = f32_to_u32(a), ub = f32_to_u32(b);
    if (ua == ub) return 0;
    i32 ia = (ua & 0x80000000u) ? (i32)(0x80000000u - ua) : (i32)ua;
    i32 ib = (ub & 0x80000000u) ? (i32)(0x80000000u - ub) : (i32)ub;
    i32 d = ia - ib;
    return d < 0 ? -d : d;
}

static void test_iss41_math_special_and_ulp(void) {
    /* 1. c_pow / c_powf with -Inf base */
    EXPECT_TRUE(c_isinf(c_pow(-PBRT_INF_D,  0.5)) && c_pow(-PBRT_INF_D,  0.5) > 0.0);
    EXPECT_TRUE(c_pow(-PBRT_INF_D, -0.5) == 0.0 && c_copysign(1.0, c_pow(-PBRT_INF_D, -0.5)) > 0.0);
    EXPECT_TRUE(c_isinf(c_pow(-PBRT_INF_D,  2.0)) && c_pow(-PBRT_INF_D,  2.0) > 0.0);
    EXPECT_TRUE(c_isinf(c_pow(-PBRT_INF_D,  3.0)) && c_pow(-PBRT_INF_D,  3.0) < 0.0);
    EXPECT_TRUE(c_pow(-PBRT_INF_D, -3.0) == 0.0 && c_copysign(1.0, c_pow(-PBRT_INF_D, -3.0)) < 0.0);
    EXPECT_TRUE(c_pow(-PBRT_INF_D, -2.0) == 0.0 && c_copysign(1.0, c_pow(-PBRT_INF_D, -2.0)) > 0.0);
    EXPECT_TRUE(c_isinf(c_pow(-PBRT_INF_D,  PBRT_INF_D)) && c_pow(-PBRT_INF_D,  PBRT_INF_D) > 0.0);
    EXPECT_TRUE(c_pow(-PBRT_INF_D, -PBRT_INF_D) == 0.0);
    EXPECT_TRUE(c_isinff(c_powf(-PBRT_INF,  0.5f)) && c_powf(-PBRT_INF,  0.5f) > 0.0f);
    EXPECT_TRUE(c_powf(-PBRT_INF, -0.5f) == 0.0f && c_copysignf(1.0f, c_powf(-PBRT_INF, -0.5f)) > 0.0f);

    /* 2. c_atan2f IEEE-754 signed zeros and infinities */
    const f32 pi_f = (f32)PBRT_PI_D;
    const f32 pi2_f = (f32)(0.5 * PBRT_PI_D);
    EXPECT_TRUE(c_atan2f(-0.0f, -1.0f) == -pi_f);
    EXPECT_TRUE(c_atan2f( 0.0f, -1.0f) ==  pi_f);
    EXPECT_TRUE(c_atan2f( 0.0f, -0.0f) ==  pi_f);
    EXPECT_TRUE(c_atan2f(-0.0f, -0.0f) == -pi_f);
    EXPECT_TRUE(c_atan2f( 0.0f,  0.0f) ==  0.0f && c_copysignf(1.0f, c_atan2f( 0.0f, 0.0f)) > 0.0f);
    EXPECT_TRUE(c_atan2f(-0.0f,  0.0f) ==  0.0f && c_copysignf(1.0f, c_atan2f(-0.0f, 0.0f)) < 0.0f);
    EXPECT_NEAR_F32(c_atan2f( PBRT_INF,  PBRT_INF),  0.25f * pi_f, 1e-6f);
    EXPECT_NEAR_F32(c_atan2f(-PBRT_INF,  PBRT_INF), -0.25f * pi_f, 1e-6f);
    EXPECT_NEAR_F32(c_atan2f( PBRT_INF, -PBRT_INF),  0.75f * pi_f, 1e-6f);
    EXPECT_NEAR_F32(c_atan2f(-PBRT_INF, -PBRT_INF), -0.75f * pi_f, 1e-6f);
    EXPECT_TRUE(c_atan2f( 1.0f, -PBRT_INF) ==  pi_f);
    EXPECT_TRUE(c_atan2f(-1.0f, -PBRT_INF) == -pi_f);
    EXPECT_TRUE(c_atan2f(-1.0f,  PBRT_INF) ==  0.0f && c_copysignf(1.0f, c_atan2f(-1.0f, PBRT_INF)) < 0.0f);
    EXPECT_TRUE(c_atan2f( PBRT_INF,  1.0f) ==  pi2_f);
    EXPECT_TRUE(c_atan2f(-PBRT_INF,  1.0f) == -pi2_f);

    /* 3. c_tanhf, c_sinhf, c_coshf accuracy & range */
    const f32 tanh_xs[] = { 1e-4f, 1e-5f, 1e-8f, -1e-5f, 1e-3f, 0.5f, 5.0f, 25.0f };
    for (i32 i = 0; i < 8; ++i) {
        f32 x = tanh_xs[i];
        EXPECT_TRUE(f32_ulp_diff(c_tanhf(x), (f32)c_tanh((f64)x)) <= 1);
    }
    EXPECT_TRUE(c_tanhf(-0.0f) == 0.0f && c_copysignf(1.0f, c_tanhf(-0.0f)) < 0.0f);
    EXPECT_TRUE(c_tanhf( PBRT_INF) ==  1.0f);
    EXPECT_TRUE(c_tanhf(-PBRT_INF) == -1.0f);
    EXPECT_TRUE(c_isnanf(c_tanhf(PBRT_NAN)));
    EXPECT_TRUE(f32_ulp_diff(c_sinhf(1e-3f), (f32)c_sinh((f64)1e-3f)) <= 1);
    EXPECT_TRUE(c_isfinitef(c_sinhf(89.0f)) && c_isfinitef(c_coshf(89.0f)));
    EXPECT_TRUE(c_isfinitef(c_sinhf(89.41598f)) && c_isfinitef(c_coshf(89.41598f)));
    EXPECT_TRUE(c_isinff(c_sinhf(89.5f)) && c_isinff(c_coshf(89.5f)));
    EXPECT_TRUE(c_sinhf(-0.0f) == 0.0f && c_copysignf(1.0f, c_sinhf(-0.0f)) < 0.0f);
    EXPECT_TRUE(c_isnanf(c_sinhf(PBRT_NAN)) && c_isnanf(c_coshf(PBRT_NAN)));

    /* 4. c_hypotf IEEE-754 Inf-before-NaN */
    EXPECT_TRUE(c_isinff(c_hypotf( PBRT_INF, PBRT_NAN)) && c_hypotf( PBRT_INF, PBRT_NAN) > 0.0f);
    EXPECT_TRUE(c_isinff(c_hypotf(-PBRT_INF, PBRT_NAN)) && c_hypotf(-PBRT_INF, PBRT_NAN) > 0.0f);
    EXPECT_TRUE(c_isinff(c_hypotf(PBRT_NAN,  PBRT_INF)) && c_hypotf(PBRT_NAN,  PBRT_INF) > 0.0f);
    EXPECT_TRUE(c_isnanf(c_hypotf(PBRT_NAN, 1.0f)));

    /* 5. c_fast_logf & c_fast_log4f subnormal + special values */
    f32x4 lv = { 1e-42f, 0.0f, -1.0f, PBRT_INF };
    f32x4 lr = c_fast_log4f(lv);
    EXPECT_TRUE(f32_ulp_diff(lr[0], (f32)c_log((f64)1e-42f)) <= 2);
    EXPECT_TRUE(c_isinff(lr[1]) && lr[1] < 0.0f);
    EXPECT_TRUE(c_isnanf(lr[2]));
    EXPECT_TRUE(c_isinff(lr[3]) && lr[3] > 0.0f);
    f32x4 lv2 = { -0.0f, -PBRT_INF, PBRT_NAN, 2.5f };
    f32x4 lr2 = c_fast_log4f(lv2);
    EXPECT_TRUE(c_isinff(lr2[0]) && lr2[0] < 0.0f);
    EXPECT_TRUE(c_isnanf(lr2[1]));
    EXPECT_TRUE(c_isnanf(lr2[2]));
    EXPECT_TRUE(f32_ulp_diff(lr2[3], (f32)c_log((f64)2.5f)) <= 2);
    EXPECT_TRUE(c_isinff(c_fast_logf(PBRT_INF)) && c_fast_logf(PBRT_INF) > 0.0f);
    EXPECT_TRUE(c_isnanf(c_fast_logf(PBRT_NAN)));
    EXPECT_TRUE(c_isnanf(c_fast_logf(-1.0f)));
    EXPECT_TRUE(c_isinff(c_fast_logf(0.0f)) && c_fast_logf(0.0f) < 0.0f);
    EXPECT_TRUE(f32_ulp_diff(c_fast_logf(1e-42f), (f32)c_log((f64)1e-42f)) <= 2);

    /* 6. c_fast_sincosf precision in [2*pi, 100000] */
    i32 max_ulp = 0;
    for (i32 k = 4; k <= 63660; k += 137) {
        f32 x = (f32)((f64)k * 0.5 * PBRT_PI_D + 1e-4);
        f32 sf, cf;
        c_fast_sincosf(x, &sf, &cf);
        f64 sd, cd;
        c_sincos((f64)x, &sd, &cd);
        i32 us = f32_ulp_diff(sf, (f32)sd);
        i32 uc = f32_ulp_diff(cf, (f32)cd);
        if (us > max_ulp) max_ulp = us;
        if (uc > max_ulp) max_ulp = uc;
    }
    for (i32 k = 4; k <= 200; ++k) {
        f32 x = (f32)((f64)k * 0.5 * PBRT_PI_D);
        f32 sf, cf;
        c_fast_sincosf(x, &sf, &cf);
        f64 sd, cd;
        c_sincos((f64)x, &sd, &cd);
        i32 us = f32_ulp_diff(sf, (f32)sd);
        i32 uc = f32_ulp_diff(cf, (f32)cd);
        if (us > max_ulp) max_ulp = us;
        if (uc > max_ulp) max_ulp = uc;
    }
    EXPECT_TRUE(max_ulp <= 1);
}

static void par_slab_alloc_fn(i64 s, i64 e, i32 tid, void *raw) {
    (void)tid;
    _Atomic i64 *ok = (_Atomic i64 *)raw;
    for (i64 i = s; i < e; ++i) {
        usize sz = (usize)(16 + ((i * 53) & 4095));
        usize al = (i & 3) == 0 ? 64 : ((i & 3) == 1 ? 256 : 16);
        u8 *p = (u8 *)sys_alloc_aligned(sz, al);
        if (!p || (((uintptr_t)p & (al - 1u)) != 0))
            return;
        p[0] = (u8)i;
        p[sz - 1] = (u8)(i ^ 0x5A);
        if (p[0] != (u8)i || p[sz - 1] != (u8)(i ^ 0x5A))
            return;
        sys_free(p);
    }
    atomic_fetch_add_explicit(ok, e - s, memory_order_relaxed);
}

static void test_iss90_mem_and_libm(void) {
    // 1. SWAR memcmp / strlen / memchr across all alignment offsets and lengths
    alignas(16) char buf1[96], buf2[96];
    for (int i = 0; i < 95; ++i) {
        buf1[i] = (char)('a' + (i % 26));
        buf2[i] = buf1[i];
    }
    buf1[95] = '\0';
    buf2[95] = '\0';
    for (int off = 0; off < 8; ++off) {
        EXPECT_EQ_I64((i64)strlen(buf1 + off), 95 - off);
        for (int len = 0; len <= 40; ++len) {
            EXPECT_EQ_I64(memcmp(buf1 + off, buf2 + off, (usize)len), 0);
            if (len > 0) {
                char saved = buf2[off + len - 1];
                buf2[off + len - 1] = (char)(saved + 1);
                EXPECT_TRUE(memcmp(buf1 + off, buf2 + off, (usize)len) < 0);
                EXPECT_TRUE(memcmp(buf2 + off, buf1 + off, (usize)len) > 0);
                buf2[off + len - 1] = saved;
            }
            const void *f = memchr(buf1 + off, 'z', (usize)len);
            int first_z = (25 - off + 26) % 26;
            if (first_z < len)
                EXPECT_TRUE(f == (const void *)(buf1 + off + first_z));
            else
                EXPECT_TRUE(f == nullptr);
        }
    }

    // 2. Slab-aligned sys_alloc_aligned & multithreaded sharded slab stress
    const usize aligns[] = { 16, 32, 64, 128, 256, 512, 1024, 4096 };
    for (usize ai = 0; ai < ARRAY_LEN(aligns); ++ai) {
        void *p = sys_alloc_aligned(100, aligns[ai]);
        EXPECT_TRUE(p != nullptr && (((uintptr_t)p & (aligns[ai] - 1u)) == 0));
        sys_free(p);
    }
    sys_parallel_init(4);
    _Atomic i64 done = 0;
    sys_parallel_for(0, 4000, 64, par_slab_alloc_fn, &done);
    EXPECT_EQ_I64(atomic_load(&done), 4000);
    sys_parallel_cleanup();

    // 3. Fast libm accuracy vs f64 reference
    const f32 xs[] = { -6.0f, -1.7f, -0.5f, -1e-4f, 0.0f, 1e-4f, 0.5f, 1.7f, 6.0f, 50.0f };
    for (usize i = 0; i < ARRAY_LEN(xs); ++i) {
        f32 x = xs[i];
        EXPECT_TRUE(f32_ulp_diff(c_sinf(x), (f32)c_sin((f64)x)) <= 1);
        EXPECT_TRUE(f32_ulp_diff(c_cosf(x), (f32)c_cos((f64)x)) <= 1);
        EXPECT_TRUE(f32_ulp_diff(c_atanf(x), (f32)c_atan((f64)x)) <= 1);
        if (x < 40.0f) {
            EXPECT_TRUE(f32_ulp_diff(c_expf(x), (f32)c_exp((f64)x)) <= 1);
            EXPECT_TRUE(f32_ulp_diff(c_exp2f(x), (f32)c_exp2((f64)x)) <= 1);
        }
        if (x > 0.0f) {
            EXPECT_TRUE(f32_ulp_diff(c_logf(x), (f32)c_log((f64)x)) <= 1);
            EXPECT_TRUE(f32_ulp_diff(c_log2f(x), (f32)c_log2((f64)x)) <= 1);
            EXPECT_TRUE(f32_ulp_diff(c_powf(x, 2.35f), (f32)c_pow((f64)x, (f64)2.35f)) <= 1);
        }
    }
    EXPECT_NEAR_F64(c_expm1(1e-8), 1e-8 + 0.5e-16, 1e-22);
    EXPECT_NEAR_F64(c_log1p(1e-8), 1e-8 - 0.5e-16, 1e-22);
    EXPECT_NEAR_F64(c_erfc(0.0), 1.0, 1e-14);
    EXPECT_NEAR_F64(c_erfc(2.0), 0.004677734981047266, 1e-14);
}

static void test_float_rounding_and_elementary_functions(void) {
    const Float values[] = {-2.5, -1.5, -0.5, 0.5, 1.5, 2.5};
    const Float nearest[] = {-2, -2, -0.0, 0, 2, 2};
    const Float toward_zero[] = {-2, -1, -0.0, 0, 1, 2};
    const double tol = sizeof(Float) == 4 ? 2e-6 : 1e-13;
    for (usize i = 0; i < ARRAY_LEN(values); ++i) {
        Float x = values[i];
        EXPECT_TRUE(Float_to_bits(cf_rint(x)) == Float_to_bits(nearest[i]));
        EXPECT_TRUE(Float_to_bits(cf_trunc(x)) == Float_to_bits(toward_zero[i]));
        EXPECT_NEAR_F64(cf_log2(cf_exp2(x)), x, tol);
        EXPECT_NEAR_F64(cf_log1p(cf_expm1(x)), x, tol);
        EXPECT_NEAR_F64(cf_atanh(cf_tanh(x)), x, tol);
        EXPECT_TRUE(cf_fast_sin(x) == cf_sin(x) && cf_fast_cos(x) == cf_cos(x));
    }
    EXPECT_TRUE(cf_safe_sqrt(-1) == 0 && cf_safe_sqrt(9) == 3);
    EXPECT_TRUE(cf_safe_acos(2) == 0 && cf_safe_asin(-2) == -PBRT_PI_OVER_2);
    EXPECT_NEAR_F64(cf_asin(0.5), PBRT_PI_D / 6, tol);
    EXPECT_NEAR_F64(cf_atan(-1), -PBRT_PI_D / 4, tol);
    EXPECT_NEAR_F64(cf_cbrt(-27), -3, tol);
    EXPECT_NEAR_F64(cf_log10(1000), 3, tol);
    const Float scale = sizeof(Float) == 4 ? 0x1p95f : 0x1p700;
    EXPECT_TRUE(cf_hypot(3 * scale, -4 * scale) == 5 * scale);
    EXPECT_TRUE(cf_hypot(3 / scale, -4 / scale) == 5 / scale);
    // Both fixed-width helpers are available regardless of the renderer precision.
    EXPECT_TRUE(c_hypot(-PBRT_INF_D, PBRT_NAN_D) == PBRT_INF_D);
    EXPECT_TRUE(c_hypot(PBRT_NAN_D, -PBRT_INF_D) == PBRT_INF_D);
    EXPECT_TRUE(c_isnan(c_hypot(PBRT_NAN_D, 1)));
    EXPECT_TRUE(f64_to_u64(c_hypot(-0.0, -0.0)) == 0);
    EXPECT_TRUE(f32_to_u32(c_hypotf(-0.0f, -0.0f)) == 0);
    EXPECT_TRUE(c_hypot(3 * 0x1p700, -4 * 0x1p700) == 5 * 0x1p700);
    EXPECT_TRUE(c_hypot(-4 * 0x1p-700, 3 * 0x1p-700) == 5 * 0x1p-700);
    const Float4 args = {-3, -0.25, 0, 4};
    Float4 exponentials = cf_exp4(args);
    for (i32 lane = 0; lane < 4; ++lane) EXPECT_TRUE(exponentials[lane] == cf_exp(args[lane]));
}

static void test_inverse_error_function_tails(void) {
    const Float x[] = {0, 0.1125f, 0.25, 0.753f, 1.521f, 2.5115f};
    for (usize i = 0; i < ARRAY_LEN(x); ++i) {
        Float y = cf_erf(x[i]);
        EXPECT_NEAR_F64(cf_erfinv(y), x[i], 1e-4 * (double)x[i]);
        EXPECT_NEAR_F64(y + cf_erfc(x[i]), 1, sizeof(Float) == 4 ? 1e-7 : 1e-15);
    }
    const Float tails[] = {0.5, PBRT_F(0.99), PBRT_ONE_MINUS_EPS, 1};
    for (usize i = 0; i < ARRAY_LEN(tails); ++i) {
        Float y = cf_erfinv(tails[i]);
        EXPECT_TRUE(y > 0 && cf_isfinite(y));
        EXPECT_TRUE(cf_erfinv(-tails[i]) == -y);
        EXPECT_NEAR_F64(cf_erf(y), tails[i], sizeof(Float) == 4 ? 1e-7 : 1e-12);
    }
}

static void test_bit_boundaries_and_atomic_float(void) {
    EXPECT_EQ_I64(pbrt_clz32(0), 32);
    EXPECT_EQ_I64(pbrt_clz64(0), 64);
    for (u32 i = 0; i < 64; ++i) {
        u64 bit = (u64)1 << i;
        EXPECT_EQ_I64(pbrt_clz64(bit), 63 - i);
        EXPECT_EQ_I64(pbrt_pop64(bit - 1), i);
        if (i < 32) {
            EXPECT_EQ_I64(pbrt_clz32((u32)bit), 31 - i);
            EXPECT_EQ_I64(pbrt_pop32((u32)bit - 1), i);
        }
    }
    _Atomic u32 small = f32_to_u32(-0.0f);
    _Atomic FloatBits full = Float_to_bits(-PBRT_F(0.0));
    sys_atomic_add_f32(&small, 0);
    sys_atomic_add_float(&full, 0);
    EXPECT_TRUE(atomic_load(&small) == f32_to_u32(-0.0f));
    EXPECT_TRUE(atomic_load(&full) == Float_to_bits(-PBRT_F(0.0)));
    for (i32 i = 0; i < 17; ++i) {
        sys_atomic_add_f32(&small, i == 0 ? 2.5f : -0.125f);
        sys_atomic_add_float(&full, i == 0 ? 2.5 : -0.125);
    }
    EXPECT_TRUE(u32_to_f32(atomic_load(&small)) == 0.5);
    EXPECT_TRUE(bits_to_Float(atomic_load(&full)) == 0.5);
}

static void test_string_prefixes_and_scene_paths(void) {
    const char *path = "scene/mesh/dragon.PLY";
    EXPECT_TRUE(c_starts_with(path, "scene/") && c_starts_with(path, ""));
    EXPECT_TRUE(!c_starts_with(path, "Scene") && !c_starts_with("a", "ab"));
    EXPECT_TRUE(c_ends_with(path, ".PLY") && !c_ends_with(path, ".ply"));
    EXPECT_TRUE(c_strchr(path, '/') == path + 5 && c_strrchr(path, '/') == path + 10);
    EXPECT_TRUE(c_strchr(path, 0) == path + strlen(path));
    EXPECT_TRUE(c_strstr(path, "mesh/") == path + 6 && !c_strstr(path, "mesh2/"));
    char *base = c_path_dirname(path);
    char *local = c_path_join(base, "../maps/color.exr");
    EXPECT_TRUE(c_streq(base, "scene/mesh") && c_streq(local, "scene/mesh/../maps/color.exr"));
    char *clean = c_path_normalize(local);
    EXPECT_TRUE(c_streq(clean, "scene/maps/color.exr"));
    sys_free(clean);
    sys_free(local);
    sys_free(base);
}

static void test_unsigned_number_prefix_and_overflow(void) {
    const struct { const char *input; int base; u64 value; const char *tail; } cases[] = {
        {" +0Xff:0", 0, 255, ":0"}, {"0777!", 0, 511, "!"}, {"-1", 10, UINT64_MAX, ""},
        {"10112", 2, 11, "2"}, {"Zz-", 36, 1295, "-"}, {"  +", 10, 0, "  +"},
        {"18446744073709551615;", 10, UINT64_MAX, ";"},
        {"184467440737095516160000;", 10, UINT64_MAX, ";"},
    };
    for (usize i = 0; i < ARRAY_LEN(cases); ++i) {
        const char *end = nullptr;
        u64 got = c_strtoull(cases[i].input, &end, cases[i].base);
        EXPECT_TRUE(got == cases[i].value && c_streq(end, cases[i].tail));
    }
}

static void test_formatted_file_short_and_heap_buffers(void) {
    char path[128], data[2305], buf[6];
    char name[64];
    c_snprintf(name, sizeof(name), "c23_format_buffer-%llu.tmp", (unsigned long long)sys_current_tid());
    test_tmp_path(path, sizeof(path), name);
    memset(data, 'q', sizeof(data) - 1);
    data[sizeof(data) - 1] = 0;
    EXPECT_EQ_I64(c_snprintf(buf, sizeof(buf), "%s", data), 2304);
    EXPECT_TRUE(c_streq(buf, "qqqqq"));
    i32 fd = sys_open_wo_trunc(path);
    EXPECT_TRUE(fd >= 0);
    if (fd < 0) return;
    c_fprintf_fd(fd, "%s %d\n", "width", 42);
    c_fprintf_fd(fd, "%s|%.2f", data, 1.25);
    sys_close(fd);
    fd = sys_open_ro(path);
    EXPECT_TRUE(fd >= 0);
    if (fd >= 0) {
        char bytes[2320] = {};
        EXPECT_EQ_I64(sys_read(fd, bytes, sizeof(bytes)), 2318);
        EXPECT_TRUE(memcmp(bytes, "width 42\n", 9) == 0);
        EXPECT_TRUE(memcmp(bytes + 9, data, 2304) == 0);
        EXPECT_TRUE(c_streq(bytes + 2313, "|1.25"));
#if defined(__linux__)
        EXPECT_EQ_I64(sys_lseek(fd, -5, SEEK_END), 2313);
        EXPECT_EQ_I64(sys_read(fd, buf, 5), 5);
        EXPECT_TRUE(memcmp(buf, "|1.25", 5) == 0);
#endif
        sys_close(fd);
    }
    EXPECT_EQ_I64(sys_unlink(path), 0);
}

static void test_logarithm_lanes_and_domain_limits(void) {
    const Float4 args = {0x1.827a74p-7f, 0x1p-149f, 0x1.01c74ep+0f, 0x1.fffffep+127f};
    Float4 lanes = cf_fast_log4(args);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(lanes[i] == cf_log(args[i]));
        EXPECT_TRUE(cf_fast_log(args[i]) == cf_log(args[i]));
        EXPECT_TRUE(cf_fast_log2(args[i]) == cf_log2(args[i]));
    }
    Float4 special = cf_fast_log4((Float4){-0.0, -1, PBRT_NAN, PBRT_INF});
    EXPECT_TRUE(special[0] == -PBRT_INF && special[3] == PBRT_INF);
    EXPECT_TRUE(cf_isnan(special[1]) && cf_isnan(special[2]));
    EXPECT_TRUE(cf_fast_log2(0) == -PBRT_INF && cf_isnan(cf_fast_log2(-1)));
    const f64x4 p = {0x1p-1022, 0x1p-8, 1, 0x1p1023};
    const f64 exponents[] = {-1022, -8, 0, 1023};
    f64x4 natural = c_fast_log4(p);
    for (i32 i = 0; i < 4; ++i) {
        EXPECT_TRUE(natural[i] == c_fast_log(p[i]));
        EXPECT_TRUE(c_fast_log2(p[i]) == exponents[i]);
        EXPECT_NEAR_F64(natural[i], exponents[i] * 0x1.62e42fefa39efp-1, 2e-13);
    }
    EXPECT_TRUE(c_fast_log2f(0x1p-126f) == -126 && c_fast_log2f(0x1p127f) == 127);
}

static void test_cpu_math_rounding_midpoints(void) {
    // MPFR 4.2.1, rounded to nearest at both 256 and 512 bits. The adjacent
    // inverse-angle inputs cross a rounding boundary within a fraction of an ulp.
    EXPECT_TRUE(c_asin(0x1.7137449123ef5p-26) == 0x1.7137449123ef5p-26);
    EXPECT_TRUE(c_asin(0x1.7137449123ef6p-26) == 0x1.7137449123ef7p-26);
    EXPECT_TRUE(c_atan(0x1.250bfe1b082f5p-26) == 0x1.250bfe1b082f5p-26);
    EXPECT_TRUE(c_atan(0x1.250bfe1b082f6p-26) == 0x1.250bfe1b082f5p-26);
    EXPECT_TRUE(c_acos(0x1.8d313198a2e03p-53) == 0x1.921fb54442d18p+0);
    EXPECT_TRUE(c_acos(0x1.8d313198a2e04p-53) == 0x1.921fb54442d17p+0);
    EXPECT_TRUE(c_erf(0x1.43ep+0) == 0x1.da52d22304694p-1);
    EXPECT_TRUE(c_erf(0x1.b2p-1) == 0x1.89ec5cd5c2ffdp-1);
    EXPECT_TRUE(c_erfc(0x1.7c1p+1) == 0x1.c184d4e0ec2d3p-16);
    EXPECT_TRUE(c_erfc(0x1.c12p+0) == 0x1.ad338691fa1c9p-7);
    EXPECT_TRUE(c_sinh(0x1.e65p+1) == 0x1.652f9e70268d4p+4);
    EXPECT_TRUE(c_sinh(0x1.3p-6) == 0x1.3004772fb44fep-6);
    EXPECT_TRUE(c_cosh(0x1.616p+1) == 0x1.fbfe837d3c900p+2);
    EXPECT_TRUE(c_cosh(0x1.774p+1) == 0x1.2cfcaee763265p+3);
    EXPECT_TRUE(c_tanh(0x1.994p-1) == 0x1.53ca8372b3cf1p-1);
    EXPECT_TRUE(c_tanh(0x1.bdep+1) == 0x1.ff091e3ab804ep-1);
}

static void test_interpolation_extreme_endpoints(void) {
    // The endpoint difference overflows even though every expected result is finite.
    const f64 t[] = {-0.25, 0, 0.125, 0.5, 0.875, 1, 1.25};
    const f64 y[] = {1.5, 1, 0.75, 0, -0.75, -1, -1.5};
    for (usize i = 0; i < ARRAY_LEN(t); ++i) {
        const f32 a = f32_lerp((f32)t[i], 0x1p127f, -0x1p127f);
        const f64 b = f64_lerp(t[i], 0x1p1023, -0x1p1023);
        EXPECT_TRUE(a == (f32)y[i] * 0x1p127f);
        EXPECT_TRUE(b == y[i] * 0x1p1023);
        const f64 clipped = i == 0 ? 1 : (i == 6 ? -1 : y[i]);
        EXPECT_TRUE(f32_clamp(a, -0x1p127f, 0x1p127f) == (f32)clipped * 0x1p127f);
        EXPECT_TRUE(f64_clamp(b, -0x1p1023, 0x1p1023) == clipped * 0x1p1023);
    }
    EXPECT_TRUE(f32_to_u32(f32_clamp(-0.0f, -1, 1)) == f32_to_u32(-0.0f));
    EXPECT_TRUE(f64_to_u64(f64_clamp(-0.0, -1, 1)) == f64_to_u64(-0.0));
    EXPECT_TRUE(f32_sqr(-0x1p-63f) == 0x1p-126f);
    EXPECT_TRUE(f64_sqr(-0x1p-511) == 0x1p-1022);
}

// Exercise both widths in each build. A rounded dot product may be just
// outside the unit interval at the poles of a spherical distribution.
static void test_fixed_width_sampling_limits(void) {
    const f64 z[] = {-0x1.0000000000001p0, -0.5, 0, 0.5, 0x1.0000000000001p0};
    const f32 zf[] = {-0x1.000002p0f, -0.5f, 0, 0.5f, 0x1.000002p0f};
    const f64 expected[] = {-1, -0.5, 0, 0.5, 1};
    for (usize i = 0; i < ARRAY_LEN(z); ++i) {
        f64 theta = c_safe_acos(z[i]), latitude = c_safe_asin(z[i]);
        f32 theta_f = c_safe_acosf(zf[i]), latitude_f = c_safe_asinf(zf[i]);
        f64 s, c;
        c_fast_sincos(theta, &s, &c);
        EXPECT_NEAR_F64(c, expected[i], 4e-16);
        EXPECT_NEAR_F64(s, c_fast_cos(latitude), 4e-16);
        EXPECT_NEAR_F64(c_fast_sin(latitude), expected[i], 4e-16);
        EXPECT_NEAR_F64(c_fast_cosf(theta_f), expected[i], 2e-7);
        EXPECT_NEAR_F64(c_fast_sinf(latitude_f), expected[i], 2e-7);
        EXPECT_NEAR_F64((f64)theta_f + latitude_f, PBRT_PI_D / 2, 2e-7);
    }
    // Wrap a signed phase either toward zero or to the nearest period.
    // Half-period ties must not change the direction.
    const f32 turns[] = {-2.5f, -1.5f, -0.75f, 0.75f, 1.5f, 2.5f};
    for (usize i = 0; i < ARRAY_LEN(turns); ++i) {
        f32 x = turns[i];
        f64 a = 2 * PBRT_PI_D * (x - c_trunc(x));
        f64 b = 2 * PBRT_PI_D * (x - c_rintf(x));
        EXPECT_TRUE(x - c_truncf(x) == x - c_trunc(x));
        EXPECT_NEAR_F64(c_fast_sin(a), c_fast_sin(b), 3e-16);
        EXPECT_NEAR_F64(c_fast_cos(a), c_fast_cos(b), 3e-16);
    }

    // Inverse CDFs for a uniform ball and a standard normal variate.
    EXPECT_TRUE(c_cbrtf(0x1p-147f) == 0x1p-49f);
    EXPECT_TRUE(c_cbrtf(0.125f) == 0.5f);
    EXPECT_NEAR_F64(c_sqrt(2) * c_erfinvf(0.95f), 1.959963984540054, 3e-7);
    EXPECT_NEAR_F64(c_sqrt(2) * c_erfinvf(-0.95f), -1.959963984540054, 3e-7);

    // Beer attenuation in four spectral lanes, from vacuum to opaque.
    const f64 ln2 = 0x1.62e42fefa39efp-1;
    f64x4 tr = c_exp4((f64x4){-0.0, -ln2, -4 * ln2, -PBRT_INF_D});
    EXPECT_TRUE(tr[0] == 1 && tr[1] == 0.5 && tr[3] == 0);
    EXPECT_NEAR_F64(tr[2], 0.0625, 2e-17);
}

int c_main(int argc, char **argv) {
    (void)argc; (void)argv;
    f64 t0 = sys_time_sec();
    c_printf("=== c23 Zero-CRT pbrt unit tests (Phase 0) ===\n");
    TEST_RUN(fixed_width_sampling_limits);
    TEST_RUN(cpu_math_rounding_midpoints);
    TEST_RUN(interpolation_extreme_endpoints);
    TEST_RUN(logarithm_lanes_and_domain_limits);
    TEST_RUN(float_rounding_and_elementary_functions);
    TEST_RUN(inverse_error_function_tails);
    TEST_RUN(bit_boundaries_and_atomic_float);
    TEST_RUN(string_prefixes_and_scene_paths);
    TEST_RUN(unsigned_number_prefix_and_overflow);
    TEST_RUN(formatted_file_short_and_heap_buffers);
    TEST_RUN(sys_types_and_half);
    TEST_RUN(sys_mem_and_arena);
    TEST_RUN(memory_boundaries);
    TEST_RUN(mapping_size_overflow);
    TEST_RUN(arena_size_overflow);
    TEST_RUN(sys_math);
    TEST_RUN(cpu_math);
    TEST_RUN(number);
    TEST_RUN(exp4_matches_scalar);
    TEST_RUN(sys_fmt_and_parse);
    TEST_RUN(fp64_math_and_strtod);
    TEST_RUN(iss41_math_special_and_ulp);
    TEST_RUN(iss90_mem_and_libm);
    TEST_RUN(sys_thread_pool);
    TEST_RUN(sys_getenv);
    TEST_RUN(sys_file_io);
    TEST_RUN(display_parse_hostport);
    f64 dt = sys_time_sec() - t0;
    c_printf("Summary: %d passed, %d failed (%.4fs, Peak RSS %.2f MB)\n",
             g_test_passed, g_test_failed, dt, sys_peak_rss_mb());
    return g_test_failed == 0 ? 0 : 1;
}
