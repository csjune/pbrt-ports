// Exercise the production argument helpers without starting a renderer.
#define c_main pbrt_cli_main
#include "apps/pbrt_main.c"
#undef c_main
#include "sys/test_harness.h"

static void test_normalized_inline_values(void) {
    const char *eq = nullptr;
    EXPECT_TRUE(!match_flag("-N_Threads=4", "nthread", &eq));
    EXPECT_TRUE(!match_flag("N_Threads=4", "nthreads", &eq));
    const struct { const char *arg, *flag, *value; } cases[] = {
        {"-N_Threads=4", "nthreads", "4"},
        {"--RenderCoordSys=Camera-World_A", "render-coord-sys", "Camera-World_A"},
        {"--out_file=Photo-A_B=2.exr", "outfile", "Photo-A_B=2.exr"},
        {"--out-file==raw.exr", "outfile", "=raw.exr"},
        {"--outfile=", "outfile", ""},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        eq = nullptr;
        EXPECT_TRUE(match_flag(cases[i].arg, cases[i].flag, &eq));
        EXPECT_TRUE(eq && strcmp(eq, cases[i].value) == 0);
    }
    EXPECT_TRUE(match_normalized("Tr_U-e", "true", nullptr));
    EXPECT_TRUE(match_normalized("fa_LSe", "false", nullptr));
    EXPECT_TRUE(!match_normalized("true=0", "true", nullptr));
    EXPECT_TRUE(!match_normalized("TRU", "true", nullptr));
}

static void test_option_value_cursor(void) {
    char *args[] = {"pbrt", "--out_file", "A-b=2.exr", "--seed"};
    int idx = 1;
    const char *eq = "stale", *value = nullptr;
    EXPECT_TRUE(match_flag(args[idx], "outfile", &eq) && eq == nullptr);
    EXPECT_TRUE(consume_value(4, args, &idx, eq, "outfile", &value));
    EXPECT_TRUE(idx == 2 && value == args[2]);
    idx = 3;
    EXPECT_TRUE(consume_value(4, args, &idx, "42", "seed", &value));
    EXPECT_TRUE(idx == 3 && value && strcmp(value, "42") == 0);
    EXPECT_TRUE(!consume_value(4, args, &idx, nullptr, "seed", &value));
    EXPECT_EQ_I64(idx, 3);
}

static void test_csv_pixels_and_crop(void) {
    i32 pixels[4] = {};
    Float window[4] = {};
    EXPECT_TRUE(parse_csv_ints("-2147483648,2147483647,+7,0009", pixels, 4));
    EXPECT_TRUE(pixels[0] == INT32_MIN && pixels[1] == INT32_MAX && pixels[2] == 7 && pixels[3] == 9);
    EXPECT_TRUE(parse_csv_floats("0,0x1.8p-1,2.5e-1,1", window, 4));
    EXPECT_TRUE(window[0] == 0 && window[1] == 0.75 && window[2] == 0.25 && window[3] == 1);
    const char *invalid[] = {"", "1", ",1", "1,", "1,,2", "1,2,", "1,2,3", "1,2x", "1,-"};
    for (usize i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i) {
        EXPECT_TRUE(!parse_csv_ints(invalid[i], pixels, 2));
        EXPECT_TRUE(!parse_csv_floats(invalid[i], window, 2));
    }
    EXPECT_TRUE(!parse_csv_floats("1,1e9999", window, 2));
    EXPECT_TRUE(!parse_csv_floats("0x1p-9999,1", window, 2));
    EXPECT_TRUE(parse_csv_floats("inf,-INFINITY,NaN,+nan", window, 4));
    EXPECT_TRUE(cf_isinf(window[0]) && window[0] > 0 && cf_isinf(window[1]) && window[1] < 0);
    EXPECT_TRUE(cf_isnan(window[2]) && cf_isnan(window[3]));
}

static void test_pixel_integer_range(void) {
    i32 pixels[4] = {};
    EXPECT_TRUE(parse_csv_ints("-2147483648,2147483647", pixels, 2));
    EXPECT_TRUE(pixels[0] == INT32_MIN && pixels[1] == INT32_MAX);
    EXPECT_TRUE(!parse_csv_ints("2147483648,0", pixels, 2));
    EXPECT_TRUE(!parse_csv_ints("0,-2147483649", pixels, 2));
    EXPECT_TRUE(!parse_csv_ints("4294967297,0", pixels, 2));
    EXPECT_TRUE(!parse_csv_ints("0,888888888888888888888888", pixels, 2));
    EXPECT_TRUE(!parse_csv_ints("0,1,-888888888888888888888888,2", pixels, 4));
}

static void test_scalar_integer_options(void) {
    i32 value = 0;
    EXPECT_TRUE(parse_csv_ints("+000007", &value, 1) && value == 7);
    EXPECT_TRUE(parse_csv_ints("-2147483648", &value, 1) && value == INT32_MIN);
    EXPECT_TRUE(parse_csv_ints("2147483647", &value, 1) && value == INT32_MAX);
    EXPECT_TRUE(parse_csv_ints("-0", &value, 1) && value == 0);
    const char *invalid[] = {"", " ", "+", "-", "1,2", "1x", "2147483648", "-2147483649",
                             "4294967297", "99999999999999999999999"};
    for (usize i = 0; i < sizeof(invalid) / sizeof(invalid[0]); ++i)
        EXPECT_TRUE(!parse_csv_ints(invalid[i], &value, 1));
}

static void test_integrator_labels(void) {
    const struct { PbrtIntegratorKind kind; const char *label; } cases[] = {
        {PBRT_INTEGRATOR_VOLPATH, "volpath"}, {PBRT_INTEGRATOR_PATH, "path"},
        {PBRT_INTEGRATOR_BDPT, "bdpt"}, {PBRT_INTEGRATOR_LIGHTPATH, "lightpath"},
        {PBRT_INTEGRATOR_MLT, "mlt"}, {PBRT_INTEGRATOR_SPPM, "sppm"},
        {PBRT_INTEGRATOR_AO, "ao"}, {PBRT_INTEGRATOR_SIMPLE_PATH, "simplepath"},
        {PBRT_INTEGRATOR_SIMPLE_VOLPATH, "simplevolpath"}, {PBRT_INTEGRATOR_RANDOM_WALK, "randomwalk"},
        {PBRT_INTEGRATOR_FUNCTION, "function"},
    };
    for (usize i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        EXPECT_TRUE(strcmp(integrator_kind_name(cases[i].kind, false), cases[i].label) == 0);
        EXPECT_TRUE(strcmp(integrator_kind_name(cases[i].kind, true), "wavefront") == 0);
    }
}

static void test_single_pixel_exclusive_bounds(void) {
    Bounds2i bounds = {};
    EXPECT_TRUE(parse_pixel("-2147483648,2147483646", &bounds));
    EXPECT_TRUE(bounds.pmin.x == INT32_MIN && bounds.pmax.x == INT32_MIN + 1);
    EXPECT_TRUE(bounds.pmin.y == INT32_MAX - 1 && bounds.pmax.y == INT32_MAX);
    EXPECT_TRUE(parse_pixel("2147483646,-1", &bounds));
    EXPECT_TRUE(bounds.pmin.x == INT32_MAX - 1 && bounds.pmax.x == INT32_MAX);
    EXPECT_TRUE(bounds.pmin.y == -1 && bounds.pmax.y == 0);
    EXPECT_TRUE(!parse_pixel("2147483647,0", &bounds));
    EXPECT_TRUE(!parse_pixel("0,2147483647", &bounds));
    EXPECT_TRUE(!parse_pixel("2147483647,2147483647", &bounds));
    EXPECT_TRUE(!parse_pixel("2", &bounds));
    /* --pixelmaterial and --pixelbounds have no implicit increment. */
    i32 values[4];
    EXPECT_TRUE(parse_csv_ints("2147483647,0", values, 2));
    EXPECT_TRUE(parse_csv_ints("0,2147483647,0,2147483647", values, 4));
}

int c_main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    TEST_RUN(single_pixel_exclusive_bounds);
    TEST_RUN(normalized_inline_values);
    TEST_RUN(option_value_cursor);
    TEST_RUN(csv_pixels_and_crop);
    TEST_RUN(pixel_integer_range);
    TEST_RUN(scalar_integer_options);
    TEST_RUN(integrator_labels);
    c_printf("Summary: %d passed, %d failed\n", g_test_passed, g_test_failed);
    return g_test_failed != 0;
}
