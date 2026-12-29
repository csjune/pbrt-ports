// cpp/src/zstd/gtest/gtest.h — Minimal Zero-CRT gtest runner supporting all v4o test macros.
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <cmath>
#include <vector>
#include <string>
#include <string_view>
#include <functional>
#include <memory>
#include <ostream>
#include <sstream>

namespace testing {

struct TestResult {
    bool failed = false, fatal = false;
    std::string *capture = nullptr;
    void fail(const char *file, int line, bool isFatal, const std::string &msg) {
        failed = true;
        fatal |= isFatal;
        if (capture)
            *capture += msg + "\n";
        else
            fprintf(stderr, "%s:%d: Failure\n  %s\n", file, line, msg.c_str());
    }
};

inline TestResult &current_result() {
    static TestResult r;
    return r;
}

class Test {
public:
    virtual ~Test() = default;
    virtual void SetUp() {}
    virtual void TearDown() {}
    virtual void TestBody() = 0;
    void Run() {
        SetUp();
        if (!current_result().fatal) TestBody();
        TearDown();
    }
};

struct TestCaseInfo {
    std::string suite;
    std::string name;
    std::function<Test *()> factory;
};

inline std::vector<TestCaseInfo> &registry() {
    static std::vector<TestCaseInfo> r;
    return r;
}

inline bool RegisterTest(const char *suite, const char *name, std::function<Test *()> factory) {
    registry().push_back({suite, name, std::move(factory)});
    return true;
}

inline std::vector<std::function<void()>> &lazy_instantiators() {
    static std::vector<std::function<void()>> v;
    return v;
}

template <typename T>
class TestWithParam : public Test {
protected:
    const T *_param = nullptr;
public:
    using ParamType = T;
    const T &GetParam() const { return *_param; }
    void SetParam(const T *p) { _param = p; }
    static std::vector<std::pair<const char *, TestWithParam<T> *(*)()>> &_cpp_param_tests() {
        static std::vector<std::pair<const char *, TestWithParam<T> *(*)()>> v;
        return v;
    }
};

template <typename C>
inline auto ValuesIn(const C &c) { return c; }

inline bool _match_pattern(const char *full, std::string_view pattern) {
    const char *s = full, *retry = nullptr;
    size_t pos = 0, star = 0;
    while (*s) {
        if (pos < pattern.size() && pattern[pos] == '*') {
            star = ++pos;
            retry = s;
        } else if (pos < pattern.size() && (pattern[pos] == *s || pattern[pos] == '?')) {
            ++pos;
            ++s;
        } else if (retry) {
            pos = star;
            s = ++retry;
        } else {
            return false;
        }
    }
    while (pos < pattern.size() && pattern[pos] == '*') ++pos;
    return pos == pattern.size();
}

inline bool _match_any(const char *full, std::string_view patterns) {
    while (!patterns.empty()) {
        size_t end = patterns.find(':');
        if (_match_pattern(full, patterns.substr(0, end))) return true;
        if (end == std::string_view::npos) break;
        patterns.remove_prefix(end + 1);
    }
    return false;
}

inline bool _match_filter(const char *full, const char *filter) {
    if (!filter || !filter[0]) return true;
    // GoogleTest accepts a colon-separated include list and optional exclusions.
    std::string_view patterns(filter);
    size_t minus = patterns.find('-');
    if (minus == std::string_view::npos) return _match_any(full, patterns);
    return (minus == 0 || _match_any(full, patterns.substr(0, minus))) &&
           !_match_any(full, patterns.substr(minus + 1));
}

inline bool &_cpp_list_tests() {
    static bool list = false;
    return list;
}

inline std::string &_cpp_saved_filter() {
    static std::string f;
    return f;
}

// The build driver replays each expectation in its own process. A direct
// run reports deferred checks so an unexecuted death test is visible.
inline int _cpp_death_target = 0;
inline int _cpp_death_index = 0;
inline const char *_cpp_test_name = nullptr;

inline bool _cpp_expect_death(const char *pattern) {
    int index = ++_cpp_death_index;
    if (_cpp_death_target == 0)
        printf("[ DEFERRED ] %s\t%d\t%s\n", _cpp_test_name, index, pattern);
    if (_cpp_death_target != index) return false;
    fprintf(stderr, "[ DEATH ] %s #%d\n", _cpp_test_name, index);
    return true;
}

inline int InitGoogleTest(int *argc, char **argv) {
    constexpr char deathArg[] = "--gtest_cpp_death_case=";
    if (argc && argv) {
        for (int i = 1; i < *argc; ++i) {
            if (strncmp(argv[i], "--gtest_filter=", 15) == 0)
                _cpp_saved_filter() = argv[i] + 15;
            else if (strcmp(argv[i], "--gtest_list_tests") == 0)
                _cpp_list_tests() = true;
            else if (strncmp(argv[i], deathArg, sizeof(deathArg) - 1) == 0)
                _cpp_death_target = atoi(argv[i] + sizeof(deathArg) - 1);
        }
    }
    return 0;
}

inline const char *_cpp_get_filter(int argc, char **argv) {
    for (int i = 1; i < argc; ++i) {
        if (strncmp(argv[i], "--gtest_filter=", 15) == 0) return argv[i] + 15;
    }
    return nullptr;
}

inline int _cpp_run_tests(const char *filter = nullptr) {
    if (!filter && !_cpp_saved_filter().empty())
        filter = _cpp_saved_filter().c_str();
    static bool instantiated = false;
    if (!instantiated) {
        instantiated = true;
        for (auto &fn : lazy_instantiators()) fn();
    }
    // Preserve the last test name in CI logs even if the runner times out.
    const bool reportProgress = getenv("CI") != nullptr;
    int run = 0, passed = 0, failed = 0;
    const std::string *lastSuite = nullptr;
    for (const auto &tc : registry()) {
        std::string full = tc.suite + "." + tc.name;
        if (!_match_filter(full.c_str(), filter)) continue;
        if (_cpp_list_tests()) {
            if (!lastSuite || *lastSuite != tc.suite) {
                printf("%s.\n", tc.suite.c_str());
                lastSuite = &tc.suite;
            }
            printf("  %s\n", tc.name.c_str());
            continue;
        }
        ++run;
        if (reportProgress) fprintf(stderr, "[ RUN      ] %s\n", full.c_str());
        TestResult &res = current_result();
        res = {};
        _cpp_test_name = full.c_str();
        _cpp_death_index = 0;
        Test *t = tc.factory();
        // A helper called by the fixture constructor may have failed.
        if (!res.fatal) t->Run();
        delete t;
        _cpp_test_name = nullptr;
        if (res.failed) {
            ++failed;
            fprintf(stderr, "[  FAILED  ] %s\n", full.c_str());
        } else {
            ++passed;
        }
    }
    if (_cpp_list_tests()) return 0;
    printf("[==========] %d tests ran: %d passed, %d failed\n", run, passed, failed);
    return failed == 0 ? 0 : 1;
}

inline int RUN_ALL_TESTS() { return _cpp_run_tests(nullptr); }

struct _AssertStream {
    std::ostringstream os;
    template <typename T> _AssertStream &operator<<(const T &v) { os << v; return *this; }
    _AssertStream &operator<<(std::ostream &(*m)(std::ostream &)) { os << m; return *this; }
};

// Assignment binds after all streamed diagnostics and returns void, so
// a failed ASSERT can return from the enclosing function without exceptions.
struct _AssertFailure {
    const char *file;
    int line;
    bool fatal;
    const char *expr;
    void operator=(const _AssertStream &msg) const {
        std::string detail = msg.os.str();
        std::string text = expr;
        if (!detail.empty()) text += "\n  " + detail;
        current_result().fail(file, line, fatal, text);
    }
};

template <typename A, typename B>
inline bool _eq_val(const A &a, const B &b) { return a == b; }
template <typename A, typename B>
inline bool _ne_val(const A &a, const B &b) { return a != b; }
template <typename A, typename B>
inline bool _lt_val(const A &a, const B &b) { return a < b; }
template <typename A, typename B>
inline bool _le_val(const A &a, const B &b) { return a <= b; }
template <typename A, typename B>
inline bool _gt_val(const A &a, const B &b) { return a > b; }
template <typename A, typename B>
inline bool _ge_val(const A &a, const B &b) { return a >= b; }

inline bool _float_eq(float a, float b) {
    if (std::isnan(a) || std::isnan(b)) return false;
    if (a == b) return true;
    int32_t ia = __builtin_bit_cast(int32_t, a);
    int32_t ib = __builtin_bit_cast(int32_t, b);
    if (ia < 0) ia = int32_t(0x80000000u - uint32_t(ia));
    if (ib < 0) ib = int32_t(0x80000000u - uint32_t(ib));
    int64_t d = int64_t(ia) - int64_t(ib);
    return (d < 0 ? -d : d) <= 4;
}

inline bool _double_eq(double a, double b) {
    if (std::isnan(a) || std::isnan(b)) return false;
    if (a == b) return true;
    int64_t ia = __builtin_bit_cast(int64_t, a);
    int64_t ib = __builtin_bit_cast(int64_t, b);
    if (ia < 0) ia = int64_t(0x8000000000000000ull - uint64_t(ia));
    if (ib < 0) ib = int64_t(0x8000000000000000ull - uint64_t(ib));
    uint64_t d = (ia > ib) ? (uint64_t(ia) - uint64_t(ib)) : (uint64_t(ib) - uint64_t(ia));
    return d <= 4;
}

template <typename A, typename B>
inline bool _near_val(A a, B b, double eps) {
    double d = double(a) - double(b);
    if (std::isnan(d)) return false;
    return (d < 0 ? -d : d) <= eps;
}

template <typename... Ts>
inline std::vector<typename std::common_type_t<Ts...>> Values(Ts... vs) {
    return { static_cast<typename std::common_type_t<Ts...>>(vs)... };
}

} // namespace testing

#define TEST(suite, name) \
    class _CppTest_##suite##_##name : public ::testing::Test { \
    public: \
        void TestBody() override; \
    }; \
    static bool _cpp_reg_##suite##_##name = ::testing::RegisterTest( \
        #suite, #name, []() -> ::testing::Test * { return new _CppTest_##suite##_##name(); }); \
    void _CppTest_##suite##_##name::TestBody()

#define TEST_F(fixture, name) \
    class _CppTest_##fixture##_##name : public fixture { \
    public: \
        void TestBody() override; \
    }; \
    static bool _cpp_reg_##fixture##_##name = ::testing::RegisterTest( \
        #fixture, #name, []() -> ::testing::Test * { return new _CppTest_##fixture##_##name(); }); \
    void _CppTest_##fixture##_##name::TestBody()

#define TEST_P(suite, name) \
    class _CppTestP_##suite##_##name : public suite { \
    public: \
        void TestBody() override; \
    }; \
    static bool _cpp_regp_##suite##_##name = []() { \
        suite::_cpp_param_tests().push_back( \
            {#name, []() -> ::testing::TestWithParam<suite::ParamType> * { \
                return new _CppTestP_##suite##_##name(); \
            }}); \
        return true; \
    }(); \
    void _CppTestP_##suite##_##name::TestBody()

#define INSTANTIATE_TEST_CASE_P(prefix, suite, gen) \
    static bool _cpp_instp_##prefix##_##suite = []() { \
        ::testing::lazy_instantiators().push_back([]() { \
            auto _vals = std::make_shared<decltype(gen)>(gen); \
            for (size_t _i = 0; _i < _vals->size(); ++_i) { \
                for (const auto &_pt : suite::_cpp_param_tests()) { \
                    std::string _nm = std::string(_pt.first) + "/" + std::to_string(_i); \
                    const auto *_p = &(*_vals)[_i]; \
                    auto _fac = _pt.second; \
                    ::testing::RegisterTest(#prefix "/" #suite, _nm.c_str(), \
                        [_fac, _p, _vals]() -> ::testing::Test * { \
                            auto *_t = _fac(); \
                            _t->SetParam(_p); \
                            return _t; \
                        }); \
                } \
            } \
        }); \
        return true; \
    }()

#define INSTANTIATE_TEST_SUITE_P(prefix, suite, gen) \
    INSTANTIATE_TEST_CASE_P(prefix, suite, gen)

#define _CPP_FAILURE(expr, fatal) \
    ::testing::_AssertFailure{__FILE__, __LINE__, fatal, expr} = ::testing::_AssertStream{}
#define _CPP_EXPECT_OP(cond, expr) (cond) ? (void)0 : _CPP_FAILURE(expr, false)
// The return makes this a single check, also safe in an unbraced if/else.
#define _CPP_ASSERT_OP(cond, expr) while (!(cond)) return _CPP_FAILURE(expr, true)

#define EXPECT_TRUE(c)   _CPP_EXPECT_OP(bool(c), "EXPECT_TRUE(" #c ") failed")
#define EXPECT_FALSE(c)  _CPP_EXPECT_OP(!bool(c), "EXPECT_FALSE(" #c ") failed")
#define EXPECT_EQ(a, b)  _CPP_EXPECT_OP(::testing::_eq_val((a), (b)), "EXPECT_EQ(" #a ", " #b ") failed")
#define EXPECT_NE(a, b)  _CPP_EXPECT_OP(::testing::_ne_val((a), (b)), "EXPECT_NE(" #a ", " #b ") failed")
#define EXPECT_LT(a, b)  _CPP_EXPECT_OP(::testing::_lt_val((a), (b)), "EXPECT_LT(" #a ", " #b ") failed")
#define EXPECT_LE(a, b)  _CPP_EXPECT_OP(::testing::_le_val((a), (b)), "EXPECT_LE(" #a ", " #b ") failed")
#define EXPECT_GT(a, b)  _CPP_EXPECT_OP(::testing::_gt_val((a), (b)), "EXPECT_GT(" #a ", " #b ") failed")
#define EXPECT_GE(a, b)  _CPP_EXPECT_OP(::testing::_ge_val((a), (b)), "EXPECT_GE(" #a ", " #b ") failed")
#define EXPECT_FLOAT_EQ(a, b) _CPP_EXPECT_OP(::testing::_float_eq((a), (b)), "EXPECT_FLOAT_EQ(" #a ", " #b ") failed")
#define EXPECT_DOUBLE_EQ(a, b) _CPP_EXPECT_OP(::testing::_double_eq((a), (b)), "EXPECT_DOUBLE_EQ(" #a ", " #b ") failed")
#define EXPECT_NEAR(a, b, e) _CPP_EXPECT_OP(::testing::_near_val((a), (b), double(e)), "EXPECT_NEAR(" #a ", " #b ", " #e ") failed")
#define EXPECT_STREQ(a, b) _CPP_EXPECT_OP(strcmp((a), (b)) == 0, "EXPECT_STREQ(" #a ", " #b ") failed")
#define EXPECT_DEATH(stmt, regex) \
    do { \
        if (::testing::_cpp_expect_death(regex)) { \
            stmt; \
            _Exit(1); /* No later failure can satisfy this check. */ \
        } \
    } while (false)
#define EXPECT_DEATH_IF_SUPPORTED(stmt, regex) EXPECT_DEATH(stmt, regex)
#define ADD_FAILURE() _CPP_FAILURE("ADD_FAILURE()", false)
#define FAIL() return _CPP_FAILURE("FAIL()", true)

#define ASSERT_TRUE(c)   _CPP_ASSERT_OP(bool(c), "ASSERT_TRUE(" #c ") failed")
#define ASSERT_FALSE(c)  _CPP_ASSERT_OP(!bool(c), "ASSERT_FALSE(" #c ") failed")
#define ASSERT_EQ(a, b)  _CPP_ASSERT_OP(::testing::_eq_val((a), (b)), "ASSERT_EQ(" #a ", " #b ") failed")
#define ASSERT_NE(a, b)  _CPP_ASSERT_OP(::testing::_ne_val((a), (b)), "ASSERT_NE(" #a ", " #b ") failed")
#define ASSERT_LT(a, b)  _CPP_ASSERT_OP(::testing::_lt_val((a), (b)), "ASSERT_LT(" #a ", " #b ") failed")
#define ASSERT_LE(a, b)  _CPP_ASSERT_OP(::testing::_le_val((a), (b)), "ASSERT_LE(" #a ", " #b ") failed")
#define ASSERT_GT(a, b)  _CPP_ASSERT_OP(::testing::_gt_val((a), (b)), "ASSERT_GT(" #a ", " #b ") failed")
#define ASSERT_GE(a, b)  _CPP_ASSERT_OP(::testing::_ge_val((a), (b)), "ASSERT_GE(" #a ", " #b ") failed")
#define GTEST_SKIP() return
inline int RUN_ALL_TESTS() { return ::testing::RUN_ALL_TESTS(); }
