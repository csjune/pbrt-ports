use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use std.native as mem
use tables.samples
use tables.storage as data

// Hash each sample at its original precision. Both inputs can be +0.
pub fn seed_medium_rng(rng: usize, u0: f32, u1: f32) {
    let seq: i64 = ffi.lml_hash_f32(u0, 0)
    let offset: i64 = ffi.lml_hash_f32(u1, 0)
    ffi.lml_rng_set_sequence(rng, seq, offset)
}

// The wavefront queues use the same five signed 32-bit values as v4.
// A pixel keeps its stream when the renderer changes tile order or size.
fn wavefront_path_hash(x: i32, y: i32, sample_index: i32, depth: i32, seed: i32) -> i64 {
    let path = mem.stack(20, 8)
    mem.store_i32(path, x)
    mem.store_i32(path + 4, y)
    mem.store_i32(path + 8, sample_index)
    mem.store_i32(path + 12, depth)
    mem.store_i32(path + 16, seed)
    return ffi.lml_murmur_hash64a(path, 20, 0)
}

pub fn hash_point(p: rec.Vec3f) -> i64 {
    let key = mem.stack(layout.VEC3F_SIZE, 8)
    codec.write_vec3f(key, p)
    return ffi.lml_murmur_hash64a(key, layout.VEC3F_SIZE as i64, 0)
}

pub fn seed_shadow_rng(rng: usize, o: rec.Vec3f, d: rec.Vec3f, x: i32, y: i32, sample_index: i32, depth: i32, seed: i32) {
    let path = wavefront_path_hash(x, y, sample_index, depth, seed)
    ffi.lml_rng_set_sequence(rng, hash_point(o), hash_point(d) ^ path)
}

// Hash the original, unnormalized ray and hit distance together. This
// separates free flight from the deferred shadow stream for the same path.
pub fn seed_wavefront_medium_rng(rng: usize, o: rec.Vec3f, d: rec.Vec3f, t_max: f32, x: i32, y: i32, sample_index: i32, depth: i32, seed: i32) {
    let key = mem.stack(16, 8)
    codec.write_vec3f(key, o)
    mem.store_f32(key + layout.VEC3F_SIZE, t_max)
    let sequence = ffi.lml_murmur_hash64a(key, 16, 0)
    let path = wavefront_path_hash(x, y, sample_index, depth, seed)
    ffi.lml_rng_set_sequence(rng, sequence, hash_point(d) ^ path)
}

pub fn balance_heuristic(nf: i32, fpdf: f32, ng: i32, gpdf: f32) -> f32 {
    let result: f32 = ffi.lml_balance_heuristic(nf, fpdf, ng, gpdf)
    return result
}

// PBRT uses Float here (including the square) and tests the numerator
// before dividing. Keep the empty-distribution guard used by all callers.
pub fn power_heuristic(nf: i32, fpdf: f32, ng: i32, gpdf: f32) -> f32 {
    let f: f32 = nf as f32 * fpdf
    let g: f32 = ng as f32 * gpdf
    let f2: f32 = f * f
    if f2 == mem.f32_from_bits(0x7f800000) {
        return 1.0 as f32
    }
    let sum: f32 = f2 + (g * g)
    let den: f32 = if sum == 0.0 as f32 { 1.0 as f32 } else { sum }
    return f2 / den
}

fn disk_point(radius: f32, theta: f32) -> rec.Vec2f {
    let sc = ffi.lml_sampling_sincosf(theta)
    return rec.Vec2f { x: radius * sc.b, y: radius * sc.a }
}

pub fn sample_uniform_disk_polar(u: rec.Vec2f) -> rec.Vec2f {
    return disk_point(ffi.sqrt_f32(u.x), 6.283185307179586 as f32 * u.y)
}

pub fn sample_uniform_disk_concentric(u: rec.Vec2f) -> rec.Vec2f {
    let x = 2.0 as f32 * u.x - 1.0 as f32
    let y = 2.0 as f32 * u.y - 1.0 as f32
    if x == 0.0 as f32 && y == 0.0 as f32 {
        return rec.Vec2f { x: 0.0 as f32, y: 0.0 as f32 }
    }
    if ffi.fabs_f32(x) > ffi.fabs_f32(y) {
        return disk_point(x, 0.7853981633974483 as f32 * (y / x))
    }
    return disk_point(y, 1.5707963267948966 as f32 - 0.7853981633974483 as f32 * (x / y))
}

pub fn sample_cosine_hemisphere(u: rec.Vec2f) -> rec.Vec3f {
    let d = sample_uniform_disk_concentric(u)
    // The order of these two subtractions determines the PDF at the rim.
    let z = ffi.lml_safe_sqrtf((1.0 as f32 - d.x * d.x) - d.y * d.y)
    return rec.Vec3f { x: d.x, y: d.y, z }
}

pub fn cosine_hemisphere_pdf(cos_theta: f32) -> f32 {
    let result: f32 = ffi.lml_cosine_hemisphere_pdf(cos_theta)
    return result
}

pub fn uniform_direction(z: f32, u1: f32) -> rec.Vec3f {
    let radius: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (z * z))
    let sc: rec.F32F32Result = ffi.lml_sampling_sincosf(6.2831855 as f32 * u1)
    let x: f32 = radius * sc.b
    let y: f32 = radius * sc.a
    let v0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, y)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, z)
    return v2
}

pub fn sample_uniform_hemisphere(u: rec.Vec2f) -> rec.Vec3f {
    let result: rec.Vec3f = uniform_direction(u.x, u.y)
    return result
}

pub fn sample_uniform_sphere(u: rec.Vec2f) -> rec.Vec3f {
    let result: rec.Vec3f = uniform_direction(1.0 as f32 - (2.0 as f32 * u.x), u.y)
    return result
}

pub fn sample_uniform_cone(u: rec.Vec2f, cos_theta_max: f32) -> rec.Vec3f {
    let u0: f32 = u.x
    let left: f32 = 1.0 as f32 - u0
    let result: rec.Vec3f = uniform_direction(left + (u0 * cos_theta_max), u.y)
    return result
}

pub fn uniform_cone_pdf(cos_theta_max: f32) -> f32 {
    let result: f32 = ffi.lml_uniform_cone_pdf(cos_theta_max)
    return result
}

pub fn sample_uniform_triangle_barycentric(u: rec.Vec2f) -> rec.Vec3f {
    let result: rec.Vec3f = ffi.lml_sample_uniform_triangle_barycentric(u)
    let b: rec.Vec3f = vec.with_vec3f_2(result, (1.0 as f32 - result.x) - result.y)
    return b
}

// Preserve the sample even when the rounded survival probability is one.
pub fn sample_exponential_with_inv_rate(u: f32, inv_sigma: f32) -> f32 {
    return -ffi.lml_log1pf(-u) * inv_sigma
}

pub fn sample_exponential(u: f32, a: f32) -> f32 {
    return -ffi.lml_log1pf(-u) / a
}

pub fn linear_pdf(x: f32, a: f32, b: f32) -> f32 {
    let result: f32 = ffi.lml_linear_pdf(x, a, b)
    return result
}

pub fn sample_linear(u: f32, a: f32, b: f32) -> f32 {
    let result: f32 = ffi.lml_sample_linear(u, a, b)
    return result
}

pub fn invert_linear_sample(x: f32, a: f32, b: f32) -> f32 {
    let result: f32 = ffi.lml_invert_linear_sample(x, a, b)
    return result
}

pub fn bilinear_pdf(p: rec.Vec2f, w: usize) -> f32 {
    // PBRT sums both the weighted basis and the weights left to right.
    if p.x >= 0.0 && p.x <= 1.0 && p.y >= 0.0 && p.y <= 1.0 {
        let w0 = mem.load_f32(w)
        let w1 = mem.load_f32(w + 4)
        let w2 = mem.load_f32(w + 8)
        let w3 = mem.load_f32(w + 12)
        let sum = ((w0 + w1) + w2) + w3
        let mx = 1.0 as f32 - p.x
        let my = 1.0 as f32 - p.y
        let a = (mx * my) * w0
        let b = (p.x * my) * w1
        let c = (mx * p.y) * w2
        let d = (p.x * p.y) * w3
        let num = 4.0 as f32 * (((a + b) + c) + d)
        let inf = mem.f32_from_bits(0x7f800000)
        if sum > 0.0 && sum < inf && num < inf {
            return num / sum
        }
    }
    // Retain scaled sampling for degenerate or out-of-range inputs.
    let result: f32 = ffi.lml_bilinear_pdf(p, w)
    return result
}

pub fn sample_bilinear(u: rec.Vec2f, w: usize) -> rec.Vec2f {
    let result: rec.Vec2f = ffi.lml_sample_bilinear(u, w)
    return result
}

pub fn invert_bilinear_sample(p: rec.Vec2f, w: usize) -> rec.Vec2f {
    let result: rec.Vec2f = ffi.lml_invert_bilinear_sample(p, w)
    return result
}

pub fn pc1d_init(pc: usize, values: usize, n: i32, min_v: f32, max_v: f32) -> i32 {
    let result: i32 = ffi.lml_pc1d_init_f32_sequential(pc, values, n, min_v, max_v)
    return result
}

pub fn pc1d_free(pc: usize) {
    ffi.lml_pc1d_free(pc)
}

pub fn pc1d_sample(pc: usize, u: f32, out_pdf: usize, out_off: usize) -> f32 {
    let result: f32 = ffi.lml_pc1d_sample(pc, u, out_pdf, out_off)
    return result
}

pub fn radical_inverse_indexed(base_idx: i32, a_in: i64) -> f32 {
    let result: f32 = ffi.lml_radical_inverse_indexed_f32(base_idx, a_in)
    return result
}

pub fn owen_scrambled_radical_inverse_indexed(base_idx: i32, a_in: i64, hash: i32) -> f32 {
    let result: f32 = ffi.lml_owen_scrambled_radical_inverse_indexed_f32(base_idx, a_in, hash)
    return result
}

pub fn halton_lut_init() {
    ffi.lml_halton_lut_init()
}

pub fn halton_scrambled_radical_inverse_preinitialized(base_idx: i32, a_in: i64, seed: i32) -> f32 {
    let result: f32 = ffi.lml_halton_scrambled_radical_inverse_preinitialized(base_idx, a_in, seed)
    return result
}

pub fn halton_scrambled_radical_inverse(base_idx: i32, a_in: i64, seed: i32) -> f32 {
    let result: f32 = ffi.lml_halton_scrambled_radical_inverse(base_idx, a_in, seed)
    return result
}

fn fast_owen_scramble(v_in: i32, seed: i32) -> i32 {
    let result: i32 = ffi.lml_fast_owen_scramble(v_in, seed)
    return result
}

// XOR the columns selected by the low 52 bits of a frame or pixel code.
fn sobol_columns(row: usize, bits: i64) -> i64 {
    let masked: i64 = bits & 4503599627370495
    var b: i64 = masked
    var sum: i64 = 0
    while b != 0 {
        let col: i64 = ffi.cttz_i64(b, true)
        let v: i64 = mem.load_i64(row + col as usize * 8)
        let next: i64 = sum ^ v
        let rest: i64 = b & (b - 1)
        b = rest
        sum = next
    }
    return sum
}

// SobolIntervalToIndex: the pixel selects a dyadic interval in dimensions
// 0 and 1, not a per-pixel randomization of the sample number. The 26th
// inverse row consumes all 52 bits, so there is no corresponding frame row.
pub fn sobol_interval_to_index(m: i32, frame: i64, x: i32, y: i32) -> i64 {
    let row: i32 = m - 1
    if row as u32 >= 26 as u32 {
        return frame
    }
    let offset: i64 = row as u32 as i64 * 52
    var flip: i64 = 0
    if m == 26 {
        flip = 0
    } else {
        let delta: i64 = sobol_columns(samples.vdc_sobol_matrices() + offset as usize * 8, frame)
        flip = delta
    }
    let m64: i64 = m as u32 as i64
    let code: i64 = ((x as u32 as i64 << m64) | y as u32 as i64) ^ flip
    let low: i64 = sobol_columns(samples.vdc_sobol_matrices_inv() + offset as usize * 8, code)
    return (frame << (m64 << 1)) ^ low
}

pub fn sobol_sample_mode(index: i64, dim: i32, seed: i32, mode: i32) -> f32 {
    let result: f32 = ffi.lml_sobol_sample(samples.sobol_matrices32(), index, dim, seed, mode)
    return result
}

pub fn sobol_sample(a_in: i64, dim: i32, seed: i32, do_scramble: i32) -> f32 {
    let result: f32 = ffi.lml_sobol_sample(samples.sobol_matrices32(), a_in, dim, seed, if do_scramble != 0 { 2 } else { 0 })
    return result
}

fn sobol_rev_ensure_init() {
    var exit_check: i32 = 0
    loop {
        let r: i32 = mem.atomic_load_i32(data.sobol_rev_state())
        if r == 2 {
            exit_check = 0
            break
        }
        if r == 1 {
            ffi.lml_thread_yield()
            continue
        }
        let cx: rec.I32FlagResult = vec.exchange_i32(data.sobol_rev_state(), 0, 1)
        if !cx.flag {
            continue
        }
        exit_check = 1
        break
    }
    if exit_check == 0 {
        return
    }
    ffi.lml_sobol_prepare8(samples.sobol_matrices32(), data.sobol_matrices32_rev(), data.sobol_dim_seed0())
    mem.atomic_store_i32(data.sobol_rev_state(), 2)
}

pub fn sobol_simd_init() {
    let r: i32 = mem.atomic_load_i32(data.sobol_rev_state())
    if r == 2 {
        return
    }
    sobol_rev_ensure_init()
}

pub fn sobol_sample_prepared_block8(a_in: i64, dim_block: i32, seeds: rec.I32x8, do_scramble: i32) -> rec.F32x8 {
    let result: rec.F32x8 = ffi.lml_sobol_sample_prepared_block8(data.sobol_matrices32_rev(), a_in, dim_block, seeds, do_scramble)
    return result
}

pub fn sobol_sample_block8(a_in: i64, dim_block: i32, seeds: rec.I32x8, do_scramble: i32) -> rec.F32x8 {
    let ready: i32 = mem.atomic_load_i32(data.sobol_rev_state())
    if ready != 2 {
        sobol_rev_ensure_init()
    }
    let r: rec.F32x8 = sobol_sample_prepared_block8(a_in, dim_block, seeds, do_scramble)
    return r
}

pub fn sobol_sample_block8_seed0(a_in: i64, dim_block: i32) -> rec.F32x8 {
    let ready: i32 = mem.atomic_load_i32(data.sobol_rev_state())
    if ready != 2 {
        sobol_rev_ensure_init()
    }
    let sp: usize = data.sobol_dim_seed0() + (dim_block & 127) as u32 as i64 as usize * 32
    let seeds: rec.I32x8 = codec.read_i32x8(sp)
    let r: rec.F32x8 = sobol_sample_prepared_block8(a_in, dim_block, seeds, 1)
    return r
}

pub fn get_pmj02bn_sample(set_idx: i32, sample_idx: i32) -> rec.Vec2f {
    let result: rec.Vec2f = ffi.lml_get_pmj02bn_sample(samples.pmj02_samples(), set_idx, sample_idx)
    return result
}

// v4 indexes BlueNoiseTextures[texture][x][y] and normalizes with
// a single-precision division even in a binary64 build.
pub fn bluenoise_unorm_f32(tex_idx: i32, px: i32, py: i32) -> f32 {
    let tile = (tex_idx as u32 % 48 as u32) as usize
    let offset = tile * 16384 + (px & 127) as usize * 128 + (py & 127) as usize
    let value = mem.load_u16(samples.bluenoise_textures() + offset * 2)
    return (value as f32 / 65535.0 as f32) as f32
}

pub fn encode_morton2(x: i32, y: i32) -> i64 {
    let result: i64 = ffi.lml_encode_morton2(x, y)
    return result
}

// Preconditions: 0 < n <= INT_MAX, finite nonnegative weights and positive sum.
pub fn alias_build(weights: usize, aliases: usize, n: i32, sum: f64, pmf: usize) -> bool {
    let keep: bool = pmf != 0
    let count: i64 = n as u32 as i64
    let stack: usize = ffi.lml_alloc_zero(count << 2)
    let oom: bool = stack == 0
    let nf: f32 = n as u32 as f32
    let sf: f32 = sum as f32
    if oom {
        return false
    }
    var i: i64 = 0
    var lo: i64 = 0
    var hi: i64 = count
    var under: i64 = 0
    var over: i64 = 0
    loop {
        let wp: usize = weights + i as usize * 4
        let w: f32 = mem.load_f32(wp)
        let p: f32 = w / sf
        if keep {
            mem.store_f32(pmf + i as usize * 4, p)
        }
        let q: f32 = p * nf
        mem.store_f32(wp, q)
        let small: bool = q < 1.0 as f32
        let decHi: i64 = hi - 1
        let incLo: i64 = lo + 1
        let slot: i64 = if small { lo } else { decHi }
        mem.store_i32(stack + slot as usize * 4, i as i32)
        let nextLo: i64 = if small { incLo } else { lo }
        let nextHi: i64 = if small { hi } else { decHi }
        let inc: i64 = i + 1
        if !(inc as u64 < count as u64) {
            under = nextLo
            over = nextHi
            break
        }
        i = inc
        lo = nextLo
        hi = nextHi
    }
    var nonemptyU: bool = false
    loop {
        nonemptyU = under != 0
        if !(nonemptyU && (over != count)) {
            break
        }
        let un: i64 = under - 1
        let ov: i64 = over + 1
        let pu: usize = stack + un as usize * 4
        let po: usize = stack + over as usize * 4
        let u: i32 = mem.load_i32(pu)
        let o: i32 = mem.load_i32(po)
        mem.store_i32(aliases + u as usize * 4, o)
        let op: usize = weights + o as usize * 4
        let uq: f32 = mem.load_f32(weights + u as usize * 4)
        let oq: f32 = mem.load_f32(op)
        let excess: f32 = (uq + oq) - 1.0 as f32
        mem.store_f32(op, excess)
        let below: bool = excess < 1.0 as f32
        let dest: usize = if below { pu } else { po }
        mem.store_i32(dest, o)
        let lower: i64 = if below { under } else { un }
        let upper: i64 = if below { ov } else { over }
        under = lower
        over = upper
    }
    let first: i64 = if nonemptyU { 0 } else { over }
    let last: i64 = if nonemptyU { under } else { count }
    var k: i64 = first
    while k != last {
        let index: i32 = mem.load_i32(stack + k as usize * 4)
        mem.store_f32(weights + index as usize * 4, 1.0 as f32)
        mem.store_i32(aliases + index as usize * 4, index)
        let k1: i64 = k + 1
        k = k1
    }
    ffi.lml_free(stack)
    return true
}

// As in AliasTable::Sample, clamp the rounded offset and the residual.
pub fn alias_sample(q: usize, aliases: usize, n: i32, u: f32, rem: usize) -> i32 {
    let scaled: f32 = u * n as u32 as f32
    let trunc: i32 = scaled as u32 as i32
    let inside: bool = trunc as u32 < n as u32
    let i: i32 = if inside { trunc } else { n - 1 }
    let up: f32 = ffi.minnum_f32(scaled - i as u32 as f32, 0.99999994 as f32)
    let threshold: f32 = mem.load_f32(q + i as usize * 4)
    let other: i32 = mem.load_i32(aliases + i as usize * 4)
    let own: bool = up < threshold
    let out: i32 = if own { i } else { other }
    if rem == 0 {
        return out
    }
    let width: f32 = if own { threshold } else { 1.0 as f32 - threshold }
    let offset: f32 = if own { up } else { up - threshold }
    let v: f32 = ffi.minnum_f32(offset / width, 0.99999994 as f32)
    mem.store_f32(rem, v)
    return out
}

// Piecewise-constant sampling shared by patch geometry and image lights.
pub fn safe_fptosi_clamped(v: f32, hi_i: i32) -> i32 {
    let hi_f: f32 = hi_i as f32
    let v0: f32 = if v >= 0.0 as f32 { v } else { 0.0 as f32 }
    let v1: f32 = if v0 <= hi_f { v0 } else { hi_f }
    let iv: i32 = v1 as i32
    let iv1: i32 = if iv < 0 { 0 } else { iv }
    return if iv1 > hi_i { hi_i } else { iv1 }
}

// Guide-accelerated branchless cmov inverse-CDF 1D sampler (matches v4o FindIntervalBranchlessRange)
// Return the selected cell and the FP32 residual, which can round to 1.
fn cdf_sample_1d_rem(cdf: usize, n: i32, guide: usize, u: f32, out_rem: usize) -> i32 {
    var base: i32 = 0
    var len_value: i32 = 0
    if guide != 0 {
        let b: i32 = safe_fptosi_clamped(u * 128.0 as f32, 127)
        let b64: i64 = b as u32 as i64
        let b1_64: i64 = b64 + 1
        let lo16: i16 = mem.load_i16(guide + b64 as usize * 2)
        let hi16: i16 = mem.load_i16(guide + b1_64 as usize * 2)
        let lo_g: i32 = lo16 as u16 as i32
        let len_g: i32 = (hi16 as u16 as i32 - lo_g) + 1
        base = lo_g
        len_value = len_g
    } else {
        base = 0
        len_value = n
    }
    while len_value > 1 {
        let half: i32 = (len_value as u32 >> 1 as u32) as i32
        let mid: i32 = base + half
        let mv: f32 = mem.load_f32(cdf + mid as u32 as i64 as usize * 4)
        let base_n: i32 = if mv <= u { mid } else { base }
        let len_n: i32 = len_value - half
        base = base_n
        len_value = len_n
    }
    let o64: i64 = base as u32 as i64
    let o1_64: i64 = o64 + 1
    let c0: f32 = mem.load_f32(cdf + o64 as usize * 4)
    let c1: f32 = mem.load_f32(cdf + o1_64 as usize * 4)
    let du: f32 = u - c0
    let dcdf: f32 = c1 - c0
    let dc_pos: bool = dcdf > 0.0 as f32
    let rem: f32 = if dc_pos { du / dcdf } else { du }
    mem.store_f32(out_rem, rem)
    return base
}

// v4 returns (offset + du) / n on [0,1]. Do not move a rounded UV
// back into its cell: Sample uses the offset, PDF and ImageLe use the UV.
fn pc2d_cell_pos(idx: i32, rem: f32, n: i32) -> f32 {
    return (idx as f32 + rem) / n as f32
}

// Keep the unnormalized FP32 weight alongside each RGB texel.
pub fn pc2d_read_packed(packed: usize, cidx: i64) -> rec.F32x4 {
    let fv32: rec.F32x4 = codec.read_f32x4(packed + cidx as usize * 16)
    return fv32
}

// Both packed and plain maps retain v4's original per-cell weights.
fn pc2d_weight(pc2: usize, idx: i64) -> f32 {
    let packed: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
    if packed != 0 {
        let rgba: rec.F32x4 = pc2d_read_packed(packed, idx)
        return rgba.w
    }
    let grid: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_WEIGHTS)
    let v: f32 = mem.load_f32(grid + idx as usize * 4)
    return v
}

pub fn pc2d_sample(pc2: usize, u: rec.Vec2f, out_pdf: usize) -> rec.Vec2f {
    let rem_x_a: usize = mem.stack(4, 4)
    let rem_y_a: usize = mem.stack(4, 4)
    if pc2 != 0 {
        let nu: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NU)
        let nv: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NV)
        let marg: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_MARG_PTR)
        let cond: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_COND_PTR)
        let m_n: bool = marg == 0
        if !(m_n || (cond == 0)) {
            let nu64: i64 = nu as i64
            let mguide: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_MARG_GUIDE)
            let cguide: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_COND_GUIDE)
            let v_idx_c: i32 = cdf_sample_1d_rem(marg, nv, mguide, u.y, rem_y_a)
            let v64_c: i64 = v_idx_c as i64
            let has_cg: bool = cguide != 0
            let row_guide: usize = if has_cg { cguide + (v64_c * 129) as usize * 2 } else { 0 }
            let u_idx_c: i32 = cdf_sample_1d_rem(cond + (v64_c * (nu64 + 1)) as usize * 4, nu, row_guide, u.x, rem_x_a)
            let rx_c: f32 = mem.load_f32(rem_x_a)
            let ry_c: f32 = mem.load_f32(rem_y_a)
            let pos_x: f32 = pc2d_cell_pos(u_idx_c, rx_c, nu)
            let pos_y: f32 = pc2d_cell_pos(v_idx_c, ry_c, nv)
            if out_pdf != 0 {
                let rows: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_ROW_INTEGRALS)
                let row_int: f32 = mem.load_f32(rows + v64_c as usize * 4)
                let integral: f32 = mem.load_f32(pc2 + layout.PIECEWISE_CONSTANT2D_INTEGRAL)
                let row_pos: bool = row_int > 0.0 as f32
                var pdf: f32 = 0.0
                if row_pos && (integral > 0.0 as f32) {
                    let weight: f32 = pc2d_weight(pc2, (v64_c * nu64) + u_idx_c as i64)
                    let px: f32 = weight / row_int
                    let prod: f32 = px * (row_int / integral)
                    pdf = prod
                } else {
                    pdf = 0.0 as f32
                }
                mem.store_f32(out_pdf, pdf)
            }
            let r0: rec.Vec2f = rec.Vec2f { x: pos_x, y: 0.0 }
            let r1: rec.Vec2f = vec.with_vec2f_1(r0, pos_y)
            return r1
        }
    }
    if out_pdf == 0 {
        return rec.zero_vec2f()
    }
    mem.store_f32(out_pdf, 0.0 as f32)
    return rec.zero_vec2f()
}

pub fn pc2d_pdf(pc2: usize, uv: rec.Vec2f) -> f32 {
    if pc2 == 0 {
        return 0.0 as f32
    }
    let f7: usize = pc2 + layout.PIECEWISE_CONSTANT2D_INTEGRAL
    let nu: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NU)
    let nv: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NV)
    let nx: bool = nu > 0
    if !(nx && (nv > 0)) {
        return 0.0 as f32
    }
    let uf: f32 = uv.x * nu as f32
    let vf: f32 = uv.y * nv as f32
    let num1: i32 = nu - 1
    let nvm1: i32 = nv - 1
    let iu: i32 = safe_fptosi_clamped(uf, num1)
    let iv: i32 = safe_fptosi_clamped(vf, nvm1)
    let weight: f32 = pc2d_weight(pc2, (iv as i64 * nu as i64) + iu as i64)
    let integral: f32 = mem.load_f32(f7)
    return weight / integral
}
