// SPDX-License-Identifier: Apache-2.0
#include "integrators/function.h"
#include "scene/number.h"
#include "sys/test_harness.h"

static void test_six_functions(void) {
    PbrtFunction fn = pbrt_function_make(PBRT_FUNCTION_STEP);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0, 1) == 2);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.5, 0) == 0);
    fn = pbrt_function_make(PBRT_FUNCTION_DIAGONAL);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.25, 0.5) == 2);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.25, 0.75) == 0);
    fn = pbrt_function_make(PBRT_FUNCTION_DISK);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.5, 0.5) == (Float)(4.0 / PBRT_PI));
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.5, 0) == 0);
    fn = pbrt_function_make(PBRT_FUNCTION_CHECKERBOARD);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.125, 0.25) == 2);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.125, 0.125) == 0);
    fn = pbrt_function_make(PBRT_FUNCTION_ROTATED_CHECKERBOARD);
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.5, 0.5) == (Float)(2.0 / 1.00006866455078125));
    EXPECT_TRUE(pbrt_function_eval(&fn, 0, 0) == 0);
    fn = pbrt_function_make(PBRT_FUNCTION_GAUSSIAN);
    Float peak = pbrt_function_eval(&fn, 0.5, 0.5);
    EXPECT_TRUE(peak > PBRT_F(2.795) && peak < PBRT_F(2.796));
    EXPECT_TRUE(pbrt_function_eval(&fn, 0.25, 0.375) == pbrt_function_eval(&fn, 0.625, 0.75));
}

static void test_sampling_schedule(void) {
    for (i32 i = 1; i <= 64; ++i) {
        bool square = i == 1 || i == 4 || i == 9 || i == 16 || i == 25 || i == 36 || i == 49 || i == 64;
        bool halton = i == 1 || i == 6 || i == 36;
        bool sobol = i == 1 || i == 2 || i == 4 || i == 8 || i == 16 || i == 32 || i == 64;
        EXPECT_TRUE(pbrt_function_action(PBRT_SAMPLER_STRATIFIED, i, true) ==
                    (square ? PBRT_FUNCTION_REPORT : PBRT_FUNCTION_SKIP));
        EXPECT_TRUE(pbrt_function_action(PBRT_SAMPLER_HALTON, i, true) ==
                    (halton ? PBRT_FUNCTION_REPORT : PBRT_FUNCTION_ACCUMULATE));
        EXPECT_TRUE(pbrt_function_action(PBRT_SAMPLER_PADDED_SOBOL, i, true) ==
                    (sobol ? PBRT_FUNCTION_REPORT : PBRT_FUNCTION_ACCUMULATE));
        EXPECT_TRUE(pbrt_function_action(PBRT_SAMPLER_STRATIFIED, i, false) == PBRT_FUNCTION_REPORT);
        EXPECT_TRUE(pbrt_function_action(PBRT_SAMPLER_PMJ02BN, i, true) == PBRT_FUNCTION_REPORT);
    }
    EXPECT_TRUE(pbrt_function_qmc(PBRT_SAMPLER_HALTON, PBRT_RAND_NONE, 3, 0, 0) == PBRT_F(0.75));
    for (i32 d = 0; d < 2; ++d) {
        EXPECT_TRUE(pbrt_function_qmc(PBRT_SAMPLER_HALTON, PBRT_RAND_OWEN, 17, d, 43) ==
                    pbrt_owen_scrambled_radical_inverse(d, 17, 43));
        for (i32 mode = PBRT_RAND_NONE; mode <= PBRT_RAND_OWEN; ++mode)
            EXPECT_TRUE(pbrt_function_qmc(PBRT_SAMPLER_PADDED_SOBOL, mode, 17, d, 43) ==
                        pbrt_sobol_sample(17, d, mode, 43));
    }
}

static void test_measurement_and_decimal(void) {
    f64 sums[] = { 3, 2, 1, 2 };
    EXPECT_TRUE(pbrt_function_mse(sums, 4, 2) == PBRT_F(0.125));
    char out[32];
    EXPECT_TRUE(pbrt_function_format(out, 0) == 1 && c_streq(out, "0"));
    EXPECT_TRUE(pbrt_function_format(out, 1) == 1 && c_streq(out, "1"));
    EXPECT_TRUE(pbrt_function_format(out, PBRT_F(1e-6)) && c_streq(out, "0.000001"));
    EXPECT_TRUE(pbrt_function_format(out, PBRT_F(1e-7)) && c_streq(out, "1e-7"));
    EXPECT_TRUE(pbrt_function_format(out, PBRT_F(1.0) / 3) &&
                c_streq(out, sizeof(Float) == 4 ? "0.33333334" : "0.3333333333333333"));
    Float values[] = { bits_to_Float(1), PBRT_F(0.039042962329742165), PBRT_ONE_MINUS_EPS,
                       PBRT_F(0.125), PBRT_F(0.33333334), PBRT_F(3.456789123456789) };
    for (usize i = 0; i < sizeof(values) / sizeof(values[0]); ++i) {
        f64 parsed = 0;
        usize n = pbrt_function_format(out, values[i]);
        EXPECT_TRUE(n && pbrt_parse_number(out, n, sizeof(Float) == 4, false, &parsed));
        EXPECT_TRUE(parsed == values[i]);
    }
}

#define FILM "Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4 \"string filename\" \"ignored.exr\"\n"
static void test_function_config(void) {
    PbrtScene scene = {};
    PbrtParseError err = {};
    PbrtSceneOptions opts = pbrt_scene_options_default();
    const char *src = FILM "Integrator \"function\" \"string function\" \"bad\"\n"
                      "Integrator \"function\" \"string function\" \"rotatedcheckerboard\"\nWorldBegin\n";
    bool ok = pbrt_scene_build_string(src, strlen(src), "function.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok);
    if (ok) {
        EXPECT_TRUE(scene.integrator.kind == PBRT_INTEGRATOR_FUNCTION);
        EXPECT_TRUE(scene.integrator.function_kind == PBRT_FUNCTION_ROTATED_CHECKERBOARD);
        EXPECT_TRUE(scene.integrator.function_skip_bad);
        EXPECT_TRUE(c_streq(scene.integrator.function_output, "rotatedcheckerboard-mse.txt"));
        EXPECT_TRUE(!scene.integrator.function_image);
    }
    pbrt_scene_destroy(&scene);
    opts.outfile_override = "cli.txt";
    src = FILM "Integrator \"function\"\nWorldBegin\n";
    ok = pbrt_scene_build_string(src, strlen(src), "function.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok && scene.integrator.function_kind == PBRT_FUNCTION_STEP);
    EXPECT_TRUE(ok && c_streq(scene.integrator.function_output, "cli.txt"));
    pbrt_scene_destroy(&scene);
    src = FILM "Integrator \"function\" \"string filename\" \"scene.txt\" "
               "\"string imagefilename\" \"preview.png\" \"bool skipbad\" false\nWorldBegin\n";
    ok = pbrt_scene_build_string(src, strlen(src), "function.pbrt", &opts, &scene, &err);
    EXPECT_TRUE(ok && !scene.integrator.function_skip_bad);
    EXPECT_TRUE(ok && c_streq(scene.integrator.function_output, "scene.txt"));
    EXPECT_TRUE(ok && c_streq(scene.integrator.function_image, "preview.png"));
    pbrt_scene_destroy(&scene);
}

static void test_function_diagnostics(void) {
    const char *cases[] = {
        FILM "  Integrator \"function\" \"string function\" \"oops\"\nWorldBegin\n",
        FILM "  Integrator \"function\"\nSampler \"sobol\"\nWorldBegin\n",
    };
    for (i32 i = 0; i < 2; ++i) {
        PbrtScene scene = {};
        PbrtParseError err = {};
        PbrtSceneOptions opts = pbrt_scene_options_default();
        bool ok = pbrt_scene_build_string(cases[i], strlen(cases[i]), "function.pbrt", &opts, &scene, &err);
        EXPECT_TRUE(!ok && err.has_error);
        EXPECT_TRUE(c_streq(err.loc.filename, "function.pbrt"));
        EXPECT_TRUE(err.loc.line == 2 && err.loc.column == 3);
        EXPECT_TRUE(c_strstr(err.message, i ? "paddedsobol" : "oops") != nullptr);
        pbrt_scene_destroy(&scene);
    }
}

int c_main(int argc, char **argv) {
    (void)argc; (void)argv;
    TEST_RUN(six_functions);
    TEST_RUN(sampling_schedule);
    TEST_RUN(measurement_and_decimal);
    TEST_RUN(function_config);
    TEST_RUN(function_diagnostics);
    return g_test_failed == 0 ? 0 : 1;
}
