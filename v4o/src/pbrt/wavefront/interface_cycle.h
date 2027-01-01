// SPDX-License-Identifier: Apache-2.0

#ifndef PBRT_WAVEFRONT_INTERFACE_CYCLE_H
#define PBRT_WAVEFRONT_INTERFACE_CYCLE_H

#include <pbrt/wavefront/workitems.h>

namespace pbrt {

// A null interface changes neither the scattering depth nor the sample
// dimensions. Once we are past the statistics arrays, only queue parity
// and the eight-pass GPU synchronization interval depend on the pass.
inline int NextWavefrontPass(int pass, int maxDepth) {
    return pass - maxDepth == 8 ? pass - 7 : pass + 1;
}

// A ray can cross arbitrarily many distinct boundaries. Look for a repeated
// state instead of imposing a crossing budget. Take a checkpoint at powers
// of two (Brent's cycle detection) and follow that sample across queue
// reorderings. If it terminates, a later checkpoint picks a surviving path.
class InterfaceCycleDetector {
  public:
    template <typename Queue>
    bool Repeated(const Queue &queue, int size) {
        if (size == 0)
            return false;
        if (checks != 0) {
            for (int i = 0; i < size; ++i) {
                const RayWorkItem &w = queue[i];
                if (w.pixelIndex != pixelIndex)
                    continue;
                if (w.depth == depth && w.ray.o == ray.o && w.ray.d == ray.d &&
                    w.ray.time == ray.time && w.ray.medium == ray.medium)
                    return true;
                break;
            }
        }
        if (IsPowerOf2(++checks)) {
            const RayWorkItem &w = queue[0];
            pixelIndex = w.pixelIndex;
            depth = w.depth;
            ray = w.ray;
        }
        return false;
    }

  private:
    uint64_t checks = 0;
    int pixelIndex = -1, depth = -1;
    Ray ray;
};

}  // namespace pbrt

#endif  // PBRT_WAVEFRONT_INTERFACE_CYCLE_H
