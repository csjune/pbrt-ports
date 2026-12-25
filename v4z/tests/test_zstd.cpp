// v4z/tests/test_zstd.cpp — Checkpoint A test for Zero-CRT C++20 runtime & freestanding zstd headers.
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

struct GlobalCtorProbe {
    int magic;
    std::string label;
    GlobalCtorProbe() : magic(0x56345a), label("v4z-init-array-ok") {}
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
    EXPECT_EQ(g_probe.magic, 0x56345a);
    EXPECT_EQ(g_probe.label, std::string("v4z-init-array-ok"));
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
    s += " world from v4z zero-crt!";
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

int main(int argc, char **argv) {
    testing::InitGoogleTest(&argc, argv);
    const char *filter = testing::_v4z_get_filter(argc, argv);
    return testing::_v4z_run_tests(filter);
}
