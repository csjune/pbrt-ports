// SPDX-License-Identifier: Apache-2.0
#pragma once

#include "scene/scene.h"

// The diagnostic integrator compares a sampler against six unit-integral
// functions on [0,1)^2. Only the final reduction uses a double accumulator.
typedef struct {
    PbrtFunctionKind kind;
    f64 sine, cosine;
    f64 gain, norm;
} PbrtFunction;

typedef enum {
    PBRT_FUNCTION_SKIP, PBRT_FUNCTION_ACCUMULATE, PBRT_FUNCTION_REPORT,
} PbrtFunctionAction;

PbrtFunction pbrt_function_make(PbrtFunctionKind kind);
Float pbrt_function_eval(const PbrtFunction *fn, Float x, Float y);
PbrtFunctionAction pbrt_function_action(PbrtSamplerKind kind, i32 n, bool skip_bad);
Float pbrt_function_qmc(PbrtSamplerKind kind, PbrtRandomizeStrategy mode, i32 index, i32 dim, u32 seed);
Float pbrt_function_mse(const f64 *sums, i64 count, i32 taken);
usize pbrt_function_format(char out[32], Float mse);
bool pbrt_integrate_function(const PbrtScene *scene);
