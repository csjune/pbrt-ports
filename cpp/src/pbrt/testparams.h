// SPDX-License-Identifier: Apache-2.0

#ifndef PBRT_TESTPARAMS_H
#define PBRT_TESTPARAMS_H

#include <pbrt/paramdict.h>
#include <pbrt/util/colorspace.h>

#include <initializer_list>
#include <vector>

namespace pbrt {

// Keep the parsed values alive until the scene object has been created.
struct SceneParameters {
    std::vector<ParsedParameter> values;

    ParsedParameter &Add(const char *type, const char *name) {
        values.emplace_back(FileLoc{});
        values.back().type = type;
        values.back().name = name;
        return values.back();
    }

    void Floats(const char *type, const char *name, std::initializer_list<Float> v) {
        ParsedParameter &p = Add(type, name);
        for (Float f : v)
            p.AddFloat(f);
    }

    ParameterDictionary Dict() {
        ParsedParameterVector params;
        for (auto &p : values)
            params.push_back(&p);
        return ParameterDictionary(params, RGBColorSpace::sRGB);
    }
};

}  // namespace pbrt

#endif  // PBRT_TESTPARAMS_H
