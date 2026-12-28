// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_MATERIALS_H
#define PBRT_MATERIALS_H

#include <pbrt/pbrt.h>

#include <pbrt/base/bssrdf.h>
#include <pbrt/base/material.h>
#include <pbrt/bsdf.h>
#include <pbrt/bssrdf.h>
#include <pbrt/interaction.h>
#include <pbrt/textures.h>
#include <pbrt/util/check.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/taggedptr.h>
#include <pbrt/util/transform.h>

#include <memory>
#include <string>
#include <type_traits>

namespace pbrt {

// MaterialEvalContext Definition
struct MaterialEvalContext : public TextureEvalContext {
    // MaterialEvalContext Public Methods
    MaterialEvalContext() = default;
    PBRT_CPU_GPU
    MaterialEvalContext(const SurfaceInteraction &si)
        : TextureEvalContext(si), wo(si.wo), ns(si.shading.n), dpdus(si.shading.dpdu) {}
    std::string ToString() const;

    Vector3f wo;
    Normal3f ns;
    Vector3f dpdus;
};

// NormalBumpEvalContext Definition
struct NormalBumpEvalContext {
    // NormalBumpEvalContext Public Methods
    NormalBumpEvalContext() = default;
    PBRT_CPU_GPU
    NormalBumpEvalContext(const SurfaceInteraction &si)
        : p(si.p()),
          uv(si.uv),
          n(si.n),
          dudx(si.dudx),
          dudy(si.dudy),
          dvdx(si.dvdx),
          dvdy(si.dvdy),
          dpdx(si.dpdx),
          dpdy(si.dpdy),
          faceIndex(si.faceIndex) {
        shading.n = si.shading.n;
        shading.dpdu = si.shading.dpdu;
        shading.dpdv = si.shading.dpdv;
        shading.dndu = si.shading.dndu;
        shading.dndv = si.shading.dndv;
    }
    std::string ToString() const;

    PBRT_CPU_GPU
    operator TextureEvalContext() const {
        return TextureEvalContext(p, dpdx, dpdy, n, uv, dudx, dudy, dvdx, dvdy,
                                  faceIndex);
    }

    // NormalBumpEvalContext Public Members
    Point3f p;
    Point2f uv;
    Normal3f n;
    struct {
        Normal3f n;
        Vector3f dpdu, dpdv;
        Normal3f dndu, dndv;
    } shading;
    Float dudx = 0, dudy = 0, dvdx = 0, dvdy = 0;
    Vector3f dpdx, dpdy;
    int faceIndex = 0;
};

// Normal Mapping Function Definitions
// Keep v4's uncontracted bilinear weights and frame transform. Layered
// materials hash the resulting local direction, including its low bits.
inline PBRT_CPU_GPU RGB SampleNormalMap(const Image &image, Point2f uv) {
    Point2i res = image.Resolution();
    Float x = uv.x * res.x - 0.5f, y = uv.y * res.y - 0.5f;
    int xi = pstd::floor(x), yi = pstd::floor(y);
    Float dx = x - xi, dy = y - yi;
    auto texel = [&](int i, int j) {
        RGB c = image.GetRGB({i, j}, WrapMode::Repeat);
#ifdef PBRT_FLOAT_AS_DOUBLE
        // LinearColorEncoding decodes bytes with / 255.f even in FP64.
        if (image.Format() == PixelFormat::U256)
            return RGB(float(c.r), float(c.g), float(c.b));
#endif
        return c;
    };
    return (1 - dx) * (1 - dy) * texel(xi, yi) + dx * (1 - dy) * texel(xi + 1, yi) +
           (1 - dx) * dy * texel(xi, yi + 1) + dx * dy * texel(xi + 1, yi + 1);
}

inline PBRT_CPU_GPU void NormalMap(const Image &normalMap,
                                   const NormalBumpEvalContext &ctx, Vector3f *dpdu,
                                   Vector3f *dpdv) {
    // Get normalized normal vector from normal map
    RGB n = SampleNormalMap(normalMap, Point2f(ctx.uv[0], 1 - ctx.uv[1]));
    Vector3f ns(2 * n.r - 1, 2 * n.g - 1, 2 * n.b - 1);
    ns = Normalize(ns);

    // Transform tangent-space normal to rendering space
    Frame frame = Frame::FromXZ(Normalize(ctx.shading.dpdu), Vector3f(ctx.shading.n));
    ns = ns.x * frame.x + ns.y * frame.y + ns.z * frame.z;

    // Find $\dpdu$ and $\dpdv$ that give shading normal
    Float ulen = Length(ctx.shading.dpdu), vlen = Length(ctx.shading.dpdv);
    *dpdu = Normalize(GramSchmidt(ctx.shading.dpdu, ns)) * ulen;
    *dpdv = Normalize(Cross(ns, *dpdu)) * vlen;
}

PBRT_CPU_GPU inline bool FloatTextureNeedsDifferentials(FloatTexture tex) {
    return tex && !tex.Is<FloatConstantTexture>();
}

PBRT_CPU_GPU inline bool SpectrumTextureNeedsDifferentials(SpectrumTexture tex) {
    return tex && !tex.Is<SpectrumConstantTexture>();
}

struct CachedConstSpectrum {
    Spectrum spec = nullptr;
    Float constVal = 0;
    bool isConstFloat = false;

    void Init(SpectrumTexture tex) {
        if (const SpectrumConstantTexture *ct =
                tex.CastOrNullptr<SpectrumConstantTexture>()) {
            spec = ct->Value();
            if (const ConstantSpectrum *cs = spec.CastOrNullptr<ConstantSpectrum>()) {
                isConstFloat = true;
                constVal = (*cs)(0);
            }
        }
    }

    PBRT_CPU_GPU bool IsValid() const { return bool(spec); }

    PBRT_CPU_GPU SampledSpectrum Sample(const SampledWavelengths &lambda) const {
        if (isConstFloat)
            return SampledSpectrum(constVal);
        return spec.Sample(lambda);
    }
};

// Bump Mapping Function Definitions
template <typename TextureEvaluator>
PBRT_CPU_GPU void BumpMap(TextureEvaluator texEval, FloatTexture displacement,
                          const NormalBumpEvalContext &ctx, Vector3f *dpdu,
                          Vector3f *dpdv) {
    DCHECK(texEval.CanEvaluate({displacement}, {}));
    // Compute offset positions and evaluate displacement texture
    TextureEvalContext shiftedCtx = ctx;
    // Shift _shiftedCtx_ _du_ in the $u$ direction
    Float du = .5f * (std::abs(ctx.dudx) + std::abs(ctx.dudy));
    if (du == 0)
        du = .0005f;
    shiftedCtx.p = ctx.p + du * ctx.shading.dpdu;
    shiftedCtx.uv = ctx.uv + Vector2f(du, 0.f);

    Float uDisplace = texEval(displacement, shiftedCtx);
    // Shift _shiftedCtx_ _dv_ in the $v$ direction
    Float dv = .5f * (std::abs(ctx.dvdx) + std::abs(ctx.dvdy));
    if (dv == 0)
        dv = .0005f;
    shiftedCtx.p = ctx.p + dv * ctx.shading.dpdv;
    shiftedCtx.uv = ctx.uv + Vector2f(0.f, dv);

    Float vDisplace = texEval(displacement, shiftedCtx);
    Float displace = texEval(displacement, ctx);

    // Compute bump-mapped differential geometry
    *dpdu = ctx.shading.dpdu + (uDisplace - displace) / du * Vector3f(ctx.shading.n) +
            displace * Vector3f(ctx.shading.dndu);
    *dpdv = ctx.shading.dpdv + (vDisplace - displace) / dv * Vector3f(ctx.shading.n) +
            displace * Vector3f(ctx.shading.dndv);
}

// DielectricMaterial Definition
class DielectricMaterial {
  public:
    // DielectricMaterial Type Definitions
    using BxDF = DielectricBxDF;
    using BSSRDF = void;

    // DielectricMaterial Public Methods
    DielectricMaterial(FloatTexture uRoughness, FloatTexture vRoughness, Spectrum eta,
                       FloatTexture displacement, Image *normalMap, bool remapRoughness)
        : normalMap(normalMap),
          displacement(displacement),
          uRoughness(uRoughness),
          vRoughness(vRoughness),
          remapRoughness(remapRoughness),
          eta(eta) {
        if (uRoughness.Is<FloatConstantTexture>() &&
            vRoughness.Is<FloatConstantTexture>()) {
            constRoughness = true;
            Float u = uRoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (vRoughness == uRoughness)
                          ? u
                          : vRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (vRoughness == uRoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constAlphaU = u;
            constAlphaV = v;
        }
        if (const ConstantSpectrum *cs = eta.CastOrNullptr<ConstantSpectrum>()) {
            constEta = true;
            constEtaVal = (*cs)(0);
            if (constEtaVal == 0)
                constEtaVal = 1;
        }
        needsDifferentials =
            bool(displacement) ||
            FloatTextureNeedsDifferentials(uRoughness) ||
            FloatTextureNeedsDifferentials(vRoughness);
    }

    static const char *Name() { return "DielectricMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({uRoughness, vRoughness}, {});
    }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }
    PBRT_CPU_GPU
    bool HasConstantBxDF() const { return constRoughness; }

    static DielectricMaterial *Create(const TextureParameterDictionary &parameters,
                                      Image *normalMap, const FileLoc *loc,
                                      Allocator alloc);

    std::string ToString() const;

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    PBRT_CPU_GPU DielectricBxDF GetBxDFConstant(Point2f,
                                                SampledWavelengths &lambda) const {
        Float sampledEta;
        if (constEta) {
            sampledEta = constEtaVal;
        } else {
            sampledEta = eta(lambda[0]);
            lambda.TerminateSecondary();
            if (sampledEta == 0)
                sampledEta = 1;
        }
        return DielectricBxDF(sampledEta,
                              TrowbridgeReitzDistribution(constAlphaU, constAlphaV));
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU DielectricBxDF GetBxDF(TextureEvaluator texEval,
                                        const MaterialEvalContext &ctx,
                                        SampledWavelengths &lambda) const {
        if (constRoughness)
            return GetBxDFConstant(ctx.uv, lambda);
        // Compute index of refraction for dielectric material
        Float sampledEta;
        if (constEta) {
            sampledEta = constEtaVal;
        } else {
            sampledEta = eta(lambda[0]);
            lambda.TerminateSecondary();
            if (sampledEta == 0)
                sampledEta = 1;
        }

        // Create microfacet distribution for dielectric material
        Float urough = texEval(uRoughness, ctx);
        if (remapRoughness)
            urough = TrowbridgeReitzDistribution::RoughnessToAlpha(urough);
        Float vrough;
        if (vRoughness == uRoughness) {
            vrough = urough;
        } else {
            vrough = texEval(vRoughness, ctx);
            if (remapRoughness)
                vrough = TrowbridgeReitzDistribution::RoughnessToAlpha(vrough);
        }
        TrowbridgeReitzDistribution distrib(urough, vrough);

        // Return BSDF for dielectric material
        return DielectricBxDF(sampledEta, distrib);
    }

  private:
    // DielectricMaterial Private Members
    Image *normalMap;
    FloatTexture displacement;
    FloatTexture uRoughness, vRoughness;
    bool remapRoughness;
    bool constRoughness = false;
    bool constEta = false;
    bool needsDifferentials = true;
    Float constAlphaU = 0, constAlphaV = 0, constEtaVal = 1.5f;
    Spectrum eta;
};

// ThinDielectricMaterial Definition
class ThinDielectricMaterial {
  public:
    using BxDF = ThinDielectricBxDF;
    using BSSRDF = void;
    // ThinDielectricMaterial Public Methods
    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return true;
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return true; }

    PBRT_CPU_GPU ThinDielectricBxDF GetBxDFConstant(Point2f,
                                                    SampledWavelengths &lambda) const {
        Float sampledEta;
        if (constEta) {
            sampledEta = constEtaVal;
        } else {
            sampledEta = eta(lambda[0]);
            lambda.TerminateSecondary();
            if (sampledEta == 0)
                sampledEta = 1;
        }
        return ThinDielectricBxDF(sampledEta);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU ThinDielectricBxDF GetBxDF(TextureEvaluator texEval,
                                            const MaterialEvalContext &ctx,
                                            SampledWavelengths &lambda) const {
        return GetBxDFConstant(ctx.uv, lambda);
    }

    ThinDielectricMaterial(Spectrum eta, FloatTexture displacement, Image *normalMap)
        : displacement(displacement), normalMap(normalMap), eta(eta) {
        if (const ConstantSpectrum *cs = eta.CastOrNullptr<ConstantSpectrum>()) {
            constEta = true;
            constEtaVal = (*cs)(0);
            if (constEtaVal == 0)
                constEtaVal = 1;
        }
    }

    static const char *Name() { return "ThinDielectricMaterial"; }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return bool(displacement); }

    static ThinDielectricMaterial *Create(const TextureParameterDictionary &parameters,
                                          Image *normalMap, const FileLoc *loc,
                                          Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // ThinDielectricMaterial Private Data
    FloatTexture displacement;
    Image *normalMap;
    Spectrum eta;
    bool constEta = false;
    Float constEtaVal = 1.5f;
};

// MixMaterial Definition
class MixMaterial {
  public:
    // MixMaterial Type Definitions
    using BxDF = void;
    using BSSRDF = void;

    // MixMaterial Public Methods
    inline MixMaterial(Material m[2], FloatTexture amount, uint64_t key0, uint64_t key1);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU Material ChooseMaterial(TextureEvaluator texEval,
                                         const MaterialEvalContext &ctx) const {
        Float amt = constAmount ? constAmountVal : texEval(amount, ctx);
        if (amt <= 0)
            return materials[0];
        if (amt >= 1)
            return materials[1];
        Float u = HashFloat(ctx.p, ctx.wo, keys[0], keys[1]);
        return (amt < u) ? materials[0] : materials[1];
    }

    PBRT_CPU_GPU
    Material GetMaterial(int i) const { return materials[i]; }

    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    PBRT_CPU_GPU
    bool AmountNeedsDifferentials() const { return amountNeedsDifferentials; }

    static const char *Name() { return "MixMaterial"; }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const {
#ifndef PBRT_IS_GPU_CODE
        LOG_FATAL("Shouldn't be called");
#endif
        return nullptr;
    }

    PBRT_CPU_GPU
    const Image *GetNormalMap() const {
#ifndef PBRT_IS_GPU_CODE
        LOG_FATAL("Shouldn't be called");
#endif
        return nullptr;
    }

    static MixMaterial *Create(Material materials[2], uint64_t key0, uint64_t key1,
                               const TextureParameterDictionary &parameters,
                               const FileLoc *loc, Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {
#ifndef PBRT_IS_GPU_CODE
        LOG_FATAL("Shouldn't be called");
#endif
    }

    PBRT_CPU_GPU bool HasSubsurfaceScattering() const { return hasSubsurface; }

    std::string ToString() const;

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({amount}, {});
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBxDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                              SampledWavelengths &lambda) const {
#ifndef PBRT_IS_GPU_CODE
        LOG_FATAL("MixMaterial::GetBxDF() shouldn't be called");
#endif
    }

  private:
    // MixMaterial Private Members
    FloatTexture amount;
    Material materials[2];
    uint64_t keys[2];
    bool needsDifferentials = true;
    bool amountNeedsDifferentials = true;
    bool constAmount = false;
    bool hasSubsurface = false;
    Float constAmountVal = 0.5f;
};

// HairMaterial Definition
class HairMaterial {
  public:
    using BxDF = HairBxDF;
    using BSSRDF = void;

    // HairMaterial Public Methods
    HairMaterial(SpectrumTexture sigma_a, SpectrumTexture color, FloatTexture eumelanin,
                 FloatTexture pheomelanin, FloatTexture eta, FloatTexture beta_m,
                 FloatTexture beta_n, FloatTexture alpha)
        : sigma_a(sigma_a),
          color(color),
          eumelanin(eumelanin),
          pheomelanin(pheomelanin),
          eta(eta),
          beta_m(beta_m),
          beta_n(beta_n),
          alpha(alpha),
          needsDifferentials(SpectrumTextureNeedsDifferentials(sigma_a) ||
                             SpectrumTextureNeedsDifferentials(color) ||
                             FloatTextureNeedsDifferentials(eumelanin) ||
                             FloatTextureNeedsDifferentials(pheomelanin) ||
                             FloatTextureNeedsDifferentials(eta) ||
                             FloatTextureNeedsDifferentials(beta_m) ||
                             FloatTextureNeedsDifferentials(beta_n) ||
                             FloatTextureNeedsDifferentials(alpha)) {
        if (eta.Is<FloatConstantTexture>() && beta_m.Is<FloatConstantTexture>() &&
            beta_n.Is<FloatConstantTexture>() && alpha.Is<FloatConstantTexture>()) {
            hasPrecomputed = true;
            Float bm = std::max<Float>(
                1e-2, std::min<Float>(1.0, beta_m.Cast<FloatConstantTexture>()->Value()));
            Float bn = std::max<Float>(
                1e-2, std::min<Float>(1.0, beta_n.Cast<FloatConstantTexture>()->Value()));
            Float a = alpha.Cast<FloatConstantTexture>()->Value();
            Float e = eta.Cast<FloatConstantTexture>()->Value();
            precomputed.Init(e, bm, bn, a);
            // Cache the divisor. Multiplying by a rounded reciprocal changes
            // the lobe probabilities even for a uniform gray material.
            reflectanceDenom = HairBxDFPrecomputed::ReflectanceDenominator(bn);
        }
        if (sigma_a) {
            constSigmaA.Init(sigma_a);
            if (constSigmaA.IsValid())
                sigmaACache = SigmaACache::ConstSigmaA;
        } else if (color) {
            constColor.Init(color);
            if (constColor.IsValid())
                sigmaACache = SigmaACache::ConstColor;
        } else if ((!eumelanin || eumelanin.Is<FloatConstantTexture>()) &&
                   (!pheomelanin || pheomelanin.Is<FloatConstantTexture>())) {
            Float ce = std::max(
                Float(0), eumelanin ? eumelanin.Cast<FloatConstantTexture>()->Value() : Float(0));
            Float cp = std::max(
                Float(0),
                pheomelanin ? pheomelanin.Cast<FloatConstantTexture>()->Value() : Float(0));
            constMelaninSigmaA = HairBxDF::SigmaAFromConcentration(ce, cp);
            sigmaACache = SigmaACache::ConstMelanin;
        }
    }

    static const char *Name() { return "HairMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({eumelanin, pheomelanin, eta, beta_m, beta_n, alpha},
                                   {sigma_a, color});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const {
        return hasPrecomputed && sigmaACache != SigmaACache::Dynamic;
    }

    PBRT_CPU_GPU HairBxDF GetBxDFConstant(Point2f uv, SampledWavelengths &lambda) const {
        SampledSpectrum sig_a;
        if (sigmaACache == SigmaACache::ConstSigmaA) {
            sig_a = ClampZero(constSigmaA.Sample(lambda));
        } else if (sigmaACache == SigmaACache::ConstColor) {
            SampledSpectrum c = Clamp(constColor.Sample(lambda), 0, 1);
            sig_a = HairBxDFPrecomputed::Absorption(c, reflectanceDenom);
        } else {
            sig_a = constMelaninSigmaA.Sample(lambda);
        }
        return HairBxDF(-1 + 2 * uv[1], precomputed, sig_a);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU HairBxDF GetBxDF(TextureEvaluator texEval,
                                  const MaterialEvalContext &ctx,
                                  SampledWavelengths &lambda) const {
        if (HasConstantBxDF())
            return GetBxDFConstant(ctx.uv, lambda);

        Float bm, bn, a, e;
        if (hasPrecomputed) {
            bm = precomputed.beta_m;
            bn = precomputed.beta_n;
            e = precomputed.eta;
            a = 0;
        } else {
            bm = std::max<Float>(1e-2, std::min<Float>(1.0, texEval(beta_m, ctx)));
            bn = std::max<Float>(1e-2, std::min<Float>(1.0, texEval(beta_n, ctx)));
            a = texEval(alpha, ctx);
            e = texEval(eta, ctx);
        }

        SampledSpectrum sig_a;
        if (sigmaACache == SigmaACache::ConstSigmaA) {
            sig_a = ClampZero(constSigmaA.Sample(lambda));
        } else if (sigmaACache == SigmaACache::ConstColor) {
            SampledSpectrum c = Clamp(constColor.Sample(lambda), 0, 1);
            sig_a = HairBxDF::SigmaAFromReflectance(c, bn, lambda);
        } else if (sigmaACache == SigmaACache::ConstMelanin) {
            sig_a = constMelaninSigmaA.Sample(lambda);
        } else if (sigma_a) {
            sig_a = ClampZero(texEval(sigma_a, ctx, lambda));
        } else if (color) {
            SampledSpectrum c = Clamp(texEval(color, ctx, lambda), 0, 1);
            sig_a = HairBxDF::SigmaAFromReflectance(c, bn, lambda);
        } else {
            CHECK(eumelanin || pheomelanin);
            Float ce = std::max(Float(0), eumelanin ? texEval(eumelanin, ctx) : 0);
            Float cp = std::max(Float(0), pheomelanin ? texEval(pheomelanin, ctx) : 0);
            sig_a = HairBxDF::SigmaAFromConcentration(ce, cp).Sample(lambda);
        }

        // Offset along width
        Float h = -1 + 2 * ctx.uv[1];
        if (hasPrecomputed)
            return HairBxDF(h, precomputed, sig_a);
        return HairBxDF(h, e, sig_a, bm, bn, a);
    }

    static HairMaterial *Create(const TextureParameterDictionary &parameters,
                                const FileLoc *loc, Allocator alloc);

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return nullptr; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return nullptr; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    enum class SigmaACache : uint8_t { Dynamic, ConstSigmaA, ConstColor, ConstMelanin };

    // HairMaterial Private Data
    SpectrumTexture sigma_a, color;
    FloatTexture eumelanin, pheomelanin, eta;
    FloatTexture beta_m, beta_n, alpha;
    HairBxDFPrecomputed precomputed;
    CachedConstSpectrum constSigmaA, constColor;
    RGBUnboundedSpectrum constMelaninSigmaA;
    Float reflectanceDenom = 0;
    SigmaACache sigmaACache = SigmaACache::Dynamic;
    bool hasPrecomputed = false;
    bool needsDifferentials = true;
};

// DiffuseMaterial Definition
class DiffuseMaterial {
  public:
    // DiffuseMaterial Type Definitions
    using BxDF = DiffuseBxDF;
    using BSSRDF = void;

    // DiffuseMaterial Public Methods
    static const char *Name() { return "DiffuseMaterial"; }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }
    PBRT_CPU_GPU
    bool HasConstantBxDF() const { return constReflectance.IsValid(); }

    static DiffuseMaterial *Create(const TextureParameterDictionary &parameters,
                                   Image *normalMap, const FileLoc *loc, Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda, void *) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

    DiffuseMaterial(SpectrumTexture reflectance, FloatTexture displacement,
                    Image *normalMap)
        : normalMap(normalMap),
          displacement(displacement),
          reflectance(reflectance),
          needsDifferentials(bool(displacement) ||
                             SpectrumTextureNeedsDifferentials(reflectance)) {
        constReflectance.Init(reflectance);
        if (constReflectance.isConstFloat)
            constReflectance.constVal = Clamp(constReflectance.constVal, 0, 1);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({}, {reflectance});
    }

    PBRT_CPU_GPU DiffuseBxDF GetBxDFConstant(Point2f, SampledWavelengths &lambda) const {
        if (constReflectance.isConstFloat)
            return DiffuseBxDF(SampledSpectrum(constReflectance.constVal));
        return DiffuseBxDF(Clamp(constReflectance.Sample(lambda), 0, 1));
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU DiffuseBxDF GetBxDF(TextureEvaluator texEval,
                                     const MaterialEvalContext &ctx,
                                     SampledWavelengths &lambda) const {
        if (constReflectance.IsValid())
            return GetBxDFConstant(ctx.uv, lambda);
        SampledSpectrum r = Clamp(texEval(reflectance, ctx, lambda), 0, 1);
        return DiffuseBxDF(r);
    }

  private:
    // DiffuseMaterial Private Members
    Image *normalMap;
    FloatTexture displacement;
    SpectrumTexture reflectance;
    CachedConstSpectrum constReflectance;
    bool needsDifferentials = true;
};

// ConductorMaterial Definition
class ConductorMaterial {
  public:
    using BxDF = ConductorBxDF;
    using BSSRDF = void;

    // ConductorMaterial Public Methods
    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({uRoughness, vRoughness}, {eta, k, reflectance});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return hasConstBxDF; }

    PBRT_CPU_GPU ConductorBxDF GetBxDFConstant(Point2f,
                                               SampledWavelengths &lambda) const {
        SampledSpectrum etas, ks;
        if (eta) {
            etas = constEta.Sample(lambda);
            ks = constK.Sample(lambda);
        } else {
            SampledSpectrum r = Clamp(constReflectance.Sample(lambda), 0, .9999);
            etas = SampledSpectrum(1.f);
            ks = 2 * Sqrt(r) / Sqrt(ClampZero(SampledSpectrum(1) - r));
        }
        return ConductorBxDF(TrowbridgeReitzDistribution(constAlphaU, constAlphaV), etas,
                             ks);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU ConductorBxDF GetBxDF(TextureEvaluator texEval,
                                       const MaterialEvalContext &ctx,
                                       SampledWavelengths &lambda) const {
        if (hasConstBxDF)
            return GetBxDFConstant(ctx.uv, lambda);
        // Return BSDF for _ConductorMaterial_
        Float uRough, vRough;
        if (constRoughness) {
            uRough = constAlphaU;
            vRough = constAlphaV;
        } else {
            uRough = texEval(uRoughness, ctx);
            if (remapRoughness)
                uRough = TrowbridgeReitzDistribution::RoughnessToAlpha(uRough);
            if (vRoughness == uRoughness) {
                vRough = uRough;
            } else {
                vRough = texEval(vRoughness, ctx);
                if (remapRoughness)
                    vRough = TrowbridgeReitzDistribution::RoughnessToAlpha(vRough);
            }
        }
        SampledSpectrum etas, ks;
        if (eta) {
            etas = constEta.IsValid() ? constEta.Sample(lambda)
                                      : texEval(eta, ctx, lambda);
            ks = constK.IsValid() ? constK.Sample(lambda) : texEval(k, ctx, lambda);
        } else {
            // Avoid r==0 NaN case...
            SampledSpectrum r = Clamp(constReflectance.IsValid()
                                          ? constReflectance.Sample(lambda)
                                          : texEval(reflectance, ctx, lambda),
                                      0, .9999);
            etas = SampledSpectrum(1.f);
            ks = 2 * Sqrt(r) / Sqrt(ClampZero(SampledSpectrum(1) - r));
        }
        TrowbridgeReitzDistribution distrib(uRough, vRough);
        return ConductorBxDF(distrib, etas, ks);
    }

    ConductorMaterial(SpectrumTexture eta, SpectrumTexture k, SpectrumTexture reflectance,
                      FloatTexture uRoughness, FloatTexture vRoughness,
                      FloatTexture displacement, Image *normalMap, bool remapRoughness)
        : displacement(displacement),
          normalMap(normalMap),
          eta(eta),
          k(k),
          reflectance(reflectance),
          uRoughness(uRoughness),
          vRoughness(vRoughness),
          remapRoughness(remapRoughness) {
        if (uRoughness.Is<FloatConstantTexture>() &&
            vRoughness.Is<FloatConstantTexture>()) {
            constRoughness = true;
            Float u = uRoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (vRoughness == uRoughness)
                          ? u
                          : vRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (vRoughness == uRoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constAlphaU = u;
            constAlphaV = v;
        }
        constEta.Init(eta);
        constK.Init(k);
        constReflectance.Init(reflectance);
        hasConstBxDF = constRoughness &&
                       (eta ? (constEta.IsValid() && constK.IsValid())
                            : constReflectance.IsValid());
        needsDifferentials =
            bool(displacement) ||
            SpectrumTextureNeedsDifferentials(eta) ||
            SpectrumTextureNeedsDifferentials(k) ||
            SpectrumTextureNeedsDifferentials(reflectance) ||
            FloatTextureNeedsDifferentials(uRoughness) ||
            FloatTextureNeedsDifferentials(vRoughness);
    }

    static const char *Name() { return "ConductorMaterial"; }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    static ConductorMaterial *Create(const TextureParameterDictionary &parameters,
                                     Image *normalMap, const FileLoc *loc,
                                     Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // ConductorMaterial Private Data
    FloatTexture displacement;
    Image *normalMap;
    SpectrumTexture eta, k, reflectance;
    CachedConstSpectrum constEta, constK, constReflectance;
    FloatTexture uRoughness, vRoughness;
    bool remapRoughness;
    bool constRoughness = false;
    bool hasConstBxDF = false;
    bool needsDifferentials = true;
    Float constAlphaU = 0, constAlphaV = 0;
};

// CoatedDiffuseMaterial Definition
class CoatedDiffuseMaterial {
  public:
    using BxDF = CoatedDiffuseBxDF;
    using BSSRDF = void;
    // CoatedDiffuseMaterial Public Methods
    CoatedDiffuseMaterial(SpectrumTexture reflectance, FloatTexture uRoughness,
                          FloatTexture vRoughness, FloatTexture thickness,
                          SpectrumTexture albedo, FloatTexture g, Spectrum eta,
                          FloatTexture displacement, Image *normalMap,
                          bool remapRoughness, int maxDepth, int nSamples)
        : displacement(displacement),
          normalMap(normalMap),
          reflectance(reflectance),
          uRoughness(uRoughness),
          vRoughness(vRoughness),
          thickness(thickness),
          albedo(albedo),
          g(g),
          eta(eta),
          remapRoughness(remapRoughness),
          maxDepth(maxDepth),
          nSamples(nSamples) {
        if (uRoughness.Is<FloatConstantTexture>() &&
            vRoughness.Is<FloatConstantTexture>()) {
            constRoughness = true;
            Float u = uRoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (vRoughness == uRoughness)
                          ? u
                          : vRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (vRoughness == uRoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constAlphaU = u;
            constAlphaV = v;
        }
        constReflectance.Init(reflectance);
        if (constReflectance.isConstFloat)
            constReflectance.constVal = Clamp(constReflectance.constVal, 0, 1);
        constAlbedo.Init(albedo);
        if (constAlbedo.isConstFloat)
            constAlbedo.constVal = Clamp(constAlbedo.constVal, 0, 1);
        if (const FloatConstantTexture *ct = thickness.CastOrNullptr<FloatConstantTexture>()) {
            constThickness = true;
            constThicknessVal = ct->Value();
        }
        if (const FloatConstantTexture *cg = g.CastOrNullptr<FloatConstantTexture>()) {
            constG = true;
            constGVal = Clamp(cg->Value(), -1, 1);
        }
        if (const ConstantSpectrum *cs = eta.CastOrNullptr<ConstantSpectrum>()) {
            constEta = true;
            constEtaVal = (*cs)(0);
            if (constEtaVal == 0)
                constEtaVal = 1;
        }
        hasConstBxDF = constRoughness && constReflectance.IsValid() &&
                       constAlbedo.IsValid() && constThickness && constG;
        needsDifferentials =
            bool(displacement) ||
            SpectrumTextureNeedsDifferentials(reflectance) ||
            SpectrumTextureNeedsDifferentials(albedo) ||
            FloatTextureNeedsDifferentials(uRoughness) ||
            FloatTextureNeedsDifferentials(vRoughness) ||
            FloatTextureNeedsDifferentials(thickness) ||
            FloatTextureNeedsDifferentials(g);
    }

    static const char *Name() { return "CoatedDiffuseMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({uRoughness, vRoughness, thickness, g},
                                   {reflectance, albedo});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return hasConstBxDF; }

    PBRT_CPU_GPU CoatedDiffuseBxDF GetBxDFConstant(Point2f,
                                                   SampledWavelengths &lambda) const {
        SampledSpectrum r = constReflectance.isConstFloat
                                ? SampledSpectrum(constReflectance.constVal)
                                : Clamp(constReflectance.Sample(lambda), 0, 1);
        SampledSpectrum a = constAlbedo.isConstFloat
                                ? SampledSpectrum(constAlbedo.constVal)
                                : Clamp(constAlbedo.Sample(lambda), 0, 1);
        Float sampledEta;
        if (constEta) {
            sampledEta = constEtaVal;
        } else {
            sampledEta = eta(lambda[0]);
            lambda.TerminateSecondary();
            if (sampledEta == 0)
                sampledEta = 1;
        }
        return CoatedDiffuseBxDF(
            DielectricBxDF(sampledEta,
                           TrowbridgeReitzDistribution(constAlphaU, constAlphaV)),
            DiffuseBxDF(r), constThicknessVal, a, constGVal, maxDepth, nSamples);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU CoatedDiffuseBxDF GetBxDF(TextureEvaluator texEval,
                                           const MaterialEvalContext &ctx,
                                           SampledWavelengths &lambda) const;

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    static CoatedDiffuseMaterial *Create(const TextureParameterDictionary &parameters,
                                         Image *normalMap, const FileLoc *loc,
                                         Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // CoatedDiffuseMaterial Private Members
    FloatTexture displacement;
    Image *normalMap;
    SpectrumTexture reflectance, albedo;
    CachedConstSpectrum constReflectance, constAlbedo;
    FloatTexture uRoughness, vRoughness, thickness, g;
    Spectrum eta;
    bool remapRoughness;
    bool constRoughness = false;
    bool constThickness = false, constG = false, constEta = false;
    bool hasConstBxDF = false;
    bool needsDifferentials = true;
    Float constAlphaU = 0, constAlphaV = 0;
    Float constThicknessVal = 0, constGVal = 0, constEtaVal = 1.5f;
    int maxDepth, nSamples;
};

// CoatedConductorMaterial Definition
class CoatedConductorMaterial {
  public:
    using BxDF = CoatedConductorBxDF;
    using BSSRDF = void;
    // CoatedConductorMaterial Public Methods
    CoatedConductorMaterial(FloatTexture interfaceURoughness,
                            FloatTexture interfaceVRoughness, FloatTexture thickness,
                            Spectrum interfaceEta, FloatTexture g, SpectrumTexture albedo,
                            FloatTexture conductorURoughness,
                            FloatTexture conductorVRoughness,
                            SpectrumTexture conductorEta, SpectrumTexture k,
                            SpectrumTexture reflectance, FloatTexture displacement,
                            Image *normalMap, bool remapRoughness, int maxDepth,
                            int nSamples)
        : displacement(displacement),
          normalMap(normalMap),
          interfaceURoughness(interfaceURoughness),
          interfaceVRoughness(interfaceVRoughness),
          thickness(thickness),
          interfaceEta(interfaceEta),
          albedo(albedo),
          g(g),
          conductorURoughness(conductorURoughness),
          conductorVRoughness(conductorVRoughness),
          conductorEta(conductorEta),
          k(k),
          reflectance(reflectance),
          remapRoughness(remapRoughness),
          maxDepth(maxDepth),
          nSamples(nSamples) {
        if (interfaceURoughness.Is<FloatConstantTexture>() &&
            interfaceVRoughness.Is<FloatConstantTexture>()) {
            constInterfaceRoughness = true;
            Float u = interfaceURoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (interfaceVRoughness == interfaceURoughness)
                          ? u
                          : interfaceVRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (interfaceVRoughness == interfaceURoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constInterfaceAlphaU = u;
            constInterfaceAlphaV = v;
        }
        if (conductorURoughness.Is<FloatConstantTexture>() &&
            conductorVRoughness.Is<FloatConstantTexture>()) {
            constConductorRoughness = true;
            Float u = conductorURoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (conductorVRoughness == conductorURoughness)
                          ? u
                          : conductorVRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (conductorVRoughness == conductorURoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constConductorAlphaU = u;
            constConductorAlphaV = v;
        }
        constAlbedo.Init(albedo);
        if (constAlbedo.isConstFloat)
            constAlbedo.constVal = Clamp(constAlbedo.constVal, 0, 1);
        constConductorEta.Init(conductorEta);
        constK.Init(k);
        constReflectance.Init(reflectance);
        if (const FloatConstantTexture *ct = thickness.CastOrNullptr<FloatConstantTexture>()) {
            constThickness = true;
            constThicknessVal = ct->Value();
        }
        if (const FloatConstantTexture *cg = g.CastOrNullptr<FloatConstantTexture>()) {
            constG = true;
            constGVal = Clamp(cg->Value(), -1, 1);
        }
        if (const ConstantSpectrum *cs = interfaceEta.CastOrNullptr<ConstantSpectrum>()) {
            constInterfaceEta = true;
            constInterfaceEtaVal = (*cs)(0);
            if (constInterfaceEtaVal == 0)
                constInterfaceEtaVal = 1;
        }
        hasConstBxDF = constInterfaceRoughness && constConductorRoughness &&
                       constThickness && constG && constAlbedo.IsValid() &&
                       (conductorEta ? (constConductorEta.IsValid() && constK.IsValid())
                                     : constReflectance.IsValid());
        needsDifferentials =
            bool(displacement) ||
            FloatTextureNeedsDifferentials(interfaceURoughness) ||
            FloatTextureNeedsDifferentials(interfaceVRoughness) ||
            FloatTextureNeedsDifferentials(thickness) ||
            FloatTextureNeedsDifferentials(g) ||
            SpectrumTextureNeedsDifferentials(albedo) ||
            FloatTextureNeedsDifferentials(conductorURoughness) ||
            FloatTextureNeedsDifferentials(conductorVRoughness) ||
            SpectrumTextureNeedsDifferentials(conductorEta) ||
            SpectrumTextureNeedsDifferentials(k) ||
            SpectrumTextureNeedsDifferentials(reflectance);
    }

    static const char *Name() { return "CoatedConductorMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({interfaceURoughness, interfaceVRoughness, thickness,
                                    g, conductorURoughness, conductorVRoughness},
                                   {conductorEta, k, reflectance, albedo});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return hasConstBxDF; }

    PBRT_CPU_GPU CoatedConductorBxDF GetBxDFConstant(Point2f,
                                                     SampledWavelengths &lambda) const {
        Float ieta;
        if (constInterfaceEta) {
            ieta = constInterfaceEtaVal;
        } else {
            ieta = interfaceEta(lambda[0]);
            lambda.TerminateSecondary();
            if (ieta == 0)
                ieta = 1;
        }
        SampledSpectrum ce, ck;
        if (conductorEta) {
            ce = constConductorEta.Sample(lambda);
            ck = constK.Sample(lambda);
        } else {
            SampledSpectrum r = Clamp(constReflectance.Sample(lambda), 0, .9999);
            ce = SampledSpectrum(1.f);
            ck = 2 * Sqrt(r) / Sqrt(ClampZero(SampledSpectrum(1) - r));
        }
        ce /= ieta;
        ck /= ieta;
        SampledSpectrum a = constAlbedo.isConstFloat
                                ? SampledSpectrum(constAlbedo.constVal)
                                : Clamp(constAlbedo.Sample(lambda), 0, 1);
        return CoatedConductorBxDF(
            DielectricBxDF(ieta, TrowbridgeReitzDistribution(constInterfaceAlphaU,
                                                             constInterfaceAlphaV)),
            ConductorBxDF(
                TrowbridgeReitzDistribution(constConductorAlphaU, constConductorAlphaV),
                ce, ck),
            constThicknessVal, a, constGVal, maxDepth, nSamples);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU CoatedConductorBxDF GetBxDF(TextureEvaluator texEval,
                                             const MaterialEvalContext &ctx,
                                             SampledWavelengths &lambda) const;

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    static CoatedConductorMaterial *Create(const TextureParameterDictionary &parameters,
                                           Image *normalMap, const FileLoc *loc,
                                           Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda, void *) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // CoatedConductorMaterial Private Members
    FloatTexture displacement;
    Image *normalMap;
    FloatTexture interfaceURoughness, interfaceVRoughness, thickness;
    Spectrum interfaceEta;
    FloatTexture g;
    SpectrumTexture albedo;
    FloatTexture conductorURoughness, conductorVRoughness;
    SpectrumTexture conductorEta, k, reflectance;
    CachedConstSpectrum constAlbedo, constConductorEta, constK, constReflectance;
    bool remapRoughness;
    bool constInterfaceRoughness = false, constConductorRoughness = false;
    bool constThickness = false, constG = false, constInterfaceEta = false;
    bool hasConstBxDF = false;
    bool needsDifferentials = true;
    Float constInterfaceAlphaU = 0, constInterfaceAlphaV = 0;
    Float constConductorAlphaU = 0, constConductorAlphaV = 0;
    Float constThicknessVal = 0, constGVal = 0, constInterfaceEtaVal = 1.5f;
    int maxDepth, nSamples;
};

// SubsurfaceMaterial Definition
class SubsurfaceMaterial {
  public:
    // SubsurfaceMaterial Type Definitions
    using BxDF = DielectricBxDF;
    using BSSRDF = TabulatedBSSRDF;

    // SubsurfaceMaterial Public Methods
    SubsurfaceMaterial(Float scale, SpectrumTexture sigma_a, SpectrumTexture sigma_s,
                       SpectrumTexture reflectance, SpectrumTexture mfp, Float g,
                       Float eta, FloatTexture uRoughness, FloatTexture vRoughness,
                       FloatTexture displacement, Image *normalMap, bool remapRoughness,
                       Allocator alloc)
        : displacement(displacement),
          normalMap(normalMap),
          scale(scale),
          sigma_a(sigma_a),
          sigma_s(sigma_s),
          reflectance(reflectance),
          mfp(mfp),
          uRoughness(uRoughness),
          vRoughness(vRoughness),
          eta(eta),
          remapRoughness(remapRoughness),
          table(100, 64, alloc) {
        ComputeBeamDiffusionBSSRDF(g, eta, &table);
        if (uRoughness.Is<FloatConstantTexture>() &&
            vRoughness.Is<FloatConstantTexture>()) {
            constRoughness = true;
            Float u = uRoughness.Cast<FloatConstantTexture>()->Value();
            Float v = (vRoughness == uRoughness)
                          ? u
                          : vRoughness.Cast<FloatConstantTexture>()->Value();
            if (remapRoughness) {
                u = TrowbridgeReitzDistribution::RoughnessToAlpha(u);
                v = (vRoughness == uRoughness)
                        ? u
                        : TrowbridgeReitzDistribution::RoughnessToAlpha(v);
            }
            constAlphaU = u;
            constAlphaV = v;
        }
        needsDifferentials =
            bool(displacement) ||
            SpectrumTextureNeedsDifferentials(sigma_a) ||
            SpectrumTextureNeedsDifferentials(sigma_s) ||
            SpectrumTextureNeedsDifferentials(reflectance) ||
            SpectrumTextureNeedsDifferentials(mfp) ||
            FloatTextureNeedsDifferentials(uRoughness) ||
            FloatTextureNeedsDifferentials(vRoughness);
    }

    static const char *Name() { return "SubsurfaceMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({uRoughness, vRoughness}, {sigma_a, sigma_s});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return constRoughness; }

    PBRT_CPU_GPU DielectricBxDF GetBxDFConstant(Point2f, SampledWavelengths &) const {
        return DielectricBxDF(eta,
                              TrowbridgeReitzDistribution(constAlphaU, constAlphaV));
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU DielectricBxDF GetBxDF(TextureEvaluator texEval,
                                        const MaterialEvalContext &ctx,
                                        SampledWavelengths &lambda) const {
        // Initialize BSDF for _SubsurfaceMaterial_
        Float urough, vrough;
        if (constRoughness) {
            urough = constAlphaU;
            vrough = constAlphaV;
        } else {
            urough = texEval(uRoughness, ctx);
            if (remapRoughness)
                urough = TrowbridgeReitzDistribution::RoughnessToAlpha(urough);
            if (vRoughness == uRoughness) {
                vrough = urough;
            } else {
                vrough = texEval(vRoughness, ctx);
                if (remapRoughness)
                    vrough = TrowbridgeReitzDistribution::RoughnessToAlpha(vrough);
            }
        }
        TrowbridgeReitzDistribution distrib(urough, vrough);

        // Initialize _bsdf_ for smooth or rough dielectric
        return DielectricBxDF(eta, distrib);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU TabulatedBSSRDF GetBSSRDF(TextureEvaluator texEval,
                                           const MaterialEvalContext &ctx,
                                           SampledWavelengths &lambda) const {
        SampledSpectrum sig_a, sig_s;
        if (sigma_a && sigma_s) {
            // Evaluate textures for $\sigma_\roman{a}$ and $\sigma_\roman{s}$
            sig_a = ClampZero(scale * texEval(sigma_a, ctx, lambda));
            sig_s = ClampZero(scale * texEval(sigma_s, ctx, lambda));

        } else {
            // Compute _sig_a_ and _sig_s_ from reflectance and mfp
            DCHECK(reflectance && mfp);
            SampledSpectrum mfree = ClampZero(scale * texEval(mfp, ctx, lambda));
            SampledSpectrum r = Clamp(texEval(reflectance, ctx, lambda), 0, 1);
            SubsurfaceFromDiffuse(table, r, mfree, &sig_a, &sig_s);
        }
        return TabulatedBSSRDF(ctx.p, ctx.ns, ctx.wo, eta, sig_a, sig_s, &table);
    }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    PBRT_CPU_GPU
    static constexpr bool HasSubsurfaceScattering() { return true; }

    static SubsurfaceMaterial *Create(const TextureParameterDictionary &parameters,
                                      Image *normalMap, const FileLoc *loc,
                                      Allocator alloc);

    std::string ToString() const;

  private:
    // SubsurfaceMaterial Private Members
    FloatTexture displacement;
    Image *normalMap;
    SpectrumTexture sigma_a, sigma_s, reflectance, mfp;
    Float scale, eta;
    FloatTexture uRoughness, vRoughness;
    bool remapRoughness;
    bool constRoughness = false;
    bool needsDifferentials = true;
    Float constAlphaU = 0, constAlphaV = 0;
    BSSRDFTable table;
};

// DiffuseTransmissionMaterial Definition
class DiffuseTransmissionMaterial {
  public:
    using BxDF = DiffuseTransmissionBxDF;
    using BSSRDF = void;
    // DiffuseTransmissionMaterial Public Methods
    DiffuseTransmissionMaterial(SpectrumTexture reflectance,
                                SpectrumTexture transmittance, FloatTexture displacement,
                                Image *normalMap, Float scale)
        : displacement(displacement),
          normalMap(normalMap),
          reflectance(reflectance),
          transmittance(transmittance),
          scale(scale),
          needsDifferentials(bool(displacement) ||
                             SpectrumTextureNeedsDifferentials(reflectance) ||
                             SpectrumTextureNeedsDifferentials(transmittance)) {
        constReflectance.Init(reflectance);
        constTransmittance.Init(transmittance);
        if (constReflectance.isConstFloat)
            constReflectance.constVal = Clamp(scale * constReflectance.constVal, 0, 1);
        if (constTransmittance.isConstFloat)
            constTransmittance.constVal = Clamp(scale * constTransmittance.constVal, 0, 1);
        hasConstBxDF = constReflectance.IsValid() && constTransmittance.IsValid();
    }

    static const char *Name() { return "DiffuseTransmissionMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return texEval.CanEvaluate({}, {reflectance, transmittance});
    }

    PBRT_CPU_GPU bool HasConstantBxDF() const { return hasConstBxDF; }

    PBRT_CPU_GPU DiffuseTransmissionBxDF GetBxDFConstant(Point2f,
                                                         SampledWavelengths &lambda) const {
        SampledSpectrum r = constReflectance.isConstFloat
                                ? SampledSpectrum(constReflectance.constVal)
                                : Clamp(scale * constReflectance.Sample(lambda), 0, 1);
        SampledSpectrum t = constTransmittance.isConstFloat
                                ? SampledSpectrum(constTransmittance.constVal)
                                : Clamp(scale * constTransmittance.Sample(lambda), 0, 1);
        return DiffuseTransmissionBxDF(r, t);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU DiffuseTransmissionBxDF GetBxDF(TextureEvaluator texEval,
                                                 const MaterialEvalContext &ctx,
                                                 SampledWavelengths &lambda) const {
        if (hasConstBxDF)
            return GetBxDFConstant(ctx.uv, lambda);
        SampledSpectrum r =
            constReflectance.isConstFloat
                ? SampledSpectrum(constReflectance.constVal)
                : Clamp(scale * (constReflectance.IsValid()
                                     ? constReflectance.Sample(lambda)
                                     : texEval(reflectance, ctx, lambda)),
                        0, 1);
        SampledSpectrum t =
            constTransmittance.isConstFloat
                ? SampledSpectrum(constTransmittance.constVal)
                : Clamp(scale * (constTransmittance.IsValid()
                                     ? constTransmittance.Sample(lambda)
                                     : texEval(transmittance, ctx, lambda)),
                        0, 1);
        return DiffuseTransmissionBxDF(r, t);
    }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return needsDifferentials; }

    static DiffuseTransmissionMaterial *Create(
        const TextureParameterDictionary &parameters, Image *normalMap,
        const FileLoc *loc, Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // DiffuseTransmissionMaterial Private Data
    FloatTexture displacement;
    Image *normalMap;
    SpectrumTexture reflectance, transmittance;
    CachedConstSpectrum constReflectance, constTransmittance;
    Float scale;
    bool hasConstBxDF = false;
    bool needsDifferentials = true;
};

// MeasuredMaterial Definition
class MeasuredMaterial {
  public:
    using BxDF = MeasuredBxDF;
    using BSSRDF = void;
    // MeasuredMaterial Public Methods
    PBRT_CPU_GPU bool HasConstantBxDF() const { return true; }

    PBRT_CPU_GPU MeasuredBxDF GetBxDFConstant(Point2f, SampledWavelengths &lambda) const {
        return MeasuredBxDF(brdf, lambda);
    }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU MeasuredBxDF GetBxDF(TextureEvaluator texEval,
                                      const MaterialEvalContext &ctx,
                                      SampledWavelengths &lambda) const {
        return MeasuredBxDF(brdf, lambda);
    }

    MeasuredMaterial(const std::string &filename, FloatTexture displacement,
                     Image *normalMap, Allocator alloc);

    static const char *Name() { return "MeasuredMaterial"; }

    template <typename TextureEvaluator>
    PBRT_CPU_GPU bool CanEvaluateTextures(TextureEvaluator texEval) const {
        return true;
    }

    PBRT_CPU_GPU
    FloatTexture GetDisplacement() const { return displacement; }
    PBRT_CPU_GPU
    const Image *GetNormalMap() const { return normalMap; }
    PBRT_CPU_GPU
    bool NeedsDifferentials() const { return bool(displacement); }

    static MeasuredMaterial *Create(const TextureParameterDictionary &parameters,
                                    Image *normalMap, const FileLoc *loc,
                                    Allocator alloc);

    template <typename TextureEvaluator>
    PBRT_CPU_GPU void GetBSSRDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                                SampledWavelengths &lambda, void *) const {}

    PBRT_CPU_GPU static constexpr bool HasSubsurfaceScattering() { return false; }

    std::string ToString() const;

  private:
    // MeasuredMaterial Private Members
    FloatTexture displacement;
    Image *normalMap;
    const MeasuredBxDFData *brdf;
};

// Material Inline Method Definitions
template <typename TextureEvaluator>
inline BSDF Material::GetBSDF(TextureEvaluator texEval, const MaterialEvalContext &ctx,
                              SampledWavelengths &lambda,
                              ScratchBuffer &scratchBuffer) const {
    // Define _getBSDF_ lambda function for _Material::GetBSDF()_
    auto getBSDF = [&](auto mtl) -> BSDF {
        using ConcreteMtl = typename std::remove_reference_t<decltype(*mtl)>;
        using ConcreteBxDF = typename ConcreteMtl::BxDF;
        if constexpr (std::is_same_v<ConcreteBxDF, void>)
            return BSDF();
        else {
            // Allocate memory for _ConcreteBxDF_ and return _BSDF_ for material
            ConcreteBxDF *bxdf = scratchBuffer.Alloc<ConcreteBxDF>();
            *bxdf = mtl->GetBxDF(texEval, ctx, lambda);
            return BSDF(ctx.ns, ctx.dpdus, bxdf);
        }
    };

    return DispatchCPU(getBSDF);
}

template <typename TextureEvaluator>
PBRT_CPU_GPU inline bool Material::CanEvaluateTextures(TextureEvaluator texEval) const {
    auto eval = [&](auto ptr) { return ptr->CanEvaluateTextures(texEval); };
    return Dispatch(eval);
}

template <typename TextureEvaluator>
inline BSSRDF Material::GetBSSRDF(TextureEvaluator texEval,
                                  const MaterialEvalContext &ctx,
                                  SampledWavelengths &lambda,
                                  ScratchBuffer &scratchBuffer) const {
    auto get = [&](auto mtl) -> BSSRDF {
        using Material = typename std::remove_reference_t<decltype(*mtl)>;
        using MaterialBSSRDF = typename Material::BSSRDF;
        if constexpr (std::is_same_v<MaterialBSSRDF, void>)
            return nullptr;
        else {
            MaterialBSSRDF *bssrdf = scratchBuffer.Alloc<MaterialBSSRDF>();
            *bssrdf = mtl->GetBSSRDF(texEval, ctx, lambda);
            return BSSRDF(bssrdf);
        }
    };
    return DispatchCPU(get);
}

PBRT_CPU_GPU inline bool Material::HasSubsurfaceScattering() const {
    auto has = [&](auto ptr) { return ptr->HasSubsurfaceScattering(); };
    return Dispatch(has);
}

PBRT_CPU_GPU inline FloatTexture Material::GetDisplacement() const {
    auto disp = [&](auto ptr) { return ptr->GetDisplacement(); };
    return Dispatch(disp);
}

PBRT_CPU_GPU inline const Image *Material::GetNormalMap() const {
    auto nmap = [&](auto ptr) { return ptr->GetNormalMap(); };
    return Dispatch(nmap);
}

PBRT_CPU_GPU inline bool Material::NeedsDifferentials() const {
    if (!ptr())
        return false;
    auto needs = [&](auto ptr) { return ptr->NeedsDifferentials(); };
    return Dispatch(needs);
}

inline MixMaterial::MixMaterial(Material m[2], FloatTexture amount, uint64_t key0,
                                uint64_t key1)
    : amount(amount), keys{key0, key1} {
    materials[0] = m[0];
    materials[1] = m[1];
    if (const FloatConstantTexture *ca = amount.CastOrNullptr<FloatConstantTexture>()) {
        constAmount = true;
        constAmountVal = ca->Value();
    }
    amountNeedsDifferentials = FloatTextureNeedsDifferentials(amount);
    needsDifferentials = amountNeedsDifferentials ||
                         (materials[0] && materials[0].NeedsDifferentials()) ||
                         (materials[1] && materials[1].NeedsDifferentials());
    hasSubsurface = (materials[0] && materials[0].HasSubsurfaceScattering()) ||
                    (materials[1] && materials[1].HasSubsurfaceScattering());
}

}  // namespace pbrt

#endif  // PBRT_MATERIALS_H
