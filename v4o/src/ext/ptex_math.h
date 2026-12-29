// SPDX-License-Identifier: Apache-2.0
// Included privately by the bundled Ptex target. Both Gaussian filter
// implementations use unqualified exp(float) in the versioned namespace.
// Keep Ptex usable without linking the rest of the renderer.
#include "ptex/src/ptex/PtexVersion.h"
#include "../../../data/math/cpu/logexp.h"

PTEX_NAMESPACE_BEGIN
static inline float exp(float x) { return pbrt_exp32(x); }
PTEX_NAMESPACE_END
