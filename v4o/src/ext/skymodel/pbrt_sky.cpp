// SPDX-License-Identifier: Apache-2.0
// Compile the bundled model with its C ABI, but resolve the unqualified
// elementary functions in this translation unit to the CPU math kernels.
#include <pbrt/util/cpumath.h>

#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

extern "C" {
#include "ArHosekSkyModel.h"
}

namespace pbrt::sky {
using math::cos;
using math::exp;
using math::fmod;
using math::pow;
using math::sin;

extern "C" {
#include "ArHosekSkyModel.c"
}
}  // namespace pbrt::sky
