// zig/src/core/bssrdf.zig — Exact pbrt-v4 100x64 TabulatedBSSRDF, Beam Diffusion Table Cache & Presets.
// Zero-CRT pure Zig 0.17.1 matching pbrt-v4 & c/ parity (both FP32 and FP64).
const std = @import("std");
const types = @import("../sys/types.zig");
const m = @import("../sys/math.zig");
const thread = @import("../sys/thread.zig");
const vm = @import("vecmath.zig");
const spec = @import("spectrum.zig");
const sampling = @import("sampling.zig");
const bxdf = @import("bxdf.zig");

const Float = types.Float;
const Float4 = types.Float4;
const Vec2 = vm.Vec2;
const Vec3 = vm.Vec3;
const Frame = vm.Frame;
const SampledSpectrum = spec.SampledSpectrum;
const SampledWavelengths = spec.SampledWavelengths;
const BxDF = bxdf.BxDF;

pub const n_rho_samples: usize = 100;
pub const n_radius_samples: usize = 64;
pub const default_eta: Float = @as(f32, 1.33);

inline fn fastExpFloat(x: Float) Float {
    return vm.fastExp(x);
}

// ============================================================================
// 1. Beam Diffusion Multiple & Single Scattering (Exact pbrt-v4)
// ============================================================================

pub fn beamDiffusionMs(sigma_s: Float, sigma_a: Float, g: Float, eta: Float, r: Float) Float {
    const n_samples: i32 = 100;
    const sigmap_s = sigma_s * (1.0 - g);
    const sigmap_t = sigma_a + sigmap_s;
    if (sigmap_t <= 0.0) return 0.0;
    const rhop = sigmap_s / sigmap_t;

    const d_g = (2.0 * sigma_a + sigmap_s) / (3.0 * sigmap_t * sigmap_t);
    const sigma_tr = m.cfSafeSqrt(sigma_a / d_g);

    const fm1 = bxdf.fresnelMoment1(eta);
    const fm2 = bxdf.fresnelMoment2(eta);
    const ze = -2.0 * d_g * (1.0 + 3.0 * fm2) / (1.0 - 2.0 * fm1);
    const c_phi = 0.25 * (1.0 - 2.0 * fm1);
    const c_e = 0.5 * (1.0 - 3.0 * fm2);

    const r2 = r * r;
    const inv4pi = types.inv_4pi;
    var ed: Float = 0.0;

    var idx: i32 = 0;
    while (idx < n_samples) : (idx += 1) {
        const u: Float = (@as(f32, @floatFromInt(idx)) + 0.5) / @as(f32, @floatFromInt(n_samples));
        const zr = -m.cfLog1p(-u) / sigmap_t;
        const zv = -zr + 2.0 * ze;
        const dr = m.cfSqrt(r2 + zr * zr);
        const dv = m.cfSqrt(r2 + zv * zv);

        const exp_r = fastExpFloat(-sigma_tr * dr);
        const exp_v = fastExpFloat(-sigma_tr * dv);
        const phi_d = (inv4pi / d_g) * (exp_r / dr - exp_v / dv);
        const edn = inv4pi * (zr * (1.0 + sigma_tr * dr) * exp_r / (dr * dr * dr) -
            zv * (1.0 + sigma_tr * dv) * exp_v / (dv * dv * dv));
        const e_val = phi_d * c_phi + edn * c_e;
        const kappa = 1.0 - fastExpFloat(-2.0 * sigmap_t * (dr + zr));
        ed += kappa * rhop * rhop * e_val;
    }
    return ed / @as(Float, @floatFromInt(n_samples));
}

pub fn beamDiffusionSs(sigma_s: Float, sigma_a: Float, g: Float, eta: Float, r: Float) Float {
    const sigma_t = sigma_a + sigma_s;
    if (sigma_t <= 0.0) return 0.0;
    const rho = sigma_s / sigma_t;
    const t_crit = r * m.cfSafeSqrt(eta * eta - 1.0);

    const n_samples: i32 = 100;
    var ess: Float = 0.0;
    var idx: i32 = 0;
    while (idx < n_samples) : (idx += 1) {
        const u: Float = (@as(f32, @floatFromInt(idx)) + 0.5) / @as(f32, @floatFromInt(n_samples));
        const ti = t_crit - m.cfLog1p(-u) / sigma_t;
        const d = m.cfSqrt(r * r + ti * ti);
        const cos_to = ti / d;
        const hg = sampling.hgP(cos_to, g);
        const fr = bxdf.frDielectric(-cos_to, eta);
        ess += rho * fastExpFloat(-sigma_t * (d + t_crit)) / (d * d) *
            hg * (1.0 - fr) * m.cfFabs(cos_to);
    }
    return ess / @as(Float, @floatFromInt(n_samples));
}

// ============================================================================
// 2. 100x64 Tabulated BSSRDF Table & Thread-Safe Lazy Cache Pool
// ============================================================================

pub const SubsurfaceSigma = struct {
    sigma_a: SampledSpectrum,
    sigma_s: SampledSpectrum,
};

pub const BSSRDFTable = struct {
    g: Float = 0.0,
    eta: Float = 1.0,
    rho_samples: [n_rho_samples]Float = @splat(0.0),
    radius_samples: [n_radius_samples]Float = @splat(0.0),
    profile: [n_rho_samples * n_radius_samples]Float = @splat(0.0),
    rho_eff: [n_rho_samples]Float = @splat(0.0),
    profile_cdf: [n_rho_samples * n_radius_samples]Float = @splat(0.0),

    pub fn get(g: Float, eta: Float) *const BSSRDFTable {
        return getBssrdfTable(g, eta);
    }

    pub fn evalRhoEff(self: *const BSSRDFTable, rho: Float) Float {
        return sampling.catmullRomEval(&self.rho_samples, &self.rho_eff, rho);
    }

    pub fn subsurfaceFromDiffuse(
        self: *const BSSRDFTable,
        rho_eff_val: SampledSpectrum,
        mfp: SampledSpectrum,
    ) SubsurfaceSigma {
        var sa = spec.specZero();
        var ss = spec.specZero();
        inline for (0..4) |c| {
            const rho = sampling.invertCatmullRom(&self.rho_samples, &self.rho_eff, rho_eff_val[c]);
            if (mfp[c] > 0.0) {
                ss[c] = rho / mfp[c];
                sa[c] = (1.0 - rho) / mfp[c];
            }
        }
        return .{ .sigma_a = sa, .sigma_s = ss };
    }
};

const BSSRDFComputeCtx = struct {
    tbl: *BSSRDFTable,
    g: Float,
    eta: Float,
};

fn bssrdfComputeRows(ctx: BSSRDFComputeCtx, start: usize, end: usize) void {
    const t = ctx.tbl;
    for (start..end) |row| {
        const rho = t.rho_samples[row];
        const prof_row = t.profile[row * n_radius_samples .. (row + 1) * n_radius_samples];
        const cdf_row = t.profile_cdf[row * n_radius_samples .. (row + 1) * n_radius_samples];
        for (0..n_radius_samples) |col| {
            const r = t.radius_samples[col];
            prof_row[col] = 2.0 * types.pi * r *
                (beamDiffusionSs(rho, 1.0 - rho, ctx.g, ctx.eta, r) +
                    beamDiffusionMs(rho, 1.0 - rho, ctx.g, ctx.eta, r));
        }
        t.rho_eff[row] = sampling.integrateCatmullRom(&t.radius_samples, prof_row, cdf_row);
    }
}

pub fn computeBeamDiffusionBssrdf(g: Float, eta: Float, tbl: *BSSRDFTable) void {
    tbl.g = g;
    tbl.eta = eta;

    tbl.radius_samples[0] = 0.0;
    tbl.radius_samples[1] = 2.5e-3;
    for (2..n_radius_samples) |idx| {
        tbl.radius_samples[idx] = tbl.radius_samples[idx - 1] * 1.2;
    }

    const denom = 1.0 - fastExpFloat(-8.0);
    for (0..n_rho_samples) |idx| {
        const frac = @as(Float, @floatFromInt(idx)) / @as(Float, @floatFromInt(n_rho_samples - 1));
        tbl.rho_samples[idx] = (1.0 - fastExpFloat(-8.0 * frac)) / denom;
    }

    const ctx = BSSRDFComputeCtx{ .tbl = tbl, .g = g, .eta = eta };
    if (thread.getNumThreads() > 1) {
        thread.parallelFor(n_rho_samples, 4, ctx, bssrdfComputeRows);
    } else {
        bssrdfComputeRows(ctx, 0, n_rho_samples);
    }
}

const BSSRDFCacheNode = struct {
    g: Float,
    eta: Float,
    tbl: BSSRDFTable,
    next: ?*BSSRDFCacheNode,
};

var g_bssrdf_cache_lock: thread.SpinLock = .{};
var g_bssrdf_cache_head: std.atomic.Value(?*BSSRDFCacheNode) = .init(null);

/// Thread-safe unbounded global 100x64 BSSRDFTable cache keyed by exact (g, eta).
/// Computes outside the spinlock and publishes via release/acquire linked list.
pub fn getBssrdfTable(g: Float, eta: Float) *const BSSRDFTable {
    // Lock-free fast read over published nodes
    var cur = g_bssrdf_cache_head.load(.acquire);
    while (cur) |node| : (cur = node.next) {
        if (node.g == g and node.eta == eta) {
            return &node.tbl;
        }
    }

    // Compute table outside spinlock; page_allocator keeps process-lifetime cache out of test leak reports.
    const node = std.heap.page_allocator.create(BSSRDFCacheNode) catch @panic("OOM allocating BSSRDFTable");
    node.g = g;
    node.eta = eta;
    node.next = null;
    computeBeamDiffusionBssrdf(g, eta, &node.tbl);

    g_bssrdf_cache_lock.lock();
    const head = g_bssrdf_cache_head.load(.monotonic);
    var scan = head;
    while (scan) |existing| : (scan = existing.next) {
        if (existing.g == g and existing.eta == eta) {
            g_bssrdf_cache_lock.unlock();
            std.heap.page_allocator.destroy(node);
            return &existing.tbl;
        }
    }
    node.next = head;
    g_bssrdf_cache_head.store(node, .release);
    g_bssrdf_cache_lock.unlock();
    return &node.tbl;
}

pub fn evalRhoEff(tbl: *const BSSRDFTable, rho: Float) Float {
    return tbl.evalRhoEff(rho);
}

pub fn subsurfaceFromDiffuse(
    tbl: *const BSSRDFTable,
    rho_eff_val: SampledSpectrum,
    mfp: SampledSpectrum,
) SubsurfaceSigma {
    return tbl.subsurfaceFromDiffuse(rho_eff_val, mfp);
}

// ============================================================================
// 3. Measured Subsurface Presets (All 47 pbrt-v4 Presets + "Milk" Alias, mm^-1)
// ============================================================================

pub const SubsurfacePreset = struct {
    name: []const u8,
    sigma_prime_s: Vec3, // mm^-1
    sigma_a: Vec3, // mm^-1
};

pub const measured_subsurface_presets = [_]SubsurfacePreset{
    // Jensen, Marschner, Levoy, Hanrahan (SIGGRAPH 2001), mm^-1
    .{ .name = "Apple", .sigma_prime_s = Vec3.init(2.29, 2.39, 1.97), .sigma_a = Vec3.init(0.0030, 0.0034, 0.046) },
    .{ .name = "Chicken1", .sigma_prime_s = Vec3.init(0.15, 0.21, 0.38), .sigma_a = Vec3.init(0.015, 0.077, 0.19) },
    .{ .name = "Chicken2", .sigma_prime_s = Vec3.init(0.19, 0.25, 0.32), .sigma_a = Vec3.init(0.018, 0.088, 0.20) },
    .{ .name = "Cream", .sigma_prime_s = Vec3.init(7.38, 5.47, 3.15), .sigma_a = Vec3.init(0.0002, 0.0028, 0.0163) },
    .{ .name = "Ketchup", .sigma_prime_s = Vec3.init(0.18, 0.07, 0.03), .sigma_a = Vec3.init(0.061, 0.97, 1.45) },
    .{ .name = "Marble", .sigma_prime_s = Vec3.init(2.19, 2.62, 3.00), .sigma_a = Vec3.init(0.0021, 0.0041, 0.0071) },
    .{ .name = "Potato", .sigma_prime_s = Vec3.init(0.68, 0.70, 0.55), .sigma_a = Vec3.init(0.0024, 0.0090, 0.12) },
    .{ .name = "Skimmilk", .sigma_prime_s = Vec3.init(0.70, 1.22, 1.90), .sigma_a = Vec3.init(0.0014, 0.0025, 0.0142) },
    .{ .name = "Skin1", .sigma_prime_s = Vec3.init(0.74, 0.88, 1.01), .sigma_a = Vec3.init(0.032, 0.17, 0.48) },
    .{ .name = "Skin2", .sigma_prime_s = Vec3.init(1.09, 1.59, 1.79), .sigma_a = Vec3.init(0.013, 0.070, 0.145) },
    .{ .name = "Spectralon", .sigma_prime_s = Vec3.init(11.6, 20.4, 14.9), .sigma_a = Vec3.init(0.00, 0.00, 0.00) },
    .{ .name = "Wholemilk", .sigma_prime_s = Vec3.init(2.55, 3.21, 3.77), .sigma_a = Vec3.init(0.0011, 0.0024, 0.014) },
    .{ .name = "Milk", .sigma_prime_s = Vec3.init(2.55, 3.21, 3.77), .sigma_a = Vec3.init(0.0011, 0.0024, 0.014) },

    // Narasimhan et al. (SIGGRAPH 2006), mm^-1
    .{ .name = "Lowfat Milk", .sigma_prime_s = Vec3.init(0.89187, 1.5136, 2.532), .sigma_a = Vec3.init(0.002875, 0.00575, 0.0115) },
    .{ .name = "Reduced Milk", .sigma_prime_s = Vec3.init(2.4858, 3.1669, 4.5214), .sigma_a = Vec3.init(0.0025556, 0.0051111, 0.012778) },
    .{ .name = "Regular Milk", .sigma_prime_s = Vec3.init(4.5513, 5.8294, 7.136), .sigma_a = Vec3.init(0.0015333, 0.0046, 0.019933) },
    .{ .name = "Espresso", .sigma_prime_s = Vec3.init(0.72378, 0.84557, 1.0247), .sigma_a = Vec3.init(4.7984, 6.5751, 8.8493) },
    .{ .name = "Mint Mocha Coffee", .sigma_prime_s = Vec3.init(0.31602, 0.38538, 0.48131), .sigma_a = Vec3.init(3.772, 5.8228, 7.82) },
    .{ .name = "Lowfat Soy Milk", .sigma_prime_s = Vec3.init(0.30576, 0.34233, 0.61664), .sigma_a = Vec3.init(0.0014375, 0.0071875, 0.035937) },
    .{ .name = "Regular Soy Milk", .sigma_prime_s = Vec3.init(0.59223, 0.73866, 1.4693), .sigma_a = Vec3.init(0.0019167, 0.0095833, 0.065167) },
    .{ .name = "Lowfat Chocolate Milk", .sigma_prime_s = Vec3.init(0.64925, 0.83916, 1.1057), .sigma_a = Vec3.init(0.0115, 0.0368, 0.1564) },
    .{ .name = "Regular Chocolate Milk", .sigma_prime_s = Vec3.init(1.4585, 2.1289, 2.9527), .sigma_a = Vec3.init(0.010063, 0.043125, 0.14375) },
    .{ .name = "Coke", .sigma_prime_s = Vec3.init(8.9053e-05, 8.372e-05, 0.0), .sigma_a = Vec3.init(0.10014, 0.16503, 0.2468) },
    .{ .name = "Pepsi", .sigma_prime_s = Vec3.init(6.1697e-05, 4.2564e-05, 0.0), .sigma_a = Vec3.init(0.091641, 0.14158, 0.20729) },
    .{ .name = "Sprite", .sigma_prime_s = Vec3.init(6.0306e-06, 6.4139e-06, 6.5504e-06), .sigma_a = Vec3.init(0.001886, 0.0018308, 0.0020025) },
    .{ .name = "Gatorade", .sigma_prime_s = Vec3.init(0.0024574, 0.003007, 0.0037325), .sigma_a = Vec3.init(0.024794, 0.019289, 0.008878) },
    .{ .name = "Chardonnay", .sigma_prime_s = Vec3.init(1.7982e-05, 1.3758e-05, 1.2023e-05), .sigma_a = Vec3.init(0.010782, 0.011855, 0.023997) },
    .{ .name = "White Zinfandel", .sigma_prime_s = Vec3.init(1.7501e-05, 1.9069e-05, 1.288e-05), .sigma_a = Vec3.init(0.012072, 0.016184, 0.019843) },
    .{ .name = "Merlot", .sigma_prime_s = Vec3.init(2.1129e-05, 0.0, 0.0), .sigma_a = Vec3.init(0.11632, 0.25191, 0.29434) },
    .{ .name = "Budweiser Beer", .sigma_prime_s = Vec3.init(2.4356e-05, 2.4079e-05, 1.0564e-05), .sigma_a = Vec3.init(0.011492, 0.024911, 0.057786) },
    .{ .name = "Coors Light Beer", .sigma_prime_s = Vec3.init(5.0922e-05, 4.301e-05, 0.0), .sigma_a = Vec3.init(0.006164, 0.013984, 0.034983) },
    .{ .name = "Clorox", .sigma_prime_s = Vec3.init(0.0024035, 0.0031373, 0.003991), .sigma_a = Vec3.init(0.0033542, 0.014892, 0.026297) },
    .{ .name = "Apple Juice", .sigma_prime_s = Vec3.init(0.00013612, 0.00015836, 0.000227), .sigma_a = Vec3.init(0.012957, 0.023741, 0.052184) },
    .{ .name = "Cranberry Juice", .sigma_prime_s = Vec3.init(0.00010402, 0.00011646, 7.8139e-05), .sigma_a = Vec3.init(0.039437, 0.094223, 0.12426) },
    .{ .name = "Grape Juice", .sigma_prime_s = Vec3.init(5.382e-05, 0.0, 0.0), .sigma_a = Vec3.init(0.10404, 0.23958, 0.29325) },
    .{ .name = "Ruby Grapefruit Juice", .sigma_prime_s = Vec3.init(0.011002, 0.010927, 0.011036), .sigma_a = Vec3.init(0.085867, 0.18314, 0.25262) },
    .{ .name = "White Grapefruit Juice", .sigma_prime_s = Vec3.init(0.22826, 0.23998, 0.32748), .sigma_a = Vec3.init(0.0138, 0.018831, 0.056781) },
    .{ .name = "Shampoo", .sigma_prime_s = Vec3.init(0.0007176, 0.0008303, 0.0009016), .sigma_a = Vec3.init(0.014107, 0.045693, 0.061717) },
    .{ .name = "Strawberry Shampoo", .sigma_prime_s = Vec3.init(0.00015671, 0.00015947, 1.518e-05), .sigma_a = Vec3.init(0.01449, 0.05796, 0.075823) },
    .{ .name = "Head & Shoulders Shampoo", .sigma_prime_s = Vec3.init(0.023805, 0.028804, 0.034306), .sigma_a = Vec3.init(0.084621, 0.15688, 0.20365) },
    .{ .name = "Lemon Tea Powder", .sigma_prime_s = Vec3.init(0.040224, 0.045264, 0.051081), .sigma_a = Vec3.init(2.4288, 4.5757, 7.2127) },
    .{ .name = "Orange Powder", .sigma_prime_s = Vec3.init(0.00015617, 0.00017482, 0.0001762), .sigma_a = Vec3.init(0.001449, 0.003441, 0.007863) },
    .{ .name = "Pink Lemonade Powder", .sigma_prime_s = Vec3.init(0.00012103, 0.00013073, 0.00012528), .sigma_a = Vec3.init(0.001165, 0.002366, 0.003195) },
    .{ .name = "Cappuccino Powder", .sigma_prime_s = Vec3.init(1.8436, 2.5851, 2.1662), .sigma_a = Vec3.init(35.844, 49.547, 61.084) },
    .{ .name = "Salt Powder", .sigma_prime_s = Vec3.init(0.027333, 0.032451, 0.031979), .sigma_a = Vec3.init(0.28415, 0.3257, 0.34148) },
    .{ .name = "Sugar Powder", .sigma_prime_s = Vec3.init(0.00022272, 0.00025513, 0.000271), .sigma_a = Vec3.init(0.012638, 0.031051, 0.050124) },
    .{ .name = "Suisse Mocha Powder", .sigma_prime_s = Vec3.init(2.7979, 3.5452, 4.3365), .sigma_a = Vec3.init(17.502, 27.004, 35.433) },
    .{ .name = "Pacific Ocean Surface Water", .sigma_prime_s = Vec3.init(0.0001764, 0.00032095, 0.00019617), .sigma_a = Vec3.init(0.031845, 0.031324, 0.030147) },
};

pub fn getMeasuredSubsurfacePreset(name: []const u8) ?*const SubsurfacePreset {
    if (name.len == 0) return null;
    for (&measured_subsurface_presets) |*preset| {
        if (std.ascii.eqlIgnoreCase(name, preset.name)) return preset;
    }
    return null;
}

pub const findSubsurfacePreset = getMeasuredSubsurfacePreset;

pub fn sampleSubsurfacePreset(
    name: []const u8,
    scale: Float,
    swl: *const SampledWavelengths,
) ?SubsurfaceSigma {
    const p = getMeasuredSubsurfacePreset(name) orelse return null;
    const srgb = spec.getColorSpace(.srgb);
    const sv = spec.specSplat(scale);
    return .{
        .sigma_a = spec.rgbUnboundedSample(srgb, p.sigma_a, swl) * sv,
        .sigma_s = spec.rgbUnboundedSample(srgb, p.sigma_prime_s, swl) * sv,
    };
}

// ============================================================================
// 4. TabulatedBSSRDF & Generic BVH Probe Callback Interface
// ============================================================================

pub const BSSRDFProbeHit = struct {
    p: Vec3 = .{},
    p_err: Vec3 = .{},
    n: Vec3 = .{},
    ns: Vec3 = .{},
    dpdu: Vec3 = .{},
    dpdv: Vec3 = .{},
    dpdus: Vec3 = .{},
    dpdvs: Vec3 = .{},
    t: Float = 0.0,
};

pub const BSSRDFProbeSegment = struct {
    p0: Vec3,
    p1: Vec3,
};

pub const BSSRDFSample = struct {
    sp: SampledSpectrum = spec.specZero(),
    pdf: SampledSpectrum = spec.specZero(), // 4-wavelength PDF for hero-wavelength r_u MIS
    reservoir_pdf: Float = 0.0, // SampleProbability, separate from the spectral PDF
    sw: BxDF = BxDF.initNone(), // NormalizedFresnelBxDF(eta)
    hit: BSSRDFProbeHit = .{},
    valid: bool = false,
};

/// Generic BVH probe-ray callback: intersects segment [p0, p1] against geometry
/// sharing the BSSRDF's material, selects one uniform hit with a v4 reservoir, returns total count.
pub const ProbeFn = *const fn (
    ctx: ?*anyopaque,
    p0: Vec3,
    p1: Vec3,
    hit: *BSSRDFProbeHit,
    seed: u64,
) u64;

pub const TabulatedBSSRDF = struct {
    po: Vec3 = .{},
    wo: Vec3 = .{},
    ns: Vec3 = .{},
    eta: Float = 1.0,
    sigma_t: SampledSpectrum = spec.specZero(),
    rho: SampledSpectrum = spec.specZero(),
    table: *const BSSRDFTable,
    rho_offset: [4]i32 = @splat(-2),
    rho_weights: [4][4]Float = .{ @splat(0.0), @splat(0.0), @splat(0.0), @splat(0.0) },
    rho_eff: [4]Float = @splat(0.0),

    pub fn init(
        po: Vec3,
        ns: Vec3,
        wo: Vec3,
        eta: Float,
        sigma_a: SampledSpectrum,
        sigma_s: SampledSpectrum,
        tbl: *const BSSRDFTable,
    ) TabulatedBSSRDF {
        const sigma_t = sigma_a + sigma_s;
        const rho = spec.specSafeDiv(sigma_s, sigma_t);
        var b = TabulatedBSSRDF{
            .po = po,
            .wo = wo,
            .ns = ns,
            .eta = eta,
            .sigma_t = sigma_t,
            .rho = rho,
            .table = tbl,
        };
        inline for (0..4) |ch| {
            const w = &b.rho_weights[ch];
            b.rho_eff[ch] = 0.0;
            if (!sampling.catmullRomWeights(&tbl.rho_samples, b.rho[ch], &b.rho_offset[ch], w)) {
                b.rho_offset[ch] = -2; // First valid interval starts at -1.
            } else {
                for (0..4) |j| {
                    if (w[j] != 0.0) {
                        const row_idx: usize = @intCast(b.rho_offset[ch] + @as(i32, @intCast(j)));
                        b.rho_eff[ch] += tbl.rho_eff[row_idx] * w[j];
                    }
                }
            }
        }
        return b;
    }

    /// Keep the original two multiplication orders: profile evaluation groups
    /// the weights, whereas the PDF weights the table entry by rho first.
    inline fn profileEval(self: *const TabulatedBSSRDF, ch: usize, r_opt: Float, comptime is_pdf: bool) Float {
        const t = self.table;
        const rho_off = self.rho_offset[ch];
        var rad_off: i32 = 0;
        const rho_w = &self.rho_weights[ch];
        var rad_w: [4]Float = undefined;
        if (rho_off == -2 or !sampling.catmullRomWeights(&t.radius_samples, r_opt, &rad_off, &rad_w)) {
            return 0.0;
        }

        // At the ends of the table an offset can be -1 and the corresponding
        // weight is exactly zero. Only use the branch-free 4x4 stencil when
        // all of its taps are active. Preserve the scalar accumulation order.
        const rw: Float4 = rho_w.*;
        const dw: Float4 = rad_w;
        const zero4: Float4 = @splat(0.0);
        var sr: Float = 0.0;
        if (@reduce(.And, (rw != zero4) & (dw != zero4))) {
            const col_base: usize = @intCast(rad_off);
            inline for (0..4) |j| {
                const row_idx: usize = @intCast(rho_off + @as(i32, @intCast(j)));
                const row = t.profile[row_idx * n_radius_samples + col_base ..][0..4];
                inline for (0..4) |k| {
                    if (is_pdf) {
                        sr += row[k] * rho_w[j] * rad_w[k];
                    } else {
                        sr += (rho_w[j] * rad_w[k]) * row[k];
                    }
                }
            }
        } else {
            for (0..4) |j| {
                if (rho_w[j] == 0.0) continue;
                const row_idx: usize = @intCast(rho_off + @as(i32, @intCast(j)));
                const row = t.profile[row_idx * n_radius_samples .. (row_idx + 1) * n_radius_samples];
                for (0..4) |k| {
                    if (is_pdf) {
                        if (rad_w[k] != 0.0) {
                            const col_idx: usize = @intCast(rad_off + @as(i32, @intCast(k)));
                            sr += row[col_idx] * rho_w[j] * rad_w[k];
                        }
                    } else {
                        const w = rho_w[j] * rad_w[k];
                        if (w != 0.0) {
                            const col_idx: usize = @intCast(rad_off + @as(i32, @intCast(k)));
                            sr += w * row[col_idx];
                        }
                    }
                }
            }
        }
        if (r_opt != 0.0) sr /= (2.0 * types.pi * r_opt);
        return sr;
    }

    pub fn evalSr(self: *const TabulatedBSSRDF, r: Float) SampledSpectrum {
        var sr_out: SampledSpectrum = undefined;
        inline for (0..4) |ch| {
            sr_out[ch] = self.profileEval(ch, r * self.sigma_t[ch], false);
        }
        return spec.specClampZero(sr_out * (self.sigma_t * self.sigma_t));
    }

    pub fn evalSp(self: *const TabulatedBSSRDF, pi: Vec3) SampledSpectrum {
        return self.evalSr(Vec3.dist(self.po, pi));
    }

    pub fn pdfSr(self: *const TabulatedBSSRDF, r: Float) SampledSpectrum {
        var pdf_val = spec.specZero();
        inline for (0..4) |ch| {
            if (self.rho_eff[ch] > 0.0) {
                const sr = self.profileEval(ch, r * self.sigma_t[ch], true);
                pdf_val[ch] = sr * (self.sigma_t[ch] * self.sigma_t[ch]) / self.rho_eff[ch];
            }
        }
        return spec.specClampZero(pdf_val);
    }

    pub fn pdfSp(self: *const TabulatedBSSRDF, pi: Vec3, ni: Vec3) SampledSpectrum {
        const d = pi.sub(self.po);
        const f = Frame.fromZ(self.ns);
        const dl = f.toLocal(d);
        // Frame::ToLocal(Normal3f) uses a compensated dot on each axis.
        const nl = Vec3.init(Vec3.dotNormal(f.x, ni), Vec3.dotNormal(f.y, ni), Vec3.dotNormal(f.z, ni));

        const r_proj = [3]Float{
            m.cfSqrt(dl.y * dl.y + dl.z * dl.z),
            m.cfSqrt(dl.z * dl.z + dl.x * dl.x),
            m.cfSqrt(dl.x * dl.x + dl.y * dl.y),
        };
        const n_abs = [3]Float{ m.cfFabs(nl.x), m.cfFabs(nl.y), m.cfFabs(nl.z) };
        const axis_prob = [3]Float{ 0.25, 0.25, 0.5 };

        var pdf_val = spec.specZero();
        for (0..3) |axis| {
            pdf_val = pdf_val + self.pdfSr(r_proj[axis]) * spec.specSplat(n_abs[axis]) * spec.specSplat(axis_prob[axis]);
        }
        return pdf_val;
    }

    pub fn sampleSr(self: *const TabulatedBSSRDF, u: Float) ?Float {
        if (self.sigma_t[0] <= 0.0) return null;
        const t = self.table;
        const r_opt = sampling.sampleCatmullRom2D(
            &t.rho_samples,
            &t.radius_samples,
            &t.profile,
            &t.profile_cdf,
            self.rho[0],
            u,
            null,
            null,
        );
        return r_opt / self.sigma_t[0];
    }

    /// Directional transmission factor Sw = NormalizedFresnelBxDF(eta).
    pub inline fn sw(self: *const TabulatedBSSRDF) BxDF {
        return BxDF.initNormalizedFresnel(self.eta);
    }

    pub fn sampleProbeSegment(self: *const TabulatedBSSRDF, u_axis: Float, u_disk: Vec2) ?BSSRDFProbeSegment {
        // Exact pbrt-v4 axis selection matching Frame::FromX / FromY / FromZ
        const f: Frame = if (u_axis < 0.25) blk: {
            const cs = vm.coordinateSystem(self.ns);
            break :blk Frame{ .x = self.ns, .y = cs.v2, .z = cs.v3 };
        } else if (u_axis < 0.5) blk: {
            const cs = vm.coordinateSystem(self.ns);
            break :blk Frame{ .x = cs.v3, .y = self.ns, .z = cs.v2 };
        } else Frame.fromZ(self.ns);

        const r = self.sampleSr(u_disk.x) orelse return null;
        const r_max = self.sampleSr(@as(f32, 0.999)) orelse return null;
        if (r >= r_max) return null;

        const l = 2.0 * m.cfSqrt(r_max * r_max - r * r);
        const phi = 2.0 * types.pi * u_disk.y;
        const sc = m.cfSincos(phi);

        const radial = f.x.scale(sc.c).add(f.y.scale(sc.s)).scale(r);
        const p0 = self.po.add(radial).sub(f.z.scale(0.5 * l));
        const p1 = p0.add(f.z.scale(l));
        return .{ .p0 = p0, .p1 = p1 };
    }

    /// Null sampler selects the Wavefront endpoint-hash seed.
    pub fn sampleSp(
        self: *const TabulatedBSSRDF,
        u_axis: Float,
        u_disk: Vec2,
        sampler: ?*sampling.Sampler,
        probe_fn: ?ProbeFn,
        probe_ctx: ?*anyopaque,
    ) ?BSSRDFSample {
        const pfn = probe_fn orelse return null;
        const seg = self.sampleProbeSegment(u_axis, u_disk) orelse return null;

        // CPU VolPath consumes a new dimension only after SampleSp succeeds.
        // CPU Wavefront instead seeds IntersectOneRandom from the endpoints.
        const endpoints = [2]Vec3{ seg.p0, seg.p1 };
        const seed: u64 = if (sampler) |smp|
            vm.mixBits(@as(u64, types.floatToBits(smp.get1D())))
        else
            vm.murmurHash64A(std.mem.asBytes(&endpoints), 0);

        var hit = BSSRDFProbeHit{};
        const n_hits = pfn(probe_ctx, seg.p0, seg.p1, &hit, seed);
        if (n_hits == 0) return null;

        return .{
            .sp = self.evalSp(hit.p),
            .pdf = self.pdfSp(hit.p, hit.n),
            .reservoir_pdf = 1.0 / @as(Float, @floatFromInt(n_hits)),
            .sw = self.sw(),
            .hit = hit,
            .valid = true,
        };
    }
};

// ============================================================================
// 5. Unit Tests (FP32 & FP64)
// ============================================================================

test "BSSRDFTable beam diffusion init, monotonicity, and thread-safe cache" {
    const t = std.testing;
    const tbl1 = BSSRDFTable.get(0.0, 1.3);
    const tbl2 = BSSRDFTable.get(0.0, 1.3);
    try t.expectEqual(tbl1, tbl2); // cache hit returns exact same pointer

    try t.expectEqual(@as(Float, 0.0), tbl1.radius_samples[0]);
    try t.expectApproxEqAbs(@as(Float, 2.5e-3), tbl1.radius_samples[1], 1e-6);
    for (1..n_radius_samples) |idx| {
        try t.expect(tbl1.radius_samples[idx] > tbl1.radius_samples[idx - 1]);
    }
    try t.expectEqual(@as(Float, 0.0), tbl1.rho_samples[0]);
    try t.expectApproxEqAbs(@as(Float, 1.0), tbl1.rho_samples[n_rho_samples - 1], 1e-5);
    for (1..n_rho_samples) |idx| {
        try t.expect(tbl1.rho_samples[idx] > tbl1.rho_samples[idx - 1]);
        try t.expect(tbl1.rho_eff[idx] >= tbl1.rho_eff[idx - 1]);
    }
    // Single-scattering albedo 0 -> rho_eff == 0; albedo ~1 -> better-dipole rho_eff ~ 1.022 at eta=1.3
    try t.expectApproxEqAbs(@as(Float, 0.0), tbl1.rho_eff[0], 1e-6);
    try t.expect(tbl1.rho_eff[n_rho_samples - 1] > 0.95 and tbl1.rho_eff[n_rho_samples - 1] < 1.05);
}

test "measured subsurface presets lookup and sampling" {
    const t = std.testing;
    // All 47 pbrt-v4 presets + Milk alias = 48 entries
    try t.expectEqual(@as(usize, 48), measured_subsurface_presets.len);
    for (&measured_subsurface_presets) |*preset| {
        const found = getMeasuredSubsurfacePreset(preset.name);
        try t.expect(found != null);
        try t.expectEqualStrings(preset.name, found.?.name);
    }

    // Case-insensitive lookup
    const skin = getMeasuredSubsurfacePreset("skin1").?;
    try t.expectApproxEqAbs(@as(Float, 0.74), skin.sigma_prime_s.x, 1e-6);
    try t.expectApproxEqAbs(@as(Float, 0.032), skin.sigma_a.x, 1e-6);
    try t.expect(getMeasuredSubsurfacePreset("NonExistentMaterial") == null);

    const swl = spec.sampleVisibleWavelengths(0.42);
    const sampled = sampleSubsurfacePreset("Wholemilk", 1.0, &swl).?;
    inline for (0..4) |lane| {
        try t.expect(sampled.sigma_a[lane] >= 0.0 and sampled.sigma_s[lane] > 0.0);
    }
}

test "CPU TabulatedBSSRDF probe endpoints and density at non-unit extinction" {
    const t = std.testing;
    const tbl = BSSRDFTable.get(0, default_eta);
    var rho: SampledSpectrum = undefined;
    var mfp: SampledSpectrum = undefined;
    inline for (0..4) |i| {
        const lane: Float = @floatFromInt(i);
        rho[i] = @as(Float, 0.65) - lane * @as(Float, 0.15);
        mfp[i] = @as(Float, 0.84) - lane * @as(Float, 0.24);
    }
    const sig = tbl.subsurfaceFromDiffuse(rho, mfp);
    const dense = tbl.subsurfaceFromDiffuse(rho, mfp / spec.specSplat(15));
    const b = TabulatedBSSRDF.init(Vec3.init(0.5, -0.25, 4.6), Vec3.init(0, 0.6, 0.8), Vec3.init(0, 0, 1), default_eta, sig.sigma_a, sig.sigma_s, tbl);
    const u: Float = 31.0 / 512.0;
    const disk = Vec2.init(13.0 / 512.0, 39.0 / 512.0);
    const r = b.sampleSr(disk.x).?;
    const seg = b.sampleProbeSegment(u, disk).?;
    const pdf = b.pdfSr(u * 1.3);
    // Oblique normals distinguish Normal3f projection from a vector dot.
    var tilted = b;
    tilted.ns = Vec3.init(0.36, 0.48, 0.8);
    const spatial = tilted.pdfSp(Vec3.init(0.53125, -0.625, 4.25), Vec3.init(0.8, 0.48, -0.36));
    const wide = Float == f64;
    try t.expectEqual(@as(Float, if (wide) 0x1.49ba07c68d413p+1 else 0x1.49ba2ep+1), sig.sigma_s[2]);
    try t.expectEqual(@as(Float, if (wide) 0x1.836ee0b30e840p+1 else 0x1.836cacp+1), dense.sigma_a[2]);
    try t.expectEqual(@as(Float, if (wide) 0x1.6bc4be2fbcbc4p-5 else 0x1.6bc522p-5), r);
    try t.expectEqual(@as(Float, if (wide) -0x1.2044eb160ebf9p+4 else -0x1.20462ep+4), seg.p0.y);
    try t.expectEqual(@as(Float, if (wide) -0x1.16c32a01571f0p+3 else -0x1.16c510p+3), seg.p1.z);
    try t.expectEqual(@as(Float, if (wide) 0x1.a2ac6de35fcb5p+0 else 0x1.003660p+0), pdf[if (wide) 1 else 0]);
    try t.expectEqual(@as(Float, if (wide) 0x1.eebfb34d81df3p-5 else 0x1.eebde4p-5), spatial[0]);
}

test "subsurfaceFromDiffuse inversion round-trip" {
    const t = std.testing;
    const tbl = BSSRDFTable.get(0.0, 1.33);
    const target_rho_eff = spec.specMake(0.15, 0.45, 0.75, 0.90);
    const target_mfp = spec.specMake(0.5, 1.0, 2.0, 0.25);

    const sig = subsurfaceFromDiffuse(tbl, target_rho_eff, target_mfp);
    inline for (0..4) |lane| {
        const sigma_t = sig.sigma_a[lane] + sig.sigma_s[lane];
        try t.expectApproxEqRel(@as(Float, 1.0) / target_mfp[lane], sigma_t, 1e-4);
        const rho = sig.sigma_s[lane] / sigma_t;
        const re = tbl.evalRhoEff(rho);
        try t.expectApproxEqAbs(target_rho_eff[lane], re, 1e-4);
    }
}

test "TabulatedBSSRDF evalSr radial monotonicity, pdfSr, and sampleSp callback" {
    const t = std.testing;
    const tbl = BSSRDFTable.get(0.0, 1.3);
    const swl = spec.sampleVisibleWavelengths(0.3);
    const sig = sampleSubsurfacePreset("Marble", 1.0, &swl).?;

    const b = TabulatedBSSRDF.init(
        Vec3.init(0.0, 0.0, 0.0),
        Vec3.init(0.0, 0.0, 1.0),
        Vec3.init(0.0, 0.0, 1.0),
        1.3,
        sig.sigma_a,
        sig.sigma_s,
        tbl,
    );

    // Sr(r) should be positive and monotonically decreasing for increasing r > 0
    const radii = [_]Float{ 0.01, 0.05, 0.2, 0.5, 1.5, 4.0 };
    var prev_sr = b.evalSr(radii[0]);
    inline for (0..4) |lane| try t.expect(prev_sr[lane] > 0.0);
    for (radii[1..]) |r| {
        const cur_sr = b.evalSr(r);
        inline for (0..4) |lane| {
            try t.expect(cur_sr[lane] >= 0.0 and cur_sr[lane] <= prev_sr[lane]);
        }
        prev_sr = cur_sr;
    }

    // Sw is NormalizedFresnelBxDF with diffuse reflection flags
    const sw_bxdf = b.sw();
    try t.expect(sw_bxdf.flags().isDiffuse() and sw_bxdf.flags().isReflective());

    // Mock probe callback intersecting the z = 0 plane
    const MockCtx = struct { calls: u32 = 0 };
    const mockProbe = struct {
        fn probe(ctx_opaque: ?*anyopaque, p0: Vec3, p1: Vec3, hit: *BSSRDFProbeHit, seed: u64) u64 {
            _ = seed;
            const c: *MockCtx = @ptrCast(@alignCast(ctx_opaque.?));
            c.calls += 1;
            const mid = p0.add(p1).scale(0.5);
            hit.* = .{
                .p = Vec3.init(mid.x, mid.y, 0.0),
                .n = Vec3.init(0.0, 0.0, 1.0),
                .ns = Vec3.init(0.0, 0.0, 1.0),
                .t = 0.5,
            };
            return 1;
        }
    }.probe;

    var ctx = MockCtx{};
    // Wavefront path (null sampler -> endpoint hash seed)
    const sample_wf = b.sampleSp(0.7, Vec2.init(0.4, 0.25), null, mockProbe, &ctx);
    try t.expect(sample_wf != null);
    try t.expect(sample_wf.?.valid);
    try t.expectEqual(@as(u32, 1), ctx.calls);
    try t.expectEqual(@as(Float, 1.0), sample_wf.?.reservoir_pdf);
    try t.expect(sample_wf.?.sp[0] > 0.0 and sample_wf.?.pdf[0] > 0.0);

    // VolPath path (with Sampler)
    var smp = try sampling.Sampler.init(t.allocator, .independent, 1, .{ .x = 8, .y = 8 }, .none, 0);
    defer smp.deinit(t.allocator);
    smp.startPixel(.{ .x = 1, .y = 2 }, 0, 0);
    const sample_vp = b.sampleSp(0.7, Vec2.init(0.4, 0.25), &smp, mockProbe, &ctx);
    try t.expect(sample_vp != null and sample_vp.?.valid);
    try t.expectEqual(@as(u32, 2), ctx.calls);
}

test "ISS-79 FP64 Sobol, FresnelMoment and BSSRDFTable precision" {
    const t = std.testing;
    if (types.float_as_double) {
        const odd: u32 = 0xFFFF_FF01;
        const s = sampling.sobolSample(@as(i64, @intCast(vm.reverseBits32(odd))), 0, .none, 0);
        try t.expectEqual(@as(f64, @floatFromInt(odd)) * 0x1p-32, s);
        try t.expect(s != @as(f64, @as(f32, @floatCast(s))));
        const hi = sampling.sobolSample(@as(i64, @intCast(vm.reverseBits32(0xFFFF_FFFF))), 0, .none, 0);
        try t.expectEqual(@as(f64, @floatFromInt(@as(u32, 0xFFFF_FFFF))) * 0x1p-32, hi);
        try t.expect(hi < 1.0);
        try t.expectApproxEqAbs(@as(f64, 0.026454483200000045), bxdf.fresnelMoment1(0.8), 1e-12);
        try t.expectApproxEqAbs(@as(f64, 0.15420347222221498), bxdf.fresnelMoment2(1.5), 1e-11);
        try t.expectApproxEqAbs(@as(f64, 0x1.b29ae0766c4afp-7), beamDiffusionMs(0.75, 0.25, 0.0, 1.5, 0.5), 1e-11);
        const bt = BSSRDFTable.get(0.0, 1.5);
        try t.expectEqual(@as(f64, 2.5e-3), bt.radius_samples[1]);
        try t.expectEqual(@as(f64, 2.5e-3 * 1.2), bt.radius_samples[2]);
    } else {
        const hi = sampling.sobolSample(@as(i64, @intCast(vm.reverseBits32(0xFFFF_FFFF))), 0, .none, 0);
        try t.expectEqual(types.one_minus_eps, hi);
    }
}
