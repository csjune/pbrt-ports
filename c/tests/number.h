// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "scene/number.h"
#include "sys/test_harness.h"

// Include the exact decimal expansion of the least subnormal at each
// precision. A short rounded decimal is not necessarily exact.
static void test_number(void) {
    f64 v = 0;
#define ACCEPT(token, single, cli, expected) do { \
    EXPECT_TRUE(pbrt_parse_number(token, sizeof(token) - 1, single, cli, &v)); \
    EXPECT_EQ_I64(single ? (u64)f32_to_u32((f32)v) : f64_to_u64(v), expected); \
} while (0)
#define REJECT(token, single, cli) \
    EXPECT_TRUE(!pbrt_parse_number(token, sizeof(token) - 1, single, cli, &v))

    // Binary32 midpoints, exact and inexact underflow, exponent limits.
    ACCEPT("0.5000000298023223876953125", true, false, 0x3f000000ull);
    ACCEPT("0.50000002980232238770", true, false, 0x3f000001ull);
    ACCEPT("50000002980232238770e-20", true, false, 0x3f000001ull);
    ACCEPT("0.5000000298023223876953125", true, true, 0x3f000000ull);
    ACCEPT("0.50000002980232238770", true, true, 0x3f000001ull);
    ACCEPT("50000002980232238770e-20", true, true, 0x3f000001ull);
    ACCEPT("0x1p-2", true, true, 0x3e800000ull);
    ACCEPT("0X1.8P-1", true, true, 0x3f400000ull);
    ACCEPT(" \t+0X.8P+1", true, true, 0x3f800000ull);
    ACCEPT("-0x0p99999999999999999999", true, true, 0x80000000ull);
    ACCEPT("0x1.000001p0", true, true, 0x3f800000ull);
    ACCEPT("0x1.00000100000000000001p0", true, true, 0x3f800001ull);
    ACCEPT("0x1p-149", true, true, 0x00000001ull);
    ACCEPT("140129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-149", true, true, 0x00000001ull);
    ACCEPT("1.17549435e-38", true, true, 0x00800000ull);
    ACCEPT("0x1.ffffffp-127", true, true, 0x00800000ull);
    REJECT("0x1.fffffep-127", true, true);
    REJECT("0x1.000001p-127", true, true);
    REJECT("0x1.1p-149", true, true);
    REJECT("1e-40", true, true);
    REJECT("0x1p128", true, true);
    REJECT("1e99999999999999999999999", true, true);
    REJECT("0x1.8p-1", true, false);
    ACCEPT("-1e-99999999999999999999", true, false, 0x80000000ull);
    REJECT("1e+", true, false);

    // Binary64 midpoints, exact and inexact underflow, exponent limits.
    ACCEPT("0.500000000000000055511151231257827021181583404541015625", false, false, 0x3fe0000000000000ull);
    ACCEPT("0.50000000000000005552", false, false, 0x3fe0000000000001ull);
    ACCEPT("50000000000000005552e-20", false, false, 0x3fe0000000000001ull);
    ACCEPT("0.500000000000000055511151231257827021181583404541015625", false, true, 0x3fe0000000000000ull);
    ACCEPT("0.50000000000000005552", false, true, 0x3fe0000000000001ull);
    ACCEPT("50000000000000005552e-20", false, true, 0x3fe0000000000001ull);
    ACCEPT("0x1p-2", false, true, 0x3fd0000000000000ull);
    ACCEPT("0X1.8P-1", false, true, 0x3fe8000000000000ull);
    ACCEPT(" \t+0X.8P+1", false, true, 0x3ff0000000000000ull);
    ACCEPT("-0x0p99999999999999999999", false, true, 0x8000000000000000ull);
    ACCEPT("0x1.00000000000008p0", false, true, 0x3ff0000000000000ull);
    ACCEPT("0x1.00000000000008000001p0", false, true, 0x3ff0000000000001ull);
    ACCEPT("0x1p-1074", false, true, 0x0000000000000001ull);
    ACCEPT("4940656458412465441765687928682213723650598026143247644255856825006755072702087518652998363616359923797965646954457177309266567103559397963987747960107818781263007131903114045278458171678489821036887186360569987307230500063874091535649843873124733972731696151400317153853980741262385655911710266585566867681870395603106249319452715914924553293054565444011274801297099995419319894090804165633245247571478690147267801593552386115501348035264934720193790268107107491703332226844753335720832431936092382893458368060106011506169809753078342277318329247904982524730776375927247874656084778203734469699533647017972677717585125660551199131504891101451037862738167250955837389733598993664809941164205702637090279242767544565229087538682506419718265533447265625e-1074", false, true, 0x0000000000000001ull);
    ACCEPT("2.2250738585072014e-308", false, true, 0x0010000000000000ull);
    ACCEPT("0x1.fffffffffffff8p-1023", false, true, 0x0010000000000000ull);
    REJECT("0x1.fffffffffffffp-1023", false, true);
    REJECT("0x1.00000000000008p-1023", false, true);
    REJECT("0x1.1p-1074", false, true);
    REJECT("1e-310", false, true);
    REJECT("0x1p1024", false, true);
    REJECT("1e99999999999999999999999", false, true);
    REJECT("0x1.8p-1", false, false);
    ACCEPT("-1e-99999999999999999999", false, false, 0x8000000000000000ull);
    REJECT("1e+", false, false);
#undef ACCEPT
#undef REJECT

    // First use e-10000, then append one digit to make the exponent ten
    // times larger. The latter underflows in scenes and fails on the CLI.
    char text[10008];
    text[0] = '5';
    for (usize i = 1; i < 10000; ++i) text[i] = '0';
    for (usize i = 0; i < 8; ++i) text[10000 + i] = "e-100000"[i];
    Float parsed = PBRT_F(0.0);
    EXPECT_TRUE(pbrt_parse_cli_float(text, 10007, &parsed));
    EXPECT_TRUE(parsed == PBRT_F(0.5));
    EXPECT_TRUE(!pbrt_parse_cli_float(text, 10008, &parsed));
    EXPECT_TRUE(parsed == PBRT_F(0.5));
    EXPECT_TRUE(pbrt_parse_number(text, 10008, sizeof(Float) == 4, false, &v));
    EXPECT_TRUE(v == 0.0);
}
