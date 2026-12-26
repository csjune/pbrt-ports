// zig/src/apps/rgb2spec_opt_main.zig — Standalone Zero-CRT Zig 0.17.1 RGB-to-spectrum LUT optimizer.
// Ported from c/src/apps/rgb2spec_opt_main.c.
// Optimizes smooth sigmoid polynomial spectra via 3x3 Gauss-Newton in CIELAB,
// parallelized across CPU cores via pbrt.thread.parallelFor.
//
// CLI: rgb2spec_opt <resolution> <output.bin> [<gamut>]
//   gamut: sRGB (default), eRGB, XYZ, ProPhotoRGB, ACES2065_1, REC2020, DCI_P3
//
// Output binary format (little-endian):
//   i32 res
//   f32 scale[res]
//   f32 data[3][res][res][res][3]   (9,437,444 bytes for res=64)

const std = @import("std");
const builtin = @import("builtin");
const pbrt = @import("pbrt");

const types = pbrt.types;
const math = pbrt.math;
const mem = pbrt.mem;
const thread = pbrt.thread;
const fs = pbrt.fs;

const cie_lambda_min: f64 = 360.0;
const cie_lambda_max: f64 = 830.0;
const cie_samples: usize = 95;
const cie_fine_samples: usize = (cie_samples - 1) * 3 + 1; // 283
const rgb2spec_epsilon: f64 = 1e-4;

// CIE 1931 5nm curves (360..830nm)
const g_cie_x: [cie_samples]f64 = .{
    0.000129900000, 0.000232100000, 0.000414900000, 0.000741600000, 0.001368000000,
    0.002236000000, 0.004243000000, 0.007650000000, 0.014310000000, 0.023190000000,
    0.043510000000, 0.077630000000, 0.134380000000, 0.214770000000, 0.283900000000,
    0.328500000000, 0.348280000000, 0.348060000000, 0.336200000000, 0.318700000000,
    0.290800000000, 0.251100000000, 0.195360000000, 0.142100000000, 0.095640000000,
    0.057950010000, 0.032010000000, 0.014700000000, 0.004900000000, 0.002400000000,
    0.009300000000, 0.029100000000, 0.063270000000, 0.109600000000, 0.165500000000,
    0.225749900000, 0.290400000000, 0.359700000000, 0.433449900000, 0.512050100000,
    0.594500000000, 0.678400000000, 0.762100000000, 0.842500000000, 0.916300000000,
    0.978600000000, 1.026300000000, 1.056700000000, 1.062200000000, 1.045600000000,
    1.002600000000, 0.938400000000, 0.854449900000, 0.751400000000, 0.642400000000,
    0.541900000000, 0.447900000000, 0.360800000000, 0.283500000000, 0.218700000000,
    0.164900000000, 0.121200000000, 0.087400000000, 0.063600000000, 0.046770000000,
    0.032900000000, 0.022700000000, 0.015840000000, 0.011359160000, 0.008110916000,
    0.005790346000, 0.004109457000, 0.002899327000, 0.002049190000, 0.001439971000,
    0.000999949300, 0.000690078600, 0.000476021300, 0.000332301100, 0.000234826100,
    0.000166150500, 0.000117413000, 0.000083075270, 0.000058706520, 0.000041509940,
    0.000029353260, 0.000020673830, 0.000014559770, 0.000010253980, 0.000007221456,
    0.000005085868, 0.000003581652, 0.000002522525, 0.000001776509, 0.000001251141,
};

const g_cie_y: [cie_samples]f64 = .{
    0.000003917000, 0.000006965000, 0.000012390000, 0.000022020000, 0.000039000000,
    0.000064000000, 0.000120000000, 0.000217000000, 0.000396000000, 0.000640000000,
    0.001210000000, 0.002180000000, 0.004000000000, 0.007300000000, 0.011600000000,
    0.016840000000, 0.023000000000, 0.029800000000, 0.038000000000, 0.048000000000,
    0.060000000000, 0.073900000000, 0.090980000000, 0.112600000000, 0.139020000000,
    0.169300000000, 0.208020000000, 0.258600000000, 0.323000000000, 0.407300000000,
    0.503000000000, 0.608200000000, 0.710000000000, 0.793200000000, 0.862000000000,
    0.914850100000, 0.954000000000, 0.980300000000, 0.994950100000, 1.000000000000,
    0.995000000000, 0.978600000000, 0.952000000000, 0.915400000000, 0.870000000000,
    0.816300000000, 0.757000000000, 0.694900000000, 0.631000000000, 0.566800000000,
    0.503000000000, 0.441200000000, 0.381000000000, 0.321000000000, 0.265000000000,
    0.217000000000, 0.175000000000, 0.138200000000, 0.107000000000, 0.081600000000,
    0.061000000000, 0.044580000000, 0.032000000000, 0.023200000000, 0.017000000000,
    0.011920000000, 0.008210000000, 0.005723000000, 0.004102000000, 0.002929000000,
    0.002091000000, 0.001484000000, 0.001047000000, 0.000740000000, 0.000520000000,
    0.000361100000, 0.000249200000, 0.000171900000, 0.000120000000, 0.000084800000,
    0.000060000000, 0.000042400000, 0.000030000000, 0.000021200000, 0.000014990000,
    0.000010600000, 0.000007465700, 0.000005257800, 0.000003702900, 0.000002607800,
    0.000001836600, 0.000001293400, 0.000000910930, 0.000000641530, 0.000000451810,
};

const g_cie_z: [cie_samples]f64 = .{
    0.000606100000, 0.001086000000, 0.001946000000, 0.003486000000, 0.006450001000,
    0.010549990000, 0.020050010000, 0.036210000000, 0.067850010000, 0.110200000000,
    0.207400000000, 0.371300000000, 0.645600000000, 1.039050100000, 1.385600000000,
    1.622960000000, 1.747060000000, 1.782600000000, 1.772110000000, 1.744100000000,
    1.669200000000, 1.528100000000, 1.287640000000, 1.041900000000, 0.812950100000,
    0.616200000000, 0.465180000000, 0.353300000000, 0.272000000000, 0.212300000000,
    0.158200000000, 0.111700000000, 0.078249990000, 0.057250010000, 0.042160000000,
    0.029840000000, 0.020300000000, 0.013400000000, 0.008749999000, 0.005749999000,
    0.003900000000, 0.002749999000, 0.002100000000, 0.001800000000, 0.001650001000,
    0.001400000000, 0.001100000000, 0.001000000000, 0.000800000000, 0.000600000000,
    0.000340000000, 0.000240000000, 0.000190000000, 0.000100000000, 0.000049999990,
    0.000030000000, 0.000020000000, 0.000010000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
    0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000, 0.000000000000,
};

// Typed f64 division helpers ensure exact IEEE-754 f64 rounding (not comptime_float).
fn nD65(x: f64) f64 {
    return x / @as(f64, 10566.864005283874576);
}

const g_cie_d65: [cie_samples]f64 = .{
    nD65(46.6383), nD65(49.3637), nD65(52.0891), nD65(51.0323), nD65(49.9755),
    nD65(52.3118), nD65(54.6482), nD65(68.7015), nD65(82.7549), nD65(87.1204),
    nD65(91.486),  nD65(92.4589), nD65(93.4318), nD65(90.057),  nD65(86.6823),
    nD65(95.7736), nD65(104.865), nD65(110.936), nD65(117.008), nD65(117.41),
    nD65(117.812), nD65(116.336), nD65(114.861), nD65(115.392), nD65(115.923),
    nD65(112.367), nD65(108.811), nD65(109.082), nD65(109.354), nD65(108.578),
    nD65(107.802), nD65(106.296), nD65(104.79),  nD65(106.239), nD65(107.689),
    nD65(106.047), nD65(104.405), nD65(104.225), nD65(104.046), nD65(102.023),
    nD65(100.0),   nD65(98.1671), nD65(96.3342), nD65(96.0611), nD65(95.788),
    nD65(92.2368), nD65(88.6856), nD65(89.3459), nD65(90.0062), nD65(89.8026),
    nD65(89.5991), nD65(88.6489), nD65(87.6987), nD65(85.4936), nD65(83.2886),
    nD65(83.4939), nD65(83.6992), nD65(81.863),  nD65(80.0268), nD65(80.1207),
    nD65(80.2146), nD65(81.2462), nD65(82.2778), nD65(80.281),  nD65(78.2842),
    nD65(74.0027), nD65(69.7213), nD65(70.6652), nD65(71.6091), nD65(72.979),
    nD65(74.349),  nD65(67.9765), nD65(61.604),  nD65(65.7448), nD65(69.8856),
    nD65(72.4863), nD65(75.087),  nD65(69.3398), nD65(63.5927), nD65(55.0054),
    nD65(46.4182), nD65(56.6118), nD65(66.8054), nD65(65.0941), nD65(63.3828),
    nD65(63.8434), nD65(64.304),  nD65(61.8779), nD65(59.4519), nD65(55.7054),
    nD65(51.959),  nD65(54.6998), nD65(57.4406), nD65(58.8765), nD65(60.3125),
};

fn nE(x: f64) f64 {
    return x / @as(f64, 106.8);
}

const g_cie_e: [cie_samples]f64 = @splat(nE(1.0));

fn nD50(x: f64) f64 {
    return x / @as(f64, 10503.2);
}

const g_cie_d50: [cie_samples]f64 = .{
    nD50(23.942000),  nD50(25.451000),  nD50(26.961000),  nD50(25.724000),  nD50(24.488000),
    nD50(27.179000),  nD50(29.871000),  nD50(39.589000),  nD50(49.308000),  nD50(52.910000),
    nD50(56.513000),  nD50(58.273000),  nD50(60.034000),  nD50(58.926000),  nD50(57.818000),
    nD50(66.321000),  nD50(74.825000),  nD50(81.036000),  nD50(87.247000),  nD50(88.930000),
    nD50(90.612000),  nD50(90.990000),  nD50(91.368000),  nD50(93.238000),  nD50(95.109000),
    nD50(93.536000),  nD50(91.963000),  nD50(93.843000),  nD50(95.724000),  nD50(96.169000),
    nD50(96.613000),  nD50(96.871000),  nD50(97.129000),  nD50(99.614000),  nD50(102.099000),
    nD50(101.427000), nD50(100.755000), nD50(101.536000), nD50(102.317000), nD50(101.159000),
    nD50(100.000000), nD50(98.868000),  nD50(97.735000),  nD50(98.327000),  nD50(98.918000),
    nD50(96.208000),  nD50(93.499000),  nD50(95.593000),  nD50(97.688000),  nD50(98.478000),
    nD50(99.269000),  nD50(99.155000),  nD50(99.042000),  nD50(97.382000),  nD50(95.722000),
    nD50(97.290000),  nD50(98.857000),  nD50(97.262000),  nD50(95.667000),  nD50(96.929000),
    nD50(98.190000),  nD50(100.597000), nD50(103.003000), nD50(101.068000), nD50(99.133000),
    nD50(93.257000),  nD50(87.381000),  nD50(89.492000),  nD50(91.604000),  nD50(92.246000),
    nD50(92.889000),  nD50(84.872000),  nD50(76.854000),  nD50(81.683000),  nD50(86.511000),
    nD50(89.546000),  nD50(92.580000),  nD50(85.405000),  nD50(78.230000),  nD50(67.961000),
    nD50(57.692000),  nD50(70.307000),  nD50(82.923000),  nD50(80.599000),  nD50(78.274000),
    0.0,              0.0,              0.0,              0.0,              0.0,
    0.0,              0.0,              0.0,              0.0,              0.0,
};

fn nD60(x: f64) f64 {
    return x / @as(f64, 10536.3);
}

const g_cie_d60: [cie_samples]f64 = .{
    nD60(38.683115),  nD60(41.014457),  nD60(42.717548),  nD60(42.264182),  nD60(41.454941),
    nD60(41.763698),  nD60(46.605319),  nD60(59.226938),  nD60(72.278594),  nD60(78.231500),
    nD60(80.440600),  nD60(82.739580),  nD60(82.915027),  nD60(79.009168),  nD60(77.676264),
    nD60(85.163609),  nD60(95.681274),  nD60(103.267764), nD60(107.954821), nD60(109.777964),
    nD60(109.559187), nD60(108.418402), nD60(107.758141), nD60(109.071548), nD60(109.671404),
    nD60(106.734741), nD60(103.707873), nD60(103.981942), nD60(105.232199), nD60(105.235867),
    nD60(104.427667), nD60(103.052881), nD60(102.522934), nD60(104.371416), nD60(106.052671),
    nD60(104.948900), nD60(103.315154), nD60(103.416286), nD60(103.538599), nD60(102.099304),
    nD60(100.000000), nD60(97.992725),  nD60(96.751421),  nD60(97.102402),  nD60(96.712823),
    nD60(93.174457),  nD60(89.921479),  nD60(90.351933),  nD60(91.999793),  nD60(92.384009),
    nD60(92.098710),  nD60(91.722859),  nD60(90.646003),  nD60(88.327552),  nD60(86.526483),
    nD60(87.034239),  nD60(87.579186),  nD60(85.884584),  nD60(83.976140),  nD60(83.743140),
    nD60(84.724074),  nD60(86.450818),  nD60(87.493491),  nD60(86.546330),  nD60(83.483070),
    nD60(78.268785),  nD60(74.172451),  nD60(74.275184),  nD60(76.620385),  nD60(79.423856),
    nD60(79.051849),  nD60(71.763360),  nD60(65.471371),  nD60(67.984085),  nD60(74.106079),
    nD60(78.556612),  nD60(79.527120),  nD60(75.584935),  nD60(67.307163),  nD60(55.275106),
    nD60(49.273538),  nD60(59.008629),  nD60(70.892412),  nD60(70.950115),  nD60(67.163996),
    nD60(67.445480),  nD60(68.171371),  nD60(66.466636),  nD60(62.989809),  nD60(58.067786),
    nD60(54.990892),  nD60(56.915942),  nD60(60.825601),  nD60(62.987850),  0.0,
};

// Gamut XYZ <-> RGB conversion matrices
const g_xyz_to_srgb: [9]f64 = .{
    3.240479,  -1.537150, -0.498535,
    -0.969256, 1.875991,  0.041556,
    0.055648,  -0.204043, 1.057311,
};
const g_srgb_to_xyz: [9]f64 = .{
    0.412453, 0.357580, 0.180423,
    0.212671, 0.715160, 0.072169,
    0.019334, 0.119193, 0.950227,
};
const g_xyz_to_xyz: [9]f64 = .{
    1.0, 0.0, 0.0,
    0.0, 1.0, 0.0,
    0.0, 0.0, 1.0,
};
const g_xyz_to_ergb: [9]f64 = .{
    2.689989,  -1.276020, -0.413844,
    -1.022095, 1.978261,  0.043821,
    0.061203,  -0.224411, 1.162859,
};
const g_ergb_to_xyz: [9]f64 = .{
    0.496859, 0.339094, 0.164047,
    0.256193, 0.678188, 0.065619,
    0.023290, 0.113031, 0.863978,
};
const g_xyz_to_prophoto: [9]f64 = .{
    1.3459433,  -0.2556075, -0.0511118,
    -0.5445989, 1.5081673,  0.0205351,
    0.0000000,  0.0000000,  1.2118128,
};
const g_prophoto_to_xyz: [9]f64 = .{
    0.7976749, 0.1351917, 0.0313534,
    0.2880402, 0.7118741, 0.0000857,
    0.0000000, 0.0000000, 0.8252100,
};
const g_xyz_to_aces2065_1: [9]f64 = .{
    1.0498110175,  0.0000000000, -0.0000974845,
    -0.4959030231, 1.3733130458, 0.0982400361,
    0.0000000000,  0.0000000000, 0.9912520182,
};
const g_aces2065_1_to_xyz: [9]f64 = .{
    0.9525523959, 0.0000000000, 0.0000936786,
    0.3439664498, 0.7281660966, -0.0721325464,
    0.0000000000, 0.0000000000, 1.0088251844,
};
const g_xyz_to_rec2020: [9]f64 = .{
    1.7166511880,  -0.3556707838, -0.2533662814,
    -0.6666843518, 1.6164812366,  0.0157685458,
    0.0176398574,  -0.0427706133, 0.9421031212,
};
const g_rec2020_to_xyz: [9]f64 = .{
    0.6369580483, 0.1446169036, 0.1688809752,
    0.2627002120, 0.6779980715, 0.0593017165,
    0.0000000000, 0.0280726930, 1.0609850577,
};
const g_xyz_to_dcip3: [9]f64 = .{
    2.4931748,   -0.93126315, -0.40265882,
    -0.82950425, 1.7626965,   0.023625137,
    0.035853732, -0.07618918, 0.9570952,
};
const g_dcip3_to_xyz: [9]f64 = .{
    0.48663378, 0.26566276, 0.19817366,
    0.22900413, 0.69172573, 0.079269454,
    0.0,        0.04511256, 1.0437145,
};

const Gamut = enum {
    srgb,
    prophoto,
    aces2065_1,
    rec2020,
    ergb,
    xyz,
    dci_p3,
};

fn parseGamut(s: []const u8) ?Gamut {
    if (fs.asciiEqlIgnoreCase(s, "sRGB")) return .srgb;
    if (fs.asciiEqlIgnoreCase(s, "eRGB")) return .ergb;
    if (fs.asciiEqlIgnoreCase(s, "XYZ")) return .xyz;
    if (fs.asciiEqlIgnoreCase(s, "ProPhotoRGB")) return .prophoto;
    if (fs.asciiEqlIgnoreCase(s, "ACES2065_1")) return .aces2065_1;
    if (fs.asciiEqlIgnoreCase(s, "REC2020")) return .rec2020;
    if (fs.asciiEqlIgnoreCase(s, "DCI_P3")) return .dci_p3;
    return null;
}

const Tables = struct {
    lambda_norm: [cie_fine_samples]f64 align(64),
    rgb_tbl: [3][cie_fine_samples]f64 align(64),
    rgb_to_xyz: *const [9]f64,
    xyz_to_rgb: *const [9]f64,
    xyz_whitepoint: [3]f64,
};

fn cieInterp(data: *const [cie_samples]f64, x_in: f64) f64 {
    const scale: f64 = @as(f64, @floatFromInt(cie_samples - 1)) / (cie_lambda_max - cie_lambda_min);
    const x: f64 = (x_in - cie_lambda_min) * scale;
    var off: i32 = @intFromFloat(x);
    if (off < 0) off = 0;
    if (off > @as(i32, @intCast(cie_samples - 2))) off = @intCast(cie_samples - 2);
    const w: f64 = x - @as(f64, @floatFromInt(off));
    const idx: usize = @intCast(off);
    return (@as(f64, 1.0) - w) * data[idx] + w * data[idx + 1];
}

inline fn sigmoidF64(x: f64) f64 {
    return @as(f64, 0.5) * x / math.sqrt(x * x + 1.0) + @as(f64, 0.5);
}

inline fn smoothstepF64(x: f64) f64 {
    return x * x * (3.0 - 2.0 * x);
}

// CIE Lab only: x > (6/29)^3 is a positive normal (or +infinity).
// Match the Linux CPU libm cbrt rounding used to generate the reference tables:
// degree-six seed on [1/2,1), one Halley step, then signed exponent remainder.
// Keep the operations uncontracted; even one ulp can change the optimizer path.
inline fn labCbrt(x: f64) f64 {
    const scale = [_]f64{ 0.6299605249474365, 0.7937005259840997, 1.0, 1.2599210498948732, 1.5874010519681996 };
    const bits: u64 = @bitCast(x);
    const e = @as(i32, @intCast(bits >> 52)) - 1022;
    if (e == 1025) return x;
    const m: f64 = @bitCast((bits & 0xfffffffffffff) | 0x3fe0000000000000);
    var y: f64 = -0.14526389938548637 * m + 0.7849323449766392;
    y = y * m - 1.8346927748361308;
    y = y * m + 2.4469312256353444;
    y = y * m - 2.114994941673713;
    y = y * m + 1.508191937815849;
    y = y * m + 0.35489576504391984;
    const cube = (y * y) * y;
    const root = (y * (2 * m + cube)) / (m + 2 * cube);
    const exponent: u64 = @as(u64, @intCast(1023 + @divTrunc(e, 3))) << 52;
    return (root * scale[@intCast(2 + @rem(e, 3))]) * @as(f64, @bitCast(exponent));
}

inline fn labF(t: f64) f64 {
    const delta: f64 = @as(f64, 6.0) / @as(f64, 29.0);
    const d3: f64 = (delta * delta) * delta;
    if (t > d3)
        return labCbrt(t);
    return t / ((@as(f64, 3.0) * delta) * delta) + (@as(f64, 4.0) / @as(f64, 29.0));
}

fn cieLab(tbl: *const Tables, p: *[3]f64) void {
    const m = tbl.rgb_to_xyz;
    const cx = p[0] * m[0] + p[1] * m[1] + p[2] * m[2];
    const cy = p[0] * m[3] + p[1] * m[4] + p[2] * m[5];
    const cz = p[0] * m[6] + p[1] * m[7] + p[2] * m[8];

    const fx = labF(cx / tbl.xyz_whitepoint[0]);
    const fy = labF(cy / tbl.xyz_whitepoint[1]);
    const fz = labF(cz / tbl.xyz_whitepoint[2]);

    p[0] = 116.0 * fy - 16.0;
    p[1] = 500.0 * (fx - fy);
    p[2] = 200.0 * (fy - fz);
}

fn initTables(gamut: Gamut) Tables {
    var tbl = Tables{
        .lambda_norm = @splat(0.0),
        .rgb_tbl = .{ @splat(0.0), @splat(0.0), @splat(0.0) },
        .rgb_to_xyz = &g_srgb_to_xyz,
        .xyz_to_rgb = &g_xyz_to_srgb,
        .xyz_whitepoint = .{ 0.0, 0.0, 0.0 },
    };

    const illum: *const [cie_samples]f64 = switch (gamut) {
        .srgb => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_srgb;
            tbl.rgb_to_xyz = &g_srgb_to_xyz;
            break :blk &g_cie_d65;
        },
        .ergb => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_ergb;
            tbl.rgb_to_xyz = &g_ergb_to_xyz;
            break :blk &g_cie_e;
        },
        .xyz => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_xyz;
            tbl.rgb_to_xyz = &g_xyz_to_xyz;
            break :blk &g_cie_e;
        },
        .prophoto => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_prophoto;
            tbl.rgb_to_xyz = &g_prophoto_to_xyz;
            break :blk &g_cie_d50;
        },
        .aces2065_1 => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_aces2065_1;
            tbl.rgb_to_xyz = &g_aces2065_1_to_xyz;
            break :blk &g_cie_d60;
        },
        .rec2020 => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_rec2020;
            tbl.rgb_to_xyz = &g_rec2020_to_xyz;
            break :blk &g_cie_d65;
        },
        .dci_p3 => blk: {
            tbl.xyz_to_rgb = &g_xyz_to_dcip3;
            tbl.rgb_to_xyz = &g_dcip3_to_xyz;
            break :blk &g_cie_d65;
        },
    };

    const h: f64 = (cie_lambda_max - cie_lambda_min) / @as(f64, @floatFromInt(cie_fine_samples - 1));
    for (0..cie_fine_samples) |idx| {
        const lam = @as(f64, @floatFromInt(idx)) * h + cie_lambda_min;
        tbl.lambda_norm[idx] = (lam - cie_lambda_min) / (cie_lambda_max - cie_lambda_min);

        const xyz = [3]f64{
            cieInterp(&g_cie_x, lam),
            cieInterp(&g_cie_y, lam),
            cieInterp(&g_cie_z, lam),
        };
        const illum_val = cieInterp(illum, lam);

        var w: f64 = (@as(f64, 3.0) / @as(f64, 8.0)) * h;
        if (idx == 0 or idx == cie_fine_samples - 1) {
            // Simpson 3/8 endpoint weight
        } else if ((idx - 1) % 3 == 2) {
            w *= 2.0;
        } else {
            w *= 3.0;
        }

        for (0..3) |k| {
            var v = tbl.rgb_tbl[k][idx];
            for (0..3) |j| {
                v += (tbl.xyz_to_rgb[k * 3 + j] * xyz[j]) * illum_val * w;
            }
            tbl.rgb_tbl[k][idx] = v;
        }
        for (0..3) |k| {
            tbl.xyz_whitepoint[k] += xyz[k] * illum_val * w;
        }
    }

    return tbl;
}

fn evalResidual(tbl: *const Tables, coeffs: *const [3]f64, rgb: *const [3]f64, residual: *[3]f64) void {
    var o0: f64 = 0.0;
    var o1: f64 = 0.0;
    var o2: f64 = 0.0;
    const c0 = coeffs[0];
    const c1 = coeffs[1];
    const c2 = coeffs[2];
    for (0..cie_fine_samples) |idx| {
        const lam = tbl.lambda_norm[idx];
        const x = (c0 * lam + c1) * lam + c2;
        const s = sigmoidF64(x);
        o0 += tbl.rgb_tbl[0][idx] * s;
        o1 += tbl.rgb_tbl[1][idx] * s;
        o2 += tbl.rgb_tbl[2][idx] * s;
    }
    var out = [3]f64{ o0, o1, o2 };
    cieLab(tbl, &out);
    residual[0] = rgb[0];
    residual[1] = rgb[1];
    residual[2] = rgb[2];
    cieLab(tbl, residual);
    residual[0] -= out[0];
    residual[1] -= out[1];
    residual[2] -= out[2];
}

fn evalJacobian(tbl: *const Tables, coeffs: *const [3]f64, rgb: *const [3]f64, jac: *[3]*[3]f64) void {
    var r0: [3]f64 = undefined;
    var r1: [3]f64 = undefined;
    var tmp: [3]f64 = undefined;
    const two_eps: f64 = @as(f64, 2.0) * rgb2spec_epsilon;
    for (0..3) |col| {
        tmp = coeffs.*;
        tmp[col] -= rgb2spec_epsilon;
        evalResidual(tbl, &tmp, rgb, &r0);

        tmp = coeffs.*;
        tmp[col] += rgb2spec_epsilon;
        evalResidual(tbl, &tmp, rgb, &r1);

        for (0..3) |row| {
            jac[row][col] = (r1[row] - r0[row]) / two_eps;
        }
    }
}

fn lupDecompose3(mat: *[3]*[3]f64, perm: *[4]usize, tol: f64) bool {
    for (0..4) |idx| {
        perm[idx] = idx;
    }
    for (0..3) |col| {
        var max_a: f64 = 0.0;
        var imax: usize = col;
        for (col..3) |k| {
            const aa = math.fabs(mat[k][col]);
            if (aa > max_a) {
                max_a = aa;
                imax = k;
            }
        }
        if (max_a < tol)
            return false;
        if (imax != col) {
            const t = perm[col];
            perm[col] = perm[imax];
            perm[imax] = t;
            const row = mat[col];
            mat[col] = mat[imax];
            mat[imax] = row;
            perm[3] += 1;
        }
        for ((col + 1)..3) |j| {
            mat[j][col] /= mat[col][col];
            for ((col + 1)..3) |k| {
                mat[j][k] -= mat[j][col] * mat[col][k];
            }
        }
    }
    return true;
}

fn lupSolve3(mat: *const [3]*[3]f64, perm: *const [4]usize, b: *const [3]f64, x: *[3]f64) void {
    const y0 = b[perm[0]];
    const y1 = b[perm[1]] - mat[1][0] * y0;
    const y2 = b[perm[2]] - mat[2][0] * y0 - mat[2][1] * y1;

    x[2] = y2 / mat[2][2];
    x[1] = (y1 - mat[1][2] * x[2]) / mat[1][1];
    x[0] = (y0 - mat[0][1] * x[1] - mat[0][2] * x[2]) / mat[0][0];
}

fn gaussNewton(tbl: *const Tables, rgb: *const [3]f64, coeffs: *[3]f64, max_it: usize) bool {
    for (0..max_it) |_| {
        var j_rows: [3][3]f64 = undefined;
        var jac: [3]*[3]f64 = .{ &j_rows[0], &j_rows[1], &j_rows[2] };
        var residual: [3]f64 = undefined;

        evalResidual(tbl, coeffs, rgb, &residual);
        evalJacobian(tbl, coeffs, rgb, &jac);

        var perm: [4]usize = undefined;
        if (!lupDecompose3(&jac, &perm, 1e-15))
            return false;

        var dx: [3]f64 = undefined;
        lupSolve3(&jac, &perm, &residual, &dx);

        const r = residual[0] * residual[0] + residual[1] * residual[1] + residual[2] * residual[2];
        for (0..3) |j| {
            coeffs[j] -= dx[j];
        }
        const mx = types.f64Max(types.f64Max(coeffs[0], coeffs[1]), coeffs[2]);
        if (mx > 200.0) {
            const sc = @as(f64, 200.0) / mx;
            coeffs[0] *= sc;
            coeffs[1] *= sc;
            coeffs[2] *= sc;
        }
        if (r < 1e-6)
            break;
    }
    return true;
}

inline fn storePoly(out_buf: []f32, l: usize, res: usize, k: usize, j: usize, col: usize, coeffs: *const [3]f64) void {
    const c0: f64 = cie_lambda_min;
    const c1: f64 = @as(f64, 1.0) / (cie_lambda_max - cie_lambda_min);
    const c1_sq: f64 = c1 * c1;
    const c0c1: f64 = c0 * c1;
    const c0c1_sq: f64 = c0c1 * c0c1;

    const a_val = coeffs[0];
    const b_val = coeffs[1];
    const c_val = coeffs[2];
    const p0: f32 = @floatCast(a_val * c1_sq);
    const p1: f32 = @floatCast(b_val * c1 - ((@as(f64, 2.0) * a_val) * c0) * c1_sq);
    const p2: f32 = @floatCast(c_val - b_val * c0 * c1 + a_val * c0c1_sq);

    const idx = (((l * res + k) * res + j) * res + col) * 3;
    out_buf[idx + 0] = p0;
    out_buf[idx + 1] = p1;
    out_buf[idx + 2] = p2;
}

const RowWorkerCtx = struct {
    l: usize,
    res: usize,
    tables: *const Tables,
    scale: []const f32,
    out_buf: []f32,
    lu_failed: *std.atomic.Value(u32),
};

fn rowWorker(c: *const RowWorkerCtx, j_start: usize, j_end: usize) void {
    const l = c.l;
    const res = c.res;
    const start = res / 5;
    const l1 = (l + 1) % 3;
    const l2 = (l + 2) % 3;
    const res_m1_d: f64 = @floatFromInt(res - 1);

    for (j_start..j_end) |j| {
        const y = @as(f64, @floatFromInt(j)) / res_m1_d;
        for (0..res) |col| {
            const x = @as(f64, @floatFromInt(col)) / res_m1_d;
            var coeffs = [3]f64{ 0.0, 0.0, 0.0 };
            var rgb: [3]f64 = undefined;

            for (start..res) |k| {
                const b: f64 = @floatCast(c.scale[k]);
                rgb[l] = b;
                rgb[l1] = x * b;
                rgb[l2] = y * b;
                if (!gaussNewton(c.tables, &rgb, &coeffs, 15))
                    c.lu_failed.store(1, .monotonic);
                storePoly(c.out_buf, l, res, k, j, col, &coeffs);
            }

            coeffs = .{ 0.0, 0.0, 0.0 };
            var k_signed: isize = @intCast(start);
            while (k_signed >= 0) : (k_signed -= 1) {
                const k: usize = @intCast(k_signed);
                const b: f64 = @floatCast(c.scale[k]);
                rgb[l] = b;
                rgb[l1] = x * b;
                rgb[l2] = y * b;
                if (!gaussNewton(c.tables, &rgb, &coeffs, 15))
                    c.lu_failed.store(1, .monotonic);
                storePoly(c.out_buf, l, res, k, j, col, &coeffs);
            }
        }
    }
}

fn parseBase10StrictI64(s: []const u8) ?i64 {
    var start: usize = 0;
    while (start < s.len) : (start += 1) {
        switch (s[start]) {
            ' ', '\t', '\n', '\r', 0x0b, 0x0c => continue,
            else => break,
        }
    }
    const trimmed = s[start..];
    if (trimmed.len == 0) return null;
    if (std.mem.indexOfScalar(u8, trimmed, '_') != null) return null;
    return std.fmt.parseInt(i64, trimmed, 10) catch null;
}

fn printStdoutFmt(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [1024]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |msg| {
        fs.writeStdout(msg) catch {};
    } else |_| {
        const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
        defer allocator.free(msg);
        fs.writeStdout(msg) catch {};
    }
}

fn printStderrFmt(allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) void {
    var stack_buf: [1024]u8 = undefined;
    if (std.fmt.bufPrint(&stack_buf, fmt, args)) |msg| {
        fs.writeStderr(msg);
    } else |_| {
        const msg = std.fmt.allocPrint(allocator, fmt, args) catch return;
        defer allocator.free(msg);
        fs.writeStderr(msg);
    }
}

pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const allocator = mem.gpa;

    if (args.len < 3 or args[2].len == 0) {
        fs.writeStdout(
            "Syntax: rgb2spec_opt <resolution> <output> [<gamut>]\n" ++
                "  gamut: sRGB,eRGB,XYZ,ProPhotoRGB,ACES2065_1,REC2020,DCI_P3\n",
        ) catch {};
        return 1;
    }

    const gamut_name: []const u8 = if (args.len >= 4) args[3] else "sRGB";
    const gamut = parseGamut(gamut_name) orelse {
        printStderrFmt(allocator, "Error: unknown gamut '{s}'!\n", .{gamut_name});
        return 1;
    };

    const res64 = parseBase10StrictI64(args[1]) orelse {
        printStderrFmt(allocator, "Error: invalid resolution '{s}'!\n", .{args[1]});
        return 1;
    };
    if (res64 < 2 or res64 > 1024) {
        printStderrFmt(allocator, "Error: invalid resolution '{s}'!\n", .{args[1]});
        return 1;
    }
    const res: i32 = @intCast(res64);
    const res_u: usize = @intCast(res);
    const out_path: []const u8 = args[2];

    const data_cnt: usize = 9 * res_u * res_u * res_u; // 3 * res^3 * 3
    const word_cnt: usize = 1 + res_u + data_cnt;
    const tot_bytes: usize = word_cnt * @sizeOf(u32);

    const words = allocator.alloc(u32, word_cnt) catch {
        fs.writeStderr("Error: memory allocation failed!\n");
        return 1;
    };
    defer allocator.free(words);

    const t0 = thread.monotonicSeconds();
    printStdoutFmt(allocator, "Optimizing {s} spectra (res={d})...\n", .{ gamut_name, res });

    const tables = initTables(gamut);
    var lu_failed: std.atomic.Value(u32) = .init(0);

    words[0] = std.mem.nativeToLittle(u32, @bitCast(res));
    const floats: []f32 = @ptrCast(words[1..]);
    const scale: []f32 = floats[0..res_u];
    const out_buf: []f32 = floats[res_u..];

    for (0..res_u) |k| {
        const t = @as(f64, @floatFromInt(k)) / @as(f64, @floatFromInt(res - 1));
        scale[k] = @floatCast(smoothstepF64(smoothstepF64(t)));
    }

    var ctx = RowWorkerCtx{
        .l = 0,
        .res = res_u,
        .tables = &tables,
        .scale = scale,
        .out_buf = out_buf,
        .lu_failed = &lu_failed,
    };
    for (0..3) |l| {
        ctx.l = l;
        thread.parallelFor(res_u, 1, &ctx, rowWorker);
    }

    if (lu_failed.load(.acquire) != 0) {
        fs.writeStderr("Error: LU decomposition failed!\n");
        return 1;
    }

    if (comptime builtin.cpu.arch.endian() == .big) {
        for (words[1..]) |*w| {
            w.* = @byteSwap(w.*);
        }
    }

    fs.writeFile(out_path, std.mem.sliceAsBytes(words)) catch {
        printStderrFmt(allocator, "Error: failed to write '{s}'!\n", .{out_path});
        return 1;
    };

    const elapsed = thread.monotonicSeconds() - t0;
    printStdoutFmt(allocator, "Wrote table: {s} ({d} bytes in {d:.3}s)\n", .{ out_path, tot_bytes, elapsed });
    return 0;
}
