// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

// Full embedded RGB2Spec tables (linked only into pbrt and pbrt_test).
#include <pbrt/util/color.h>

namespace pbrt {

alignas(4) static const unsigned char kSRGBTableBlob[] = {
#embed "../../../../data/rgbspectrum/rgbspectrum_srgb.bin"
};
alignas(4) static const unsigned char kDCIP3TableBlob[] = {
#embed "../../../../data/rgbspectrum/rgbspectrum_dci_p3.bin"
};
alignas(4) static const unsigned char kREC2020TableBlob[] = {
#embed "../../../../data/rgbspectrum/rgbspectrum_rec2020.bin"
};
alignas(4) static const unsigned char kACES2065_1TableBlob[] = {
#embed "../../../../data/rgbspectrum/rgbspectrum_aces2065_1.bin"
};

static_assert(sizeof(kSRGBTableBlob) == 4 + 64 * 4 + sizeof(RGBToSpectrumTable::CoefficientArray));
static_assert(sizeof(kDCIP3TableBlob) == sizeof(kSRGBTableBlob));
static_assert(sizeof(kREC2020TableBlob) == sizeof(kSRGBTableBlob));
static_assert(sizeof(kACES2065_1TableBlob) == sizeof(kSRGBTableBlob));

void RGBToSpectrumTable::Init(Allocator alloc) {
    auto makeTable = [&](const unsigned char *blob) {
        const float *scale = reinterpret_cast<const float *>(blob + 4);
        const auto *data =
            reinterpret_cast<const RGBToSpectrumTable::CoefficientArray *>(blob + 4 + 64 * sizeof(float));
        return alloc.new_object<RGBToSpectrumTable>(scale, data);
    };
    sRGB = makeTable(kSRGBTableBlob);
    DCI_P3 = makeTable(kDCIP3TableBlob);
    Rec2020 = makeTable(kREC2020TableBlob);
    ACES2065_1 = makeTable(kACES2065_1TableBlob);
}

}  // namespace pbrt
