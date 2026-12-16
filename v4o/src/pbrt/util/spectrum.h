// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_SPECTRUM_H
#define PBRT_UTIL_SPECTRUM_H

// PhysLight code contributed by Anders Langlands and Luca Fascione
// Copyright (c) 2020, Weta Digital, Ltd.
// SPDX-License-Identifier: Apache-2.0

#include <pbrt/pbrt.h>

#include <pbrt/util/check.h>
#include <pbrt/util/color.h>
#include <pbrt/util/float.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/math.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/taggedptr.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <memory>
#include <numeric>
#include <string>
#include <vector>

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
#include <immintrin.h>
#define PBRT_SPECTRUM_SIMD 1
#endif

namespace pbrt {

#ifdef PBRT_SPECTRUM_SIMD
namespace detail {

inline __m128 SpectrumFloorPS(__m128 x) {
#ifdef __SSE4_1__
    return _mm_floor_ps(x);
#else
    __m128 absX = _mm_andnot_ps(_mm_set1_ps(-0.0f), x);
    __m128 smallMask = _mm_cmplt_ps(absX, _mm_set1_ps(8388608.f));
    __m128 t = _mm_cvtepi32_ps(_mm_cvttps_epi32(x));
    __m128 adj = _mm_and_ps(_mm_cmpgt_ps(t, x), _mm_set1_ps(1.0f));
    __m128 fl = _mm_sub_ps(t, adj);
    return _mm_or_ps(_mm_and_ps(smallMask, fl), _mm_andnot_ps(smallMask, x));
#endif
}

inline __m128 SpectrumBlendVPS(__m128 a, __m128 b, __m128 mask) {
#ifdef __SSE4_1__
    return _mm_blendv_ps(a, b, mask);
#else
    return _mm_or_ps(_mm_and_ps(mask, b), _mm_andnot_ps(mask, a));
#endif
}

inline __m128 SpectrumFastExp4(__m128 x) {
#ifdef __SSE4_1__
    return FastExp4(x);
#else
    __m128 xp = _mm_mul_ps(x, _mm_set1_ps(1.442695041f));
    __m128 xpClamped =
        _mm_min_ps(_mm_set1_ps(128.f), _mm_max_ps(_mm_set1_ps(-127.f), xp));
    __m128 fxp = SpectrumFloorPS(xpClamped);
    __m128 f = _mm_sub_ps(xpClamped, fxp);
    __m128i i = _mm_cvttps_epi32(fxp);

    __m128 twoToF = _mm_set1_ps(0.0781455737f);
    twoToF = _mm_add_ps(_mm_mul_ps(f, twoToF), _mm_set1_ps(0.226173572f));
    twoToF = _mm_add_ps(_mm_mul_ps(f, twoToF), _mm_set1_ps(0.695556856f));
    twoToF = _mm_add_ps(_mm_mul_ps(f, twoToF), _mm_set1_ps(1.f));

    __m128i bits = _mm_castps_si128(twoToF);
    __m128i biasedExp = _mm_add_epi32(_mm_srli_epi32(bits, 23), i);
    __m128i scaledBits = _mm_add_epi32(bits, _mm_slli_epi32(i, 23));
    __m128 res = _mm_castsi128_ps(scaledBits);

    __m128 underMask = _mm_castsi128_ps(_mm_cmplt_epi32(biasedExp, _mm_set1_epi32(1)));
    __m128 overMask = _mm_castsi128_ps(_mm_cmpgt_epi32(biasedExp, _mm_set1_epi32(254)));
    res = _mm_andnot_ps(underMask, res);
    res = SpectrumBlendVPS(res, _mm_set1_ps(Infinity), overMask);
    return res;
#endif
}

inline __m128 SpectrumExp4(__m128 x) {
#ifdef __SSE4_1__
    return Exp4(x);
#else
    __m128 xc = _mm_min_ps(_mm_set1_ps(88.722839f), _mm_max_ps(_mm_set1_ps(-104.f), x));
    __m128i ki = _mm_cvtps_epi32(_mm_mul_ps(xc, _mm_set1_ps(1.44269504088896341f)));
    __m128 kf = _mm_cvtepi32_ps(ki);
    __m128 r = _mm_sub_ps(xc, _mm_mul_ps(kf, _mm_set1_ps(0.693145751953125f)));
    r = _mm_sub_ps(r, _mm_mul_ps(kf, _mm_set1_ps(1.428606765330187045e-6f)));

    __m128 p = _mm_set1_ps(1.9841269841e-4f);
    p = _mm_add_ps(_mm_mul_ps(p, r), _mm_set1_ps(1.3888888889e-3f));
    p = _mm_add_ps(_mm_mul_ps(p, r), _mm_set1_ps(8.3333333333e-3f));
    p = _mm_add_ps(_mm_mul_ps(p, r), _mm_set1_ps(4.1666666667e-2f));
    p = _mm_add_ps(_mm_mul_ps(p, r), _mm_set1_ps(1.6666666667e-1f));
    p = _mm_add_ps(_mm_mul_ps(p, r), _mm_set1_ps(5.0000000000e-1f));
    __m128 r2 = _mm_mul_ps(r, r);
    __m128 expR = _mm_add_ps(_mm_add_ps(_mm_mul_ps(p, r2), r), _mm_set1_ps(1.f));

    __m128i k1 = _mm_srai_epi32(ki, 1);
    __m128i k2 = _mm_sub_epi32(ki, k1);
    __m128i bias = _mm_set1_epi32(127);
    __m128 s1 = _mm_castsi128_ps(_mm_slli_epi32(_mm_add_epi32(k1, bias), 23));
    __m128 s2 = _mm_castsi128_ps(_mm_slli_epi32(_mm_add_epi32(k2, bias), 23));
    __m128 res = _mm_mul_ps(_mm_mul_ps(expR, s1), s2);

    __m128 overMask = _mm_cmpgt_ps(x, _mm_set1_ps(88.722839f));
    __m128 underMask = _mm_cmplt_ps(x, _mm_set1_ps(-103.97208f));
    res = _mm_andnot_ps(underMask, res);
    res = SpectrumBlendVPS(res, _mm_set1_ps(Infinity), overMask);
    return res;
#endif
}

}  // namespace detail
#endif

// Spectrum Constants
constexpr Float Lambda_min = 360, Lambda_max = 830;

static constexpr int NSpectrumSamples = 4;

static constexpr Float CIE_Y_integral = 106.856895;

// Spectrum Definition
class BlackbodySpectrum;
class ConstantSpectrum;
class PiecewiseLinearSpectrum;
class DenselySampledSpectrum;
class RGBAlbedoSpectrum;
class RGBUnboundedSpectrum;
class RGBIlluminantSpectrum;

class Spectrum : public TaggedPointer<ConstantSpectrum, DenselySampledSpectrum,
                                      PiecewiseLinearSpectrum, RGBAlbedoSpectrum,
                                      RGBUnboundedSpectrum, RGBIlluminantSpectrum,
                                      BlackbodySpectrum> {
  public:
    // Spectrum Interface
    using TaggedPointer::TaggedPointer;
    std::string ToString() const;

    PBRT_CPU_GPU
    Float operator()(Float lambda) const;

    PBRT_CPU_GPU
    Float MaxValue() const;

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const;
};

// Spectrum Function Declarations
PBRT_CPU_GPU inline Float Blackbody(Float lambda, Float T) {
    if (T <= 0)
        return 0;
    const Float c = 299792458.f;
    const Float h = 6.62606957e-34f;
    const Float kb = 1.3806488e-23f;
    // Return emitted radiance for blackbody at wavelength _lambda_
    Float l = lambda * 1e-9f;
    Float Le = (2 * h * c * c) / (Pow<5>(l) * (FastExp((h * c) / (l * kb * T)) - 1));
    CHECK(!IsNaN(Le));
    return Le;
}

namespace Spectra {
DenselySampledSpectrum D(Float T, Allocator alloc);
}  // namespace Spectra

Float SpectrumToPhotometric(Spectrum s);

XYZ SpectrumToXYZ(Spectrum s);

// SampledSpectrum Definition
class SampledSpectrum {
  public:
    // SampledSpectrum Public Methods
    PBRT_CPU_GPU
    SampledSpectrum operator+(const SampledSpectrum &s) const {
#ifdef PBRT_SPECTRUM_SIMD
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_add_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
        return ret;
#else
        SampledSpectrum ret = *this;
        return ret += s;
#endif
    }

    PBRT_CPU_GPU
    SampledSpectrum &operator-=(const SampledSpectrum &s) {
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(),
                     _mm_sub_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] -= s.values[i];
#endif
        return *this;
    }
    PBRT_CPU_GPU
    SampledSpectrum operator-(const SampledSpectrum &s) const {
#ifdef PBRT_SPECTRUM_SIMD
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_sub_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
        return ret;
#else
        SampledSpectrum ret = *this;
        return ret -= s;
#endif
    }
    PBRT_CPU_GPU
    friend SampledSpectrum operator-(Float a, const SampledSpectrum &s) {
        DCHECK(!IsNaN(a));
        SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(ret.values.data(),
                     _mm_sub_ps(_mm_set1_ps(a), _mm_load_ps(s.values.data())));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            ret.values[i] = a - s.values[i];
#endif
        return ret;
    }

    PBRT_CPU_GPU
    SampledSpectrum &operator*=(const SampledSpectrum &s) {
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(),
                     _mm_mul_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] *= s.values[i];
#endif
        return *this;
    }
    PBRT_CPU_GPU
    SampledSpectrum operator*(const SampledSpectrum &s) const {
#ifdef PBRT_SPECTRUM_SIMD
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_mul_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
        return ret;
#else
        SampledSpectrum ret = *this;
        return ret *= s;
#endif
    }
    PBRT_CPU_GPU
    SampledSpectrum operator*(Float a) const {
        DCHECK(!IsNaN(a));
#ifdef PBRT_SPECTRUM_SIMD
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_mul_ps(_mm_load_ps(values.data()), _mm_set1_ps(a)));
        return ret;
#else
        SampledSpectrum ret = *this;
        for (int i = 0; i < NSpectrumSamples; ++i)
            ret.values[i] *= a;
        return ret;
#endif
    }
    PBRT_CPU_GPU
    SampledSpectrum &operator*=(Float a) {
        DCHECK(!IsNaN(a));
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(),
                     _mm_mul_ps(_mm_load_ps(values.data()), _mm_set1_ps(a)));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] *= a;
#endif
        return *this;
    }
    PBRT_CPU_GPU
    friend SampledSpectrum operator*(Float a, const SampledSpectrum &s) { return s * a; }

    PBRT_CPU_GPU
    SampledSpectrum &operator/=(const SampledSpectrum &s) {
#ifdef PBRT_SPECTRUM_SIMD
        for (int i = 0; i < NSpectrumSamples; ++i)
            DCHECK_NE(0, s.values[i]);
        _mm_store_ps(values.data(),
                     _mm_div_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
#else
        for (int i = 0; i < NSpectrumSamples; ++i) {
            DCHECK_NE(0, s.values[i]);
            values[i] /= s.values[i];
        }
#endif
        return *this;
    }
    PBRT_CPU_GPU
    SampledSpectrum operator/(const SampledSpectrum &s) const {
#ifdef PBRT_SPECTRUM_SIMD
        for (int i = 0; i < NSpectrumSamples; ++i)
            DCHECK_NE(0, s.values[i]);
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_div_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
        return ret;
#else
        SampledSpectrum ret = *this;
        return ret /= s;
#endif
    }
    PBRT_CPU_GPU
    SampledSpectrum &operator/=(Float a) {
        DCHECK_NE(a, 0);
        DCHECK(!IsNaN(a));
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(),
                     _mm_div_ps(_mm_load_ps(values.data()), _mm_set1_ps(a)));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] /= a;
#endif
        return *this;
    }
    PBRT_CPU_GPU
    SampledSpectrum operator/(Float a) const {
#ifdef PBRT_SPECTRUM_SIMD
        DCHECK_NE(a, 0);
        DCHECK(!IsNaN(a));
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(),
                     _mm_div_ps(_mm_load_ps(values.data()), _mm_set1_ps(a)));
        return ret;
#else
        SampledSpectrum ret = *this;
        return ret /= a;
#endif
    }

    PBRT_CPU_GPU
    SampledSpectrum operator-() const {
        SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(ret.values.data(),
                     _mm_xor_ps(_mm_load_ps(values.data()), _mm_set1_ps(-0.0f)));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            ret.values[i] = -values[i];
#endif
        return ret;
    }
    PBRT_CPU_GPU
    bool operator==(const SampledSpectrum &s) const {
#ifdef PBRT_SPECTRUM_SIMD
        return _mm_movemask_ps(
                   _mm_cmpeq_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data()))) ==
               0xf;
#else
        return values == s.values;
#endif
    }
    PBRT_CPU_GPU
    bool operator!=(const SampledSpectrum &s) const { return !(*this == s); }

    std::string ToString() const;

    PBRT_CPU_GPU
    bool HasNaNs() const {
#ifdef PBRT_SPECTRUM_SIMD
        __m128 v = _mm_load_ps(values.data());
        return _mm_movemask_ps(_mm_cmpunord_ps(v, v)) != 0;
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            if (IsNaN(values[i]))
                return true;
        return false;
#endif
    }

    PBRT_CPU_GPU
    XYZ ToXYZ(const SampledWavelengths &lambda) const;
    PBRT_CPU_GPU
    RGB ToRGB(const SampledWavelengths &lambda, const RGBColorSpace &cs) const;
    PBRT_CPU_GPU
    Float y(const SampledWavelengths &lambda) const;

    SampledSpectrum() = default;
    PBRT_CPU_GPU
    explicit SampledSpectrum(Float c) {
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(), _mm_set1_ps(c));
#else
        values.fill(c);
#endif
    }
    PBRT_CPU_GPU
    SampledSpectrum(pstd::span<const Float> v) {
        DCHECK_EQ(NSpectrumSamples, v.size());
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(), _mm_loadu_ps(v.data()));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] = v[i];
#endif
    }
#ifdef PBRT_SPECTRUM_SIMD
    static inline SampledSpectrum FromAligned(const Float *p) {
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(), _mm_load_ps(p));
        return ret;
    }
    static inline SampledSpectrum FromSSE(__m128 v) {
        SampledSpectrum ret;
        _mm_store_ps(ret.values.data(), v);
        return ret;
    }
    inline __m128 ToSSE() const { return _mm_load_ps(values.data()); }
#endif

    PBRT_CPU_GPU
    Float operator[](int i) const {
        DCHECK(i >= 0 && i < NSpectrumSamples);
        return values[i];
    }
    PBRT_CPU_GPU
    Float &operator[](int i) {
        DCHECK(i >= 0 && i < NSpectrumSamples);
        return values[i];
    }

    PBRT_CPU_GPU
    explicit operator bool() const {
#ifdef PBRT_SPECTRUM_SIMD
        return _mm_movemask_ps(
                   _mm_cmpneq_ps(_mm_load_ps(values.data()), _mm_setzero_ps())) != 0;
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            if (values[i] != 0)
                return true;
        return false;
#endif
    }

    PBRT_CPU_GPU
    SampledSpectrum &operator+=(const SampledSpectrum &s) {
#ifdef PBRT_SPECTRUM_SIMD
        _mm_store_ps(values.data(),
                     _mm_add_ps(_mm_load_ps(values.data()), _mm_load_ps(s.values.data())));
#else
        for (int i = 0; i < NSpectrumSamples; ++i)
            values[i] += s.values[i];
#endif
        return *this;
    }

    PBRT_CPU_GPU
    Float MinComponentValue() const {
#ifdef PBRT_SPECTRUM_SIMD
        __m128 v = _mm_load_ps(values.data());
        __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(3, 3, 1, 1));
        __m128 m = _mm_min_ps(shuf, v);
        shuf = _mm_movehl_ps(shuf, m);
        m = _mm_min_ss(shuf, m);
        return _mm_cvtss_f32(m);
#else
        Float m = values[0];
        for (int i = 1; i < NSpectrumSamples; ++i)
            m = std::min(m, values[i]);
        return m;
#endif
    }
    PBRT_CPU_GPU
    Float MaxComponentValue() const {
#ifdef PBRT_SPECTRUM_SIMD
        __m128 v = _mm_load_ps(values.data());
        __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(3, 3, 1, 1));
        __m128 m = _mm_max_ps(shuf, v);
        shuf = _mm_movehl_ps(shuf, m);
        m = _mm_max_ss(shuf, m);
        return _mm_cvtss_f32(m);
#else
        Float m = values[0];
        for (int i = 1; i < NSpectrumSamples; ++i)
            m = std::max(m, values[i]);
        return m;
#endif
    }
    PBRT_CPU_GPU
    Float Average() const {
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
        __m128 v = _mm_load_ps(values.data());
        __m128 shuf = _mm_shuffle_ps(v, v, _MM_SHUFFLE(3, 3, 1, 1));
        __m128 sums = _mm_add_ps(v, shuf);
        shuf = _mm_movehl_ps(shuf, sums);
        sums = _mm_add_ss(sums, shuf);
        return _mm_cvtss_f32(sums) * (1.f / NSpectrumSamples);
#else
        Float sum = values[0];
        for (int i = 1; i < NSpectrumSamples; ++i)
            sum += values[i];
        return sum / NSpectrumSamples;
#endif
    }

  private:
    friend struct SOA<SampledSpectrum>;
#ifdef PBRT_SPECTRUM_SIMD
    friend inline SampledSpectrum SafeDiv(SampledSpectrum a, SampledSpectrum b);
    template <typename U, typename V>
    friend inline SampledSpectrum Clamp(const SampledSpectrum &s, U low, V high);
    friend inline SampledSpectrum ClampZero(const SampledSpectrum &s);
    friend inline SampledSpectrum Sqrt(const SampledSpectrum &s);
    friend inline SampledSpectrum SafeSqrt(const SampledSpectrum &s);
    friend inline SampledSpectrum Exp(const SampledSpectrum &s);
    friend inline SampledSpectrum FastExp(const SampledSpectrum &s);
    friend inline SampledSpectrum EvaluateRGBSigmoid4(const RGBSigmoidPolynomial &rsp,
                                                      const SampledWavelengths &lambda);
    friend inline SampledSpectrum EvaluateRGBSigmoid4Scaled(
        const RGBSigmoidPolynomial &rsp, Float scale, const SampledWavelengths &lambda);
    friend class BlackbodySpectrum;
    alignas(16) pstd::array<Float, NSpectrumSamples> values;
#else
    pstd::array<Float, NSpectrumSamples> values;
#endif
};

// SampledWavelengths Definitions
class SampledWavelengths {
  public:
    // SampledWavelengths Public Methods
    PBRT_CPU_GPU
    bool operator==(const SampledWavelengths &swl) const {
        return lambda == swl.lambda && pdf == swl.pdf;
    }
    PBRT_CPU_GPU
    bool operator!=(const SampledWavelengths &swl) const {
        return lambda != swl.lambda || pdf != swl.pdf;
    }

    std::string ToString() const;

    PBRT_CPU_GPU
    static SampledWavelengths SampleUniform(Float u, Float lambda_min = Lambda_min,
                                            Float lambda_max = Lambda_max) {
        SampledWavelengths swl;
        // Sample first wavelength using _u_
        swl.lambda[0] = Lerp(u, lambda_min, lambda_max);

        // Initialize _lambda_ for remaining wavelengths
        Float delta = (lambda_max - lambda_min) / NSpectrumSamples;
        for (int i = 1; i < NSpectrumSamples; ++i) {
            swl.lambda[i] = swl.lambda[i - 1] + delta;
            if (swl.lambda[i] > lambda_max)
                swl.lambda[i] = lambda_min + (swl.lambda[i] - lambda_max);
        }

        // Compute PDF for sampled wavelengths
        for (int i = 0; i < NSpectrumSamples; ++i)
            swl.pdf[i] = 1 / (lambda_max - lambda_min);

        return swl;
    }

    PBRT_CPU_GPU
    Float operator[](int i) const { return lambda[i]; }
    PBRT_CPU_GPU
    Float &operator[](int i) { return lambda[i]; }
    PBRT_CPU_GPU
    const Float *LambdaData() const { return lambda.data(); }
    PBRT_CPU_GPU
    const Float *PDFData() const { return pdf.data(); }
    PBRT_CPU_GPU
    SampledSpectrum PDF() const {
#ifdef PBRT_SPECTRUM_SIMD
        return SampledSpectrum::FromAligned(pdf.data());
#else
        return SampledSpectrum(pdf);
#endif
    }

    PBRT_CPU_GPU
    void TerminateSecondary() {
        if (SecondaryTerminated())
            return;
        // Update wavelength probabilities for termination
        for (int i = 1; i < NSpectrumSamples; ++i)
            pdf[i] = 0;
        pdf[0] /= NSpectrumSamples;
    }

    PBRT_CPU_GPU
    bool SecondaryTerminated() const {
        for (int i = 1; i < NSpectrumSamples; ++i)
            if (pdf[i] != 0)
                return false;
        return true;
    }

    PBRT_CPU_GPU
    static SampledWavelengths SampleVisible(Float u) {
        SampledWavelengths swl;
        for (int i = 0; i < NSpectrumSamples; ++i) {
            // Compute _up_ for $i$th wavelength sample
            Float up = u + Float(i) / NSpectrumSamples;
            if (up > 1)
                up -= 1;

#ifndef PBRT_CONSERVATIVE_FP
            // Exact identity: 1 / cosh^2(-atanh(t)) = sech^2(atanh(t)) = 1 - t^2
            Float t = 0.85691062f - 1.82750197f * up;
            Float lam = 538 - 138.888889f * std::atanh(t);
            swl.lambda[i] = lam;
            swl.pdf[i] =
                (lam >= 360 && lam <= 830) ? (0.0039398042f * (1 - t * t)) : Float(0);
#else
            swl.lambda[i] = SampleVisibleWavelengths(up);
            swl.pdf[i] = VisibleWavelengthsPDF(swl.lambda[i]);
#endif
        }
        return swl;
    }

  private:
    // SampledWavelengths Private Members
    friend struct SOA<SampledWavelengths>;
#ifdef PBRT_SPECTRUM_SIMD
    alignas(16) pstd::array<Float, NSpectrumSamples> lambda;
    alignas(16) pstd::array<Float, NSpectrumSamples> pdf;
#else
    pstd::array<Float, NSpectrumSamples> lambda, pdf;
#endif
};

// Spectrum Definitions
class ConstantSpectrum {
  public:
    PBRT_CPU_GPU
    ConstantSpectrum(Float c) : c(c) {}
    PBRT_CPU_GPU
    Float operator()(Float lambda) const { return c; }
    // ConstantSpectrum Public Methods
    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &) const;

    PBRT_CPU_GPU
    Float MaxValue() const { return c; }

    std::string ToString() const;

  private:
    Float c;
};

class DenselySampledSpectrum {
  public:
    // DenselySampledSpectrum Public Methods
    DenselySampledSpectrum(int lambda_min = Lambda_min, int lambda_max = Lambda_max,
                           Allocator alloc = {})
        : lambda_min(lambda_min),
          lambda_max(lambda_max),
          values(lambda_max - lambda_min + 1, alloc) {}
    DenselySampledSpectrum(Spectrum s, Allocator alloc)
        : DenselySampledSpectrum(s, Lambda_min, Lambda_max, alloc) {}
    DenselySampledSpectrum(const DenselySampledSpectrum &s, Allocator alloc)
        : lambda_min(s.lambda_min),
          lambda_max(s.lambda_max),
          values(s.values.begin(), s.values.end(), alloc) {}

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
        SampledSpectrum s;
#ifdef PBRT_SPECTRUM_SIMD
        // Exact ties-away-from-zero rounding matching std::lround for positive wavelengths
        __m128 lv = _mm_load_ps(lambda.LambdaData());
        __m128 fl = detail::SpectrumFloorPS(lv);
        __m128 inc = _mm_and_ps(_mm_cmpge_ps(_mm_sub_ps(lv, fl), _mm_set1_ps(0.5f)),
                                _mm_set1_ps(1.0f));
        alignas(16) int offsets[4];
        _mm_store_si128(
            (__m128i *)offsets,
            _mm_sub_epi32(_mm_cvttps_epi32(_mm_add_ps(fl, inc)), _mm_set1_epi32(lambda_min)));
        const int n = int(values.size());
        const Float *data = values.data();
        for (int i = 0; i < NSpectrumSamples; ++i) {
            int offset = offsets[i];
            s[i] = (unsigned(offset) < unsigned(n)) ? data[offset] : 0.f;
        }
#else
        for (int i = 0; i < NSpectrumSamples; ++i) {
            int offset = std::lround(lambda[i]) - lambda_min;
            if (offset < 0 || offset >= values.size())
                s[i] = 0;
            else
                s[i] = values[offset];
        }
#endif
        return s;
    }

    PBRT_CPU_GPU
    int LambdaMin() const { return lambda_min; }
    PBRT_CPU_GPU
    const Float *ValuesData() const { return values.data(); }
    PBRT_CPU_GPU
    int ValuesSize() const { return int(values.size()); }

    PBRT_CPU_GPU
    void Scale(Float s) {
        for (Float &v : values)
            v *= s;
    }

    PBRT_CPU_GPU
    Float MaxValue() const { return *std::max_element(values.begin(), values.end()); }

    std::string ToString() const;

    DenselySampledSpectrum(Spectrum spec, int lambda_min = Lambda_min,
                           int lambda_max = Lambda_max, Allocator alloc = {})
        : lambda_min(lambda_min),
          lambda_max(lambda_max),
          values(lambda_max - lambda_min + 1, alloc) {
        CHECK_GE(lambda_max, lambda_min);
        if (spec)
            for (int lambda = lambda_min; lambda <= lambda_max; ++lambda)
                values[lambda - lambda_min] = spec(lambda);
    }

    template <typename F>
    static DenselySampledSpectrum SampleFunction(F func, int lambda_min = Lambda_min,
                                                 int lambda_max = Lambda_max,
                                                 Allocator alloc = {}) {
        DenselySampledSpectrum s(lambda_min, lambda_max, alloc);
        for (int lambda = lambda_min; lambda <= lambda_max; ++lambda)
            s.values[lambda - lambda_min] = func(lambda);
        return s;
    }

    PBRT_CPU_GPU
    Float operator()(Float lambda) const {
        DCHECK_GT(lambda, 0);
        int offset = std::lround(lambda) - lambda_min;
        if (offset < 0 || offset >= values.size())
            return 0;
        return values[offset];
    }

    PBRT_CPU_GPU
    bool operator==(const DenselySampledSpectrum &d) const {
        if (lambda_min != d.lambda_min || lambda_max != d.lambda_max ||
            values.size() != d.values.size())
            return false;
        for (size_t i = 0; i < values.size(); ++i)
            if (values[i] != d.values[i])
                return false;
        return true;
    }

  private:
    friend struct std::hash<pbrt::DenselySampledSpectrum>;
    // DenselySampledSpectrum Private Members
    int lambda_min, lambda_max;
    pstd::vector<Float> values;
};

class PiecewiseLinearSpectrum {
  public:
    // PiecewiseLinearSpectrum Public Methods
    PiecewiseLinearSpectrum() = default;

    PBRT_CPU_GPU
    void Scale(Float s) {
        for (Float &v : values)
            v *= s;
    }

    PBRT_CPU_GPU
    Float MaxValue() const;

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
        SampledSpectrum s;
        for (int i = 0; i < NSpectrumSamples; ++i)
            s[i] = (*this)(lambda[i]);
        return s;
    }
    PBRT_CPU_GPU
    Float operator()(Float lambda) const;

    std::string ToString() const;

    PiecewiseLinearSpectrum(pstd::span<const Float> lambdas,
                            pstd::span<const Float> values, Allocator alloc = {});

    static pstd::optional<Spectrum> Read(const std::string &filename, Allocator alloc);

    static PiecewiseLinearSpectrum *FromInterleaved(pstd::span<const Float> samples,
                                                    bool normalize, Allocator alloc);

  private:
    // PiecewiseLinearSpectrum Private Members
    pstd::vector<Float> lambdas, values;
};

#ifdef PBRT_SPECTRUM_SIMD
inline SampledSpectrum EvaluateRGBSigmoid4(const RGBSigmoidPolynomial &rsp,
                                           const SampledWavelengths &lambda) {
    __m128 lv = _mm_load_ps(lambda.LambdaData());
    __m128 x = _mm_add_ps(_mm_mul_ps(_mm_add_ps(_mm_mul_ps(_mm_set1_ps(rsp.C0()), lv),
                                                _mm_set1_ps(rsp.C1())),
                                     lv),
                          _mm_set1_ps(rsp.C2()));
    __m128 t = _mm_add_ps(_mm_set1_ps(1.f), _mm_mul_ps(x, x));
    __m128 r = _mm_rsqrt_ps(t);
    // One Newton-Raphson step gives ~23-bit precision
    r = _mm_mul_ps(r, _mm_sub_ps(_mm_set1_ps(1.5f),
                                 _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(0.5f), t),
                                            _mm_mul_ps(r, r))));
    __m128 res =
        _mm_add_ps(_mm_set1_ps(0.5f), _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(0.5f), x), r));
    __m128 absX = _mm_andnot_ps(_mm_set1_ps(-0.0f), x);
    __m128 hugeMask = _mm_cmpge_ps(absX, _mm_set1_ps(1e19f));
    if (_mm_movemask_ps(hugeMask)) [[unlikely]] {
        __m128 infVal = _mm_and_ps(_mm_cmpgt_ps(x, _mm_setzero_ps()), _mm_set1_ps(1.f));
        res = detail::SpectrumBlendVPS(res, infVal, hugeMask);
    }
    SampledSpectrum s;
    _mm_store_ps(s.values.data(), res);
    return s;
}

inline SampledSpectrum EvaluateRGBSigmoid4Scaled(const RGBSigmoidPolynomial &rsp,
                                                 Float scale,
                                                 const SampledWavelengths &lambda) {
    __m128 lv = _mm_load_ps(lambda.LambdaData());
    __m128 x = _mm_add_ps(_mm_mul_ps(_mm_add_ps(_mm_mul_ps(_mm_set1_ps(rsp.C0()), lv),
                                                _mm_set1_ps(rsp.C1())),
                                     lv),
                          _mm_set1_ps(rsp.C2()));
    __m128 t = _mm_add_ps(_mm_set1_ps(1.f), _mm_mul_ps(x, x));
    __m128 r = _mm_rsqrt_ps(t);
    r = _mm_mul_ps(r, _mm_sub_ps(_mm_set1_ps(1.5f),
                                 _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(0.5f), t),
                                            _mm_mul_ps(r, r))));
    __m128 res =
        _mm_add_ps(_mm_set1_ps(0.5f), _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(0.5f), x), r));
    __m128 absX = _mm_andnot_ps(_mm_set1_ps(-0.0f), x);
    __m128 hugeMask = _mm_cmpge_ps(absX, _mm_set1_ps(1e19f));
    if (_mm_movemask_ps(hugeMask)) [[unlikely]] {
        __m128 infVal = _mm_and_ps(_mm_cmpgt_ps(x, _mm_setzero_ps()), _mm_set1_ps(1.f));
        res = detail::SpectrumBlendVPS(res, infVal, hugeMask);
    }
    SampledSpectrum s;
    _mm_store_ps(s.values.data(), _mm_mul_ps(_mm_set1_ps(scale), res));
    return s;
}
#endif

class BlackbodySpectrum {
  public:
    // BlackbodySpectrum Public Methods
    PBRT_CPU_GPU
    BlackbodySpectrum(Float T) : T(T) {
        // Compute blackbody normalization constant for given temperature
#ifndef PBRT_CONSERVATIVE_FP
        if (T <= 0) {
            normalizationFactor = 0;
        } else {
            // Wien's displacement peak: (h*c)/(lambdaMax*kb*T) = 4.965114231744276
            // FastExp(4.965114231744276) - 1 = 142.324864405, 2*h*c^2 = 1.1910428695e-16
            Float lambdaMax = 2.8977721e-3f / T;
            constexpr Float kWienFactor =
                Float(142.32486440529886 / 1.1910428695484003e-16);
            normalizationFactor = Pow<5>(lambdaMax) * kWienFactor;
        }
#else
        Float lambdaMax = 2.8977721e-3f / T;
        normalizationFactor = 1 / Blackbody(lambdaMax * 1e9f, T);
#endif
    }

    PBRT_CPU_GPU
    Float operator()(Float lambda) const {
        return Blackbody(lambda, T) * normalizationFactor;
    }

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
        if (T <= 0)
            return SampledSpectrum(0.f);
        // Normalized Planck formula in nanometers:
        // Le(lam)/Le(lamMax) = (lamMax_nm / lam)^5 * (exp(4.96511423) - 1) / (exp(hc/(kb*T*lam*1e-9)) - 1)
        const float lamMaxNm = 2.8977721e6f / T;
        const float hcOverKbTNm = 1.43877695998e7f / T;
        __m128 lv = _mm_load_ps(lambda.LambdaData());
        __m128 ratio = _mm_div_ps(_mm_set1_ps(lamMaxNm), lv);
        __m128 r2 = _mm_mul_ps(ratio, ratio);
        __m128 r5 = _mm_mul_ps(_mm_mul_ps(r2, r2), ratio);
        __m128 expArg = _mm_div_ps(_mm_set1_ps(hcOverKbTNm), lv);
        __m128 denom = _mm_sub_ps(detail::SpectrumFastExp4(expArg), _mm_set1_ps(1.f));
        __m128 le = _mm_div_ps(_mm_mul_ps(r5, _mm_set1_ps(142.324864405f)), denom);
        __m128 infDenom = _mm_cmpeq_ps(denom, _mm_set1_ps(Infinity));
        le = _mm_andnot_ps(infDenom, le);
        SampledSpectrum s;
        _mm_store_ps(s.values.data(), le);
        return s;
#else
        SampledSpectrum s;
        for (int i = 0; i < NSpectrumSamples; ++i)
            s[i] = Blackbody(lambda[i], T) * normalizationFactor;
        return s;
#endif
    }

    PBRT_CPU_GPU
    Float MaxValue() const { return 1.f; }

    std::string ToString() const;

  private:
    // BlackbodySpectrum Private Members
    Float T;
    Float normalizationFactor;
};

class RGBAlbedoSpectrum {
  public:
    // RGBAlbedoSpectrum Public Methods
    PBRT_CPU_GPU
    Float operator()(Float lambda) const { return rsp(lambda); }
    PBRT_CPU_GPU
    Float MaxValue() const { return rsp.MaxValue(); }

    PBRT_CPU_GPU
    RGBAlbedoSpectrum(const RGBColorSpace &cs, RGB rgb);

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
        return EvaluateRGBSigmoid4(rsp, lambda);
#else
        SampledSpectrum s;
        for (int i = 0; i < NSpectrumSamples; ++i)
            s[i] = rsp(lambda[i]);
        return s;
#endif
    }

    std::string ToString() const;

  private:
    // RGBAlbedoSpectrum Private Members
    RGBSigmoidPolynomial rsp;
};

class RGBUnboundedSpectrum {
  public:
    // RGBUnboundedSpectrum Public Methods
    PBRT_CPU_GPU
    Float operator()(Float lambda) const { return scale * rsp(lambda); }
    PBRT_CPU_GPU
    Float MaxValue() const { return scale * rsp.MaxValue(); }

    PBRT_CPU_GPU
    RGBUnboundedSpectrum(const RGBColorSpace &cs, RGB rgb);

    PBRT_CPU_GPU
    RGBUnboundedSpectrum() : rsp(0, 0, 0), scale(0) {}

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
        if (scale == 0)
            return SampledSpectrum(0.f);
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
        return EvaluateRGBSigmoid4Scaled(rsp, scale, lambda);
#else
        SampledSpectrum s;
        for (int i = 0; i < NSpectrumSamples; ++i)
            s[i] = scale * rsp(lambda[i]);
        return s;
#endif
    }

    std::string ToString() const;

  private:
    // RGBUnboundedSpectrum Private Members
    Float scale = 1;
    RGBSigmoidPolynomial rsp;
};

class RGBIlluminantSpectrum {
  public:
    // RGBIlluminantSpectrum Public Methods
    RGBIlluminantSpectrum() = default;
    PBRT_CPU_GPU
    RGBIlluminantSpectrum(const RGBColorSpace &cs, RGB rgb);

    PBRT_CPU_GPU
    Float operator()(Float lambda) const {
        if (!illuminant)
            return 0;
        return scale * rsp(lambda) * (*illuminant)(lambda);
    }

    PBRT_CPU_GPU
    Float MaxValue() const {
        if (!illuminant)
            return 0;
        return scale * rsp.MaxValue() * illuminant->MaxValue();
    }

    PBRT_CPU_GPU
    const DenselySampledSpectrum *Illuminant() const { return illuminant; }

    PBRT_CPU_GPU
    SampledSpectrum Sample(const SampledWavelengths &lambda) const {
        if (!illuminant || scale == 0)
            return SampledSpectrum(0);
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
        return EvaluateRGBSigmoid4Scaled(rsp, scale, lambda) * illuminant->Sample(lambda);
#else
        SampledSpectrum s;
        for (int i = 0; i < NSpectrumSamples; ++i)
            s[i] = scale * rsp(lambda[i]);
        return s * illuminant->Sample(lambda);
#endif
    }

    std::string ToString() const;

  private:
    // RGBIlluminantSpectrum Private Members
    Float scale;
    RGBSigmoidPolynomial rsp;
    const DenselySampledSpectrum *illuminant;
};

// SampledSpectrum Inline Functions
PBRT_CPU_GPU inline SampledSpectrum SafeDiv(SampledSpectrum a, SampledSpectrum b) {
    SampledSpectrum r;
#ifdef PBRT_SPECTRUM_SIMD
    __m128 vb = _mm_load_ps(b.values.data());
    __m128 mask = _mm_cmpneq_ps(vb, _mm_setzero_ps());
    __m128 q = _mm_div_ps(_mm_load_ps(a.values.data()), vb);
    _mm_store_ps(r.values.data(), _mm_and_ps(mask, q));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        r[i] = (b[i] != 0) ? a[i] / b[i] : 0.;
#endif
    return r;
}

template <typename U, typename V>
PBRT_CPU_GPU inline SampledSpectrum Clamp(const SampledSpectrum &s, U low, V high) {
    SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
    __m128 v = _mm_load_ps(s.values.data());
    __m128 clamped =
        _mm_min_ps(_mm_set1_ps(Float(high)), _mm_max_ps(_mm_set1_ps(Float(low)), v));
    _mm_store_ps(ret.values.data(), clamped);
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = pbrt::Clamp(s[i], low, high);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum ClampZero(const SampledSpectrum &s) {
    SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
    _mm_store_ps(ret.values.data(),
                 _mm_max_ps(_mm_load_ps(s.values.data()), _mm_setzero_ps()));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = std::max<Float>(0, s[i]);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum Sqrt(const SampledSpectrum &s) {
    SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
    _mm_store_ps(ret.values.data(), _mm_sqrt_ps(_mm_load_ps(s.values.data())));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = std::sqrt(s[i]);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum SafeSqrt(const SampledSpectrum &s) {
    SampledSpectrum ret;
#ifdef PBRT_SPECTRUM_SIMD
    _mm_store_ps(ret.values.data(),
                 _mm_sqrt_ps(_mm_max_ps(_mm_load_ps(s.values.data()), _mm_setzero_ps())));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = SafeSqrt(s[i]);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum Pow(const SampledSpectrum &s, Float e) {
    SampledSpectrum ret;
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = std::pow(s[i], e);
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum Exp(const SampledSpectrum &s) {
    SampledSpectrum ret;
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
    _mm_store_ps(ret.values.data(), detail::SpectrumExp4(_mm_load_ps(s.values.data())));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = std::exp(s[i]);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum FastExp(const SampledSpectrum &s) {
    SampledSpectrum ret;
#if defined(PBRT_SPECTRUM_SIMD) && !defined(PBRT_CONSERVATIVE_FP)
    _mm_store_ps(ret.values.data(), detail::SpectrumFastExp4(_mm_load_ps(s.values.data())));
#else
    for (int i = 0; i < NSpectrumSamples; ++i)
        ret[i] = FastExp(s[i]);
#endif
    DCHECK(!ret.HasNaNs());
    return ret;
}

PBRT_CPU_GPU
inline SampledSpectrum Bilerp(pstd::array<Float, 2> p,
                              pstd::span<const SampledSpectrum> v) {
    return ((1 - p[0]) * (1 - p[1]) * v[0] + p[0] * (1 - p[1]) * v[1] +
            (1 - p[0]) * p[1] * v[2] + p[0] * p[1] * v[3]);
}

PBRT_CPU_GPU
inline SampledSpectrum Lerp(Float t, const SampledSpectrum &s1,
                            const SampledSpectrum &s2) {
    return (1 - t) * s1 + t * s2;
}

// Spectral Data Declarations
namespace Spectra {

void Init(Allocator alloc);

PBRT_CPU_GPU
inline const DenselySampledSpectrum &X() {
#ifdef PBRT_IS_GPU_CODE
    extern PBRT_GPU DenselySampledSpectrum *xGPU;
    return *xGPU;
#else
    extern DenselySampledSpectrum *x;
    return *x;
#endif
}

PBRT_CPU_GPU
inline const DenselySampledSpectrum &Y() {
#ifdef PBRT_IS_GPU_CODE
    extern PBRT_GPU DenselySampledSpectrum *yGPU;
    return *yGPU;
#else
    extern DenselySampledSpectrum *y;
    return *y;
#endif
}

PBRT_CPU_GPU
inline const DenselySampledSpectrum &Z() {
#ifdef PBRT_IS_GPU_CODE
    extern PBRT_GPU DenselySampledSpectrum *zGPU;
    return *zGPU;
#else
    extern DenselySampledSpectrum *z;
    return *z;
#endif
}

}  // namespace Spectra

// Spectral Function Declarations
Spectrum GetNamedSpectrum(std::string name);

std::string FindMatchingNamedSpectrum(Spectrum s);

namespace Spectra {
PBRT_CPU_GPU inline const DenselySampledSpectrum &X();
PBRT_CPU_GPU inline const DenselySampledSpectrum &Y();
PBRT_CPU_GPU inline const DenselySampledSpectrum &Z();
}  // namespace Spectra

// Spectrum Inline Functions
PBRT_CPU_GPU inline Float InnerProduct(Spectrum f, Spectrum g) {
    Float integral = 0;
    for (Float lambda = Lambda_min; lambda <= Lambda_max; ++lambda)
        integral += f(lambda) * g(lambda);
    return integral;
}

// Spectrum Inline Method Definitions
PBRT_CPU_GPU inline Float Spectrum::operator()(Float lambda) const {
    auto op = [&](auto ptr) { return (*ptr)(lambda); };
    return Dispatch(op);
}

PBRT_CPU_GPU inline SampledSpectrum Spectrum::Sample(const SampledWavelengths &lambda) const {
    auto samp = [&](auto ptr) { return ptr->Sample(lambda); };
    return Dispatch(samp);
}

PBRT_CPU_GPU inline Float Spectrum::MaxValue() const {
    auto max = [&](auto ptr) { return ptr->MaxValue(); };
    return Dispatch(max);
}

}  // namespace pbrt

namespace std {

template <>
struct hash<pbrt::DenselySampledSpectrum> {
    PBRT_CPU_GPU
    size_t operator()(const pbrt::DenselySampledSpectrum &s) const {
        return pbrt::HashBuffer(s.values.data(), s.values.size());
    }
};

}  // namespace std

#endif  // PBRT_UTIL_SPECTRUM_H
