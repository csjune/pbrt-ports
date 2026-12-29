// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/check.h>
#include <pbrt/util/cpumath.h>
#include <math.h>

#define STBI_NO_PNG
// too old school
#define STBI_NO_PIC
#define STB_IMAGE_IMPLEMENTATION
#define STBI_ASSERT CHECK
// This translation unit owns stb_image's C implementation. Keep its
// LDR/HDR transfer and RGBE decoding on the CPU math path as well.
#define pow(x, y) pbrt::math::pow((x), (y))
#define ldexp(x, e) pbrt::math::ldexp((x), (e))
#include <stb/stb_image.h>
#undef ldexp
#undef pow
