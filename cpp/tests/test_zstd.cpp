// cpp/tests/test_zstd.cpp — Checkpoint A test for Zero-CRT C++20 runtime & freestanding zstd headers.
#include <gtest/gtest.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <charconv>
#include <chrono>
#include <climits>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <fstream>
#include <functional>
#include <future>
#include <iostream>
#include <limits>
#include <list>
#include <unistd.h>
#include <map>
#include <memory>
#include <mutex>
#include <numeric>
#include <set>
#include <shared_mutex>
#include <sstream>
#include <string>
#include <string_view>
#include <thread>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "sys/mem.h"
#include "sys/math.h"
#include "sys/syscall.h"
#include "sys/io_fmt.h"
#include <stdlib.h>
#include "../../tools/memory_cases.h"

TEST(ZstdRuntime, MemoryBoundaries) { test_memory_boundaries(); }
TEST(ZstdRuntime, ArenaSizeOverflow) { test_arena_size_overflow(); }

// Boundary values exercise the same rounded elementary operations used
// for free-flight distances, spectral importance and the hair phase function.
TEST(ZstdRuntime, SamplingLogAndExp) {
    EXPECT_EQ(c_logf(0x1.039c0ap-5f), -0x1.b9d272p+1f);
    EXPECT_EQ(c_logf(0x1p-149f), -0x1.9d1dap+6f);
    EXPECT_EQ(c_log1pf(0x1.6p-5f), 0x1.58a5bap-5f);
    EXPECT_EQ(c_expf(-0x1.58a08ap+2f), 0x1.2c885ap-8f);
    EXPECT_EQ(c_atanhf(0x1.14bc34p-1f), 0x1.35b022p-1f);
    EXPECT_EQ(c_log1p(0x1.47289d4958596p+2), 0x1.cf6b3e375e97fp+0);
    EXPECT_EQ(c_atanh(-0x1.819bbd1dca22cp-2), -0x1.9590205e306f3p-2);
    EXPECT_EQ(c_expm1(0x1.28p-3), 0x1.3e75a1ec22481p-3);
    EXPECT_EQ(c_sinh(-0x1.28p-3), -0x1.290817e8a3befp-3);
    EXPECT_EQ(c_cosh(0x1.1a0251345ada5p-2), 0x1.09c5084563327p+0);

    EXPECT_EQ(f32_to_u32(c_atanhf(-0.f)), f32_to_u32(-0.f));
    EXPECT_EQ(f64_to_u64(c_expm1(-0.)), f64_to_u64(-0.));
    EXPECT_EQ(f64_to_u64(c_log1p(-0.)), f64_to_u64(-0.));
    EXPECT_EQ(c_atanhf(1.f), std::numeric_limits<float>::infinity());
    EXPECT_EQ(c_log1p(-1.), -std::numeric_limits<double>::infinity());
    EXPECT_TRUE(c_isnanf(c_log1pf(-1.01f)));
    EXPECT_TRUE(c_isnan(c_atanh(-1.01)));
    EXPECT_EQ(c_expm1(-std::numeric_limits<double>::infinity()), -1.);
    EXPECT_TRUE(c_isfinite(c_sinh(710.)));
    EXPECT_EQ(c_cosh(711.), std::numeric_limits<double>::infinity());
}

TEST(ZstdRuntime, AssertionControlFlow) {
    struct Probe : testing::Test {
        int checks = 0, messages = 0;
        std::string trace;
        void SetUp() override {
            ASSERT_TRUE(++checks == 1) << ++messages;
            EXPECT_FALSE(false) << ++messages;
            EXPECT_FALSE(true) << "continue";
            trace += 'S';
            ASSERT_EQ(++checks, 3) << "stop " << ++messages;
            trace += 'X';
        }
        void TestBody() override { trace += 'B'; }
        void TearDown() override { trace += 'T'; }
    } probe;

    // Capture the intentional failures without failing the enclosing test.
    auto &result = testing::current_result();
    auto saved = result;
    std::string output;
    result.capture = &output;
    probe.Run();
    bool fatal = result.failed && result.fatal;
    result = saved;

    EXPECT_TRUE(fatal);
    EXPECT_EQ(probe.checks, 2);
    EXPECT_EQ(probe.messages, 1);
    EXPECT_EQ(probe.trace, "ST");
    EXPECT_NE(output.find("continue"), std::string::npos);
    EXPECT_NE(output.find("stop 1"), std::string::npos);
}

TEST(ZstdRuntime, TestNameFilters) {
    const char *name = "AnalyticTestScenes/RenderTest.RadianceMatches/164";
    EXPECT_TRUE(testing::_match_filter(name, "A*:B*"));
    EXPECT_TRUE(testing::_match_filter(name, "Missing.*:*/RenderTest.*/*6?-*/160:*/163"));
    EXPECT_FALSE(testing::_match_filter(name, "*-*/164"));
    EXPECT_FALSE(testing::_match_filter(name, "-Missing.*:*/16?"));
    EXPECT_TRUE(testing::_match_filter(name, "-*/160"));
    EXPECT_FALSE(testing::_match_filter(name, "*/RenderTest.*/*64?"));
}

TEST(ZstdRuntime, DecimalRoundingBoundaries) {
    // Halfway between 0.5 and its successor. The deciding digit can be
    // well beyond the 19 significant digits that fit in a uint64_t.
    const char *end = nullptr;
    EXPECT_EQ(c_strtod("0.500000000000000055511151231257827021181583404541015625", &end),
              .5);
    EXPECT_EQ(*end, '\0');
    EXPECT_EQ(c_strtod("0.50000000000000005552,", &end), 0x1.0000000000001p-1);
    EXPECT_EQ(*end, ',');
    EXPECT_EQ(c_strtod("-50000000000000005552e-20", nullptr), -0x1.0000000000001p-1);
    // A tie with an odd lower neighbor rounds upward.
    EXPECT_EQ(c_strtod("1.00000000000000033306690738754696212708950042724609375", nullptr),
              0x1.0000000000002p0);
    EXPECT_EQ(c_strtod("2.47032822920623272089e-324", nullptr), 0x1p-1074);
    EXPECT_EQ(c_strtod("2.47032822920623272088e-324", nullptr), 0.);

    const char input[] = "0.50000000000000005552/";
    double d = 0;
    auto r = std::from_chars(input, input + sizeof(input) - 1, d);
    EXPECT_TRUE(r.ec == std::errc{});
    EXPECT_EQ(*r.ptr, '/');
    EXPECT_EQ(d, 0x1.0000000000001p-1);
}

TEST(ZstdRuntime, HexadecimalFloatInput) {
    const char *end = nullptr;
    EXPECT_EQ(c_strtod(" -0X.8P-1,", &end), -.25);
    EXPECT_EQ(*end, ',');
    EXPECT_EQ(c_strtof("0x1.8p+1", &end), 3.f);
    EXPECT_EQ(*end, '\0');
    EXPECT_EQ(c_strtod("0x1p+oops", &end), 1.);
    EXPECT_EQ(*end, 'p');
    EXPECT_EQ(c_strtod("0x.", &end), 0.);
    EXPECT_EQ(*end, 'x');
    EXPECT_EQ(f64_to_u64(c_strtod("-0x0p0", nullptr)), f64_to_u64(-0.));

    // Round directly to the target precision, including the sticky tail.
    EXPECT_EQ(c_strtof("0x1.000001p0", nullptr), 1.f);
    EXPECT_EQ(c_strtof("0x1.000001000000000000001p0", nullptr), 0x1.000002p0f);
    EXPECT_EQ(c_strtod("0x1.00000000000008p0", nullptr), 1.);
    EXPECT_EQ(c_strtod("0x1.00000000000008000000001p0", nullptr), 0x1.0000000000001p0);
    EXPECT_EQ(c_strtod("0x1.0000000000000001p-1075", nullptr), 0x1p-1074);
    EXPECT_EQ(c_strtod("0x1.fffffffffffffp1023", nullptr), 0x1.fffffffffffffp1023);
    EXPECT_EQ(c_strtof("0x1.ffffffp127", nullptr), std::numeric_limits<float>::infinity());
}

TEST(ZstdRuntime, TinyFloatInput) {
    // The C functions report an inexact underflow even when rounding
    // produces a representable, nonzero number. Exact inputs are valid.
    int saved = errno;
    errno = 0;
    EXPECT_EQ(c_strtof("1e-40", nullptr), 1e-40f);
    EXPECT_EQ(errno, ERANGE);
    errno = 0;
    EXPECT_EQ(c_strtod("-1e-310", nullptr), -1e-310);
    EXPECT_EQ(errno, ERANGE);
    errno = 0;
    EXPECT_EQ(c_strtof("0x1p-149", nullptr), 0x1p-149f);
    EXPECT_EQ(c_strtod("-0x1p-1074", nullptr), -0x1p-1074);
    // 2^-127 is exactly representable in both decimal and binary32.
    EXPECT_EQ(c_strtof("5.8774717541114375398436826861112283890933277838604376"
                      "075437585313920862972736358642578125e-39", nullptr), 0x1p-127f);
    EXPECT_EQ(errno, 0);
    EXPECT_EQ(c_strtof("1.17549435e-38", nullptr), 0x1p-126f);
    EXPECT_EQ(c_strtod("2.2250738585072014e-308", nullptr), 0x1p-1022);
    EXPECT_EQ(errno, 0);
    EXPECT_EQ(c_strtod("0x1.1p-1074", nullptr), 0x1p-1074);
    EXPECT_EQ(errno, ERANGE);

    // The decimal scene reader uses from_chars, which permits rounding.
    const char f[] = "1e-40", d[] = "-1e-310";
    float fv = 0;
    double dv = 0;
    EXPECT_TRUE(bool(std::from_chars(f, f + sizeof(f) - 1, fv)));
    EXPECT_TRUE(bool(std::from_chars(d, d + sizeof(d) - 1, dv)));
    EXPECT_EQ(fv, 1e-40f);
    EXPECT_EQ(dv, -1e-310);
    EXPECT_EQ(errno, ERANGE);
    errno = saved;
}

TEST(ZstdRuntime, LongDecimalExponent) {
    // An exponent longer than the fast path can represent must be
    // consumed in full, including when it cancels a long mantissa.
    std::string large = "5" + std::string(9999, '0') + "e-100000";
    double d = 42;
    auto r = std::from_chars(large.data(), large.data() + large.size(), d);
    EXPECT_EQ(r.ptr, large.data() + large.size());
    EXPECT_EQ(r.ec, std::errc::result_out_of_range);
    EXPECT_EQ(d, 42.);
    std::string balanced = "0." + std::string(1000000, '0') + "5e1000000";
    EXPECT_EQ(c_strtod(balanced.c_str(), nullptr), .5);
    EXPECT_EQ(c_strtof(balanced.c_str(), nullptr), .5f);
    const char hex[] = "0x1p-2";
    r = std::from_chars(hex, hex + sizeof(hex) - 1, d);
    EXPECT_EQ(r.ptr, hex + 1);
    EXPECT_EQ(d, 0.);
}

TEST(ZstdRuntime, ScaleToSubnormal) {
    // Scaling first by 2^-1022 would round these inputs onto opposite ties.
    EXPECT_EQ(c_ldexp(0x1.0000000000005p-1, -1024), 0x0.2000000000001p-1022);
    EXPECT_EQ(c_ldexp(-0x1.000000000000bp-1, -1024), -0x0.2000000000001p-1022);
    EXPECT_EQ(c_ldexp(0x1p+1023, -2097), 0x1p-1074);
    EXPECT_EQ(c_ldexp(0x1p-1074, 2097), 0x1p+1023);
    EXPECT_EQ(f64_to_u64(c_ldexp(-1., -1075)), f64_to_u64(-0.));
}

TEST(ZstdRuntime, ExponentialLanes) {
    f32x4 x = {-0x1.58a08ap+2f, 0x1.ecc37p+5f, 0x1.25088p+4f, -0x1.c777f2p+5f};
    f32x4 y = c_exp4f(x);
    for (int i = 0; i < 4; ++i)
        EXPECT_EQ(y[i], c_expf(x[i]));

    float inf = std::numeric_limits<float>::infinity();
    y = c_exp4f(f32x4{-inf, inf, std::numeric_limits<float>::quiet_NaN(), -0.f});
    EXPECT_EQ(y[0], 0.f);
    EXPECT_EQ(y[1], inf);
    EXPECT_TRUE(c_isnanf(y[2]));
    EXPECT_EQ(y[3], 1.f);
}

TEST(ZstdRuntime, SphericalTrianglePhase) {
    // Partial spherical areas can carry the phase past a full turn.
    float s, c;
    for (float a : {0x1.2a1708p+3f, -0x1.04e8ap+3f, 120.f, -120.f}) {
        c_sincosf(a, &s, &c);
        EXPECT_EQ(c_sinf(a), s);
        EXPECT_EQ(c_cosf(a), c);
        EXPECT_EQ(c_sinf(-a), -s);
        EXPECT_EQ(c_cosf(-a), c);
    }
    EXPECT_EQ(c_sinf(0x1.2a1708p+3f), 0x1.bf7adep-4f);
    EXPECT_EQ(c_cosf(-0x1.04e8ap+3f), -0x1.2e0a52p-2f);
}

TEST(ZstdRuntime, AllocationABI) {
    // Exercise the wrappers themselves, including project-specific zero-size
    // behavior, not the compiler's model of a hosted C library.
    auto *volatile allocate = &::malloc;
    auto *volatile zero = &::calloc;
    auto *volatile resize = &::realloc;
    auto *volatile release = &::free;
    auto *volatile aligned = &::aligned_alloc;
    auto *volatile posix = &::posix_memalign;
    const size_t limit = std::numeric_limits<size_t>::max();
    release(nullptr);
    void *empty = allocate(0);
    ASSERT_NE(empty, nullptr);
    release(empty);
    EXPECT_EQ(zero(limit / 2 + 1, 2), nullptr);
    for (size_t n : {size_t(37), size_t(65537)}) {
        auto *p = static_cast<unsigned char *>(resize(nullptr, n));
        ASSERT_NE(p, nullptr);
        for (size_t i = 0; i < n; ++i) p[i] = static_cast<unsigned char>(i + 1);
        ASSERT_EQ(resize(p, limit), nullptr);
        for (size_t i = 0; i < n; ++i) EXPECT_EQ(p[i], static_cast<unsigned char>(i + 1));
        auto *q = static_cast<unsigned char *>(resize(p, n * 3));
        ASSERT_NE(q, nullptr);
        for (size_t i = 0; i < n; ++i) EXPECT_EQ(q[i], static_cast<unsigned char>(i + 1));
        EXPECT_EQ(resize(q, 0), nullptr);
        auto *z = static_cast<unsigned char *>(zero(n, 3));
        ASSERT_NE(z, nullptr);
        for (size_t i = 0; i < n * 3; ++i) EXPECT_EQ(z[i], 0);
        release(z);
    }
    int sentinel = 0;
    void *out = &sentinel;
    EXPECT_EQ(posix(&out, 3, 64), 22);
    EXPECT_EQ(out, &sentinel);
    EXPECT_EQ(posix(&out, 64, limit), 12);
    EXPECT_EQ(out, &sentinel);
    ASSERT_EQ(posix(&out, 256, 127), 0);
    ASSERT_NE(out, nullptr);
    EXPECT_EQ(reinterpret_cast<uintptr_t>(out) % 256, size_t(0));
    release(out);
    EXPECT_EQ(aligned(3, 96), nullptr);
    void *page = aligned(4096, 8192);
    ASSERT_NE(page, nullptr);
    EXPECT_EQ(reinterpret_cast<uintptr_t>(page) % 4096, size_t(0));
    release(page);
}

struct GlobalCtorProbe {
    int magic;
    std::string label;
    GlobalCtorProbe() : magic(0x435050), label("cpp-init-array-ok") {}
};
static GlobalCtorProbe g_probe;

thread_local int tl_counter = 100;
struct TlsObj {
    int val = 7;
    std::atomic<int> *dtor_hits = nullptr;
    ~TlsObj() {
        if (dtor_hits) dtor_hits->fetch_add(1, std::memory_order_relaxed);
    }
};
thread_local TlsObj tl_obj;

TEST(ZstdRuntime, GlobalInitArray) {
    EXPECT_EQ(g_probe.magic, 0x435050);
    EXPECT_EQ(g_probe.label, std::string("cpp-init-array-ok"));
}

TEST(ZstdRuntime, ThreadLocalAndDtors) {
    EXPECT_EQ(tl_counter, 100);
    tl_counter = 123;
    std::atomic<int> dtors{0};
    std::vector<std::thread> ts;
    for (int i = 0; i < 4; ++i) {
        ts.emplace_back([i, &dtors]() {
            EXPECT_EQ(tl_counter, 100);
            tl_counter = 200 + i;
            tl_obj.dtor_hits = &dtors;
            std::this_thread::sleep_for(std::chrono::milliseconds(5));
            EXPECT_EQ(tl_counter, 200 + i);
        });
    }
    for (auto &t : ts) t.join();
    EXPECT_EQ(tl_counter, 123);
    EXPECT_EQ(dtors.load(), 4);
}

TEST(ZstdRuntime, MutexCondSharedMutex) {
    std::mutex m;
    std::condition_variable cv;
    bool go = false;
    std::atomic<int> sum{0};
    std::vector<std::thread> ts;
    for (int i = 1; i <= 4; ++i) {
        ts.emplace_back([&, i]() {
            std::unique_lock<std::mutex> lk(m);
            cv.wait(lk, [&] { return go; });
            sum.fetch_add(i);
        });
    }
    {
        std::lock_guard<std::mutex> lk(m);
        go = true;
    }
    cv.notify_all();
    for (auto &t : ts) t.join();
    EXPECT_EQ(sum.load(), 10);

    std::shared_mutex sm;
    int shared_val = 42;
    {
        std::shared_lock<std::shared_mutex> sl(sm);
        EXPECT_EQ(shared_val, 42);
    }
    {
        std::lock_guard<std::mutex> dummy(m);
        sm.lock();
        shared_val = 99;
        sm.unlock();
    }
    EXPECT_EQ(shared_val, 99);
}

TEST(ZstdContainers, StringVectorDequeList) {
    std::string s = "hello";
    s += " world from cpp zero-crt!";
    EXPECT_EQ(s.size(), size_t(30));
    EXPECT_EQ(s.substr(6, 5), std::string("world"));
    EXPECT_TRUE(s.starts_with("hello"));
    EXPECT_TRUE(s.ends_with("crt!"));

    std::vector<int> v = {5, 1, 4, 2, 3, 9, 0, 8, 7, 6};
    std::sort(v.begin(), v.end());
    EXPECT_TRUE(std::is_sorted(v.begin(), v.end()));
    EXPECT_EQ(std::accumulate(v.begin(), v.end(), 0), 45);

    std::vector<bool> vb(8, false);
    vb[3] = true;
    EXPECT_TRUE(vb[3]);
    EXPECT_FALSE(vb[2]);

    std::deque<int> dq;
    dq.push_back(1); dq.push_back(2); dq.push_front(0);
    EXPECT_EQ(dq.front(), 0);
    EXPECT_EQ(dq.back(), 2);
    dq.pop_front();
    EXPECT_EQ(dq.front(), 1);
    const int *dq_first_ptr = &dq[0];
    for (int i = 0; i < 200; ++i) {
        dq.push_back(100 + i);
        EXPECT_EQ(&dq[0], dq_first_ptr);
    }
    EXPECT_EQ(*dq_first_ptr, 1);
    dq.push_front(-1);
    EXPECT_EQ(&dq[1], dq_first_ptr);
    EXPECT_EQ(dq.front(), -1);

    std::list<int> ls;
    ls.push_back(10); ls.push_back(20); ls.push_front(5);
    EXPECT_EQ(ls.size(), size_t(3));
    EXPECT_EQ(ls.front(), 5);
}

TEST(ZstdContainers, MapsAndSets) {
    std::map<std::string, int> mp;
    for (int i = 0; i < 50; ++i)
        mp[std::string("k") + std::to_string(i)] = i;
    EXPECT_EQ(mp.size(), size_t(50));
    EXPECT_EQ(mp["k42"], 42);
    mp.erase("k10");
    EXPECT_EQ(mp.count("k10"), size_t(0));
    EXPECT_EQ(mp.size(), size_t(49));

    std::set<int> st = {3, 1, 4, 1, 5, 9};
    EXPECT_EQ(st.size(), size_t(5));
    EXPECT_TRUE(st.contains(4));

    std::unordered_map<std::string, int> um;
    for (int i = 0; i < 100; ++i)
        um[std::string("u") + std::to_string(i)] = i * 3;
    EXPECT_EQ(um["u77"], 231);
    EXPECT_EQ(um.size(), size_t(100));

    std::unordered_set<int> us = {1, 2, 3, 2};
    EXPECT_EQ(us.size(), size_t(3));
}

TEST(ZstdMisc, FromCharsStreamsMathSmartPtr) {
    int iv = 0;
    const char *p = "12345x";
    auto r1 = std::from_chars(p, p + 6, iv);
    EXPECT_TRUE(bool(r1));
    EXPECT_EQ(iv, 12345);

    double dv = 0.0;
    const char *q = "3.14159265";
    auto r2 = std::from_chars(q, q + 10, dv);
    EXPECT_TRUE(bool(r2));
    EXPECT_NEAR(dv, 3.14159265, 1e-8);

    std::ostringstream oss;
    oss << "val=" << 42 << ", hex=" << std::hex << 255;
    EXPECT_EQ(oss.str(), std::string("val=42, hex=ff"));

    EXPECT_NEAR(std::sin(0.5), 0.4794255386, 1e-9);
    EXPECT_NEAR(std::exp(1.0), 2.7182818284, 1e-9);
    EXPECT_NEAR(std::cbrt(27.0), 3.0, 1e-12);
    EXPECT_EQ(std::popcount(0b101101u), 4);

    auto sp = std::make_shared<std::string>("shared-ok");
    EXPECT_EQ(sp.use_count(), 1L);
    auto sp2 = sp;
    EXPECT_EQ(sp.use_count(), 2L);
    std::function<int(int)> fn = [](int x) { return x * x; };
    EXPECT_EQ(fn(7), 49);
}

TEST(ZstdRuntime, AlignedAllocTcacheAndMemPrimitives) {
    const size_t aligns[] = {16, 32, 64, 128, 256, 4096};
    const size_t sizes[] = {1, 17, 64, 257, 1024, 4096, 16384, 65536};
    for (size_t al : aligns) {
        for (size_t sz : sizes) {
            unsigned char *p = static_cast<unsigned char *>(sys_alloc_aligned(sz, al));
            ASSERT_NE(p, nullptr);
            EXPECT_EQ(reinterpret_cast<uintptr_t>(p) % al, size_t(0));
            memset(p, 0x5A, sz);
            p[0] = 0x11;
            if (sz > 1) p[sz - 1] = 0xEE;
            unsigned char *q = static_cast<unsigned char *>(sys_realloc(p, sz + 32));
            ASSERT_NE(q, nullptr);
            EXPECT_EQ(q[0], 0x11);
            if (sz > 1) EXPECT_EQ(q[sz - 1], 0xEE);
            if (sz > 2) EXPECT_EQ(q[sz / 2], 0x5A);
            sys_free(q);
        }
    }

    // Multi-threaded tcache alloc/free stress across 8 threads
    std::atomic<int> ok_threads{0};
    std::vector<std::thread> ts;
    for (int t = 0; t < 8; ++t) {
        ts.emplace_back([t, &ok_threads]() {
            void *ptrs[128];
            for (int r = 0; r < 16; ++r) {
                for (int i = 0; i < 128; ++i) {
                    size_t al = ((i + t) & 1) ? 64 : 128;
                    size_t sz = size_t((i * 37 + r * 13) % 1500) + 1;
                    ptrs[i] = sys_alloc_aligned(sz, al);
                    ASSERT_NE(ptrs[i], nullptr);
                    ASSERT_EQ(reinterpret_cast<uintptr_t>(ptrs[i]) % al, size_t(0));
                    static_cast<unsigned char *>(ptrs[i])[0] = static_cast<unsigned char>(t + i);
                }
                for (int i = 127; i >= 0; --i) {
                    ASSERT_EQ(static_cast<unsigned char *>(ptrs[i])[0], static_cast<unsigned char>(t + i));
                    sys_free(ptrs[i]);
                }
            }
            ok_threads.fetch_add(1, std::memory_order_relaxed);
        });
    }
    for (auto &th : ts) th.join();
    EXPECT_EQ(ok_threads.load(), 8);

    // Word-wide strlen / memcmp / memchr edge cases (unaligned starts & tails)
    char buf[64];
    for (int i = 0; i < 63; ++i) buf[i] = static_cast<char>('a' + (i % 26));
    buf[63] = '\0';
    for (int off = 0; off < 16; ++off) {
        EXPECT_EQ(strlen(buf + off), size_t(63 - off));
        EXPECT_EQ(memchr(buf + off, 'z', size_t(63 - off)), strchr(buf + off, 'z'));
        EXPECT_EQ(memchr(buf + off, '!', size_t(63 - off)), nullptr);
    }
    char a[32], b[32];
    for (int i = 0; i < 32; ++i) { a[i] = static_cast<char>(i); b[i] = static_cast<char>(i); }
    EXPECT_EQ(memcmp(a, b, 32), 0);
    b[23] = static_cast<char>(0xFE);
    EXPECT_LT(memcmp(a, b, 32), 0);
    EXPECT_GT(memcmp(b, a, 32), 0);
    EXPECT_EQ(memcmp(a, b, 23), 0);
}

TEST(ZstdRuntime, FastFromCharsContainersAndSort) {
    // Integer from_chars
    int iv = 0;
    const char *s1 = "-12345xyz";
    auto ri = std::from_chars(s1, s1 + 9, iv);
    EXPECT_TRUE(bool(ri));
    EXPECT_EQ(iv, -12345);
    EXPECT_EQ(ri.ptr, s1 + 6);

    uint64_t uv = 0;
    const char *s2 = "ff10";
    auto ru = std::from_chars(s2, s2 + 4, uv, 16);
    EXPECT_TRUE(bool(ru));
    EXPECT_EQ(uv, uint64_t(0xff10));

    int ov = 0;
    const char *s3 = "99999999999999999999";
    auto ro = std::from_chars(s3, s3 + 20, ov);
    EXPECT_FALSE(bool(ro));
    EXPECT_EQ(ro.ec, std::errc::result_out_of_range);

    const char *s4 = "+42";
    EXPECT_FALSE(bool(std::from_chars(s4, s4 + 3, iv)));

    // Float/double Clinger fast path + fallback parity
    const char *fstrs[] = {"0", "-0", "-0.0", "1", "3.1415926", "1.25e-8", "-9.5e10",
                           "12345678901234567890.5", "1e-30", "1e25", "0.000000123",
                           "9007199254740991", "0.123456789012345", "1.5e22", "1.5e-22"};
    for (const char *fs : fstrs) {
        size_t len = strlen(fs);
        double dv = 0.0;
        auto rd = std::from_chars(fs, fs + len, dv);
        ASSERT_TRUE(bool(rd));
        EXPECT_EQ(rd.ptr, fs + len);
        double dref = c_strtod(fs, nullptr);
        uint64_t db, drb;
        memcpy(&db, &dv, 8);
        memcpy(&drb, &dref, 8);
        EXPECT_EQ(db, drb);

        float fv = 0.f;
        auto rf = std::from_chars(fs, fs + len, fv);
        ASSERT_TRUE(bool(rf));
        EXPECT_EQ(rf.ptr, fs + len);
        float fref = c_strtof(fs, nullptr);
        uint32_t fb, frb;
        memcpy(&fb, &fv, 4);
        memcpy(&frb, &fref, 4);
        EXPECT_EQ(fb, frb);
    }

    // Trivially-copyable vector grow/copy/assign/insert/erase
    std::vector<int> v;
    for (int i = 0; i < 64; ++i) v.push_back(i);
    std::vector<int> vcopy = v;
    EXPECT_EQ(vcopy.size(), size_t(64));
    vcopy.insert(vcopy.begin() + 5, 999);
    EXPECT_EQ(vcopy[5], 999);
    EXPECT_EQ(vcopy[6], 5);
    vcopy.erase(vcopy.begin() + 5);
    EXPECT_EQ(vcopy[5], 5);
    vcopy.erase(vcopy.begin() + 10, vcopy.begin() + 20);
    EXPECT_EQ(vcopy.size(), size_t(54));
    EXPECT_EQ(vcopy[10], 20);
    int raw[4] = {7, 8, 9, 10};
    vcopy.assign(raw, raw + 4);
    EXPECT_EQ(vcopy.size(), size_t(4));
    EXPECT_EQ(vcopy[3], 10);

    // unordered_map single-lookup operator[]
    std::unordered_map<int, int> mp;
    for (int i = 0; i < 200; ++i) mp[i] += i * 2;
    for (int i = 0; i < 200; ++i) EXPECT_EQ(mp[i], i * 2);
    EXPECT_EQ(mp.size(), size_t(200));

    // sort, nth_element, stable_sort with heavy duplicates
    std::vector<int> dup(256);
    for (int i = 0; i < 256; ++i) dup[i] = (i * 37) % 5;
    std::vector<int> sdup = dup;
    std::sort(sdup.begin(), sdup.end());
    EXPECT_TRUE(std::is_sorted(sdup.begin(), sdup.end()));
    std::vector<int> ndup = dup;
    std::nth_element(ndup.begin(), ndup.begin() + 100, ndup.end());
    EXPECT_EQ(ndup[100], sdup[100]);
    std::vector<std::pair<int, int>> st(128);
    for (int i = 0; i < 128; ++i) st[i] = {(i * 13) % 7, i};
    std::stable_sort(st.begin(), st.end(),
                     [](const auto &a, const auto &b) { return a.first < b.first; });
    for (size_t i = 1; i < st.size(); ++i) {
        EXPECT_LE(st[i - 1].first, st[i].first);
        if (st[i - 1].first == st[i].first)
            EXPECT_LT(st[i - 1].second, st[i].second);
    }
}

// ============================================================================
// ISS-71 / ISS-72 / ISS-73 Regression Tests
// ============================================================================

alignas(64) thread_local int tl_overaligned[16] = {7, 11, 13, 17};

TEST(ZstdRuntime, Iss71RwLockStressAndOveralignedTls) {
    // Over-aligned TLS must be 64-byte aligned on main and spawned threads
    EXPECT_EQ(reinterpret_cast<uintptr_t>(tl_overaligned) % 64, size_t(0));
    EXPECT_EQ(tl_overaligned[0], 7);
    EXPECT_EQ(tl_overaligned[3], 17);

    std::shared_mutex rw;
    int shared_state = 0;
    std::atomic<int> reads_ok{0};
    std::vector<std::thread> ts;
    for (int t = 0; t < 8; ++t) {
        ts.emplace_back([t, &rw, &shared_state, &reads_ok]() {
            EXPECT_EQ(reinterpret_cast<uintptr_t>(tl_overaligned) % 64, size_t(0));
            EXPECT_EQ(tl_overaligned[0], 7);
            tl_overaligned[0] = 100 + t;
            for (int i = 0; i < 400; ++i) {
                if ((i + t) % 5 == 0) {
                    rw.lock();
                    ++shared_state;
                    rw.unlock();
                } else {
                    std::shared_lock<std::shared_mutex> sl(rw);
                    if (shared_state >= 0) reads_ok.fetch_add(1, std::memory_order_relaxed);
                }
            }
            EXPECT_EQ(tl_overaligned[0], 100 + t);
        });
    }
    for (auto &th : ts) th.join();
    EXPECT_EQ(shared_state, 8 * 80);
    EXPECT_GT(reads_ok.load(), 0);
}

TEST(ZstdContainers, Iss72SelfAliasOverAlignDequeReentrancy) {
    // 1. vector::emplace_back self-reference across reallocation
    std::vector<std::string> vs;
    vs.emplace_back("long_heap_string_for_uaf_check_0123456789");
    for (int i = 0; i < 32; ++i)
        vs.emplace_back(vs[0]);
    for (const auto &s : vs)
        EXPECT_EQ(s, std::string("long_heap_string_for_uaf_check_0123456789"));

    // 2. vector range insert self-reference (both trivial and non-trivial)
    std::vector<int> vi = {1, 2, 3, 4};
    vi.insert(vi.begin() + 2, vi.begin(), vi.end());
    std::vector<int> vi_exp = {1, 2, 1, 2, 3, 4, 3, 4};
    EXPECT_EQ(vi, vi_exp);

    std::vector<std::string> vs2 = {"aa_long_string_12345", "bb_long_string_67890"};
    vs2.insert(vs2.begin() + 1, vs2.begin(), vs2.end());
    ASSERT_EQ(vs2.size(), size_t(4));
    EXPECT_EQ(vs2[0], std::string("aa_long_string_12345"));
    EXPECT_EQ(vs2[1], std::string("aa_long_string_12345"));
    EXPECT_EQ(vs2[2], std::string("bb_long_string_67890"));
    EXPECT_EQ(vs2[3], std::string("bb_long_string_67890"));

    // 3. stable_sort on over-aligned (alignas(64)) elements
    struct alignas(64) AlignedItem {
        int key;
        int order;
        AlignedItem() : key(0), order(0) {}
        AlignedItem(int k, int o) : key(k), order(o) {
            EXPECT_EQ(reinterpret_cast<uintptr_t>(this) % 64, size_t(0));
        }
        AlignedItem(AlignedItem &&o) noexcept : key(o.key), order(o.order) {
            EXPECT_EQ(reinterpret_cast<uintptr_t>(this) % 64, size_t(0));
        }
        AlignedItem &operator=(AlignedItem &&o) noexcept {
            key = o.key; order = o.order; return *this;
        }
    };
    std::vector<AlignedItem> oa;
    oa.reserve(64);
    for (int i = 0; i < 64; ++i) oa.emplace_back((i * 17) % 5, i);
    std::stable_sort(oa.begin(), oa.end(),
                     [](const AlignedItem &a, const AlignedItem &b) { return a.key < b.key; });
    for (size_t i = 1; i < oa.size(); ++i) {
        EXPECT_LE(oa[i - 1].key, oa[i].key);
        if (oa[i - 1].key == oa[i].key)
            EXPECT_LT(oa[i - 1].order, oa[i].order);
    }

    // 4. deque FIFO churn must not leak chunks
    std::deque<int> dq;
    for (int i = 0; i < 5000; ++i) {
        dq.push_back(i);
        if (dq.size() > 32) {
            EXPECT_EQ(dq.front(), i - 32);
            dq.pop_front();
        }
    }
    EXPECT_EQ(dq.size(), size_t(32));

    // 5. string self-insert and self-iterator assign
    std::string s = "abcdef0123456789_heap_backed";
    s.insert(3, s);
    EXPECT_EQ(s.substr(0, 6), std::string("abcabc"));
    std::string s2 = "hello_world_long_string_check";
    s2.assign(s2.begin() + 6, s2.begin() + 11);
    EXPECT_EQ(s2, std::string("world"));

    // 6. functional::operator= and shared_ptr::reset reentrancy
    struct SelfReset {
        std::shared_ptr<SelfReset> *owner = nullptr;
        int *dtor_count = nullptr;
        ~SelfReset() {
            ++(*dtor_count);
            if (owner) owner->reset();
        }
    };
    int sp_dtors = 0;
    std::shared_ptr<SelfReset> sp(new SelfReset());
    sp->owner = &sp;
    sp->dtor_count = &sp_dtors;
    sp.reset();
    EXPECT_EQ(sp_dtors, 1);

    int fn_dtors = 0;
    std::function<void()> f;
    struct FnGuard {
        std::function<void()> *owner;
        int *cnt;
        ~FnGuard() { ++(*cnt); if (owner) *owner = nullptr; }
    };
    auto fg = std::make_shared<FnGuard>();
    fg->owner = &f;
    fg->cnt = &fn_dtors;
    f = [fg]() {};
    fg.reset();
    f = nullptr;
    EXPECT_EQ(fn_dtors, 1);
}

TEST(ZstdRuntime, Iss73CallOnceThreadIdDetachFutureWaitFor) {
    // 1. Nested call_once on distinct flags + multi-threaded contention with distinct callables
    std::once_flag outer_flag, inner_flag;
    std::atomic<int> outer_runs{0}, inner_runs{0};
    std::vector<std::thread> ts;
    for (int i = 0; i < 8; ++i) {
        if (i % 2 == 0) {
            ts.emplace_back([&]() {
                std::call_once(outer_flag, [&]() {
                    outer_runs.fetch_add(1);
                    std::call_once(inner_flag, [&]() { inner_runs.fetch_add(1); });
                });
            });
        } else {
            ts.emplace_back([&]() {
                std::call_once(outer_flag, [&]() { outer_runs.fetch_add(10); });
            });
        }
    }
    for (auto &th : ts) th.join();
    EXPECT_TRUE(outer_runs.load() == 1 || outer_runs.load() == 10);
    if (outer_runs.load() == 1) EXPECT_EQ(inner_runs.load(), 1);

    // 2. thread::get_id() matches this_thread::get_id() and differs across threads
    std::thread::id child_seen_id;
    std::thread t1([&]() {
        child_seen_id = std::this_thread::get_id();
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    });
    std::thread::id parent_seen_id = t1.get_id();
    EXPECT_NE(parent_seen_id, std::thread::id());
    EXPECT_NE(parent_seen_id, std::this_thread::get_id());
    t1.join();
    EXPECT_EQ(parent_seen_id, child_seen_id);
    EXPECT_EQ(t1.get_id(), std::thread::id());

    // 3. thread::detach reaps cleanly across repeated spawns
    std::atomic<int> detached_done{0};
    for (int i = 0; i < 8; ++i) {
        std::thread dt([&detached_done]() {
            detached_done.fetch_add(1, std::memory_order_release);
        });
        dt.detach();
    }
    for (int spin = 0; spin < 2000 && detached_done.load(std::memory_order_acquire) < 8; ++spin)
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    EXPECT_EQ(detached_done.load(), 8);

    // 4. future::operator=(future&&) over live joinable async future must not abort
    auto f1 = std::async(std::launch::async, []() {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        return 111;
    });
    auto f2 = std::async(std::launch::async, []() { return 222; });
    f1 = std::move(f2);
    EXPECT_EQ(f1.get(), 222);

    auto fv1 = std::async(std::launch::async, []() {
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
    });
    auto fv2 = std::async(std::launch::async, []() {});
    fv1 = std::move(fv2);
    fv1.get();

    // 5. condition_variable::wait_for waits the requested duration before timing out
    std::mutex cm;
    std::condition_variable cv;
    auto t0 = std::chrono::steady_clock::now();
    {
        std::unique_lock<std::mutex> lk(cm);
        auto st = cv.wait_for(lk, std::chrono::milliseconds(20));
        EXPECT_EQ(st, std::cv_status::timeout);
    }
    auto elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - t0).count();
    EXPECT_GE(elapsed_ms, 15);

    // ISS-76: fast_sincosf(-0.0f) sign preservation
    {
        float sn = 1.0f, cs = 0.0f;
        c_fast_sincosf(-0.0f, &sn, &cs);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, sn), 0x80000000u);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, cs), 0x3f800000u);
    }

    // ISS-77: dynamic page size is power of two >= 4096
    {
        size_t ps = sys_page_size();
        EXPECT_TRUE(ps >= 4096u && (ps & (ps - 1u)) == 0);
    }

    // ISS-78: INFINITY case-insensitivity & single-rounded c_strtof
    {
        const char *end = nullptr;
        double inf_u = c_strtod("INFINITY", &end);
        EXPECT_TRUE(c_isinf(inf_u) && inf_u > 0.0 && end && *end == '\0');
        double inf_m = c_strtod("-Infinity", &end);
        EXPECT_TRUE(c_isinf(inf_m) && inf_m < 0.0 && end && *end == '\0');
        float f_below = c_strtof("1.000000178813934326171874", &end);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, f_below), 0x3f800001u);
        float f_tie = c_strtof("1.000000178813934326171875", &end);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, f_tie), 0x3f800002u);
        float f_above = c_strtof("1.000000178813934326171876", &end);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, f_above), 0x3f800002u);
        float f_even_tie = c_strtof("1.000000059604644775390625", &end);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, f_even_tie), 0x3f800000u);
        float f_even_up = c_strtof("1.000000059604644775390625000000000001", &end);
        EXPECT_EQ(__builtin_bit_cast(uint32_t, f_even_up), 0x3f800001u);
    }
}

struct Iss90Counted {
    static inline int default_ctors = 0;
    static inline int value_ctors = 0;
    static inline int copies = 0;
    static inline int moves = 0;
    int v = 0;
    Iss90Counted() { ++default_ctors; }
    explicit Iss90Counted(int x) : v(x) { ++value_ctors; }
    Iss90Counted(const Iss90Counted &o) : v(o.v) { ++copies; }
    Iss90Counted(Iss90Counted &&o) noexcept : v(o.v) { ++moves; }
    Iss90Counted &operator=(const Iss90Counted &o) { v = o.v; return *this; }
    Iss90Counted &operator=(Iss90Counted &&o) noexcept { v = o.v; return *this; }
};

TEST(ZstdContainers, Iss90UnorderedMapZeroWaste) {
    using Counted = Iss90Counted;
    Counted::default_ctors = Counted::value_ctors = Counted::copies = Counted::moves = 0;

    std::unordered_map<int, Counted> m;
    // Miss via operator[] default-constructs V in place with 0 moves/copies.
    m[1].v = 42;
    EXPECT_EQ(Counted::default_ctors, 1);
    EXPECT_EQ(Counted::copies, 0);
    EXPECT_EQ(Counted::moves, 0);
    EXPECT_EQ(m[1].v, 42);
    // Hit via operator[] must not construct any temporary V().
    EXPECT_EQ(Counted::default_ctors, 1);
    EXPECT_EQ(Counted::copies, 0);
    EXPECT_EQ(Counted::moves, 0);

    // Duplicate emplace(k, arg) must not construct V or copy/move on hit.
    auto [it1, ins1] = m.emplace(1, 99);
    EXPECT_FALSE(ins1);
    EXPECT_EQ(it1->second.v, 42);
    EXPECT_EQ(Counted::value_ctors, 0);

    // Fresh emplace(k, arg) constructs V once in place.
    auto [it2, ins2] = m.emplace(2, 77);
    EXPECT_TRUE(ins2);
    EXPECT_EQ(it2->second.v, 77);
    EXPECT_EQ(Counted::value_ctors, 1);
    EXPECT_EQ(Counted::copies, 0);

    // Duplicate insert(pair) must not copy V into a temporary Node.
    std::pair<const int, Counted> existing(2, Counted(10));
    int copies_before = Counted::copies;
    int moves_before = Counted::moves;
    auto [it3, ins3] = m.insert(existing);
    EXPECT_FALSE(ins3);
    EXPECT_EQ(it3->second.v, 77);
    EXPECT_EQ(Counted::copies, copies_before);
    EXPECT_EQ(Counted::moves, moves_before);

    // Non-movable mapped type works with operator[] in-place default construction.
    std::unordered_map<int, std::mutex> mm;
    mm[5].lock();
    mm[5].unlock();
    EXPECT_EQ(mm.size(), size_t(1));
}

TEST(ZstdRuntime, Iss92CrossTargetAndStreamGuards) {
    // 1. ostream::operator<<(double) > 64 chars (no stack over-read)
    {
        std::ostringstream oss;
        oss << std::fixed << 1e100;
        EXPECT_GT(oss.str().size(), size_t(100));
    }

    // The test runner uses the build directory as its working directory.
    // Keep concurrent runs separate and remove the file after the streams close.
    struct StreamFixture {
        std::string path = "cpp_iss92_" + std::to_string(getpid()) + ".tmp";
        ~StreamFixture() { unlink(path.c_str()); }
    } fixture;
    const char *tmp = fixture.path.c_str();

    // 2. istream::getline preserves last line without trailing newline
    {
        FILE *wf = fopen(tmp, "wb");
        ASSERT_NE(wf, nullptr);
        if (!wf) return;
        const char *payload = "first\nsecond_no_nl";
        EXPECT_EQ(fwrite(payload, 1, strlen(payload), wf), strlen(payload));
        fclose(wf);

        std::ifstream ifs(tmp);
        std::vector<std::string> lines;
        std::string line;
        while (std::getline(ifs, line)) lines.push_back(line);
        ASSERT_EQ(lines.size(), size_t(2));
        if (lines.size() != 2) return;
        EXPECT_EQ(lines[0], "first");
        EXPECT_EQ(lines[1], "second_no_nl");
    }

    // 3. Stream-based vfscanf handles multi-point lines, 1-float lines, and inline '#'
    {
        FILE *wf = fopen(tmp, "wb");
        ASSERT_NE(wf, nullptr);
        if (!wf) return;
        fputs("0.1 0.2 0.3 0.4#comment\n0.5\n0.6\n", wf);
        fclose(wf);

        FILE *rf = fopen(tmp, "rb");
        ASSERT_NE(rf, nullptr);
        if (!rf) return;
        float a = 0, b = 0, c = 0, d = 0, e = 0, f = 0;
        EXPECT_EQ(fscanf(rf, "%f %f", &a, &b), 2);
        EXPECT_EQ(fscanf(rf, "%f %f", &c, &d), 2);
        EXPECT_EQ(fgetc(rf), '#');
        int ch;
        while ((ch = fgetc(rf)) != EOF && ch != '\n') {}
        EXPECT_EQ(fscanf(rf, "%f %f", &e, &f), 2);
        EXPECT_NEAR(a, 0.1f, 1e-6f);
        EXPECT_NEAR(d, 0.4f, 1e-6f);
        EXPECT_NEAR(e, 0.5f, 1e-6f);
        EXPECT_NEAR(f, 0.6f, 1e-6f);
        fclose(rf);
    }

    // 4. CppFile "r+" read->tell->seek->write does not corrupt or write back read buffer
    {
        FILE *wf = fopen(tmp, "wb");
        ASSERT_NE(wf, nullptr);
        if (!wf) return;
        fputs("ABCDEFGH", wf);
        fclose(wf);

        FILE *rw = fopen(tmp, "r+b");
        ASSERT_NE(rw, nullptr);
        if (!rw) return;
        char b2[3] = {};
        EXPECT_EQ(fread(b2, 1, 2, rw), size_t(2));
        EXPECT_EQ(ftello(rw), int64_t(2));
        EXPECT_EQ(fseeko(rw, 4, SEEK_SET), 0);
        EXPECT_EQ(fwrite("ZZ", 1, 2, rw), size_t(2));
        fclose(rw);

        FILE *rf = fopen(tmp, "rb");
        ASSERT_NE(rf, nullptr);
        if (!rf) return;
        char got[9] = {};
        EXPECT_EQ(fread(got, 1, 8, rf), size_t(8));
        fclose(rf);
        EXPECT_STREQ(got, "ABCDZZGH");
    }

    // 5. from_chars float/double overflow returns result_out_of_range
    {
        double dv = 0.0;
        const char *big = "1e500";
        auto rd = std::from_chars(big, big + 5, dv);
        EXPECT_EQ(rd.ec, std::errc::result_out_of_range);

        float fv = 0.0f;
        const char *bigf = "1e100";
        auto rf = std::from_chars(bigf, bigf + 5, fv);
        EXPECT_EQ(rf.ec, std::errc::result_out_of_range);
    }

    // 6. asinh(-1e9) and acosh(1e200) do not cancel or overflow
    EXPECT_TRUE(std::isfinite(std::asinh(-1e9)));
    EXPECT_NEAR(std::asinh(-1e9), -std::asinh(1e9), 1e-12);
    EXPECT_TRUE(std::isfinite(std::acosh(1e200)));

    // 7. condition_variable::wait_for(lk, dur, pred) compiles & honors time_point >=
    {
        std::mutex mu;
        std::condition_variable cv;
        std::unique_lock<std::mutex> lk(mu);
        bool ready = false;
        EXPECT_FALSE(cv.wait_for(lk, std::chrono::milliseconds(1), [&] { return ready; }));
        ready = true;
        EXPECT_TRUE(cv.wait_for(lk, std::chrono::milliseconds(1), [&] { return ready; }));
    }

    // 8. numeric_limits<char>::digits matches CHAR_MIN signedness
    EXPECT_EQ(std::numeric_limits<char>::digits, (CHAR_MIN < 0 ? 7 : 8));
}

TEST(ZstdRuntime, PortalTangent) {
    // The portal projection visits these 16-wide texel centers in both axes.
    // The arguments are rounded to the selected precision before taking tan.
    constexpr double pi = 0x1.921fb54442d18p+1;
    constexpr float pif = float(pi);
    EXPECT_EQ(c_tanf(10.5f / 16 * pif - pif / 2), 0x1.11ab76p-1f);
    EXPECT_EQ(c_tan(9.5 / 16 * pi - pi / 2), 0x1.36a08355c63d9p-2);
    EXPECT_EQ(c_tan(12.5 / 16 * pi - pi / 2), 0x1.37efd8d87607fp+0);
    EXPECT_EQ(c_tanf(-0x1.7f2fa4p-1f), -0x1.db759ap-1f);
    EXPECT_EQ(c_tanf(0x1.a81784p-1f), 0x1.16f7b2p+0f);

    // MPFR references close to a pole and after large-angle reduction.
    EXPECT_EQ(c_tanf(pif / 2), -0x1.5d1494p+24f);
    EXPECT_EQ(c_tan(pi / 2), 0x1.d02967c31cdb5p+53);
    EXPECT_EQ(c_tanf(-0x1p+100f), 0x1.c86fcp+0f);
    EXPECT_EQ(c_tan(-0x1p+950), -0x1.26720e2c5f6bep+0);
    EXPECT_EQ(f32_to_u32(c_tanf(-0.f)), f32_to_u32(-0.f));
    EXPECT_EQ(f64_to_u64(c_tan(-0.)), f64_to_u64(-0.));
    EXPECT_TRUE(c_isnanf(c_tanf(std::numeric_limits<float>::infinity())));
    EXPECT_TRUE(c_isnan(c_tan(-std::numeric_limits<double>::infinity())));
}

TEST(ZstdRuntime, HairHyperbolicFunctions) {
    // The hair model with beta_m = 0.5 caches sinh(1 / v) at these two
    // arguments. Compare with the correctly rounded binary32 values.
    EXPECT_EQ(c_sinhf(0x1.8f8cfp+1f), 0x1.6a2d28p+3f);
    EXPECT_EQ(c_sinhf(0x1.8f8cfp-1f), 0x1.b95b42p-1f);
    EXPECT_EQ(c_sinhf(-0.0625f), -0x1.002aacp-4f);
    EXPECT_EQ(c_coshf(0.1875f), 0x1.048362p+0f);
    EXPECT_EQ(c_expm1f(-0.375f), -0x1.40373ep-2f);
    EXPECT_EQ(c_expm1f(1.f), 0x1.b7e152p+0f);

    // exp(89) overflows binary32 while exp(89) / 2 still fits.
    EXPECT_EQ(c_sinhf(-89.f), -0x1.51c2ccp+127f);
    EXPECT_EQ(c_coshf(89.f), 0x1.51c2ccp+127f);
    EXPECT_TRUE(c_isinff(c_expm1f(89.f)));
    EXPECT_EQ(c_expm1f(-std::numeric_limits<float>::infinity()), -1.f);
    EXPECT_TRUE(c_isnanf(c_sinhf(std::numeric_limits<float>::quiet_NaN())));
    EXPECT_EQ(f32_to_u32(c_sinhf(-0.f)), f32_to_u32(-0.f));
    EXPECT_EQ(f32_to_u32(c_expm1f(-0.f)), f32_to_u32(-0.f));
}

TEST(ZstdRuntime, TangentNearPiOverFour) {
    // MPFR, rounded to binary32. The portal's projection has a separate
    // rounding rule in this interval. Keep the general tangent accurate.
    EXPECT_EQ(c_tanf(-0x1.922ddcp-1f), -0x1.000e28p+0f);
    EXPECT_EQ(c_tanf(0x1.922fb4p-1f), 0x1.001p+0f);
}

TEST(ZstdRuntime, GeometryTieOrder) {
    // The CPU reference's permutation matters when two faces share a ray hit.
    auto tied = [](int, int) { return false; };
    int ids[17];
    for (int i = 0; i < 17; ++i) ids[i] = i;
    std::sort(ids, ids + 16, tied);
    for (int i = 0; i < 16; ++i) EXPECT_EQ(ids[i], i);
    std::sort(ids, ids + 17, tied);
    const int order[] = {8, 16, 15, 14, 13, 12, 11, 10, 9, 0, 7, 6, 5, 4, 3, 2, 1};
    for (int i = 0; i < 17; ++i) EXPECT_EQ(ids[i], order[i]);

    int faces[] = {0, 1, 2, 3};
    auto centroid = [](int x) { return x < 2 ? 0 : x + 2; };
    auto less = [&](int a, int b) { return centroid(a) < centroid(b); };
    std::nth_element(faces, faces + 1, faces + 3, less);
    EXPECT_EQ(faces[0], 0);
    std::nth_element(faces, faces + 2, faces + 4, less);
    EXPECT_EQ(faces[0], 1);
    EXPECT_EQ(faces[1], 0);

    auto even = [](int x) { return x % 2 == 0; };
    int roots[] = {1, 2, 3, 4, 5, 6};
    EXPECT_EQ(std::partition(roots, roots + 6, even), roots + 3);
    const int split[] = {6, 2, 4, 3, 5, 1};
    for (int i = 0; i < 6; ++i) EXPECT_EQ(roots[i], split[i]);
    std::list<int> chain;
    for (int i = 1; i <= 6; ++i) chain.push_back(i);
    auto cut = std::partition(chain.begin(), chain.end(), even);
    EXPECT_EQ(std::distance(chain.begin(), cut), 3);
    for (auto it = chain.begin(); it != cut; ++it) EXPECT_TRUE(even(*it));
    for (auto it = cut; it != chain.end(); ++it) EXPECT_FALSE(even(*it));
}

TEST(ZstdRuntime, SelectionBoundaries) {
    // Mirrored keys force the depth-limited heap paths in both algorithms.
    int ids[121];
    for (int i = 0; i < 121; ++i) ids[i] = i;
    auto mirror = [](int n) {
        return [=](int a, int b) { return std::min(a, n - 1 - a) < std::min(b, n - 1 - b); };
    };
    std::nth_element(ids, ids + 43, ids + 57, mirror(57));
    EXPECT_EQ(ids[42], 35);
    EXPECT_EQ(ids[43], 21);
    for (int i = 0; i < 57; ++i) ids[i] = i;
    std::sort(ids, ids + 121, mirror(121));
    for (int i = 1; i < 121; ++i) EXPECT_FALSE(mirror(121)(ids[i], ids[i - 1]));
    EXPECT_EQ(ids[92], 74);
    EXPECT_EQ(ids[93], 46);

    auto less = [](const auto &a, const auto &b) { return *a < *b; };
    for (int n : {0, 1, 2, 3, 4, 13, 16, 17, 67}) {
        std::deque<std::unique_ptr<int>> values;
        for (int i = n; i > 0; --i) values.push_back(std::make_unique<int>(i - 1));
        auto begin = values.begin(), end = values.end();
        std::nth_element(begin, end, end, less);
        if (n) EXPECT_EQ(*values[0], n - 1);
        auto mid = std::partition(begin, end, [=](const auto &p) { return *p < n / 2; });
        EXPECT_EQ(mid - begin, n / 2);
        std::nth_element(begin, mid, end, less);
        if (n) EXPECT_EQ(**mid, n / 2);
        std::sort(begin, end, less);
        for (int i = 0; i < n; ++i) EXPECT_EQ(*values[i], i);
    }
}

int main(int argc, char **argv) {
    testing::InitGoogleTest(&argc, argv);
    const char *filter = testing::_cpp_get_filter(argc, argv);
    return testing::_cpp_run_tests(filter);
}
