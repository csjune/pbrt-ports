// cpp/tests/test_zstd.cpp — Checkpoint A test for Zero-CRT C++20 runtime & freestanding zstd headers.
#include <gtest/gtest.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <bit>
#include <charconv>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <deque>
#include <fstream>
#include <functional>
#include <future>
#include <iostream>
#include <list>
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

int main(int argc, char **argv) {
    testing::InitGoogleTest(&argc, argv);
    const char *filter = testing::_cpp_get_filter(argc, argv);
    return testing::_cpp_run_tests(filter);
}
