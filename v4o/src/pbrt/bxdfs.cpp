// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/bxdfs.h>

#include <pbrt/bssrdf.h>
#include <pbrt/interaction.h>
#include <pbrt/measured.h>
#include <pbrt/media.h>
#include <pbrt/options.h>
#include <pbrt/util/check.h>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/cpumath.h>
#include <pbrt/util/error.h>
#include <pbrt/util/file.h>
#include <pbrt/util/float.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/log.h>
#include <pbrt/util/math.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/print.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/stats.h>

#include <unordered_map>

namespace pbrt {

std::string ToString(BxDFReflTransFlags flags) {
    if (flags == BxDFReflTransFlags::Unset)
        return "Unset";
    std::string s;
    if (flags & BxDFReflTransFlags::Reflection)
        s += "Reflection,";
    if (flags & BxDFReflTransFlags::Transmission)
        s += "Transmission,";
    return s;
}

std::string ToString(BxDFFlags flags) {
    if (flags == BxDFFlags::Unset)
        return "Unset";
    std::string s;
    if (flags & BxDFFlags::Reflection)
        s += "Reflection,";
    if (flags & BxDFFlags::Transmission)
        s += "Transmission,";
    if (flags & BxDFFlags::Diffuse)
        s += "Diffuse,";
    if (flags & BxDFFlags::Glossy)
        s += "Glossy,";
    if (flags & BxDFFlags::Specular)
        s += "Specular,";
    return s;
}

std::string ToString(TransportMode mode) {
    return mode == TransportMode::Radiance ? "Radiance" : "Importance";
}

// BxDF Method Definitions
std::string DiffuseBxDF::ToString() const {
    return StringPrintf("[ DiffuseBxDF R: %s ]", R);
}
std::string DiffuseTransmissionBxDF::ToString() const {
    return StringPrintf("[ DiffuseTransmissionBxDF R: %s T: %s ]", R, T);
}

template <typename TopBxDF, typename BottomBxDF, bool twoSided>
std::string LayeredBxDF<TopBxDF, BottomBxDF, twoSided>::ToString() const {
    return StringPrintf(
        "[ LayeredBxDF top: %s bottom: %s thickness: %f albedo: %s g: %f ]", top, bottom,
        thickness, albedo, g);
}

// DielectricBxDF Method Definitions
PBRT_CPU_GPU pstd::optional<BSDFSample> DielectricBxDF::Sample_f(
    Vector3f wo, Float uc, Point2f u, TransportMode mode,
    BxDFReflTransFlags sampleFlags) const {
    if (eta == 1 || mfDistrib.EffectivelySmooth()) {
        // Sample perfect specular dielectric BSDF
        Float R = FrDielectric(CosTheta(wo), eta), T = 1 - R;
        // Compute probabilities _pr_ and _pt_ for sampling reflection and transmission
        Float pr = R, pt = T;
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            pr = 0;
        if (!(sampleFlags & BxDFReflTransFlags::Transmission))
            pt = 0;
        if (pr == 0 && pt == 0)
            return {};

        if (uc < pr / (pr + pt)) {
            // Sample perfect specular dielectric BRDF
            Vector3f wi(-wo.x, -wo.y, wo.z);
            SampledSpectrum fr(R / AbsCosTheta(wi));
            return BSDFSample(fr, wi, pr / (pr + pt), BxDFFlags::SpecularReflection);

        } else {
            // Sample perfect specular dielectric BTDF
            // Compute ray direction for specular transmission
            Vector3f wi;
            Float etap;
            bool valid = Refract(wo, Normal3f(0, 0, 1), eta, &etap, &wi);
            CHECK_RARE(1e-5f, !valid);
            if (!valid)
                return {};

            SampledSpectrum ft(T / AbsCosTheta(wi));
            // Account for non-symmetry with transmission to different medium
            if (mode == TransportMode::Radiance)
                ft /= Sqr(etap);

            return BSDFSample(ft, wi, pt / (pr + pt), BxDFFlags::SpecularTransmission,
                              etap);
        }

    } else {
        // Sample rough dielectric BSDF
        Vector3f wm = mfDistrib.Sample_wm(wo, u);
        Float dotWoWm = Dot(wo, wm);
        Float R = FrDielectric(dotWoWm, eta);
        Float T = 1 - R;
        // Compute probabilities _pr_ and _pt_ for sampling reflection and transmission
        Float pr = R, pt = T;
        if (!(sampleFlags & BxDFReflTransFlags::Reflection))
            pr = 0;
        if (!(sampleFlags & BxDFReflTransFlags::Transmission))
            pt = 0;
        if (pr == 0 && pt == 0)
            return {};

        Float pdf;
        if (uc < pr / (pr + pt)) {
            // Sample reflection at rough dielectric interface
            Vector3f wi = Reflect(wo, wm);
            if (!SameHemisphere(wo, wi))
                return {};
            // Compute PDF of rough dielectric reflection
            pdf = mfDistrib.PDF(wo, wm) / (4 * std::abs(dotWoWm)) * pr / (pr + pt);

            DCHECK(!IsNaN(pdf));
            SampledSpectrum f(mfDistrib.D(wm) * mfDistrib.G(wo, wi) * R /
                              (4 * CosTheta(wi) * CosTheta(wo)));
            return BSDFSample(f, wi, pdf, BxDFFlags::GlossyReflection);

        } else {
            // Sample transmission at rough dielectric interface
            Float etap;
            Vector3f wi;
            bool tir = !Refract(wo, (Normal3f)wm, eta, &etap, &wi);
            CHECK_RARE(1e-5f, tir);
            if (SameHemisphere(wo, wi) || wi.z == 0 || tir)
                return {};
            // Compute PDF of rough dielectric transmission
            Float denom = Sqr(Dot(wi, wm) + dotWoWm / etap);
            Float dwm_dwi = AbsDot(wi, wm) / denom;
            pdf = mfDistrib.PDF(wo, wm) * dwm_dwi * pt / (pr + pt);

            CHECK(!IsNaN(pdf));
            // Evaluate BRDF and return _BSDFSample_ for rough transmission
            SampledSpectrum ft(T * mfDistrib.D(wm) * mfDistrib.G(wo, wi) *
                               std::abs(Dot(wi, wm) * dotWoWm /
                                        (CosTheta(wi) * CosTheta(wo) * denom)));
            // Account for non-symmetry with transmission to different medium
            if (mode == TransportMode::Radiance)
                ft /= Sqr(etap);

            return BSDFSample(ft, wi, pdf, BxDFFlags::GlossyTransmission, etap);
        }
    }
}

// The layered TRT estimate uses the same direction and PDF as Sample_f.
PBRT_CPU_GPU TransmissionSample DielectricBxDF::SampleTransmission(
    Vector3f wo, Point2f u, TransportMode mode) const {
    auto bs = Sample_f(wo, 0, u, mode, BxDFReflTransFlags::Transmission);
    if (!bs || !bs->f || !bs->pdf)
        return {};
    return {bs->wi, bs->pdf};
}

PBRT_CPU_GPU SampledSpectrum DielectricBxDF::f(Vector3f wo, Vector3f wi, TransportMode mode) const {
    if (eta == 1 || mfDistrib.EffectivelySmooth())
        return SampledSpectrum(0.f);
    // Evaluate rough dielectric BSDF
    // Compute generalized half vector _wm_
    Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
    bool reflect = cosTheta_i * cosTheta_o > 0;
    Float etap = 1;
    if (!reflect)
        etap = cosTheta_o > 0 ? eta : (1 / eta);
    Vector3f wm = wi * etap + wo;
    CHECK_RARE(1e-5f, LengthSquared(wm) == 0);
    if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0)
        return {};
    wm = FaceForward(Normalize(wm), Normal3f(0, 0, 1));

    // Discard backfacing microfacets
    if (Dot(wm, wi) * cosTheta_i < 0 || Dot(wm, wo) * cosTheta_o < 0)
        return {};

    Float F = FrDielectric(Dot(wo, wm), eta);
    if (reflect) {
        // Compute reflection at rough dielectric interface
        return SampledSpectrum(mfDistrib.D(wm) * mfDistrib.G(wo, wi) * F /
                               std::abs(4 * cosTheta_i * cosTheta_o));

    } else {
        // Compute transmission at rough dielectric interface
        Float denom = Sqr(Dot(wi, wm) + Dot(wo, wm) / etap) * cosTheta_i * cosTheta_o;
        Float ft = mfDistrib.D(wm) * (1 - F) * mfDistrib.G(wo, wi) *
                   std::abs(Dot(wi, wm) * Dot(wo, wm) / denom);
        // Account for non-symmetry with transmission to different medium
        if (mode == TransportMode::Radiance)
            ft /= Sqr(etap);

        return SampledSpectrum(ft);
    }
}

PBRT_CPU_GPU Float DielectricBxDF::PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                          BxDFReflTransFlags sampleFlags) const {
    if (eta == 1 || mfDistrib.EffectivelySmooth())
        return 0;
    // Evaluate sampling PDF of rough dielectric BSDF
    // Compute generalized half vector _wm_
    Float cosTheta_o = CosTheta(wo), cosTheta_i = CosTheta(wi);
    bool reflect = cosTheta_i * cosTheta_o > 0;
    Float etap = 1;
    if (!reflect)
        etap = cosTheta_o > 0 ? eta : (1 / eta);
    Vector3f wm = wi * etap + wo;
    CHECK_RARE(1e-5f, LengthSquared(wm) == 0);
    if (cosTheta_i == 0 || cosTheta_o == 0 || LengthSquared(wm) == 0)
        return {};
    wm = FaceForward(Normalize(wm), Normal3f(0, 0, 1));

    // Discard backfacing microfacets
    if (Dot(wm, wi) * cosTheta_i < 0 || Dot(wm, wo) * cosTheta_o < 0)
        return {};

    // Determine Fresnel reflectance of rough dielectric boundary
    Float R = FrDielectric(Dot(wo, wm), eta);
    Float T = 1 - R;

    // Compute probabilities _pr_ and _pt_ for sampling reflection and transmission
    Float pr = R, pt = T;
    if (!(sampleFlags & BxDFReflTransFlags::Reflection))
        pr = 0;
    if (!(sampleFlags & BxDFReflTransFlags::Transmission))
        pt = 0;
    if (pr == 0 && pt == 0)
        return {};

    // Return PDF for rough dielectric
    Float pdf;
    if (reflect) {
        // Compute PDF of rough dielectric reflection
        pdf = mfDistrib.PDF(wo, wm) / (4 * AbsDot(wo, wm)) * pr / (pr + pt);

    } else {
        // Compute PDF of rough dielectric transmission
        Float denom = Sqr(Dot(wi, wm) + Dot(wo, wm) / etap);
        Float dwm_dwi = AbsDot(wi, wm) / denom;
        pdf = mfDistrib.PDF(wo, wm) * dwm_dwi * pt / (pr + pt);
    }
    return pdf;
}

std::string DielectricBxDF::ToString() const {
    return StringPrintf("[ DielectricBxDF eta: %f mfDistrib: %s ]", eta,
                        mfDistrib.ToString());
}

std::string ThinDielectricBxDF::ToString() const {
    return StringPrintf("[ ThinDielectricBxDF eta: %f ]", eta);
}

std::string ConductorBxDF::ToString() const {
    return StringPrintf("[ ConductorBxDF mfDistrib: %s eta: %s k: %s ]", mfDistrib, eta,
                        k);
}

// HairBxDF Method Definitions
PBRT_CPU_GPU void HairBxDFPrecomputed::Init(Float etaIn, Float betaM, Float betaN,
                                            Float alpha) {
    CHECK(betaM >= 0 && betaM <= 1);
    CHECK(betaN >= 0 && betaN <= 1);
    eta = etaIn;
    beta_m = betaM;
    beta_n = betaN;
    v[0] = Sqr(0.726f * beta_m + 0.812f * Sqr(beta_m) + 3.7f * Pow<20>(beta_m));
    v[1] = .25f * v[0];
    v[2] = 4 * v[0];
    v[3] = v[2];
    for (int p = 0; p <= 3; ++p) {
        // Cache only subexpressions that preserve v4's rounding order.
        mpConst[p] = v[p] <= .1 ? math::log(1 / (2 * v[p]))
                               : math::sinh(1 / v[p]) * 2 * v[p];
        expNeg2InvV[p] = FastExp(-2 / v[p]);
    }

    static const Float SqrtPiOver8 = 0.626657069f;
    s = SqrtPiOver8 * (0.265f * beta_n + 1.194f * Sqr(beta_n) + 5.372f * Pow<22>(beta_n));
    DCHECK(!IsNaN(s));
    cdfNegPi = LogisticCDF(-Pi, s);
    cdfPosPi = LogisticCDF(Pi, s);

    sin2kAlpha[0] = math::sin(Radians(alpha));
    cos2kAlpha[0] = SafeSqrt(1 - Sqr(sin2kAlpha[0]));
    for (int i = 1; i < 3; ++i) {
        sin2kAlpha[i] = 2 * cos2kAlpha[i - 1] * sin2kAlpha[i - 1];
        cos2kAlpha[i] = Sqr(cos2kAlpha[i - 1]) - Sqr(sin2kAlpha[i - 1]);
    }
}

PBRT_CPU_GPU HairBxDF::HairBxDF(Float h, Float eta, const SampledSpectrum &sigma_a,
                                Float beta_m, Float beta_n, Float alpha)
    : h(h), gamma_o(SafeASin(h)), sigma_a(sigma_a) {
    CHECK(h >= -1 && h <= 1);
    pre.Init(eta, beta_m, beta_n, alpha);
}

PBRT_CPU_GPU HairBxDF::HairBxDF(Float h, const HairBxDFPrecomputed &pre,
                                const SampledSpectrum &sigma_a)
    : pre(pre), h(h), gamma_o(SafeASin(h)), sigma_a(sigma_a) {
    CHECK(h >= -1 && h <= 1);
}

PBRT_CPU_GPU HairBxDF::Lobes HairBxDF::Prepare(Vector3f wo, bool needPDF) const {
    Lobes l;
    Float so = wo.x, co = SafeSqrt(1 - Sqr(so));
    for (int p = 0; p < pMax; ++p) {
        int k = p == 0 ? 1 : (p == 1 ? 0 : 2);
        Float sa = p == 0 ? -pre.sin2kAlpha[k] : pre.sin2kAlpha[k];
        Float ca = pre.cos2kAlpha[k];
        l.sinTheta[p] = so * ca + co * sa;
        l.cosTheta[p] = std::abs(co * ca - so * sa);
    }
    l.sinTheta[pMax] = so;
    l.cosTheta[pMax] = co;

    auto length = [&](Float sinTheta, Float *gamma) {
        Float cosTheta_t = SafeSqrt(1 - Sqr(sinTheta / pre.eta));
        Float etap = SafeSqrt(Sqr(pre.eta) - Sqr(sinTheta)) / co;
        Float sinGamma_t = h / etap;
        if (gamma)
            *gamma = SafeASin(sinGamma_t);
        return 2 * SafeSqrt(1 - Sqr(sinGamma_t)) / cosTheta_t;
    };
    auto attenuation = [&](Float distance) {
        SampledSpectrum T;
        for (int i = 0; i < NSpectrumSamples; ++i)
            T[i] = math::exp(-sigma_a[i] * distance);
        return Ap(co, pre.eta, h, T);
    };

    Float distance = length(so, &l.gamma_t);
    l.ap = attenuation(distance);
    if (needPDF) {
        // ApPDF starts from cos(theta_o). Its reconstructed sine can round
        // differently, changing the CDF used to remap the azimuth sample.
        Float pdfDistance = length(SafeSqrt(1 - Sqr(co)), nullptr);
        const auto &ap = pdfDistance == distance ? l.ap : attenuation(pdfDistance);
        Float sum = 0;
        for (int p = 0; p <= pMax; ++p) {
            l.weights[p] = ap[p].Average();
            sum += l.weights[p];
        }
        for (Float &w : l.weights)
            w /= sum;
    }
    return l;
}

PBRT_CPU_GPU SampledSpectrum HairBxDF::Evaluate(const Lobes &l, Vector3f wi, Float phi,
                                               Float *pdf, bool needF,
                                               const Float *samplePhi) const {
    Float si = wi.x, ci = SafeSqrt(1 - Sqr(si));
    SampledSpectrum fsum(0);
    Float density = 0;
    for (int p = 0; p <= pMax; ++p) {
        Float mp = Mp(p, ci, l.cosTheta[p], si, l.sinTheta[p]);
        if (p == pMax) {
            if (needF)
                fsum += mp * l.ap[p] / (2 * Pi);
            if (pdf)
                density += mp * l.weights[p] * (1 / (2 * Pi));
        } else {
            Float np = Np(phi, p, l.gamma_t);
            if (needF)
                fsum += mp * l.ap[p] * np;
            if (pdf)
                density += mp * l.weights[p] * (samplePhi ? Np(*samplePhi, p, l.gamma_t) : np);
        }
    }
    if (pdf)
        *pdf = density;
    if (needF && AbsCosTheta(wi) > 0)
        fsum /= AbsCosTheta(wi);
    return fsum;
}

PBRT_CPU_GPU SampledSpectrum HairBxDF::f(Vector3f wo, Vector3f wi, TransportMode mode) const {
    Float phi = math::atan2(wi.z, wi.y) - math::atan2(wo.z, wo.y);
    return Evaluate(Prepare(wo, false), wi, phi, nullptr, true);
}

PBRT_CPU_GPU SampledSpectrum HairBxDF::f_and_PDF(Vector3f wo, Vector3f wi, Float *pdf,
                                                TransportMode mode) const {
    Float phi = math::atan2(wi.z, wi.y) - math::atan2(wo.z, wo.y);
    return Evaluate(Prepare(wo, true), wi, phi, pdf, true);
}

PBRT_CPU_GPU pstd::optional<BSDFSample> HairBxDF::Sample_f(
    Vector3f wo, Float uc, Point2f u, TransportMode mode, BxDFReflTransFlags sampleFlags) const {
    Lobes l = Prepare(wo, true);
    int p = SampleDiscrete(l.weights, uc, nullptr, &uc);
    Float cosTheta = 1 + pre.v[p] * math::log(std::max<Float>(u[0], 1e-5) +
                                             (1 - u[0]) * pre.expNeg2InvV[p]);
    Float sinTheta = SafeSqrt(1 - Sqr(cosTheta));
    Float sinTheta_i = -cosTheta * l.sinTheta[p] +
                       sinTheta * math::cos(2 * Pi * u[1]) * l.cosTheta[p];
    Float cosTheta_i = SafeSqrt(1 - Sqr(sinTheta_i));
    Float dphi;
    if (p < pMax) {
        Float x = SampleLogistic(Lerp(uc, pre.cdfNegPi, pre.cdfPosPi), pre.s);
        dphi = Phi(p, gamma_o, l.gamma_t) + Clamp(x, -Pi, Pi);
    } else
        dphi = 2 * Pi * uc;
    Float phi_o = math::atan2(wo.z, wo.y), phi_i = phi_o + dphi;
    Vector3f wi(sinTheta_i, cosTheta_i * math::cos(phi_i), cosTheta_i * math::sin(phi_i));

    // The PDF uses the sampled angle. Evaluate f at the actual direction,
    // which can differ after wrapping and rounding the sine and cosine.
    Float pdf, phi = math::atan2(wi.z, wi.y) - phi_o;
    SampledSpectrum value = Evaluate(l, wi, phi, &pdf, true, &dphi);
    return BSDFSample(value, wi, pdf, Flags());
}

PBRT_CPU_GPU Float HairBxDF::PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                                BxDFReflTransFlags sampleFlags) const {
    Float pdf, phi = math::atan2(wi.z, wi.y) - math::atan2(wo.z, wo.y);
    Evaluate(Prepare(wo, true), wi, phi, &pdf, false);
    return pdf;
}

PBRT_CPU_GPU RGBUnboundedSpectrum HairBxDF::SigmaAFromConcentration(Float ce, Float cp) {
    RGB eumelaninSigma_a(0.419f, 0.697f, 1.37f);
    RGB pheomelaninSigma_a(0.187f, 0.4f, 1.05f);
    RGB sigma_a = ce * eumelaninSigma_a + cp * pheomelaninSigma_a;
#ifdef PBRT_IS_GPU_CODE
    return RGBUnboundedSpectrum(*RGBColorSpace_sRGB, sigma_a);
#else
    return RGBUnboundedSpectrum(*RGBColorSpace::sRGB, sigma_a);
#endif
}

PBRT_CPU_GPU SampledSpectrum HairBxDF::SigmaAFromReflectance(const SampledSpectrum &c, Float beta_n,
                                                const SampledWavelengths &lambda) {
    return HairBxDFPrecomputed::Absorption(
        c, HairBxDFPrecomputed::ReflectanceDenominator(beta_n));
}

std::string HairBxDF::ToString() const {
    return StringPrintf(
        "[ HairBxDF h: %f eta: %f beta_m: %f beta_n: %f v[0]: %f s: %f sigma_a: %s ]", h,
        pre.eta, pre.beta_m, pre.beta_n, pre.v[0], pre.s, sigma_a);
}

// *****************************************************************************
// Tensor file I/O
// *****************************************************************************

class Tensor {
  public:
    // Data type of the tensor's fields
    enum Type {
        /* Invalid/unspecified */
        Invalid = 0,

        /* Signed and unsigned integer values */
        UInt8,
        Int8,
        UInt16,
        Int16,
        UInt32,
        Int32,
        UInt64,
        Int64,

        /* Floating point values */
        Float16,
        Float32,
        Float64,
    };

    struct Field {
        // Data type of the tensor's fields
        Type dtype;

        // Offset in the file
        size_t offset;

        /// Specifies both rank and size along each dimension
        std::vector<size_t> shape;

        /// Pointer to the start of the tensor
        std::unique_ptr<uint8_t[]> data;
    };

    /// Load a tensor file into memory
    Tensor(const std::string &filename);

    /// Does the file contain a field of the specified name?
    bool has_field(const std::string &name) const;

    /// Return a data structure with information about the specified field
    const Field &field(const std::string &name) const;

    /// Return a human-readable summary
    std::string ToString() const;

    /// Return the total size of the tensor's data
    size_t size() const { return m_size; }

    std::string filename() const { return m_filename; }

  private:
    std::unordered_map<std::string, Field> m_fields;
    std::string m_filename;
    size_t m_size;
};

static std::ostream &operator<<(std::ostream &os, Tensor::Type value) {
    switch (value) {
    case Tensor::Invalid:
        os << "invalid";
        break;
    case Tensor::UInt8:
        os << "uint8_t";
        break;
    case Tensor::Int8:
        os << "int8_t";
        break;
    case Tensor::UInt16:
        os << "uint16_t";
        break;
    case Tensor::Int16:
        os << "int16_t";
        break;
    case Tensor::UInt32:
        os << "uint32_t";
        break;
    case Tensor::Int32:
        os << "int8_t";
        break;
    case Tensor::UInt64:
        os << "uint64_t";
        break;
    case Tensor::Int64:
        os << "int64_t";
        break;
    case Tensor::Float16:
        os << "float16_t";
        break;
    case Tensor::Float32:
        os << "float32_t";
        break;
    case Tensor::Float64:
        os << "float64_t";
        break;
    default:
        os << "unknown";
        break;
    }
    return os;
}

static size_t type_size(Tensor::Type value) {
    switch (value) {
    case Tensor::Invalid:
        return 0;
        break;
    case Tensor::UInt8:
        return 1;
        break;
    case Tensor::Int8:
        return 1;
        break;
    case Tensor::UInt16:
        return 2;
        break;
    case Tensor::Int16:
        return 2;
        break;
    case Tensor::UInt32:
        return 4;
        break;
    case Tensor::Int32:
        return 4;
        break;
    case Tensor::UInt64:
        return 8;
        break;
    case Tensor::Int64:
        return 8;
        break;
    case Tensor::Float16:
        return 2;
        break;
    case Tensor::Float32:
        return 4;
        break;
    case Tensor::Float64:
        return 8;
        break;
    default:
        return 0;
        break;
    }
}

Tensor::Tensor(const std::string &filename) : m_filename(filename) {
    // Helpful macros to limit error-handling code duplication
#ifdef ASSERT
#undef ASSERT
#endif  // ASSERT

#define ASSERT(cond, msg)                            \
    do {                                             \
        if (!(cond)) {                               \
            fclose(file);                            \
            ErrorExit("%s: Tensor: " msg, filename); \
        }                                            \
    } while (0)

#define SAFE_READ(vars, size, count) \
    ASSERT(fread(vars, size, count, file) == (count), "Unable to read " #vars ".")

    FILE *file = FOpenRead(filename);
    if (file == NULL)
        ErrorExit("%s: unable to open file", filename);

    ASSERT(!fseek(file, 0, SEEK_END), "Unable to seek to end of file.");

    long size = ftell(file);
    ASSERT(size != -1, "Unable to tell file cursor position.");
    m_size = static_cast<size_t>(size);
    rewind(file);

    ASSERT(m_size >= 12 + 2 + 4, "Invalid tensor file: too small, truncated?");

    uint8_t header[12], version[2];
    uint32_t n_fields;
    SAFE_READ(header, sizeof(*header), 12);
    SAFE_READ(version, sizeof(*version), 2);
    SAFE_READ(&n_fields, sizeof(n_fields), 1);

    ASSERT(memcmp(header, "tensor_file", 12) == 0,
           "Invalid tensor file: invalid header.");
    ASSERT(version[0] == 1 && version[1] == 0,
           "Invalid tensor file: unknown file version.");

    for (uint32_t i = 0; i < n_fields; ++i) {
        uint8_t dtype;
        uint16_t name_length, ndim;
        uint64_t offset;

        SAFE_READ(&name_length, sizeof(name_length), 1);
        std::string name(name_length, '\0');
        SAFE_READ((char *)name.data(), 1, name_length);
        SAFE_READ(&ndim, sizeof(ndim), 1);
        SAFE_READ(&dtype, sizeof(dtype), 1);
        SAFE_READ(&offset, sizeof(offset), 1);
        ASSERT(dtype != Invalid && dtype <= Float64,
               "Invalid tensor file: unknown type.");

        std::vector<size_t> shape(ndim);
        size_t total_size = type_size((Type)dtype);  // no need to check here, line 43
                                                     // already removes invalid types
        for (size_t j = 0; j < (size_t)ndim; ++j) {
            uint64_t size_value;
            SAFE_READ(&size_value, sizeof(size_value), 1);
            shape[j] = (size_t)size_value;
            total_size *= shape[j];
        }

        auto data = std::unique_ptr<uint8_t[]>(new uint8_t[total_size]);

        long cur_pos = ftell(file);
        ASSERT(cur_pos != -1, "Unable to tell current cursor position.");
        ASSERT(fseek(file, offset, SEEK_SET) != -1, "Unable to seek to tensor offset.");
        SAFE_READ(data.get(), 1, total_size);
        ASSERT(fseek(file, cur_pos, SEEK_SET) != -1,
               "Unable to seek back to current position");

        m_fields[name] =
            Field{(Type)dtype, static_cast<size_t>(offset), shape, std::move(data)};
    }

    fclose(file);

#undef SAFE_READ
#undef ASSERT
}

/// Does the file contain a field of the specified name?
bool Tensor::has_field(const std::string &name) const {
    return m_fields.find(name) != m_fields.end();
}

/// Return a data structure with information about the specified field
const Tensor::Field &Tensor::field(const std::string &name) const {
    auto it = m_fields.find(name);
    CHECK(it != m_fields.end());
    return it->second;
}

/// Return a human-readable summary
std::string Tensor::ToString() const {
    std::ostringstream oss;
    oss << "Tensor[" << std::endl
        << "  filename = \"" << m_filename << "\"," << std::endl
        << "  size = " << size() << "," << std::endl
        << "  fields = {" << std::endl;

    size_t ctr = 0;
    for (const auto &it : m_fields) {
        oss << "    \"" << it.first << "\""
            << " => [" << std::endl
            << "      dtype = " << it.second.dtype << "," << std::endl
            << "      offset = " << it.second.offset << "," << std::endl
            << "      shape = [";
        const auto &shape = it.second.shape;
        for (size_t j = 0; j < shape.size(); ++j) {
            oss << shape[j];
            if (j + 1 < shape.size())
                oss << ", ";
        }

        oss << "]" << std::endl;

        oss << "    ]";
        if (++ctr < m_fields.size())
            oss << ",";
        oss << std::endl;
    }

    oss << "  }" << std::endl << "]";

    return oss.str();
}

STAT_MEMORY_COUNTER("Memory/Measured BRDF data", measuredBRDFBytes);

MeasuredBxDFData *MeasuredBxDFData::Create(const std::string &filename, Allocator alloc) {
    Tensor tf = Tensor(filename);
    auto &theta_i = tf.field("theta_i");
    auto &phi_i = tf.field("phi_i");
    auto &ndf = tf.field("ndf");
    auto &sigma = tf.field("sigma");
    auto &vndf = tf.field("vndf");
    auto &spectra = tf.field("spectra");
    auto &luminance = tf.field("luminance");
    auto &wavelengths = tf.field("wavelengths");
    auto &description = tf.field("description");
    auto &jacobian = tf.field("jacobian");

    if (!(description.shape.size() == 1 && description.dtype == Tensor::UInt8 &&

          theta_i.shape.size() == 1 && theta_i.dtype == Tensor::Float32 &&

          phi_i.shape.size() == 1 && phi_i.dtype == Tensor::Float32 &&

          wavelengths.shape.size() == 1 && wavelengths.dtype == Tensor::Float32 &&

          ndf.shape.size() == 2 && ndf.dtype == Tensor::Float32 &&

          sigma.shape.size() == 2 && sigma.dtype == Tensor::Float32 &&

          vndf.shape.size() == 4 && vndf.dtype == Tensor::Float32 &&
          vndf.shape[0] == phi_i.shape[0] && vndf.shape[1] == theta_i.shape[0] &&

          luminance.shape.size() == 4 && luminance.dtype == Tensor::Float32 &&
          luminance.shape[0] == phi_i.shape[0] &&
          luminance.shape[1] == theta_i.shape[0] &&
          luminance.shape[2] == luminance.shape[3] &&

          spectra.dtype == Tensor::Float32 && spectra.shape.size() == 5 &&
          spectra.shape[0] == phi_i.shape[0] && spectra.shape[1] == theta_i.shape[0] &&
          spectra.shape[2] == wavelengths.shape[0] &&
          spectra.shape[3] == spectra.shape[4] &&

          luminance.shape[2] == spectra.shape[3] &&
          luminance.shape[3] == spectra.shape[4] &&

          jacobian.shape.size() == 1 && jacobian.shape[0] == 1 &&
          jacobian.dtype == Tensor::UInt8)) {
        Error("%s: invalid BRDF file structure: %s", filename, tf);
        return nullptr;
    }

    MeasuredBxDFData *brdf = alloc.new_object<MeasuredBxDFData>(alloc);
    brdf->filename = filename;
    brdf->isotropic = phi_i.shape[0] <= 2;

    if (!brdf->isotropic) {
        float *phi_i_data = (float *)phi_i.data.get();
        int reduction =
            (int)std::rint((2 * Pi) / (phi_i_data[phi_i.shape[0] - 1] - phi_i_data[0]));
        if (reduction != 1)
            ErrorExit("%s: reduction %d (!= 1) not supported", filename, reduction);
    }

    /* Construct NDF interpolant data structure */
    brdf->ndf = PiecewiseLinear2D<0>(alloc, (float *)ndf.data.get(), ndf.shape[1],
                                     ndf.shape[0], {}, {}, false, false);

    /* Construct projected surface area interpolant data structure */
    brdf->sigma = PiecewiseLinear2D<0>(alloc, (float *)sigma.data.get(), sigma.shape[1],
                                       sigma.shape[0], {}, {}, false, false);

    /* Construct VNDF warp data structure */
    brdf->vndf = PiecewiseLinear2D<2>(
        alloc, (float *)vndf.data.get(), vndf.shape[3], vndf.shape[2],
        {{(int)phi_i.shape[0], (int)theta_i.shape[0]}},
        {{(const float *)phi_i.data.get(), (const float *)theta_i.data.get()}});

    /* Construct Luminance warp data structure */
    brdf->luminance = PiecewiseLinear2D<2>(
        alloc, (float *)luminance.data.get(), luminance.shape[3], luminance.shape[2],
        {{(int)phi_i.shape[0], (int)theta_i.shape[0]}},
        {{(const float *)phi_i.data.get(), (const float *)theta_i.data.get()}});

    /* Copy wavelength information */
    size_t size = wavelengths.shape[0];
    brdf->wavelengths.resize(size);
    for (size_t i = 0; i < size; ++i)
        brdf->wavelengths[i] = ((const float *)wavelengths.data.get())[i];

    /* Construct spectral interpolant */
    brdf->spectra = PiecewiseLinear2D<3, Float>(
        alloc, (float *)spectra.data.get(), spectra.shape[4], spectra.shape[3],
        {{(int)phi_i.shape[0], (int)theta_i.shape[0], (int)wavelengths.shape[0]}},
        {{(const float *)phi_i.data.get(), (const float *)theta_i.data.get(),
          (const float *)wavelengths.data.get()}},
        false, false);

    measuredBRDFBytes += sizeof(MeasuredBxDFData) + 4 * brdf->wavelengths.size() +
                         brdf->ndf.BytesUsed() + brdf->sigma.BytesUsed() +
                         brdf->vndf.BytesUsed() + brdf->luminance.BytesUsed() +
                         brdf->spectra.BytesUsed();

    return brdf;
}

MeasuredBxDFData *MeasuredBxDF::BRDFDataFromFile(const std::string &filename,
                                                 Allocator alloc) {
    static std::map<std::string, MeasuredBxDFData *> loadedData;
    if (loadedData.find(filename) == loadedData.end())
        loadedData[filename] = MeasuredBxDFData::Create(filename, alloc);
    return loadedData[filename];
}

// MeasuredBxDF Method Definitions
PBRT_CPU_GPU SampledSpectrum MeasuredBxDF::f(Vector3f wo, Vector3f wi,
                                             TransportMode mode) const {
    // Check for valid reflection configurations
    if (!SameHemisphere(wo, wi))
        return SampledSpectrum(0);
    if (wo.z < 0) {
        wo = -wo;
        wi = -wi;
    }

    // Determine half-direction vector $\wm$
    Vector3f wm = wi + wo;
    if (LengthSquared(wm) == 0)
        return SampledSpectrum(0);
    wm = Normalize(wm);

    // Map $\wo$ and $\wm$ to the unit square $[0,\,1]^2$
    Float theta_o = SphericalTheta(wo), phi_o = math::atan2(wo.y, wo.x);
    Float sinTheta_m = std::sqrt(Sqr(wm.x) + Sqr(wm.y));
    Float theta_m = math::atan2(sinTheta_m, wm.z), phi_m = math::atan2(wm.y, wm.x);
    Point2f u_wo(theta2u(theta_o), phi2u(phi_o));
    Point2f u_wm(theta2u(theta_m), phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m));
    u_wm[1] = u_wm[1] - pstd::floor(u_wm[1]);

    // Evaluate inverse parameterization $R^{-1}$ and spectral 5D interpolant
    // sharing (phi_o, theta_o) lookup across vndf and spectra
    PiecewiseLinear2DParam2 params2 = brdf->vndf.LookupParams2(phi_o, theta_o);
    PLSample ui = brdf->vndf.InvertWithParams(u_wm, params2);

    // Evaluate spectral 5D interpolant
    SampledSpectrum fr;
    if constexpr (NSpectrumSamples == 4) {
        pstd::array<Float, 4> vals = brdf->spectra.Evaluate4(ui.p, params2, lambda);
        for (int i = 0; i < 4; ++i)
            fr[i] = std::max<Float>(0, vals[i]);
    } else {
        for (int i = 0; i < NSpectrumSamples; ++i)
            fr[i] = std::max<Float>(0, brdf->spectra.Evaluate(ui.p, phi_o, theta_o, lambda[i]));
    }

    // Return measured BRDF value
    return fr * brdf->ndf.Evaluate(u_wm) /
           (4 * brdf->sigma.Evaluate(u_wo) * CosTheta(wi));
}

PBRT_CPU_GPU pstd::optional<BSDFSample> MeasuredBxDF::Sample_f(Vector3f wo, Float uc, Point2f u,
                                                  TransportMode mode,
                                                  BxDFReflTransFlags sampleFlags) const {
    // Check flags and detect interactions in lower hemisphere
    if (!(sampleFlags & BxDFReflTransFlags::Reflection))
        return {};
    bool flipWi = false;
    if (wo.z <= 0) {
        wo = -wo;
        flipWi = true;
    }

    // Initialize parameters of conditional distribution (shared across luminance, vndf, spectra)
    Float theta_o = SphericalTheta(wo), phi_o = math::atan2(wo.y, wo.x);
    PiecewiseLinear2DParam2 params2 = brdf->luminance.LookupParams2(phi_o, theta_o);

    // Warp sample using luminance distribution
    auto s = brdf->luminance.SampleWithParams(u, params2);
    u = s.p;
    Float lum_pdf = s.pdf;
    if (!(lum_pdf > 0) || !IsFinite(lum_pdf))
        return {};

    // Sample visible normal distribution of measured BRDF
    s = brdf->vndf.SampleWithParams(u, params2);
    Point2f u_wm = s.p;
    Float pdf = s.pdf;
    if (!(pdf > 0) || !IsFinite(pdf))
        return {};

    // Map from microfacet normal to incident direction
    Float phi_m = u2phi(u_wm.y), theta_m = u2theta(u_wm.x);
    if (brdf->isotropic)
        phi_m += phi_o;
    Float sinTheta_m = math::sin(theta_m), cosTheta_m = math::cos(theta_m);
    Vector3f wm = SphericalDirection(sinTheta_m, cosTheta_m, phi_m);
    Vector3f wi = Reflect(wo, wm);
    if (wi.z <= 0)
        return {};

    // At the pole or azimuth seam, rounding wi can move the reconstructed
    // normal to the other side of the table. Keep the sampled side when a
    // nearby angle suffices, then use the density of the returned direction.
    Float extent = Dot(wo, wm) * sinTheta_m;
    if (extent * std::min(u_wm.y, 1 - u_wm.y) <= std::sqrt(1 - OneMinusEpsilon)) {
        Float phi = u2phi(u_wm.y);
        for (int step = 0; step < 2; ++step) {
            Vector3f m = wo + wi;
            if (LengthSquared(m) == 0)
                return {};
            m = Normalize(m);
            Float azimuth = math::atan2(m.y, m.x);
            Float y = phi2u(brdf->isotropic ? azimuth - phi_o : azimuth);
            y -= pstd::floor(y);
            if (std::abs(y - u_wm.y) <= .5f)
                break;
            phi = phi > 0 ? NextFloatDown(phi) : NextFloatUp(phi);
            Vector3f next = SphericalDirection(sinTheta_m, cosTheta_m,
                                               brdf->isotropic ? phi + phi_o : phi);
            Vector3f candidate = Reflect(wo, next);
            if (candidate.z <= 0)
                break;
            wi = candidate;
        }
        Float density = PDF(wo, wi, mode, sampleFlags);
        if (!(density > 0) || !IsFinite(density))
            return {};
        return BSDFSample(f(wo, wi, mode), flipWi ? -wi : wi, density,
                          BxDFFlags::GlossyReflection);
    }

    // Interpolate spectral BRDF
    SampledSpectrum fr(0);
    if constexpr (NSpectrumSamples == 4) {
        pstd::array<Float, 4> vals = brdf->spectra.Evaluate4(u, params2, lambda);
        for (int i = 0; i < 4; ++i)
            fr[i] = std::max<Float>(0, vals[i]);
    } else {
        for (int i = 0; i < NSpectrumSamples; ++i)
            fr[i] = std::max<Float>(0, brdf->spectra.Evaluate(u, phi_o, theta_o, lambda[i]));
    }

    Point2f u_wo(theta2u(theta_o), phi2u(phi_o));
    fr *= brdf->ndf.Evaluate(u_wm) / (4 * brdf->sigma.Evaluate(u_wo) * AbsCosTheta(wi));
    pdf /= 4 * Dot(wo, wm) * std::max<Float>(2 * Sqr(Pi) * u_wm.x * sinTheta_m, 1e-6f);

    // Handle interactions in lower hemisphere
    if (flipWi)
        wi = -wi;

    return BSDFSample(fr, wi, pdf * lum_pdf, BxDFFlags::GlossyReflection);
}

PBRT_CPU_GPU Float MeasuredBxDF::PDF(Vector3f wo, Vector3f wi, TransportMode mode,
                        BxDFReflTransFlags sampleFlags) const {
    if (!(sampleFlags & BxDFReflTransFlags::Reflection))
        return 0;
    if (!SameHemisphere(wo, wi))
        return 0;
    if (wo.z < 0) {
        wo = -wo;
        wi = -wi;
    }

    Vector3f wm = wi + wo;
    if (LengthSquared(wm) == 0)
        return 0;
    wm = Normalize(wm);

    /* Cartesian -> spherical coordinates */
    Float theta_o = SphericalTheta(wo), phi_o = math::atan2(wo.y, wo.x);
    Float sinTheta_m = std::sqrt(Sqr(wm.x) + Sqr(wm.y));
    Float theta_m = math::atan2(sinTheta_m, wm.z), phi_m = math::atan2(wm.y, wm.x);

    /* Spherical coordinates -> unit coordinate system */
    Point2f u_wm(theta2u(theta_m), phi2u(brdf->isotropic ? (phi_m - phi_o) : phi_m));
    u_wm.y = u_wm.y - pstd::floor(u_wm.y);

    PiecewiseLinear2DParam2 params2 = brdf->vndf.LookupParams2(phi_o, theta_o);
    auto ui = brdf->vndf.InvertWithParams(u_wm, params2);
    Point2f sample = ui.p;
    Float vndfPDF = ui.pdf;

    Float pdf = brdf->luminance.EvaluateWithParams(sample, params2);
    Float jacobian =
        4.f * Dot(wo, wm) * std::max<Float>(2 * Sqr(Pi) * u_wm.x * sinTheta_m, 1e-6f);
    return vndfPDF * pdf / jacobian;
}

std::string MeasuredBxDF::ToString() const {
    return StringPrintf("[ MeasuredBxDF brdf: %s ]", *brdf);
}

std::string NormalizedFresnelBxDF::ToString() const {
    return StringPrintf("[ NormalizedFresnelBxDF eta: %f ]", eta);
}

// BxDF Method Definitions
PBRT_CPU_GPU SampledSpectrum BxDF::rho(Vector3f wo, pstd::span<const Float> uc,
                          pstd::span<const Point2f> u2) const {
    if (wo.z == 0)
        return {};
    SampledSpectrum r(0.);
    DCHECK_EQ(uc.size(), u2.size());
    for (size_t i = 0; i < uc.size(); ++i) {
        // Compute estimate of $\rho_\roman{hd}$
        pstd::optional<BSDFSample> bs = Sample_f(wo, uc[i], u2[i]);
        if (bs && bs->pdf > 0)
            r += bs->f * AbsCosTheta(bs->wi) / bs->pdf;
    }
    return r / uc.size();
}

SampledSpectrum BxDF::rho(pstd::span<const Point2f> u1, pstd::span<const Float> uc,
                          pstd::span<const Point2f> u2) const {
    DCHECK_EQ(uc.size(), u1.size());
    DCHECK_EQ(u1.size(), u2.size());
    SampledSpectrum r(0.f);
    for (size_t i = 0; i < uc.size(); ++i) {
        // Compute estimate of $\rho_\roman{hh}$
        Vector3f wo = SampleUniformHemisphere(u1[i]);
        if (wo.z == 0)
            continue;
        Float pdfo = UniformHemispherePDF();
        pstd::optional<BSDFSample> bs = Sample_f(wo, uc[i], u2[i]);
        if (bs && bs->pdf > 0)
            r += bs->f * AbsCosTheta(bs->wi) * AbsCosTheta(wo) / (pdfo * bs->pdf);
    }
    return r / (Pi * uc.size());
}

std::string BxDF::ToString() const {
    auto toStr = [](auto ptr) { return ptr->ToString(); };
    return DispatchCPU(toStr);
}

template class LayeredBxDF<DielectricBxDF, DiffuseBxDF, true>;
template class LayeredBxDF<DielectricBxDF, ConductorBxDF, true>;

}  // namespace pbrt
