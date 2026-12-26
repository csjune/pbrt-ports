// c/src/apps/rgb2spec_opt_main.c — Standalone Zero-CRT C23 RGB-to-spectrum LUT optimizer.
// Optimizes smooth sigmoid polynomial spectra via 3x3 Gauss-Newton in CIELAB,
// parallelized across CPU cores via sys_parallel_for.
//
// CLI: ./build/rgb2spec_opt <resolution> <output.bin> [<gamut>]
//   gamut: sRGB (default), eRGB, XYZ, ProPhotoRGB, ACES2065_1, REC2020, DCI_P3
//
// Output binary format (little-endian):
//   i32 res
//   f32 scale[res]
//   f32 data[3][res][res][res][3]   (9,437,444 bytes for res=64)

#pragma STDC FP_CONTRACT OFF

#include "sys/io_fmt.h"
#include "sys/math.h"
#include "sys/mem.h"
#include "sys/thread.h"
#include "sys/types.h"

constexpr f64 CIE_LAMBDA_MIN   = 360.0;
constexpr f64 CIE_LAMBDA_MAX   = 830.0;
constexpr i32 CIE_SAMPLES      = 95;
constexpr i32 CIE_FINE_SAMPLES = (CIE_SAMPLES - 1) * 3 + 1; // 283
constexpr f64 RGB2SPEC_EPSILON = 1e-4;

// CIE 1931 5nm curves (360..830nm)
static const f64 g_cie_x[CIE_SAMPLES] = {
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

static const f64 g_cie_y[CIE_SAMPLES] = {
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

static const f64 g_cie_z[CIE_SAMPLES] = {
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

#define N_D65(x) ((x) / 10566.864005283874576)
static const f64 g_cie_d65[CIE_SAMPLES] = {
    N_D65(46.6383), N_D65(49.3637), N_D65(52.0891), N_D65(51.0323), N_D65(49.9755),
    N_D65(52.3118), N_D65(54.6482), N_D65(68.7015), N_D65(82.7549), N_D65(87.1204),
    N_D65(91.486),  N_D65(92.4589), N_D65(93.4318), N_D65(90.057),  N_D65(86.6823),
    N_D65(95.7736), N_D65(104.865), N_D65(110.936), N_D65(117.008), N_D65(117.41),
    N_D65(117.812), N_D65(116.336), N_D65(114.861), N_D65(115.392), N_D65(115.923),
    N_D65(112.367), N_D65(108.811), N_D65(109.082), N_D65(109.354), N_D65(108.578),
    N_D65(107.802), N_D65(106.296), N_D65(104.79),  N_D65(106.239), N_D65(107.689),
    N_D65(106.047), N_D65(104.405), N_D65(104.225), N_D65(104.046), N_D65(102.023),
    N_D65(100.0),   N_D65(98.1671), N_D65(96.3342), N_D65(96.0611), N_D65(95.788),
    N_D65(92.2368), N_D65(88.6856), N_D65(89.3459), N_D65(90.0062), N_D65(89.8026),
    N_D65(89.5991), N_D65(88.6489), N_D65(87.6987), N_D65(85.4936), N_D65(83.2886),
    N_D65(83.4939), N_D65(83.6992), N_D65(81.863),  N_D65(80.0268), N_D65(80.1207),
    N_D65(80.2146), N_D65(81.2462), N_D65(82.2778), N_D65(80.281),  N_D65(78.2842),
    N_D65(74.0027), N_D65(69.7213), N_D65(70.6652), N_D65(71.6091), N_D65(72.979),
    N_D65(74.349),  N_D65(67.9765), N_D65(61.604),  N_D65(65.7448), N_D65(69.8856),
    N_D65(72.4863), N_D65(75.087),  N_D65(69.3398), N_D65(63.5927), N_D65(55.0054),
    N_D65(46.4182), N_D65(56.6118), N_D65(66.8054), N_D65(65.0941), N_D65(63.3828),
    N_D65(63.8434), N_D65(64.304),  N_D65(61.8779), N_D65(59.4519), N_D65(55.7054),
    N_D65(51.959),  N_D65(54.6998), N_D65(57.4406), N_D65(58.8765), N_D65(60.3125),
};
#undef N_D65

#define N_E(x) ((x) / 106.8)
static const f64 g_cie_e[CIE_SAMPLES] = {
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
    N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0), N_E(1.0),
};
#undef N_E

#define N_D50(x) ((x) / 10503.2)
static const f64 g_cie_d50[CIE_SAMPLES] = {
    N_D50(23.942000),  N_D50(25.451000),  N_D50(26.961000),  N_D50(25.724000),  N_D50(24.488000),
    N_D50(27.179000),  N_D50(29.871000),  N_D50(39.589000),  N_D50(49.308000),  N_D50(52.910000),
    N_D50(56.513000),  N_D50(58.273000),  N_D50(60.034000),  N_D50(58.926000),  N_D50(57.818000),
    N_D50(66.321000),  N_D50(74.825000),  N_D50(81.036000),  N_D50(87.247000),  N_D50(88.930000),
    N_D50(90.612000),  N_D50(90.990000),  N_D50(91.368000),  N_D50(93.238000),  N_D50(95.109000),
    N_D50(93.536000),  N_D50(91.963000),  N_D50(93.843000),  N_D50(95.724000),  N_D50(96.169000),
    N_D50(96.613000),  N_D50(96.871000),  N_D50(97.129000),  N_D50(99.614000),  N_D50(102.099000),
    N_D50(101.427000), N_D50(100.755000), N_D50(101.536000), N_D50(102.317000), N_D50(101.159000),
    N_D50(100.000000), N_D50(98.868000),  N_D50(97.735000),  N_D50(98.327000),  N_D50(98.918000),
    N_D50(96.208000),  N_D50(93.499000),  N_D50(95.593000),  N_D50(97.688000),  N_D50(98.478000),
    N_D50(99.269000),  N_D50(99.155000),  N_D50(99.042000),  N_D50(97.382000),  N_D50(95.722000),
    N_D50(97.290000),  N_D50(98.857000),  N_D50(97.262000),  N_D50(95.667000),  N_D50(96.929000),
    N_D50(98.190000),  N_D50(100.597000), N_D50(103.003000), N_D50(101.068000), N_D50(99.133000),
    N_D50(93.257000),  N_D50(87.381000),  N_D50(89.492000),  N_D50(91.604000),  N_D50(92.246000),
    N_D50(92.889000),  N_D50(84.872000),  N_D50(76.854000),  N_D50(81.683000),  N_D50(86.511000),
    N_D50(89.546000),  N_D50(92.580000),  N_D50(85.405000),  N_D50(78.230000),  N_D50(67.961000),
    N_D50(57.692000),  N_D50(70.307000),  N_D50(82.923000),  N_D50(80.599000),  N_D50(78.274000),
    0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
};
#undef N_D50

#define N_D60(x) ((x) / 10536.3)
static const f64 g_cie_d60[CIE_SAMPLES] = {
    N_D60(38.683115),  N_D60(41.014457),  N_D60(42.717548),  N_D60(42.264182),  N_D60(41.454941),
    N_D60(41.763698),  N_D60(46.605319),  N_D60(59.226938),  N_D60(72.278594),  N_D60(78.231500),
    N_D60(80.440600),  N_D60(82.739580),  N_D60(82.915027),  N_D60(79.009168),  N_D60(77.676264),
    N_D60(85.163609),  N_D60(95.681274),  N_D60(103.267764), N_D60(107.954821), N_D60(109.777964),
    N_D60(109.559187), N_D60(108.418402), N_D60(107.758141), N_D60(109.071548), N_D60(109.671404),
    N_D60(106.734741), N_D60(103.707873), N_D60(103.981942), N_D60(105.232199), N_D60(105.235867),
    N_D60(104.427667), N_D60(103.052881), N_D60(102.522934), N_D60(104.371416), N_D60(106.052671),
    N_D60(104.948900), N_D60(103.315154), N_D60(103.416286), N_D60(103.538599), N_D60(102.099304),
    N_D60(100.000000), N_D60(97.992725),  N_D60(96.751421),  N_D60(97.102402),  N_D60(96.712823),
    N_D60(93.174457),  N_D60(89.921479),  N_D60(90.351933),  N_D60(91.999793),  N_D60(92.384009),
    N_D60(92.098710),  N_D60(91.722859),  N_D60(90.646003),  N_D60(88.327552),  N_D60(86.526483),
    N_D60(87.034239),  N_D60(87.579186),  N_D60(85.884584),  N_D60(83.976140),  N_D60(83.743140),
    N_D60(84.724074),  N_D60(86.450818),  N_D60(87.493491),  N_D60(86.546330),  N_D60(83.483070),
    N_D60(78.268785),  N_D60(74.172451),  N_D60(74.275184),  N_D60(76.620385),  N_D60(79.423856),
    N_D60(79.051849),  N_D60(71.763360),  N_D60(65.471371),  N_D60(67.984085),  N_D60(74.106079),
    N_D60(78.556612),  N_D60(79.527120),  N_D60(75.584935),  N_D60(67.307163),  N_D60(55.275106),
    N_D60(49.273538),  N_D60(59.008629),  N_D60(70.892412),  N_D60(70.950115),  N_D60(67.163996),
    N_D60(67.445480),  N_D60(68.171371),  N_D60(66.466636),  N_D60(62.989809),  N_D60(58.067786),
    N_D60(54.990892),  N_D60(56.915942),  N_D60(60.825601),  N_D60(62.987850),  0.0,
};
#undef N_D60

// Gamut XYZ <-> RGB conversion matrices
static const f64 g_xyz_to_srgb[9] = {
     3.240479, -1.537150, -0.498535,
    -0.969256,  1.875991,  0.041556,
     0.055648, -0.204043,  1.057311,
};
static const f64 g_srgb_to_xyz[9] = {
    0.412453, 0.357580, 0.180423,
    0.212671, 0.715160, 0.072169,
    0.019334, 0.119193, 0.950227,
};
static const f64 g_xyz_to_xyz[9] = {
    1.0, 0.0, 0.0,
    0.0, 1.0, 0.0,
    0.0, 0.0, 1.0,
};
static const f64 g_xyz_to_ergb[9] = {
     2.689989, -1.276020, -0.413844,
    -1.022095,  1.978261,  0.043821,
     0.061203, -0.224411,  1.162859,
};
static const f64 g_ergb_to_xyz[9] = {
    0.496859, 0.339094, 0.164047,
    0.256193, 0.678188, 0.065619,
    0.023290, 0.113031, 0.863978,
};
static const f64 g_xyz_to_prophoto[9] = {
     1.3459433, -0.2556075, -0.0511118,
    -0.5445989,  1.5081673,  0.0205351,
     0.0000000,  0.0000000,  1.2118128,
};
static const f64 g_prophoto_to_xyz[9] = {
    0.7976749, 0.1351917, 0.0313534,
    0.2880402, 0.7118741, 0.0000857,
    0.0000000, 0.0000000, 0.8252100,
};
static const f64 g_xyz_to_aces2065_1[9] = {
     1.0498110175, 0.0000000000, -0.0000974845,
    -0.4959030231, 1.3733130458,  0.0982400361,
     0.0000000000, 0.0000000000,  0.9912520182,
};
static const f64 g_aces2065_1_to_xyz[9] = {
    0.9525523959, 0.0000000000,  0.0000936786,
    0.3439664498, 0.7281660966, -0.0721325464,
    0.0000000000, 0.0000000000,  1.0088251844,
};
static const f64 g_xyz_to_rec2020[9] = {
     1.7166511880, -0.3556707838, -0.2533662814,
    -0.6666843518,  1.6164812366,  0.0157685458,
     0.0176398574, -0.0427706133,  0.9421031212,
};
static const f64 g_rec2020_to_xyz[9] = {
    0.6369580483, 0.1446169036, 0.1688809752,
    0.2627002120, 0.6779980715, 0.0593017165,
    0.0000000000, 0.0280726930, 1.0609850577,
};
static const f64 g_xyz_to_dcip3[9] = {
     2.4931748,  -0.93126315, -0.40265882,
    -0.82950425,  1.7626965,   0.023625137,
     0.035853732, -0.07618918, 0.9570952,
};
static const f64 g_dcip3_to_xyz[9] = {
    0.48663378, 0.26566276, 0.19817366,
    0.22900413, 0.69172573, 0.079269454,
    0.0,        0.04511256, 1.0437145,
};

typedef enum : i32 {
    GAMUT_SRGB        = 0,
    GAMUT_PROPHOTO    = 1,
    GAMUT_ACES2065_1  = 2,
    GAMUT_REC2020     = 3,
    GAMUT_ERGB        = 4,
    GAMUT_XYZ         = 5,
    GAMUT_DCI_P3      = 6,
    GAMUT_INVALID     = -1,
} Gamut;

static alignas(64) f64 g_lambda_norm[CIE_FINE_SAMPLES];
static alignas(64) f64 g_rgb_tbl[3][CIE_FINE_SAMPLES];
static const f64      *g_rgb_to_xyz = nullptr;
static const f64      *g_xyz_to_rgb = nullptr;
static f64             g_xyz_whitepoint[3];
static _Atomic i32     g_lu_failed = 0;

static bool streq_icase(const char *a, const char *b) {
    while (*a && *b) {
        char ca = (*a >= 'A' && *a <= 'Z') ? (char)(*a + ('a' - 'A')) : *a;
        char cb = (*b >= 'A' && *b <= 'Z') ? (char)(*b + ('a' - 'A')) : *b;
        if (ca != cb)
            return false;
        ++a;
        ++b;
    }
    return *a == '\0' && *b == '\0';
}

static Gamut parse_gamut(const char *s) {
    if (streq_icase(s, "sRGB"))        return GAMUT_SRGB;
    if (streq_icase(s, "eRGB"))        return GAMUT_ERGB;
    if (streq_icase(s, "XYZ"))         return GAMUT_XYZ;
    if (streq_icase(s, "ProPhotoRGB")) return GAMUT_PROPHOTO;
    if (streq_icase(s, "ACES2065_1"))  return GAMUT_ACES2065_1;
    if (streq_icase(s, "REC2020"))     return GAMUT_REC2020;
    if (streq_icase(s, "DCI_P3"))      return GAMUT_DCI_P3;
    return GAMUT_INVALID;
}

static f64 cie_interp(const f64 *data, f64 x) {
    x = (x - CIE_LAMBDA_MIN) * ((f64)(CIE_SAMPLES - 1) / (CIE_LAMBDA_MAX - CIE_LAMBDA_MIN));
    i32 off = (i32)x;
    if (off < 0) off = 0;
    if (off > CIE_SAMPLES - 2) off = CIE_SAMPLES - 2;
    f64 w = x - (f64)off;
    return (1.0 - w) * data[off] + w * data[off + 1];
}

PBRT_INLINE f64 sigmoid_f64(f64 x) {
    return 0.5 * x / c_sqrt(x * x + 1.0) + 0.5;
}

PBRT_INLINE f64 smoothstep_f64(f64 x) {
    return x * x * (3.0 - 2.0 * x);
}

// CIE Lab only: x > (6/29)^3 is a positive normal (or +infinity).
// Match the Linux CPU libm cbrt rounding used to generate the reference tables:
// degree-six seed on [1/2,1), one Halley step, then signed exponent remainder.
// Keep the operations uncontracted; even one ulp can change the optimizer path.
PBRT_INLINE f64 lab_cbrt(f64 x) {
    static const f64 scale[] = {0.6299605249474365, 0.7937005259840997, 1.0,
                                   1.2599210498948732, 1.5874010519681996};
    const u64 bits = __builtin_bit_cast(u64, x);
    const int e = (int)(bits >> 52) - 1022;
    if (e == 1025) return x;
    const f64 m = __builtin_bit_cast(f64, (bits & 0xfffffffffffffULL) | 0x3fe0000000000000ULL);
    f64 y = -0.14526389938548637 * m + 0.7849323449766392;
    y = y * m - 1.8346927748361308;
    y = y * m + 2.4469312256353444;
    y = y * m - 2.114994941673713;
    y = y * m + 1.508191937815849;
    y = y * m + 0.35489576504391984;
    const f64 cube = (y * y) * y;
    const f64 root = (y * (2 * m + cube)) / (m + 2 * cube);
    const u64 exponent = (u64)(1023 + e / 3) << 52;
    return (root * scale[2 + e % 3]) * __builtin_bit_cast(f64, exponent);
}

PBRT_INLINE f64 lab_f(f64 t) {
    constexpr f64 delta = 6.0 / 29.0;
    constexpr f64 d3    = delta * delta * delta;
    if (t > d3)
        return lab_cbrt(t);
    return t / (3.0 * delta * delta) + (4.0 / 29.0);
}

static void cie_lab(f64 p[3]) {
    const f64 *m = g_rgb_to_xyz;
    f64 X = p[0] * m[0] + p[1] * m[1] + p[2] * m[2];
    f64 Y = p[0] * m[3] + p[1] * m[4] + p[2] * m[5];
    f64 Z = p[0] * m[6] + p[1] * m[7] + p[2] * m[8];

    f64 fx = lab_f(X / g_xyz_whitepoint[0]);
    f64 fy = lab_f(Y / g_xyz_whitepoint[1]);
    f64 fz = lab_f(Z / g_xyz_whitepoint[2]);

    p[0] = 116.0 * fy - 16.0;
    p[1] = 500.0 * (fx - fy);
    p[2] = 200.0 * (fy - fz);
}

static void init_tables(Gamut gamut) {
    memset(g_rgb_tbl, 0, sizeof(g_rgb_tbl));
    memset(g_xyz_whitepoint, 0, sizeof(g_xyz_whitepoint));

    const f64 *illum = g_cie_d65;
    switch (gamut) {
        case GAMUT_SRGB:
            illum = g_cie_d65; g_xyz_to_rgb = g_xyz_to_srgb; g_rgb_to_xyz = g_srgb_to_xyz; break;
        case GAMUT_ERGB:
            illum = g_cie_e;   g_xyz_to_rgb = g_xyz_to_ergb; g_rgb_to_xyz = g_ergb_to_xyz; break;
        case GAMUT_XYZ:
            illum = g_cie_e;   g_xyz_to_rgb = g_xyz_to_xyz;  g_rgb_to_xyz = g_xyz_to_xyz;  break;
        case GAMUT_PROPHOTO:
            illum = g_cie_d50; g_xyz_to_rgb = g_xyz_to_prophoto; g_rgb_to_xyz = g_prophoto_to_xyz; break;
        case GAMUT_ACES2065_1:
            illum = g_cie_d60; g_xyz_to_rgb = g_xyz_to_aces2065_1; g_rgb_to_xyz = g_aces2065_1_to_xyz; break;
        case GAMUT_REC2020:
            illum = g_cie_d65; g_xyz_to_rgb = g_xyz_to_rec2020; g_rgb_to_xyz = g_rec2020_to_xyz; break;
        case GAMUT_DCI_P3:
            illum = g_cie_d65; g_xyz_to_rgb = g_xyz_to_dcip3; g_rgb_to_xyz = g_dcip3_to_xyz; break;
        default:
            break;
    }

    f64 h = (CIE_LAMBDA_MAX - CIE_LAMBDA_MIN) / (f64)(CIE_FINE_SAMPLES - 1);
    for (i32 i = 0; i < CIE_FINE_SAMPLES; ++i) {
        f64 lam = (f64)i * h + CIE_LAMBDA_MIN;
        g_lambda_norm[i] = (lam - CIE_LAMBDA_MIN) / (CIE_LAMBDA_MAX - CIE_LAMBDA_MIN);

        f64 xyz[3] = { cie_interp(g_cie_x, lam), cie_interp(g_cie_y, lam), cie_interp(g_cie_z, lam) };
        f64 I = cie_interp(illum, lam);

        f64 w = (3.0 / 8.0) * h;
        if (i == 0 || i == CIE_FINE_SAMPLES - 1)
            ;
        else if ((i - 1) % 3 == 2)
            w *= 2.0;
        else
            w *= 3.0;

        for (i32 k = 0; k < 3; ++k) {
            f64 v = g_rgb_tbl[k][i];
            for (i32 j = 0; j < 3; ++j)
                v += (g_xyz_to_rgb[k * 3 + j] * xyz[j]) * I * w;
            g_rgb_tbl[k][i] = v;
        }
        for (i32 k = 0; k < 3; ++k)
            g_xyz_whitepoint[k] += xyz[k] * I * w;
    }
}

static void eval_residual(const f64 coeffs[3], const f64 rgb[3], f64 residual[3]) {
    f64 o0 = 0.0, o1 = 0.0, o2 = 0.0;
    f64 c0 = coeffs[0], c1 = coeffs[1], c2 = coeffs[2];
    for (i32 i = 0; i < CIE_FINE_SAMPLES; ++i) {
        f64 lam = g_lambda_norm[i];
        f64 x   = (c0 * lam + c1) * lam + c2;
        f64 s   = sigmoid_f64(x);
        o0 += g_rgb_tbl[0][i] * s;
        o1 += g_rgb_tbl[1][i] * s;
        o2 += g_rgb_tbl[2][i] * s;
    }
    f64 out[3] = {o0, o1, o2};
    cie_lab(out);
    residual[0] = rgb[0];
    residual[1] = rgb[1];
    residual[2] = rgb[2];
    cie_lab(residual);
    residual[0] -= out[0];
    residual[1] -= out[1];
    residual[2] -= out[2];
}

static void eval_jacobian(const f64 coeffs[3], const f64 rgb[3], f64 *J[3]) {
    f64 r0[3], r1[3], tmp[3];
    for (i32 i = 0; i < 3; ++i) {
        tmp[0] = coeffs[0]; tmp[1] = coeffs[1]; tmp[2] = coeffs[2];
        tmp[i] -= RGB2SPEC_EPSILON;
        eval_residual(tmp, rgb, r0);

        tmp[0] = coeffs[0]; tmp[1] = coeffs[1]; tmp[2] = coeffs[2];
        tmp[i] += RGB2SPEC_EPSILON;
        eval_residual(tmp, rgb, r1);

        for (i32 j = 0; j < 3; ++j)
            J[j][i] = (r1[j] - r0[j]) / (2.0 * RGB2SPEC_EPSILON);
    }
}

static bool lup_decompose_3(f64 *A[3], i32 P[4], f64 tol) {
    for (i32 i = 0; i <= 3; ++i)
        P[i] = i;
    for (i32 i = 0; i < 3; ++i) {
        f64 max_a = 0.0;
        i32 imax  = i;
        for (i32 k = i; k < 3; ++k) {
            f64 aa = c_fabs(A[k][i]);
            if (aa > max_a) { max_a = aa; imax = k; }
        }
        if (max_a < tol)
            return false;
        if (imax != i) {
            i32 t = P[i]; P[i] = P[imax]; P[imax] = t;
            f64 *row = A[i]; A[i] = A[imax]; A[imax] = row;
            P[3]++;
        }
        for (i32 j = i + 1; j < 3; ++j) {
            A[j][i] /= A[i][i];
            for (i32 k = i + 1; k < 3; ++k)
                A[j][k] -= A[j][i] * A[i][k];
        }
    }
    return true;
}

static void lup_solve_3(f64 *const A[3], const i32 P[4], const f64 b[3], f64 x[3]) {
    f64 y0 = b[P[0]];
    f64 y1 = b[P[1]] - A[1][0] * y0;
    f64 y2 = b[P[2]] - A[2][0] * y0 - A[2][1] * y1;

    x[2] = y2 / A[2][2];
    x[1] = (y1 - A[1][2] * x[2]) / A[1][1];
    x[0] = (y0 - A[0][1] * x[1] - A[0][2] * x[2]) / A[0][0];
}

static bool gauss_newton(const f64 rgb[3], f64 coeffs[3], i32 max_it) {
    for (i32 it = 0; it < max_it; ++it) {
        f64 J0[3], J1[3], J2[3];
        f64 *J[3] = {J0, J1, J2};
        f64 residual[3];

        eval_residual(coeffs, rgb, residual);
        eval_jacobian(coeffs, rgb, J);

        i32 P[4];
        if (!lup_decompose_3(J, P, 1e-15))
            return false;

        f64 dx[3];
        lup_solve_3(J, P, residual, dx);

        f64 r = residual[0] * residual[0] + residual[1] * residual[1] + residual[2] * residual[2];
        for (i32 j = 0; j < 3; ++j)
            coeffs[j] -= dx[j];
        f64 mx = f64_max(f64_max(coeffs[0], coeffs[1]), coeffs[2]);
        if (mx > 200.0) {
            f64 sc = 200.0 / mx;
            coeffs[0] *= sc;
            coeffs[1] *= sc;
            coeffs[2] *= sc;
        }
        if (r < 1e-6)
            break;
    }
    return true;
}

PBRT_INLINE void store_poly(f32 *out_buf, i64 l, i64 res, i64 k, i64 j, i64 i, const f64 coeffs[3]) {
    constexpr f64 c0      = CIE_LAMBDA_MIN;
    constexpr f64 c1      = 1.0 / (CIE_LAMBDA_MAX - CIE_LAMBDA_MIN);
    constexpr f64 c1_sq   = c1 * c1;
    constexpr f64 c0c1    = c0 * c1;
    constexpr f64 c0c1_sq = c0c1 * c0c1;

    f64 A = coeffs[0], B = coeffs[1], C = coeffs[2];
    f32 p0 = (f32)(A * c1_sq);
    f32 p1 = (f32)(B * c1 - ((2.0 * A) * c0) * c1_sq);
    f32 p2 = (f32)(C - B * c0 * c1 + A * c0c1_sq);

    i64 idx = (((l * res + k) * res + j) * res + i) * 3;
    out_buf[idx + 0] = p0;
    out_buf[idx + 1] = p1;
    out_buf[idx + 2] = p2;
}

typedef struct {
    i32        l;
    i32        res;
    const f32 *scale;
    f32       *out_buf;
} RowWorkerCtx;

static void row_worker(i64 j_start, i64 j_end, i32 tid, void *raw) {
    (void)tid;
    const RowWorkerCtx *c = (const RowWorkerCtx *)raw;
    i64 l     = c->l;
    i64 res   = c->res;
    i64 start = res / 5;
    i64 l1    = (l + 1) % 3;
    i64 l2    = (l + 2) % 3;
    f64 res_m1_d = (f64)(res - 1);

    for (i64 j = j_start; j < j_end; ++j) {
        f64 y = (f64)j / res_m1_d;
        for (i64 i = 0; i < res; ++i) {
            f64 x = (f64)i / res_m1_d;
            f64 coeffs[3] = {0.0, 0.0, 0.0};
            f64 rgb[3];

            for (i64 k = start; k < res; ++k) {
                f64 b   = (f64)c->scale[k];
                rgb[l]  = b;
                rgb[l1] = x * b;
                rgb[l2] = y * b;
                if (!gauss_newton(rgb, coeffs, 15))
                    atomic_store_explicit(&g_lu_failed, 1, memory_order_relaxed);
                store_poly(c->out_buf, l, res, k, j, i, coeffs);
            }

            coeffs[0] = coeffs[1] = coeffs[2] = 0.0;
            for (i64 k = start; k >= 0; --k) {
                f64 b   = (f64)c->scale[k];
                rgb[l]  = b;
                rgb[l1] = x * b;
                rgb[l2] = y * b;
                if (!gauss_newton(rgb, coeffs, 15))
                    atomic_store_explicit(&g_lu_failed, 1, memory_order_relaxed);
                store_poly(c->out_buf, l, res, k, j, i, coeffs);
            }
        }
    }
}

int c_main(int argc, char **argv) {
    if (argc < 3 || argv[2][0] == '\0') {
        c_printf("Syntax: rgb2spec_opt <resolution> <output> [<gamut>]\n"
                 "  gamut: sRGB,eRGB,XYZ,ProPhotoRGB,ACES2065_1,REC2020,DCI_P3\n");
        return 1;
    }

    const char *gamut_name = (argc >= 4) ? argv[3] : "sRGB";
    Gamut gamut = parse_gamut(gamut_name);
    if (gamut == GAMUT_INVALID) {
        c_eprintf("Error: unknown gamut '%s'!\n", gamut_name);
        return 1;
    }

    const char *endp = nullptr;
    i64 res64 = c_strtoll(argv[1], &endp, 10);
    if (!endp || *endp != '\0' || res64 < 2 || res64 > 1024) {
        c_eprintf("Error: invalid resolution '%s'!\n", argv[1]);
        return 1;
    }
    i32 res = (i32)res64;
    const char *out_path = argv[2];

    usize res_u    = (usize)res;
    usize data_cnt = 9u * res_u * res_u * res_u; // 3 * res^3 * 3
    usize tot_bytes = 4u + (res_u + data_cnt) * sizeof(f32);

    u8 *buf = (u8 *)sys_alloc(tot_bytes);
    if (!buf) {
        c_eprintf("Error: memory allocation failed!\n");
        return 1;
    }

    f64 t0 = sys_time_sec();
    c_printf("Optimizing %s spectra (res=%d)...\n", gamut_name, res);

    init_tables(gamut);
    sys_parallel_init(0);
    atomic_store_explicit(&g_lu_failed, 0, memory_order_relaxed);

    memcpy(buf, &res, 4);
    f32 *scale   = (f32 *)(buf + 4);
    f32 *out_buf = (f32 *)(buf + 4 + res_u * sizeof(f32));

    for (i32 k = 0; k < res; ++k) {
        f64 t = (f64)k / (f64)(res - 1);
        scale[k] = (f32)smoothstep_f64(smoothstep_f64(t));
    }

    RowWorkerCtx ctx = {0, res, scale, out_buf};
    for (i32 l = 0; l < 3; ++l) {
        ctx.l = l;
        sys_parallel_for(0, res, 1, row_worker, &ctx);
    }

    bool lu_err = atomic_load_explicit(&g_lu_failed, memory_order_acquire) != 0;
    sys_parallel_cleanup();

    if (lu_err) {
        c_eprintf("Error: LU decomposition failed!\n");
        sys_free(buf);
        return 1;
    }

    bool wrote = sys_write_entire_file(out_path, buf, tot_bytes);
    sys_free(buf);
    if (!wrote) {
        c_eprintf("Error: failed to write '%s'!\n", out_path);
        return 1;
    }

    c_printf("Wrote table: %s (%zu bytes in %.3fs)\n", out_path, tot_bytes, sys_time_sec() - t0);
    return 0;
}
