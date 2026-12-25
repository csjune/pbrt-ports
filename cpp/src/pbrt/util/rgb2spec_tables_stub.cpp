// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

// Stub RGB2Spec initializer for auxiliary CLIs that never perform RGB->spectrum
// lifting, avoiding ~37 MB of unused embedded lookup tables per binary.
#include <pbrt/util/color.h>

namespace pbrt {

void RGBToSpectrumTable::Init(Allocator) {
    sRGB = nullptr;
    DCI_P3 = nullptr;
    Rec2020 = nullptr;
    ACES2065_1 = nullptr;
}

}  // namespace pbrt
