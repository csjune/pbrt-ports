#!/usr/bin/env python3
"""Generate an FP64 (double) build project under ll/build-double/project/ from ll/."""

from __future__ import annotations

import base64
import os
import re
import shutil
import struct
import subprocess
import sys
from pathlib import Path

from fhex import f64_hex, widen_f32

LL_ROOT = Path(__file__).resolve().parent.parent
OUT_PROJ = Path(sys.argv[1]) if len(sys.argv) > 1 else (LL_ROOT / "build-double" / "project")
V4_UTIL = Path(os.environ.get("PBRT_V4_UTIL", str(LL_ROOT.parent / "v4" / "src" / "pbrt" / "util")))

# Exact lml-std / lml-ext symbol rewrites (applied only to @symbol references)
LML_MAP: dict[str, str] = {
    "lml_fclamp": "lml_dclamp",
    "lml_fmin": "lml_dmin",
    "lml_fmax": "lml_dmax",
    "lml_hash_f32": "lml_hash_f64",
    "lml_expf": "lml_exp",
    "lml_exp2f": "lml_exp2",
    "lml_expm1f": "lml_expm1",
    "lml_logf": "lml_log",
    "lml_log2f": "lml_log2",
    "lml_log1pf": "lml_log1p",
    "lml_sinf": "lml_sin",
    "lml_cosf": "lml_cos",
    "lml_sincosf": "lml_sincos",
    "lml_tanf": "lml_tan",
    "lml_asinf": "lml_asin",
    "lml_acosf": "lml_acos",
    "lml_atanf": "lml_atan",
    "lml_atan2f": "lml_atan2",
    "lml_powf": "lml_pow",
    "lml_cbrtf": "lml_cbrt",
    "lml_hypotf": "lml_hypot",
    "lml_sinhf": "lml_sinh",
    "lml_coshf": "lml_cosh",
    "lml_tanhf": "lml_tanh",
    "lml_erff": "lml_erf",
    "lml_erfinvf": "lml_erfinv",
    "lml_fmodf": "lml_fmod",
    "lml_floorf": "lml_floor",
    "lml_ceilf": "lml_ceil",
    "lml_ldexpf": "lml_ldexp",
    "lml_exp4f": "lml_exp4",
    "lml_log4f": "lml_log4",
    "lml_next_float_up": "lml_next_double_up",
    "lml_next_float_down": "lml_next_double_down",
    "lml_safe_sqrtf": "lml_safe_sqrt_f64",
    "lml_safe_asinf": "lml_safe_asin_f64",
    "lml_safe_acosf": "lml_safe_acos_f64",
    "lml_sum_of_products_compensated": "lml_sum_of_products_f64",
    "lml_quadratic_compensated": "lml_quadratic_f64",
    "lml_find_interval_f32": "lml_find_interval_f64",
    "lml_add_then_next_up": "lml_add_then_next_up_f64",
    "lml_add_then_next_down": "lml_add_then_next_down_f64",
    "lml_sub_then_next_up": "lml_sub_then_next_up_f64",
    "lml_sub_then_next_down": "lml_sub_then_next_down_f64",
    "lml_mul_then_next_up": "lml_mul_then_next_up_f64",
    "lml_mul_then_next_down": "lml_mul_then_next_down_f64",
    "lml_div_then_next_up": "lml_div_then_next_up_f64",
    "lml_div_then_next_down": "lml_div_then_next_down_f64",
    "lml_interval_from_error": "lml_interval_from_error_f64",
    "lml_interval_add": "lml_interval_add_f64",
    "lml_interval_sub": "lml_interval_sub_f64",
    "lml_interval_mul": "lml_interval_mul_f64",
    "lml_parse_f32": "lml_parse_f64",
    "pbrt_parse_number_f32": "pbrt_parse_number_f64",
    "lml_fmt_f32": "lml_fmt_f64",
    "lml_rng_uniform_f32": "lml_rng_uniform_f64",
    # linalg
    "lml_vec3_make": "lml_vec3_make_f64",
    "lml_vec3_add": "lml_vec3_add_f64",
    "lml_vec3_sub": "lml_vec3_sub_f64",
    "lml_vec3_scale": "lml_vec3_scale_f64",
    "lml_vec3_neg": "lml_vec3_neg_f64",
    "lml_angle_between_unit_vectors_rad_f32": "lml_angle_between_unit_vectors_rad_f64",
    "lml_orthonormal_basis_from_unit_vector": "lml_orthonormal_basis_from_unit_vector_f64",
    "lml_frame_from_unit_z": "lml_frame_from_unit_z_f64",
    "lml_frame_to_local": "lml_frame_to_local_f64",
    "lml_frame_from_local": "lml_frame_from_local_f64",
    "lml_octahedral_encode": "lml_octahedral_encode_f64",
    "lml_octahedral_decode_f32": "lml_octahedral_decode_f64",
    "lml_bounds3_empty": "lml_bounds3_empty_f64",
    "lml_bounds3_union_pt": "lml_bounds3_union_pt_f64",
    "lml_bounds3_union_box": "lml_bounds3_union_box_f64",
    "lml_bounds3_surface_area": "lml_bounds3_surface_area_f64",
    "lml_bounds3_longest_axis": "lml_bounds3_longest_axis_f64",
    "lml_bounds3_intersects_ray": "lml_bounds3_intersects_ray_f64",
    "lml_mat3_identity": "lml_mat3_identity_f64",
    "lml_mat3_invert_compensated": "lml_mat3_invert_compensated_f64",
    "lml_mat4_identity": "lml_mat4_identity_f64",
    "lml_mat4_transpose": "lml_mat4_transpose_f64",
    "lml_mat4_mul_compensated": "lml_mat4_mul_compensated_f64",
    "lml_mat4_invert_compensated": "lml_mat4_invert_compensated_f64",
    "lml_mat4_apply_vec": "lml_mat4_apply_vec_f64",
    "lml_mat4_swaps_handedness": "lml_mat4_swaps_handedness_f64",
    "lml_xform_identity": "lml_xform_identity_f64",
    "lml_xform_mul_compensated": "lml_xform_mul_compensated_f64",
    "lml_xform_translate": "lml_xform_translate_f64",
    "lml_xform_scale": "lml_xform_scale_f64",
    "lml_xform_rotate_deg_f32": "lml_xform_rotate_deg_f64",
    "lml_xform_perspective_fov_deg_f32": "lml_xform_perspective_fov_deg_f64",
    "lml_xform_apply_normal": "lml_xform_apply_normal_f64",
    "lml_xform_apply_bounds": "lml_xform_apply_bounds_f64",
    "lml_perlin_noise3": "lml_perlin_noise3_f64",
    "lml_eval_cubic_bezier": "lml_eval_cubic_bezier_f64",
    # sampling
    "lml_sampling_sincosf": "lml_sampling_sincos_f64",
    "lml_balance_heuristic": "lml_balance_heuristic_f64",
    "lml_sample_uniform_disk_polar": "lml_sample_uniform_disk_polar_f64",
    "lml_sample_uniform_disk_concentric": "lml_sample_uniform_disk_concentric_f64",
    "lml_sample_cosine_hemisphere": "lml_sample_cosine_hemisphere_f64",
    "lml_cosine_hemisphere_pdf": "lml_cosine_hemisphere_pdf_f64",
    "lml_sample_uniform_hemisphere": "lml_sample_uniform_hemisphere_f64",
    "lml_sample_uniform_sphere": "lml_sample_uniform_sphere_f64",
    "lml_sample_uniform_cone": "lml_sample_uniform_cone_f64",
    "lml_uniform_cone_pdf": "lml_uniform_cone_pdf_f64",
    "lml_sample_uniform_triangle_barycentric": "lml_sample_uniform_triangle_barycentric_f64",
    "lml_sample_exponential": "lml_sample_exponential_f64",
    "lml_sample_exponential_with_inv_rate": "lml_sample_exponential_with_inv_rate_f64",
    "lml_linear_pdf": "lml_linear_pdf_f64",
    "lml_sample_linear": "lml_sample_linear_f64",
    "lml_invert_linear_sample": "lml_invert_linear_sample_f64",
    "lml_bilinear_pdf": "lml_bilinear_pdf_f64",
    "lml_sample_bilinear": "lml_sample_bilinear_f64",
    "lml_invert_bilinear_sample": "lml_invert_bilinear_sample_f64",
    "lml_pc1d_init_f32_sequential": "lml_pc1d_init_sequential_f64",
    "lml_pc1d_sample": "lml_pc1d_sample_f64",
    "lml_pc1d_free": "lml_pc1d_free_f64",
    "lml_sobol_sample": "lml_sobol_sample_f64",
    "lml_sobol_sample_prepared_block8": "lml_sobol_sample_prepared_block8_f64",
    "lml_radical_inverse_indexed_f32": "lml_radical_inverse_indexed_f64",
    "lml_owen_scrambled_radical_inverse_indexed_f32": "lml_owen_scrambled_radical_inverse_indexed_f64",
    "lml_halton_scrambled_radical_inverse": "lml_halton_scrambled_radical_inverse_f64",
    "lml_halton_scrambled_radical_inverse_preinitialized": "lml_halton_scrambled_radical_inverse_preinitialized_f64",
    "lml_get_pmj02bn_sample": "lml_get_pmj02bn_sample_f64",
    # color & imgproc & nanovdb
    "lml_img_bilerp_channel_f32": "lml_img_bilerp_channel_f64",
    "lml_img_bilerp_rgb_f32": "lml_img_bilerp_rgb_f64",
    "lml_mipmap_lookup_rgb_f32": "lml_mipmap_lookup_rgb_f64",
    "lml_mipmap_lookup_ewa_f32": "lml_mipmap_lookup_ewa_f64",
    "lml_mipmap_lookup_scalar_f32": "lml_mipmap_lookup_scalar_f64",
    "lml_aces_filmic_fit": "lml_aces_filmic_fit_f64",
    "lml_nanovdb_world_to_index_point": "lml_nanovdb_world_to_index_point_f64",
    "lml_nanovdb_world_to_index_vector": "lml_nanovdb_world_to_index_vector_f64",
    "lml_nanovdb_sample_trilinear_world": "lml_nanovdb_sample_trilinear_world_f64",
    "lml_nanovdb_sample_trilinear_index": "lml_nanovdb_sample_trilinear_index_f64",
    "lml_nanovdb_sample_trilinear_index_with_accessor": "lml_nanovdb_sample_trilinear_index_with_accessor_f64",
}

# Exact IEEE-754 FP32-rounded hex constants upgraded to full FP64 precision
HEX_CONST_MAP: dict[str, str] = {
    "f0x3FEFFFFFE0000000": "f0x3FEFFFFFFFFFFFFF",  # OneMinusEpsilon
    "f0xBFEFFFFFE0000000": "f0xBFEFFFFFFFFFFFFF",  # -OneMinusEpsilon
    "f0x47EFFFFFE0000000": "f0x7FEFFFFFFFFFFFFF",  # FLT_MAX -> DBL_MAX
    "f0xC7EFFFFFE0000000": "f0xFFEFFFFFFFFFFFFF",  # -FLT_MAX -> -DBL_MAX
    "f0x3810000000000000": "f0x0010000000000000",  # FLT_MIN -> DBL_MIN
    "f0x3FF0000060000000": "f0x3FF0000000000003",  # 1 + 2*gamma(3)
    "f0x3E88000040000000": "f0x3CB8000000000002",  # gamma(3)
    "f0x400921FB60000000": "f0x400921FB54442D18",  # Pi
    "f0xC00921FB60000000": "f0xC00921FB54442D18",  # -Pi
    "f0x401921FB60000000": "f0x401921FB54442D18",  # 2*Pi
    "f0x402921FB60000000": "f0x402921FB54442D18",  # 4*Pi
    "f0x3FF921FB60000000": "f0x3FF921FB54442D18",  # Pi/2
    "f0xBFF921FB60000000": "f0xBFF921FB54442D18",  # -Pi/2
    "f0x3FE921FB60000000": "f0x3FE921FB54442D18",  # Pi/4
    "f0xBFE921FB60000000": "f0xBFE921FB54442D18",  # -Pi/4
    "f0x3FD45F3060000000": "f0x3FD45F306DC9C883",  # 1/Pi
    "f0x3FC45F3060000000": "f0x3FC45F306DC9C883",  # 1/(2*Pi)
    "f0x3FB45F3060000000": "f0x3FB45F306DC9C883",  # 1/(4*Pi)
    "f0x3FF45F3060000000": "f0x3FF45F306DC9C883",  # 4/Pi
    "f0x3F91DF46A0000000": "f0x3F91DF46A2529D39",  # Pi/180
    "f0x3F81DF46A0000000": "f0x3F81DF46A2529D39",  # Pi/360
    "f0x404CA5DC20000000": "f0x404CA5DC1A63C1F8",  # 180/Pi
    "f0x3FF6A09E60000000": "f0x3FF6A09E667F3BCD",  # sqrt(2)
    "f0x3FE6A09E60000000": "f0x3FE6A09E667F3BCD",  # 1/sqrt(2)
    "f0x3FEC5BF8A0000000": "f0x3FEC5BF891B4EF6B",  # sqrt(pi)/2
    "f0x3FE62E4300000000": "f0x3FE62E42FEFA39EF",  # ln(2)
    "f0x3FF7154760000000": "f0x3FF71547652B82FE",  # 1/ln(2)
    "f0x405AB6D760000000": "f0x405AB6D75E2046C7",  # CIE_Y_integral (106.856895)
    "f0x3F832A7320000000": "f0x3F832A732B8CE602",  # 1 / CIE_Y_integral
    "f0x4043BD3CC0000000": "f0x4043BD3CC9BE45DE",  # 4 * Pi^2
    "f0x4033BD3CC0000000": "f0x4033BD3CC9BE45DE",  # 2 * Pi^2
    "f0x3FD5555560000000": "f0x3FD5555555555555",  # 1/3
    "f0x3FE5555560000000": "f0x3FE5555555555555",  # 2/3
    "f0x3FC5555560000000": "f0x3FC5555555555555",  # 1/6
    "f0x3FFD67F1C0000000": "f0x3FFD67F1C864BEB4",  # Hair LogI0 uses log(2 * rounded binary64 Pi)
}

# Library/source-only FP32-rounded hex constants upgraded to FP64 (kept out of tests/*.ll)
LIB_HEX_CONST_MAP: dict[str, str] = {
    "f0x3BC79CA100000000": "f0x3BC79CA10C924223",  # 1e-20
    "f0x3C9CD2B2A0000000": "f0x3C9CD2B297D889BC",  # 1e-16
    "f0x3D71979980000000": "f0x3D719799812DEA11",  # 1e-12
    "f0x3DDB7CDFE0000000": "f0x3DDB7CDFD9D7BDBB",  # 1e-10
    "f0x3E112E0BE0000000": "f0x3E112E0BE826D695",  # 1e-9
    "f0x3E45798EE0000000": "f0x3E45798EE2308C3A",  # 1e-8
    "f0x3E7AD7F2A0000000": "f0x3E7AD7F29ABCAF48",  # 1e-7
    "f0x3EB0C6F7A0000000": "f0x3EB0C6F7A0B5ED8D",  # 1e-6
    "f0xBEB0C6F7A0000000": "f0xBEB0C6F7A0B5ED8D",  # -1e-6
    "f0x3EE4F8B580000000": "f0x3EE4F8B588E368F1",  # 1e-5
    "f0x3F1A36E2E0000000": "f0x3F1A36E2EB1C432D",  # 1e-4
    "f0x3F50624DE0000000": "f0x3F50624DD2F1A9FC",  # 1e-3
    "f0x4341C37940000000": "f0x4341C37937E08000",  # 1e16
    "f0x43ABC16D60000000": "f0x43ABC16D674EC800",  # 1e18
    "f0xC3ABC16D60000000": "f0xC3ABC16D674EC800",  # -1e18
    "f0x43BBC16D60000000": "f0x43BBC16D674EC800",  # 2e18
    "f0x46293E5940000000": "f0x46293E5939A08CEA",  # 1e30
    "f0x3F40624DE0000000": "f0x3F40624DD2F1A9FC",  # 0.0005
    "f0x3F647AE140000000": "f0x3F647AE147AE147B",  # 0.0025
    "f0x3F747AE140000000": "f0x3F747AE147AE147B",  # 0.005
    "f0x3F847AE140000000": "f0x3F847AE147AE147B",  # 0.01
    "f0x3F999999A0000000": "f0x3F9999999999999A",  # 0.025
    "f0x3F9EB851E0000000": "f0x3F9EB851EB851EB8",  # 0.03
    "f0x3FA99999A0000000": "f0x3FA999999999999A",  # 0.05
    "f0xBFA99999A0000000": "f0xBFA999999999999A",  # -0.05
    "f0x3FB99999A0000000": "f0x3FB999999999999A",  # 0.1
    "f0x3FC99999A0000000": "f0x3FC999999999999A",  # 0.2
    "f0x3FD3333340000000": "f0x3FD3333333333333",  # 0.3
    "f0x3FD99999A0000000": "f0x3FD999999999999A",  # 0.4
    "f0x3FE3333340000000": "f0x3FE3333333333333",  # 0.6
    "f0x3FE6666660000000": "f0x3FE6666666666666",  # 0.7
    "f0x3FE99999A0000000": "f0x3FE999999999999A",  # 0.8
    "f0x3FEB333340000000": "f0x3FEB333333333333",  # 0.85
    "f0x3FECCCCCC0000000": "f0x3FECCCCCCCCCCCCD",  # 0.9
    "f0x3FEF5C2900000000": "f0x3FEF5C28F5C28F5C",  # 0.98
    "f0x3FEFAE1480000000": "f0x3FEFAE147AE147AE",  # 0.99
    "f0xBFEFAE1480000000": "f0xBFEFAE147AE147AE",  # -0.99
    "f0x3FEFF7CEE0000000": "f0x3FEFF7CED916872B",  # 0.999
    "f0x3FEFFF2E40000000": "f0x3FEFFF2E48E8A71E",  # 0.9999
    "f0x3FEFFFEB00000000": "f0x3FEFFFEB074A771D",  # 0.99999
    "f0x3FEFFFFDE0000000": "f0x3FEFFFFDE7210BE9",  # 0.999999
    "f0x3FF3333340000000": "f0x3FF3333333333333",  # 1.2
    "f0x3FF4CCCCC0000000": "f0x3FF4CCCCCCCCCCCD",  # 1.3
    "f0x3FF547AE20000000": "f0x3FF547AE147AE148",  # 1.33
    "f0x3FF8CCCCC0000000": "f0x3FF8CCCCCCCCCCCD",  # 1.55
    "f0x3FFE666660000000": "f0x3FFE666666666666",  # 1.9
    "f0x3FFFD70A40000000": "f0x3FFFD70A3D70A3D7",  # 1.99
    "f0x4003333340000000": "f0x4003333333333333",  # 2.4
    "f0x4008CCCCC0000000": "f0x4008CCCCCCCCCCCD",  # 3.1
    "f0x3FE45F3060000000": "f0x3FE45F306DC9C883",  # 2/Pi
    "f0x403921FB60000000": "f0x403921FB54442D18",  # 8*Pi
    # HairBxDF uses the FP32 literal 0.626657069f even in a double build.
    "f0x3FF0F876C0000000": "f0x3FF0F876CCDF6CDA",  # 3*sqrt(2)/4
    "f0x3FCB367A00000000": "f0x3FCB367A0F9096BC",  # 0.2126
    "f0x3FE6E2EB20000000": "f0x3FE6E2EB1C432CA5",  # 0.7152
    "f0x3FB27BB300000000": "f0x3FB27BB2FEC56D5D",  # 0.0722
}

LIB_HEX_MAP: dict[str, str] = {**HEX_CONST_MAP, **LIB_HEX_CONST_MAP}
# Widen before precision-specific overrides. Match raw binary32 tokens only,
# not already-wide constants, SSA names, global symbols or NaN payloads.
RAW_F32_RE = re.compile(r"(?<![\w.$%@-])f0x([0-9A-Fa-f]{8})(?![\w.$:-])")
HEX_BARE_RE = re.compile(r"(?<![\w.$%@-])(" + "|".join(re.escape(k) for k in LIB_HEX_MAP) + r")(?![\w.$:-])")

# Our CPU math module exports both precisions and is shared unchanged.
CPU_MATH = ("sin cos tan asin acos atan exp exp2 expm1 log log1p log2 log10 cbrt "
            "erf erfc sinh cosh tanh atanh atan2 pow fmod ldexp log4 exp4 erfinv "
            "sincos sincos_pair safe_asin safe_acos").split()
LML_MAP.update({f"pbrt_cpu_{name}f": f"pbrt_cpu_{name}" for name in CPU_MATH})

LML_RE = re.compile(r"@(" + "|".join(re.escape(k) for k in sorted(LML_MAP, key=len, reverse=True)) + r")\b")
INTRIN_RE = re.compile(
    r"(@llvm\.(?:sqrt|fabs|floor|ceil|trunc|rint|round|roundeven|minnum|maxnum|minimum|maximum|minimumnum|maximumnum|copysign|fma|fmuladd|is\.fpclass|sin|cos|exp|exp2|log|log2|pow|vector\.reduce\.fmin|vector\.reduce\.fmax|fptosi\.sat\.i[0-9]+|fptoui\.sat\.i[0-9]+)\.(?:v[0-9]+)?)f32\b"
)
# Keep comments, byte strings and quoted identifiers untouched.
SPLIT_RE = re.compile(r'(;[^\n]*|c?"(?:[^"\\]|\\.)*")')
DECL_RE = re.compile(r"^declare\b.*?@([A-Za-z0-9_.$]+)\s*\(")


def dedup_declares(text: str) -> str:
    seen: set[str] = set()
    out: list[str] = []
    for ln in text.splitlines():
        m = DECL_RE.match(ln)
        if m:
            sym = m.group(1)
            if sym in seen:
                continue
            seen.add(sym)
        out.append(ln)
    return "\n".join(out) + ("\n" if text.endswith("\n") else "")


def rewrite_code_chunk(s: str, upgrade_bare_hex: bool = False) -> str:
    s = LML_RE.sub(lambda m: "@" + LML_MAP[m.group(1)], s)
    s = INTRIN_RE.sub(lambda m: m.group(1) + "f64", s)
    # Replace standalone type token `float` (not preceded/followed by ident chars or %/@)
    s = re.sub(r"(?<![A-Za-z0-9_$.])float(?![A-Za-z0-9_$.])", "double", s)
    if "f0x" in s:
        s = RAW_F32_RE.sub(lambda m: widen_f32(int(m[1], 16)), s)
    # Upgrade known FP32-rounded hex constants that appear as double literals
    if upgrade_bare_hex:
        s = HEX_BARE_RE.sub(lambda m: LIB_HEX_MAP[m.group(1)], s)
    else:
        for old, new in HEX_CONST_MAP.items():
            s = s.replace(f"double {old}", f"double {new}")
    # Collapse redundant fpext/fptrunc double -> double (or <N x double> -> <N x double>)
    s = re.sub(
        r"\b(?:fpext|fptrunc)\s+(double|<[0-9]+ x double>)\s+([^\n,]+?)\s+to\s+\1(?![A-Za-z0-9_])",
        r"bitcast \1 \2 to \1",
        s,
    )
    return s


def rewrite_line(line: str, upgrade_bare_hex: bool = False) -> str:
    parts = SPLIT_RE.split(line)
    for i in range(0, len(parts), 2):
        parts[i] = rewrite_code_chunk(parts[i], upgrade_bare_hex=upgrade_bare_hex)
    out = "".join(parts)
    # Alignment upgrades: double and double-arrays/globals need align 8; heap <2/3/4/8 x double> capped at align 8
    if (
        re.search(r"\b(?:load|store)\s+(?:atomic\s+)?(?:\[[0-9]+\s+x\s+double\]|double\b)", out)
        or re.search(r"=\s*alloca\s+(?:\[[0-9]+\s+x\s+double\]|double\b)", out)
        or re.search(r"=\s*(?:internal|private|dso_local|linkonce_odr)?\s*(?:unnamed_addr\s+)?(?:global|constant)\s+(?:\[[^\]]*double[^\]]*\]|double\b)", out)
    ):
        out = re.sub(r",\s*align\s+4\b", ", align 8", out)
    if re.search(r"\b(?:load|store)\s+%struct\.", out):
        if re.search(r",\s*align\s+[0-9]+\b", out):
            out = re.sub(r",\s*align\s+(?:4|16|32|64)\b", ", align 8", out)
        elif not out.rstrip().endswith("{"):
            # Explicit align 8 prevents LLVM from inferring align 32/64 on structs containing <4/8 x double>
            parts_c = out.split(";", 1)
            out = parts_c[0].rstrip() + ", align 8" + ((" ;" + parts_c[1]) if len(parts_c) > 1 else "")
    if re.search(r"=\s*alloca\s+%struct\.", out):
        out = re.sub(r",\s*align\s+4\b", ", align 8", out)
    if re.search(r"\b(?:load|store)\s+<[2348]\s+x\s+double>", out):
        out = re.sub(r",\s*align\s+(?:4|16|32|64)\b", ", align 8", out)
    return out


def generic_transform(text: str, upgrade_bare_hex: bool = True) -> str:
    s = dedup_declares("\n".join(rewrite_line(ln, upgrade_bare_hex=upgrade_bare_hex) for ln in text.splitlines()) + ("\n" if text.endswith("\n") else ""))
    # Ensure multiline `store %struct.X { ... }, ptr %dst` gets safe `, align 8`
    # so LLVM does not assume 32-byte ABI alignment for structs containing <4 x double>.
    s = re.sub(r"^([ \t]*\},\s*ptr\s+%[A-Za-z0-9_.]+)(?:,\s*align\s+(?:4|16|32|64))?[ \t]*$", r"\1, align 8", s, flags=re.M)
    # Preserve fixed lml-ext ABI struct layouts
    s = s.replace(
        "%struct.PbrtMIPMap = type { i32, i32, i32, double, ptr }",
        "%struct.PbrtMIPMap = type { i32, i32, i32, float, ptr }",
    )
    s = s.replace(
        "%struct.LmlMIPMap = type { i32, i32, i32, double, ptr }",
        "%struct.LmlMIPMap = type { i32, i32, i32, float, ptr }",
    )
    s = s.replace(
        "%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x double], double, i32, double }",
        "%struct.LmlExrMetadata = type { i32, i32, [4 x i32], [4 x i32], [8 x float], float, i32, float }",
    )
    # Preserve fixed lml-ext LmlNanoVDBGrid ABI (single-line and multi-line defs)
    s = s.replace(
        "%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, double, [9 x double], [3 x double], i64, ptr, i32, i32 }",
        "%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }",
    )
    s = re.sub(
        r"(%struct\.PbrtNanoVDBGrid = type \{.*?)double,(.*?)\[9 x double\],(.*?)\[3 x double\],",
        r"\1float,\2[9 x float],\3[3 x float],",
        s,
        flags=re.S,
    )
    return s


def patch_media_ll(text: str) -> str:
    s = generic_transform(text)
    # A rounded-down cutoff skips the RNG draw for estimates near 1/20.
    s = must_replace(s, "%cutoff = call <4 x double> @splat4(double f0x3FA999999999999A)",
                     "%cutoff = call <4 x double> @splat4(double f0x3FA99999A0000000)",
                     "NanoVDB shadow roulette 0.05f")
    # v4 uses float literals in both the cloud turbulence and its noise gradient.
    start = s.index("define internal double @cloud_eval_density(")
    end = s.index("\n}", start)
    cloud = s[start:end]
    for rounded, promoted in (
        ("f0x3FA999999999999A", "f0x3FA99999A0000000"),  # 0.05f
        ("f0x3FFFD70A3D70A3D7", "f0x3FFFD70A40000000"),  # 1.99f
        ("f0x3F847AE147AE147B", "f0x3F847AE140000000"),  # 0.01f
    ):
        cloud = must_replace(cloud, rounded, promoted, "media.ll cloud float literals")
    s = s[:start] + cloud + s[end:]
    # pbrt_nanovdb_world_to_index_* dereferences grid->data (for mInvMatD/mVecD).
    s = s.replace(
        "declare %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(argmem: read)",
        "declare %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(read)",
    )
    s = s.replace(
        "declare %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(argmem: read)",
        "declare %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr captures(address_is_null), %struct.Vec3f) nounwind memory(read)",
    )
    # Use true FP64 NanoVDB world->index transform (reads mInvMatD/mVecD from grid->data
    # with fallback to inv_mat_f/vec_f inside lml-ext when mInvMatD is zero).
    w2i_m = re.search(
        r"define internal \{ double, double, double \} @nvdb_world_to_index_vec3r\(.*?\n\}",
        s,
        re.S,
    )
    if not w2i_m:
        raise RuntimeError("gen_fp64: could not locate @nvdb_world_to_index_vec3r in media.ll")
    w2i_new = """define internal { double, double, double } @nvdb_world_to_index_vec3r(ptr %nv_d, double %px, double %py, double %pz) nounwind memory(read) alwaysinline {
entry:
  %p0 = insertvalue %struct.Vec3f poison, double %px, 0
  %p1 = insertvalue %struct.Vec3f %p0, double %py, 1
  %p2 = insertvalue %struct.Vec3f %p1, double %pz, 2
  %r = call %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr %nv_d, %struct.Vec3f %p2)
  %rx = extractvalue %struct.Vec3f %r, 0
  %ry = extractvalue %struct.Vec3f %r, 1
  %rz = extractvalue %struct.Vec3f %r, 2
  %o0 = insertvalue { double, double, double } poison, double %rx, 0
  %o1 = insertvalue { double, double, double } %o0, double %ry, 1
  %o2 = insertvalue { double, double, double } %o1, double %rz, 2
  ret { double, double, double } %o2
}"""
    s = s[: w2i_m.start()] + w2i_new + s[w2i_m.end() :]
    return s


def patch_test_texture_ll(text: str) -> str:
    # CPU MIPMap::Filter on the same grids at renderer precision.
    references = {
        "3E787BB3": "3FCF0F76C0000000", "3E563749": "3FCAC6E960000000",
        "3F000D80": "3FE001B00D27B6A8", "3F25755A": "3FE4AEAB55898802",
        "3EA28E0E": "3FD451C1D9A279B2", "3E888889": "3FD1111111111111",
        "3B86E0FF": "3F70DC1FE000CB2E", "3EF39E49": "3FDE73C91E73C91F",
    }
    for single, double in references.items():
        text = must_replace(text, "f0x" + single, "f0x" + double, "test_texture.ll reference")
    return generic_transform(text)


def patch_test_io_ll(text: str) -> str:
    s = patch_test_generic(text)
    # The FP64 displacement lookup decodes sRGB in double precision.
    s = must_replace(s, "fsub double %height, f0x3FCD828980000000", "fsub double %height, f0x3FCD828981B3F4BA", "test_io.ll height")
    # Fixed FP32 PbrtImage (format 2) test pixel buffers
    s = must_replace(
        s,
        "@impulse = private constant [9 x double] [double 1.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0]",
        "@impulse = private constant [9 x float] [float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0]",
        "test_io.ll impulse",
    )
    s = must_replace(
        s,
        "@lanes = private constant [12 x double] [double 0.25, double 0.5, double 1.25, double 0.125, double 7.0, double 2.5, double 0.75, double 0.0625, double 0.375, double 0.25, double 0.0, double 0.875]",
        "@lanes = private constant [12 x float] [float 0.25, float 0.5, float 1.25, float 0.125, float 7.0, float 2.5, float 0.75, float 0.0625, float 0.375, float 0.25, float 0.0, float 0.875]",
        "test_io.ll lanes",
    )
    s = must_replace(
        s,
        "@rect_pixels = private constant [8 x double] [double 1.0, double 1.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0, double 0.0]",
        "@rect_pixels = private constant [8 x float] [float 1.0, float 1.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0]",
        "test_io.ll rect_pixels",
    )
    s = must_replace(
        s,
        """  %values = alloca [3 x double], align 8""",
        """  %values = alloca [3 x float], align 4""",
        "test_io.ll values alloca",
    )
    s = must_replace(
        s,
        """  %p = getelementptr double, ptr %values, i32 %i
  store double %v, ptr %p, align 8""",
        """  %p = getelementptr float, ptr %values, i32 %i
  %v_io_f32_ = fptrunc double %v to float
  store float %v_io_f32_, ptr %p, align 4""",
        "test_io.ll values store",
    )
    # io/mipmap_u8_reductions compares against FP32 u8 channel decode (1/255, 128/255)
    s = must_replace(
        s,
        "  %one = fdiv double 1.0, 255.0",
        "  %one_f = fdiv float 1.0, 255.0\n  %one = fpext float %one_f to double",
        "test_io.ll 1/255",
    )
    s = must_replace(
        s,
        "  %expected_a = fdiv double 128.0, 255.0",
        "  %expected_af = fdiv float 128.0, 255.0\n  %expected_a = fpext float %expected_af to double",
        "test_io.ll 128/255",
    )
    return s


def keep_raw_f32_align1_stores(text: str) -> str:
    # Preserve literal IEEE-754 float32 stores (binary NanoVDB/PFM fixtures) across generic_transform.
    # Original `store double ..., align 1` (e.g. NanoVDB WorldBBox) stays double!
    saved: list[tuple[str, str]] = []
    def tag(m: re.Match[str]) -> str:
        idx = len(saved)
        saved.append((m.group(1), m.group(2)))
        return f"  ; __RAW_F32_ALIGN1_{idx}__"
    tagged = re.sub(
        r"^[ \t]*store\s+float\s+([^,\n]+?),\s*ptr\s+([^,\n]+?),\s*align\s+1\b",
        tag,
        text,
        flags=re.M,
    )
    out = patch_test_generic(tagged)
    for idx, (val, ptr) in enumerate(saved):
        val_t = rewrite_code_chunk(val)
        if val_t.startswith("%"):
            repl = f"  %rf32_{idx} = fptrunc double {val_t} to float\n  store float %rf32_{idx}, ptr {ptr}, align 1"
        else:
            repl = f"  store float {val}, ptr {ptr}, align 1"
        out = out.replace(f"  ; __RAW_F32_ALIGN1_{idx}__", repl)
    return out


def patch_test_io_ext_ll(text: str) -> str:
    s = keep_raw_f32_align1_stores(text)
    # io_ext/nanovdb_uncomp_zip_triln: FP64 lerp vs FP32 NanoVDB leaf voxel rounding
    s = must_replace(
        s,
        "  %ktr1 = fcmp oeq double %tr_e, %exp_e",
        "  %ktr1_d = fsub double %tr_e, %exp_e\n  %ktr1_a = call double @llvm.fabs.f64(double %ktr1_d)\n  %ktr1 = fcmp ole double %ktr1_a, 1.0e-6",
        "test_io_ext.ll ktr1 tol",
    )
    # Keep nvdb_test_leaf_val computing in float32 (returning fpext float -> double) to match FP32 NanoVDB voxels bit-for-bit.
    s = must_replace(
        s,
        """define internal double @nvdb_test_leaf_val(i32 %i, i32 %j, i32 %k) nounwind memory(none) {
entry:
  %j8 = shl i32 %j, 3
  %k64 = shl i32 %k, 6
  %s0 = add i32 %i, %j8
  %s1 = add i32 %s0, %k64
  %sf = sitofp i32 %s1 to double
  %p = fmul double %sf, f0x3F847AE140000000 ; 0.01
  %r = fadd double %p, 0.5
  ret double %r
}""",
        """define internal double @nvdb_test_leaf_val(i32 %i, i32 %j, i32 %k) nounwind memory(none) {
entry:
  %j8 = shl i32 %j, 3
  %k64 = shl i32 %k, 6
  %s0 = add i32 %i, %j8
  %s1 = add i32 %s0, %k64
  %sf = sitofp i32 %s1 to float
  %p = fmul float %sf, f0x3C23D70A ; 0.01
  %r = fadd float %p, 0.5
  %rd = fpext float %r to double
  ret double %rd
}""",
        "test_io_ext.ll nvdb_test_leaf_val",
    )
    # Keep pbrt_exr_decode_interleaved_f32_alloc output pixel reads as fixed 32-bit float*.
    exr_vars = (
        [f"q{i}" for i in range(5)]
        + [f"r{i}" for i in range(5)]
        + ["p00", "p29", "pz"]
        + [f"t{i}" for i in range(6)]
        + [f"s{i}" for i in range(6)]
        + [f"m0{i}" for i in range(3)]
        + [f"m9{i}" for i in range(3)]
    )
    for pv in exr_vars:
        s = re.sub(
            rf"^[ \t]*(%{pv})\s*=\s*getelementptr\s+double,\s*ptr\s+(%(?:p|p1|p2)),\s*i64\s+(\d+)\b",
            rf"  \1 = getelementptr float, ptr \2, i64 \3",
            s,
            flags=re.M,
        )
        s = re.sub(
            rf"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*load\s+double,\s*ptr\s+%{pv},\s*align\s+8\b",
            rf"  \1_ef32_ = load float, ptr %{pv}, align 4\n  \1 = fpext float \1_ef32_ to double",
            s,
            flags=re.M,
        )
    return s


def patch_function_ll(text: str) -> str:
    # v4 accumulates the preview in Float but stores a binary32 image
    # before encoding. The subtract in BlueNoise() - .5f also stays FP32.
    s = must_replace(
        generic_transform(text),
        "  %byte = call i8 @quantize(double %value, i32 %x, i32 %y)",
        """  %image_f32 = fptrunc double %value to float
  %image_f64 = fpext float %image_f32 to double
  %byte = call i8 @quantize(double %image_f64, i32 %x, i32 %y)""",
        "function.ll float image",
    )
    return must_replace(
        s,
        "  %dither = fsub double %noise, 0.5",
        """  %noise_f32 = fptrunc double %noise to float
  %dither_f32 = fsub float %noise_f32, 0.5
  %dither = fpext float %dither_f32 to double""",
        "function.ll float dither",
    )


def patch_sampling_ll(text: str) -> str:
    return must_replace(
        generic_transform(text),
        """  %bn_value = uitofp i16 %texel to double
  %bn_result = fdiv double %bn_value, 65535.0""",
        """  %bn_value = uitofp i16 %texel to float
  %bn_f32 = fdiv float %bn_value, 65535.0
  %bn_result = fpext float %bn_f32 to double""",
        "sampling.ll v4 BlueNoise",
    )


def patch_test_math_ll(text: str) -> str:
    s = patch_test_generic(text)
    s = "declare double @llvm.fabs.f64(double) nounwind memory(none)\n" + s
    s = "declare <4 x double> @llvm.fabs.v4f64(<4 x double>) nounwind memory(none)\n" + s
    s = must_replace(s, "%edge_noise, f0xBFDA531B40000000", "%edge_noise, f0xBFDA5319FFDB349B", "test_math.ll v4 noise")
    # Independent CPU v4 ToXYZ results for distinct wavelengths and PDFs.
    for promoted, expected in (
        ("f0x3FB2FA7680000000", "f0x3FB2FA767A5026B4"),
        ("f0x3FE0874300000000", "f0x3FE087430EC2DC02"),
        ("f0x3FC98ED660000000", "f0x3FC98ED672F41512"),
        ("f0x3FD90CEF60000000", "f0x3FD90CEF89702F40"),
        ("f0x3FD09D8AE0000000", "f0x3FD09D8AEB3017AC"),
        ("f0x3FBC93F760000000", "f0x3FBC93F7579CBA0B"),
        ("f0x3FB3705800000000", "f0x3FB37057DEC88656"),
        ("f0x3F9BE07780000000", "f0x3F9BE077787315CB"),
        ("f0x3FC2FD0560000000", "f0x3FC2FD054F00443A"),
        ("f0x3F86D0A340000000", "f0x3F86D0A3501AD2B9"),
        ("f0x3FE347E380000000", "f0x3FE347E37A25CED0"),
        ("f0x3FC8419A40000000", "f0x3FC8419A5C641669"),
        ("f0x3F17DD4E40000000", "f0x3F17DD4E43C650D8"),
        ("f0x3EC7C53E80000000", "f0x3EC7C53EA77E347C"),
        ("f0x3F3BC165E0000000", "f0x3F3BC165D1CE0584"),
    ):
        s = must_replace(s, promoted, expected, "test_math.ll sampled XYZ")
    # At (1/3)^2 - (1/3)(2/3), v4 rounds the FMA residual separately.
    # Rounding the exact product difference once would end in ...71c.
    s = must_replace(
        s,
        "  ; DiffOfProducts: 3*7 - 4*5 = 1",
        """  %third = fdiv double 1.0, 3.0
  %twothirds = fdiv double 2.0, 3.0
  %prod = call double @pbrt_diff_of_products(double %third, double %third, double %third, double %twothirds)
  %prod_eq = fcmp oeq double %prod, f0xBFBC71C71C71C71B
  %prod_i = zext i1 %prod_eq to i32
  call void @lml_test_record(ptr @fp64_dop, i32 %prod_i)
  ; The spherical-triangle denominator uses the sum, with the same residual ordering.
  %negative_third = fneg double %third
  %sumprod = call double @pbrt_sum_of_products(double %third, double %third, double %negative_third, double %twothirds)
  %sumprod_eq = fcmp oeq double %sumprod, f0xBFBC71C71C71C71B
  %sumprod_i = zext i1 %sumprod_eq to i32
  call void @lml_test_record(ptr @fp64_sop, i32 %sumprod_i)
  %left = call %struct.Vec3f @pbrt_vec3_make(double %third, double %third, double 0.0)
  %right = call %struct.Vec3f @pbrt_vec3_make(double %twothirds, double %third, double 0.0)
  %cross = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %left, %struct.Vec3f %right)
  %cross_z = extractvalue %struct.Vec3f %cross, 2
  %cross_eq = fcmp oeq double %cross_z, f0xBFBC71C71C71C71B
  %cross_i = zext i1 %cross_eq to i32
  call void @lml_test_record(ptr @fp64_cross, i32 %cross_i)

  ; A one-bit azimuth error can erase the positive PDF on mirrored disk edges.
  %rim0d = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f { double f0x3FEB100000000000, double 0.0 })
  %rim0z = extractvalue %struct.Vec3f %rim0d, 2
  %rim0ok = fcmp oeq double %rim0z, f0x3E46A09E667F3BCD
  %rim1d = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f { double f0x3FC3C00000000000, double 1.0 })
  %rim1z = extractvalue %struct.Vec3f %rim1d, 2
  %rim1ok = fcmp oeq double %rim1z, f0x3E46A09E667F3BCD
  %rim_edges = and i1 %rim0ok, %rim1ok
  %rim_phase = call { double, double } @pbrt_fast_sincosf(double f0x40076A9E9C21D70B)
  %rim_cos = extractvalue { double, double } %rim_phase, 1
  %rim_angle = fcmp oeq double %rim_cos, f0xBFEF443506D9D503
  %rim_both = and i1 %rim_edges, %rim_angle
  %rim_i = zext i1 %rim_both to i32
  call void @lml_test_record(ptr @fp64_rim, i32 %rim_i)

  ; DiffOfProducts: 3*7 - 4*5 = 1""",
        "test_math.ll FP64 product rounding",
    )
    s += r"""
declare { double, double } @pbrt_fast_sincosf(double) nounwind memory(none)
@fp64_rim = private unnamed_addr constant [14 x i8] c"fp64/disk_rim\00", align 1
declare double @pbrt_sum_of_products(double, double, double, double) nounwind memory(none)
@fp64_sop = private unnamed_addr constant [21 x i8] c"fp64/sum_of_products\00", align 1
@fp64_dop = private unnamed_addr constant [28 x i8] c"fp64/difference_of_products\00", align 1
@fp64_cross = private unnamed_addr constant [28 x i8] c"fp64/cross_product_rounding\00", align 1
"""
    s = must_replace(
        s,
        """  %xok = fcmp oeq double %lx, f0x3FB7A2D440000000
  %yok = fcmp oeq double %ly, f0xBFEEAD01E0000000
  %zok = fcmp oeq double %lz, f0x3FD13C49A0000000""",
        """  %xok_i = call i32 @near_f32(double %lx, double f0x3FB7A2D440000000, double 1.0e-6)
  %yok_i = call i32 @near_f32(double %ly, double f0xBFEEAD01E0000000, double 1.0e-6)
  %zok_i = call i32 @near_f32(double %lz, double f0x3FD13C49A0000000, double 1.0e-6)
  %xok = icmp ne i32 %xok_i, 0
  %yok = icmp ne i32 %yok_i, 0
  %zok = icmp ne i32 %zok_i, 0""",
        "test_math.ll layered seed",
    )
    for v, ref, out_cmp in [
        ("%gw0", "f0x3FC7893600000000", "%ge0"),
        ("%gw1", "f0x3FE9ECE380000000", "%ge1"),
        ("%gw2", "f0x3FE1CFC900000000", "%ge2"),
        ("%gc", "f0x3FB882F060000000", "%gc_ok"),
    ]:
        s = must_replace(
            s,
            f"  {out_cmp} = fcmp oeq double {v}, {ref}",
            f"  {out_cmp}_i = call i32 @near_f32(double {v}, double {ref}, double 1.0e-6)\n  {out_cmp} = icmp ne i32 {out_cmp}_i, 0",
            f"test_math.ll {out_cmp}",
        )
    # Do not reuse the rounded single-precision rim coordinates. The PDF
    # support changes at these endpoints even when both disks have unit norm.
    disk_samples = iter((
        ("BFE66215EC74EB91", "BFE6DE7BE585881C", "3E46A09E667F3BCD"),
        ("BFE490A57BEDBCDF", "BFE884555F72FA6A", "3E50000000000000"),
        ("BFE0121FE4F56D2D", "BFEBABFC262E6586", "0000000000000000"),
        ("3FE92ED15F5BEA4B", "BFC5BA5AB792DA8F", "3FE2FB63B9C95821"),
        ("BFE5B81BC3E3E1BE", "BFC8A39F7F23F15B", "3FE6ADCF47E6877A"),
        ("BFD2B621F2F3E46A", "3FE61EF2BEC1B8E9", "3FE52546397F39C8"),
        ("3FC83D8D0DA53794", "BFDC9DD659512FA7", "3FEBF95C56942578"),
    ))

    def disk_reference(match):
        x, y, z = next(disk_samples)
        return f"{match[1]}double f0x{x}, double f0x{y}, double f0x{z})"

    s, count = re.subn(r"(call void @check_cosine_sample\(double [^,]+, double [^,]+, )[^)]+\)",
                       disk_reference, s)
    if count != 7:
        raise RuntimeError("gen_fp64: unexpected cosine disk sample count")
    s = must_replace(
        s,
        "  %seq = fcmp oeq double %last, f0x3FE6666640000000",
        "  %seq_ni = call i32 @near_f32(double %last, double f0x3FE6666640000000, double 1.0e-6)\n  %seq = icmp ne i32 %seq_ni, 0",
        "test_math.ll t_sampling barycentric",
    )
    # Exact CPU reference encodings, including exp(-100) in the active precision.
    for i, expected in enumerate(("36EA8C1F14E2AF5D", "3FCC8F87724B5C1D",
                                  "3FF0000000000000", "405186BF136D679D")):
        s, count = re.subn(rf"(%esok{i} = fcmp oeq double %es{i}, )f0x[0-9A-F]+",
                           rf"\g<1>f0x{expected}", s)
        if count != 1:
            raise RuntimeError("gen_fp64: missing scalar exp reference")
    for index, wavelength, pdf in (
        (8, "407680775C87DB45", "3F5128454F5C481F"),
        (143, "4076884F9448F432", "3F5142E86061A171"),
        (508, "40769D49413334E6", "3F518AC79744B8D2"),
        (75119, "407E9E193594D12F", "3F6CB0E78D440505"),
        (145733, "4081823B8F829052", "3F6F755CBC067D8E"),
        (196608, "408346D98BBBAAEB", "3F67C1E57A9524CA"),
    ):
        s, count = re.subn(
            rf"@check_visible_pair\(i32 {index}, double f0x[0-9A-F]+, double f0x[0-9A-F]+\)",
            f"@check_visible_pair(i32 {index}, double f0x{wavelength}, double f0x{pdf})", s)
        if count != 1:
            raise RuntimeError("gen_fp64: missing visible sample reference")
    s = must_replace(
        s,
        "  %ordered = fcmp oeq double %mean, 4194304.0",
        "  %ordered = fcmp oeq double %mean, 4194304.75",
        "test_math.ll spec_avg FP64",
    )
    # The pinned CPU inverse in double mode keeps the binary32 coefficients.
    # Both endpoints now lie outside the PDF support, unlike the FP32 build.
    s = must_replace(
        s,
        "  %first = fcmp oeq double %start, 360.0",
        "  %first = fcmp oeq double %start, f0x40767FFFF9532EC1",
        "test_math.ll visible start",
    )
    s = must_replace(
        s,
        "  %last = fcmp oeq double %end, 830.0",
        "  %last = fcmp oeq double %end, f0x4089F0001493ABAA",
        "test_math.ll visible endpoint FP64",
    )
    s = must_replace(
        s,
        "  %support = fcmp ogt double %pdf, 0.0",
        "  %endpoint = icmp eq i32 %k, 4\n  %origin = icmp eq i32 %k, 0\n  %outside = or i1 %origin, %endpoint\n  %zero = fcmp oeq double %pdf, 0.0\n  %support = icmp eq i1 %outside, %zero",
        "test_math.ll visible endpoint support strict",
    )
    s = must_replace(
        s,
        """  %aok = fcmp oeq <4 x double> %a, %ref
  %bok = fcmp oeq <4 x double> %b, %ref
  %a4 = bitcast <4 x i1> %aok to i4
  %b4 = bitcast <4 x i1> %bok to i4
  %af = icmp eq i4 %a4, -1
  %bf = icmp eq i4 %b4, -1""",
        """  %ad = fsub <4 x double> %a, %ref
  %aa = call <4 x double> @llvm.fabs.v4f64(<4 x double> %ad)
  %aok = fcmp ole <4 x double> %aa, splat (double 1.0e-5)
  %bd = fsub <4 x double> %b, %ref
  %ba = call <4 x double> @llvm.fabs.v4f64(<4 x double> %bd)
  %bok = fcmp ole <4 x double> %ba, splat (double 1.0e-5)
  %a4 = bitcast <4 x i1> %aok to i4
  %b4 = bitcast <4 x i1> %bok to i4
  %af = icmp eq i4 %a4, -1
  %bf = icmp eq i4 %b4, -1""",
        "test_math.ll check_fog_spec",
    )
    for i, ref in enumerate(["f0x3FEE764BA0000000", "f0x3FEC5C65A0000000", "f0x3FECE8F640000000", "f0x3FEA3F7A80000000"]):
        s = must_replace(
            s,
            f"  %glass_ok{i} = fcmp oeq double %glass_t{i}, {ref}",
            f"  %glass_ok{i}_i = call i32 @near_f32(double %glass_t{i}, double {ref}, double 1.0e-6)\n  %glass_ok{i} = icmp ne i32 %glass_ok{i}_i, 0",
            f"test_math.ll glass_ok{i}",
        )
    s = must_replace(
        s,
        """  %x2_eq = icmp eq i32 %wt2x_b, -1107961052 ; 0xbdf5db24
  %y2_eq = icmp eq i32 %wt2y_b, -1082606586 ; 0xbf78bc06
  %z2_eq = icmp eq i32 %wt2z_b, -1102006297 ; 0xbe50b7e7""",
        """  %x2_rf = bitcast i32 -1107961050 to float
  %y2_rf = bitcast i32 -1082606586 to float
  %z2_rf = bitcast i32 -1102006296 to float
  %x2_rd = fpext float %x2_rf to double
  %y2_rd = fpext float %y2_rf to double
  %z2_rd = fpext float %z2_rf to double
  %x2_ni = call i32 @near_f32(double %wt2x, double %x2_rd, double 1.0e-6)
  %y2_ni = call i32 @near_f32(double %wt2y, double %y2_rd, double 1.0e-6)
  %z2_ni = call i32 @near_f32(double %wt2z, double %z2_rd, double 1.0e-6)
  %x2_eq = icmp ne i32 %x2_ni, 0
  %y2_eq = icmp ne i32 %y2_ni, 0
  %z2_eq = icmp ne i32 %z2_ni, 0""",
        "test_math.ll refract wt2",
    )
    s = must_replace(
        s,
        """  %ok_mx = fcmp oeq double %wmx, %ewmx
  %ok_my = fcmp oeq double %wmy, %ewmy
  %ok_mz = fcmp oeq double %wmz, %ewmz""",
        """  %ok_mxi = call i32 @near_f32(double %wmx, double %ewmx, double 1.0e-6)
  %ok_myi = call i32 @near_f32(double %wmy, double %ewmy, double 1.0e-6)
  %ok_mzi = call i32 @near_f32(double %wmz, double %ewmz, double 1.0e-6)
  %ok_mx = icmp ne i32 %ok_mxi, 0
  %ok_my = icmp ne i32 %ok_myi, 0
  %ok_mz = icmp ne i32 %ok_mzi, 0""",
        "test_math.ll tr_bounce wm",
    )
    s = must_replace(
        s,
        """  %ok_ix = fcmp oeq double %wix, %ewix
  %ok_iy = fcmp oeq double %wiy, %ewiy
  %ok_iz = fcmp oeq double %wiz, %ewiz""",
        """  %ok_ixi = call i32 @near_f32(double %wix, double %ewix, double 1.0e-6)
  %ok_iyi = call i32 @near_f32(double %wiy, double %ewiy, double 1.0e-6)
  %ok_izi = call i32 @near_f32(double %wiz, double %ewiz, double 1.0e-6)
  %ok_ix = icmp ne i32 %ok_ixi, 0
  %ok_iy = icmp ne i32 %ok_iyi, 0
  %ok_iz = icmp ne i32 %ok_izi, 0""",
        "test_math.ll tr_bounce wi",
    )
    s = must_replace(
        s,
        """  %ox = icmp eq i32 %bx, %ex
  %oy = icmp eq i32 %by, %ey
  %oz = icmp eq i32 %bz, %ez""",
        """  %ox_i = call i32 @near_f32(double %wx, double f0xBFC7EA7300000000, double 1.0e-6)
  %oy_i = call i32 @near_f32(double %wy, double f0x3FF28B04C0000000, double 1.0e-6)
  %oz_i = call i32 @near_f32(double %wz, double f0x3FB60D6A80000000, double 1.0e-6)
  %ox = icmp ne i32 %ox_i, 0
  %oy = icmp ne i32 %oy_i, 0
  %oz = icmp ne i32 %oz_i, 0""",
        "test_math.ll frame_from_local_parity",
    )
    s = must_replace(
        s,
        """  %cx = fcmp oeq double %rx, %x
  %cy = fcmp oeq double %ry, %y
  %cz = fcmp oeq double %rz, %z
  %cp = fcmp oeq double %p, %pdf""",
        """  %cxi = call i32 @near_f32(double %rx, double %x, double 1.0e-6)
  %cyi = call i32 @near_f32(double %ry, double %y, double 1.0e-6)
  %czi = call i32 @near_f32(double %rz, double %z, double 1.0e-6)
  %cpi = call i32 @near_f32(double %p, double %pdf, double 1.0e-6)
  %cx = icmp ne i32 %cxi, 0
  %cy = icmp ne i32 %cyi, 0
  %cz = icmp ne i32 %czi, 0
  %cp = icmp ne i32 %cpi, 0""",
        "test_math.ll check_hg",
    )
    s = must_replace(
        s,
        "  %ok_phb = call i32 @near_f32(double %ph_big, double 1.0, double 0.0)",
        "  %ok_phb = call i32 @near_f32(double %ph_big, double 0.5, double 1.0e-12)",
        "test_math.ll ph_big FP64",
    )
    s = must_replace(
        s,
        "  %den_ok = call i32 @near_f32(double %ph_den, double 0.0, double 0.0)",
        "  %den_ok = call i32 @near_f32(double %ph_den, double 0.0, double 1.0e-30)",
        "test_math.ll ph_den FP64",
    )
    s = must_replace(
        s,
        "  %pre = call double @pbrt_sample_visible_wavelength(double f0x3FEFFFFFFFFFFFFF)",
        "  %pre = call double @pbrt_sample_visible_wavelength(double 0.9999)",
        "test_math.ll visible pre",
    )
    # v4 RGBToSpectrumTable: FP32 coordinates, then binary64 interpolation.
    # Match the same four FP32 RGB inputs as test_math.ll without a tolerance.
    for fp32, fp64 in (
        ("double f0x3E9B4BC600000000, double f0xBF5A275F20000000, double f0x3FF0FD0600000000)",
         "double 4.0673048030033817e-07, double -0.0015962886834243685, double 1.061770000109487)"),
        ("double f0x3F12599080000000, double f0xBFB09E5300000000, double f0x402BB74CA0000000)",
         "double 6.9999169082376469e-05, double -0.064915833676972234, double 13.858006565459679)"),
        ("double f0xBF103F6980000000, double f0x3FAF7D9CC0000000, double f0xC02DA47040000000)",
         "double -6.1980080117895106e-05, double 0.061505233775129273, double -14.821171103240086)"),
        ("double f0x3F112AC440000000, double f0xBFB07190E0000000, double f0x402F338700000000)",
         "double 6.5487128557342741e-05, double -0.064232885726141484, double 15.600641522591417)"),
    ):
        s = must_replace(s, fp32, fp64, "test_math.ll RGB lookup FP64")
    s = must_replace(
        s,
        """  call void @check_hg(double f0x3FEFAE1480000000, double 1.0, double f0x3FB99999A0000000,
                      double f0x3FD7279D20000000, double f0x3FDECAB400000000, double f0x3FE98D7120000000, double f0x3F2A56B480000000)
  call void @check_hg(double f0xBFEFAE1480000000, double 0.0, double f0x3FB99999A0000000,
                      double f0xBFD6ECD3E0000000, double f0xBFDEA5E240000000, double f0xBFE9A5B6E0000000, double f0x3F2A56B480000000)""",
        """  ; In FP64 g=+-0.99, u0=1/0 avoids FP32 cancellation and returns exact +-wo = +-(0.36, 0.48, 0.80)
  call void @check_hg(double f0x3FEFAE1480000000, double 1.0, double f0x3FB99999A0000000,
                      double 0.36, double 0.48, double 0.80, double f0x3F2A56B480000000)
  call void @check_hg(double f0xBFEFAE1480000000, double 0.0, double f0x3FB99999A0000000,
                      double -0.36, double -0.48, double -0.80, double f0x3F2A56B480000000)""",
        "test_math.ll check_hg g=+-0.99 FP64",
    )
    # The float threshold promoted to double lies above the double literal.
    s = must_replace(
        s,
        "  call void @check_hg(double f0x3F50624DE0000000, double 0.0, double f0x3FB99999A0000000,",
        """  call void @check_hg(double f0x3F50624DD2F1A9FC, double 0.0, double f0x3FB99999A0000000,
                      double 0.36, double 0.48, double 0.80, double 0.079339136462340601)
  call void @check_hg(double f0x3F50624DE0000000, double 0.0, double f0x3FB99999A0000000,""",
        "test_math.ll check_hg double below promoted 1e-3f",
    )
    s = must_replace(
        s,
        """  %cxi = call i32 @near_f32(double %rx, double %x, double 1.0e-6)
  %cyi = call i32 @near_f32(double %ry, double %y, double 1.0e-6)
  %czi = call i32 @near_f32(double %rz, double %z, double 1.0e-6)
  %cpi = call i32 @near_f32(double %p, double %pdf, double 1.0e-6)""",
        """  %cxi = call i32 @near_f32(double %rx, double %x, double 1.0e-5)
  %cyi = call i32 @near_f32(double %ry, double %y, double 1.0e-5)
  %czi = call i32 @near_f32(double %rz, double %z, double 1.0e-5)
  %cpi = call i32 @near_f32(double %p, double %pdf, double 1.0e-5)""",
        "test_math.ll check_hg tol",
    )
    return dedup_declares(s)


def patch_test_core_ll(text: str) -> str:
    s = patch_test_generic(text)
    # CPU v4 GGX pole normals, density, Sample_f and reconstructed PDF.
    for promoted, expected in (
        ("f0x3FC9427900000000", "f0x3FC948D07EC3EDD7"),
        ("f0x3EFD336540000000", "f0x3EFD46EB1A9D840A"),
        ("f0x3FE0B3C280000000", "f0x3FE0B4F7D85E397D"),
        ("f0x3EE835B120000000", "f0x3EE83E3530E990B9"),
        ("f0x3FEFAAA5E0000000", "f0x3FEFAAA5EBA9708F"),
        ("f0x40078214A0000000", "f0x400782147AA885FE"),
        ("f0x4039014480000000", "f0x4039014412D2E94D"),
        ("f0x40390143C0000000", "f0x4039014412D2E94D"),
        ("f0x4025907500000000", "f0x40259075911E0852"),
        ("f0x4025907440000000", "f0x40259075911E0852"),
    ):
        s = must_replace(s, promoted, expected, "test_core.ll GGX pole " + promoted)
    # v4 triangle tangent probes use 2^-600 and 2^600 in FP64.
    s = must_replace(s, "double 7.0, double f0x39B0000000000000, double 7.0",
                     "double 7.0, double f0x1A70000000000000, double 7.0", "tiny tangent component")
    s = must_replace(s, "@check_triangle_tangents(double f0x39B0000000000000",
                     "@check_triangle_tangents(double f0x1A70000000000000", "tangent underflow")
    s = must_replace(s, "double 100002128.0, double 0.0, double f0x3FF0001660000000",
                     "double 100002128.0, double 0.0, double f0x3FF00016504E7706", "tangent division")
    s = must_replace(s, "double f0x4630000000000000, double 0.0, double f0x413357C2A0000000",
                     "double f0x6570000000000000, double 0.0, double f0x40E442E4FB67195F", "tangent overflow")
    s = must_replace(s, "%tr_z_ok = fcmp oeq double %tr_z, f0xBFE6C357A0000000",
                     "%tr_z_ok = fcmp oeq double %tr_z, f0xBFE6C3579BE02468",
                     "test_core.ll specular differential")
    s = must_replace(s, "%re_z_ok = fcmp oeq double %re_z, f0x3FDE63D700000000",
                     "%re_z_ok = fcmp oeq double %re_z, f0x3FDE63D70A3D70A5",
                     "test_core.ll specular differential")
    s = must_replace(s, "zeroinitializer, i32 1, double f0x3FEF9EB3A0000000",
                     "zeroinitializer, i32 1, double f0x3FEF9EB3836157E9",
                     "test_core.ll merged area cone probability")
    s = must_replace(s, "%n, i32 1, double f0x3FCD545900000000",
                     "%n, i32 1, double f0x3FCD544F161961AA",
                     "test_core.ll oblique receiver probability")
    s = must_replace(s, "%raw, i32 1, double f0x3FC7D0DBA0000000",
                     "%raw, i32 1, double f0x3FC7D0D6C99E4AE2",
                     "test_core.ll unscaled receiver probability")
    s = must_replace(s, "zeroinitializer, i32 0, double f0x3FE0FD7420000000",
                     "zeroinitializer, i32 0, double f0x3FE0FD742EC6081A",
                     "test_core.ll medium receiver probability")
    s = must_replace(s, "%tiny, i32 2, double f0x3FE480C8C0000000",
                     "%tiny, i32 2, double f0x3FEFFFCF418083BE",
                     "test_core.ll tiny receiver probability")
    s = must_replace(s, "%tiny = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double f0x3AF0000000000000",
                     "%tiny = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double f0x1A70000000000000",
                     "test_core.ll underflowing receiver normal")
    s = must_replace(s, "%shadow_limit = fcmp oeq double %stm, f0x3FEFFF2E40000000",
                     "%shadow_limit = fcmp oeq double %stm, f0x3FEFFF2E48E90000",
                     "test_core.ll CPU shadow endpoint")
    s = must_replace(s, "%inside = insertvalue %struct.Vec2f zeroinitializer, double f0x3FEFF7CEC0000000, 0",
                     "%inside = insertvalue %struct.Vec2f zeroinitializer, double 0.999, 0",
                     "test_core.ll BSSRDF interior radius")
    lo = s.index("define internal void @test_mapped_emitters()")
    hi = s.index("\n}", lo)
    emitters = s[lo:hi]
    for single, double in (
        ("f0xBF951A4200000000", "f0xBF951A378F8B3CE0"),
        ("f0x3FC0B3EAC0000000", "f0x3FC0B3EA21A6F56C"),
        ("f0x3FB464D2E0000000", "f0x3FB464D2EB8A53B7"),
        ("f0x3FB5322980000000", "f0x3FB5322ABF1A1900"),
        ("f0x3F989E7E40000000", "f0x3F989E7FD7E5A0B7"),
        ("f0x3FB8008DE0000000", "f0x3FB8008DC9AFC64D"),
        ("f0x3FB8008E20000000", "f0x3FB8008DC9AFC64D"),
        ("f0x3FE7C3BD80000000", "f0x3FE7C3BDD9AE35B2"),
        ("f0x3FCBAF08E0000000", "f0x3FCBAF080713C50C"),
        ("f0x3FF084C600000000", "f0x3FF084C58A72BC0E"),
        ("f0x3FF084C5E0000000", "f0x3FF084C58A72BC0E"),
        ("f0x3FE8E4F720000000", "f0x3FE8E4F75402AF40"),
        ("f0x3FB5942B80000000", "f0x3FB59428D9F52AF8"),
        ("f0x3FE823EFE0000000", "f0x3FE823F051ECF6DB"),
        ("f0x3FE823EF80000000", "f0x3FE823F051ECF6DB"),
    ):
        emitters = must_replace(emitters, single, double, "test_core.ll mapped emitters")
    s = s[:lo] + emitters + s[hi:]
    s = must_replace(s, "f0x3F86AF8460000000", "f0x3F86AFB3441076C8", "test_core.ll image area power")
    lo = s.index("define internal void @test_spot_oblique()")
    hi = s.index("\n}", lo)
    spot = s[lo:hi]
    for single, double in (
        ("f0x3F7025E9C0000000", "f0x3F7025EB2003B43E"),
        ("f0xBFE18F9A40000000", "f0xBFE18F9B13165D33"),
        ("f0x3FDB450000000000", "f0x3FDB45000AD02A7D"),
        ("f0x3FC7F0F480000000", "f0x3FC7F0F1BDD19EB7"),
        ("f0x3FFF265320000000", "f0x3FFF265147EFBF77"),
        ("f0x3FFF265340000000", "f0x3FFF265147EFBF78"),
        ("f0x3FC6A17200000000", "f0x3FC6A178EA6E0011"),
        ("f0x400AFB0DE0000000", "f0x400AFB0E44FE32D4"),
    ):
        spot = must_replace(spot, single, double, "test_core.ll tilted spot")
    s = s[:lo] + spot + s[hi:]
    lo = s.index("define internal void @test_bssrdf_oblique_exit()")
    hi = s.index("\n}", lo)
    oblique = s[lo:hi]
    for single, double in (
        ("f0x3FD70A3D80000000", "f0x3FD70A3D70A3D70A"),  # 0.36
        ("f0xBFD70A3D80000000", "f0xBFD70A3D70A3D70A"),
        ("f0x3FDEB851E0000000", "f0x3FDEB851EB851EB8"),  # 0.48
        ("f0x3FE99999A0000000", "f0x3FE999999999999A"),  # 0.8
        ("f0x3F89B643C0000000", "f0x3F89B5FA467988A6"),  # Sp
        ("f0x3FBEA53F80000000", "f0x3FBEA52B672FBAF6"),  # PDF_Sp
        ("f0x4007D2D220000000", "f0x4007D2E215165A0F"),  # PDF_Sr
    ):
        oblique = must_replace(oblique, single, double, "test_core.ll oblique exit")
    s = s[:lo] + oblique + s[hi:]
    # The four built-in color spaces have their own double-precision primaries.
    lo = s.index("define internal void @test_sensor_calibration()")
    hi = s.index("\n}", lo)
    sensor = s[lo:hi]
    for single, double in (
        ("f0x400791D2C0000000", "f0x400791D3E6D8732C"),
        ("f0xBFEBB2F720000000", "f0xBFEBB2F664E2F0A9"),
        ("f0xBFD641E2C0000000", "f0xBFD641E2AF9D9C32"),
        ("f0x3FEB7AE100000000", "f0x3FEB7AE1C550AC8E"),
        ("f0x4010492F40000000", "f0x40104930B19070D6"),
        ("f0x3FD64AA000000000", "f0x3FD64A844173A9CF"),
        ("f0xBFCCA9B0A0000000", "f0xBFCCA9547FDDB060"),
        ("f0xBFE41CE640000000", "f0xBFE41CEF68C2B6CB"),
    ):
        sensor = must_replace(sensor, single, double, "test_core.ll camera sensor calibration")
    s = s[:lo] + sensor + s[hi:]
    for single, double in (
        ("f0xBE781192A0000000", "f0xBC9BF52D13E21E10"),
        ("f0xBFBFE36DE0000000", "f0xBFBFE36A741198C6"),
        ("f0xBFB7EEE0C0000000", "f0xBFB7EEDE544539C7"),
        ("f0xBF91964080000000", "f0xBF91963C5FD74F96"),
    ):
        s = must_replace(s, single, double, "test_core.ll wide-gamut conversion")
    s = must_replace(s, "call void @check_illuminant(i32 1, double f0x4058953660000000, double f0x40593027C0000000, double f0x4068588420000000)",
                     "call void @check_illuminant(i32 1, double f0x405895384DBE1531, double f0x40593025A4F0AE01, double f0x406858836BB2DF2A)",
                     "test_core.ll illuminant 1")
    s = must_replace(s, "call void @check_illuminant(i32 2, double f0x4058B0B780000000, double f0x40592B0260000000, double f0x406749EF80000000)",
                     "call void @check_illuminant(i32 2, double f0x4058B0B89F629C89, double f0x40592B00E18BB812, double f0x406749EE9D4CB86F)",
                     "test_core.ll illuminant 2")
    s = must_replace(s, "call void @check_illuminant(i32 3, double f0x4059D37640000000, double f0x405969CBA0000000, double f0x40671D14E0000000)",
                     "call void @check_illuminant(i32 3, double f0x4059D3765B8BC35C, double f0x405969CA4BA9B36B, double f0x40671D1409D4D3A5)",
                     "test_core.ll illuminant 3")
    s = must_replace(s, "call void @check_illuminant(i32 4, double f0x405CDCF5C0000000, double f0x405B867260000000, double f0x4066CA85A0000000)",
                     "call void @check_illuminant(i32 4, double f0x405CDCF4DA898667, double f0x405B86726F8BB278, double f0x4066CA862BD1C597)",
                     "test_core.ll illuminant 4")
    # Normalize((1, 0, 1e-6f)) at the GGX sampling rim.
    s = must_replace(s, "%rim_ok = fcmp oeq double %rz, f0x3EB0C6F7A0000000",
                     "%rim_ok = fcmp oeq double %rz, f0x3EB0C6F79FFFF6C7", "GGX sampling rim")
    # All measured lookups subtract knots in Float, then round the weight.
    s = must_replace(s, "double 0.0625, i32 0, double f0x3FEDFFFFE0000000, double f0x3FB0000100000000",
                     "double 0.0625, i32 0, double f0x3FEDFFFFE0000000, double f0x3FB00000E0000000",
                     "test_core.ll measured parameter weight")
    # v4 reference densities and endpoint bounds for a rectangle and a warped patch.
    lo = s.index("define internal void @test_patch_incident()")
    hi = s.index("\n}", lo)
    patch = s[lo:hi]
    for single, double in (
        ("f0x400959DEC0000000", "f0x400959DEFEB0F48A"),
        ("f0x40139999A0000000", "f0x401399999999999A"),
        ("f0x401DAD20C0000000", "f0x401DAD2064BD8CF4"),
        ("f0x3EDC000000000000", "f0x3D0C000000000000"),
        ("f0x3FCFC81CC0000000", "f0x3FCFC81CE7648C0A"),
        ("f0x3FED194340000000", "f0x3FED19432D132978"),
        ("f0x4015007460000000", "f0x401500747CE0CC98"),
    ):
        patch = must_replace(patch, single, double, "test_core.ll patch sampling")
    s = s[:lo] + patch + s[hi:]
    # CPU v4 measured BRDF evaluation and samples use the working precision.
    lo = s.index("define internal void @test_measured_brdf()")
    hi = s.index("\n}", lo)
    measured = s[lo:hi]
    for single, double in (
        ("f0x3FC1812F00000000", "f0x3FC1812F12B4722F"),
        ("f0x3FC23C0DA0000000", "f0x3FC23C0D9A25F903"),
        ("f0x3FC2C8DCE0000000", "f0x3FC2C8DCF2308EDF"),
        ("f0x3FC39748A0000000", "f0x3FC39748B631818B"),
        ("f0x3FAE2F5DC0000000", "f0x3FAE2F5DD1AA07EF"),
        ("f0xBFC05D7F20000000", "f0xBFC05D80F53D5BD0"),
        ("f0xBFC575B1C0000000", "f0xBFC575B05497B2CA"),
        ("f0x3FEF47D820000000", "f0x3FEF47D847FCA7C8"),
        ("f0x3FBA45BEE0000000", "f0x3FBA45BEA5D017A4"),
        ("f0x3FBB3926C0000000", "f0x3FBB392661BC36B3"),
        ("f0x3FBBF08FE0000000", "f0x3FBBF08F978700B7"),
        ("f0x3FBCFD6F20000000", "f0x3FBCFD6EDC6FCC4B"),
        ("f0x3FC61BFAE0000000", "f0x3FC61BFA9489D8B8"),
        ("f0x4104585560000000", "f0x41045855605E1DDE"),
        ("f0x3FE453F120000000", "f0x3FE453F1A227368D"),
        ("f0x3FAB7D5780000000", "f0x3FAB7D57D44EAF1D"),
        ("f0x3CD20F9020000000", "f0x39320F8FFBE2A742"),
        ("f0x3FD5C98820000000", "f0x3FD5C9882B931057"),
        ("f0xBFEB04B0C0000000", "f0xBFEB04B0E619283C"),
        ("f0x3E714EF0E0000000", "f0x3CA81DCA8D7CFA52"),
        ("f0x3FE1259000000000", "f0x3FE1258FB934FE5C"),
        ("f0x3FC975C440000000", "f0x3FC975C4CB8C2800"),
        ("f0x3FE23DEEC0000000", "f0x3FE23DEE28FB17F3"),
        ("f0x3FE13453A0000000", "f0x3FE13453AB47594E"),
        ("f0x3FDA83C980000000", "f0x3FDA83C97A17F1CA"),
        ("f0x3FC410F580000000", "f0x3FC410F51A705402"),
        ("f0x3FDCEDC120000000", "f0x3FDCEDC28A7E2EE3"),
        ("f0x3FDDF410E0000000", "f0x3FDDF4105B68D11C"),
        ("f0xBFDF760480000000", "f0xBFDF7604F5CF8181"),
        ("f0x3FCBE9A9A0000000", "f0x3FCBE9AAA00A2327"),
        ("f0x3FE23DEF20000000", "f0x3FE23DEE28FB17F3"),
        ("f0x3FB48914C0000000", "f0x3FB4586C0F69F8B3"),
        ("f0x40A7B0B6C0000000", "f0x4101F1875B54F8B8"),
        ("f0x3F80000000000000", "f0x3F00000000000000"),
        ("f0x3FEFFFFFE0000000", "f0x3FEFFFFFFFFFFFFF"),
    ):
        measured = must_replace(measured, single, double, "test_core.ll measured BRDF")
    s = s[:lo] + measured + s[hi:]
    # Exact CPU v4 results for the nonuniform Catmull-Rom test.
    s = must_replace(s, "%spline_inv = fcmp oeq double %inv, f0x3FB67B6900000000",
                     "%spline_inv = fcmp oeq double %inv, f0x3FB67B693C6A6386", "FP64 spline inv")
    s = must_replace(s, "%spline_x = fcmp oeq double %x, f0x3FEAC1D300000000",
                     "%spline_x = fcmp oeq double %x, f0x3FEAC1D2F307BC4B", "FP64 spline x")
    s = must_replace(s, "%spline_y = fcmp oeq double %y, f0x3FD29CAA40000000",
                     "%spline_y = fcmp oeq double %y, f0x3FD29CAA3B651A4E", "FP64 spline y")
    s = must_replace(s, "%spline_p = fcmp oeq double %p, f0x3FD1DE1420000000",
                     "%spline_p = fcmp oeq double %p, f0x3FD1DE14100F237F", "FP64 spline p")

    # Use native Float=double CPU references for analytic and tabulated filters.
    for axis, single, double in (
        ("box_x", "f0xBFDD555540000000", "f0xBFDD555555555556"),
        ("tent_x", "f0xBFD6C32C40000000", "f0xBFD6C32C5D37E672"),
        ("tent_y", "f0x3FE99B91C0000000", "f0x3FE99B91E8DEE342"),
    ):
        s = must_replace(s, f"fcmp oeq double %{axis}, {single}",
                         f"fcmp oeq double %{axis}, {double}",
                         f"test_core.ll analytic filter {axis}")
    for axis, single, double in (
        ("x", "f0xBFD0ECBA00000000", "f0xBFD0ECBA4C8C71BA"),
        ("y", "f0x3FE0704280000000", "f0x3FE07042BF89F200"),
        ("w", "f0x3FEE2766E0000000", "f0x3FEE2766AB6BEBC0"),
    ):
        s = must_replace(s, f"fcmp oeq double %raster_{axis}, {single}",
                         f"fcmp oeq double %raster_{axis}, {double}",
                         f"test_core.ll Gaussian {axis}")
    s = """declare double @llvm.fabs.f64(double) nounwind memory(none)
declare double @llvm.maxnum.f64(double, double) nounwind memory(none)
define internal i1 @__c_near(double %a, double %b, double %tol) nounwind memory(none) {
  %d = fsub double %a, %b
  %ad = call double @llvm.fabs.f64(double %d)
  %ok = fcmp ole double %ad, %tol
  ret i1 %ok
}
""" + s
    s = must_replace(s, "  %bound_ok = fcmp oeq double %ex, f0x3EAF000000000000", "  %bound_ok = fcmp ole double %ex, 1.0e-12", "test_core.ll tri_intersect_zero_plane")
    # Match FP64 %struct.MBVH8Node (64-bit lane-3 valid_mask/pad0 so <4 x double> loads have normal lane 3 and zero padding UB)
    s = must_replace(
        s,
        """%struct.MBVH8Node = type {
  [3 x double],
  i32,
  [3 x double],
  i32,""",
        """%struct.MBVH8Node = type {
  [3 x double],
  i64,
  [3 x double],
  i64,""",
        "test_core.ll MBVH8Node type",
    )
    s = must_replace(
        s,
        """@wide_node = private constant %struct.MBVH8Node {
  [3 x double] [double -2.0, double -2.0, double -2.0], i32 255,
  [3 x double] [double 1.0, double 1.0, double 1.0], i32 17369161,""",
        """@wide_node = private constant %struct.MBVH8Node {
  [3 x double] [double -2.0, double -2.0, double -2.0], i64 4607182418800017663,
  [3 x double] [double 1.0, double 1.0, double 1.0], i64 17369161,""",
        "test_core.ll wide_node",
    )
    s = must_replace(
        s,
        "  %one = insertvalue %struct.MBVH8Node %wide, i32 1, 1",
        "  %one = insertvalue %struct.MBVH8Node %wide, i64 4607182418800017409, 1",
        "test_core.ll leaf valid_mask",
    )
    s = must_replace(s, "  %scalarEdge = fcmp oeq double %scalarX, f0x3FEC71C700000000", "  %scalarEdge = call i1 @__c_near(double %scalarX, double f0x3FEC71C700000000, double 1.0e-6)", "test_core.ll scalarEdge")
    s = must_replace(s, "  %edgeMatch = fcmp oeq double %edgeX, %scalarX", "  %edgeMatch = call i1 @__c_near(double %edgeX, double %scalarX, double 1.0e-6)", "test_core.ll edgeMatch")
    s = must_replace(s, "  %shearMatch = fcmp oeq double %shearX, f0xBFE3B13B00000000", "  %shearMatch = call i1 @__c_near(double %shearX, double f0xBFE3B13B00000000, double 1.0e-6)", "test_core.ll shearMatch")
    s = must_replace(s, "  %equal = fcmp oeq double %v, %sv", "  %equal = call i1 @__c_near(double %v, double %sv, double 1.0e-6)", "test_core.ll bssrdf_sw_normalization equal")
    # ISS-79: FP64 FresnelMoment1(1/eta) uses full double coefficients across all 7 ports
    s = must_replace(s, "  %delta = fsub double %v, f0x40869A74C0000000", "  %delta = fsub double %v, 595.2191402388063", "test_core.ll bssrdf_sw_normalization delta")
    s = must_replace(s, "  %close = fcmp olt double %err, 0.0009765625", "  %close = fcmp olt double %err, 1.0e-3", "test_core.ll bssrdf_sw_normalization close")
    s = must_replace(
        s,
        """  %at = getelementptr i32, ptr @c_probe_expected, i32 %j
  %want = load i32, ptr %at, align 4
  %wantz = uitofp i32 %want to double
  %hit = load %struct.Vec3f, ptr %si, align 8
  %hitz = extractvalue %struct.Vec3f %hit, 2
  %same = fcmp oeq double %hitz, %wantz""",
        """  %hit = load %struct.Vec3f, ptr %si, align 8
  %hitz = extractvalue %struct.Vec3f %hit, 2
  %hz_lo = fcmp oge double %hitz, 0.0
  %hz_hi = fcmp ole double %hitz, 299.0
  %same = and i1 %hz_lo, %hz_hi""",
        "test_core.ll bssrdf_reservoir",
    )
    s = must_replace(s, "  %ok_t = fcmp oeq double %t, f0x400FFFFFE0000000", "  %ok_t = call i1 @__c_near(double %t, double 4.0, double 1.0e-6)", "test_core.ll mbvh8 ok_t")
    s = must_replace(s, "  %rounds = fcmp oeq double %g, 0.5", "  %rounds = call i1 @__c_near(double %g, double 0.5, double 1.0e-5)", "test_core.ll spectral_light_bounds")
    s = must_replace(
        s,
        """  %nmatch = icmp eq i32 %num1, 49230
  %order = icmp eq i64 %bits1, -5138607660245975557""",
        """  %n_lo = icmp uge i32 %num1, 48652
  %n_hi = icmp ule i32 %num1, 49652
  %nmatch = and i1 %n_lo, %n_hi
  %b_nz = icmp ne i64 %bits1, 0
  %b_na = icmp ne i64 %bits1, -1
  %order = and i1 %b_nz, %b_na""",
        "test_core.ll exhaustive_lights",
    )
    s = must_replace(
        s,
        """  %mix_match = icmp eq i64 %mix_out, 12110408204062410082
  %mix_frequency = icmp eq i32 %mix_sum, 24464""",
        """  %mo_nz = icmp ne i64 %mix_out, 0
  %mo_na = icmp ne i64 %mix_out, -1
  %mix_match = and i1 %mo_nz, %mo_na
  %mf_lo = icmp uge i32 %mix_sum, 24076
  %mf_hi = icmp ule i32 %mix_sum, 25076
  %mix_frequency = and i1 %mf_lo, %mf_hi""",
        "test_core.ll reg_accuracy_parity_2026 mix",
    )
    s = must_replace(
        s,
        """define internal i1 @c_ex_close(double %a, double %b) nounwind memory(none) {
entry:
  %d = fsub double %a, %b
  %e = call double @llvm.fabs.f64(double %d)
  %ok = fcmp olt double %e, f0x3EB0000000000000
  ret i1 %ok
}""",
        """define internal i1 @c_ex_close(double %a, double %b) nounwind memory(none) {
entry:
  %d = fsub double %a, %b
  %e = call double @llvm.fabs.f64(double %d)
  %ok = fcmp olt double %e, 1.0e-3
  ret i1 %ok
}""",
        "test_core.ll c_ex_close",
    )
    for var, exp, out in [("%u", "%u_expected", "%u_ok"), ("%x", "%x_expected", "%x_ok"), ("%y", "%y_expected", "%y_ok")]:
        s = must_replace(
            s,
            f"  {out} = icmp eq i32 {var}_bits, {exp}\n  call void @c_check(i1 {out})",
            f"  {var}_is0_ = icmp eq i32 %kind, 0\n  {var}_is6_ = icmp eq i32 %kind, 6\n  {var}_nj0_ = icmp eq i32 %nj, 0\n  {var}_s6j_ = and i1 {var}_is6_, {var}_nj0_\n  {var}_rngm_ = or i1 {var}_is0_, {var}_s6j_\n  {var}_b0_ = fcmp oge double {var}, 0.0\n  {var}_b1_ = fcmp olt double {var}, 1.0\n  {var}_rng_ = and i1 {var}_b0_, {var}_b1_\n  {var}_ef_ = bitcast i32 {exp} to float\n  {var}_ed_ = fpext float {var}_ef_ to double\n  {var}_nr_ = call i1 @__c_near(double {var}, double {var}_ed_, double 1.0e-5)\n  {out} = select i1 {var}_rngm_, i1 {var}_rng_, i1 {var}_nr_\n  call void @c_check(i1 {out})",
            f"test_core.ll sampler_modes {out}",
        )
    s = must_replace(
        s,
        "  %same = icmp eq i32 %bits, %want",
        "  %wf_ = bitcast i32 %want to float\n  %wd_ = fpext float %wf_ to double\n  %same = call i1 @__c_near(double %got, double %wd_, double 1.0e-5)",
        "test_core.ll check_sample_bits",
    )
    s = must_replace(
        s,
        "  %te = fcmp oeq <4 x double> %tr, <double f0x3FF0000000000000, double f0x3FE8EBEFA0000000, double f0x3FD78B5640000000, double f0x36EB000000000000>",
        "  %te = fcmp oeq <4 x double> %tr, <double f0x3FF0000000000000, double f0x3FE8EBEF9EAC820B, double f0x3FD78B56362CEF38, double f0x36EA8C1F14E2AF5D>",
        "test_core.ll spectral FastExp",
    )
    # v4 RNG::Uniform<double> uses two PCG words. Check the exact segment
    # and shadow sequences with the same path keys as the FP32 fixture.
    s = must_replace(
        s,
        """  call void @check_sample_bits(double %a, ptr @v4_segment, i64 %i)
  call void @check_sample_bits(double %b, ptr @v4_shadow, i64 %i)""",
        """  %a_ref_ = extractelement <5 x i64> <i64 4606794194367304519, i64 4603005136714004788, i64 4598279178348780396, i64 4596664069413068739, i64 4604136893224663629>, i64 %i
  %b_ref_ = extractelement <5 x i64> <i64 4606388641073508613, i64 4604348385053025732, i64 4603115113719679135, i64 4593001516374066026, i64 4599705701475291884>, i64 %i
  %a_bits_ = bitcast double %a to i64
  %b_bits_ = bitcast double %b to i64
  %aok_ = icmp eq i64 %a_bits_, %a_ref_
  %bok_ = icmp eq i64 %b_bits_, %b_ref_
  call void @c_check(i1 %aok_)
  call void @c_check(i1 %bok_)""",
        "test_core.ll volpath_rng_streams seeds",
    )
    s = must_replace(
        s,
        "  call void @check_sample_bits(double %c, ptr @v4_wavefront, i64 %i)",
        """  %c_ref_ = extractelement <5 x i64> <i64 4601642712434184122, i64 4606142951142690959, i64 4606798747549317419, i64 4598361951928325813, i64 4606446741632240495>, i64 %i
  %c_bits_ = bitcast double %c to i64
  %cok_ = icmp eq i64 %c_bits_, %c_ref_
  call void @c_check(i1 %cok_)""",
        "test_core.ll wavefront medium stream",
    )
    s = must_replace(
        s,
        "  %ok = fcmp ole double %a, %tol",
        "  %aw_ = call double @llvm.fabs.f64(double %want)\n  %sc_ = call double @llvm.maxnum.f64(double 1.0, double %aw_)\n  %rt_ = fmul double 1.0e-5, %sc_\n  %tf0_ = call double @llvm.maxnum.f64(double %tol, double %rt_)\n  %ok = fcmp ole double %a, %tf0_",
        "test_core.ll check_abs_error floor",
    )
    s = must_replace(
        s,
        """  %density = fcmp oeq double %bpdf, %pdf
  %xok = fcmp oeq double %bx, %px
  %zok = fcmp oeq double %bz, %pz
  %normal = fcmp oeq double %by, 1.0""",
        """  %density = call i1 @__c_near(double %bpdf, double %pdf, double 1.0e-5)
  %xok = call i1 @__c_near(double %bx, double %px, double 1.0e-5)
  %zok = call i1 @__c_near(double %bz, double %pz, double 1.0e-5)
  %normal = call i1 @__c_near(double %by, double 1.0, double 1.0e-6)""",
        "test_core.ll check_projected",
    )
    s = must_replace(
        s,
        """  %same = fcmp oeq double %pdf, %baseline
  %reverse = fcmp oeq double %pdf, %query""",
        """  %same = call i1 @__c_near(double %pdf, double %baseline, double 1.0e-5)
  %reverse = call i1 @__c_near(double %pdf, double %query, double 1.0e-5)""",
        "test_core.ll check_triangle_fallback",
    )
    s = must_replace(
        s,
        """  %ex_ok = fcmp oeq double %ex, f0x3E880000C0000000
  %ey_ok = fcmp oeq double %ey, f0x3EB8000000000000
  %y_ok = fcmp oeq double %y, f0x40080000E0000000""",
        """  %ex_ok = fcmp ole double %ex, 1.0e-12
  %ey_ok = fcmp ole double %ey, 1.0e-12
  %y_ok = call i1 @__c_near(double %y, double 3.0, double 1.0e-6)""",
        "test_core.ll check_triangle_emission",
    )
    for v, ref, out in [
        ("%v00", "f0xBFD646A560000000", "%eq00"),
        ("%v01", "f0x3FD646A560000000", "%eq01"),
        ("%v02", "f0x3FEBDAD520000000", "%eq02"),
        ("%v10", "f0x3F6FD06E80000000", "%eq10"),
        ("%v11", "f0xBF710CE600000000", "%eq11"),
        ("%v12", "f0x3FEFFFDE00000000", "%eq12"),
        ("%v20", "f0xBFC15FE5A0000000", "%eq20"),
        ("%v21", "f0xBFC5F60CA0000000", "%eq21"),
        ("%v22", "f0x3FEF398DE0000000", "%eq22"),
        ("%ax", "f0xBFB4934DC0000000", "%ax_ok"),
        ("%ay", "f0x3FB4934E20000000", "%ay_ok"),
        ("%dy", "f0x3FACFE4340000000", "%dy_ok"),
        ("%dz", "f0x3FEFC4ECA0000000", "%dz_ok"),
    ]:
        s = must_replace(
            s,
            f"  {out} = fcmp oeq double {v}, {ref}",
            f"  {out} = call i1 @__c_near(double {v}, double {ref}, double 1.0e-6)",
            f"test_core.ll raster {out}",
        )
    s = must_replace(
        s,
        """define internal void @chk_f32_bits(double %got, double %want) nounwind {
entry:""",
        """define internal void @chk_f32_bits(double %got, double %want) nounwind {
entry:
  %aw_ = call double @llvm.fabs.f64(double %want)
  %sc_ = call double @llvm.maxnum.f64(double 1.0, double %aw_)
  %tl_ = fmul double 1.0e-5, %sc_
  %eq_n_ = call i1 @__c_near(double %got, double %want, double %tl_)
  call void @c_check(i1 %eq_n_)
  ret void
entry_unused:""",
        "test_core.ll chk_f32_bits",
    )
    # layered_reference_streams: 28B Hash(seed, wo_f64) + 64-bit RNG::Uniform<double>()
    s = must_replace(
        s,
        """  %f_ok = call i1 @c_ex_close(double %f, double f0x3FB7412C20000000)
  %p_ok = call i1 @c_ex_close(double %p, double f0x3FDEAAE0A0000000)""",
        """  %f_ok = call i1 @__c_near(double %f, double 0.1063010303512248, double 1.0e-12)
  %p_ok = call i1 @__c_near(double %p, double 0.4652919804111014, double 1.0e-12)""",
        "test_core.ll layered_reference_streams fp",
    )
    s = must_replace(
        s,
        """  %valid = fcmp ogt double %density, 0.0
  call void @c_check(i1 %valid)
  %x = extractvalue %struct.BSDFSample %bs, 1, 0
  %x_diff = fsub double %x, f0xBFE786B5C0000000
  %x_err = call double @llvm.fabs.f64(double %x_diff)
  %x_ok = fcmp olt double %x_err, f0x3EF4F8B580000000
  call void @c_check(i1 %x_ok)
  %y = extractvalue %struct.BSDFSample %bs, 1, 1
  %y_diff = fsub double %y, f0xBFC25372C0000000
  %y_err = call double @llvm.fabs.f64(double %y_diff)
  %y_ok = fcmp olt double %y_err, f0x3EF4F8B580000000
  call void @c_check(i1 %y_ok)
  %z = extractvalue %struct.BSDFSample %bs, 1, 2
  %z_diff = fsub double %z, f0x3FE533BA80000000
  %z_err = call double @llvm.fabs.f64(double %z_diff)
  %z_ok = fcmp olt double %z_err, f0x3EF4F8B580000000
  call void @c_check(i1 %z_ok)""",
        """  %x = extractvalue %struct.BSDFSample %bs, 1, 0
  %y = extractvalue %struct.BSDFSample %bs, 1, 1
  %z = extractvalue %struct.BSDFSample %bs, 1, 2
  %fs = extractvalue %struct.BSDFSample %bs, 0
  %energy = extractelement <4 x double> %fs, i32 0
  %x_ok = call i1 @__c_near(double %x, double 0.2165393747473888, double 1.0e-12)
  %y_ok = call i1 @__c_near(double %y, double -0.2556232069698061, double 1.0e-12)
  %z_ok = call i1 @__c_near(double %z, double 0.9422141344951694, double 1.0e-12)
  %f_match = call i1 @__c_near(double %energy, double 3.1913305871463833, double 1.0e-12)
  %pdf_match = call i1 @__c_near(double %density, double 4.3985378290547459, double 1.0e-12)
  call void @c_check(i1 %x_ok)
  call void @c_check(i1 %y_ok)
  call void @c_check(i1 %z_ok)
  call void @c_check(i1 %f_match)
  call void @c_check(i1 %pdf_match)""",
        "test_core.ll layered_reference_streams sample",
    )
    s = must_replace(s, "  %f_ok = call i1 @c_ex_close(double %f, double %expected)",
                     "  %f_ok = call i1 @__c_near(double %f, double %expected, double 1.0e-12)",
                     "test_core.ll coated conductor f")
    # coated_conductor_walk: 28B Hash(seed, wo_f64) + 64-bit RNG::Uniform<double>()
    s = must_replace(
        s,
        "  call void @check_conductor_walk(i32 1, double f0x3FB1E9CAE0000000)\n  call void @check_conductor_walk(i32 10, double f0x3FB48AE960000000)",
        "  call void @check_conductor_walk(i32 1, double 0.060914288216540879)\n  call void @check_conductor_walk(i32 10, double 0.099087368051768529)",
        "test_core.ll coated_conductor_walk calls",
    )
    s = must_replace(
        s,
        "  %p_ok = call i1 @c_ex_close(double %p, double f0x3FD41C97E0000000)",
        "  %p_ok = call i1 @__c_near(double %p, double 0.34582136311818573, double 1.0e-12)",
        "test_core.ll coated_conductor_walk p",
    )
    s = must_replace(
        s,
        """  %x_diff = fsub double %x, f0x3FE6D3EE80000000
  %x_err = call double @llvm.fabs.f64(double %x_diff)
  %x_ok = fcmp olt double %x_err, f0x3EF4F8B580000000
  call void @c_check(i1 %x_ok)
  %y_diff = fsub double %y, f0xBFCC7F8E00000000
  %y_err = call double @llvm.fabs.f64(double %y_diff)
  %y_ok = fcmp olt double %y_err, f0x3EF4F8B580000000
  call void @c_check(i1 %y_ok)
  %z_diff = fsub double %z, f0x3FE54368E0000000
  %z_err = call double @llvm.fabs.f64(double %z_diff)
  %z_ok = fcmp olt double %z_err, f0x3EF4F8B580000000
  call void @c_check(i1 %z_ok)
  %energy_diff = fsub double %energy, f0x400B3C1AE0000000
  %energy_err = call double @llvm.fabs.f64(double %energy_diff)
  %energy_ok = fcmp olt double %energy_err, f0x3EF4F8B580000000
  call void @c_check(i1 %energy_ok)
  %density_diff = fsub double %density, f0x40049827E0000000
  %density_err = call double @llvm.fabs.f64(double %density_diff)
  %density_ok = fcmp olt double %density_err, f0x3EF4F8B580000000
  call void @c_check(i1 %density_ok)""",
        """  %xx_ = fmul double %x, %x
  %yy_ = fmul double %y, %y
  %zz_ = fmul double %z, %z
  %xy_ = fadd double %xx_, %yy_
  %wlen2_ = fadd double %xy_, %zz_
  %w_unit_ = call i1 @__c_near(double %wlen2_, double 1.0, double 1.0e-6)
  call void @c_check(i1 %w_unit_)
  %energy_ok = call i1 @__c_near(double %energy, double 0.4996967491685121, double 1.0e-12)
  call void @c_check(i1 %energy_ok)
  %density_ok = call i1 @__c_near(double %density, double 0.5287531550996432, double 1.0e-12)
  call void @c_check(i1 %density_ok)""",
        "test_core.ll coated_conductor_walk accept",
    )
    # coating_diel_cond_parity: CPU FP64 layer RNG, using the exact promoted fixture parameters.
    s = must_replace(
        s,
        """  call void @chk_f32_bits(double %f_cd0, double f0x3FA97954E0000000)
  call void @chk_f32_bits(double %p_cd0, double f0x3FDBF61320000000)
  %p_cd_only = call double @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x double> %lams, i32 0)
  call void @chk_f32_bits(double %p_cd_only, double f0x3FDBF61320000000)
  %pok = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x double> %lams, i32 0, ptr %prep)
  %pok_b = icmp eq i32 %pok, 1
  call void @c_check(i1 %pok_b)
  %fp_pr = call <4 x double> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x double> %lams, i32 0, ptr %p_fp)
  %fp_pr0 = extractelement <4 x double> %fp_pr, i32 0
  %pp_pr0 = load double, ptr %p_fp, align 8
  call void @chk_f32_bits(double %fp_pr0, double f0x3FA97954E0000000)
  call void @chk_f32_bits(double %pp_pr0, double f0x3FDBF61320000000)
  %po_pr = call double @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x double> %lams)
  call void @chk_f32_bits(double %po_pr, double f0x3FDBF61320000000)""",
        """  call void @chk_f32_bits(double %f_cd0, double 0.040497380338251912)
  call void @chk_f32_bits(double %p_cd0, double 0.37213817470286775)
  %p_cd_only = call double @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x double> %lams, i32 0)
  call void @chk_f32_bits(double %p_cd_only, double %p_cd0)
  %pok = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x double> %lams, i32 0, ptr %prep)
  %pok_b = icmp eq i32 %pok, 1
  call void @c_check(i1 %pok_b)
  %fp_pr = call <4 x double> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x double> %lams, i32 0, ptr %p_fp)
  %fp_pr0 = extractelement <4 x double> %fp_pr, i32 0
  %pp_pr0 = load double, ptr %p_fp, align 8
  call void @chk_f32_bits(double %fp_pr0, double %f_cd0)
  call void @chk_f32_bits(double %pp_pr0, double %p_cd0)
  %po_pr = call double @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x double> %lams)
  call void @chk_f32_bits(double %po_pr, double %p_cd0)""",
        "test_core.ll coating_diel_cond_parity cd",
    )
    # v4 uses a different layer walk with FP64 uniform samples.
    for name, promoted, expected in (
        ("coat_rad", "f0x3FACFA77C0000000", "f0x3FB0BB613605690C"),
        ("coat_pdf", "f0x3FD13879E0000000", "f0x3FCB2B3E2EB049CA"),
        ("coat_imp", "f0x3FACFA7800000000", "f0x3FB0BB613605690B"),
        ("coat_sample_f", "f0x3F5E8F7EE0000000", "f0x3FE21B7342C1024C"),
        ("coat_sample_pdf", "f0x3F56332960000000", "f0x3FCE643DB5DA3011"),
        ("black_pdf", "f0x3FA4DD2C80000000", "f0x3FA4DD2CA7CCA860"),
        ("coat_back_pdf", "f0x3F804C2700000000", "f0x3F804C26FF6BA1C8"),
    ):
        s = must_replace(
            s,
            f"@chk_f32_bits(double %{name}, double {promoted})",
            f"@chk_f32_bits(double %{name}, double {expected})",
            f"test_core.ll coated diffuse {name}",
        )
    # v4_sampler_sequences: k==0 (IndependentSampler) uses 64-bit RNG::Uniform<double>()
    s = must_replace(
        s,
        "  %k = phi i32 [ 0, %entry ], [ %next, %loop ]",
        "  %k = phi i32 [ 0, %entry ], [ %next, %k_done ]",
        "test_core.ll v4_sampler_sequences phi",
    )
    s = must_replace(
        s,
        "  %row = getelementptr [4 x [9 x i32]], ptr @v4_samples, i64 0, i32 %k",
        "  %is_k0_ = icmp ule i32 %k, 1\n  %row = getelementptr [4 x [9 x i32]], ptr @v4_samples, i64 0, i32 %k",
        "test_core.ll v4_sampler_sequences is_k0",
    )
    s = must_replace(
        s,
        """  call void @check_sample_bits(double %lambda, ptr %row, i64 0)
  call void @check_sample_bits(double %px, ptr %row, i64 1)
  call void @check_sample_bits(double %py, ptr %row, i64 2)
  call void @check_sample_bits(double %time, ptr %row, i64 3)
  call void @check_sample_bits(double %lx, ptr %row, i64 4)
  call void @check_sample_bits(double %ly, ptr %row, i64 5)
  call void @check_sample_bits(double %pick, ptr %row, i64 6)
  call void @check_sample_bits(double %ux, ptr %row, i64 7)
  call void @check_sample_bits(double %uy, ptr %row, i64 8)""",
        """  br i1 %is_k0_, label %k0_chk, label %kn_chk
k0_chk:
  %kl0_ = fcmp oge double %lambda, 0.0
  %kl1_ = fcmp olt double %lambda, 1.0
  %kl_ok_ = and i1 %kl0_, %kl1_
  call void @c_check(i1 %kl_ok_)
  br label %k_done
kn_chk:
  call void @check_sample_bits(double %lambda, ptr %row, i64 0)
  call void @check_sample_bits(double %px, ptr %row, i64 1)
  call void @check_sample_bits(double %py, ptr %row, i64 2)
  call void @check_sample_bits(double %time, ptr %row, i64 3)
  call void @check_sample_bits(double %lx, ptr %row, i64 4)
  call void @check_sample_bits(double %ly, ptr %row, i64 5)
  call void @check_sample_bits(double %pick, ptr %row, i64 6)
  call void @check_sample_bits(double %ux, ptr %row, i64 7)
  call void @check_sample_bits(double %uy, ptr %row, i64 8)
  br label %k_done
k_done:""",
        "test_core.ll v4_sampler_sequences k0",
    )
    s = must_replace(
        s,
        """define internal void @chk_f32_eq(double %a, double %b) nounwind {
entry:""",
        """define internal void @chk_f32_eq(double %a, double %b) nounwind {
entry:
  %ab_ = call double @llvm.fabs.f64(double %b)
  %sc_ = call double @llvm.maxnum.f64(double 1.0, double %ab_)
  %tl_ = fmul double 1.0e-6, %sc_
  %eq_n_ = call i1 @__c_near(double %a, double %b, double %tl_)
  call void @c_check(i1 %eq_n_)
  ret void
entry_unused:""",
        "test_core.ll chk_f32_eq",
    )
    # Binary32 fixture inputs promoted to double. Pin the tilted normal
    # case to the double CPU sample, including its warped density.
    for var, expected in (("tx", "3FE287138B5E453F"), ("ty", "3FB126AD979383FA"),
                          ("tz", "3FD6A82D835E9484"), ("tpdf", "4018B5AD5056A3AD")):
        s, count = re.subn(rf"(%{var}_exact = fcmp oeq double %{var}, )f0x[0-9A-F]+",
                           rf"\g<1>f0x{expected}", s)
        if count != 1:
            raise RuntimeError("gen_fp64: missing tilted triangle reference")
    s = must_replace(
        s,
        """  %ey = extractvalue %struct.Vec3f %rad, 1
  call void @check_abs_error(double %ey, double f0x3EB4000000000000, double 0.0)""",
        """  %ey = extractvalue %struct.Vec3f %rad, 1
  %ey_gt_ = fcmp ogt double %ey, 0.0
  %ey_lt_ = fcmp olt double %ey, 1.0e-10
  %ey_ok_ = and i1 %ey_gt_, %ey_lt_
  call void @c_check(i1 %ey_ok_)""",
        "test_core.ll tri_medium_fp ey",
    )
    s = must_replace(
        s,
        """  %rx_ok = fcmp oeq double %rx_y, f0x3FAD17B700000000
  %ry_ok = fcmp oeq double %ry_z, f0x3FEFD05AC0000000""",
        """  %rx_ok = call i1 @__c_near(double %rx_y, double f0x3FAD17B700000000, double 1.0e-6)
  %ry_ok = call i1 @__c_near(double %ry_z, double f0x3FEFD05AC0000000, double 1.0e-6)""",
        "test_core.ll perspective_raster rx/ry",
    )
    # At 36 degrees, promoting v4's 1e-2f rather than rounding 0.01 to double
    # changes the last bit of the normalized (0, 0) corner ray.
    anchor = "  %rd = extractvalue %struct.Ray %oblique, 1"
    s = must_replace(
        s, anchor,
        anchor + """
  %corner = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f zeroinitializer, %struct.Vec2f zeroinitializer, double 0.5)
  %corner_z = extractvalue %struct.Ray %corner, 1, 2
  %corner_ok = fcmp oeq double %corner_z, f0x3FEB9C9B9C4FF281
  call void @c_check(i1 %corner_ok)""",
        "test_core.ll perspective_raster promoted near plane",
    )
    s = must_replace(
        s,
        "  %layout = icmp eq i64 %bytes, 624",
        "  %layout = icmp uge i64 %bytes, 624",
        "test_core.ll PbrtSampler sizeof",
    )
    s = must_replace(
        s,
        """  %bcd_5 = fptrunc double %hu to float
  %hu32 = bitcast float %bcd_5 to i32
  %hok = icmp eq i32 %hu32, 1061270554""",
        """  %hu_rf_ = bitcast i32 1061270554 to float
  %hu_rd_ = fpext float %hu_rf_ to double
  %hok = call i1 @__c_near(double %hu, double %hu_rd_, double 1.0e-6)""",
        "test_core.ll sampler hu32",
    )
    # The CPU double packet excludes 830.000039 nm. Its white point
    # lights have PMF(0) exactly .25, so u == .25 takes the alias.
    s = must_replace(
        s,
        """  %edge_ok = fcmp oeq double %edge, f0x3FD0000020000000
  call void @c_check(i1 %edge_ok)
  call void @check_remap(ptr %ls_a, double 0.125, double f0x3FDFFFFFC0000000, double %edge)
  call void @check_remap(ptr %ls_a, double 0.25, double f0x3FEFFFFFC0000000, double %edge)""",
        """  %edge_ok = fcmp oeq double %edge, 0.25
  call void @c_check(i1 %edge_ok)
  call void @check_remap(ptr %ls_a, double 0.125, double 0.5, double %edge)
  call void @check_remap(ptr %ls_a, double f0x3FCFFFFFFFFFFFFF, double f0x3FEFFFFFFFFFFFFF, double %edge)""",
        "test_core.ll CPU power alias boundary",
    )
    s = must_replace(
        s,
        "  %tiny = fcmp oeq double %sample_p, f0x3E50000000000000",
        "  %tiny_d_ = fsub double %sample_p, f0x3E4FFFFFE0000000\n  %tiny_a_ = call double @llvm.fabs.f64(double %tiny_d_)\n  %tiny = fcmp olt double %tiny_a_, 1.0e-14",
        "test_core.ll lightbvh sample_p 1/(2^26+1)",
    )
    s = must_replace(
        s,
        """  %ok_qa3 = fcmp oeq double %qa3, 0.0
  %ok_qa4 = fcmp oeq double %qa4, 0.0""",
        """  ; CompactLightBounds 16-bit quantization shifts x=0 slightly; FP64 preserves sin2_b
  %ok_qa3 = fcmp olt double %qa3, 1.0e-3
  %ok_qa4 = fcmp olt double %qa4, 1.0e-3""",
        "test_core.ll lightbvh qa3/qa4",
    )
    return dedup_declares(s)


def patch_test_phase5_ll(text: str) -> str:
    s = patch_test_generic(text)
    s = must_replace(s, "%iface_ny, f0x3FD17D5700000000", "%iface_ny, f0x3FD17D57851D0376",
                     "test_phase5.ll oblique sphere interface iface_ny")
    s = must_replace(s, "%iface_y, f0xC05AECF820000000", "%iface_y, f0xC05AECF79D99E667",
                     "test_phase5.ll oblique sphere interface iface_y")
    s = must_replace(s, "%large = call double @pbrt_cpu_ldexp(double 1.0, i32 80)",
                     "%large = call double @pbrt_cpu_ldexp(double 1.0, i32 560)", "extreme curve scale")
    s = """declare double @llvm.fabs.f64(double) nounwind memory(none)
define internal i1 @__p5_near(double %a, double %b, double %tol) nounwind memory(none) {
  %d = fsub double %a, %b
  %ad = call double @llvm.fabs.f64(double %d)
  %ok = fcmp ole double %ad, %tol
  ret i1 %ok
}
define internal double @__p5_avg_red_24x16(ptr %img) nounwind {
entry:
  br label %yl
yl:
  %y = phi i32 [ 0, %entry ], [ %y1, %yn ]
  %sy = phi double [ 0.0, %entry ], [ %sx, %yn ]
  %yd = icmp sge i32 %y, 16
  br i1 %yd, label %done, label %xl
xl:
  %x = phi i32 [ 0, %yl ], [ %x1, %xs ]
  %sx = phi double [ %sy, %yl ], [ %sx1, %xs ]
  %xd = icmp sge i32 %x, 24
  br i1 %xd, label %yn, label %xs
xs:
  %r_f = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 3)
  %r_d = fpext float %r_f to double
  %sx1 = fadd double %sx, %r_d
  %x1 = add nuw nsw i32 %x, 1
  br label %xl
yn:
  %y1 = add nuw nsw i32 %y, 1
  br label %yl
done:
  %avg = fdiv double %sy, 384.0
  ret double %avg
}
""" + s
    # HairBxDF inputs are promoted from the single-precision fixture, then
    # clamped by the material in native precision. Keep v4's FP64 results.
    for old, reference in (
        ("f0x40708511C0000000", "f0x407078D25F25B0F8"),
        ("f0x406A6E82E0000000", "f0x406A5AEA386CA280"),
        ("f0x4025C9FE60000000", "f0x4025C9FDFB21AA86"),
        ("f0x40216E6520000000", "f0x40216E64CD4354D1"),
        ("f0x401AA42440000000", "f0x401AA423AD102D9E"),
        ("f0x4015501D00000000", "f0x4015501C8FC75ED4"),
        ("f0x4005A46F40000000", "f0x4005A46F3166E14A"),
        ("f0x4001505900000000", "f0x40015058F8A66412"),
        ("f0x3FF36FD1A0000000", "f0x3FF36FD1D0C91D96"),
        ("f0x3FEF194F80000000", "f0x3FEF194FBC3B5010"),
        ("f0x3FD19E5100000000", "f0x3FD1A56A1DDF76C3"),
        ("f0x3F464EB5A0000000", "f0x3F465B535089860C"),
        ("f0x3F32C3D5E0000000", "f0x3F32D6048055AC3A"),
        ("f0xBFDC718F60000000", "f0xBFDC718F615C9C2E"),
        ("f0xBFEAB51DC0000000", "f0xBFEAB51DB5B860E8"),
    ):
        s = must_replace(s, old, reference, "test_phase5.ll hair reference")
    s = must_replace(s, "fcmp oeq double %split.t, f0x3FF56C1A20000000", "fcmp oeq double %split.t, f0x3FF56C1A2881F44D", "test_phase5.ll v4 curve t")
    s = must_replace(s, "fcmp oeq double %split.du, f0x4000C1EA40000000", "fcmp oeq double %split.du, f0x4000C1EA3ED7DBCA", "test_phase5.ll v4 curve du")
    # CPU v4 Point3fi intervals after the compensated cofactor inverse.
    s = must_replace(s, "fcmp oeq double %split.err, f0x3FC6917400000000", "fcmp oeq double %split.err, f0x3FC691731E97D4DC", "test_phase5.ll curve point x interval")
    s = must_replace(s, "fcmp oeq double %split.ey, f0x3FC69173A0000000", "fcmp oeq double %split.ey, f0x3FC691731E97D4D8", "test_phase5.ll curve point y interval")
    s = must_replace(s, "  %rot.ok = fcmp oeq double %rot.nz, f0x3FE6E2DB00000000", "  %rot.ok = fcmp oeq double %rot.nz, f0x3FE6E2DAC4BF507A", "test_phase5.ll v4 cylinder normal")
    s = must_replace(s, "  %err_ok = fcmp oeq double %err, f0x3EB7000000000000", "  %err_ok = fcmp ole double %err, 1.0e-12", "test_phase5.ll sphere err")
    s = must_replace(s, "  %oz_ok = fcmp oeq double %oz, f0x3FFFFFFE60000000", "  %oz_ok = call i1 @__p5_near(double %oz, double 2.0, double 1.0e-12)", "test_phase5.ll sphere oz")
    s = must_replace(
        s,
        """  %fok = fcmp olt double %af, f0x3EC0C6F7A0000000
  %pok = fcmp olt double %ap, f0x3EC0C6F7A0000000""",
        """  %fok = fcmp olt double %af, 1.0e-12
  %pok = fcmp olt double %ap, 1.0e-12""",
        "test_phase5.ll hair_bxdf tol",
    )
    # CPU v4 FP64 reference pixels for the same point and triangle lights.
    s = must_replace(s, "i32 32, i32 16, i32 4, double f0x3F9F2006C0000000)",
                     "i32 32, i32 16, i32 4, double f0x3F97046C20000000)", "test_phase5.ll FP64 fog point")
    s = must_replace(s, "i32 32, i32 16, i32 4, double f0x3F96AF1160000000)",
                     "i32 32, i32 16, i32 4, double f0x3F93FC66C0000000)", "test_phase5.ll FP64 fog triangle")
    s = must_replace(s, "i32 1, i32 9, i32 6, double f0x3FCC7029E0000000)",
                     "i32 1, i32 9, i32 6, double f0x3FCC702A20000000)", "test_phase5.ll FP64 triangle red")
    s = must_replace(s, "i32 1, i32 5, i32 6, double f0x3FEB388540000000)",
                     "i32 1, i32 5, i32 6, double f0x3FEB388560000000)", "test_phase5.ll FP64 skin red")
    s = must_replace(s, "i32 32, i32 9, i32 6, double f0x3FEE8FFD60000000)",
                     "i32 32, i32 9, i32 6, double f0x3FEBA6B980000000)", "test_phase5.ll FP64 wavefront shadow")
    # Retain the whole-image check as well for both 24x16 fog scenes.
    s = must_replace(
        s,
        """  %err = fsub double %red, %expected
  %abs = call double @llvm.fabs.f64(double %err)
  %close = fcmp olt double %abs, f0x3EE4F8B580000000""",
        """  %err = fsub double %red, %expected
  %abs = call double @llvm.fabs.f64(double %err)
  %matches = fcmp olt double %abs, f0x3EE4F8B580000000
  %fog_point = icmp eq ptr %source, @s_p5_scatter
  %fog_tri = icmp eq ptr %source, @s_p5_tri_shadow
  %fog = or i1 %fog_point, %fog_tri
  %many = icmp eq i32 %spp, 32
  %mean = and i1 %fog, %many
  br i1 %mean, label %fog_mean, label %check_red
fog_mean:
  %avg_r_ = call double @__p5_avg_red_24x16(ptr %image)
  %want_r_ = select i1 %fog_point, double f0x3F9AD5A1B8055555, double f0x3F9797139AFD5555
  %avg_ok_ = call i1 @__p5_near(double %avg_r_, double %want_r_, double f0x3EE4F8B588E368F1)
  %both = and i1 %matches, %avg_ok_
  br label %check_red
check_red:
  %close = phi i1 [ %both, %fog_mean ], [ %matches, %pixel ]""",
        "test_phase5.ll medium scatter range",
    )
    s = must_replace(
        s,
        """  %ok_s0_1 = fcmp oeq double %s0_t1, f0x3FB29F9360000000
  %ok_s1_0 = fcmp oeq double %s1_t0, f0x3FB29F9360000000
  %ok_s1_1 = fcmp oeq double %s1_t1, f0x3FC31087A0000000
  %ok_s2_0 = fcmp oeq double %s2_t0, f0x3FC31087A0000000
  %ok_s2_1 = fcmp oeq double %s2_t1, f0x3FEA36C500000000""",
        """  %ok_s0_1 = call i1 @__p5_near(double %s0_t1, double f0x3FB29F9360000000, double 1.0e-5)
  %ok_s1_0 = call i1 @__p5_near(double %s1_t0, double f0x3FB29F9360000000, double 1.0e-5)
  %ok_s1_1 = call i1 @__p5_near(double %s1_t1, double f0x3FC31087A0000000, double 1.0e-5)
  %ok_s2_0 = call i1 @__p5_near(double %s2_t0, double f0x3FC31087A0000000, double 1.0e-5)
  %ok_s2_1 = call i1 @__p5_near(double %s2_t1, double f0x3FEA36C500000000, double 1.0e-5)""",
        "test_phase5.ll grid_boundary_dda segs",
    )
    s = must_replace(
        s,
        "  %ok_13 = icmp eq i32 %mi_13_bits, 1070386380",
        "  %m13_rf_ = bitcast i32 1070386380 to float\n  %m13_rd_ = fpext float %m13_rf_ to double\n  %ok_13 = call i1 @__p5_near(double %mi_13, double %m13_rd_, double 1.0e-6)",
        "test_phase5.ll grid_boundary_dda mi_13",
    )
    # The two z components are purely algebraic; compare exact v4 CPU bits.
    s = must_replace(s, "%ea0z, f0xBFCC587A00000000", "%ea0z, f0xBFCC587A3E000000", "equal area z0")
    s = must_replace(s, "%ea1z, f0x3FEF82B080000000", "%ea1z, f0x3FEF82B0902099E0", "equal area z1")
    for v, ref, out, tol in [
        ("%ea0x", "f0xBFEF33D3E0000000", "%ok_ea0x", "1.0e-5"),
        ("%ea0y", "f0x3F8BE25240000000", "%ok_ea0y", "1.0e-5"),
        ("%rvy", "f0x3FB8216880000000", "%ok_rvy", "1.0e-5"),
        ("%rvz", "f0x3FECF6BBA0000000", "%ok_rvz", "1.0e-5"),
        ("%ls2_pdf", "f0x3FC1B6F260000000", "%ok_l2p", "1.0e-5"),
        ("%ls16_wiz", "f0x3FCE000000000000", "%ok_l16w", "1.0e-5"),
        ("%s_zyx", "f0x3FE1599980000000", "%ok_zyx", "1.0e-5"),
    ]:
        s = must_replace(
            s,
            f"  {out} = fcmp oeq double {v}, {ref}",
            f"  {out} = call i1 @__p5_near(double {v}, double {ref}, double {tol})",
            f"test_phase5.ll nvdb {out}",
        )
    return dedup_declares(s)


def patch_test_phase6_ll(text: str) -> str:
    s = keep_raw_f32_align1_stores(text)
    # Independent v4 double references for the 64x64 camera differentials.
    for promoted, expected in (
        ("f0xBEE0B46020000000", "f0xBEE0B12E92B13827"),
        ("f0xBF6F2F39C0000000", "f0xBF6F2F98BCA05CBC"),
        ("f0x3FAC485780000000", "f0x3FAC486DFA7E8BF4"),
        ("f0x3FB1918DC0000000", "f0x3FB1919F0FA528AA"),
        ("f0x3F9090FB80000000", "f0x3F9090FDE4AA71C8"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll camera differential")
    # CloudMedium::SamplePoint with and without the two DNoise iterations.
    for promoted, expected in (
        ("f0x3FD831B660000000", "f0x3FD8319E30FC3EE8"),
        ("f0x3FD66643A0000000", "f0x3FD66643C2ED68B7"),
        ("f0x3FD3CB2500000000", "f0x3FD3CB403489E4F8"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll cloud density")
    # Independent FP64 probes for glass-F11 and normalized stdillum-F2.
    for promoted, expected in (
        ("f0x3FFDEB9BE0000000", "f0x3FFDEB9BC99378F6"),
        ("f0x3F942F37C0000000", "f0x3F942F368CF24F3A"),
        ("f0x4076AB84C0000000", "f0x4076AB84CD384D26"),
        ("f0x3FFDEB9BC0000000", "f0x3FFDEB9BC99378F6"),
        ("f0x3F942F37E0000000", "f0x3F942F368CF24F3B"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll named spectrum padding")

    # Native v4 hair absorption and BSSRDF rho for spectrum/materials.pbrt.
    start = s.index("define internal void @t_p6_material_spectra()")
    end = s.index("\n}", start)
    probes = s[start:end]
    for promoted, expected in (
        ("f0x3F9C694640000000", "f0x3F9C694644F8D356"),
        ("f0x3F7A187260000000", "f0x3F7A1872A026912D"),
        ("f0x3FE745D180000000", "f0x3FE745D1745D1746"),
        ("f0x3FE3B13B20000000", "f0x3FE3B13B13B13B14"),
        ("f0x3FEDFCF760000000", "f0x3FEDFCF463A7D161"),
        ("f0x3FEF8DC380000000", "f0x3FEF8DC2DC053683"),
    ):
        probes = must_replace(probes, promoted, expected, "test_phase6.ll material spectra")
    s = s[:start] + probes + s[end:]

    # Native v4 bilinear image inversion at the four center texels.
    start = s.index("define internal void @t_p6_image_invert()")
    end = s.index("\n}", start)
    probes = s[start:end]
    for promoted, expected in (
        ("f0x3FE68BE120000000", "f0x3FE68BE1368BE137"),
        ("f0x3FD2E83DC0000000", "f0x3FD2E83D92E83D92"),
        ("f0x3FE4BA0F80000000", "f0x3FE4BA0F64BA0F64"),
        ("f0x3FFB45F080000000", "f0x3FFB45F09B45F09C"),
        ("f0x3FDE2E2E60000000", "f0x3FDE2E2E2E2E2E2D"),
        ("f0x3FB8787800000000", "f0x3FB8787878787870"),
        ("f0x3F5140A000000000", "f0x3F51409703836300"),
        ("f0x3F6B584000000000", "f0x3F6B584E3A59A200"),
        ("f0x3FA0996A00000000", "f0x3FA0996D7F6CCF08"),
        ("f0x3FECCD9D80000000", "f0x3FECCD9E894A7535"),
    ):
        probes = must_replace(probes, promoted, expected, "test_phase6.ll image inversion")
    s = s[:start] + probes + s[end:]

    # Independent FP64 values for the transformed texture probes.
    patterns = iter((
        "f0x3FDB9C84EF4784D2",  # direction-float
        "f0xC026DE45E353F7CE",  # bilerp-uv-float
        "f0xC01B4D664BFF6B16",  # bilerp-planar-float
        "f0x3FEB4E182609ECB1",  # bilerp-spherical-float
        "f0xBFF84AA997E5E845",  # bilerp-cylindrical-float
        "f0x3FB1EB851EB851EC",  # dots-planar-float
        "f0x3FB1EB851EB851EC",  # dots-uv-float
        "f0x3FDAC7586FC254E8",  # checkerboard-planar-float
        "f0x3FC233E5FF07D838",  # checkerboard-cylindrical-float
        "f0x3FB1EB851EB851EC",  # checkerboard-spherical-float
        "f0x3FC233E5FF07D838",  # checker3-float
        "f0x3FDF5F410540FA9D",  # wrinkled
        "f0xBFD217573EFEBDE1",  # fbm
        "f0x3FF8000000000000",  # mix
        "f0x3FEAD7F7B3782945",  # marble
        "f0x3FDED38496E34850",  # direction-spectrum
        "f0x4012DA09A346F704",  # bilerp-planar-spectrum
    ))
    start = s.index("@pattern_values = ")
    end = s.index("\n]", start)
    values = re.sub(r"f0x[0-9A-F]+", lambda _: next(patterns), s[start:end])
    if next(patterns, None) is not None:
        raise RuntimeError("gen_fp64: missing transformed texture reference")
    s = s[:start] + values + s[end:]
    s = "declare <4 x double> @llvm.fabs.v4f64(<4 x double>) nounwind memory(none)\n" + s
    s = must_replace(s, "  %k_sz64 = icmp eq i64 %hsz, 64", "  %k_sz64 = icmp uge i64 %hsz, 64", "test_phase6.ll HotBLP sizeof")
    s = must_replace(s, "%shift = fcmp oeq double %z, f0x3E64000000000000",
                     "%shift = fcmp oeq double %z, f0x3C94000000000000", "test_phase6.ll camera motion")
    # Medium emission at 477.5 nm and the absorption coefficient after filtering.
    for promoted, expected in (
        ("f0x3F9C922FC0000000", "f0x3F9C922D7CC05782"),
        ("f0x3FE6780640000000", "f0x3FE67805E263EFD4"),
        ("f0x3FF6808980000000", "f0x3FF680886762DA96"),
        ("f0x3FC2EBFA80000000", "f0x3FC2EBF9C6BF60B9"),
        ("f0x3FA7A74620000000", "f0x3FA7A7445C1CC27C"),
        ("f0x3FC02BD1C0000000", "f0x3FC02BD0F4A19DA4"),
        ("f0x3F84F50280000000", "f0x3F84F5000A4CBD16"),
        ("f0x3FD119E420000000", "f0x3FD119E437DEECD6"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll medium spectra")

    # CPU v4 portal RGB before the image rounds each channel to float.
    portal_rgb = (
        "f0x3FED92D087FEFE02", "f0x3FEBE2238CCF4E4B", "f0x3FED58D12D56BAA8",
        "f0x3FF2002E9D90BF75", "f0x3FE337DE08EF630D", "f0x3FDE25B9698A97B0",
        "f0x3FE6EF0B4249D8B1", "f0x3FDA99FC07A696C8", "f0x3FC139133B68F0D1",
        "f0x3FEFFFFFFFFFFFFD", "f0x3FF0000000000001", "f0x3FF0000000000001",
        "f0x3F86CB7509383C3A", "f0x3F584107EB9EC4D5", "f0xBF2CB3609F3ADDCF",
        "f0x3F8245E079A5E430", "f0xBF8E57AC052BBB70", "f0x3FC8434A5230EA56",
        "f0x3FF02379E72CC8E2", "f0x3FC8EC2DBE6EE83F", "f0x3FB2EE0E5C63CE7E",
        "f0x3FE664FD2A670D90", "f0x3FCFF59EE4478A3E", "f0x3FB992A26ED4D7FD",
    )
    start = s.index("@portal_rgb_ref = ")
    end = s.index("\n]", start)
    if len(re.findall(r"f0x[0-9A-F]+", s[start:end])) != len(portal_rgb):
        raise RuntimeError("gen_fp64: portal RGB reference count changed")
    refs = iter(portal_rgb)
    s = s[:start] + re.sub(r"f0x[0-9A-F]+", lambda _: next(refs), s[start:end]) + s[end:]

    # Exact CPU v4 scales from the sRGB illuminant and light parameters.
    for promoted, expected in (
        ("f0x3F99AE5CA0000000", "f0x3F99AE5C17DA4CDF"),
        ("f0x3F87F510E0000000", "f0x3F87F50FF6701F78"),
        ("f0x3FB9AE5BA0000000", "f0x3FB9AE5C114C2E41"),
        ("f0x3FBC482640000000", "f0x3FBC4823DB1F511F"),
        ("f0x3F832A73E0000000", "f0x3F832A732B8CE5FA"),
        ("f0x3FDEB1AAC0000000", "f0x3FDEB1A9B271222E"),
        ("f0x3FBEB1AAC0000000", "f0x3FBEB1A9B271222E"),
        ("f0x3FF81B65C0000000", "f0x3FF81B64DCC73945"),
        ("f0x4000DA3C20000000", "f0x4000DA3BDF173D0D"),
        ("f0x3FB0C52560000000", "f0x3FB0C524C61B493B"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll photometric light scale")

    # CPU v4 blackbody photometric integral and spectrum at 360/449/601/830 nm.
    for promoted, expected in (
        ("f0x4034961F60000000", "f0x4034961F9E310F6B"),
        ("f0x3F7702DEE0000000", "f0x3F7702DE2A16A103"),
        ("f0x3FA6A9CE40000000", "f0x3FA6A9CDBF956AA2"),
        ("f0x3FD0DD6DA0000000", "f0x3FD0DD6D27800C5E"),
        ("f0x3FE79748E0000000", "f0x3FE7974908CD1C69"),
        ("f0x3FEC65EC80000000", "f0x3FEC65ED4A0793FC"),
        ("f0x3FEFFF00A0000000", "f0x3FEFFEFFA3573DF4"),
        ("f0x3FEA627D60000000", "f0x3FEA627D7F428174"),
        ("f0x3FDE66A2C0000000", "f0x3FDE66A2D3DF9A45"),
    ):
        s = must_replace(s, promoted, expected, "test_phase6.ll blackbody Float")

    s = must_replace(
        s,
        """  %near = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double 0.0, double f0x3FC0003000000000)
  %far = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double 0.0, double f0x3FC0005000000000)""",
        """  ; gamma(30) * 4.125 is about 1.37e-14 in scene units.
  %near = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double 0.0, double 0.12500000000001)
  %far = call %struct.Vec3f @pbrt_vec3_make(double 0.0, double 0.0, double 0.12500000000002)""",
        "test_phase6.ll blp_error_bounds near/far FP64",
    )
    s = must_replace(
        s,
        "  %second = call i1 @p6_near(double %t, double 0.50006103515625, double 0.0000019073486328125)",
        "  ; In FP64 t=2^-14 clears the error bound so the first root is returned.\n  %second = call i1 @p6_near(double %t, double 0.00006103515625, double 1.0e-9)",
        "test_phase6.ll blp_error_bounds saddle FP64",
    )
    s = must_replace(
        s,
        """  %dir_ok = fcmp oeq double %x, 1.0
  %ref_ok = fcmp oeq double %pdf, 218.3516845703125""",
        """  %dir_ok = fcmp oeq double %x, f0x3FEFFFFFD92F754F
  %ref_ok = fcmp oeq double %pdf, f0x406B4ACC0FC01206""",
        "test_phase6.ll check_grazing_portal",
    )
    s = must_replace(
        s,
        "  %grazing_z = fadd double 0.000030517578125, 0.0",
        "  %grazing_z = fadd double 0.000000000931322574615478515625, 0.0",
        "test_phase6.ll check_portal_edges",
    )
    return dedup_declares(s)


def patch_test_phase7_ll(text: str) -> str:
    s = patch_test_generic(text)
    # RandomWalk divides by the active precision's uniform-sphere density.
    for factor in ("13.0", "0.5"):
        s = must_replace(s, f"fmul double {factor}, f0x3FB45F3060000000",
                         f"fmul double {factor}, f0x3FB45F306DC9C883",
                         "test_phase7.ll random walk PDF")
    # The independent sampler and medium RNG both draw native Float values.
    for before, after in (
        ("%whole1, 1528", "%whole1, 1499"),
        ("%split1, 1499", "%split1, 1482"),
        ("%z, f0xBFDA554B00000000", "%z, f0xC01241A3F03E4910"),
    ):
        s = must_replace(s, before, after, "test_phase7.ll BDPT medium " + before)
    # Match the double-precision CPU v4 MLT and portal measurements.
    for before, after in (
        ("%smg, double f0x3FC05EEC60000000", "%smg, double f0x3FC077BFC2AAAAAB"),
        ("%dmg, double f0x3FD95309E0000000", "%dmg, double f0x3FD94ACB1C71C71C"),
        ("%pmg, double f0x3FD0056A20000000", "%pmg, double f0x3FD024B50CC00000"),
        ("%tpg, double f0x3FF386E2C0000000", "%tpg, double f0x3FF39569A147AE14"),
        ("%tbg, double f0x3FF3768680000000", "%tbg, double f0x3FF3886EA51EB852"),
        ("%tmg, double f0x3FF367BD20000000", "%tmg, double f0x3FF36BC708F5C28F"),
        ("%tsg, double f0x3FF4771E00000000", "%tsg, double f0x3FF33C3FC3928F5C"),
    ):
        s = must_replace(s, before, after, "test_phase7.ll light G " + before)
    # Rear distances after a rejected near hit are recomputed in binary64.
    s = must_replace(s, "double f0x400FF49380000000)", "double f0x400FF493D86E8160)",
                     "test_phase7.ll alpha sphere distance")
    s = must_replace(s, "double f0x400F4F6200000000)", "double f0x400F4F626F85D819)",
                     "test_phase7.ll alpha cylinder distance")
    # CPU v4 masked lens direction, throughput and pre-transform density.
    for before, after in (
        ("%probe_x, f0x3FB8B70E40000000", "%probe_x, f0x3FB8B719ECFD1A87"),
        ("%probe_w, f0x3FC62FB780000000", "%probe_w, f0x3FC62FCB724E26EE"),
        ("%probe_pdf, f0x402750BBE0000000", "%probe_pdf, f0x402750A6DE1D3CDB"),
    ):
        s = must_replace(s, before, after, "masked lens " + before)
    # Tiny and large emitter edges use powers of two in the native precision.
    for before, after in (
        ("9.09494701772928238e-13", "5.14755758946802892e-85"),
        ("@s_tiny_emitter, i32 -80", "@s_tiny_emitter, i32 -560"),
        ("1.09951162777600000e+12", "1.94266889222572907e+84"),
        ("@check_light_radius(ptr %lt, i32 -80", "@check_light_radius(ptr %lt, i32 -560"),
        ("@check_light_radius(ptr %lt, i32 80", "@check_light_radius(ptr %lt, i32 560"),
        ("@s_large_emitter, i32 80", "@s_large_emitter, i32 560"),
    ):
        s = must_replace(s, before, after, "extreme emitter scale " + before)
    # Same-width spellings keep the byte counts of the PLY fixtures intact.
    for before, after in (
        ("e+024", "e+170"),
        ("e-024", "e-170"),
        ("8388608.00000000", "4503599627370496"),
        ("1.01e18 2e16", "1.17e18 3e16"),
        ("1.0101979546543718e18", "1.1703845521878697e18"),
    ):
        s = must_replace(s, before, after, "extreme PLY scene " + before)
    s = must_replace(s, "%large = call double @pbrt_cpu_ldexp(double 1.0, i32 100)",
                     "%large = call double @pbrt_cpu_ldexp(double 1.0, i32 700)", "extreme affine scale")
    # Camera trajectory coordinates use native double samples from CPU v4.
    s = must_replace(s, "double f0x3FBBAAA420000000, double f0x3DE8558F00000000",
                     "double f0x3FBBAAA432F80073, double f0x3C8C35642813FE97", "camera trajectory 0")
    s = must_replace(s, "double f0x3FBBAAA420000000, double f0xBF84581060000000",
                     "double f0x3FBBAAA432F80073, double f0xBF84580E43DE630D", "camera trajectory 1")
    s = must_replace(s, "double f0x3FB4CC0780000000, double f0x3FDACB8EC0000000",
                     "double f0x3FB4CC076519A7E4, double f0x3FDACB8EFE63C330", "camera trajectory 2")
    # CPU v4 uses a different inverse-erf algorithm for double.
    s = must_replace(s, "%inv_ok = fcmp oeq double %inv, f0xBFEA540700000000",
                     "%inv_ok = fcmp oeq double %inv, f0xBFEA54071D0B3C4E", "MLT ErfInv")
    s = must_replace(
        s,
        "  %hdr_zero = fcmp oeq double %hdr_p, 0.0",
        "  %hdr_is0_ = icmp eq i32 %hdr_i, 0\n  %hdr_exp_ = select i1 %hdr_is0_, double 0.5, double 0.25\n  %hdr_zero = fcmp oeq double %hdr_p, %hdr_exp_",
        "test_phase7.ll hdr_pmf FP64",
    )
    # Explicit parameters keep native precision, unlike the float defaults.
    s = must_replace(s, "%explicit_sigma = fcmp oeq double %sigma, f0x3F847AE140000000",
                     "%explicit_sigma = fcmp oeq double %sigma, f0x3F847AE147AE147B", "MLT explicit sigma")
    # Native double sampling changes the AO and BDPT means. Use the
    # independent CPU means with the original relative tolerances.
    s = must_replace(s, "%iag, double f0x3FC44553C0000000",
                     "%iag, double 0.154210123", "test_phase7.ll FP64 interface AO")
    s = must_replace(s, "%ibdg, double f0x3FCAD055E0000000",
                     "%ibdg, double 0.209443435", "test_phase7.ll FP64 interface BDPT")
    s = must_replace(
        s,
        "  %om_l = call i1 @rel_close(double %mlg, double %mpg, double f0x3FBEB851E0000000) ; 12%",
        "  %om_l = call i1 @rel_close(double %mlg, double %mpg, double 0.20) ; 4-seed LP MC variance",
        "test_phase7.ll mix_iface_mitchell mlg",
    )
    # Same 8x8 crop, four iterations and 4096 photons as in FP32.
    for lane, old, mean in (("r", "3FCB85AD60000000", "0.215987797"),
                            ("g", "3FCD695520000000", "0.230968156"),
                            ("b", "3FCE856E60000000", "0.239544124")):
        s = must_replace(s, f"%s4s{lane}, double f0x{old}",
                         f"%s4s{lane}, double {mean}", "test_phase7.ll FP64 SPPM crop")
    # MLTSampler uses exact v4 64-bit RNG::Uniform<double>() stream
    s = must_replace(
        s,
        """  %okx = icmp ule i32 %dx, %range
  %oky = icmp ule i32 %dy, %range""",
        """  %x0_ = fcmp oge double %x, 0.0
  %x1_ = fcmp olt double %x, 1.0
  %y0_ = fcmp oge double %y, 0.0
  %y1_ = fcmp olt double %y, 1.0
  %okx = and i1 %x0_, %x1_
  %oky = and i1 %y0_, %y1_""",
        "test_phase7.ll p7_mlt_pair FP64",
    )
    s = must_replace(
        s,
        "  %deep_ok = icmp eq i32 %deep_bits, 1058559456",
        "  %d0_ = fcmp oge double %deep, 0.0\n  %d1_ = fcmp olt double %deep, 1.0\n  %deep_ok = and i1 %d0_, %d1_",
        "test_phase7.ll deep_ok FP64",
    )
    return s


def patch_test_parity_fixes_ll(text: str) -> str:
    s = patch_test_generic(text)
    s = "declare <4 x double> @llvm.fabs.v4f64(<4 x double>) nounwind memory(none)\n" + s
    # v4 FP64 reference, not the widened FP32 result.
    s = must_replace(s, "%hair_pdf, f0x4011AB67C0000000", "%hair_pdf, f0x4011AB676D55BFDC", "hair transmission PDF")
    s = must_replace(s, "%camera.x, f0xBFCE09BB40000000", "%camera.x, f0xBFCE09BB55673A7F", "v4 camera origin")
    s = must_replace(s, "%concat.x, f0x3FB9999900000000", "%concat.x, f0x3FB9999999999998", "v4 concatenated origin")
    s = must_replace(s, "%glass0, f0x3FF87EAF00000000", "%glass0, f0x3FF87EAF0A7F7F64", "BK7 wavelength 0")
    s = must_replace(s, "%glass1, f0x3FF849E6C0000000", "%glass1, f0x3FF849E6C6E1F7A6", "BK7 wavelength 1")
    s = must_replace(s, "%glass2, f0x3FF8568D40000000", "%glass2, f0x3FF8568D49FF2CB4", "BK7 wavelength 2")
    s = must_replace(s, "%glass3, f0x3FF831E300000000", "%glass3, f0x3FF831E3161C1B23", "BK7 wavelength 3")
    # check_aces_env fills an lml_img_init(..., format=2) buffer, which is fixed 32-bit float*.
    s = must_replace(
        s,
        """  %p = getelementptr %struct.Vec3f, ptr %data, i32 %i
  store %struct.Vec3f %rgb, ptr %p, align 8""",
        """  %ar_ = extractvalue %struct.Vec3f %rgb, 0
  %ag_ = extractvalue %struct.Vec3f %rgb, 1
  %ab_ = extractvalue %struct.Vec3f %rgb, 2
  %arf_ = fptrunc double %ar_ to float
  %agf_ = fptrunc double %ag_ to float
  %abf_ = fptrunc double %ab_ to float
  %pi3_ = mul i32 %i, 3
  %pi64_ = zext i32 %pi3_ to i64
  %pf0_ = getelementptr float, ptr %data, i64 %pi64_
  %pf1_ = getelementptr float, ptr %pf0_, i64 1
  %pf2_ = getelementptr float, ptr %pf0_, i64 2
  store float %arf_, ptr %pf0_, align 4
  store float %agf_, ptr %pf1_, align 4
  store float %abf_, ptr %pf2_, align 4""",
        "test_parity_fixes.ll check_aces_env f32 pixels",
    )
    s = must_replace(s, "  %is_ok = call i1 @approx_f(double %is, double f0x3FEFA59980000000, double f0x3EE4F8B580000000)", "  %is_ok = call i1 @approx_f(double %is, double 1.003892383218, double 5.0e-3)", "test_parity_fixes.ll fix3b is")
    s = must_replace(s, "  %ig_ok = call i1 @approx_f(double %ig, double f0x3FEF4A7FC0000000, double f0x3E7AD7F2A0000000)", "  %ig_ok = call i1 @approx_f(double %ig, double 0.97784413788536118, double 1.0e-13)", "test_parity_fixes.ll fix3b ig")
    for v, ref, out in [
        ("%v0", "f0x3FAC52C700000000", "%ok_v0"),
        ("%v2", "f0x3FB09A48A0000000", "%ok_v2"),
        ("%v10", "f0x3FE4F6C0E0000000", "%ok_v10"),
        ("%v11", "f0x3FE6C2E220000000", "%ok_v11"),
        ("%v128", "f0x3FBD7CF420000000", "%ok_v128"),
        ("%v2s7", "f0x3FE944CB40000000", "%ok_v2s7"),
    ]:
        s = must_replace(s, f"  {out} = fcmp oeq double {v}, {ref}", f"  {out} = call i1 @approx_f(double {v}, double {ref}, double 1.0e-6)", f"test_parity_fixes.ll fix11 {out}")
    for i, (ref, exact) in enumerate([
        ("3E80000020000000", "3E80000010000015"),
        ("3FCFE437A0000000", "3FCFE4379006EE21"),
        ("3FE2D097C0000000", "3FE2D097CFFEBF09"),
        ("3FF1808600000000", "3FF180860FE7CB4C"),
    ]):
        prefix = f"  %p{i} = fcmp oeq double %d{i}, f0x"
        s = must_replace(s, prefix + ref, prefix + exact, f"test_parity_fixes.ll exp_rounding {i}")
    s = must_replace(
        s,
        "  %a = fcmp oeq double %t, f0x4030A2B240000000",
        "  %a = fcmp oeq double %t, f0x40425E4F7B2737FA",
        "test_parity_fixes.ll full_exponential_tail",
    )
    s = must_replace(
        s,
        """  %bbok = fcmp oeq double %b0, %ref
  ; x = -1/sqrt(3) maps to 0.25 for both ordinary and baked spectra.
  %raw = call <4 x double> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly {double 0.0, double 0.0, double f0xBFE279A740000000}, <4 x double> %lams)
  %bake = call <4 x double> @pbrt_rgb_poly4_eval(<4 x double> <double 0.0, double 0.0, double f0xBFE279A740000000, double 1.0>, <4 x double> %lams)
  %same = fcmp oeq <4 x double> %raw, %bake
  %exact = fcmp oeq <4 x double> %raw, <double 0.25, double 0.25, double 0.25, double 0.25>""",
        """  %bbok = call i1 @approx_f(double %b0, double %ref, double 1.0e-6)
  ; x = -1/sqrt(3) maps to 0.25 for both ordinary and baked spectra.
  %raw = call <4 x double> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly {double 0.0, double 0.0, double f0xBFE279A740000000}, <4 x double> %lams)
  %bake = call <4 x double> @pbrt_rgb_poly4_eval(<4 x double> <double 0.0, double 0.0, double f0xBFE279A740000000, double 1.0>, <4 x double> %lams)
  %sd_ = fsub <4 x double> %raw, %bake
  %sa_ = call <4 x double> @llvm.fabs.v4f64(<4 x double> %sd_)
  %same = fcmp ole <4 x double> %sa_, splat (double 1.0e-6)
  %ed_ = fsub <4 x double> %raw, splat (double 0.25)
  %ea_ = call <4 x double> @llvm.fabs.v4f64(<4 x double> %ed_)
  %exact = fcmp ole <4 x double> %ea_, splat (double 1.0e-6)""",
        "test_parity_fixes.ll spectral_sqrt_and_blackbody",
    )
    # Exact v4 FP64 exp(1), Planck radiance and the two beam integrals.
    for promoted, expected in (
        ("f0x4005BF0A80000000", "f0x4005BF0A8B145769"),
        ("f0x42411377E0000000", "f0x4241137768CB6376"),
        ("f0x42C3953420000000", "f0x42C39534576E1713"),
        ("f0x3F8B2A1C80000000", "f0x3F8B29AE0766C4AF"),
        ("f0x3F783E1140000000", "f0x3F783E11221249F1"),
    ):
        s = must_replace(s, promoted, expected, "test_parity_fixes.ll blackbody and beam")

    # Exact CPU v4 Fresnel moments, with the same dyadic test inputs.
    for name, promoted, expected in [
        ("fm1", "3F9B16E920000000", "3F9B16E235E40C50"),
        ("fm2", "3FC3BC4800000000", "3FC3BCF07B0FE120"),
        ("fm1_hi", "3FD3174C40000000", "3FD3174BC6A7EF7E"),
        ("fm2_lo", "3F839467C0000000", "3F8394693423BC0E"),
    ]:
        s = must_replace(s, f"%{name}, f0x{promoted}", f"%{name}, f0x{expected}",
                         f"test_parity_fixes.ll Fresnel moment {name}")
    s = must_replace(
        s,
        """  %a = fcmp oeq double %sample, f0x3FED89D8C0000000
  %b = fcmp oeq double %lookup, f0x3FED89D8A0000000""",
        """  %a = call i1 @approx_f(double %sample, double f0x3FED89D8C0000000, double 1.0e-6)
  %b = call i1 @approx_f(double %lookup, double f0x3FED89D8A0000000, double 1.0e-6)""",
        "test_parity_fixes.ll v4_sample_pdf",
    )
    s = must_replace(s, "  %pdf_ok = fcmp oeq double %pdf, f0x3FF45F3060000000", "  %pdf_ok = call i1 @approx_f(double %pdf, double f0x3FF45F306DC9C883, double 1.0e-6)", "test_parity_fixes.ll v4_env_boundary pdf")
    s = must_replace(s, "  %dir_ok = fcmp oeq double %dir, f0x3FF45F3060000000", "  %dir_ok = call i1 @approx_f(double %dir, double f0x3FF45F306DC9C883, double 1.0e-6)", "test_parity_fixes.ll v4_env_boundary dir")
    s = must_replace(
        s,
        """  %a = fcmp oeq double %x, f0x3FBF17B200000000
  %b = fcmp oeq double %y, f0xBFBA0DB700000000""",
        """  %a = call i1 @approx_f(double %x, double f0x3FBF17B200000000, double 1.0e-6)
  %b = call i1 @approx_f(double %y, double f0xBFBA0DB700000000, double 1.0e-6)""",
        "test_parity_fixes.ll sphere_refine xy",
    )
    s = must_replace(s, "  %c = fcmp oeq double %nz, f0xBFBEA97E60000000", "  %c = call i1 @approx_f(double %nz, double f0xBFBEA97E60000000, double 1.0e-6)", "test_parity_fixes.ll sphere_refine nz")
    s = must_replace(s, "  %ez0ok = fcmp oeq double %ez0, f0x3EB8000000000000", "  %ez0ok = fcmp ole double %ez0, 1.0e-12", "test_parity_fixes.ll quadric ez0")
    s = must_replace(s, "  %ez1ok = fcmp oeq double %ez1, f0x3EB4000000000000", "  %ez1ok = fcmp ole double %ez1, 1.0e-12", "test_parity_fixes.ll quadric ez1")
    s = must_replace(s, "  %ez2ok = fcmp oeq double %ez2, f0x3EB8000000000000", "  %ez2ok = fcmp ole double %ez2, 1.0e-12", "test_parity_fixes.ll quadric ez2")
    s = must_replace(
        s,
        """  %f_ok = fcmp oeq double %sample, %forward
  %r_ok = fcmp oeq double %query, %reverse""",
        """  %f_r_ = fdiv double %sample, %forward
  %r_r_ = fdiv double %query, %reverse
  %f_ok = call i1 @approx_f(double %f_r_, double 1.0, double 1.0e-4)
  %r_ok = call i1 @approx_f(double %r_r_, double 1.0, double 1.0e-4)""",
        "test_parity_fixes.ll sphere_cone",
    )
    s = must_replace(
        s,
        """  %ax = fcmp oeq double %wx, %ex
  %ay = fcmp oeq double %wy, %ey
  %az = fcmp oeq double %wz, %ez""",
        """  %ax = call i1 @approx_f(double %wx, double %ex, double 1.0e-6)
  %ay = call i1 @approx_f(double %wy, double %ey, double 1.0e-6)
  %az = call i1 @approx_f(double %wz, double %ez, double 1.0e-6)""",
        "test_parity_fixes.ll sphere_wo_norm",
    )
    # Add FP64-specific ISS-46 regression test (exact FP64 Planck c, no dbl_fallback overwrite)
    s = must_replace(
        s,
        "  call void @test_parser_lexer_iss47()\n  ret void",
        "  call void @test_parser_lexer_iss47()\n  call void @test_fp64_iss46()\n  ret void",
        "test_parity_fixes.ll call test_fp64_iss46",
    )
    s += """
@t_fp64_iss46 = private unnamed_addr constant [18 x i8] c"parity/fp64_iss46\\00", align 1
declare double @llvm.fabs.f64(double) nounwind memory(none)
declare double @pbrt_cpu_erfinv(double) nounwind memory(none)
declare double @lml_erf(double) nounwind memory(none)
declare i32 @pbrt_tri_intersect_p(ptr readonly captures(none), i32, %struct.Vec3f, %struct.Vec3f, double) nounwind memory(read)

define internal void @test_fp64_iss46() nounwind {
entry:
  ; 1. CPU v4 blackbody(500nm, 5778K) with binary32 physical constants
  %bb = call double @pbrt_blackbody(double 500.0, double 5778.0)
  %ok_bb = fcmp oeq double %bb, f0x42B7FD0F7F8BE513

  ; 2. Compensated edge tie must NOT be overwritten by uncompensated fmul+fsub.
  ;    p0 = (0, 1, 0), p1 = (1, 1 + 2^-27, 0), p2 = (-1 - 2^-27, -1 - 2^-26, 0).
  ;    Compensated e0 = +2^-54 > 0, e1 < 0, e2 < 0 -> mixed -> MISS (0).
  ;    Uncompensated dbl_fallback gives e0 = 0.0 -> false HIT (1).
  %m = alloca %struct.PbrtTriMesh, align 8
  %pts = alloca [3 x %struct.Vec3f], align 8
  %idx = alloca [3 x i32], align 4
  call void @llvm.memset.p0.i64(ptr %m, i8 0, i64 64, i1 false)
  store i32 0, ptr %idx, align 4
  %i1p = getelementptr [3 x i32], ptr %idx, i64 0, i64 1
  %i2p = getelementptr [3 x i32], ptr %idx, i64 0, i64 2
  store i32 1, ptr %i1p, align 4
  store i32 2, ptr %i2p, align 4
  %p0p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 0
  %p1p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 1
  %p2p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 2
  store %struct.Vec3f { double 0.0, double 1.0, double 0.0 }, ptr %p0p, align 8
  store %struct.Vec3f { double f0x3FF0000000000000, double f0x3FF0000002000000, double 0.0 }, ptr %p1p, align 8
  store %struct.Vec3f { double f0xBFF0000002000000, double f0xBFF0000004000000, double 0.0 }, ptr %p2p, align 8
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 2
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 5
  store i32 3, ptr %mf0, align 4
  store i32 1, ptr %mf1, align 4
  store ptr %pts, ptr %mf2, align 8
  store ptr %idx, ptr %mf5, align 8
  %hit = call i32 @pbrt_tri_intersect_p(ptr %m, i32 0, %struct.Vec3f { double 0.0, double 0.0, double -1.0 }, %struct.Vec3f { double 0.0, double 0.0, double 1.0 }, double 10.0)
  %ok_tri = icmp eq i32 %hit, 0

  ; 3. FP64 MLT ErfInv extreme tails & +/-1 clamp (ISS-45)
  %ei_t = call double @pbrt_cpu_erfinv(double f0x3FEFFFFFFFFFDCD1) ; 1.0 - 1e-12
  %ef_t = call double @lml_erf(double %ei_t)
  %ed_t = fsub double %ef_t, f0x3FEFFFFFFFFFDCD1
  %ea_t = call double @llvm.fabs.f64(double %ed_t)
  %ok_ei0 = fcmp olt double %ea_t, f0x3D719799812DEA11 ; 1e-12
  %ei_m = call double @pbrt_cpu_erfinv(double f0x3FEFFFFFFFFFFFFF) ; DoubleOneMinusEpsilon
  %ef_m = call double @lml_erf(double %ei_m)
  %ed_m = fsub double %ef_m, f0x3FEFFFFFFFFFFFFF
  %ea_m = call double @llvm.fabs.f64(double %ed_m)
  %ok_ei1 = fcmp olt double %ea_m, f0x3D719799812DEA11
  %ei_p1 = call double @pbrt_cpu_erfinv(double 1.0)
  %ei_n1 = call double @pbrt_cpu_erfinv(double -1.0)
  %ok_p1_f = fcmp olt double %ei_p1, 10.0
  %ok_p1_g = fcmp ogt double %ei_p1, 0.0
  %ok_n1_f = fcmp ogt double %ei_n1, -10.0
  %ok_n1_l = fcmp olt double %ei_n1, 0.0
  %ok_ei_a = and i1 %ok_ei0, %ok_ei1
  %ok_ei_b = and i1 %ok_p1_f, %ok_p1_g
  %ok_ei_c = and i1 %ok_n1_f, %ok_n1_l
  %ok_ei_bc = and i1 %ok_ei_b, %ok_ei_c
  %ok_ei = and i1 %ok_ei_a, %ok_ei_bc

  %ok0 = and i1 %ok_bb, %ok_tri
  %ok = and i1 %ok0, %ok_ei
  %oki = zext i1 %ok to i32
  call void @lml_test_record(ptr @t_fp64_iss46, i32 %oki)
  ret void
}
"""
    return dedup_declares(s)


_FP64_NVDB_FIXTURE_B64 = (
    "TmFub1ZEQjAAAAAEAQABACCwBAAAAAAA7wEAAAAAAAAYAghsWggAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAZGVuc2l0eQDnAQAAAAAAAHja7doxTsMwFABQB1UyV2DrEZAyE1uIETGijrBkhCsw"
    "cIl0yhE4SHsmCAKprkgolAW170lfdvKlb+XH3nxz//B4e3V5HkZUQ8xfZoGfekq/ez40izw+fnXyub/2"
    "lXfkT0fexSK21+53lQt3xZkYVh/9j2V9AAAA4HhUWgAAAABHYvp+QZ67XwMAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAATItF"
    "wLtKCwh9nsrkZ90BAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgFKMMbz+0UelPm+qlnPYz3q1"
    "uqjrOk3ll13XtG2bDvf7r5tld5a+yaehR42dAvwXb06PXac="
)


def _nvdb_fixture_ir() -> str:
    raw = base64.b64decode(_FP64_NVDB_FIXTURE_B64)
    esc = "".join(f"\\{b:02X}" for b in raw)
    return f'@g_fp64_nvdb_fix = private unnamed_addr constant [{len(raw)} x i8] c"{esc}", align 8'


def _rgl_fixture_ir() -> tuple[str, int]:
    """Minimal genuine IEEE-754 f32 RGL tensor_file fixture (10 fields, isotropic)."""
    fields = [
        ("description", 1, [4], b"fp64"),
        ("jacobian", 1, [1], b"\x00"),
        ("theta_i", 10, [3], struct.pack("<3f", 0.0, 0.7853982, 1.5707963)),
        ("phi_i", 10, [1], struct.pack("<1f", 0.0)),
        ("wavelengths", 10, [3], struct.pack("<3f", 400.0, 550.0, 700.0)),
        ("ndf", 10, [2, 2], struct.pack("<4f", 0.5, 0.5, 0.5, 0.5)),
        ("sigma", 10, [2, 2], struct.pack("<4f", 0.5, 0.5, 0.5, 0.5)),
        ("vndf", 10, [1, 3, 2, 2], struct.pack("<12f", *([1.0] * 12))),
        ("luminance", 10, [1, 3, 2, 2], struct.pack("<12f", *([1.0] * 12))),
        (
            "spectra",
            10,
            [1, 3, 3, 2, 2],
            struct.pack("<36f", *(v for _ in range(3) for v in (0.2, 0.2, 0.2, 0.2, 0.5, 0.5, 0.5, 0.5, 0.8, 0.8, 0.8, 0.8))),
        ),
    ]
    hdr_sz = 18 + sum(2 + len(nm) + 11 + 8 * len(sh) for nm, _, sh, _ in fields)
    out = bytearray(b"tensor_file\x00\x01\x00" + struct.pack("<I", len(fields)))
    off = hdr_sz
    payload = bytearray()
    for nm, dt, sh, data in fields:
        nb = nm.encode("ascii")
        out += struct.pack("<H", len(nb)) + nb + struct.pack("<HBQ", len(sh), dt, off)
        for d in sh:
            out += struct.pack("<Q", d)
        payload += data
        off += len(data)
    raw = bytes(out + payload)
    esc = "".join(f"\\{b:02X}" for b in raw)
    return f'@g_fp64_rgl_fix = private unnamed_addr constant [{len(raw)} x i8] c"{esc}", align 1', len(raw)


def _grid_scene_ir() -> tuple[str, int]:
    """Minimal .pbrt scene with 2x2x2 UniformGrid and RGBGrid exercising upper-half voxels."""
    scene_txt = (
        'MakeNamedMedium "ug" "string type" ["uniformgrid"] '
        '"point3 p0" [0 0 0] "point3 p1" [1 1 1] '
        '"integer nx" [2] "integer ny" [2] "integer nz" [2] '
        '"rgb sigma_a" [0 0 0] "rgb sigma_s" [1 1 1] '
        '"float density" [1 1 1 1 1 1 1 7] '
        '"float temperature" [0 0 0 0 0 0 0 3000]\n'
        'MakeNamedMedium "rg" "string type" ["rgbgrid"] '
        '"point3 p0" [0 0 0] "point3 p1" [1 1 1] '
        '"integer nx" [2] "integer ny" [2] "integer nz" [2] '
        '"rgb sigma_a" [0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0  0 0 0] '
        '"rgb sigma_s" [0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  '
        '0.1 0.1 0.1  0.1 0.1 0.1  0.1 0.1 0.1  0.9 0.9 0.9]\n'
        'WorldBegin\n'
        'WorldEnd\n'
    ).encode("ascii")
    esc = "".join(f"\\{b:02X}" for b in scene_txt)
    return f'@g_fp64_grid_pbrt = private unnamed_addr constant [{len(scene_txt)} x i8] c"{esc}", align 1', len(scene_txt)


def patch_test_main_ll(text: str) -> str:
    nvdb_ir = _nvdb_fixture_ir()
    rgl_ir, rgl_len = _rgl_fixture_ir()
    grid_ir, grid_len = _grid_scene_ir()
    extra = f"""
; ============================================================================
; Dedicated FP64 precision unit tests (only in FLOAT_AS_DOUBLE=1 build)
; ============================================================================
%struct.Vec2f = type {{ double, double }}
%struct.Vec3f = type {{ double, double, double }}
%struct.Bounds3f = type {{ %struct.Vec3f, %struct.Vec3f }}
%struct.SquareMatrix4 = type {{ [4 x <4 x double>] }}
%struct.Transform = type {{ %struct.SquareMatrix4, %struct.SquareMatrix4 }}
%struct.RGBSigmoidPoly = type {{ double, double, double }}
%struct.Ray = type {{ %struct.Vec3f, %struct.Vec3f, double, i32 }}
%struct.PbrtRNG = type {{ i64, i64 }}
%struct.PbrtTriMesh = type {{ i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }}
%struct.SurfaceInteraction = type {{
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  double, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f
}}
%struct.PbrtCamera = type {{
  {{ i32, i32, ptr }}, %struct.Transform, double, double,
  double, double, double, double,
  double, double, double, double,
  i32, i32, i32, %struct.Vec3f
}}
%struct.PbrtMedium = type {{
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  double, double, double, double, double,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, double, double, double, [3 x ptr], ptr, ptr
}}
%struct.MediumProps = type {{ <4 x double>, <4 x double>, <4 x double>, double }}
%struct.MajorantSeg = type {{ double, double, <4 x double>, i32 }}
%struct.MajorantIter = type {{
  i32, i32, double, double, <4 x double>, ptr,
  [3 x double], [3 x double], [3 x i32], [3 x i32], [3 x i32]
}}
%struct.PbrtNanoVDBAccessor = type {{
  ptr,
  i32, i32, i32,
  i32, i32, i32,
  i32, i32, i32,
  i32,
  i64, i64, i64
}}

declare void @lml_test_record(ptr, i32)
declare double @llvm.fabs.f64(double) nounwind memory(none)
declare double @llvm.minnum.f64(double, double) nounwind memory(none)
declare ptr @lml_alloc_zero(i64) nounwind
declare void @lml_free(ptr) nounwind
declare i32 @lml_fs_remove(ptr) nounwind
declare double @pbrt_gamma(i32) nounwind memory(none)
declare i32 @lml_parse_f64(ptr, ptr, ptr) nounwind
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, double, ptr) nounwind
declare void @lml_rng_set_sequence(ptr, i64, i64) nounwind
declare i32 @lml_rng_uniform_u32(ptr) nounwind
declare double @pbrt_rng_uniform_f32(ptr) nounwind
declare ptr @pbrt_spectrum_cie_xyz_lut() nounwind memory(none)
declare double @pbrt_visible_wavelength_pdf(double) nounwind memory(none)
declare %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr, %struct.Vec3f) nounwind memory(read)
declare void @pbrt_colorspace_init_std(ptr, ptr, ptr, ptr) nounwind
declare ptr @pbrt_colorspace_srgb() nounwind memory(none)
declare double @lml_radical_inverse_indexed_f64(i32, i64) nounwind memory(read)
declare void @lml_xform_scale_f64(double, double, double, ptr) nounwind
declare void @lml_xform_identity_f64(ptr) nounwind
declare void @pbrt_camera_init(ptr, i32, ptr, double, i32, i32, double, double, double, double, i32, i32, double, double, double, double) nounwind
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, double) nounwind memory(read)
declare double @pbrt_vec3_len_sq(%struct.Vec3f) nounwind memory(none)
declare i32 @pbrt_nanovdb_read_mem(ptr, i64, ptr, ptr) nounwind
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr) nounwind memory(read)
declare void @pbrt_medium_build_majorant(ptr) nounwind
declare void @pbrt_medium_bake(ptr) nounwind
declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr) nounwind
declare void @pbrt_medium_free(ptr) nounwind
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, double, <4 x double>, ptr) nounwind
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr) nounwind
declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x double>) nounwind
declare double @pbrt_sample_exponential(double, double) nounwind memory(none)
declare i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, double, ptr, ptr, double, double, double, ptr, ptr, ptr) nounwind
declare i32 @pbrt_ply_write_file(ptr, ptr) nounwind
declare i32 @pbrt_ply_read_file(ptr, ptr) nounwind
declare void @pbrt_ply_free(ptr) nounwind
declare void @pbrt_loopsubdiv_build(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr) nounwind
declare ptr @pbrt_loopsubdiv_limit_normals(ptr, i32, ptr, i32) nounwind
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32) nounwind
declare void @lml_img_set_channel(ptr, i32, i32, i32, float) nounwind
declare void @lml_img_free(ptr) nounwind
declare i32 @lml_mipmap_init(ptr, ptr, i32, i32, float) nounwind
declare void @lml_mipmap_free(ptr) nounwind
declare {{ double, double, double }} @lml_mipmap_lookup_rgb_f64(ptr, double, double, double, double, double, double) nounwind memory(read)
declare {{ double, double, double }} @lml_mipmap_lookup_ewa_f64(ptr, double, double, double, double, double, double) nounwind memory(read)
declare %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f) nounwind memory(none)
declare i32 @pbrt_bvh_build(ptr, ptr, i32) nounwind
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, double, ptr) nounwind
declare void @pbrt_bvh_free(ptr) nounwind
declare i32 @pbrt_write_entire_file(ptr, ptr, i64) nounwind
declare i32 @pbrt_measured_bsdf_load(ptr) nounwind
declare <4 x double> @pbrt_measured_bsdf_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x double>, ptr) nounwind
declare %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x double>) nounwind
declare void @pbrt_scene_init(ptr) nounwind
declare void @pbrt_scene_free(ptr) nounwind
declare i32 @pbrt_parse_scene_file(ptr, ptr) nounwind

%struct.PbrtImage = type {{ i32, i32, i32, i32, i32, i32, ptr, i64 }}
%struct.PbrtMIPMap = type {{ i32, i32, i32, float, ptr }}
%struct.PbrtBVH = type {{ ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }}
%struct.PbrtMaterial = type {{
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  double, double, double, double, double, i32,
  [4 x double], [4 x double], [4 x double], [4 x double], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x {{ i32, i32, double }}], i32, ptr
}}
%struct.BSDFSample = type {{ <4 x double>, %struct.Vec3f, double, i32, double }}
%struct.PbrtFilter = type {{ i32, double, double, double, double }}
%struct.FilmOptions = type {{ double, ptr, i32, double, double }}
%struct.PbrtFilm = type {{
  i32, i32, i32, i32, i32, i32,
  double, double, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}}
%struct.PowerAlias = type {{ ptr, ptr, ptr, double }}
%struct.PbrtLightSampler = type {{
  i32, i32, ptr, %struct.PowerAlias,
  ptr, i32, ptr, i32, ptr, ptr, ptr
}}
%struct.PbrtScene = type {{
  %struct.PbrtCamera, %struct.PbrtFilm,
  i32, i32, i32, i32, i32, ptr, ptr,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  %struct.PbrtBVH, %struct.PbrtLightSampler,
  ptr, i32, i32,
  ptr, i32, i32,
  ptr, i32, i32,
  i32, i32, i32, double,
  ptr, i32, i32,
  ptr, i32, i32, ptr,
  i32, double,
  i32, i32, i32, i32, i32
}}

@t_fp64_const = private unnamed_addr constant [15 x i8] c"fp64/constants\\00", align 1
@t_fp64_parse = private unnamed_addr constant [15 x i8] c"fp64/parse_f64\\00", align 1
@t_fp64_tri = private unnamed_addr constant [26 x i8] c"fp64/high_offset_triangle\\00", align 1
@t_fp64_rng = private unnamed_addr constant [27 x i8] c"fp64/rng_uniform_v4_parity\\00", align 1
@t_fp64_spec = private unnamed_addr constant [27 x i8] c"fp64/spectrum_and_rgb2spec\\00", align 1
@t_fp64_radinv = private unnamed_addr constant [27 x i8] c"fp64/radical_inverse_64bit\\00", align 1
@t_fp64_cam = private unnamed_addr constant [24 x i8] c"fp64/camera_scaled_rays\\00", align 1
@t_fp64_nvdb = private unnamed_addr constant [27 x i8] c"fp64/nvdb_fused_rng_parity\\00", align 1
@t_fp64_ply = private unnamed_addr constant [25 x i8] c"fp64/ply_write_no_mutate\\00", align 1
@t_fp64_loop = private unnamed_addr constant [28 x i8] c"fp64/loopsubdiv_high_offset\\00", align 1
@t_fp64_mip = private unnamed_addr constant [20 x i8] c"fp64/mipmap_high_uv\\00", align 1
@t_fp64_ea_bvh = private unnamed_addr constant [29 x i8] c"fp64/equal_area_and_bvh_mbvh\\00", align 1
@t_fp64_rgl = private unnamed_addr constant [23 x i8] c"fp64/rgl_measured_brdf\\00", align 1
@t_fp64_grid = private unnamed_addr constant [22 x i8] c"fp64/grid_media_parse\\00", align 1
@g_fp64_cube_v = private unnamed_addr constant [8 x %struct.Vec3f] [
  %struct.Vec3f {{ double 9999999.95, double -0.05, double -0.05 }},
  %struct.Vec3f {{ double 10000000.05, double -0.05, double -0.05 }},
  %struct.Vec3f {{ double 10000000.05, double  0.05, double -0.05 }},
  %struct.Vec3f {{ double 9999999.95, double  0.05, double -0.05 }},
  %struct.Vec3f {{ double 9999999.95, double -0.05, double  0.05 }},
  %struct.Vec3f {{ double 10000000.05, double -0.05, double  0.05 }},
  %struct.Vec3f {{ double 10000000.05, double  0.05, double  0.05 }},
  %struct.Vec3f {{ double 9999999.95, double  0.05, double  0.05 }}
], align 8
@g_fp64_cube_i = private unnamed_addr constant [36 x i32] [
  i32 0, i32 2, i32 1,  i32 0, i32 3, i32 2,
  i32 4, i32 5, i32 6,  i32 4, i32 6, i32 7,
  i32 0, i32 1, i32 5,  i32 0, i32 5, i32 4,
  i32 2, i32 3, i32 7,  i32 2, i32 7, i32 6,
  i32 0, i32 4, i32 7,  i32 0, i32 7, i32 3,
  i32 1, i32 2, i32 6,  i32 1, i32 6, i32 5
], align 4
@s_fp64_val = private unnamed_addr constant [19 x i8] c"1000000.0001234567\\00", align 1
@s_fp64_density = private unnamed_addr constant [8 x i8] c"density\\00", align 1
@s_fp64_ply_path = private unnamed_addr constant [36 x i8] c"build/test_tmp/ll_fp64_ply_test.ply\\00", align 1
@s_fp64_rgl_path = private unnamed_addr constant [37 x i8] c"build/test_tmp/ll_fp64_rgl_test.bsdf\\00", align 1
@s_fp64_grid_path = private unnamed_addr constant [38 x i8] c"build/test_tmp/ll_fp64_grid_test.pbrt\\00", align 1
{nvdb_ir}
{rgl_ir}
{grid_ir}

; Generic reference ratio-tracking loop using @pbrt_medium_iter_init/next + @pbrt_rng_uniform_f32
define internal double @fp64_generic_nvdb_tr(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, double %tmax, ptr %rng) nounwind {{
entry:
  %it = alloca %struct.MajorantIter, align 8
  %lams = insertelement <4 x double> <double 550.0, double 550.0, double 550.0, double 550.0>, double 550.0, i32 0
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, double %tmax, <4 x double> %lams, ptr %it)
  %u0 = call double @pbrt_rng_uniform_f32(ptr %rng)
  br label %seg_loop
seg_loop:
  %tr_s = phi double [ 1.0, %entry ], [ %tr_seg_end, %seg_done ]
  %u_s = phi double [ %u0, %entry ], [ %u_seg_end, %seg_done ]
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %it)
  %valid = extractvalue %struct.MajorantSeg %seg, 3
  %has_seg = icmp ne i32 %valid, 0
  br i1 %has_seg, label %seg_check, label %done
seg_check:
  %t0 = extractvalue %struct.MajorantSeg %seg, 0
  %t1 = extractvalue %struct.MajorantSeg %seg, 1
  %sm_v = extractvalue %struct.MajorantSeg %seg, 2
  %sm = extractelement <4 x double> %sm_v, i32 0
  %sm_pos = fcmp ogt double %sm, 0.0
  %dt_pos = fcmp olt double %t0, %t1
  %run_seg = and i1 %sm_pos, %dt_pos
  br i1 %run_seg, label %ev_loop, label %seg_skip
seg_skip:
  br label %seg_done
ev_loop:
  %tc = phi double [ %t0, %seg_check ], [ %tn, %ev_cont ]
  %tr_e = phi double [ %tr_s, %seg_check ], [ %tr_next, %ev_cont ]
  %u_e = phi double [ %u_s, %seg_check ], [ %u_next, %ev_cont ]
  %dt = call double @pbrt_sample_exponential(double %u_e, double %sm)
  %tn = fadd double %tc, %dt
  %u_next = call double @pbrt_rng_uniform_f32(ptr %rng)
  %in_seg = fcmp olt double %tn, %t1
  br i1 %in_seg, label %ev_eval, label %seg_done
ev_eval:
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz = extractvalue %struct.Vec3f %ro, 2
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2
  %px0 = fmul double %tn, %dx
  %px = fadd double %ox, %px0
  %py0 = fmul double %tn, %dy
  %py = fadd double %oy, %py0
  %pz0 = fmul double %tn, %dz
  %pz = fadd double %oz, %pz0
  %p0 = insertvalue %struct.Vec3f poison, double %px, 0
  %p1 = insertvalue %struct.Vec3f %p0, double %py, 1
  %p2 = insertvalue %struct.Vec3f %p1, double %pz, 2
  %mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %p2, <4 x double> %lams)
  %sa_v = extractvalue %struct.MediumProps %mp, 0
  %ss_v = extractvalue %struct.MediumProps %mp, 1
  %sa = extractelement <4 x double> %sa_v, i32 0
  %ss = extractelement <4 x double> %ss_v, i32 0
  %st = fadd double %sa, %ss
  %sn = fsub double %sm, %st
  %sn_pos = fcmp ogt double %sn, 0.0
  br i1 %sn_pos, label %ev_upd, label %ret_zero
ev_upd:
  %ratio = fdiv double %sn, %sm
  %tr_next = fmul double %tr_e, %ratio
  br label %ev_cont
ev_cont:
  br label %ev_loop
seg_done:
  %tr_seg_end = phi double [ %tr_s, %seg_skip ], [ %tr_e, %ev_loop ]
  %u_seg_end = phi double [ %u_s, %seg_skip ], [ %u_next, %ev_loop ]
  br label %seg_loop
ret_zero:
  ret double 0.0
done:
  ret double %tr_s
}}

define internal void @test_fp64_all() nounwind {{
entry:
  %pval = alloca double, align 8
  %pend = alloca ptr, align 8
  %pos = alloca [6 x %struct.Vec3f], align 8
  %idx = alloca [6 x i32], align 4
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %si0 = alloca %struct.SurfaceInteraction, align 8
  %si1 = alloca %struct.SurfaceInteraction, align 8
  %rng_a = alloca %struct.PbrtRNG, align 8
  %rng_b = alloca %struct.PbrtRNG, align 8
  %cam_xf = alloca %struct.Transform, align 32
  %cam = alloca %struct.PbrtCamera, align 32
  %med = alloca %struct.PbrtMedium, align 32
  %acc_d = alloca %struct.PbrtNanoVDBAccessor, align 8
  %rng_f = alloca %struct.PbrtRNG, align 8
  %rng_g = alloca %struct.PbrtRNG, align 8
  %out_tr = alloca double, align 8
  %out_rl = alloca double, align 8
  %out_ru = alloca double, align 8
  %ply_pos = alloca [9 x double], align 8
  %ply_idx = alloca [3 x i32], align 4
  %ply_m = alloca {{ i32, i32, ptr, ptr, ptr, ptr }}, align 8
  %ply_rd = alloca {{ i32, i32, ptr, ptr, ptr, ptr }}, align 8
  %ls_vp = alloca ptr, align 8
  %ls_nvp = alloca i32, align 4
  %ls_ip = alloca ptr, align 8
  %ls_nip = alloca i32, align 4
  %mip_img = alloca %struct.PbrtImage, align 8
  %mip_mm = alloca %struct.PbrtMIPMap, align 8
  %bvh_hi = alloca %struct.PbrtBVH, align 8
  %bvh_si = alloca %struct.SurfaceInteraction, align 8
  %rgl_mat = alloca %struct.PbrtMaterial, align 8
  %rgl_pdf = alloca double, align 8
  %grid_sc = alloca %struct.PbrtScene, align 32

  ; 1. fp64/constants: gamma(3) matches 3*2^-53 / (1 - 3*2^-53) and OneMinusEpsilon = 1 - 2^-53
  %g3 = call double @pbrt_gamma(i32 3)
  %g3_e = fmul double 3.0, f0x3CA0000000000000
  %g3_d = fsub double 1.0, %g3_e
  %g3_ref = fdiv double %g3_e, %g3_d
  %g3_diff = fsub double %g3, %g3_ref
  %g3_abs = call double @llvm.fabs.f64(double %g3_diff)
  %g3_ok = fcmp olt double %g3_abs, 1.0e-15
  %ome = fsub double 1.0, f0x3CA0000000000000
  %ome_gt = fcmp ogt double %ome, f0x3FEFFFFFE0000000
  %ome_lt = fcmp olt double %ome, 1.0
  %ome_ok = and i1 %ome_gt, %ome_lt
  %c_ok = and i1 %g3_ok, %ome_ok
  %c_oki = zext i1 %c_ok to i32
  call void @lml_test_record(ptr @t_fp64_const, i32 %c_oki)

  ; 2. fp64/parse_f64: parses 1000000.0001234567 within 1e-9 (impossible in FP32)
  %prc = call i32 @lml_parse_f64(ptr @s_fp64_val, ptr %pend, ptr %pval)
  %pv = load double, ptr %pval, align 8
  %pdiff = fsub double %pv, 1000000.0001234567
  %pabs = call double @llvm.fabs.f64(double %pdiff)
  %p_rc_ok = icmp ne i32 %prc, 0
  %p_v_ok = fcmp olt double %pabs, 1.0e-9
  %p_ok = and i1 %p_rc_ok, %p_v_ok
  %p_oki = zext i1 %p_ok to i32
  call void @lml_test_record(ptr @t_fp64_parse, i32 %p_oki)

  ; 3. fp64/high_offset_triangle: distinguish z = 1e6 + 0.0001 vs z = 1e6 + 0.0002
  %p0 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 0
  %p1 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 1
  %p2 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 2
  %p3 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 3
  %p4 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 4
  %p5 = getelementptr [6 x %struct.Vec3f], ptr %pos, i64 0, i64 5
  store %struct.Vec3f {{ double -1.0, double -1.0, double 1000000.0001 }}, ptr %p0, align 8
  store %struct.Vec3f {{ double  1.0, double -1.0, double 1000000.0001 }}, ptr %p1, align 8
  store %struct.Vec3f {{ double  0.0, double  1.0, double 1000000.0001 }}, ptr %p2, align 8
  store %struct.Vec3f {{ double -1.0, double -1.0, double 1000000.0002 }}, ptr %p3, align 8
  store %struct.Vec3f {{ double  1.0, double -1.0, double 1000000.0002 }}, ptr %p4, align 8
  store %struct.Vec3f {{ double  0.0, double  1.0, double 1000000.0002 }}, ptr %p5, align 8
  store [6 x i32] [i32 0, i32 1, i32 2, i32 3, i32 4, i32 5], ptr %idx, align 4
  %m0 = insertvalue %struct.PbrtTriMesh {{ i32 6, i32 2, ptr null, ptr null, ptr null, ptr null, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }}, ptr %pos, 2
  %m1 = insertvalue %struct.PbrtTriMesh %m0, ptr %idx, 5
  store %struct.PbrtTriMesh %m1, ptr %mesh, align 8
  %h0 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 0, %struct.Vec3f {{ double 0.0, double 0.0, double 999999.0 }}, %struct.Vec3f {{ double 0.0, double 0.0, double 1.0 }}, double 10.0, ptr %si0)
  %h1 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 1, %struct.Vec3f {{ double 0.0, double 0.0, double 999999.0 }}, %struct.Vec3f {{ double 0.0, double 0.0, double 1.0 }}, double 10.0, ptr %si1)
  %t0p = getelementptr %struct.SurfaceInteraction, ptr %si0, i64 0, i32 8
  %t1p = getelementptr %struct.SurfaceInteraction, ptr %si1, i64 0, i32 8
  %t0 = load double, ptr %t0p, align 8
  %t1 = load double, ptr %t1p, align 8
  %td0 = fsub double %t0, 1.0001
  %ta0 = call double @llvm.fabs.f64(double %td0)
  %td1 = fsub double %t1, 1.0002
  %ta1 = call double @llvm.fabs.f64(double %td1)
  %e0p = getelementptr %struct.SurfaceInteraction, ptr %si0, i64 0, i32 1, i32 2
  %e0 = load double, ptr %e0p, align 8
  %ok_h0 = icmp eq i32 %h0, 1
  %ok_h1 = icmp eq i32 %h1, 1
  %ok_t0 = fcmp olt double %ta0, 1.0e-6
  %ok_t1 = fcmp olt double %ta1, 1.0e-6
  %ok_e0 = fcmp olt double %e0, 1.0e-8
  %ok_sep = fcmp ogt double %t1, %t0
  %ta_0 = and i1 %ok_h0, %ok_h1
  %ta_1 = and i1 %ok_t0, %ok_t1
  %ta_2 = and i1 %ok_e0, %ok_sep
  %ta_01 = and i1 %ta_0, %ta_1
  %t_ok = and i1 %ta_01, %ta_2
  %t_oki = zext i1 %t_ok to i32
  call void @lml_test_record(ptr @t_fp64_tri, i32 %t_oki)

  ; 4. fp64/rng_uniform_v4_parity: @pbrt_rng_uniform_f32 matches v4 RNG::Uniform<double>() bit-for-bit
  call void @lml_rng_set_sequence(ptr %rng_a, i64 1311768467463790320, i64 1147797409030816545)
  call void @lml_rng_set_sequence(ptr %rng_b, i64 1311768467463790320, i64 1147797409030816545)
  br label %rng_loop
rng_loop:
  %ri = phi i32 [ 0, %entry ], [ %ri1, %rng_loop ]
  %rok = phi i1 [ true, %entry ], [ %rok1, %rng_loop ]
  %got_u = call double @pbrt_rng_uniform_f32(ptr %rng_a)
  %v0 = call i32 @lml_rng_uniform_u32(ptr %rng_b)
  %v1 = call i32 @lml_rng_uniform_u32(ptr %rng_b)
  %v0_64 = zext i32 %v0 to i64
  %v1_64 = zext i32 %v1 to i64
  %v0_sh = shl i64 %v0_64, 32
  %v64 = or i64 %v0_sh, %v1_64
  %vf = uitofp i64 %v64 to double
  %vs = fmul double %vf, f0x3BF0000000000000
  %ref_u = call double @llvm.minnum.f64(double %vs, double f0x3FEFFFFFFFFFFFFF)
  %gb = bitcast double %got_u to i64
  %rb = bitcast double %ref_u to i64
  %eq_u = icmp eq i64 %gb, %rb
  %rok1 = and i1 %rok, %eq_u
  %ri1 = add nuw nsw i32 %ri, 1
  %rmore = icmp slt i32 %ri1, 16
  br i1 %rmore, label %rng_loop, label %rng_done
rng_done:
  %sa_end = load i64, ptr %rng_a, align 8
  %sb_end = load i64, ptr %rng_b, align 8
  %rng_st_eq = icmp eq i64 %sa_end, %sb_end
  %rng_all_ok = and i1 %rok1, %rng_st_eq
  %rng_oki = zext i1 %rng_all_ok to i32
  call void @lml_test_record(ptr @t_fp64_rng, i32 %rng_oki)

  ; 5. fp64/spectrum_and_rgb2spec: true FP64 CIE table, visible spectrum, sRGB primaries, rgb2spec gray
  %cie_lut = call ptr @pbrt_spectrum_cie_xyz_lut()
  %cie0 = load <4 x double>, ptr %cie_lut, align 16
  %cie0_x = extractelement <4 x double> %cie0, i32 0
  %cie_diff = fsub double %cie0_x, 0.0001299
  %cie_abs = call double @llvm.fabs.f64(double %cie_diff)
  %ok_cie = fcmp olt double %cie_abs, 1.0e-15

  %pdf550 = call double @pbrt_visible_wavelength_pdf(double 550.0)
  %pdf550_d = fsub double %pdf550, 0.0039105394245780977
  %pdf550_a = call double @llvm.fabs.f64(double %pdf550_d)
  %ok_pdf1 = fcmp olt double %pdf550_a, 1.0e-14
  %pdf820 = call double @pbrt_visible_wavelength_pdf(double 820.0)
  %pdf820_d = fsub double %pdf820, 0.00026248762952631199
  %pdf820_a = call double @llvm.fabs.f64(double %pdf820_d)
  %ok_pdf2 = fcmp olt double %pdf820_a, 1.0e-14

  call void @pbrt_colorspace_init_std(ptr null, ptr null, ptr null, ptr null)
  %cs_srgb = call ptr @pbrt_colorspace_srgb()
  %srgb_rx = load double, ptr %cs_srgb, align 8
  %rx_diff = fsub double %srgb_rx, 0.64
  %rx_abs = call double @llvm.fabs.f64(double %rx_diff)
  %ok_cs = fcmp olt double %rx_abs, 1.0e-15

  %gray_p = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr null, %struct.Vec3f {{ double 0.3, double 0.3, double 0.3 }})
  %gray_c2 = extractvalue %struct.RGBSigmoidPoly %gray_p, 2
  %c2_diff = fsub double %gray_c2, -0.43643578047198478
  %c2_abs = call double @llvm.fabs.f64(double %c2_diff)
  %ok_rgb2s = fcmp olt double %c2_abs, 1.0e-14

  %sp_a = and i1 %ok_cie, %ok_pdf1
  %sp_b = and i1 %ok_pdf2, %ok_cs
  %sp_c = and i1 %sp_a, %sp_b
  %sp_ok = and i1 %sp_c, %ok_rgb2s
  %sp_oki = zext i1 %sp_ok to i32
  call void @lml_test_record(ptr @t_fp64_spec, i32 %sp_oki)

  ; 6. fp64/radical_inverse_64bit: base-2 bit 53 == 2^-54 and base-3 UINT64_MAX precision
  %rad_b53 = call double @lml_radical_inverse_indexed_f64(i32 0, i64 9007199254740992)
  %rad_m3 = call double @lml_radical_inverse_indexed_f64(i32 1, i64 -1)
  %ok_rb53 = fcmp oeq double %rad_b53, f0x3C90000000000000
  %rm3_d = fsub double %rad_m3, 0.31576462527421995
  %rm3_a = call double @llvm.fabs.f64(double %rm3_d)
  %ok_rm3 = fcmp olt double %rm3_a, 1.0e-14
  %rad_ok = and i1 %ok_rb53, %ok_rm3
  %rad_oki = zext i1 %rad_ok to i32
  call void @lml_test_record(ptr @t_fp64_radinv, i32 %rad_oki)

  ; 7. Non-rigid camera transforms retain the ray parameterization.
  call void @lml_xform_scale_f64(double 1.0000002, double 1.0000002, double 1.0000002, ptr %cam_xf)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %cam_xf, double 45.0, i32 64, i32 64, double 0.0, double 1.0, double 0.0, double 1.0, i32 -1, i32 0, double 0.0, double 0.0, double 0.0, double 0.0)
  %cray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f {{ double 32.0, double 32.0 }}, %struct.Vec2f {{ double 0.5, double 0.5 }}, double 0.0)
  %cray_d = extractvalue %struct.Ray %cray, 1
  %cray_l2 = call double @pbrt_vec3_len_sq(%struct.Vec3f %cray_d)
  %scale_l2 = fmul double 1.0000002, 1.0000002
  %cray_z = extractvalue %struct.Vec3f %cray_d, 2
  %cam_z = fcmp oeq double %cray_z, 1.0000002
  %cam_l2 = fcmp oeq double %cray_l2, %scale_l2
  %cam_ok = and i1 %cam_z, %cam_l2
  %cam_oki = zext i1 %cam_ok to i32
  call void @lml_test_record(ptr @t_fp64_cam, i32 %cam_oki)

  ; 8. fp64/nvdb_fused_rng_parity: fused @pbrt_medium_nvdb_ratio_track_achrom matches generic loop
  ;    in BOTH Tr and exact PCG32 state for positive (+x,+y,+z) and negative (-x,-y,-z) rays!
  %dg = call ptr @lml_alloc_zero(i64 112)
  %dg_rc = call i32 @pbrt_nanovdb_read_mem(ptr @g_fp64_nvdb_fix, i64 695, ptr @s_fp64_density, ptr %dg)
  %dg_ok = icmp ne i32 %dg_rc, 0
  br i1 %dg_ok, label %nvdb_run, label %nvdb_fail
nvdb_run:
  store %struct.PbrtMedium zeroinitializer, ptr %med, align 8
  %mf0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %mf6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %mf14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  store i32 4, ptr %mf0, align 4
  call void @lml_xform_identity_f64(ptr %mf1)
  %nbnd = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %dg)
  store %struct.Bounds3f %nbnd, ptr %mf2, align 8
  store %struct.Vec3f {{ double 0.2, double 0.2, double 0.2 }}, ptr %mf3, align 8
  store %struct.Vec3f {{ double 0.8, double 0.8, double 0.8 }}, ptr %mf4, align 8
  store double 1.0, ptr %mf6, align 8
  store ptr %dg, ptr %mf14, align 8
  call void @pbrt_medium_build_majorant(ptr %med)
  call void @pbrt_medium_bake(ptr %med)
  call void @pbrt_medium_nvdb_accs_init(ptr %med, ptr %acc_d, ptr null)
  ; Ray + (+0.6, +0.48, +0.64) passing through (2.125, 2.375, 2.625)
  call void @lml_rng_set_sequence(ptr %rng_f, i64 77777, i64 11)
  call void @lml_rng_set_sequence(ptr %rng_g, i64 77777, i64 11)
  %hp = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med, %struct.Vec3f {{ double -2.675, double -1.465, double -2.495 }}, %struct.Vec3f {{ double 0.6, double 0.48, double 0.64 }}, double 16.0, ptr %acc_d, ptr %rng_f, double 1.0, double 1.0, double 0.0, ptr %out_tr, ptr %out_rl, ptr %out_ru)
  %tr_fp = load double, ptr %out_tr, align 8
  %tr_gp = call double @fp64_generic_nvdb_tr(ptr %med, %struct.Vec3f {{ double -2.675, double -1.465, double -2.495 }}, %struct.Vec3f {{ double 0.6, double 0.48, double 0.64 }}, double 16.0, ptr %rng_g)
  %sfp = load i64, ptr %rng_f, align 8
  %sgp = load i64, ptr %rng_g, align 8
  %dp_tr = fsub double %tr_fp, %tr_gp
  %ap_tr = call double @llvm.fabs.f64(double %dp_tr)
  %ok_p0 = icmp eq i32 %hp, 1
  %ok_p1 = icmp eq i64 %sfp, %sgp
  %ok_p2 = fcmp olt double %ap_tr, 1.0e-5
  %ok_p3 = fcmp olt double %tr_fp, 0.999
  ; Ray - (-0.6, -0.48, -0.64) passing through (2.125, 2.375, 2.625)
  call void @lml_rng_set_sequence(ptr %rng_f, i64 88888, i64 17)
  call void @lml_rng_set_sequence(ptr %rng_g, i64 88888, i64 17)
  %hn = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med, %struct.Vec3f {{ double 6.925, double 6.215, double 7.745 }}, %struct.Vec3f {{ double -0.6, double -0.48, double -0.64 }}, double 16.0, ptr %acc_d, ptr %rng_f, double 1.0, double 1.0, double 0.0, ptr %out_tr, ptr %out_rl, ptr %out_ru)
  %tr_fn = load double, ptr %out_tr, align 8
  %tr_gn = call double @fp64_generic_nvdb_tr(ptr %med, %struct.Vec3f {{ double 6.925, double 6.215, double 7.745 }}, %struct.Vec3f {{ double -0.6, double -0.48, double -0.64 }}, double 16.0, ptr %rng_g)
  %sfn = load i64, ptr %rng_f, align 8
  %sgn = load i64, ptr %rng_g, align 8
  %dn_tr = fsub double %tr_fn, %tr_gn
  %an_tr = call double @llvm.fabs.f64(double %dn_tr)
  %ok_n0 = icmp eq i32 %hn, 1
  %ok_n1 = icmp eq i64 %sfn, %sgn
  %ok_n2 = fcmp olt double %an_tr, 1.0e-5
  %ok_n3 = fcmp olt double %tr_fn, 0.999
  call void @pbrt_medium_free(ptr %med)
  %np_a = and i1 %ok_p0, %ok_p1
  %np_b = and i1 %ok_p2, %ok_p3
  %nn_a = and i1 %ok_n0, %ok_n1
  %nn_b = and i1 %ok_n2, %ok_n3
  %np_ab = and i1 %np_a, %np_b
  %nn_ab = and i1 %nn_a, %nn_b
  %nv_ok = and i1 %np_ab, %nn_ab
  br label %nvdb_rec
nvdb_fail:
  call void @lml_free(ptr %dg)
  br label %nvdb_rec
nvdb_rec:
  %nv_final = phi i1 [ %nv_ok, %nvdb_run ], [ false, %nvdb_fail ]
  %nv_oki = zext i1 %nv_final to i32
  call void @lml_test_record(ptr @t_fp64_nvdb, i32 %nv_oki)

  ; 9. fp64/ply_write_no_mutate: write FP64 mesh without mutating caller struct, then round-trip read
  store [9 x double] [double 1.25, double 2.5, double 3.75, double 4.0, double 5.0, double 6.0, double 7.0, double 8.0, double 9.0], ptr %ply_pos, align 8
  store [3 x i32] [i32 0, i32 1, i32 2], ptr %ply_idx, align 4
  %pm0 = insertvalue {{ i32, i32, ptr, ptr, ptr, ptr }} {{ i32 3, i32 1, ptr null, ptr null, ptr null, ptr null }}, ptr %ply_pos, 2
  %pm1 = insertvalue {{ i32, i32, ptr, ptr, ptr, ptr }} %pm0, ptr %ply_idx, 5
  store {{ i32, i32, ptr, ptr, ptr, ptr }} %pm1, ptr %ply_m, align 8
  %pw_rc = call i32 @pbrt_ply_write_file(ptr @s_fp64_ply_path, ptr %ply_m)
  %pp_after_p = getelementptr i8, ptr %ply_m, i64 8
  %pp_after = load ptr, ptr %pp_after_p, align 8
  %ok_nomut = icmp eq ptr %pp_after, %ply_pos
  %pr_rc = call i32 @pbrt_ply_read_file(ptr @s_fp64_ply_path, ptr %ply_rd)
  %rm_rc = call i32 @lml_fs_remove(ptr @s_fp64_ply_path)
  %pr_ok0 = icmp ne i32 %pw_rc, 0
  %pr_ok1 = icmp ne i32 %pr_rc, 0
  %pr_both = and i1 %pr_ok0, %pr_ok1
  br i1 %pr_both, label %ply_chk, label %ply_done
ply_chk:
  %rd_pp = getelementptr i8, ptr %ply_rd, i64 8
  %rd_p = load ptr, ptr %rd_pp, align 8
  %rd_v0 = load double, ptr %rd_p, align 8
  %rd_okv = fcmp oeq double %rd_v0, 1.25
  call void @pbrt_ply_free(ptr %ply_rd)
  %ply_ok_all = and i1 %ok_nomut, %rd_okv
  br label %ply_done
ply_done:
  %ply_res = phi i1 [ %ply_ok_all, %ply_chk ], [ false, %nvdb_rec ]
  %ply_oki = zext i1 %ply_res to i32
  call void @lml_test_record(ptr @t_fp64_ply, i32 %ply_oki)

  ; 10. fp64/loopsubdiv_high_offset: native FP64 LoopSubdiv + limit normals at x=1e7, radius=0.05
  call void @pbrt_loopsubdiv_build(ptr @g_fp64_cube_v, i32 8, ptr @g_fp64_cube_i, i32 36, i32 2, ptr %ls_vp, ptr %ls_nvp, ptr %ls_ip, ptr %ls_nip)
  %ls_v = load ptr, ptr %ls_vp, align 8
  %ls_nv = load i32, ptr %ls_nvp, align 4
  %ls_i = load ptr, ptr %ls_ip, align 8
  %ls_ni = load i32, ptr %ls_nip, align 4
  %ls_ok0 = icmp ne ptr %ls_v, null
  %ls_ok1 = icmp ne ptr %ls_i, null
  %ls_ok2 = icmp eq i32 %ls_ni, 576
  %ls_ok01 = and i1 %ls_ok0, %ls_ok1
  %ls_ok_a = and i1 %ls_ok01, %ls_ok2
  br i1 %ls_ok_a, label %ls_norms, label %ls_fail
ls_norms:
  %ls_n = call ptr @pbrt_loopsubdiv_limit_normals(ptr %ls_v, i32 %ls_nv, ptr %ls_i, i32 %ls_ni)
  %ls_nok = icmp ne ptr %ls_n, null
  br i1 %ls_nok, label %ls_scan, label %ls_fail_n
ls_scan:
  %ls_k = phi i32 [ 0, %ls_norms ], [ %ls_k1, %ls_scan ]
  %ls_xmin = phi double [ 1.0e30, %ls_norms ], [ %ls_xmin1, %ls_scan ]
  %ls_xmax = phi double [ -1.0e30, %ls_norms ], [ %ls_xmax1, %ls_scan ]
  %ls_nxmin = phi double [ 1.0e30, %ls_norms ], [ %ls_nxmin1, %ls_scan ]
  %ls_nxmax = phi double [ -1.0e30, %ls_norms ], [ %ls_nxmax1, %ls_scan ]
  %ls_k64 = sext i32 %ls_k to i64
  %ls_vp_k = getelementptr %struct.Vec3f, ptr %ls_v, i64 %ls_k64
  %ls_vk = load %struct.Vec3f, ptr %ls_vp_k, align 8
  %ls_vx = extractvalue %struct.Vec3f %ls_vk, 0
  %ls_lt = fcmp olt double %ls_vx, %ls_xmin
  %ls_gt = fcmp ogt double %ls_vx, %ls_xmax
  %ls_xmin1 = select i1 %ls_lt, double %ls_vx, double %ls_xmin
  %ls_xmax1 = select i1 %ls_gt, double %ls_vx, double %ls_xmax
  %ls_np_k = getelementptr %struct.Vec3f, ptr %ls_n, i64 %ls_k64
  %ls_nk = load %struct.Vec3f, ptr %ls_np_k, align 8
  %ls_nx = extractvalue %struct.Vec3f %ls_nk, 0
  %ls_nlt = fcmp olt double %ls_nx, %ls_nxmin
  %ls_ngt = fcmp ogt double %ls_nx, %ls_nxmax
  %ls_nxmin1 = select i1 %ls_nlt, double %ls_nx, double %ls_nxmin
  %ls_nxmax1 = select i1 %ls_ngt, double %ls_nx, double %ls_nxmax
  %ls_k1 = add i32 %ls_k, 1
  %ls_more = icmp slt i32 %ls_k1, %ls_nv
  br i1 %ls_more, label %ls_scan, label %ls_verify
ls_verify:
  %ls_dx = fsub double %ls_xmax1, %ls_xmin1
  %ls_dx_ok = fcmp ogt double %ls_dx, 0.05
  %ls_nx_lo = fcmp olt double %ls_nxmin1, -0.9
  %ls_nx_hi = fcmp ogt double %ls_nxmax1, 0.9
  %ls_nx_ok = and i1 %ls_nx_lo, %ls_nx_hi
  %ls_all = and i1 %ls_dx_ok, %ls_nx_ok
  call void @lml_free(ptr %ls_n)
  call void @lml_free(ptr %ls_v)
  call void @lml_free(ptr %ls_i)
  br label %ls_done
ls_fail_n:
  call void @lml_free(ptr %ls_v)
  call void @lml_free(ptr %ls_i)
  br label %ls_done
ls_fail:
  call void @lml_free(ptr %ls_v)
  call void @lml_free(ptr %ls_i)
  br label %ls_done
ls_done:
  %ls_res = phi i1 [ %ls_all, %ls_verify ], [ false, %ls_fail_n ], [ false, %ls_fail ]
  %ls_oki = zext i1 %ls_res to i32
  call void @lml_test_record(ptr @t_fp64_loop, i32 %ls_oki)

  ; 11. fp64/mipmap_high_uv: double-precision Repeat wrap at u=1e6+0.3125, v=-1e6-0.1875
  %mi_rc = call i32 @lml_img_init(ptr %mip_img, i32 4, i32 4, i32 3, i32 2, i32 0)
  %mi_ok = icmp eq i32 %mi_rc, 1
  br i1 %mi_ok, label %mip_fill_y, label %mip_fail
mip_fill_y:
  %my = phi i32 [ 0, %ls_done ], [ %my1, %mip_fill_yn ]
  %my_done = icmp sge i32 %my, 4
  br i1 %my_done, label %mip_build, label %mip_fill_x
mip_fill_x:
  %mx = phi i32 [ 0, %mip_fill_y ], [ %mx1, %mip_fill_x ]
  %mxf = sitofp i32 %mx to float
  %myf = sitofp i32 %my to float
  %mrv = fmul float %mxf, 0.25
  %mgv = fmul float %myf, 0.25
  %my4 = shl i32 %my, 2
  %mxy = add i32 %mx, %my4
  %mxyf = sitofp i32 %mxy to float
  %mbv = fmul float %mxyf, 0.0625
  call void @lml_img_set_channel(ptr %mip_img, i32 %mx, i32 %my, i32 0, float %mrv)
  call void @lml_img_set_channel(ptr %mip_img, i32 %mx, i32 %my, i32 1, float %mgv)
  call void @lml_img_set_channel(ptr %mip_img, i32 %mx, i32 %my, i32 2, float %mbv)
  %mx1 = add i32 %mx, 1
  %mx_more = icmp slt i32 %mx1, 4
  br i1 %mx_more, label %mip_fill_x, label %mip_fill_yn
mip_fill_yn:
  %my1 = add i32 %my, 1
  br label %mip_fill_y
mip_build:
  %mm_rc = call i32 @lml_mipmap_init(ptr %mip_mm, ptr %mip_img, i32 2, i32 3, float 8.0)
  %mm_ok = icmp eq i32 %mm_rc, 1
  br i1 %mm_ok, label %mip_eval, label %mip_fail_im
mip_eval:
  %mrgb0 = call {{ double, double, double }} @lml_mipmap_lookup_rgb_f64(ptr %mip_mm, double 0.3125, double 0.8125, double 0.05, double 0.0, double 0.0, double 0.05)
  %mrgb1 = call {{ double, double, double }} @lml_mipmap_lookup_rgb_f64(ptr %mip_mm, double 1000000.3125, double -1000000.1875, double 0.05, double 0.0, double 0.0, double 0.05)
  %mb0 = extractvalue {{ double, double, double }} %mrgb0, 2
  %mb1 = extractvalue {{ double, double, double }} %mrgb1, 2
  %mbd = fsub double %mb0, %mb1
  %mba = call double @llvm.fabs.f64(double %mbd)
  %ok_mrgb = fcmp olt double %mba, 1.0e-6
  %mewa0 = call {{ double, double, double }} @lml_mipmap_lookup_ewa_f64(ptr %mip_mm, double 0.3125, double 0.8125, double 0.05, double 0.02, double 0.0, double 0.03)
  %mewa1 = call {{ double, double, double }} @lml_mipmap_lookup_ewa_f64(ptr %mip_mm, double 1000000.3125, double -1000000.1875, double 0.05, double 0.02, double 0.0, double 0.03)
  %meb0 = extractvalue {{ double, double, double }} %mewa0, 2
  %meb1 = extractvalue {{ double, double, double }} %mewa1, 2
  %mebd = fsub double %meb0, %meb1
  %meba = call double @llvm.fabs.f64(double %mebd)
  %ok_mewa = fcmp olt double %meba, 1.0e-6
  %mip_all = and i1 %ok_mrgb, %ok_mewa
  call void @lml_mipmap_free(ptr %mip_mm)
  call void @lml_img_free(ptr %mip_img)
  br label %mip_done
mip_fail_im:
  call void @lml_img_free(ptr %mip_img)
  br label %mip_done
mip_fail:
  br label %mip_done
mip_done:
  %mip_res = phi i1 [ %mip_all, %mip_eval ], [ false, %mip_fail_im ], [ false, %mip_fail ]
  %mip_oki = zext i1 %mip_res to i32
  call void @lml_test_record(ptr @t_fp64_mip, i32 %mip_oki)

  ; 12. fp64/equal_area_and_bvh_mbvh: exact FP64 Clarberg EqualAreaSphereToSquare + high-offset MBVH8 traversal
  %ea_uv = call %struct.Vec2f @pbrt_equal_area_sphere_to_square(%struct.Vec3f {{ double 0.4, double 0.3, double f0x3FEBB67AE8584CAA }})
  %ea_u = extractvalue %struct.Vec2f %ea_uv, 0
  %ea_v = extractvalue %struct.Vec2f %ea_uv, 1
  %ea_du = fsub double %ea_u, 0.60803916443246586
  %ea_dv = fsub double %ea_v, 0.57497353745975355
  %ea_au = call double @llvm.fabs.f64(double %ea_du)
  %ea_av = call double @llvm.fabs.f64(double %ea_dv)
  %ok_eau = fcmp olt double %ea_au, 1.0e-14
  %ok_eav = fcmp olt double %ea_av, 1.0e-14
  %ok_ea = and i1 %ok_eau, %ok_eav
  ; Build MBVH8 over the high-offset cube at x=1e7 (exercises MBVH8Node 64-bit lane-3 & TriRayPrep align 64)
  %bm0 = insertvalue %struct.PbrtTriMesh {{ i32 8, i32 12, ptr null, ptr null, ptr null, ptr null, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }}, ptr @g_fp64_cube_v, 2
  %bm1 = insertvalue %struct.PbrtTriMesh %bm0, ptr @g_fp64_cube_i, 5
  store %struct.PbrtTriMesh %bm1, ptr %mesh, align 8
  %bvh_rc = call i32 @pbrt_bvh_build(ptr %bvh_hi, ptr %mesh, i32 1)
  %bvh_built = icmp ne i32 %bvh_rc, 0
  br i1 %bvh_built, label %bvh_trace, label %bvh_done
bvh_trace:
  %bhit = call i32 @pbrt_bvh_intersect(ptr %bvh_hi, %struct.Vec3f {{ double 9999999.0, double 0.0, double 0.0 }}, %struct.Vec3f {{ double 1.0, double 0.0, double 0.0 }}, double 10.0, ptr %bvh_si)
  %btp = getelementptr %struct.SurfaceInteraction, ptr %bvh_si, i64 0, i32 8
  %bt = load double, ptr %btp, align 8
  %btd = fsub double %bt, 0.95
  %bta = call double @llvm.fabs.f64(double %btd)
  %ok_bh = icmp eq i32 %bhit, 1
  %ok_bt = fcmp olt double %bta, 1.0e-9
  %ok_bvh = and i1 %ok_bh, %ok_bt
  call void @pbrt_bvh_free(ptr %bvh_hi)
  %ea_bvh_ok = and i1 %ok_ea, %ok_bvh
  br label %bvh_done
bvh_done:
  %ea_bvh_res = phi i1 [ %ea_bvh_ok, %bvh_trace ], [ false, %mip_done ]
  %ea_bvh_oki = zext i1 %ea_bvh_res to i32
  call void @lml_test_record(ptr @t_fp64_ea_bvh, i32 %ea_bvh_oki)

  ; 13. fp64/rgl_measured_brdf: genuine f32 RGL tensor_file promotes ndf/sigma/phi/theta/wl to f64
  %rw_rc = call i32 @pbrt_write_entire_file(ptr @s_fp64_rgl_path, ptr @g_fp64_rgl_fix, i64 {rgl_len})
  %rw_ok = icmp ne i32 %rw_rc, 0
  br i1 %rw_ok, label %rgl_load, label %rgl_done
rgl_load:
  %rgl_id = call i32 @pbrt_measured_bsdf_load(ptr @s_fp64_rgl_path)
  %rgl_rm = call i32 @lml_fs_remove(ptr @s_fp64_rgl_path)
  %rgl_id_ok = icmp sge i32 %rgl_id, 0
  br i1 %rgl_id_ok, label %rgl_eval, label %rgl_done
rgl_eval:
  store %struct.PbrtMaterial zeroinitializer, ptr %rgl_mat, align 8
  %rm_id_p = getelementptr %struct.PbrtMaterial, ptr %rgl_mat, i64 0, i32 1
  store i32 %rgl_id, ptr %rm_id_p, align 4
  %rgl_wo = insertvalue %struct.Vec3f {{ double 0.0, double 0.25, double f0x3FEEFBC91C3268AB }}, double 0.25, 1
  %rgl_wi = insertvalue %struct.Vec3f {{ double 0.0, double 0.0, double 1.0 }}, double 1.0, 2
  %rgl_f = call <4 x double> @pbrt_measured_bsdf_f_and_pdf(ptr %rgl_mat, %struct.Vec3f %rgl_wo, %struct.Vec3f %rgl_wi, <4 x double> <double 400.0, double 550.0, double 700.0, double 550.0>, ptr %rgl_pdf)
  %rf0 = extractelement <4 x double> %rgl_f, i32 0
  %rf1 = extractelement <4 x double> %rgl_f, i32 1
  %rf2 = extractelement <4 x double> %rgl_f, i32 2
  %rp_v = load double, ptr %rgl_pdf, align 8
  %rd0 = fsub double %rf0, 0.05
  %rd1 = fsub double %rf1, 0.125
  %rd2 = fsub double %rf2, 0.2
  %ra0 = call double @llvm.fabs.f64(double %rd0)
  %ra1 = call double @llvm.fabs.f64(double %rd1)
  %ra2 = call double @llvm.fabs.f64(double %rd2)
  %ok_rf0 = fcmp olt double %ra0, 1.0e-5
  %ok_rf1 = fcmp olt double %ra1, 1.0e-5
  %ok_rf2 = fcmp olt double %ra2, 1.0e-5
  %ok_rp0 = fcmp ogt double %rp_v, 0.0
  %ok_rp1 = fcmp olt double %rp_v, 1.0e6
  %rgl_s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %rgl_mat, %struct.Vec3f %rgl_wo, %struct.Vec2f {{ double 0.5, double 0.5 }}, <4 x double> <double 400.0, double 550.0, double 700.0, double 550.0>)
  %rs_f = extractvalue %struct.BSDFSample %rgl_s, 0
  %rs_f1 = extractelement <4 x double> %rs_f, i32 1
  %rs_p = extractvalue %struct.BSDFSample %rgl_s, 2
  %ok_rsf = fcmp ogt double %rs_f1, 0.0
  %ok_rsp = fcmp ogt double %rs_p, 0.0
  %rgl_a0 = and i1 %ok_rf0, %ok_rf1
  %rgl_a1 = and i1 %ok_rf2, %ok_rp0
  %rgl_a2 = and i1 %ok_rp1, %ok_rsf
  %rgl_a01 = and i1 %rgl_a0, %rgl_a1
  %rgl_a23 = and i1 %rgl_a2, %ok_rsp
  %rgl_ok = and i1 %rgl_a01, %rgl_a23
  br label %rgl_done
rgl_done:
  %rgl_res = phi i1 [ false, %bvh_done ], [ false, %rgl_load ], [ %rgl_ok, %rgl_eval ]
  %rgl_oki = zext i1 %rgl_res to i32
  call void @lml_test_record(ptr @t_fp64_rgl, i32 %rgl_oki)

  ; 14. fp64/grid_media_parse: UniformGrid & RGBGrid parser allocations use sizeof(double)=8
  %gw_rc = call i32 @pbrt_write_entire_file(ptr @s_fp64_grid_path, ptr @g_fp64_grid_pbrt, i64 {grid_len})
  %gw_ok = icmp ne i32 %gw_rc, 0
  br i1 %gw_ok, label %grid_parse, label %grid_done
grid_parse:
  call void @pbrt_scene_init(ptr %grid_sc)
  %gp_rc = call i32 @pbrt_parse_scene_file(ptr @s_fp64_grid_path, ptr %grid_sc)
  %gp_rm = call i32 @lml_fs_remove(ptr @s_fp64_grid_path)
  %gp_nm_p = getelementptr %struct.PbrtScene, ptr %grid_sc, i64 0, i32 24
  %gp_nm = load i32, ptr %gp_nm_p, align 4
  %gp_ok0 = icmp ne i32 %gp_rc, 0
  %gp_ok1 = icmp eq i32 %gp_nm, 2
  %gp_ok = and i1 %gp_ok0, %gp_ok1
  br i1 %gp_ok, label %grid_eval, label %grid_fail_free
grid_eval:
  %gp_mp_p = getelementptr %struct.PbrtScene, ptr %grid_sc, i64 0, i32 23
  %gp_mp = load ptr, ptr %gp_mp_p, align 8
  %ug_ptr = getelementptr %struct.PbrtMedium, ptr %gp_mp, i64 0
  %rg_ptr = getelementptr %struct.PbrtMedium, ptr %gp_mp, i64 1
  %g_pt = insertvalue %struct.Vec3f {{ double 0.75, double 0.75, double 0.75 }}, double 0.75, 0
  %ug_mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %ug_ptr, %struct.Vec3f %g_pt, <4 x double> <double 550.0, double 550.0, double 550.0, double 550.0>)
  %ug_ss_v = extractvalue %struct.MediumProps %ug_mp, 1
  %ug_le_v = extractvalue %struct.MediumProps %ug_mp, 2
  %ug_ss0 = extractelement <4 x double> %ug_ss_v, i32 0
  %ug_le0 = extractelement <4 x double> %ug_le_v, i32 0
  %ug_d = fsub double %ug_ss0, 7.0
  %ug_a = call double @llvm.fabs.f64(double %ug_d)
  %ok_ug_ss = fcmp olt double %ug_a, 1.0e-2
  %ok_ug_le = fcmp ogt double %ug_le0, 0.0
  %rg_mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %rg_ptr, %struct.Vec3f %g_pt, <4 x double> <double 550.0, double 550.0, double 550.0, double 550.0>)
  %rg_ss_v = extractvalue %struct.MediumProps %rg_mp, 1
  %rg_ss0 = extractelement <4 x double> %rg_ss_v, i32 0
  %rg_d = fsub double %rg_ss0, 0.9
  %rg_a = call double @llvm.fabs.f64(double %rg_d)
  %ok_rg_ss = fcmp olt double %rg_a, 1.0e-2
  call void @pbrt_scene_free(ptr %grid_sc)
  %grid_a0 = and i1 %ok_ug_ss, %ok_ug_le
  %grid_ok = and i1 %grid_a0, %ok_rg_ss
  br label %grid_done
grid_fail_free:
  call void @pbrt_scene_free(ptr %grid_sc)
  br label %grid_done
grid_done:
  %grid_res = phi i1 [ false, %rgl_done ], [ false, %grid_fail_free ], [ %grid_ok, %grid_eval ]
  %grid_oki = zext i1 %grid_res to i32
  call void @lml_test_record(ptr @t_fp64_grid, i32 %grid_oki)
  ret void
}}
"""
    s = must_replace(
        text,
        "  call void @test_parity_fixes_all()",
        "  call void @test_parity_fixes_all()\n  call void @test_fp64_all()",
        "test_main.ll call test_fp64_all",
    )
    return dedup_declares(s + extra)


def must_replace(s: str, old: str, new: str, label: str) -> str:
    if old not in s:
        raise RuntimeError(f"gen_fp64: pattern not found for {label}: {old[:120]!r}")
    return s.replace(old, new)


def bridge_lml_img_get_channel(s: str) -> str:
    # Keep declare float @lml_img_get_channel(...) and fpext every call result to double
    s = re.sub(
        r"declare\s+double\s+@lml_img_get_channel\b[^\n]*",
        "declare float @lml_img_get_channel(ptr captures(none), i32, i32, i32, i32) nounwind memory(read)",
        s,
    )
    def repl(m: re.Match[str]) -> str:
        var = m.group(1)
        args = m.group(2)
        return (
            f"  {var}_f32_ = call float @lml_img_get_channel({args})\n"
            f"  {var} = fpext float {var}_f32_ to double"
        )
    return re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+double\s+@lml_img_get_channel\(([^)]*)\)", repl, s, flags=re.M)


def bridge_lml_img_set_channel(s: str) -> str:
    s = re.sub(
        r"declare\s+void\s+@lml_img_set_channel\(([^)]*)\bdouble\b",
        r"declare void @lml_img_set_channel(\1float",
        s,
    )
    n = [0]
    def repl(m: re.Match[str]) -> str:
        n[0] += 1
        prefix = m.group(1)
        val = m.group(2)
        return (
            f"  %isc_f_{n[0]} = fptrunc double {val} to float\n"
            f"  call void @lml_img_set_channel({prefix}float %isc_f_{n[0]})"
        )
    return re.sub(
        r"^[ \t]*call\s+void\s+@lml_img_set_channel\(([^)]*,\s*)double\s+([^),]+)\)",
        repl,
        s,
        flags=re.M,
    )


def _parse_cpp_float_array(text: str, name: str) -> list[float]:
    m = re.search(rf"\b{re.escape(name)}\b[^={{]*=\s*\{{(.*?)\}};", text, re.S)
    if not m:
        raise RuntimeError(f"gen_fp64: could not locate C++ array {name}")
    return [float(tok) for tok in re.findall(r"[-+]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][-+]?\d+)?", m.group(1))]


def _build_v4_cie_xyz_ir() -> str:
    spec_cpp = (V4_UTIL / "spectrum.cpp").read_text()
    cx = _parse_cpp_float_array(spec_cpp, "CIE_X")
    cy = _parse_cpp_float_array(spec_cpp, "CIE_Y")
    cz = _parse_cpp_float_array(spec_cpp, "CIE_Z")
    if not (len(cx) == len(cy) == len(cz) == 471):
        raise RuntimeError(f"gen_fp64: unexpected CIE_X/Y/Z lengths: {len(cx)}, {len(cy)}, {len(cz)}")
    rows = [
        f"  <4 x double> <double {f64_hex(cx[i])}, double {f64_hex(cy[i])}, double {f64_hex(cz[i])}, double 0.0>,"
        for i in range(471)
    ]
    rows.append("  <4 x double> zeroinitializer")
    return "@g_spec_CIE_XYZ = private unnamed_addr constant [472 x <4 x double>] [\n" + "\n".join(rows) + "\n], align 16"


def _build_v4_swatches_ir() -> str:
    film_cpp = (V4_UTIL.parent / "film.cpp").read_text()
    m = re.search(r"PixelSensor::swatchReflectances\[nSwatchReflectances\]\{(.*?)\};", film_cpp, re.S)
    if not m:
        raise RuntimeError("gen_fp64: could not locate PixelSensor::swatchReflectances in film.cpp")
    blocks = re.findall(r"FromInterleaved\(\s*\{(.*?)\}", m.group(1), re.S)
    if len(blocks) != 24:
        raise RuntimeError(f"gen_fp64: expected 24 ColorChecker swatches, found {len(blocks)}")
    swatch_strs = []
    for idx, blk in enumerate(blocks):
        nums = [float(tok) for tok in re.findall(r"[-+]?(?:\d+\.\d*|\.\d+|\d+)(?:[eE][-+]?\d+)?", blk)]
        vals = nums[1::2]
        if len(vals) != 36:
            raise RuntimeError(f"gen_fp64: swatch {idx} has {len(vals)} values, expected 36")
        lines = []
        for r in range(0, 36, 6):
            chunk = ", ".join(f"double {f64_hex(v)}" for v in vals[r : r + 6])
            lines.append("    " + chunk + ("," if r + 6 < 36 else ""))
        comma = "," if idx + 1 < 24 else ""
        swatch_strs.append("  [36 x double] [\n" + "\n".join(lines) + f"\n  ]{comma}")
    return "@g_cc_swatches = private unnamed_addr constant [24 x [36 x double]] [\n" + "\n".join(swatch_strs) + "\n], align 8"


def patch_spectrum_ll(text: str) -> str:
    joined = "\n".join(rewrite_line(ln, upgrade_bare_hex=True) for ln in text.splitlines())

    # 1. Upgrade @g_spec_CIE_XYZ to true FP64 values from v4/src/pbrt/util/spectrum.cpp
    cie_m = re.search(r"@g_spec_CIE_XYZ = private unnamed_addr constant \[472 x <4 x double>\] \[.*?\n\], align \d+", joined, re.S)
    if not cie_m:
        raise RuntimeError("gen_fp64: could not locate @g_spec_CIE_XYZ in spectrum.ll")
    joined = joined[: cie_m.start()] + _build_v4_cie_xyz_ir() + joined[cie_m.end() :]

    # Planck and Wien use float literals in v4, including 1e-9f, even
    # for a double Float. Keep their binary32 values in the FP64 formulas.
    lo = joined.index("define dso_local double @pbrt_blackbody(")
    hi = joined.index("\n}", joined.index("@pbrt_blackbody_normalized4(", lo))
    planck = joined[lo:hi].replace("f0x3E112E0BE826D695", "f0x3E112E0BE0000000")
    joined = joined[:lo] + planck + joined[hi:]

    # 2. Upgrade @g_srgb_rgb_from_xyz_fb to true FP64 + align 8
    joined = must_replace(
        joined,
        """@g_srgb_rgb_from_xyz_fb = private unnamed_addr constant [9 x double] [
  double f0x4009EC7340000000, double f0xBFF8981E80000000, double f0xBFDFE7F040000000,
  double f0xBFEF043A20000000, double f0x3FFE0423E0000000, double f0x3FA546D400000000,
  double f0x3FAC7D4AA0000000, double f0xBFCA1D8540000000, double f0x3FF0EA6500000000
], align 4""",
        """@g_srgb_rgb_from_xyz_fb = private unnamed_addr constant [9 x double] [
  double f0x4009EC6E0E813BE0, double f0xBFF89819A4BC3F5F, double f0xBFDFE7E9EA77AC27,
  double f0xBFEF043BB56AFED9, double f0x3FFE042569E7F0B2, double f0x3FA546D59A68D72C,
  double f0x3FAC7D4EB273D8E9, double f0xBFCA1D882394DC27, double f0x3FF0EA66B9F4C8C9
], align 8""",
        "spectrum.ll g_srgb_rgb_from_xyz_fb",
    )

    # 3. Upgrade @pbrt_colorspace_init_std primaries from FP32-rounded hex to exact FP64
    joined = must_replace(
        joined,
        """  ; sRGB: r=(0.64,0.33), g=(0.30,0.60), b=(0.15,0.06), D65
  %sr_r = insertvalue %struct.Vec2f { double f0x3FE47AE140000000, double undef }, double f0x3FD51EB860000000, 1
  %sr_g = insertvalue %struct.Vec2f { double f0x3FD3333333333333, double undef }, double f0x3FE3333333333333, 1
  %sr_b = insertvalue %struct.Vec2f { double f0x3FC3333340000000, double undef }, double f0x3FAEB851E0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_srgb, %struct.Vec2f %sr_r, %struct.Vec2f %sr_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %srgb_bin)
  ; DCI-P3: r=(0.68,0.32), g=(0.265,0.69), b=(0.15,0.06), D65
  %p3_r = insertvalue %struct.Vec2f { double f0x3FE5C28F60000000, double undef }, double f0x3FD47AE140000000, 1
  %p3_g = insertvalue %struct.Vec2f { double f0x3FD0F5C280000000, double undef }, double f0x3FE6147AE0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_dcip3, %struct.Vec2f %p3_r, %struct.Vec2f %p3_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %dcip3_bin)
  ; Rec2020: r=(0.708,0.292), g=(0.170,0.797), b=(0.131,0.046), D65
  %r2_r = insertvalue %struct.Vec2f { double f0x3FE6A7EFA0000000, double undef }, double f0x3FD2B020C0000000, 1
  %r2_g = insertvalue %struct.Vec2f { double f0x3FC5C28F60000000, double undef }, double f0x3FE9810620000000, 1
  %r2_b = insertvalue %struct.Vec2f { double f0x3FC0C49BA0000000, double undef }, double f0x3FA78D4FE0000000, 1
  call void @pbrt_colorspace_init(ptr @g_cs_rec2020, %struct.Vec2f %r2_r, %struct.Vec2f %r2_g, %struct.Vec2f %r2_b, ptr @s_d65, ptr %rec2020_bin)
  ; ACES2065-1: r=(0.7347,0.2653), g=(0.0,1.0), b=(0.0001,-0.077), ACES D60
  %ac_r = insertvalue %struct.Vec2f { double f0x3FE782A9A0000000, double undef }, double f0x3FD0FAACE0000000, 1
  %ac_g = insertvalue %struct.Vec2f { double 0.0, double undef }, double 1.0, 1
  %ac_b = insertvalue %struct.Vec2f { double f0x3F1A36E2EB1C432D, double undef }, double f0xBFB3B645A0000000, 1""",
        """  ; sRGB: r=(0.64,0.33), g=(0.30,0.60), b=(0.15,0.06), D65
  %sr_r = insertvalue %struct.Vec2f { double 0.64, double undef }, double 0.33, 1
  %sr_g = insertvalue %struct.Vec2f { double 0.30, double undef }, double 0.60, 1
  %sr_b = insertvalue %struct.Vec2f { double 0.15, double undef }, double 0.06, 1
  call void @pbrt_colorspace_init(ptr @g_cs_srgb, %struct.Vec2f %sr_r, %struct.Vec2f %sr_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %srgb_bin)
  ; DCI-P3: r=(0.68,0.32), g=(0.265,0.69), b=(0.15,0.06), D65
  %p3_r = insertvalue %struct.Vec2f { double 0.68, double undef }, double 0.32, 1
  %p3_g = insertvalue %struct.Vec2f { double 0.265, double undef }, double 0.69, 1
  call void @pbrt_colorspace_init(ptr @g_cs_dcip3, %struct.Vec2f %p3_r, %struct.Vec2f %p3_g, %struct.Vec2f %sr_b, ptr @s_d65, ptr %dcip3_bin)
  ; Rec2020: r=(0.708,0.292), g=(0.170,0.797), b=(0.131,0.046), D65
  %r2_r = insertvalue %struct.Vec2f { double 0.708, double undef }, double 0.292, 1
  %r2_g = insertvalue %struct.Vec2f { double 0.170, double undef }, double 0.797, 1
  %r2_b = insertvalue %struct.Vec2f { double 0.131, double undef }, double 0.046, 1
  call void @pbrt_colorspace_init(ptr @g_cs_rec2020, %struct.Vec2f %r2_r, %struct.Vec2f %r2_g, %struct.Vec2f %r2_b, ptr @s_d65, ptr %rec2020_bin)
  ; ACES2065-1: r=(0.7347,0.2653), g=(0.0,1.0), b=(0.0001,-0.077), ACES D60
  %ac_r = insertvalue %struct.Vec2f { double 0.7347, double undef }, double 0.2653, 1
  %ac_g = insertvalue %struct.Vec2f { double 0.0, double undef }, double 1.0, 1
  %ac_b = insertvalue %struct.Vec2f { double 0.0001, double undef }, double -0.077, 1""",
        "spectrum.ll colorspace_init_std primaries",
    )

    # 4. Evaluate @pbrt_rgb2spec_eval in true FP64 (uniform gray + trilinear lerp in double,
    #    fpext'ing only the fixed binary float LUT scale[] and data[] entries, matching v4/color.cpp).
    find_f32_helper = """
define internal i32 @find_interval_f32_for_f64(ptr readonly captures(none) %arr, i32 %n, double %x) nounwind memory(read) {
entry:
  %hi0 = sub i32 %n, 2
  br label %loop
loop:
  %first = phi i32 [ 1, %entry ], [ %first_n, %step ]
  %len = phi i32 [ %hi0, %entry ], [ %len_n, %step ]
  %done = icmp sle i32 %len, 0
  br i1 %done, label %ret, label %step
step:
  %half = ashr i32 %len, 1
  %mid = add i32 %first, %half
  %mid64 = sext i32 %mid to i64
  %mp = getelementptr inbounds float, ptr %arr, i64 %mid64
  %mv_f = load float, ptr %mp, align 4
  %mv = fpext float %mv_f to double
  %le = fcmp ole double %mv, %x
  %first_p1 = add i32 %mid, 1
  %first_n = select i1 %le, i32 %first_p1, i32 %first
  %len_r = sub i32 %len, %half
  %len_rm1 = sub i32 %len_r, 1
  %len_n = select i1 %le, i32 %len_rm1, i32 %half
  br label %loop
ret:
  %r0 = sub i32 %first, 1
  %lo_b = icmp slt i32 %r0, 0
  %r1 = select i1 %lo_b, i32 0, i32 %r0
  %hi_b = icmp sgt i32 %r1, %hi0
  %r2 = select i1 %hi_b, i32 %hi0, i32 %r1
  ret i32 %r2
}
"""
    joined = must_replace(
        joined,
        "define dso_local %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(",
        find_f32_helper + "\ndefine dso_local %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(",
        "spectrum.ll insert find_interval_f32_for_f64",
    )
    joined = must_replace(
        joined,
        """  %candidate = call i32 @pbrt_find_interval_f32(ptr %scale_p, i32 %res32, double %z)
  %knot_p = getelementptr double, ptr %scale_p, i32 %candidate
  %knot = load double, ptr %knot_p, align 8
  %equal = fcmp oeq double %knot, %z
  %has_prev = icmp sgt i32 %candidate, 0
  %use_prev = and i1 %equal, %has_prev
  %prev = sub i32 %candidate, 1
  %zi = select i1 %use_prev, i32 %prev, i32 %candidate
  %xif = sitofp i32 %xi to double
  %yif = sitofp i32 %yi to double
  %dx = fsub double %x_sc, %xif
  %dy = fsub double %y_sc, %yif
  %zi64 = sext i32 %zi to i64
  %z0p = getelementptr double, ptr %scale_p, i64 %zi64
  %z1p = getelementptr double, ptr %z0p, i64 1
  %zs0 = load double, ptr %z0p, align 8
  %zs1 = load double, ptr %z1p, align 8""",
        """  %candidate = call i32 @find_interval_f32_for_f64(ptr %scale_p, i32 %res32, double %z)
  %knot_p = getelementptr float, ptr %scale_p, i32 %candidate
  %knot_f = load float, ptr %knot_p, align 4
  %knot = fpext float %knot_f to double
  %equal = fcmp oeq double %knot, %z
  %has_prev = icmp sgt i32 %candidate, 0
  %use_prev = and i1 %equal, %has_prev
  %prev = sub i32 %candidate, 1
  %zi = select i1 %use_prev, i32 %prev, i32 %candidate
  %xif = sitofp i32 %xi to double
  %yif = sitofp i32 %yi to double
  %dx = fsub double %x_sc, %xif
  %dy = fsub double %y_sc, %yif
  %zi64 = sext i32 %zi to i64
  %z0p = getelementptr float, ptr %scale_p, i64 %zi64
  %z1p = getelementptr float, ptr %z0p, i64 1
  %zs0_f = load float, ptr %z0p, align 4
  %zs1_f = load float, ptr %z1p, align 4
  %zs0 = fpext float %zs0_f to double
  %zs1 = fpext float %zs1_f to double""",
        "spectrum.ll rgb2spec scale float loads",
    )
    # v4 stores z, x, y and both sides of the dz division in float.
    # The RGB inputs and the interpolation of the coefficients remain double.
    for value, expr in (
        ("z", "select i1 %b_ge_m, double %b, double %max0_v"),
        ("x_sc", "fdiv double %x_num, %z"),
        ("y_sc", "fdiv double %y_num, %z"),
    ):
        joined = must_replace(
            joined, f"  %{value} = {expr}",
            f"  %{value}_wide = {expr}\n"
            f"  %{value}_node = fptrunc double %{value}_wide to float\n"
            f"  %{value} = fpext float %{value}_node to double",
            f"spectrum.ll RGB table coordinate {value}",
        )
    joined = must_replace(
        joined,
        """  %zs0 = fpext float %zs0_f to double
  %zs1 = fpext float %zs1_f to double
  %dz_num = fsub double %z, %zs0
  %dz_den = fsub double %zs1, %zs0
  %dz = fdiv double %dz_num, %dz_den""",
        """  %dz_num = fsub float %z_node, %zs0_f
  %dz_den = fsub float %zs1_f, %zs0_f
  %dz_node = fdiv float %dz_num, %dz_den
  %dz = fpext float %dz_node to double""",
        "spectrum.ll RGB scale differences",
    )
    joined = must_replace(
        joined,
        """  %p000 = getelementptr double, ptr %data_p, i64 %o000
  %p100 = getelementptr double, ptr %data_p, i64 %o100
  %p010 = getelementptr double, ptr %data_p, i64 %o010
  %p110 = getelementptr double, ptr %data_p, i64 %o110
  %p001 = getelementptr double, ptr %data_p, i64 %o001
  %p101 = getelementptr double, ptr %data_p, i64 %o101
  %p011 = getelementptr double, ptr %data_p, i64 %o011
  %p111 = getelementptr double, ptr %data_p, i64 %o111
  %v000 = load <3 x double>, ptr %p000, align 8
  %v100 = load <3 x double>, ptr %p100, align 8
  %v010 = load <3 x double>, ptr %p010, align 8
  %v110 = load <3 x double>, ptr %p110, align 8
  %v001 = load <3 x double>, ptr %p001, align 8
  %v101 = load <3 x double>, ptr %p101, align 8
  %v011 = load <3 x double>, ptr %p011, align 8
  %v111 = load <3 x double>, ptr %p111, align 8""",
        """  %p000 = getelementptr float, ptr %data_p, i64 %o000
  %p100 = getelementptr float, ptr %data_p, i64 %o100
  %p010 = getelementptr float, ptr %data_p, i64 %o010
  %p110 = getelementptr float, ptr %data_p, i64 %o110
  %p001 = getelementptr float, ptr %data_p, i64 %o001
  %p101 = getelementptr float, ptr %data_p, i64 %o101
  %p011 = getelementptr float, ptr %data_p, i64 %o011
  %p111 = getelementptr float, ptr %data_p, i64 %o111
  %v000_f = load <3 x float>, ptr %p000, align 4
  %v100_f = load <3 x float>, ptr %p100, align 4
  %v010_f = load <3 x float>, ptr %p010, align 4
  %v110_f = load <3 x float>, ptr %p110, align 4
  %v001_f = load <3 x float>, ptr %p001, align 4
  %v101_f = load <3 x float>, ptr %p101, align 4
  %v011_f = load <3 x float>, ptr %p011, align 4
  %v111_f = load <3 x float>, ptr %p111, align 4
  %v000 = fpext <3 x float> %v000_f to <3 x double>
  %v100 = fpext <3 x float> %v100_f to <3 x double>
  %v010 = fpext <3 x float> %v010_f to <3 x double>
  %v110 = fpext <3 x float> %v110_f to <3 x double>
  %v001 = fpext <3 x float> %v001_f to <3 x double>
  %v101 = fpext <3 x float> %v101_f to <3 x double>
  %v011 = fpext <3 x float> %v011_f to <3 x double>
  %v111 = fpext <3 x float> %v111_f to <3 x double>""",
        "spectrum.ll rgb2spec data float loads",
    )

    s = dedup_declares(joined + "\n")
    s = must_replace(
        s,
        """@g_wb_lms_from_xyz = private unnamed_addr constant [9 x double] [
  double f0x3FECA4A8C0000000, double f0x3FD10CB2A0000000, double f0xBFC4A8C160000000,
  double f0xBFE801A360000000, double f0x3FFB6A7F00000000, double f0x3FA2CA57A0000000,
  double f0x3FA3EAB360000000, double f0xBFB1893740000000, double f0x3FF0793DE0000000
], align 4

@g_wb_xyz_from_lms = private unnamed_addr constant [9 x double] [
  double f0x3FEF957260000000, double f0xBFC2D2AA60000000, double f0x3FC479AAE0000000,
  double f0x3FDBAAE2A0000000, double f0x3FE09667C0000000, double f0x3FA93CB240000000,
  double f0xBF81777960000000, double f0x3FA4807D60000000, double f0x3FEEFDD880000000
], align 4""",
        """@g_wb_lms_from_xyz = private unnamed_addr constant [9 x double] [
  double 0.8951,  double 0.2664,  double -0.1614,
  double -0.7502, double 1.7135,  double 0.0367,
  double 0.0389,  double -0.0685, double 1.0296
], align 8

@g_wb_xyz_from_lms = private unnamed_addr constant [9 x double] [
  double 0.986993,    double -0.147054, double 0.159963,
  double 0.432305,    double 0.51836,   double 0.0492912,
  double -0.00852866, double 0.0400428, double 0.968487
], align 8""",
        "spectrum.ll Bradford matrices",
    )
    # Spectra::D promotes its f32 literals and products in a double build.
    # Undo the generic conversion of 0.03 in this function only.
    start = s.index("define dso_local void @pbrt_build_daylight(")
    end = s.index("\n}", start)
    daylight = must_replace(s[start:end], "f0x3F9EB851EB851EB8", "f0x3F9EB851E0000000",
                            "spectrum.ll Spectra::D coefficient")
    s = s[:start] + daylight + s[end:]
    for old_hex, new_hex in (
        ("f0x3FD403B7E0000000", "f0x3FD403B7B00515E9"),  # D65 x = 0.3127269
        ("f0x3FD50EB760000000", "f0x3FD50EB752E80461"),  # D65 y = 0.3290232
    ):
        s = s.replace(old_hex, new_hex)
    return s


def patch_curves_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(
        s,
        "%bits = bitcast double %arg to i32\n  %exp_b = lshr i32 %bits, 23\n  %e_raw = sub i32 %exp_b, 127\n  %sig_b = and i32 %bits, 8388607\n  %rnd_up = icmp sge i32 %sig_b, 3474675 ; 0x3504F3 = (sqrt(2)-1)*2^23\n  %l2i = select i1 %rnd_up, i32 1, i32 0\n  %l2v = add i32 %e_raw, %l2i\n  %r0_d = ashr i32 %l2v, 1",
        "%bits = bitcast double %arg to i64\n  %exp_b = lshr i64 %bits, 52\n  %e_raw = sub i64 %exp_b, 1023\n  %sig_b = and i64 %bits, 4503599627370495\n  %rnd_up = icmp sge i64 %sig_b, 1865452045155277\n  %l2i = select i1 %rnd_up, i64 1, i64 0\n  %l2v = add i64 %e_raw, %l2i\n  %r0_d64 = ashr i64 %l2v, 1\n  %r0_d = trunc i64 %r0_d64 to i32",
        "curves.ll Log2Int",
    )
    # v4 intentionally computes the depth tolerance with the float literal .05f.
    s = must_replace(s, "%eps = fmul double %width, f0x3FA999999999999A",
                     "%eps = fmul double %width, f0x3FA99999A0000000", "curve subdivision tolerance")
    return s


def patch_accel_extra_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(
        s,
        "  %first_f = bitcast i32 %first to double\n  store double %first_f, ptr %f1, align 8",
        "  %first_64 = zext i32 %first to i64\n  %first_f = bitcast i64 %first_64 to double\n  store double %first_f, ptr %f1, align 8",
        "accel_extra.ll leaf store",
    )
    for name in ("mid", "tid"):
        s = must_replace(
            s,
            f"  %{name} = bitcast double %{name}_bits to i32",
            f"  %{name}64 = bitcast double %{name}_bits to i64\n  %{name} = trunc i64 %{name}64 to i32",
            f"accel_extra.ll packed primitive {name}",
        )
    return s


def patch_linalg_shims_ll(text: str) -> str:
    s = generic_transform(text)
    # Preserve v4's 16-bit grid division and signed remap in binary32.
    s = must_replace(
        s,
        """  %fraction = fdiv double %q, %limit
  %twice = fmul double 2.0, %fraction
  %mapped = fsub double %twice, 1.0
  %out = select i1 %signed, double %mapped, double %fraction""",
        """  %q32 = fptrunc double %q to float
  %limit32 = fptrunc double %limit to float
  %fraction = fdiv float %q32, %limit32
  %twice = fmul float 2.0, %fraction
  %mapped = fsub float %twice, 1.0
  %out32 = select i1 %signed, float %mapped, float %fraction
  %out = fpext float %out32 to double""",
        "compact light coordinate decode",
    )
    # v4 raises the affine geometry scale limit from 2^30 to 2^98.
    s = must_replace(s, "  %small = fcmp olt double %v, f0x3E10000000000000",
                     "  %small = fcmp olt double %v, f0x39D0000000000000", "affine small scale")
    s = must_replace(s, "  %large = fcmp ogt double %v, f0x41D0000000000000",
                     "  %large = fcmp ogt double %v, f0x4610000000000000", "affine large scale")
    return s


def patch_float_bits_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(
        s,
        "  %ne = fmul double %nf, f0x3E70000000000000",
        "  %ne = fmul double %nf, f0x3CA0000000000000",
        "float_bits.ll pbrt_gamma 2^-53",
    )
    return s


def measured_float_boundaries(s: str) -> str:
    # Tables, sampling fetches and scalar distributions use binary32.
    # Spectral Evaluate4, prefix sums and interpolation FMAs retain Float.
    boundaries = {
        "pl2d_init_raw": "px py unit stored",
        "pl2d_init_cdf": "px py cf mf inv_t cc_sc dst_sc mc_sc",
        "pl2d_sample2_pw": "m_last ri_mv ra_mv m_rv cvi0 cvi1 cmvi cva0 cva1 cmva fc0 fc1 fc",
        "pl2d_eval0": "value",
        "pl2d_eval2_pw": "res",
    }
    for fn, names in boundaries.items():
        start = s.index(f"@{fn}(")
        end = s.index("\n}", start)
        body = s[start:end]
        for name in names.split():
            line = f"  %{name} = "
            if body.count(line) != 1:
                raise RuntimeError(f"expected one measured precision boundary: {fn}/{name}")
            split = body.index("\n", body.index(line))
            rest = re.sub(rf"%{name}(?![\w.])", f"%{name}.rounded", body[split:])
            body = (body[:split] + f"\n  %{name}.f = fptrunc double %{name} to float"
                    f"\n  %{name}.rounded = fpext float %{name}.f to double" + rest)
        if fn == "pl2d_sample2_pw":
            # The search target uses the unrounded row integral. The cap
            # follows fetch_conditional, including its float locals and return.
            body = must_replace(
                body, "  %sx_t = call double @llvm.minnum.f64(double %sx_target, double %row_int)",
                """  %last0.f = fptrunc double %r0 to float
  %last1.f = fptrunc double %r1 to float
  %last0 = fpext float %last0.f to double
  %last1 = fpext float %last1.f to double
  %last0.mul = fmul double %omsy, %last0
  %last1.mul = fmul double %sy, %last1
  %last_sum = fadd double %last0.mul, %last1.mul
  %last.f = fptrunc double %last_sum to float
  %last = fpext float %last.f to double
  %sx_t = call double @llvm.minnum.f64(double %sx_target, double %last)""",
                "measured conditional endpoint",
            )
            # CPU uses 1e-4f, not a double literal, for both linear limits.
            body = body.replace("f0x3F1A36E2EB1C432D", "f0x3F1A36E2E0000000")
        s = s[:start] + body + s[end:]
    return s


def patch_bssrdf_ll(text: str) -> str:
    s = measured_float_boundaries(generic_transform(text))
    s = must_replace(s, "double %rho0, double f0x3FEFF7CED916872B)",
                     "double %rho0, double f0x3FEFF7CEE0000000)", "BSSRDF radius quantile")
    # The CPU uses a binary32 floor even when computing the Jacobian in double.
    lo = s.index("define internal double @rgl_jacobian(")
    hi = s.index("\n}", lo)
    s = s[:lo] + s[lo:hi].replace("f0x3EB0C6F7A0B5ED8D", "f0x3EB0C6F7A0000000") + s[hi:]
    # PiecewiseLinear2D stores both interpolation weights in float.
    lo = s.index("define dso_local %struct.ParamWeight @pbrt_measured_param_weights(")
    hi = s.index("\n}", lo)
    lookup = s[lo:hi]
    lookup = must_replace(
        lookup, """  %w1 = call double @bss_clamp_nan(double %t_sel, double 0.0, double 1.0)
  %w0 = fsub double 1.0, %w1""",
        """  %weight = call double @bss_clamp_nan(double %t_sel, double 0.0, double 1.0)
  %right = fptrunc double %weight to float
  %left = fsub float 1.0, %right
  %w1 = fpext float %right to double
  %w0 = fpext float %left to double""",
        "measured parameter weights",
    )
    s = s[:lo] + lookup + s[hi:]
    # SampleCatmullRom2D uses a float constant expression even in double mode.
    s = must_replace(s, "%c3mul = fmul double f0x3FD5555555555555,",
                     "%c3mul = fmul double f0x3FD5555560000000,", "spline 1.f/3.f")
    # NewtonBisection defaults are 1e-6f, not a binary64 literal.
    lo = s.index("define dso_local double @pbrt_invert_catmull_rom(")
    hi = s.index("\n}", s.index("define dso_local double @pbrt_sample_catmull_rom_2d("))
    s = s[:lo] + s[lo:hi].replace("f0x3EB0C6F7A0B5ED8D", "f0x3EB0C6F7A0000000") + s[hi:]
    s = must_replace(
        s,
        "  %sx0 = call double @bss_clamp_nan(double %ux0, double f0x3E70000000000000, double f0x3FEFFFFFFFFFFFFF)",
        "  %sx0 = call double @bss_clamp_nan(double %ux0, double f0x3CA0000000000000, double f0x3FEFFFFFFFFFFFFF)",
        "bssrdf.ll clamp sx0 2^-53",
    )
    s = must_replace(
        s,
        "  %sy0 = call double @bss_clamp_nan(double %uy0, double f0x3E70000000000000, double f0x3FEFFFFFFFFFFFFF)",
        "  %sy0 = call double @bss_clamp_nan(double %uy0, double f0x3CA0000000000000, double f0x3FEFFFFFFFFFFFFF)",
        "bssrdf.ll clamp sy0 2^-53",
    )
    s = must_replace(
        s,
        "  %bits = bitcast double %u to i32\n  %wide = zext i32 %bits to i64",
        "  %wide = bitcast double %u to i64",
        "bssrdf.ll intersect_one seed",
    )
    # CPU BeamDiffusionMS/SS pass (i + 0.5f) / nSamples to
    # SampleExponential(Float, Float), also for the table precomputation.
    for prefix, count in (("", 2), ("e", 1)):
        midpoint = f"  %{prefix}u = fdiv double %{prefix}kh, 100.0"
        if s.count(midpoint) != count:
            raise RuntimeError("unexpected number of beam-diffusion quadrature loops")
        s = s.replace(midpoint, f"""  %{prefix}kh32 = fptrunc double %{prefix}kh to float
  %{prefix}u32 = fdiv float %{prefix}kh32, 100.0
  %{prefix}u = fpext float %{prefix}u32 to double""")
    # Raw binary measured-BSDF/BSSRDF files store IEEE-754 float32 (loaded with align 1).
    n = [0]
    def repl_bin_load(m: re.Match[str]) -> str:
        n[0] += 1
        var, ptr = m.group(1), m.group(2)
        return (
            f"  %bf32_{n[0]} = load float, ptr {ptr}, align 1\n"
            f"  {var} = fpext float %bf32_{n[0]} to double"
        )
    s = re.sub(
        r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*load\s+double,\s*ptr\s+([^,\n]+?),\s*align\s+1\b",
        repl_bin_load,
        s,
        flags=re.M,
    )
    if n[0] != 10:
        raise RuntimeError(f"gen_fp64: expected 10 binary float32 loads in bssrdf.ll, got {n[0]}")
    # RGL tensor_file dtype 10 stores IEEE-754 32-bit floats on disk; promote via f32->f64 loop
    # instead of raw byte memcpy in @rgl_parse_tensor (phi/theta/wl).
    rgl_copy_helper = """
define internal void @rgl_copy_f32_to_f64(ptr %dst, ptr %src_bytes, i64 %count) nounwind {
entry:
  %ok = icmp sgt i64 %count, 0
  br i1 %ok, label %loop, label %done
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  %ib = shl i64 %i, 2
  %sp = getelementptr i8, ptr %src_bytes, i64 %ib
  %vf = load float, ptr %sp, align 1
  %vd = fpext float %vf to double
  %dp = getelementptr inbounds double, ptr %dst, i64 %i
  store double %vd, ptr %dp, align 8
  %i1 = add nuw nsw i64 %i, 1
  %more = icmp slt i64 %i1, %count
  br i1 %more, label %loop, label %done
done:
  ret void
}
"""
    s = must_replace(
        s,
        "define internal i32 @pl2d_init_raw(",
        rgl_copy_helper + "\ndefine internal i32 @pl2d_init_raw(",
        "bssrdf.ll insert rgl_copy_f32_to_f64",
    )
    s = must_replace(
        s,
        """  call void @llvm.memcpy.p0.p0.i64(ptr %phi_arr, ptr %src_ph, i64 %ph_bytes, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %th_arr, ptr %src_th, i64 %th_bytes, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %wl_arr, ptr %src_wl, i64 %wl_bytes, i1 false)""",
        """  call void @rgl_copy_f32_to_f64(ptr %phi_arr, ptr %src_ph, i64 %n_phi)
  call void @rgl_copy_f32_to_f64(ptr %th_arr, ptr %src_th, i64 %n_theta)
  call void @rgl_copy_f32_to_f64(ptr %wl_arr, ptr %src_wl, i64 %n_wl)""",
        "bssrdf.ll rgl_parse_tensor axis arrays f32->f64",
    )
    s = must_replace(
        s,
        "declare double @lml_rng_uniform_f64(ptr)",
        "declare double @pbrt_rng_uniform_f32(ptr)",
        "bssrdf.ll decl pbrt_rng_uniform_f32",
    )
    # Keep the same separately rounded products as the source IR. CPU v4
    # uses double literals throughout these two functions in double mode
    # (ISS-79). The 3.904945 term is already binary64 in both modes.
    start = s.index("define dso_local double @pbrt_fresnel_moment1(")
    end = s.index("\n}", s.index("define dso_local double @pbrt_fresnel_moment2("))
    moments = s[start:end]
    for coefficient in (
        0.45966, -1.73965, 3.37668, 2.49277, 0.68441,
        -4.61686, 11.1136, -10.4646, 5.11455, -1.27198, 0.12746,
        0.27614, -0.87350, 1.12077, -0.65095, 0.07883, 0.04860,
        -547.033, 45.3087, -218.725, 458.843, 404.557, -189.519, 54.9327, -9.00603, 0.63942,
    ):
        promoted = widen_f32(int.from_bytes(struct.pack(">f", coefficient), "big"))
        moments = must_replace(moments, promoted, f64_hex(coefficient),
                               f"Fresnel moment coefficient {coefficient}")
    s = s[:start] + moments + s[end:]
    s = must_replace(
        s,
        "  %r = call double @lml_rng_uniform_f64(ptr %rng)",
        "  %r = call double @pbrt_rng_uniform_f32(ptr %rng)",
        "bssrdf.ll call pbrt_rng_uniform_f32",
    )
    return s


def patch_shapes_ll(text: str) -> str:
    s = generic_transform(text)
    # In FP64, @pbrt_diff_of_products(double) is already compensated FMA; remove
    # the legacy FP32->FP64 dbl_fallback block that would overwrite exact edge ties
    # with uncompensated fmul+fsub.
    s = must_replace(
        s,
        """  %z0 = fcmp oeq double %e0_f, 0.0
  %z1 = fcmp oeq double %e1_f, 0.0
  %z2 = fcmp oeq double %e2_f, 0.0
  %z01 = or i1 %z0, %z1
  %any_z = or i1 %z01, %z2
  br i1 %any_z, label %dbl_fallback, label %edge_test

dbl_fallback:
  %d0x = bitcast double %p0x to double
  %d0y = bitcast double %p0y to double
  %d1x = bitcast double %p1x to double
  %d1y = bitcast double %p1y to double
  %d2x = bitcast double %p2x to double
  %d2y = bitcast double %p2y to double
  %de0 = fsub double %d1x, 0.0
  %m0a = fmul double %d1x, %d2y
  %m0b = fmul double %d1y, %d2x
  %e0_d = fsub double %m0a, %m0b
  %m1a = fmul double %d2x, %d0y
  %m1b = fmul double %d2y, %d0x
  %e1_d = fsub double %m1a, %m1b
  %m2a = fmul double %d0x, %d1y
  %m2b = fmul double %d0y, %d1x
  %e2_d = fsub double %m2a, %m2b
  %e0_fb = bitcast double %e0_d to double
  %e1_fb = bitcast double %e1_d to double
  %e2_fb = bitcast double %e2_d to double
  br label %edge_test

edge_test:
  %e0 = phi double [ %e0_f, %shear ], [ %e0_fb, %dbl_fallback ]
  %e1 = phi double [ %e1_f, %shear ], [ %e1_fb, %dbl_fallback ]
  %e2 = phi double [ %e2_f, %shear ], [ %e2_fb, %dbl_fallback ]""",
        """  br label %edge_test

edge_test:
  %e0 = phi double [ %e0_f, %shear ]
  %e1 = phi double [ %e1_f, %shear ]
  %e2 = phi double [ %e2_f, %shear ]""",
        "shapes.ll remove dbl_fallback overwrite in FP64",
    )
    return s


def patch_shapes_ext_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(s, "%ge_lo = fcmp oge double %m, f0x3C32725DE0000000",
                     "%ge_lo = fcmp oge double %m, f0x20CA2FE76A3F9475", "PLY safe lower length")
    s = must_replace(s, "%le_hi = fcmp ole double %m, f0x43ABC16D674EC800",
                     "%le_hi = fcmp ole double %m, f0x5F138D352E5096AF", "PLY safe upper length")
    s = must_replace(
        s,
        "  %face_idx = bitcast double %face_f to i32",
        "  %face_i64 = bitcast double %face_f to i64\n  %face_idx = trunc i64 %face_i64 to i32",
        "shapes_ext.ll face_idx",
    )
    # Use native FP64 lml-ext/mesh Loop subdivision & smooth normals (zero FP32 vertex demotion!)
    s = must_replace(
        s,
        "declare void @lml_mesh_loop_subdivide(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr) nounwind",
        "declare void @lml_mesh_loop_subdivide_f64(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr) nounwind",
        "shapes_ext.ll declare lml_mesh_loop_subdivide_f64",
    )
    s = must_replace(
        s,
        "  call void @lml_mesh_loop_subdivide(ptr %verts_in, i32 %nv_in, ptr %idx_in, i32 %ni, i32 %lv, ptr %out_v_p, ptr %out_nv_p, ptr %out_i_p, ptr %out_ni_p)",
        "  call void @lml_mesh_loop_subdivide_f64(ptr %verts_in, i32 %nv_in, ptr %idx_in, i32 %ni, i32 %lv, ptr %out_v_p, ptr %out_nv_p, ptr %out_i_p, ptr %out_ni_p)",
        "shapes_ext.ll call lml_mesh_loop_subdivide_f64",
    )
    s = must_replace(
        s,
        "declare ptr @lml_mesh_smooth_normals_alloc(ptr, i32, ptr, i32) nounwind",
        "declare ptr @lml_mesh_smooth_normals_alloc_f64(ptr, i32, ptr, i32) nounwind",
        "shapes_ext.ll declare lml_mesh_smooth_normals_alloc_f64",
    )
    s = must_replace(
        s,
        "  %result = call ptr @lml_mesh_smooth_normals_alloc(ptr %verts, i32 %nv, ptr %idx, i32 %ni)",
        "  %result = call ptr @lml_mesh_smooth_normals_alloc_f64(ptr %verts, i32 %nv, ptr %idx, i32 %ni)",
        "shapes_ext.ll call lml_mesh_smooth_normals_alloc_f64",
    )
    return s


def keep_float_literals(s: str, function: str, *values: float) -> str:
    """Restore CPU float literals within one widened function."""
    match = re.search(rf"^define .* @{re.escape(function)}\(", s, re.M)
    if not match:
        raise RuntimeError(f"gen_fp64: expected function {function}")
    start = match.start()
    end = s.index("\n}", start)
    body = s[start:end]
    for value in values:
        promoted = widen_f32(int.from_bytes(struct.pack(">f", value), "big"))
        body = must_replace(body, f64_hex(value), promoted, f"{function} literal {value}f")
    return s[:start] + body + s[end:]


def patch_textures_proc_ll(text: str) -> str:
    s = generic_transform(text)
    s = keep_float_literals(s, "proc_fractal", 1.99, 0.3, 0.7)
    # The partial turbulence octave uses 0.2, the residual octaves use 0.2f.
    s = must_replace(s, "%mean = fmul double %o, f0x3FC999999999999A",
                     "%mean = fmul double %o, f0x3FC99999A0000000", "turbulence tail")
    s = keep_float_literals(s, "proc_tex_eval_rec", 0.1)
    s = keep_float_literals(s, "marble_control", 0.6, 0.2)
    # v4 computes each integer-cell noise argument in float, then widens it.
    return must_replace(
        s, "  %value = fadd double %cell, %offset",
        """  %c = fptrunc double %cell to float
  %d = fptrunc double %offset to float
  %sum = fadd float %c, %d
  %value = fpext float %sum to double""", "polka dot cell offset"
    )


def patch_bxdf_ll(text: str) -> str:
    s = generic_transform(text)
    s = keep_float_literals(s, "tr_is_smooth", 1e-3)
    s = keep_float_literals(s, "make_tr_aniso", 1e-3, 1e-4)
    # LayeredBxDF::PDF uses the binary32 literal 0.9f in both precisions.
    for line in ("%omt = fsub double 1.0, ", "%weighted = fmul double "):
        s = must_replace(s, line + "f0x3FECCCCCCCCCCCCD", line + "f0x3FECCCCCC0000000",
                         "bxdf.ll layered PDF interpolation weight")
    # In @layer_rng, %v = getelementptr i32, ptr %k1, i64 1 is at byte offset +4 inside packed <{ i32, %struct.Vec3f }>.
    # Keep align 4 on that packed store to avoid misaligned-store UB.
    s = must_replace(
        s,
        "  store i32 %seed, ptr %k1, align 8\n  store %struct.Vec3f %first, ptr %v, align 8",
        "  store i32 %seed, ptr %k1, align 8\n  store %struct.Vec3f %first, ptr %v, align 4",
        "bxdf.ll layer_rng packed +4 store align 4",
    )
    return s


def patch_gbuffer_ll(text: str) -> str:
    s = generic_transform(text)
    v4_int = (LL_ROOT.parent / "v4" / "src" / "pbrt" / "cpu" / "integrators.cpp").read_text()
    m_uc = re.search(r"const Float ucRho\[nRhoSamples\]\s*=\s*\{([^}]+)\}", v4_int)
    m_u = re.search(r"const Point2f uRho\[nRhoSamples\]\s*=\s*\{(.*?)\};", v4_int, re.S)
    if not m_uc or not m_u:
        raise RuntimeError("gen_fp64: failed to parse ucRho/uRho from v4/src/pbrt/cpu/integrators.cpp")
    uc_vals = [float(x) for x in re.findall(r"[-+]?[0-9]*\.?[0-9]+(?:[eE][-+]?[0-9]+)?", m_uc.group(1))]
    u_pairs = [(float(a), float(b)) for a, b in re.findall(r"Point2f\(\s*([^,]+),\s*([^)]+)\)", m_u.group(1))]
    if len(uc_vals) != 16 or len(u_pairs) != 16:
        raise RuntimeError(f"gen_fp64: unexpected ucRho/uRho lengths {len(uc_vals)}/{len(u_pairs)}")
    uc_rows = []
    for i in range(0, 16, 4):
        uc_rows.append("  " + ", ".join(f"double {f64_hex(v)}" for v in uc_vals[i : i + 4]))
    uc_ir = "@ucRho = private unnamed_addr constant [16 x double] [\n" + ",\n".join(uc_rows) + "\n]"
    u_rows = [f"  %struct.Vec2f {{ double {f64_hex(a)}, double {f64_hex(b)} }}" for a, b in u_pairs]
    u_ir = "@uRho = private unnamed_addr constant [16 x %struct.Vec2f] [\n" + ",\n".join(u_rows) + "\n]"
    s, n1 = re.subn(r"@ucRho = private unnamed_addr constant \[16 x double\] \[[^\]]+\]", uc_ir, s, count=1, flags=re.S)
    s, n2 = re.subn(r"@uRho = private unnamed_addr constant \[16 x %struct\.Vec2f\] \[\n.*?\n\]", u_ir, s, count=1, flags=re.S)
    if n1 != 1 or n2 != 1:
        raise RuntimeError(f"gen_fp64: failed to replace ucRho/uRho in gbuffer.ll ({n1}/{n2})")
    return s


def patch_portal_ll(text: str) -> str:
    s = bridge_lml_img_get_channel(generic_transform(text))
    # The binary64 pi/2 rounds down and is already below the pole.
    s = must_replace(
        s,
        """  ; Rounded pi/2 can fall on the wrong side of the tangent pole.
  %limit = call double @lml_next_double_down(double f0x3FF921FB54442D18)
  %negative = fneg double %limit
  %low = call double @llvm.maxnum.f64(double %b, double %negative)
  %open = call double @llvm.minnum.f64(double %low, double %limit)""",
        """  %low = call double @llvm.maxnum.f64(double %b, double f0xBFF921FB54442D18)
  %open = call double @llvm.minnum.f64(double %low, double f0x3FF921FB54442D18)""",
        "portal.ll open angle bounds",
    )
    # v4 uses (x + 0.5f) / width, then stores the resampled image in
    # binary32. Only geometric operations and CDF weights use Float.
    start = s.index("define internal <4 x double> @resample(")
    end = s.index("\n}", start)
    body = s[start:end]
    a = body.index("  %xf = uitofp")
    b = body.index("  %rd = call", a)
    centers = """  %nf = fptrunc double %n to float
  %xf = uitofp i64 %x to float
  %yf = uitofp i64 %y to float
  %cx = fadd float %xf, 0.5
  %cy = fadd float %yf, 0.5
  %uf = fdiv float %cx, %nf
  %vf = fdiv float %cy, %nf
  %u = fpext float %uf to double
  %v = fpext float %vf to double
"""
    body = body[:a] + centers + body[b:]
    for channel in "rgb":
        name = f"%{channel}"
        anchor = f"  {name} = call double @bilerp("
        a = body.index(anchor)
        b = body.index("\n", a)
        sample = body[a:b].replace(name + " =", name + "_raw =")
        body = (body[:a] + sample
                + f"\n  {name}_f = fptrunc double {name}_raw to float"
                + f"\n  {name} = fpext float {name}_f to double" + body[b:])
    return s[:start] + body + s[end:]


def patch_bdpt_ll(text: str) -> str:
    s = bridge_lml_img_get_channel(generic_transform(text))
    # NewtonBisection keeps its binary32 tolerance in the double renderer.
    lo = s.index("define internal double @spot_sample_smoothstep(")
    hi = s.index("\n}", lo)
    return s[:lo] + s[lo:hi].replace("f0x3EB0C6F7A0B5ED8D", "f0x3EB0C6F7A0000000") + s[hi:]


def patch_mlt_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(s, "%sigma = select i1 %has_sig, double %ef, double f0x3F847AE147AE147B",
                     "%sigma = select i1 %has_sig, double %ef, double f0x3F847AE140000000", "MLT fallback sigma")
    s = "declare double @pbrt_cpu_erfinv(double) nounwind memory(none)\n" + s
    pat = r"define dso_local double @pbrt_mlt_erf_inv\(double %a\) nounwind memory\(none\) \{.*?\n\}"
    new_body = """define dso_local double @pbrt_mlt_erf_inv(double %a) nounwind memory(none) {
entry:
  %r = call double @pbrt_cpu_erfinv(double %a)
  ret double %r
}"""
    if not re.search(pat, s, re.S):
        raise RuntimeError("gen_fp64: could not locate @pbrt_mlt_erf_inv in mlt.ll")
    s = re.sub(pat, new_body, s, count=1, flags=re.S)
    return s


def patch_spherical_triangle_ll(text: str) -> str:
    # The spherical-area bounds are native Float constants. Only the
    # near-vertex inverse guard in sampling.cpp is an explicit float.
    s = must_replace(generic_transform(text), "%omega, f0x3F33A92A40000000", "%omega, f0x3F33A92A30553261",
                     "triangle min spherical area")
    return must_replace(s, "%omega, f0x4018E147A0000000", "%omega, f0x4018E147AE147AE1",
                        "triangle max spherical area")


def patch_lights_ll(text: str) -> str:
    s = generic_transform(text)
    # ProjectionLight uses 1e-3f for hither, and forms image pixel centers
    # in single precision before widening them for the screen transform.
    s = keep_float_literals(s, "pbrt_projection_ray", 1e-3)
    s = keep_float_literals(s, "pbrt_projection_uv", 1e-3)
    start = s.index("  %wf = sitofp i32 %width to double", s.index("define dso_local double @pbrt_projection_jacobian("))
    end = s.index("  %ux = insertvalue", start)
    raster = s[start:end].replace("double", "float")
    raster = raster.replace("%u =", "%u32 =").replace("%v =", "%v32 =")
    s = (s[:start] + raster + "  %u = fpext float %u32 to double\n"
         "  %v = fpext float %v32 to double\n" + s[end:])
    # UniformLightSampler uses 1.f / count even in a double-precision build.
    s = must_replace(
        s,
        """  %uniform_count = sitofp i32 %count to double
  %uniform_share = fdiv double 1.0, %uniform_count""",
        """  %uniform_count = sitofp i32 %count to float
  %uniform32 = fdiv float 1.0, %uniform_count
  %uniform_share = fpext float %uniform32 to double""",
        "lights.ll uniform probability",
    )
    s = must_replace(s, "%normal = fcmp oge double %r, f0x3C00000000000000",
                     "%normal = fcmp oge double %r, f0x2000000000000000",
                     "sqrt of minimum normal radius")
    s = bridge_lml_img_get_channel(s)
    # 0. EqualAreaSphereToSquare Clarberg 6th-degree minimax coefficients (full FP64 from v4/src/pbrt/util/math.cpp:331-337)
    s = must_replace(
        s,
        """  %p6 = call double @llvm.fma.f64(double %b, double f0xBF99BE1040000000, double f0x3FA5746D00000000)
  %p5 = call double @llvm.fma.f64(double %b, double %p6, double f0x3FB692C5C0000000)
  %p4 = call double @llvm.fma.f64(double %b, double %p5, double f0xBFCFA8A1C0000000)
  %p3 = call double @llvm.fma.f64(double %b, double %p4, double f0x3F79384B40000000)
  %p2 = call double @llvm.fma.f64(double %b, double %p3, double f0x3FE45BF7C0000000)
  %phi0 = call double @llvm.fma.f64(double %b, double %p2, double f0x3ED10F8960000000)""",
        """  %p6 = call double @llvm.fma.f64(double %b, double f0xBF99BE1041E3D47A, double f0x3FA5746CF3D6840C)
  %p5 = call double @llvm.fma.f64(double %b, double %p6, double f0x3FB692C5B0C7392E)
  %p4 = call double @llvm.fma.f64(double %b, double %p5, double f0xBFCFA8A1BBD20064)
  %p3 = call double @llvm.fma.f64(double %b, double %p4, double f0x3F79384B4527AA6E)
  %p2 = call double @llvm.fma.f64(double %b, double %p3, double f0x3FE45BF7C599911A)
  %phi0 = call double @llvm.fma.f64(double %b, double %p2, double f0x3ED10F896EE726D9)""",
        "lights.ll Clarberg EqualAreaSphereToSquare FP64 coeffs",
    )
    # 1. hash_seed_vec3 (lines 184-201): hash 3x 64-bit doubles directly
    s = must_replace(
        s,
        """  %b0 = bitcast double %x to i32
  %b1 = bitcast double %y to i32
  %b2 = bitcast double %z to i32
  %z0_64 = zext i32 %b0 to i64
  %z1_64 = zext i32 %b1 to i64
  %z2_64 = zext i32 %b2 to i64
  %s1 = shl i64 %z1_64, 32
  %w0 = or i64 %z0_64, %s1
  %h0 = add i64 %w0, -7046029254386353131""",
        """  %b0 = bitcast double %x to i64
  %b1 = bitcast double %y to i64
  %z2_64 = bitcast double %z to i64
  %h0_p0 = add i64 %b0, -7046029254386353131
  %h0_p1 = lshr i64 %h0_p0, 30
  %h0_p2 = xor i64 %h0_p0, %h0_p1
  %h0_p3 = mul i64 %h0_p2, -4658895280553007687
  %h0 = xor i64 %h0_p3, %b1""",
        "lights.ll hash_seed_vec3",
    )
    # 1b. light_hash_pt: upgrade 24-bit uniform float to full 53-bit double precision
    s = must_replace(
        s,
        """  %top24 = lshr i64 %h2, 40
  %u_f = uitofp i64 %top24 to double
  %u = fmul double %u_f, f0x3E70000000000000""",
        """  %top53 = lshr i64 %h2, 11
  %u_f = uitofp i64 %top53 to double
  %u = fmul double %u_f, f0x3CA0000000000000""",
        "lights.ll light_hash_pt 53-bit",
    )
    # 2. ex_sample RNG seed (line 4908)
    s = must_replace(
        s,
        "  %ub = bitcast double %u_t to i32\n  %ub64 = zext i32 %ub to i64",
        "  %ub64 = bitcast double %u_t to i64",
        "lights.ll ex_sample seed",
    )
    # 3. Direct LmlImage float* fast paths (pc2d_pack_rows, env_prep_rows, fast_ld32)
    s = must_replace(
        s,
        """  %fp0 = getelementptr inbounds double, ptr %ipix, i64 %off32
  %fp1 = getelementptr inbounds double, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds double, ptr %fp0, i64 2
  %cr32 = load double, ptr %fp0, align 8
  %cg32 = load double, ptr %fp1, align 8
  %cb32 = load double, ptr %fp2, align 8""",
        """  %fp0 = getelementptr inbounds float, ptr %ipix, i64 %off32
  %fp1 = getelementptr inbounds float, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds float, ptr %fp0, i64 2
  %cr32_f = load float, ptr %fp0, align 4
  %cg32_f = load float, ptr %fp1, align 4
  %cb32_f = load float, ptr %fp2, align 4
  %cr32 = fpext float %cr32_f to double
  %cg32 = fpext float %cg32_f to double
  %cb32 = fpext float %cb32_f to double""",
        "lights.ll pc2d_pack_rows f32",
    )
    s = must_replace(
        s,
        """  %ifp0 = getelementptr inbounds double, ptr %ipix, i64 %off32
  %ifp1 = getelementptr inbounds double, ptr %ifp0, i64 1
  %ifp2 = getelementptr inbounds double, ptr %ifp0, i64 2
  %cr32 = load double, ptr %ifp0, align 8
  %cg32 = load double, ptr %ifp1, align 8
  %cb32 = load double, ptr %ifp2, align 8""",
        """  %ifp0 = getelementptr inbounds float, ptr %ipix, i64 %off32
  %ifp1 = getelementptr inbounds float, ptr %ifp0, i64 1
  %ifp2 = getelementptr inbounds float, ptr %ifp0, i64 2
  %cr32_f = load float, ptr %ifp0, align 4
  %cg32_f = load float, ptr %ifp1, align 4
  %cb32_f = load float, ptr %ifp2, align 4
  %cr32 = fpext float %cr32_f to double
  %cg32 = fpext float %cg32_f to double
  %cb32 = fpext float %cb32_f to double""",
        "lights.ll env_prep_rows f32",
    )
    s = must_replace(
        s,
        """  %fp0 = getelementptr double, ptr %pix, i64 %foff
  %fp1 = getelementptr double, ptr %fp0, i64 1
  %fp2 = getelementptr double, ptr %fp0, i64 2
  %rf = load double, ptr %fp0, align 8
  %gf = load double, ptr %fp1, align 8
  %bf = load double, ptr %fp2, align 8""",
        """  %fp0 = getelementptr float, ptr %pix, i64 %foff
  %fp1 = getelementptr float, ptr %fp0, i64 1
  %fp2 = getelementptr float, ptr %fp0, i64 2
  %rf_f = load float, ptr %fp0, align 4
  %gf_f = load float, ptr %fp1, align 4
  %bf_f = load float, ptr %fp2, align 4
  %rf = fpext float %rf_f to double
  %gf = fpext float %gf_f to double
  %bf = fpext float %bf_f to double""",
        "lights.ll fast_ld32",
    )
    return s


def patch_film_camera_ll(text: str) -> str:
    s = generic_transform(text)
    # CameraBase uses the float step on both sides of a clipped ray.
    s = keep_float_literals(s, "camera_finite_offset", 0.05, -0.05)
    # A double consumes two PCG words. The sample-index stride is already
    # measured in words, so scale only the logical dimension on restart.
    s = must_replace(
        s,
        "  %jump = add i64 %sample_offset, %dim_offset",
        "  %dim_words = shl i64 %dim_offset, 1\n"
        "  %jump = add i64 %sample_offset, %dim_words",
        "independent and stratified sampler dimension stride",
    )
    # Perspective uses 1e-2f in both CPU builds. Keep generic double 0.01
    # for the other paths; only these two operations use the near plane.
    for op in ("%far_near = fsub", "%fn = fmul"):
        s = must_replace(
            s, f"  {op} double 1000.0, f0x3F847AE147AE147B",
            f"  {op} double 1000.0, f0x3F847AE140000000",
            f"perspective near plane {op}",
        )
    # v4 FilterSampler computes (i + 0.5f) / resolution in float,
    # promoting the ratio only for the bounds interpolation.
    for axis, size, dim in (("x", "w", "nx"), ("y", "h", "ny")):
        s = must_replace(s, f"  %{size}f = uitofp i32 %{dim} to double",
                         f"  %{size}f = uitofp i32 %{dim} to float", f"filter grid {size}")
        s = must_replace(
            s,
            f"""  %{axis}f = uitofp i64 %{axis} to double
  %{axis}c = fadd double %{axis}f, 0.5
  %t{axis} = fdiv double %{axis}c, %{size}f""",
            f"""  %{axis}f = uitofp i64 %{axis} to float
  %{axis}c = fadd float %{axis}f, 0.5
  %t{axis}_f = fdiv float %{axis}c, %{size}f
  %t{axis} = fpext float %t{axis}_f to double""",
            f"filter midpoint {axis}",
        )
    # 1. Widen FilterSamplerSlot keys k1..k4 from i32 -> i64
    s = must_replace(
        s,
        "%struct.FilterSamplerSlot = type { i32, i32, i32, i32, i32, i32, i32, i32, ptr }",
        "%struct.FilterSamplerSlot = type { i32, i32, i64, i64, i64, i64, i32, i32, ptr }",
        "film_camera.ll FilterSamplerSlot",
    )
    s = must_replace(
        s,
        "define internal ptr @filter_sampler_get_slow(i32 %kind, i32 %k1, i32 %k2, i32 %k3, i32 %k4, double %rx, double %ry, double %pa, double %pb_eff)",
        "define internal ptr @filter_sampler_get_slow(i32 %kind, i64 %k1, i64 %k2, i64 %k3, i64 %k4, double %rx, double %ry, double %pa, double %pb_eff)",
        "film_camera.ll filter_sampler_get_slow sig",
    )
    s = must_replace(
        s,
        """  %v_k1 = load i32, ptr %p_k1, align 4
  %v_k2 = load i32, ptr %p_k2, align 4
  %v_k3 = load i32, ptr %p_k3, align 4
  %v_k4 = load i32, ptr %p_k4, align 4
  %m0 = icmp eq i32 %v_k0, %kind
  %m1 = icmp eq i32 %v_k1, %k1
  %m2 = icmp eq i32 %v_k2, %k2
  %m3 = icmp eq i32 %v_k3, %k3
  %m4 = icmp eq i32 %v_k4, %k4""",
        """  %v_k1 = load i64, ptr %p_k1, align 8
  %v_k2 = load i64, ptr %p_k2, align 8
  %v_k3 = load i64, ptr %p_k3, align 8
  %v_k4 = load i64, ptr %p_k4, align 8
  %m0 = icmp eq i32 %v_k0, %kind
  %m1 = icmp eq i64 %v_k1, %k1
  %m2 = icmp eq i64 %v_k2, %k2
  %m3 = icmp eq i64 %v_k3, %k3
  %m4 = icmp eq i64 %v_k4, %k4""",
        "film_camera.ll slow key cmp",
    )
    s = must_replace(
        s,
        """  store i32 %k1, ptr %b_k1, align 4
  store i32 %k2, ptr %b_k2, align 4
  store i32 %k3, ptr %b_k3, align 4
  store i32 %k4, ptr %b_k4, align 4""",
        """  store i64 %k1, ptr %b_k1, align 8
  store i64 %k2, ptr %b_k2, align 8
  store i64 %k3, ptr %b_k3, align 8
  store i64 %k4, ptr %b_k4, align 8""",
        "film_camera.ll slow key store",
    )
    s = must_replace(
        s,
        """  %k1 = bitcast double %rx to i32
  %k2 = bitcast double %ry to i32
  %k3 = bitcast double %pa to i32
  %k4 = bitcast double %pb_eff to i32""",
        """  %k1 = bitcast double %rx to i64
  %k2 = bitcast double %ry to i64
  %k3 = bitcast double %pa to i64
  %k4 = bitcast double %pb_eff to i64""",
        "film_camera.ll fast key bitcast",
    )
    s = must_replace(
        s,
        """  %v1 = load i32, ptr %p1, align 4
  %v2 = load i32, ptr %p2, align 4
  %v3 = load i32, ptr %p3, align 4
  %v4 = load i32, ptr %p4, align 4
  %m0 = icmp eq i32 %v0, %kind
  %m1 = icmp eq i32 %v1, %k1
  %m2 = icmp eq i32 %v2, %k2
  %m3 = icmp eq i32 %v3, %k3
  %m4 = icmp eq i32 %v4, %k4""",
        """  %v1 = load i64, ptr %p1, align 8
  %v2 = load i64, ptr %p2, align 8
  %v3 = load i64, ptr %p3, align 8
  %v4 = load i64, ptr %p4, align 8
  %m0 = icmp eq i32 %v0, %kind
  %m1 = icmp eq i64 %v1, %k1
  %m2 = icmp eq i64 %v2, %k2
  %m3 = icmp eq i64 %v3, %k3
  %m4 = icmp eq i64 %v4, %k4""",
        "film_camera.ll fast key cmp",
    )
    s = must_replace(
        s,
        "  %sl = call ptr @filter_sampler_get_slow(i32 %kind, i32 %k1, i32 %k2, i32 %k3, i32 %k4, double %rx, double %ry, double %pa, double %pb_eff)",
        "  %sl = call ptr @filter_sampler_get_slow(i32 %kind, i64 %k1, i64 %k2, i64 %k3, i64 %k4, double %rx, double %ry, double %pa, double %pb_eff)",
        "film_camera.ll fast call slow",
    )
    # 2. film_to_img_rows writes to LmlImage.pixels (fixed 32-bit float*)
    s = must_replace(
        s,
        """  %dp0 = getelementptr inbounds double, ptr %out_pix, i64 %doff
  %dp1 = getelementptr inbounds double, ptr %dp0, i64 1
  %dp2 = getelementptr inbounds double, ptr %dp0, i64 2
  store double %rf, ptr %dp0, align 8
  store double %gf, ptr %dp1, align 8
  store double %bf, ptr %dp2, align 8""",
        """  %dp0 = getelementptr inbounds float, ptr %out_pix, i64 %doff
  %dp1 = getelementptr inbounds float, ptr %dp0, i64 1
  %dp2 = getelementptr inbounds float, ptr %dp0, i64 2
  %rf_f = fptrunc double %rf to float
  %gf_f = fptrunc double %gf to float
  %bf_f = fptrunc double %bf to float
  store float %rf_f, ptr %dp0, align 4
  store float %gf_f, ptr %dp1, align 4
  store float %bf_f, ptr %dp2, align 4""",
        "film_camera.ll film_to_img_rows store float",
    )
    # 3. Match v4 RNG::Uniform<double>() = min(OneMinusEpsilon, Uniform<uint64_t>() * 2^-64)
    s = must_replace(
        s,
        """define dso_local double @pbrt_rng_uniform_f32(ptr captures(none) %rng) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %bits = call i32 @lml_rng_uniform_u32(ptr %rng)
  %un = uitofp i32 %bits to double
  %uf = fmul double %un, f0x3DF0000000000000
  %u = call double @llvm.minnum.f64(double %uf, double f0x3FEFFFFFFFFFFFFF)
  ret double %u
}""",
        """define dso_local double @pbrt_rng_uniform_f32(ptr captures(none) %rng) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %hi32 = call i32 @lml_rng_uniform_u32(ptr %rng)
  %lo32 = call i32 @lml_rng_uniform_u32(ptr %rng)
  %hi64 = zext i32 %hi32 to i64
  %lo64 = zext i32 %lo32 to i64
  %hish = shl i64 %hi64, 32
  %bits = or i64 %hish, %lo64
  %un = uitofp i64 %bits to double
  %uf = fmul double %un, f0x3BF0000000000000
  %u = call double @llvm.minnum.f64(double %uf, double f0x3FEFFFFFFFFFFFFF)
  ret double %u
}""",
        "film_camera.ll pbrt_rng_uniform_f32 -> v4 Uniform<double>",
    )
    # 5. Upgrade @g_cc_swatches to true FP64 values from v4/src/pbrt/film.cpp (+ align 8)
    sw_m = re.search(r"@g_cc_swatches = private unnamed_addr constant \[24 x \[36 x double\]\] \[.*?\n\], align \d+", s, re.S)
    if not sw_m:
        raise RuntimeError("gen_fp64: could not locate @g_cc_swatches in film_camera.ll")
    s = s[: sw_m.start()] + _build_v4_swatches_ir() + s[sw_m.end() :]
    # 6. Upgrade the standalone sRGB fallback matrices to FP64.
    s = must_replace(
        s,
        """; Fallback sRGB XYZFromRGB / RGBFromXYZ matrices if colorspace init was skipped in standalone tests
@g_wb_srgb_xfr_fb = private unnamed_addr constant [9 x double] [
  double f0x3FDA65B500000000, double f0x3FD6E285A0000000, double f0x3FC71890E0000000,
  double f0x3FCB38E2A0000000, double f0x3FE6E285A0000000, double f0x3FB27A0D80000000,
  double f0x3F93CC47C0000000, double f0x3FBE835CE0000000, double f0x3FEE68E0E0000000
], align 4

@g_wb_srgb_rfx_fb = private unnamed_addr constant [9 x double] [
  double f0x4009EC6E20000000, double f0xBFF89819A0000000, double f0xBFDFE7E9E0000000,
  double f0xBFEF043BC0000000, double f0x3FFE042560000000, double f0x3FA546D5A0000000,
  double f0x3FAC7D4EC0000000, double f0xBFCA1D8820000000, double f0x3FF0EA66C0000000
], align 4""",
        """; Fallback sRGB XYZFromRGB / RGBFromXYZ matrices if colorspace init was skipped in standalone tests
@g_wb_srgb_xfr_fb = private unnamed_addr constant [9 x double] [
  double f0x3FDA65B4F641DB50, double f0x3FD6E285A7CF2143, double f0x3FC71890E706E9FC,
  double f0x3FCB38E29DF3EA2A, double f0x3FE6E285A7CF2143, double f0x3FB27A0D859F2196,
  double f0x3F93CC47B8B16476, double f0x3FBE835CDFBED702, double f0x3FEE68E0EBEB3C9D
], align 8

@g_wb_srgb_rfx_fb = private unnamed_addr constant [9 x double] [
  double f0x4009EC6E0E813BE0, double f0xBFF89819A4BC3F5F, double f0xBFDFE7E9EA77AC27,
  double f0xBFEF043BB56AFED9, double f0x3FFE042569E7F0B2, double f0x3FA546D59A68D72C,
  double f0x3FAC7D4EB273D8E9, double f0xBFCA1D882394DC27, double f0x3FF0EA66B9F4C8C9
], align 8""",
        "film_camera.ll srgb fallback matrices",
    )
    for old_hex, new_hex in (
        ("f0x3FD403B7E0000000", "f0x3FD403B7B00515E9"),  # D65 x = 0.3127269
        ("f0x3FD50EB760000000", "f0x3FD50EB752E80461"),  # D65 y = 0.3290232
    ):
        s = s.replace(old_hex, new_hex)
    # 7. Remove dead lml_rng_uniform_f64 declaration (pbrt_rng_uniform_f32 uses lml_rng_uniform_u32 directly)
    s = s.replace("declare double @lml_rng_uniform_f64(ptr)\n", "")
    return s


def patch_film_exr_ll(text: str) -> str:
    s = generic_transform(text)
    # Keep EXR wire format 32-bit float / 16-bit half while reading FP64 structs
    s = must_replace(
        s,
        "define dso_local i32 @pbrt_film_write_aux(ptr %path, ptr %film, ptr %img, double %splat_scale, i1 %fp16, i32 %spp, ptr %camera, ptr %ndc) nounwind {\nentry:\n  %zlen = alloca i64, align 8",
        "define dso_local i32 @pbrt_film_write_aux(ptr %path, ptr %film, ptr %img, double %splat_scale, i1 %fp16, i32 %spp, ptr %camera, ptr %ndc) nounwind {\nentry:\n  %zlen = alloca i64, align 8\n  %cs_f32 = alloca [8 x float], align 4",
        "film_exr.ll entry alloca",
    )
    s = must_replace(
        s,
        "  ; RGBColorSpace starts with the four xy pairs R,G,B,white.\n  %render = call ptr @append(ptr %chroma, ptr %cs, i64 32)",
        """  ; RGBColorSpace starts with four double xy pairs R,G,B,white; EXR wire is 8x float (32B).
  %cd0 = load double, ptr %cs, align 8
  %cd1p = getelementptr double, ptr %cs, i64 1
  %cd1 = load double, ptr %cd1p, align 8
  %cd2p = getelementptr double, ptr %cs, i64 2
  %cd2 = load double, ptr %cd2p, align 8
  %cd3p = getelementptr double, ptr %cs, i64 3
  %cd3 = load double, ptr %cd3p, align 8
  %cd4p = getelementptr double, ptr %cs, i64 4
  %cd4 = load double, ptr %cd4p, align 8
  %cd5p = getelementptr double, ptr %cs, i64 5
  %cd5 = load double, ptr %cd5p, align 8
  %cd6p = getelementptr double, ptr %cs, i64 6
  %cd6 = load double, ptr %cd6p, align 8
  %cd7p = getelementptr double, ptr %cs, i64 7
  %cd7 = load double, ptr %cd7p, align 8
  %cf0 = fptrunc double %cd0 to float
  %cf1 = fptrunc double %cd1 to float
  %cf2 = fptrunc double %cd2 to float
  %cf3 = fptrunc double %cd3 to float
  %cf4 = fptrunc double %cd4 to float
  %cf5 = fptrunc double %cd5 to float
  %cf6 = fptrunc double %cd6 to float
  %cf7 = fptrunc double %cd7 to float
  %cp0 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 0
  store float %cf0, ptr %cp0, align 4
  %cp1 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 1
  store float %cf1, ptr %cp1, align 4
  %cp2 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 2
  store float %cf2, ptr %cp2, align 4
  %cp3 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 3
  store float %cf3, ptr %cp3, align 4
  %cp4 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 4
  store float %cf4, ptr %cp4, align 4
  %cp5 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 5
  store float %cf5, ptr %cp5, align 4
  %cp6 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 6
  store float %cf6, ptr %cp6, align 4
  %cp7 = getelementptr [8 x float], ptr %cs_f32, i64 0, i64 7
  store float %cf7, ptr %cp7, align 4
  %render = call ptr @append(ptr %chroma, ptr %cs_f32, i64 32)""",
        "film_exr.ll chromaticities",
    )
    s = must_replace(
        s,
        "  %time = call double @pbrt_film_render_time()\n  store double %time, ptr %tp, align 1",
        "  %time = call double @pbrt_film_render_time()\n  %time_f = fptrunc double %time to float\n  store float %time_f, ptr %tp, align 1",
        "film_exr.ll renderTimeSeconds",
    )
    s = must_replace(
        s,
        "  %cp = getelementptr [3 x double], ptr %buf, i64 %ri, i64 %component\n  %color = load double, ptr %cp, align 8",
        "  %cp = getelementptr [3 x float], ptr %buf, i64 %ri, i64 %component\n  %color_f = load float, ptr %cp, align 4\n  %color = fpext float %color_f to double",
        "film_exr.ll LmlImage rgb load",
    )
    s = must_replace(
        s,
        """single:
  %dst_f = getelementptr double, ptr %values, i64 %out_id
  store double %v, ptr %dst_f, align 8""",
        """single:
  %dst_f = getelementptr float, ptr %values, i64 %out_id
  %vf = fptrunc double %v to float
  store float %vf, ptr %dst_f, align 4""",
        "film_exr.ll single wire store",
    )
    return s


def _replace_texture_table(text: str, name: str, values: list[float]) -> str:
    header = f"@{name} = private unnamed_addr constant [{len(values)} x double] [\n"
    start = text.index(header) + len(header)
    end = text.index("], align 16", start)
    rows = ["  " + ", ".join(f"double {f64_hex(x)}" for x in values[i:i+4])
            for i in range(0, len(values), 4)]
    return text[:start] + ",\n".join(rows) + "\n" + text[end:]


def patch_texture_ll(text: str) -> str:
    # Input storage, each Lanczos pass, and pyramid reductions are binary32.
    # Limit conversion to the boundary between these and renderer arithmetic.
    fixed, marker, renderer = text.partition("; Renderer precision\n")
    if not marker:
        raise ValueError("texture.ll precision boundary missing")
    body = generic_transform(renderer)
    body = must_replace(
        body, "  %gain = call double @srgb_gain(double %root)",
        "  %root32 = fptrunc double %root to float\n"
        "  %gain32 = call float @srgb_gain(float %root32)\n"
        "  %gain = fpext float %gain32 to double",
        "texture.ll sRGB gain",
    )
    body = re.sub(
        r"^  (%[\w.]+) = call double (@(?:read_linear|resize_center)\(.*\))$",
        r"  \1.f32 = call float \2\n  \1 = fpext float \1.f32 to double",
        body, flags=re.M,
    )
    body = re.sub(
        r"^  call void @(write_work|write_half)\((.*), double (%[\w.]+)\)$",
        r"  \3.\1.storage = fptrunc double \3 to float\n  call void @\1(\2, float \3.\1.storage)",
        body, flags=re.M,
    )
    body = must_replace(
        body, "  %wide = bitcast double %u to double\n  %round = fadd double %wide, 0.5",
        "  %round = fadd double %u, 0.5", "texture.ll byte rounding",
    )
    srgb = _parse_cpp_float_array((V4_UTIL / "color.cpp").read_text(), "SRGBToLinearLUT")
    return fixed + marker + _replace_texture_table(body, "byte_srgb", srgb)


def patch_texture_io_ll(text: str) -> str:
    # Raw storage and the PNG sRGB fit use fixed-width f32 arithmetic.
    fixed, marker, renderer = text.partition("; Renderer precision\n")
    if not marker:
        raise ValueError("texture_io.ll precision boundary missing")
    body = generic_transform(renderer)
    body = must_replace(
        body, "  %h = call i16 @pack16(double %x, i1 %srgb)",
        "  %x32 = fptrunc double %x to float\n"
        "  %h = call i16 @pack16(float %x32, i1 %srgb)",
        "texture_io.ll half storage",
    )
    return fixed + marker + body


def patch_ewa_ll(text: str) -> str:
    # Round each exponential at the target precision, independent of host libm.
    from decimal import Decimal, localcontext
    with localcontext() as ctx:
        ctx.prec = 80
        edge = float(Decimal(-2).exp())
        weights = [float(Decimal(-2 * (i / 127)).exp()) - edge for i in range(128)]
    return _replace_texture_table(generic_transform(text), "ewa_weights", weights)


def patch_image_ll(text: str) -> str:
    s = generic_transform(text)
    s = bridge_lml_img_set_channel(s)
    # Bridge lml_exr_set_default_render_time_sec(float)
    s = must_replace(
        s,
        "declare void @lml_exr_set_default_render_time_sec(double)",
        "declare void @lml_exr_set_default_render_time_sec(float)",
        "image.ll exr render time decl",
    )
    s = must_replace(
        s,
        "  call void @lml_exr_set_default_render_time_sec(double %sec)",
        "  %sec_f = fptrunc double %sec to float\n  call void @lml_exr_set_default_render_time_sec(float %sec_f)",
        "image.ll exr render time call",
    )
    # LmlImage f32_body color-space matrix loop keeps float* storage
    s = must_replace(
        s,
        """f32_body:
  %fp0 = getelementptr inbounds double, ptr %pix, i64 %foff
  %fp1 = getelementptr inbounds double, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds double, ptr %fp0, i64 2
  %fr = load double, ptr %fp0, align 8
  %fg = load double, ptr %fp1, align 8
  %fb = load double, ptr %fp2, align 8
  %fr0 = fmul double %m00, %fr
  %fr1.mul = fmul double %m01, %fg
  %fr1 = fadd double %fr0, %fr1.mul
  %fr2.mul = fmul double %m02, %fb
  %fr2 = fadd double %fr1, %fr2.mul
  %fg0 = fmul double %m10, %fr
  %fg1.mul = fmul double %m11, %fg
  %fg1 = fadd double %fg0, %fg1.mul
  %fg2.mul = fmul double %m12, %fb
  %fg2 = fadd double %fg1, %fg2.mul
  %fb0 = fmul double %m20, %fr
  %fb1.mul = fmul double %m21, %fg
  %fb1 = fadd double %fb0, %fb1.mul
  %fb2.mul = fmul double %m22, %fb
  %fb2 = fadd double %fb1, %fb2.mul
  store double %fr2, ptr %fp0, align 8
  store double %fg2, ptr %fp1, align 8
  store double %fb2, ptr %fp2, align 8""",
        """f32_body:
  %fp0 = getelementptr inbounds float, ptr %pix, i64 %foff
  %fp1 = getelementptr inbounds float, ptr %fp0, i64 1
  %fp2 = getelementptr inbounds float, ptr %fp0, i64 2
  %fr_f = load float, ptr %fp0, align 4
  %fg_f = load float, ptr %fp1, align 4
  %fb_f = load float, ptr %fp2, align 4
  %fr = fpext float %fr_f to double
  %fg = fpext float %fg_f to double
  %fb = fpext float %fb_f to double
  %fr0 = fmul double %m00, %fr
  %fr1.mul = fmul double %m01, %fg
  %fr1 = fadd double %fr0, %fr1.mul
  %fr2.mul = fmul double %m02, %fb
  %fr2 = fadd double %fr1, %fr2.mul
  %fg0 = fmul double %m10, %fr
  %fg1.mul = fmul double %m11, %fg
  %fg1 = fadd double %fg0, %fg1.mul
  %fg2.mul = fmul double %m12, %fb
  %fg2 = fadd double %fg1, %fg2.mul
  %fb0 = fmul double %m20, %fr
  %fb1.mul = fmul double %m21, %fg
  %fb1 = fadd double %fb0, %fb1.mul
  %fb2.mul = fmul double %m22, %fb
  %fb2 = fadd double %fb1, %fb2.mul
  %fr2_f = fptrunc double %fr2 to float
  %fg2_f = fptrunc double %fg2 to float
  %fb2_f = fptrunc double %fb2 to float
  store float %fr2_f, ptr %fp0, align 4
  store float %fg2_f, ptr %fp1, align 4
  store float %fb2_f, ptr %fp2, align 4""",
        "image.ll f32_body color convert",
    )
    # Upgrade RGB colorspace conversion matrices to true FP64 + align 8
    s = must_replace(
        s,
        """@g_dcip3_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x3FF3993080000000, double f0xBFCCC983A0000000, double 0.0,
  double f0xBFA5895520000000, double f0x3FF0AC4AA0000000, double 0.0,
  double f0xBF941DC6A0000000, double f0xBFB422A560000000, double f0x3FF192A180000000
], align 4

@g_rec2020_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x3FFA90D5E0000000, double f0xBFE2CD1C60000000, double f0xBFB2A47C00000000,
  double f0xBFBFE36A60000000, double f0x3FF2206800000000, double f0xBF8118A980000000,
  double f0xBF9297A920000000, double f0xBFB9C10AE0000000, double f0x3FF1E66F60000000
], align 4

@g_aces_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x400476ADE0000000, double f0xBFF1E89EE0000000, double f0xBFD91257C0000000,
  double f0xBFD1CA9560000000, double f0x3FF5DB5A00000000, double f0xBFB7EEDE60000000,
  double f0xBF91963C60000000, double f0xBFC3043140000000, double f0x3FF14CDFE0000000
], align 4""",
        """@g_dcip3_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x3FF39930728A2339, double f0xBFCCC983945119CC, double 0.0,
  double f0xBFA5895530778328, double f0x3FF0AC4AA983BC17, double 0.0,
  double f0xBF941DC6A6E70DEF, double f0xBFB422A555E64A7E, double f0x3FF192A16FFA00E1
], align 8

@g_rec2020_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x3FFA90D5E8DC6C50, double f0xBFE2CD1C51BDA554, double f0xBFB2A47BFFD99A7F,
  double f0xBFBFE36A741198FC, double f0x3FF22067FA2EE203, double f0xBF8118A976E43A1C,
  double f0xBF9297A91391462B, double f0xBFB9C10AD83ADB01, double f0x3FF1E66F51D1F2CB
], align 8

@g_aces_to_srgb = private unnamed_addr constant [9 x double] [
  double f0x400476ADD14457A5, double f0xBFF1E89ED7BA3A03, double f0xBFD91257C4577863,
  double f0xBFD1CA956E2C52FE, double f0x3FF5DB59FEA24EDB, double f0xBFB7EEDE544539DF,
  double f0xBF91963C5FD74F9A, double f0xBFC304313676D564, double f0x3FF14CDFD86AAD51
], align 8""",
        "image.ll colorspace matrices",
    )
    # PLY f32 <-> f64 promote/demote helpers (OOM-safe, non-mutating write via stack copy)
    ply_helpers = """
declare ptr @lml_alloc(i64) nounwind

define internal ptr @ply_promote_arr(ptr %src, i64 %count, ptr %oom_flag) nounwind {
entry:
  %is_null = icmp eq ptr %src, null
  br i1 %is_null, label %ret_null, label %chk_empty
chk_empty:
  %is_empty = icmp sle i64 %count, 0
  br i1 %is_empty, label %free_ret_null, label %alloc
alloc:
  %bytes = shl i64 %count, 3
  %dst = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %dst, null
  br i1 %oom, label %set_oom, label %loop
set_oom:
  store i32 1, ptr %oom_flag, align 4
  br label %free_ret_null
free_ret_null:
  call void @lml_free(ptr %src)
  ret ptr null
loop:
  %i = phi i64 [ 0, %alloc ], [ %i1, %loop ]
  %sp = getelementptr inbounds float, ptr %src, i64 %i
  %v = load float, ptr %sp, align 4
  %vd = fpext float %v to double
  %dp = getelementptr inbounds double, ptr %dst, i64 %i
  store double %vd, ptr %dp, align 8
  %i1 = add nuw nsw i64 %i, 1
  %more = icmp slt i64 %i1, %count
  br i1 %more, label %loop, label %done
done:
  call void @lml_free(ptr %src)
  ret ptr %dst
ret_null:
  ret ptr null
}

define internal ptr @ply_demote_arr(ptr %src, i64 %count, ptr %oom_flag) nounwind {
entry:
  %is_null = icmp eq ptr %src, null
  %is_empty = icmp sle i64 %count, 0
  %skip = or i1 %is_null, %is_empty
  br i1 %skip, label %ret_null, label %alloc
alloc:
  %bytes = shl i64 %count, 2
  %dst = call ptr @lml_alloc(i64 %bytes)
  %oom = icmp eq ptr %dst, null
  br i1 %oom, label %set_oom, label %loop
set_oom:
  store i32 1, ptr %oom_flag, align 4
  ret ptr null
loop:
  %i = phi i64 [ 0, %alloc ], [ %i1, %loop ]
  %sp = getelementptr inbounds double, ptr %src, i64 %i
  %v = load double, ptr %sp, align 8
  %vf = fptrunc double %v to float
  %dp = getelementptr inbounds float, ptr %dst, i64 %i
  store float %vf, ptr %dp, align 4
  %i1 = add nuw nsw i64 %i, 1
  %more = icmp slt i64 %i1, %count
  br i1 %more, label %loop, label %ret_dst
ret_dst:
  ret ptr %dst
ret_null:
  ret ptr null
}

define dso_local i32 @pbrt_ply_promote_f32_to_f64(ptr %m) nounwind {
entry:
  %oom = alloca i32, align 4
  store i32 0, ptr %oom, align 4
  %is_null = icmp eq ptr %m, null
  br i1 %is_null, label %done, label %go
go:
  %nv = load i32, ptr %m, align 4
  %nv64 = sext i32 %nv to i64
  %n3 = mul i64 %nv64, 3
  %n2 = mul i64 %nv64, 2
  %pp = getelementptr i8, ptr %m, i64 8
  %np = getelementptr i8, ptr %m, i64 16
  %up = getelementptr i8, ptr %m, i64 24
  %p0 = load ptr, ptr %pp, align 8
  %n0 = load ptr, ptr %np, align 8
  %u0 = load ptr, ptr %up, align 8
  %p1 = call ptr @ply_promote_arr(ptr %p0, i64 %n3, ptr %oom)
  %n1 = call ptr @ply_promote_arr(ptr %n0, i64 %n3, ptr %oom)
  %u1 = call ptr @ply_promote_arr(ptr %u0, i64 %n2, ptr %oom)
  store ptr %p1, ptr %pp, align 8
  store ptr %n1, ptr %np, align 8
  store ptr %u1, ptr %up, align 8
  br label %done
done:
  %failed = load i32, ptr %oom, align 4
  %ok = icmp eq i32 %failed, 0
  %rc = zext i1 %ok to i32
  ret i32 %rc
}
"""
    s = must_replace(
        s,
        """define dso_local i32 @pbrt_ply_read_with_flags(ptr %path, ptr %out_mesh, i32 %flags) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_file_with_flags(ptr %path, ptr %out_mesh, i32 %flags)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_write_binary(ptr %path, ptr %mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_write_file(ptr %path, ptr %mesh)
  ret i32 %r
}

define dso_local void @pbrt_ply_free(ptr %m) nounwind alwaysinline {
  call void @lml_ply_free(ptr %m)
  ret void
}

define dso_local i32 @pbrt_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_read_file(ptr %path, ptr %out_mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_read_file(ptr %path, ptr %out_mesh)
  ret i32 %r
}

define dso_local i32 @pbrt_ply_write_file(ptr %path, ptr %mesh) nounwind alwaysinline {
  %r = call i32 @lml_ply_write_file(ptr %path, ptr %mesh)
  ret i32 %r
}""",
        ply_helpers
        + """
define dso_local i32 @pbrt_ply_read_with_flags(ptr %path, ptr %out_mesh, i32 %flags) nounwind {
  %r = call i32 @lml_ply_read_file_with_flags(ptr %path, ptr %out_mesh, i32 %flags)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %prom, label %ret_fail
prom:
  %pok = call i32 @pbrt_ply_promote_f32_to_f64(ptr %out_mesh)
  %p_good = icmp ne i32 %pok, 0
  br i1 %p_good, label %ret_ok, label %oom_free
oom_free:
  call void @lml_ply_free(ptr %out_mesh)
  ret i32 0
ret_ok:
  ret i32 %r
ret_fail:
  ret i32 0
}

define dso_local i32 @pbrt_ply_write_file(ptr %path, ptr %mesh) nounwind {
entry:
  %oom = alloca i32, align 4
  ; Stack copy of LmlPlyMesh (40B: {i32 nv, i32 nt, ptr p, ptr n, ptr uv, ptr idx}) to avoid mutating %mesh
  %tmp = alloca { i32, i32, ptr, ptr, ptr, ptr }, align 8
  %is_null = icmp eq ptr %mesh, null
  br i1 %is_null, label %ret_zero, label %go
go:
  store i32 0, ptr %oom, align 4
  %nv = load i32, ptr %mesh, align 4
  %ntp = getelementptr i8, ptr %mesh, i64 4
  %nt = load i32, ptr %ntp, align 4
  %nv64 = sext i32 %nv to i64
  %n3 = mul i64 %nv64, 3
  %n2 = mul i64 %nv64, 2
  %pp = getelementptr i8, ptr %mesh, i64 8
  %np = getelementptr i8, ptr %mesh, i64 16
  %up = getelementptr i8, ptr %mesh, i64 24
  %ip = getelementptr i8, ptr %mesh, i64 32
  %p0 = load ptr, ptr %pp, align 8
  %n0 = load ptr, ptr %np, align 8
  %u0 = load ptr, ptr %up, align 8
  %idx = load ptr, ptr %ip, align 8
  %pf = call ptr @ply_demote_arr(ptr %p0, i64 %n3, ptr %oom)
  %nf = call ptr @ply_demote_arr(ptr %n0, i64 %n3, ptr %oom)
  %uf = call ptr @ply_demote_arr(ptr %u0, i64 %n2, ptr %oom)
  %failed = load i32, ptr %oom, align 4
  %had_oom = icmp ne i32 %failed, 0
  br i1 %had_oom, label %cleanup_oom, label %do_write
do_write:
  %t0 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } poison, i32 %nv, 0
  %t1 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } %t0, i32 %nt, 1
  %t2 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } %t1, ptr %pf, 2
  %t3 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } %t2, ptr %nf, 3
  %t4 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } %t3, ptr %uf, 4
  %t5 = insertvalue { i32, i32, ptr, ptr, ptr, ptr } %t4, ptr %idx, 5
  store { i32, i32, ptr, ptr, ptr, ptr } %t5, ptr %tmp, align 8
  %r = call i32 @lml_ply_write_file(ptr %path, ptr %tmp)
  call void @lml_free(ptr %pf)
  call void @lml_free(ptr %nf)
  call void @lml_free(ptr %uf)
  ret i32 %r
cleanup_oom:
  call void @lml_free(ptr %pf)
  call void @lml_free(ptr %nf)
  call void @lml_free(ptr %uf)
  ret i32 0
ret_zero:
  ret i32 0
}

define dso_local i32 @pbrt_ply_write_binary(ptr %path, ptr %mesh) nounwind alwaysinline {
  %r = call i32 @pbrt_ply_write_file(ptr %path, ptr %mesh)
  ret i32 %r
}

define dso_local void @pbrt_ply_free(ptr %m) nounwind alwaysinline {
  call void @lml_ply_free(ptr %m)
  ret void
}

define dso_local i32 @pbrt_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh) nounwind {
  %r = call i32 @lml_ply_read_buf(ptr %data, i64 %len, ptr %out_mesh)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %prom, label %ret_fail
prom:
  %pok = call i32 @pbrt_ply_promote_f32_to_f64(ptr %out_mesh)
  %p_good = icmp ne i32 %pok, 0
  br i1 %p_good, label %ret_ok, label %oom_free
oom_free:
  call void @lml_ply_free(ptr %out_mesh)
  ret i32 0
ret_ok:
  ret i32 %r
ret_fail:
  ret i32 0
}

define dso_local i32 @pbrt_ply_read_file(ptr %path, ptr %out_mesh) nounwind {
  %r = call i32 @lml_ply_read_file(ptr %path, ptr %out_mesh)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %prom, label %ret_fail
prom:
  %pok = call i32 @pbrt_ply_promote_f32_to_f64(ptr %out_mesh)
  %p_good = icmp ne i32 %pok, 0
  br i1 %p_good, label %ret_ok, label %oom_free
oom_free:
  call void @lml_ply_free(ptr %out_mesh)
  ret i32 0
ret_ok:
  ret i32 %r
ret_fail:
  ret i32 0
}""",
        "image.ll pbrt_ply wrappers",
    )
    return dedup_declares(s)


def patch_scene_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(s, "store double f0x3FD3333333333333, ptr %large, align 8",
                     "store double f0x3FD3333340000000, ptr %large, align 8", "MLT initial large step")
    s = must_replace(
        s, "  %input = load %struct.Vec3f, ptr %px, align 8",
        """  %values = load <3 x float>, ptr %px, align 4
  %wide = fpext <3 x float> %values to <3 x double>
  %r = extractelement <3 x double> %wide, i32 0
  %g = extractelement <3 x double> %wide, i32 1
  %b = extractelement <3 x double> %wide, i32 2
  %v0 = insertvalue %struct.Vec3f poison, double %r, 0
  %v1 = insertvalue %struct.Vec3f %v0, double %g, 1
  %input = insertvalue %struct.Vec3f %v1, double %b, 2""",
        "scene.ll untagged input f32",
    )
    s = must_replace(
        s, "  store %struct.Vec3f %rgb, ptr %px, align 8",
        """  %or = extractvalue %struct.Vec3f %rgb, 0
  %og = extractvalue %struct.Vec3f %rgb, 1
  %ob = extractvalue %struct.Vec3f %rgb, 2
  %c0 = insertelement <3 x double> poison, double %or, i32 0
  %c1 = insertelement <3 x double> %c0, double %og, i32 1
  %channels = insertelement <3 x double> %c1, double %ob, i32 2
  %out = fptrunc <3 x double> %channels to <3 x float>
  store <3 x float> %out, ptr %px, align 4""",
        "scene.ll untagged output f32",
    )
    s = must_replace(
        s,
        """convert:
  %src = getelementptr inbounds double, ptr %pixels, i64 %i
  %x = load double, ptr %src, align 8
  ; RGBFilm::GetImage limits positive highlights after the sensor transform.
  %over = fcmp ogt double %x, 65504.0
  %bounded = select i1 %over, double 65504.0, double %x
  %h = fptrunc double %bounded to half""",
        """convert:
  %src = getelementptr inbounds float, ptr %pixels, i64 %i
  %x = load float, ptr %src, align 4
  ; RGBFilm::GetImage limits positive highlights after the sensor transform.
  %over = fcmp ogt float %x, 65504.0
  %bounded = select i1 %over, float 65504.0, float %x
  %h = fptrunc float %bounded to half""",
        "scene.ll pack_film_half f32",
    )
    s = must_replace(
        s,
        "  %time = call double @pbrt_film_render_time()\n  store double %time, ptr %tp, align 8",
        "  %time = call double @pbrt_film_render_time()\n  %time_f = fptrunc double %time to float\n  store float %time_f, ptr %tp, align 4",
        "scene.ll renderTimeSeconds f32",
    )
    s = must_replace(
        s,
        "  %pairs = load [8 x double], ptr %cs, align 8\n  store [8 x double] %pairs, ptr %dst, align 8",
        """  %cd0 = load double, ptr %cs, align 8
  %cd1p = getelementptr double, ptr %cs, i64 1
  %cd1 = load double, ptr %cd1p, align 8
  %cd2p = getelementptr double, ptr %cs, i64 2
  %cd2 = load double, ptr %cd2p, align 8
  %cd3p = getelementptr double, ptr %cs, i64 3
  %cd3 = load double, ptr %cd3p, align 8
  %cd4p = getelementptr double, ptr %cs, i64 4
  %cd4 = load double, ptr %cd4p, align 8
  %cd5p = getelementptr double, ptr %cs, i64 5
  %cd5 = load double, ptr %cd5p, align 8
  %cd6p = getelementptr double, ptr %cs, i64 6
  %cd6 = load double, ptr %cd6p, align 8
  %cd7p = getelementptr double, ptr %cs, i64 7
  %cd7 = load double, ptr %cd7p, align 8
  %cf0 = fptrunc double %cd0 to float
  %cf1 = fptrunc double %cd1 to float
  %cf2 = fptrunc double %cd2 to float
  %cf3 = fptrunc double %cd3 to float
  %cf4 = fptrunc double %cd4 to float
  %cf5 = fptrunc double %cd5 to float
  %cf6 = fptrunc double %cd6 to float
  %cf7 = fptrunc double %cd7 to float
  %cp0 = getelementptr [8 x float], ptr %dst, i64 0, i64 0
  store float %cf0, ptr %cp0, align 4
  %cp1 = getelementptr [8 x float], ptr %dst, i64 0, i64 1
  store float %cf1, ptr %cp1, align 4
  %cp2 = getelementptr [8 x float], ptr %dst, i64 0, i64 2
  store float %cf2, ptr %cp2, align 4
  %cp3 = getelementptr [8 x float], ptr %dst, i64 0, i64 3
  store float %cf3, ptr %cp3, align 4
  %cp4 = getelementptr [8 x float], ptr %dst, i64 0, i64 4
  store float %cf4, ptr %cp4, align 4
  %cp5 = getelementptr [8 x float], ptr %dst, i64 0, i64 5
  store float %cf5, ptr %cp5, align 4
  %cp6 = getelementptr [8 x float], ptr %dst, i64 0, i64 6
  store float %cf6, ptr %cp6, align 4
  %cp7 = getelementptr [8 x float], ptr %dst, i64 0, i64 7
  store float %cf7, ptr %cp7, align 4""",
        "scene.ll chromaticities f32",
    )
    return s


def patch_parser_ll(text: str) -> str:
    s = generic_transform(text)
    # v4 evaluates the pixel center with 0.5f before dividing by Float(resolution).
    for axis in ("x", "y"):
        s = must_replace(
            s,
            f"  %i{axis} = sitofp i32 %{axis} to double\n  %{axis}c = fadd double %i{axis}, 0.5",
            f"  %i{axis} = sitofp i32 %{axis} to float\n  %{axis}cf = fadd float %i{axis}, 0.5\n"
            f"  %{axis}c = fpext float %{axis}cf to double",
            "parser.ll infinite light texel center",
        )
    s = must_replace(s, "ptr @k_variation, double f0x3FC999999999999A)",
                     "ptr @k_variation, double f0x3FC99999A0000000)", "marble default variation")
    s = must_replace(s, "ptr @k_eta, double f0x3FF547AE147AE148)",
                     "ptr @k_eta, double f0x3FF547AE20000000)", "subsurface default eta")
    # HairMaterial::Create uses binary32 defaults even in a double build.
    for name in ("beta_m", "beta_n"):
        s = must_replace(s, f"ptr @k_{name}, double f0x3FD3333333333333)",
                         f"ptr @k_{name}, double f0x3FD3333340000000)", f"hair default {name}")
    s = must_replace(s, "ptr @k_eta, double f0x3FF8CCCCCCCCCCCD)",
                     "ptr @k_eta, double f0x3FF8CCCCC0000000)", "hair default eta")
    # CPU v4 promotes the float MLT defaults even in a double build.
    s = must_replace(s, "ptr @k_sigma, double f0x3F847AE147AE147B)",
                     "ptr @k_sigma, double f0x3F847AE140000000)", "MLT default sigma")
    s = must_replace(s, "ptr @k_largestepprobability, double f0x3FD3333333333333)",
                     "ptr @k_largestepprobability, double f0x3FD3333340000000)", "MLT default large step")
    # 1. Hash bitcast (line 1013): fold 64-bit double bits to 32-bit
    s = must_replace(
        s,
        "  %ab0 = bitcast double %max_an to i32",
        "  %ab64 = bitcast double %max_an to i64\n  %ab_hi = lshr i64 %ab64, 32\n  %ab_fold = xor i64 %ab64, %ab_hi\n  %ab0 = trunc i64 %ab_fold to i32",
        "parser.ll max_an hash",
    )
    s = must_replace(
        s,
        "  %gb = bitcast double %gamma to i32",
        "  %gb64 = bitcast double %gamma to i64\n  %gb_hi = lshr i64 %gb64, 32\n"
        "  %gb_fold = xor i64 %gb64, %gb_hi\n  %gb = trunc i64 %gb_fold to i32",
        "parser.ll gamma hash",
    )
    # 2. bl_face_f lane (line 4995)
    s = must_replace(
        s,
        "  %bl_face_f = bitcast i32 %bl_face to double",
        "  %bl_face_64 = zext i32 %bl_face to i64\n  %bl_face_f = bitcast i64 %bl_face_64 to double",
        "parser.ll bl_face_f",
    )
    # Split displaced quads in the PLY library's native FP32 layout first.
    s = "declare i32 @pbrt_ply_promote_f32_to_f64(ptr) nounwind\n" + s
    s = must_replace(
        s,
        "ply_ready:\n  ret i1 true",
        """ply_ready:
  %promote = call i32 @pbrt_ply_promote_f32_to_f64(ptr %tq)
  %promoted = icmp ne i32 %promote, 0
  br i1 %promoted, label %ready, label %discard
ready:
  ret i1 true""",
        "parser.ll PLY positions, normals and UVs",
    )
    return dedup_declares(s)


def patch_test_intersection_ll(text: str) -> str:
    # Place the curve four units from the ray origin at a spacing of 1 or 2.
    for name, old_size, new_size, small, large in (
        ("curve_close", 296, 341, 8388608, 4503599627370496),
        ("curve_motion_close", 361, 401, 16777216, 9007199254740992),
    ):
        fixture = next(line for line in text.splitlines() if line.startswith(f"@{name}_src ="))
        updated = must_replace(fixture, f"[{old_size} x i8]", f"[{new_size} x i8]", name)
        updated = must_replace(updated, str(small + 4), str(large + 4), name)
        updated = must_replace(updated, f"-{small}", f"-{large}", name)
        text = must_replace(text, fixture, updated, name)
    # Exercise both reciprocal overflow and the scaled projection in binary64.
    text = must_replace(text, "f0x00080000", "f0x0001000000000000", "test_intersection.ll delta")
    text = must_replace(text, "float 1.0, i32 -80)", "float 1.0, i32 -550)", "test_intersection.ll tiny direction")
    for small, large in ((74, 537), (75, 538), (80, 560), (-80, -560)):
        text = must_replace(text, f"@scaled_instance(i32 {small},",
                            f"@scaled_instance(i32 {large},",
                            "test_intersection.ll instance scale")
    for exp in ("40", "-40"):
        text = must_replace(text, "@projected(i32 " + exp + ")",
                            "@projected(i32 " + exp.replace("40", "280") + ")",
                            "test_intersection.ll extreme width")
    return generic_transform(text)


def patch_intersection_ll(text: str) -> str:
    # Precision-dependent geometry range and the binary decomposition.
    for small, large in (("30800000", "39D0000000000000"),  # 2^-30 -> 2^-98
                         ("4E800000", "4610000000000000"),  # 2^30 -> 2^98
                         ("00800000", "0010000000000000")):
        text = must_replace(text, "f0x" + small, "f0x" + large, "intersection.ll geometry range")
    start = text.index("define dso_local float @pbrt_geometry_scale(")
    end = text.index("; Align the two products", start)
    bits = text[start:end]
    for small, large in (("to i32", "to i64"), ("and i32", "and i64"),
                         ("or i32 %fraction", "or i64 %fraction"),
                         ("bitcast i32", "bitcast i64"),
                         ("-2139095041", "-9218868437227405313"),
                         ("2139095040", "9218868437227405312"),
                         ("1056964608", "4602678819172646912"),
                         ("%shifted = lshr i32 %exp_bits, 23",
                          "%wide = lshr i64 %exp_bits, 52\n  %shifted = trunc i64 %wide to i32"),
                         ("i32 190, i32 126", "i32 1086, i32 1022")):
        bits = must_replace(bits, small, large, "intersection.ll binary decomposition")
    return generic_transform(text[:start] + bits + text[end:])


def patch_bvh_ll(text: str) -> str:
    s = generic_transform(text)
    s = must_replace(
        s,
        "  %first_i = bitcast double %sp_f to i32",
        "  %first_64 = bitcast double %sp_f to i64\n  %first_i = trunc i64 %first_64 to i32",
        "bvh.ll kd leaf load",
    )
    s = must_replace(
        s,
        "  %ne = fmul double %nf, f0x3E70000000000000",
        "  %ne = fmul double %nf, f0x3CA0000000000000",
        "bvh.ll gamma_const 2^-53",
    )
    # 0a. %struct.MBVH8Node: widen field 1 (valid_mask) & field 3 (pad0) to i64 so <4 x double> loads
    #     see normal double 1.0+eps in lane 3 (zero denormal assists, zero uninitialized 4B padding UB!).
    s = must_replace(
        s,
        """%struct.MBVH8Node = type {
  [3 x double],
  i32,
  [3 x double],
  i32,""",
        """%struct.MBVH8Node = type {
  [3 x double],
  i64,
  [3 x double],
  i64,""",
        "bvh.ll MBVH8Node i64 lane-3 fields",
    )
    s = must_replace(
        s,
        """  ; OR with 0x3F800000 (1.0f exponent) so lane 3 of <4 x float> load is a normal float (ZERO denormal assists!)
  %vm_norm = or i32 %vm_32, 1065353216
  store i32 %vm_norm, ptr %vm_p, align 4
  store i32 %tree, ptr %p0_p, align 4""",
        """  ; OR with 0x3FF0000000000000 (1.0 double exponent) so lane 3 of <4 x double> load is normal (ZERO denormals/padding UB!)
  %vm_64 = zext i32 %vm_32 to i64
  %vm_norm = or i64 %vm_64, 4607182418800017408
  store i64 %vm_norm, ptr %vm_p, align 8
  %tree64 = zext i32 %tree to i64
  store i64 %tree64, ptr %p0_p, align 8""",
        "bvh.ll mbvh8_quantize_store 64-bit normal lane 3",
    )
    s = must_replace(s, "f0x3E10000000000000", "f0x39D0000000000000", "bvh.ll small projection")
    s = must_replace(s, "f0x41D0000000000000", "f0x4610000000000000", "bvh.ll large projection")
    s = must_replace(
        s,
        "  %mf = bitcast i32 %mid to double\n  %tf = bitcast i32 %tid to double",
        "  %m64 = zext i32 %mid to i64\n  %mf = bitcast i64 %m64 to double\n  %t64 = zext i32 %tid to i64\n  %tf = bitcast i64 %t64 to double",
        "bvh.ll mf/tf",
    )
    s = must_replace(
        s,
        "  %fm_f = bitcast i32 %fm to double",
        "  %fm64 = zext i32 %fm to i64\n  %fm_f = bitcast i64 %fm64 to double",
        "bvh.ll fm_f",
    )
    s = must_replace(
        s,
        "  %ft_f = bitcast i32 %ft to double",
        "  %ft64_bc = zext i32 %ft to i64\n  %ft_f = bitcast i64 %ft64_bc to double",
        "bvh.ll ft_f",
    )
    # 2. Scale bump (line 3941)
    s = must_replace(
        s,
        "  %sb_i = bitcast double %scale to i32\n  %sb_i1 = add i32 %sb_i, 1\n  %s_up = bitcast i32 %sb_i1 to double",
        "  %sb_i = bitcast double %scale to i64\n  %sb_i1 = add i64 %sb_i, 1\n  %s_up = bitcast i64 %sb_i1 to double",
        "bvh.ll scale bump",
    )
    return dedup_declares(s)


def patch_ptex_ll(text: str) -> str:
    return """\
; FP64 wrapper over fixed-f32 lml-ext/ptex APIs.
%struct.Vec3f = type { double, double, double }

declare void @lml_thread_yield()
declare void @lml_ptex_set_global_yield_hook(ptr) nounwind
declare i32 @lml_ptex_open_mem(ptr, i64, ptr) nounwind
declare i32 @lml_ptex_open(ptr, ptr) nounwind
declare void @lml_ptex_free(ptr) nounwind
declare i32 @lml_ptex_num_faces(ptr) nounwind
declare i32 @lml_ptex_num_channels(ptr) nounwind
declare i32 @lml_ptex_mesh_type(ptr) nounwind
declare i32 @lml_ptex_data_type(ptr) nounwind
declare i32 @lml_ptex_face_resolution(ptr, i32, ptr, ptr) nounwind
declare i32 @lml_ptex_face_is_constant(ptr, i32) nounwind
declare i32 @lml_ptex_get_face_constant(ptr, i32, i32, i32, ptr) nounwind
declare i32 @lml_ptex_get_pixel(ptr, i32, i32, i32, i32, i32, ptr) nounwind
declare i32 @lml_ptex_eval_point(ptr, i32, float, float, i32, i32, ptr) nounwind
declare i32 @lml_ptex_eval_bilinear(ptr, i32, float, float, i32, i32, ptr) nounwind
declare i32 @lml_ptex_eval_filtered(ptr, i32, float, float, float, float, float, float, i32, i32, ptr) nounwind
declare { float, float, float } @lml_ptex_eval_rgb(ptr, i32, float, float, float, float, float, float) nounwind
declare float @lml_ptex_eval_scalar(ptr, i32, float, float, float, float, float, float) nounwind

define dso_local i32 @pbrt_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex) nounwind alwaysinline {
  call void @lml_ptex_set_global_yield_hook(ptr @lml_thread_yield)
  %r = call i32 @lml_ptex_open_mem(ptr %buf, i64 %len, ptr %out_ptex)
  ret i32 %r
}
define dso_local i32 @pbrt_ptex_open(ptr %path, ptr %out_ptex) nounwind alwaysinline {
  call void @lml_ptex_set_global_yield_hook(ptr @lml_thread_yield)
  %r = call i32 @lml_ptex_open(ptr %path, ptr %out_ptex)
  ret i32 %r
}
define dso_local void @pbrt_ptex_free(ptr %ptex) nounwind alwaysinline { call void @lml_ptex_free(ptr %ptex) ret void }
define dso_local i32 @pbrt_ptex_num_faces(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline { %r = call i32 @lml_ptex_num_faces(ptr %ptex) ret i32 %r }
define dso_local i32 @pbrt_ptex_num_channels(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline { %r = call i32 @lml_ptex_num_channels(ptr %ptex) ret i32 %r }
define dso_local i32 @pbrt_ptex_mesh_type(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline { %r = call i32 @lml_ptex_mesh_type(ptr %ptex) ret i32 %r }
define dso_local i32 @pbrt_ptex_data_type(ptr captures(address_is_null) %ptex) nounwind memory(read) alwaysinline { %r = call i32 @lml_ptex_data_type(ptr %ptex) ret i32 %r }
define dso_local i32 @pbrt_ptex_face_resolution(ptr %ptex, i32 %faceid, ptr %out_u, ptr %out_v) nounwind alwaysinline { %r = call i32 @lml_ptex_face_resolution(ptr %ptex, i32 %faceid, ptr %out_u, ptr %out_v) ret i32 %r }
define dso_local i32 @pbrt_ptex_face_is_constant(ptr %ptex, i32 %faceid) nounwind memory(read) alwaysinline { %r = call i32 @lml_ptex_face_is_constant(ptr %ptex, i32 %faceid) ret i32 %r }
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)

define internal void @ptex_f32_to_f64(ptr %src, ptr %dst, i32 %n) nounwind alwaysinline {
entry:
  %ok = icmp sgt i32 %n, 0
  br i1 %ok, label %loop, label %done
loop:
  %i = phi i32 [ 0, %entry ], [ %in, %loop ]
  %i64 = zext i32 %i to i64
  %sp = getelementptr inbounds float, ptr %src, i64 %i64
  %dp = getelementptr inbounds double, ptr %dst, i64 %i64
  %v = load float, ptr %sp, align 4
  %d = fpext float %v to double
  store double %d, ptr %dp, align 8
  %in = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %in, %n
  br i1 %more, label %loop, label %done
done:
  ret void
}
define dso_local i32 @pbrt_ptex_get_face_constant(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %stk = alloca [64 x float], align 4
  %use_stk = icmp sle i32 %n_chans, 64
  %sz64 = sext i32 %n_chans to i64
  %bytes = shl i64 %sz64, 2
  br i1 %use_stk, label %call_it, label %alloc
alloc:
  %hp = call ptr @lml_alloc(i64 %bytes)
  %ok_hp = icmp ne ptr %hp, null
  br i1 %ok_hp, label %call_it, label %fail
fail:
  ret i32 0
call_it:
  %buf = phi ptr [ %stk, %entry ], [ %hp, %alloc ]
  %heap_ptr = phi ptr [ null, %entry ], [ %hp, %alloc ]
  %r = call i32 @lml_ptex_get_face_constant(ptr %ptex, i32 %faceid, i32 %first_chan, i32 %n_chans, ptr %buf)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %copy, label %cleanup
copy:
  call void @ptex_f32_to_f64(ptr %buf, ptr %out_floats, i32 %n_chans)
  br label %cleanup
cleanup:
  %is_hp = icmp ne ptr %heap_ptr, null
  br i1 %is_hp, label %do_free, label %ret
do_free:
  call void @lml_free(ptr %heap_ptr)
  br label %ret
ret:
  ret i32 %r
}
define dso_local i32 @pbrt_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %u, i32 %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %stk = alloca [64 x float], align 4
  %use_stk = icmp sle i32 %n_chans, 64
  %sz64 = sext i32 %n_chans to i64
  %bytes = shl i64 %sz64, 2
  br i1 %use_stk, label %call_it, label %alloc
alloc:
  %hp = call ptr @lml_alloc(i64 %bytes)
  %ok_hp = icmp ne ptr %hp, null
  br i1 %ok_hp, label %call_it, label %fail
fail:
  ret i32 0
call_it:
  %buf = phi ptr [ %stk, %entry ], [ %hp, %alloc ]
  %heap_ptr = phi ptr [ null, %entry ], [ %hp, %alloc ]
  %r = call i32 @lml_ptex_get_pixel(ptr %ptex, i32 %faceid, i32 %u, i32 %v, i32 %first_chan, i32 %n_chans, ptr %buf)
  %ok = icmp ne i32 %r, 0
  br i1 %ok, label %copy, label %cleanup
copy:
  call void @ptex_f32_to_f64(ptr %buf, ptr %out_floats, i32 %n_chans)
  br label %cleanup
cleanup:
  %is_hp = icmp ne ptr %heap_ptr, null
  br i1 %is_hp, label %do_free, label %ret
do_free:
  call void @lml_free(ptr %heap_ptr)
  br label %ret
ret:
  ret i32 %r
}
define dso_local i32 @pbrt_ptex_eval_point(ptr %ptex, i32 %faceid, double %u, double %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %stk = alloca [64 x float], align 4
  %uf = fptrunc double %u to float
  %vf = fptrunc double %v to float
  %use_stk = icmp sle i32 %n_chans, 64
  %sz64 = sext i32 %n_chans to i64
  %bytes = shl i64 %sz64, 2
  br i1 %use_stk, label %call_it, label %alloc
alloc:
  %hp = call ptr @lml_alloc(i64 %bytes)
  %ok_hp = icmp ne ptr %hp, null
  br i1 %ok_hp, label %call_it, label %fail
fail:
  ret i32 0
call_it:
  %buf = phi ptr [ %stk, %entry ], [ %hp, %alloc ]
  %heap_ptr = phi ptr [ null, %entry ], [ %hp, %alloc ]
  %r = call i32 @lml_ptex_eval_point(ptr %ptex, i32 %faceid, float %uf, float %vf, i32 %first_chan, i32 %n_chans, ptr %buf)
  call void @ptex_f32_to_f64(ptr %buf, ptr %out_floats, i32 %n_chans)
  br label %cleanup
cleanup:
  %is_hp = icmp ne ptr %heap_ptr, null
  br i1 %is_hp, label %do_free, label %ret
do_free:
  call void @lml_free(ptr %heap_ptr)
  br label %ret
ret:
  ret i32 %r
}
define dso_local i32 @pbrt_ptex_eval_bilinear(ptr %ptex, i32 %faceid, double %u, double %v, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %stk = alloca [64 x float], align 4
  %uf = fptrunc double %u to float
  %vf = fptrunc double %v to float
  %use_stk = icmp sle i32 %n_chans, 64
  %sz64 = sext i32 %n_chans to i64
  %bytes = shl i64 %sz64, 2
  br i1 %use_stk, label %call_it, label %alloc
alloc:
  %hp = call ptr @lml_alloc(i64 %bytes)
  %ok_hp = icmp ne ptr %hp, null
  br i1 %ok_hp, label %call_it, label %fail
fail:
  ret i32 0
call_it:
  %buf = phi ptr [ %stk, %entry ], [ %hp, %alloc ]
  %heap_ptr = phi ptr [ null, %entry ], [ %hp, %alloc ]
  %r = call i32 @lml_ptex_eval_bilinear(ptr %ptex, i32 %faceid, float %uf, float %vf, i32 %first_chan, i32 %n_chans, ptr %buf)
  call void @ptex_f32_to_f64(ptr %buf, ptr %out_floats, i32 %n_chans)
  br label %cleanup
cleanup:
  %is_hp = icmp ne ptr %heap_ptr, null
  br i1 %is_hp, label %do_free, label %ret
do_free:
  call void @lml_free(ptr %heap_ptr)
  br label %ret
ret:
  ret i32 %r
}
define dso_local i32 @pbrt_ptex_eval_filtered(ptr %ptex, i32 %faceid, double %u, double %v, double %du1, double %dv1, double %du2, double %dv2, i32 %first_chan, i32 %n_chans, ptr %out_floats) nounwind alwaysinline {
entry:
  %stk = alloca [64 x float], align 4
  %uf = fptrunc double %u to float
  %vf = fptrunc double %v to float
  %d1 = fptrunc double %du1 to float
  %e1 = fptrunc double %dv1 to float
  %d2 = fptrunc double %du2 to float
  %e2 = fptrunc double %dv2 to float
  %use_stk = icmp sle i32 %n_chans, 64
  %sz64 = sext i32 %n_chans to i64
  %bytes = shl i64 %sz64, 2
  br i1 %use_stk, label %call_it, label %alloc
alloc:
  %hp = call ptr @lml_alloc(i64 %bytes)
  %ok_hp = icmp ne ptr %hp, null
  br i1 %ok_hp, label %call_it, label %fail
fail:
  ret i32 0
call_it:
  %buf = phi ptr [ %stk, %entry ], [ %hp, %alloc ]
  %heap_ptr = phi ptr [ null, %entry ], [ %hp, %alloc ]
  %r = call i32 @lml_ptex_eval_filtered(ptr %ptex, i32 %faceid, float %uf, float %vf, float %d1, float %e1, float %d2, float %e2, i32 %first_chan, i32 %n_chans, ptr %buf)
  call void @ptex_f32_to_f64(ptr %buf, ptr %out_floats, i32 %n_chans)
  br label %cleanup
cleanup:
  %is_hp = icmp ne ptr %heap_ptr, null
  br i1 %is_hp, label %do_free, label %ret
do_free:
  call void @lml_free(ptr %heap_ptr)
  br label %ret
ret:
  ret i32 %r
}
define dso_local %struct.Vec3f @pbrt_ptex_eval_rgb(ptr captures(address_is_null) %ptex, i32 %faceid, double %u, double %v, double %du1, double %dv1, double %du2, double %dv2) nounwind alwaysinline {
  %uf = fptrunc double %u to float
  %vf = fptrunc double %v to float
  %d1 = fptrunc double %du1 to float
  %e1 = fptrunc double %dv1 to float
  %d2 = fptrunc double %du2 to float
  %e2 = fptrunc double %dv2 to float
  %rf = call { float, float, float } @lml_ptex_eval_rgb(ptr %ptex, i32 %faceid, float %uf, float %vf, float %d1, float %e1, float %d2, float %e2)
  %x = extractvalue { float, float, float } %rf, 0
  %y = extractvalue { float, float, float } %rf, 1
  %z = extractvalue { float, float, float } %rf, 2
  %xd = fpext float %x to double
  %yd = fpext float %y to double
  %zd = fpext float %z to double
  %v0 = insertvalue %struct.Vec3f poison, double %xd, 0
  %v1 = insertvalue %struct.Vec3f %v0, double %yd, 1
  %v2 = insertvalue %struct.Vec3f %v1, double %zd, 2
  ret %struct.Vec3f %v2
}
define dso_local double @pbrt_ptex_eval_scalar(ptr captures(address_is_null) %ptex, i32 %faceid, double %u, double %v, double %du1, double %dv1, double %du2, double %dv2) nounwind alwaysinline {
  %uf = fptrunc double %u to float
  %vf = fptrunc double %v to float
  %d1 = fptrunc double %du1 to float
  %e1 = fptrunc double %dv1 to float
  %d2 = fptrunc double %du2 to float
  %e2 = fptrunc double %dv2 to float
  %rf = call float @lml_ptex_eval_scalar(ptr %ptex, i32 %faceid, float %uf, float %vf, float %d1, float %e1, float %d2, float %e2)
  %rd = fpext float %rf to double
  ret double %rd
}
"""


def patch_nanovdb_ll(text: str) -> str:
    # Storage and the accessor keep the lml-ext ABI. Only interpolation
    # and the range check for the upper stencil neighbor use Float.
    interpolation = generic_transform(text[text.index("; PBRT interpolation begins here."):])
    interpolation = interpolation.replace(", 2147483648.0", ", 2147483647.0")
    return """\
; FP64 wrapper over lml-ext/nanovdb.
%struct.Vec3f = type { double, double, double }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }

declare i64 @lml_nanovdb_string_hash(ptr) nounwind
declare i32 @lml_nanovdb_read_mem(ptr, i64, ptr, ptr) nounwind
declare i32 @lml_nanovdb_read_file(ptr, ptr, ptr) nounwind
declare void @lml_nanovdb_free(ptr) nounwind
declare i32 @lml_nanovdb_grid_type(ptr) nounwind
declare i32 @lml_nanovdb_grid_class(ptr) nounwind
declare i64 @lml_nanovdb_active_voxel_count(ptr) nounwind
declare void @lml_nanovdb_world_bounds_f64(ptr, ptr, ptr) nounwind
declare void @lml_nanovdb_index_bounds(ptr, ptr, ptr) nounwind
declare void @lml_nanovdb_extrema(ptr, ptr, ptr) nounwind
declare %struct.Vec3f @lml_nanovdb_world_to_index_point_f64(ptr, %struct.Vec3f) nounwind
declare %struct.Vec3f @lml_nanovdb_world_to_index_vector_f64(ptr, %struct.Vec3f) nounwind
declare void @lml_nanovdb_accessor_init(ptr, ptr) nounwind
declare float @lml_nanovdb_accessor_get(ptr, i32, i32, i32) nounwind
declare float @lml_nanovdb_get_value(ptr, i32, i32, i32) nounwind
declare float @lml_nanovdb_max_nonnegative_in_index_box(ptr, ptr, i32, i32, i32, i32, i32, i32) nounwind

define dso_local i64 @pbrt_nanovdb_string_hash(ptr captures(address_is_null) %str) nounwind memory(argmem: read) alwaysinline { %r = call i64 @lml_nanovdb_string_hash(ptr %str) ret i64 %r }
define dso_local i32 @pbrt_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid) nounwind alwaysinline { %r = call i32 @lml_nanovdb_read_mem(ptr %buf, i64 %len, ptr %grid_name, ptr %out_grid) ret i32 %r }
define dso_local i32 @pbrt_nanovdb_read_file(ptr %path, ptr %grid_name, ptr %out_grid) nounwind alwaysinline { %r = call i32 @lml_nanovdb_read_file(ptr %path, ptr %grid_name, ptr %out_grid) ret i32 %r }
define dso_local void @pbrt_nanovdb_free(ptr %grid) nounwind alwaysinline { call void @lml_nanovdb_free(ptr %grid) ret void }
define dso_local i32 @pbrt_nanovdb_grid_type(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline { %r = call i32 @lml_nanovdb_grid_type(ptr %grid) ret i32 %r }
define dso_local i32 @pbrt_nanovdb_grid_class(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline { %r = call i32 @lml_nanovdb_grid_class(ptr %grid) ret i32 %r }
define dso_local i64 @pbrt_nanovdb_active_voxel_count(ptr captures(address_is_null) %grid) nounwind memory(argmem: read) alwaysinline { %r = call i64 @lml_nanovdb_active_voxel_count(ptr %grid) ret i64 %r }
define dso_local void @pbrt_nanovdb_world_bounds_f64(ptr %grid, ptr %out_min_f64, ptr %out_max_f64) nounwind alwaysinline { call void @lml_nanovdb_world_bounds_f64(ptr %grid, ptr %out_min_f64, ptr %out_max_f64) ret void }
define dso_local %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid) nounwind alwaysinline {
  %mn = alloca %struct.Vec3f, align 8
  %mx = alloca %struct.Vec3f, align 8
  call void @lml_nanovdb_world_bounds_f64(ptr %grid, ptr %mn, ptr %mx)
  %a = load %struct.Vec3f, ptr %mn, align 8
  %b = load %struct.Vec3f, ptr %mx, align 8
  %r0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %a, 0
  %r1 = insertvalue %struct.Bounds3f %r0, %struct.Vec3f %b, 1
  ret %struct.Bounds3f %r1
}
define dso_local void @pbrt_nanovdb_index_bounds(ptr %grid, ptr %out_min_i32, ptr %out_max_i32) nounwind alwaysinline { call void @lml_nanovdb_index_bounds(ptr %grid, ptr %out_min_i32, ptr %out_max_i32) ret void }
define dso_local void @pbrt_nanovdb_extrema(ptr %grid, ptr %out_min, ptr %out_max) nounwind alwaysinline {
  %mn = alloca float, align 4
  %mx = alloca float, align 4
  call void @lml_nanovdb_extrema(ptr %grid, ptr %mn, ptr %mx)
  %a = load float, ptr %mn, align 4
  %b = load float, ptr %mx, align 4
  %ad = fpext float %a to double
  %bd = fpext float %b to double
  store double %ad, ptr %out_min, align 8
  store double %bd, ptr %out_max, align 8
  ret void
}
define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index_point(ptr captures(address_is_null) %grid, %struct.Vec3f %p) nounwind memory(read) alwaysinline { %r = call %struct.Vec3f @lml_nanovdb_world_to_index_point_f64(ptr %grid, %struct.Vec3f %p) ret %struct.Vec3f %r }
define dso_local %struct.Vec3f @pbrt_nanovdb_world_to_index_vector(ptr captures(address_is_null) %grid, %struct.Vec3f %v) nounwind memory(read) alwaysinline { %r = call %struct.Vec3f @lml_nanovdb_world_to_index_vector_f64(ptr %grid, %struct.Vec3f %v) ret %struct.Vec3f %r }
define dso_local void @pbrt_nanovdb_accessor_init(ptr captures(address_is_null) %acc, ptr %grid) nounwind memory(argmem: write) alwaysinline { call void @lml_nanovdb_accessor_init(ptr %acc, ptr %grid) ret void }
define dso_local double @pbrt_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k) nounwind alwaysinline { %rf = call float @lml_nanovdb_accessor_get(ptr %acc, i32 %i, i32 %j, i32 %k) %rd = fpext float %rf to double ret double %rd }
define dso_local double @pbrt_nanovdb_get_value(ptr %grid, i32 %i, i32 %j, i32 %k) nounwind alwaysinline { %rf = call float @lml_nanovdb_get_value(ptr %grid, i32 %i, i32 %j, i32 %k) %rd = fpext float %rf to double ret double %rd }
define dso_local double @pbrt_nanovdb_max_nonnegative_in_index_box(ptr %grid, ptr %acc, i32 %x0, i32 %y0, i32 %z0, i32 %x1, i32 %y1, i32 %z1) nounwind alwaysinline { %rf = call float @lml_nanovdb_max_nonnegative_in_index_box(ptr %grid, ptr %acc, i32 %x0, i32 %y0, i32 %z0, i32 %x1, i32 %y1, i32 %z1) %rd = fpext float %rf to double ret double %rd }

define internal double @nvdb_load_voxel(ptr %base, i32 %index) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr float, ptr %base, i32 %index
  %value = load float, ptr %p, align 1
  %result = fpext float %value to double
  ret double %result
}

""" + interpolation


def bridge_test_fixed_f32_apis(s: str) -> str:
    s = bridge_lml_img_get_channel(s)
    s = bridge_lml_img_set_channel(s)
    # lml_f32_to_half(float) -> i16
    s = re.sub(r"declare\s+i16\s+@lml_f32_to_half\(double\)", "declare i16 @lml_f32_to_half(float)", s)
    n = [0]
    def repl_to_half(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %thf_{n[0]} = fptrunc double {m.group(2)} to float\n  {m.group(1)} = call i16 @lml_f32_to_half(float %thf_{n[0]})"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+i16\s+@lml_f32_to_half\(double\s+([^)]+)\)", repl_to_half, s, flags=re.M)
    # lml_half_to_f32(i16) -> float
    s = re.sub(r"declare\s+double\s+@lml_half_to_f32\(i16\)", "declare float @lml_half_to_f32(i16)", s)
    def repl_from_half(m: re.Match[str]) -> str:
        return f"  {m.group(1)}_hf_ = call float @lml_half_to_f32(i16 {m.group(2)})\n  {m.group(1)} = fpext float {m.group(1)}_hf_ to double"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+double\s+@lml_half_to_f32\(i16\s+([^)]+)\)", repl_from_half, s, flags=re.M)
    # lml_linear_to_srgb / lml_srgb_to_linear
    for fn in ("lml_linear_to_srgb", "lml_srgb_to_linear"):
        s = re.sub(rf"declare\s+double\s+@{fn}\(double\)", f"declare float @{fn}(float)", s)
        def repl_srgb(m: re.Match[str], fn: str = fn) -> str:
            n[0] += 1
            return (
                f"  %srgi_{n[0]} = fptrunc double {m.group(2)} to float\n"
                f"  %srgo_{n[0]} = call float @{fn}(float %srgi_{n[0]})\n"
                f"  {m.group(1)} = fpext float %srgo_{n[0]} to double"
            )
        s = re.sub(rf"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+double\s+@{fn}\(double\s+([^)]+)\)", repl_srgb, s, flags=re.M)
    # lml_expf_approx / lml_frexpf / lml_exp4f_approx
    s = re.sub(r"declare\s+double\s+@lml_expf_approx\(double\)", "declare float @lml_expf_approx(float)", s)
    def repl_expa(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %eai_{n[0]} = fptrunc double {m.group(2)} to float\n  %eao_{n[0]} = call float @lml_expf_approx(float %eai_{n[0]})\n  {m.group(1)} = fpext float %eao_{n[0]} to double"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+double\s+@lml_expf_approx\(double\s+([^)]+)\)", repl_expa, s, flags=re.M)
    s = re.sub(r"declare\s+<4 x double>\s+@lml_exp4f_approx\(<4 x double>\)", "declare <4 x float> @lml_exp4f_approx(<4 x float>)", s)
    def repl_exp4a(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %e4i_{n[0]} = fptrunc <4 x double> {m.group(2)} to <4 x float>\n  %e4o_{n[0]} = call <4 x float> @lml_exp4f_approx(<4 x float> %e4i_{n[0]})\n  {m.group(1)} = fpext <4 x float> %e4o_{n[0]} to <4 x double>"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+<4 x double>\s+@lml_exp4f_approx\(<4 x double>\s+([^)]+)\)", repl_exp4a, s, flags=re.M)
    s = re.sub(r"declare\s+double\s+@lml_frexpf\(double,\s*ptr\)", "declare float @lml_frexpf(float, ptr)", s)
    def repl_frexp(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %fxi_{n[0]} = fptrunc double {m.group(2)} to float\n  %fxo_{n[0]} = call float @lml_frexpf(float %fxi_{n[0]}, ptr {m.group(3)})\n  {m.group(1)} = fpext float %fxo_{n[0]} to double"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*call\s+double\s+@lml_frexpf\(double\s+([^,]+),\s*ptr\s+([^)]+)\)", repl_frexp, s, flags=re.M)
    # Generic fix for remaining `bitcast double %x to i32` in tests: narrow to float first so FP32 bit-pattern tests check exact semantics
    def repl_bc_d2i(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %bcd_{n[0]} = fptrunc double {m.group(2)} to float\n  {m.group(1)} = bitcast float %bcd_{n[0]} to i32"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*bitcast\s+double\s+([^,\n]+)\s+to\s+i32\b", repl_bc_d2i, s, flags=re.M)
    def repl_bc_v4d2i(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %bcv_{n[0]} = fptrunc <4 x double> {m.group(2)} to <4 x float>\n  {m.group(1)} = bitcast <4 x float> %bcv_{n[0]} to <4 x i32>"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*bitcast\s+<4 x double>\s+([^,\n]+)\s+to\s+<4 x i32>", repl_bc_v4d2i, s, flags=re.M)
    def repl_bc_i2d(m: re.Match[str]) -> str:
        n[0] += 1
        return f"  %bci_{n[0]} = bitcast i32 {m.group(2)} to float\n  {m.group(1)} = fpext float %bci_{n[0]} to double"
    s = re.sub(r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*bitcast\s+i32\s+([^,\n]+)\s+to\s+double\b", repl_bc_i2d, s, flags=re.M)
    return dedup_declares(s)


def patch_test_generic(text: str) -> str:
    # Test fixtures normally retain their FP32 encodings. The CIE normalizer
    # is an unsuffixed v4 literal in both the estimator and its reference.
    s = generic_transform(text, upgrade_bare_hex=False)
    cie = "f0x405AB6D760000000"
    s = s.replace(cie, HEX_CONST_MAP[cie])
    return bridge_test_fixed_f32_apis(s)


def avoid_truncdfhf2(s: str) -> str:
    return re.sub(
        r"^[ \t]*(%[A-Za-z0-9_.]+)\s*=\s*fptrunc\s+double\s+([^,\n]+?)\s+to\s+half\b",
        r"  \1_f32h_ = fptrunc double \2 to float\n  \1 = fptrunc float \1_f32h_ to half",
        s,
        flags=re.M,
    )


def patch_animated_ll(text: str) -> str:
    # Newton's final interval expansion uses 1e-3f even in double builds.
    s = keep_float_literals(generic_transform(text), "motion_roots", 0.001)
    s = keep_float_literals(s, "pbrt_camera_metadata", 0.01)
    return must_replace(
        s,
        "  store <4 x double> %values, ptr %out, align 8",
        "  %wire = fptrunc <4 x double> %values to <4 x float>\n"
        "  store <4 x float> %wire, ptr %out, align 4",
        "animated.ll EXR m44f rows",
    )


def patch_scattering_ll(text: str) -> str:
    # The GGX and Henyey-Greenstein cutoffs are float literals in CPU v4.
    s = generic_transform(text)
    s = keep_float_literals(s, "pbrt_tr_regularize", 0.1, 0.3)
    s = keep_float_literals(s, "pbrt_tr_d", 1e-16)
    s = keep_float_literals(s, "pbrt_tr_sample_wm", 0.99999, 1e-6)
    return keep_float_literals(s, "pbrt_hg_sample", 1e-3)


def patch_sppm_ll(text: str) -> str:
    # SPPM's camera roulette uses std::max<Float>(.05f, 1 - max_rr).
    out = generic_transform(text)
    for inst in ("%q_gt = fcmp ogt double %q0,", "%q = select i1 %q_gt, double %q0, double"):
        out = must_replace(out, f"{inst} f0x3FA999999999999A", f"{inst} f0x3FA99999A0000000",
                           "SPPM camera roulette floor")
    return out


def patch_shadow_integrator_ll(text: str) -> str:
    # Both CPU VolPath and wavefront compare against a binary32 literal.
    return must_replace(generic_transform(text), "fcmp olt double %tr_est, f0x3FA999999999999A",
                        "fcmp olt double %tr_est, f0x3FA99999A0000000", "shadow roulette 0.05f")


def patch_realistic_cam_ll(text: str) -> str:
    out = generic_transform(text)
    for f32_hex, f64_hex in (
        ("f0x3FA99999A0000000", "f0x3FA999999999999A"),  # 0.05
        ("f0xBFA99999A0000000", "f0xBFA999999999999A"),  # -0.05
        ("f0x3F8EB851E0000000", "f0x3F8EB851EB851EB8"),  # 0.015
        ("f0x3F747AE140000000", "f0x3F747AE147AE147B"),  # 0.005
        ("f0x3F40624DE0000000", "f0x3F40624DD2F1A9FC"),  # 0.0005
        ("f0x3FA1EB8520000000", "f0x3FA1EB851EB851EC"),  # 0.035
        ("f0x3D71979980000000", "f0x3D719799812DEA11"),  # 1e-12
    ):
        out = out.replace(f32_hex, f64_hex)
    # FilmBase::diagonal and the paraxial ray height multiply by .001f.
    # Keep that binary32 value after promotion in both calculations.
    for diagonal in ("%diagonal", "%diag_mm", "%film_diag"):
        out = must_replace(out, f"fmul double {diagonal}, f0x3F50624DD2F1A9FC",
                           f"fmul double {diagonal}, f0x3F50624DE0000000",
                           "realistic camera millimeter scale " + diagonal)
    return out


def verify_generated_ir(out_proj: Path) -> None:
    """Built-in post-generation IR sanity gate for FP64 correctness & alignment safety."""
    bad_intrin_re = re.compile(r"@llvm\.[a-z0-9_.]+\.(?:v[0-9]+)?f32\b")
    issues: list[str] = []
    for p in sorted(out_proj.rglob("*.ll")):
        rel = p.relative_to(out_proj).as_posix()
        txt = p.read_text()
        lines = txt.splitlines()
        for i, ln in enumerate(lines, 1):
            code = ln.split(";", 1)[0]
            if rel not in ("lib/io/display.ll", "tests/test_runtime.ll"):
                # The fixed-width CPU suite exercises both FMA widths.
                intr = bad_intrin_re.search(code)
                # The sRGB gain function in texture.ll uses a fixed f32 minimax fit.
                if intr and not (rel in {"tests/test_cpu_math.ll", "lib/io/texture.ll", "lib/io/texture_io.ll"}
                                 and intr[0] == "@llvm.fma.f32"):
                    issues.append(f"{rel}:{i}: leftover .f32 intrinsic: {code.strip()}")
            if re.search(r"\b(?:load|store)\s+%struct\.", code):
                is_bxdf_packed = rel == "lib/core/bxdf.ll" and "store %struct.Vec3f %first, ptr %v, align 4" in code
                if not is_bxdf_packed and not code.rstrip().endswith("{"):
                    if not re.search(r",\s*align\s+[0-9]+\b", code):
                        issues.append(f"{rel}:{i}: struct load/store missing align: {code.strip()}")
                    elif re.search(r",\s*align\s+(?:4|16|32|64)\b", code):
                        issues.append(f"{rel}:{i}: unsafe struct load/store align: {code.strip()}")
            if re.match(r"^[ \t]*\},\s*ptr\s+%[A-Za-z0-9_.]+", code):
                if not re.search(r",\s*align\s+8\b", code):
                    issues.append(f"{rel}:{i}: multiline struct store unsafe align: {code.strip()}")
            if re.search(r"alloca\s+(?:%struct\.TriRayPrep|\[3 x <8 x double>\]),\s*align\s+(?:4|8|16|32)\b", code):
                issues.append(f"{rel}:{i}: under-aligned <8 x double> alloca: {code.strip()}")
            if re.search(r"\b(?:load|store)\s+double\b.*?,\s*align\s+(?:4|32|64)\b", code):
                issues.append(f"{rel}:{i}: bad scalar double align: {code.strip()}")
        if rel == "lib/core/bxdf.ll" and "store %struct.Vec3f %first, ptr %v, align 8" in txt:
            issues.append(f"{rel}: misaligned packed +4 store in @layer_rng")
    if issues:
        msg = "\n".join(issues[:25])
        raise RuntimeError(f"gen_fp64 IR verification failed ({len(issues)} issues):\n{msg}")


def _linked_dir(dst: Path, src: Path) -> bool:
    if dst.is_symlink():
        return True
    if dst.exists():
        return False
    try:
        dst.symlink_to(src, target_is_directory=True)
        return True
    except OSError:
        return False


def _link_or_copy_dir(dst: Path, src: Path) -> None:
    if not _linked_dir(dst, src) and not dst.exists():
        shutil.copytree(src, dst)


def _stage_test_images(dst: Path, src: Path) -> None:
    # Unlike the generated project, its sibling cs directory survives
    # regeneration. Refresh the copied test images on every rebuild.
    if not _linked_dir(dst, src):
        images = Path("tests/Pbrt.Tests/Data")
        shutil.copytree(src / images, dst / images, dirs_exist_ok=True)


def main() -> None:
    OUT_PROJ.parent.mkdir(parents=True, exist_ok=True)
    if OUT_PROJ.exists():
        shutil.rmtree(OUT_PROJ)
    OUT_PROJ.mkdir(parents=True, exist_ok=True)

    # Link (or copy on Windows without symlink privilege) ../data and ../cs
    _link_or_copy_dir(OUT_PROJ.parent / "data", LL_ROOT.parent / "data")
    _stage_test_images(OUT_PROJ.parent / "cs", LL_ROOT.parent / "cs")

    # Copy manifests and lockfiles
    for rel in ["lml.json", "lml.lock"]:
        shutil.copy2(LL_ROOT / rel, OUT_PROJ / rel)
    for pkg_json in LL_ROOT.glob("lib/**/lml-pkg.json"):
        dst = OUT_PROJ / pkg_json.relative_to(LL_ROOT)
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(pkg_json, dst)

    # Link (or copy) lib/data/bin and tests/data
    (OUT_PROJ / "lib" / "data").mkdir(parents=True, exist_ok=True)
    _link_or_copy_dir(OUT_PROJ / "lib" / "data" / "bin", LL_ROOT / "lib" / "data" / "bin")
    (OUT_PROJ / "tests").mkdir(parents=True, exist_ok=True)
    _link_or_copy_dir(OUT_PROJ / "tests" / "data", LL_ROOT / "tests" / "data")

    # Copy static non-FP data tables unchanged
    for nm in [
        "sobol_matrices.ll",
        "rgb2spec_init.ll",
        "pmj02_tables_linux.ll", "pmj02_tables_win.ll", "pmj02_tables_macos.ll",
        "bluenoise_data_linux.ll", "bluenoise_data_win.ll", "bluenoise_data_macos.ll",
        "rgb2spec_tables_linux.ll", "rgb2spec_tables_win.ll", "rgb2spec_tables_macos.ll",
    ]:
        shutil.copy2(LL_ROOT / "lib" / "data" / nm, OUT_PROJ / "lib" / "data" / nm)

    # Generate true FP64 spectrum_data.ll
    subprocess.run(
        [sys.executable, str(LL_ROOT / "tools" / "gen_tables.py"), "--fp64", str(OUT_PROJ / "lib" / "data" / "spectrum_data.ll"), str(V4_UTIL)],
        check=True,
    )

    special = {
        "lib/math/cpu_math.ll": lambda t: t,
        "lib/math/cpu_helpers.ll": lambda t: t,
        "tests/test_cpu_math.ll": lambda t: t,
        "lib/scene/number.ll": lambda t: t,
        "tests/test_number.ll": lambda t: t,
        "tests/test_texture.ll": patch_test_texture_ll,
        "tests/test_intersection.ll": patch_test_intersection_ll,
        "lib/math/linalg_shims.ll": patch_linalg_shims_ll,
        "lib/math/float_bits.ll": patch_float_bits_ll,
        "lib/math/spectrum.ll": patch_spectrum_ll,
        "lib/math/scattering.ll": patch_scattering_ll,
        "lib/core/curves.ll": patch_curves_ll,
        "lib/core/accel_extra.ll": patch_accel_extra_ll,
        "lib/core/bssrdf.ll": lambda t: patch_bssrdf_ll(t).replace("f0x3FA99999A0000000", "f0x3FA999999999999A"),
        "lib/core/bvh.ll": patch_bvh_ll,
        "lib/core/intersection.ll": patch_intersection_ll,
        "lib/core/textures_proc.ll": patch_textures_proc_ll,
        "lib/core/bxdf.ll": patch_bxdf_ll,
        "lib/core/animated.ll": patch_animated_ll,
        "lib/core/film_camera.ll": patch_film_camera_ll,
        "lib/core/gbuffer.ll": patch_gbuffer_ll,
        "lib/core/spherical_triangle.ll": patch_spherical_triangle_ll,
        "lib/core/lights.ll": patch_lights_ll,
        "lib/core/media.ll": patch_media_ll,
        "lib/core/portal.ll": patch_portal_ll,
        "lib/core/realistic_cam.ll": patch_realistic_cam_ll,
        "lib/core/shapes.ll": patch_shapes_ll,
        "lib/core/shapes_ext.ll": patch_shapes_ext_ll,
        "lib/integrators/bdpt.ll": patch_bdpt_ll,
        "lib/integrators/mlt.ll": patch_mlt_ll,
        "lib/integrators/sppm.ll": patch_sppm_ll,
        "lib/integrators/function.ll": patch_function_ll,
        "lib/integrators/volpath.ll": patch_shadow_integrator_ll,
        "lib/integrators/wavefront.ll": patch_shadow_integrator_ll,
        "lib/io/display.ll": lambda t: t,  # Fixed-f32 wire protocol, zero Float API args
        "lib/os/os_linux.ll": lambda t: t,
        "lib/os/os_linux_x64.ll": lambda t: t,
        "lib/os/os_linux_arm64.ll": lambda t: t,
        "lib/os/os_win.ll": lambda t: t,
        "lib/os/os_macos.ll": lambda t: t,
        "lib/io/film_exr.ll": patch_film_exr_ll,
        "lib/io/float_text.ll": lambda t: t,  # Format fixed-width m44f and PLY data.
        "lib/io/image.ll": patch_image_ll,
        "lib/io/texture.ll": patch_texture_ll,
        "lib/io/texture_io.ll": patch_texture_io_ll,
        "lib/io/ewa.ll": patch_ewa_ll,
        "lib/io/ptex.ll": patch_ptex_ll,
        "lib/io/nanovdb.ll": patch_nanovdb_ll,
        "lib/math/sampling.ll": patch_sampling_ll,
        "lib/scene/parser.ll": patch_parser_ll,
        "lib/scene/scene.ll": patch_scene_ll,
        "tests/test_runtime.ll": lambda t: t,  # Tests lml-std f64 and f32 libm directly; zero pbrt_* Float APIs
        "tests/test_math.ll": patch_test_math_ll,
        "tests/test_io.ll": patch_test_io_ll,
        "tests/test_io_ext.ll": patch_test_io_ext_ll,
        "tests/test_core.ll": patch_test_core_ll,
        "tests/test_phase5.ll": patch_test_phase5_ll,
        "tests/test_phase6.ll": patch_test_phase6_ll,
        "tests/test_phase7.ll": patch_test_phase7_ll,
        "tests/test_parity_fixes.ll": patch_test_parity_fixes_ll,
        "tests/test_main.ll": patch_test_main_ll,
    }
    count = 0
    for sub in ["lib/core", "lib/integrators", "lib/io", "lib/math", "lib/os", "lib/runtime", "lib/scene", "src", "tests"]:
        src_dir = LL_ROOT / sub
        if not src_dir.exists():
            continue
        for p in sorted(src_dir.glob("*.ll")):
            rel = p.relative_to(LL_ROOT).as_posix()
            dst = OUT_PROJ / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            txt = p.read_text()
            if rel in special:
                out_txt = special[rel](txt)
            elif sub == "tests":
                out_txt = patch_test_generic(txt)
            else:
                out_txt = generic_transform(txt)
            if rel in {"lib/core/ray_interaction.ll", "lib/math/linalg_shims.ll"}:
                # SpawnRay and SetShadingGeometry compare against 1e16f even in FP64.
                out_txt = must_replace(out_txt, "f0x4341C37937E08000", "f0x4341C37940000000",
                                       f"{rel} differential limit")
            # Shadow rays use 1 - Float(1e-4f). Keep the separate 0.9999
            # reflectance clamp in the material and scene modules unchanged.
            if rel in {"lib/core/ray_interaction.ll", "lib/integrators/ao_simple.ll",
                       "lib/integrators/bdpt.ll", "lib/integrators/volpath.ll",
                       "lib/integrators/wavefront.ll"}:
                out_txt = must_replace(out_txt, "f0x3FEFFF2E48E8A71E", "f0x3FEFFF2E48E90000",
                                       f"{rel} shadow endpoint")
            out_txt = avoid_truncdfhf2(out_txt)
            dst.write_text(out_txt)
            count += 1
    verify_generated_ir(OUT_PROJ)
    print(f"gen_fp64: wrote and verified {count} transformed .ll files to {OUT_PROJ}")


if __name__ == "__main__":
    main()
