use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.env_map
use render.film_camera
use render.intersection
use render.materials
use render.portal
use render.shapes
use render.spherical_rectangle
use render.spherical_triangle
use std.native as mem

// A finite bounding sphere can have a non-representable squared radius.
pub fn bounding_radius(diagonal: rec.Vec3f) -> f64 {
    let r = linalg_shims.vec3_len(diagonal)
    if r >= mem.f64_from_bits(0x2000000000000000) && r < mem.f64_from_bits(0x7ff0000000000000) { return r }
    let xy = ffi.maxnum_f64(ffi.fabs_f64(diagonal.x), ffi.fabs_f64(diagonal.y))
    let scale = intersection.geometry_scale(ffi.maxnum_f64(xy, ffi.fabs_f64(diagonal.z)))
    let scaled = linalg_shims.vec3_make(diagonal.x / scale, diagonal.y / scale, diagonal.z / scale)
    return linalg_shims.vec3_len(scaled) * scale
}

fn light_hash_pt(p: rec.Vec3f) -> f64 {
    let x: f64 = p.x + 0.0
    let y: f64 = p.y + 0.0
    let z: f64 = p.z + 0.0
    let b0: i64 = mem.f64_bits(x) as i64
    let b1: i64 = mem.f64_bits(y) as i64
    let z2_64: i64 = mem.f64_bits(z) as i64
    let h0_p0: i64 = b0 + -7046029254386353131
    let h0_p3: i64 = (h0_p0 ^ (h0_p0 as u64 >> 30 as u64) as i64) * -4658895280553007687
    let h0: i64 = h0_p3 ^ b1
    let h1: i64 = ((h0 ^ (h0 as u64 >> 30 as u64) as i64) * -4658895280553007687) ^ z2_64
    let h1c: i64 = (h1 ^ (h1 as u64 >> 27 as u64) as i64) * -7723592293110705685
    let top53: i64 = ((h1c ^ (h1c as u64 >> 31 as u64) as i64) as u64 >> 11 as u64) as i64
    return top53 as u64 as f64 * 1.1102230246251565e-16
}

pub fn light_eval_illum4(light: usize, rgb: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let rgb_slot: usize = light + layout.PBRT_LIGHT_SPECTRUM_TABLE
    let bk: i32 = mem.load_i32(light + layout.PBRT_LIGHT_SPECTRUM_KIND)
    if bk == 2 {
        let table: usize = mem.load_usize(rgb_slot)
        let spectrum_2: rec.F64x4 = spectrum.densely_sampled_eval4(table + layout.PBRT_EMISSION_VALUES, lams)
        return spectrum_2
    }
    let bins: rec.F64x4 = spectrum.tabulated_nm(lams)
    let rgb_space: usize = spectrum.rgb_source_space(rgb_slot)
    if bk == 0 {
        let sd: rec.F64x4 = materials.illuminant_in_space(rgb_space, rgb, bins)
        return sd
    }
    let poly4: rec.F64x4 = codec.read_f64x4(light + layout.PBRT_LIGHT_POLYNOMIAL)
    let sb: rec.F64x4 = spectrum.rgb_poly4_illum_eval_in_space(rgb_space, poly4, bins)
    return sb
}

pub fn splat4(v: f64) -> rec.F64x4 {
    let a: rec.F64x4 = rec.F64x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(a, rec.zero_f64x4())
    return b
}

pub fn equal_area_sphere_to_square(d: rec.Vec3f) -> rec.Vec2f {
    let dx: f64 = d.x
    let dy: f64 = d.y
    let dz: f64 = d.z
    let x: f64 = ffi.fabs_f64(dx)
    let y: f64 = ffi.fabs_f64(dy)
    let z: f64 = ffi.fabs_f64(dz)
    let r: f64 = ffi.lml_safe_sqrt_f64(1.0 - z)
    let a: f64 = ffi.maxnum_f64(x, y)
    let b0: f64 = ffi.minnum_f64(x, y)
    let az: bool = a == 0.0
    let b: f64 = if az { 0.0 } else { b0 / a }
    let p6: f64 = ffi.fma_f64(b, -0.025139097234348352, 0.04190388180291657)
    let p5: f64 = ffi.fma_f64(b, p6, 0.08817706647753162)
    let p4: f64 = ffi.fma_f64(b, p5, -0.24733373328126895)
    let p3: f64 = ffi.fma_f64(b, p4, 0.006157201789828022)
    let p2: f64 = ffi.fma_f64(b, p3, 0.6362265452740161)
    let phi0: f64 = ffi.fma_f64(b, p2, 4.067585662467885e-6)
    let xlty: bool = x < y
    let v0: f64 = (if xlty { 1.0 - phi0 } else { phi0 }) * r
    let u0: f64 = r - v0
    let south: bool = dz < 0.0
    let u_s: f64 = 1.0 - v0
    let v_s: f64 = 1.0 - u0
    let u1: f64 = if south { u_s } else { u0 }
    let v1: f64 = if south { v_s } else { v0 }
    let u2: f64 = ffi.copysign_f64(u1, dx)
    let v2: f64 = ffi.copysign_f64(v1, dy)
    let uf0: f64 = u2 + 1.0
    let vf0: f64 = v2 + 1.0
    let uf: f64 = 0.5 * uf0
    let vf: f64 = 0.5 * vf0
    let r0: rec.Vec2f = rec.Vec2f { x: uf, y: 0.0 }
    let r1: rec.Vec2f = vec.with_vec2f_1(r0, vf)
    return r1
}

fn safe_fptosi_clamped(v: f64, hi_i: i32) -> i32 {
    let hi_f: f64 = hi_i as f64
    let v0: f64 = if v >= 0.0 { v } else { 0.0 }
    let iv: i32 = (if v0 <= hi_f { v0 } else { hi_f }) as i32
    let iv1: i32 = if iv < 0 { 0 } else { iv }
    return if iv1 > hi_i { hi_i } else { iv1 }
}

// Build 128-entry uint16_t inverse-CDF guide table (129 entries: guide[0..128])
// Exact v4o bracket invariant: for any u in [0, 1) with b = clamp(int(u * 128), 0, 127),
// guide[b] <= o* <= guide[b+1] AND cdf[guide[b]] <= u
// where o* = max { i in [0, n-1] : cdf[i] <= u }.
pub fn cdf_build_guide(cdf: usize, n: i32, out_guide: usize) {
    mem.store_i16(out_guide, 0)
    let nm1: i32 = n - 1
    var b: i32 = 1
    var k: i32 = 0
    loop {
        let tb: f64 = b as f64 * 0.0078125
        var k_cur: i32 = k
        loop {
            let k1: i32 = k_cur + 1
            if !(k1 < n) {
                break
            }
            let cv: f64 = mem.load_f64(cdf + k1 as i64 as usize * 8)
            if !(cv <= tb) {
                break
            }
            k_cur = k1
        }
        mem.store_i16(out_guide + b as i64 as usize * 2, k_cur as i16)
        let b1: i32 = b + 1
        if !(b1 < 128) {
            break
        }
        b = b1
        k = k_cur
    }
    mem.store_i16(out_guide + 256, nm1 as i16)
}

// Guide-accelerated branchless cmov inverse-CDF 1D sampler (matches v4o FindIntervalBranchlessRange)
// Return the selected cell and the FP32 residual, which can round to 1.
fn cdf_sample_1d_rem(cdf: usize, n: i32, guide: usize, u: f64, out_rem: usize) -> i32 {
    var base: i32 = 0
    var len_value: i32 = 0
    if guide != 0 {
        let b: i32 = safe_fptosi_clamped(u * 128.0, 127)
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
        let mv: f64 = mem.load_f64(cdf + mid as u32 as i64 as usize * 8)
        let base_n: i32 = if mv <= u { mid } else { base }
        let len_n: i32 = len_value - half
        base = base_n
        len_value = len_n
    }
    let o64: i64 = base as u32 as i64
    let o1_64: i64 = o64 + 1
    let c0: f64 = mem.load_f64(cdf + o64 as usize * 8)
    let c1: f64 = mem.load_f64(cdf + o1_64 as usize * 8)
    let du: f64 = u - c0
    let dcdf: f64 = c1 - c0
    let dc_pos: bool = dcdf > 0.0
    mem.store_f64(out_rem, if dc_pos { du / dcdf } else { du })
    return base
}

// v4 returns (offset + du) / n on [0,1]. Do not move a rounded UV
// back into its cell: Sample uses the offset, PDF and ImageLe use the UV.
fn pc2d_cell_pos(idx: i32, rem: f64, n: i32) -> f64 {
    return (idx as f64 + rem) / n as f64
}

// Keep the unnormalized FP32 weight alongside each RGB texel.
fn pc2d_read_packed(packed: usize, cidx: i64) -> rec.F64x4 {
    let fv32: rec.F64x4 = codec.read_f64x4(packed + cidx as usize * 32)
    return fv32
}

pub fn pc2d_free(pc2: usize) {
    if pc2 == 0 {
        return
    }
    let f4: usize = pc2 + layout.PIECEWISE_CONSTANT2D_MARG_PTR
    let f5: usize = pc2 + layout.PIECEWISE_CONSTANT2D_COND_PTR
    let f6: usize = pc2 + layout.PIECEWISE_CONSTANT2D_WEIGHTS
    let f9: usize = pc2 + layout.PIECEWISE_CONSTANT2D_MARG_GUIDE
    let f10: usize = pc2 + layout.PIECEWISE_CONSTANT2D_COND_GUIDE
    let f11: usize = pc2 + layout.PIECEWISE_CONSTANT2D_PACKED_PIX
    let f12: usize = pc2 + layout.PIECEWISE_CONSTANT2D_ROW_INTEGRALS
    let p4: usize = mem.load_usize(f4)
    let p5: usize = mem.load_usize(f5)
    let p6: usize = mem.load_usize(f6)
    let p9: usize = mem.load_usize(f9)
    let p10: usize = mem.load_usize(f10)
    let p11: usize = mem.load_usize(f11)
    let p12: usize = mem.load_usize(f12)
    ffi.lml_free(p4)
    ffi.lml_free(p5)
    ffi.lml_free(p6)
    ffi.lml_free(p9)
    ffi.lml_free(p10)
    ffi.lml_free(p11)
    ffi.lml_free(p12)
    mem.store_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NU, 0)
    mem.store_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NV, 0)
    mem.store_usize(f4, 0)
    mem.store_usize(f5, 0)
    mem.store_usize(f6, 0)
    mem.store_i32(pc2 + layout.PIECEWISE_CONSTANT2D_FLAGS, 0)
    mem.store_usize(f9, 0)
    mem.store_usize(f10, 0)
    mem.store_usize(f11, 0)
    mem.store_usize(f12, 0)
}

// Both packed and plain maps retain v4's original per-cell weights.
fn pc2d_weight(pc2: usize, idx: i64) -> f64 {
    let packed: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
    if packed != 0 {
        let rgba: rec.F64x4 = pc2d_read_packed(packed, idx)
        return rgba.w
    }
    let grid: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_WEIGHTS)
    let v: f64 = mem.load_f64(grid + idx as usize * 8)
    return v
}

pub fn pc2d_sample(pc2: usize, u: rec.Vec2f, out_pdf: usize) -> rec.Vec2f {
    let rem_x_a: usize = mem.stack(8, 8)
    let rem_y_a: usize = mem.stack(8, 8)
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
            let u_idx_c: i32 = cdf_sample_1d_rem(cond + (v64_c * (nu64 + 1)) as usize * 8, nu, row_guide, u.x, rem_x_a)
            let rx_c: f64 = mem.load_f64(rem_x_a)
            let ry_c: f64 = mem.load_f64(rem_y_a)
            let pos_x: f64 = pc2d_cell_pos(u_idx_c, rx_c, nu)
            let pos_y: f64 = pc2d_cell_pos(v_idx_c, ry_c, nv)
            if out_pdf != 0 {
                let rows: usize = mem.load_usize(pc2 + layout.PIECEWISE_CONSTANT2D_ROW_INTEGRALS)
                let row_int: f64 = mem.load_f64(rows + v64_c as usize * 8)
                let integral: f64 = mem.load_f64(pc2 + layout.PIECEWISE_CONSTANT2D_INTEGRAL)
                let row_pos: bool = row_int > 0.0
                var pdf: f64 = 0.0
                if row_pos && (integral > 0.0) {
                    let weight: f64 = pc2d_weight(pc2, (v64_c * nu64) + u_idx_c as i64)
                    let px: f64 = weight / row_int
                    let prod: f64 = px * (row_int / integral)
                    pdf = prod
                } else {
                    pdf = 0.0
                }
                mem.store_f64(out_pdf, pdf)
            }
            let r0: rec.Vec2f = rec.Vec2f { x: pos_x, y: 0.0 }
            let r1: rec.Vec2f = vec.with_vec2f_1(r0, pos_y)
            return r1
        }
    }
    if out_pdf == 0 {
        return rec.zero_vec2f()
    }
    mem.store_f64(out_pdf, 0.0)
    return rec.zero_vec2f()
}

pub fn pc2d_pdf(pc2: usize, uv: rec.Vec2f) -> f64 {
    if pc2 == 0 {
        return 0.0
    }
    let f7: usize = pc2 + layout.PIECEWISE_CONSTANT2D_INTEGRAL
    let nu: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NU)
    let nv: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NV)
    let nx: bool = nu > 0
    if !(nx && (nv > 0)) {
        return 0.0
    }
    let uf: f64 = uv.x * nu as f64
    let vf: f64 = uv.y * nv as f64
    let num1: i32 = nu - 1
    let nvm1: i32 = nv - 1
    let iu: i32 = safe_fptosi_clamped(uf, num1)
    let iv: i32 = safe_fptosi_clamped(vf, nvm1)
    let weight: f64 = pc2d_weight(pc2, (iv as i64 * nu as i64) + iu as i64)
    let integral: f64 = mem.load_f64(f7)
    return weight / integral
}

pub fn light_free(light: usize) {
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f13: usize = light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    if kind == 3 {
        return
    }
    let pc2a: usize = mem.load_usize(f12)
    if pc2a != 0 {
        if kind != 8 {
            pc2d_free(pc2a)
        }
        ffi.lml_free(pc2a)
        mem.store_usize(f12, 0)
    }
    let pc2b: usize = mem.load_usize(f13)
    if pc2b == 0 {
        return
    }
    if kind == 8 {
        ffi.lml_free(pc2b)
        mem.store_usize(f13, 0)
        return
    }
    pc2d_free(pc2b)
    ffi.lml_free(pc2b)
    mem.store_usize(f13, 0)
}

// Packed texels and the original image are in the same source gamut.
// Reconstruct there, not after an RGB matrix conversion to sRGB.
pub fn image_illuminant(img: usize, rgb: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let id: i32 = mem.load_i32(img + layout.PBRT_IMAGE_COLOR_SPACE)
    let cs: usize = spectrum.colorspace_for_image(id)
    let spec: rec.F64x4 = materials.illuminant_in_space(cs, rgb, lams)
    return spec
}

// v4 ImageLe samples the returned UV, not the CDF offset or the direction
// converted back to UV. The packed texels may be the only remaining copy.
pub fn image_infinite_le_uv(light: usize, map_value: usize, uv: rec.Vec2f, lams: rec.F64x4) -> rec.F64x4 {
    let img: usize = mem.load_usize(light + layout.PBRT_LIGHT_AUX)
    if img == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    var packed: usize = 0
    if map_value != 0 {
        let pack: usize = mem.load_usize(map_value + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
        packed = pack
    } else {
        packed = 0
    }
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    let L: rec.F64x4 = image_le_uv(img, packed, true, scale, uv, lams)
    return L
}

fn image_le_uv(img: usize, packed: usize, oct: bool, scale: f64, uv: rec.Vec2f, lams: rec.F64x4) -> rec.F64x4 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let wb: bool = w <= 0
    if wb || (h <= 0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let xf: f64 = uv.x * w as f64
    let yf: f64 = uv.y * h as f64
    let wm1: i32 = w - 1
    let hm1: i32 = h - 1
    let x0: i32 = safe_fptosi_clamped(xf, w)
    let y0: i32 = safe_fptosi_clamped(yf, h)
    let uend: bool = x0 == w
    let vend: bool = y0 == h
    var ix: i32 = 0
    var iy: i32 = 0
    if uend || vend {
        let x1: i32 = if uend { wm1 } else { x0 }
        let y1: i32 = if vend { hm1 } else { y0 }
        let rev_x: i32 = wm1 - x1
        let rev_y: i32 = hm1 - y1
        let corner: bool = uend && vend
        let mirror_y: i32 = if corner { (h > 1) as i32 } else { rev_y }
        let flip_x: bool = oct && vend
        let flip_y: bool = oct && uend
        let x2: i32 = if flip_x { rev_x } else { x1 }
        let y2: i32 = if flip_y { mirror_y } else { y1 }
        ix = x2
        iy = y2
    } else {
        ix = x0
        iy = y0
    }
    var rgb: rec.Vec3f = rec.zero_vec3f()
    if packed != 0 {
        let idxpk: i64 = (iy as u32 as i64 * w as u32 as i64) + ix as u32 as i64
        let pixel: rec.F64x4 = pc2d_read_packed(packed, idxpk)
        let rgbpk: rec.Vec3f = linalg_shims.vec3_make(pixel.x, pixel.y, pixel.z)
        rgb = rgbpk
    } else {
        var visit_slow_ld: bool = false
        let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
        let fmt: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
        let pix: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
        let f_ok2: bool = ch >= 3
        var r0: f64 = 0.0
        var g0: f64 = 0.0
        var b0: f64 = 0.0
        if f_ok2 && (pix != 0) {
            let pidx: i64 = (iy as u32 as i64 * w as u32 as i64) + ix as u32 as i64
            let foff: i64 = pidx * ch as u32 as i64
            if fmt == 1 {
                let hp0: usize = pix + foff as usize * 2
                let h0: i16 = mem.load_i16(hp0)
                let h1: i16 = mem.load_i16(hp0 + 2)
                let h2: i16 = mem.load_i16(hp0 + 4)
                let rh: f64 = ffi.lml_half_to_f32(h0) as f64
                let gh: f64 = ffi.lml_half_to_f32(h1) as f64
                let bh: f64 = ffi.lml_half_to_f32(h2) as f64
                r0 = rh
                g0 = gh
                b0 = bh
            } else {
                if fmt == 2 {
                    let fp0: usize = pix + foff as usize * 4
                    let rf_f: f32 = mem.load_f32(fp0)
                    let gf_f: f32 = mem.load_f32(fp0 + 4)
                    let bf_f: f32 = mem.load_f32(fp0 + 8)
                    let rf: f64 = rf_f as f64
                    let gf: f64 = gf_f as f64
                    let bf: f64 = bf_f as f64
                    r0 = rf
                    g0 = gf
                    b0 = bf
                } else {
                    visit_slow_ld = true
                }
            }
        } else {
            visit_slow_ld = true
        }
        if visit_slow_ld {
            let rs: f64 = image_io.image_get_channel(img, ix, iy, 0, 3)
            let gs: f64 = image_io.image_get_channel(img, ix, iy, 1, 3)
            let bs: f64 = image_io.image_get_channel(img, ix, iy, 2, 3)
            r0 = rs
            g0 = gs
            b0 = bs
        }
        let r_ok0: bool = r0 > 0.0
        let r: f64 = if r_ok0 && (r0 < mem.f64_from_bits(0x7ff0000000000000)) { r0 } else { 0.0 }
        let g_ok0: bool = g0 > 0.0
        let g: f64 = if g_ok0 && (g0 < mem.f64_from_bits(0x7ff0000000000000)) { g0 } else { 0.0 }
        let b_ok0: bool = b0 > 0.0
        let b: f64 = if b_ok0 && (b0 < mem.f64_from_bits(0x7ff0000000000000)) { b0 } else { 0.0 }
        let raw: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
        rgb = raw
    }
    let spec: rec.F64x4 = image_illuminant(img, rgb, lams)
    let vs: rec.F64x4 = splat4(scale)
    return vec.fmul_f64x4(spec, vs)
}

pub fn light_le(light: usize, ray_d: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let rd_lsq: f64 = linalg_shims.vec3_len_sq(ray_d)
    if !(rd_lsq > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f2: usize = light + layout.PBRT_LIGHT_RGB
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    if kind == 4 {
        let rgb: rec.Vec3f = codec.read_vec3f(f2)
        let spec: rec.F64x4 = light_eval_illum4(light, rgb, lams)
        let vs: rec.F64x4 = splat4(scale)
        return vec.fmul_f64x4(spec, vs)
    }
    let is_img5: bool = kind == 5
    if kind == 8 {
        let sample: rec.PortalSample = portal_get(light, rec.zero_vec3f(), rec.zero_vec2f(), ray_d, false, true, false)
        let pl: rec.F64x4 = portal_radiance(light, sample, lams)
        return pl
    }
    if !is_img5 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let wl0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, ray_d)
    let wl: rec.Vec3f = linalg_shims.vec3_normalize(wl0)
    let uv: rec.Vec2f = equal_area_sphere_to_square(wl)
    let pc2_c_le: usize = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let pc2_f_le: usize = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    let pc2_le: usize = if pc2_c_le != 0 { pc2_c_le } else { pc2_f_le }
    let res_i: rec.F64x4 = image_infinite_le_uv(light, pc2_le, uv, lams)
    return res_i
}

fn portal_get(light: usize, ref: rec.Vec3f, u: rec.Vec2f, w: rec.Vec3f, draw: bool, full: bool, origin_pdf: bool) -> rec.PortalSample {
    let data_value: usize = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    let points: usize = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let q: rec.PortalSample = portal.portal_query(data_value, points, ref, u, w, draw, full, origin_pdf)
    return q
}

fn portal_radiance(light: usize, q: rec.PortalSample, lams: rec.F64x4) -> rec.F64x4 {
    let image: usize = mem.load_usize(light + layout.PBRT_LIGHT_AUX)
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    let spec: rec.F64x4 = image_illuminant(image, q.radiance, lams)
    let v: rec.F64x4 = splat4(scale)
    return vec.fmul_f64x4(spec, v)
}

pub fn light_le_ray(light: usize, ray_o: rec.Vec3f, ray_d: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let kind: i32 = mem.load_i32(light)
    if kind != 8 {
        let r: rec.F64x4 = light_le(light, ray_d, lams)
        return r
    }
    let sample: rec.PortalSample = portal_get(light, ray_o, rec.zero_vec2f(), ray_d, false, false, false)
    let l: rec.F64x4 = portal_radiance(light, sample, lams)
    return l
}

pub fn portal_emission_pdf(light: usize, wi: rec.Vec3f) -> f64 {
    let q: rec.PortalSample = portal_get(light, rec.zero_vec3f(), rec.zero_vec2f(), wi, false, true, false)
    return q.pdf
}

// CPU v4: ctx.p() + wi * (2 * sceneRadius), with a rounded displacement.
fn infinite_light_point(ref: rec.Vec3f, wi: rec.Vec3f, radius: f64) -> rec.Vec3f {
    let dist: f64 = 2.0 * radius
    let px: f64 = ref.x + (wi.x * dist)
    let py: f64 = ref.y + (wi.y * dist)
    let r: rec.Vec3f = linalg_shims.vec3_make(px, py, ref.z + (wi.z * dist))
    return r
}

pub fn portal_sample(light: usize, ref: rec.Vec3f, u: rec.Vec2f, lams: rec.F64x4, full: bool) -> rec.LightLiSample {
    let q: rec.PortalSample = portal_get(light, ref, u, rec.zero_vec3f(), true, full, false)
    let pdf: f64 = q.pdf
    if !(pdf > 0.0) {
        return rec.zero_light_li_sample()
    }
    let wi: rec.Vec3f = q.direction
    let L: rec.F64x4 = portal_radiance(light, q, lams)
    let rad: f64 = mem.load_f64(light + layout.PBRT_LIGHT_P0)
    let p: rec.Vec3f = infinite_light_point(ref, wi, rad)
    let r0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), L)
    let r1: rec.LightLiSample = vec.with_light_li_sample_1(r0, wi)
    let r2: rec.LightLiSample = vec.with_light_li_sample_2(r1, pdf)
    let r3: rec.LightLiSample = vec.with_light_li_sample_3(r2, p)
    let r: rec.LightLiSample = vec.with_light_li_sample_5(r3, 1)
    return r
}

// Evaluate diffuse area emission (textured RGBIlluminantSpectrum with v-flip and ClampZero, or constant/baked).
fn area_eval_emission(light: usize, uv: rec.Vec2f, lams: rec.F64x4) -> rec.F64x4 {
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    let img: usize = mem.load_usize(light + layout.PBRT_LIGHT_AUX)
    if img == 0 {
        let rgb: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
        let spec: rec.F64x4 = light_eval_illum4(light, rgb, lams)
        let vs: rec.F64x4 = splat4(scale)
        return vec.fmul_f64x4(spec, vs)
    }
    let raw: rec.Vec3f = image_io.image_bilerp_rgb(img, uv.x, 1.0 - uv.y, 1)
    let r: f64 = env_map.fmax_z(raw.x, 0.0)
    let g: f64 = env_map.fmax_z(raw.y, 0.0)
    let b: f64 = env_map.fmax_z(raw.z, 0.0)
    let clamped: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let tspec: rec.F64x4 = image_illuminant(img, clamped, lams)
    let tvs: rec.F64x4 = splat4(scale)
    return vec.fmul_f64x4(tspec, tvs)
}

pub fn light_area_l(light: usize, n: rec.Vec3f, uv: rec.Vec2f, w: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let ts_raw: i32 = mem.load_i32(light + layout.PBRT_LIGHT_FLAGS)
    let ts: i32 = ts_raw & 1
    let dn: f64 = linalg_shims.dot_normal(w, n)
    let is_ts: bool = ts != 0
    if !(is_ts || (dn >= 0.0)) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let res: rec.F64x4 = area_eval_emission(light, uv, lams)
    return res
}

// Evaluate the reverse density using the interaction's stored coordinates.
pub fn area_pdf(light: usize, st: rec.Vec2f) -> f64 {
    let area = mem.load_f64(light + layout.PBRT_LIGHT_P0)
    if !(area > 0.0) {
        return 0.0 as f64
    }
    let shape = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    if shape == 0 {
        return 1.0 as f64 / area
    }
    return shapes.shape_emitter_pdf(shape, st, area)
}

pub fn sample_area_pdf(light: usize, meshes: usize, u: rec.Vec2f, u_tri: f64, pt_a: usize, pn_a: usize, err_value: usize, out_uv: usize) -> f64 {
    let r: rec.F64F64Result = area_position(light, meshes, u, u_tri, pt_a, pn_a, err_value, out_uv, false, false, rec.zero_vec3f(), rec.zero_vec3f())
    return r.a
}

// Return {sampled area PDF, shape-conditioned directional PDF or zero}.
// Emitted rays and area-only estimators do not have a reference point.
fn area_position(light: usize, meshes: usize, u: rec.Vec2f, u_tri: f64, pt_a: usize, pn_a: usize, err_value: usize, out_uv: usize, direct: bool, incident: bool, ref_p: rec.Vec3f, ref_n: rec.Vec3f) -> rec.F64F64Result {
    let uv_a: usize = mem.stack(layout.VEC2F_SIZE, 8)
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let mid: i32 = mem.load_i32(light + layout.PBRT_LIGHT_MESH_ID)
    let ts: i32 = mem.load_i32(light + layout.PBRT_LIGHT_FLAGS)
    let tot_area: f64 = mem.load_f64(light + layout.PBRT_LIGHT_P0)
    let shape: usize = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    var tidx: i32 = 0
    var flags: usize = 0
    let pos_pdf = mem.stack(8, 8)
    let uniform: f64 = if tot_area > 0.0 { 1.0 as f64 / tot_area } else { 0.0 }
    mem.store_f64(pos_pdf, uniform)
    var direction_pdf: f64 = 0.0
    if shape != 0 {
        var visit_sa_surface: bool = false
        var face: i32 = 0
        var shape_pdf: f64 = 0.0
        if direct {
            let kind: i32 = mem.load_i32(shape)
            if (kind == 3) && incident {
                let data_value: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
                let rect: rec.Vec3fVec2fF64Result = spherical_rectangle.patch_incident(data_value, ref_p, ref_n, u, rec.zero_vec3f(), true)
                let rect_pdf: f64 = rect.c
                if rect_pdf < 0.0 {
                    visit_sa_surface = true
                } else {
                    if !(rect_pdf > 0.0) {
                        return rec.zero_f64_f64_result()
                    }
                    let rect_face: i32 = shapes.shape_sample_emitter(shape, rect.b, pt_a, pn_a, uv_a, err_value)
                    codec.write_vec3f(pt_a, rect.a)
                    codec.write_vec3f(err_value, rec.zero_vec3f())
                    face = rect_face
                    shape_pdf = rect_pdf
                }
            } else {
                let cone: f64 = shapes.sphere_cone(shape, ref_p, u, pt_a, pn_a, uv_a, err_value)
                if cone > 0.0 {
                    face = 0
                    shape_pdf = cone
                } else {
                    visit_sa_surface = true
                }
            }
        } else {
            visit_sa_surface = true
        }
        if visit_sa_surface {
            let sample_face: i32 = shapes.shape_sample_emitter_pdf(shape, u, pt_a, pn_a, uv_a, err_value, pos_pdf)
            face = sample_face
            shape_pdf = 0.0
        }
        let sflags: usize = shape + layout.PBRT_SHAPE_REVERSE_ORIENT
        tidx = face
        flags = sflags
        direction_pdf = shape_pdf
    } else {
        if !(tot_area > 0.0) {
            return rec.zero_f64_f64_result()
        }
        var visit_sa_uniform: bool = false
        let tri: i32 = mem.load_i32(light + layout.PBRT_LIGHT_P1)
        let mp: usize = meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let mf8p_a: usize = mp + layout.PBRT_TRI_MESH_REVERSE_ORIENT
        var bary: rec.Vec3f = rec.zero_vec3f()
        var cond_pdf: f64 = 0.0
        if incident {
            let projected: rec.Vec3fF64Result = spherical_triangle.tri_spherical(mp, tri, ref_p, ref_n, u, rec.zero_vec3f(), true)
            let coords: rec.Vec3f = projected.a
            let conditional: f64 = projected.b
            if conditional > 0.0 {
                bary = coords
                cond_pdf = conditional
            } else {
                visit_sa_uniform = true
            }
        } else {
            visit_sa_uniform = true
        }
        if visit_sa_uniform {
            let flat: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(u)
            bary = flat
            cond_pdf = 0.0
        }
        shapes.tri_point_uv(mp, tri, bary, pt_a, pn_a, uv_a, err_value)
        tidx = tri
        flags = mf8p_a
        direction_pdf = cond_pdf
    }
    let mf8_a: i32 = mem.load_i32(flags)
    let ab_a: i32 = (mf8_a as u32 >> 1 as u32) as i32
    let inv_a: i32 = ts & 2
    let texs_a: usize = mem.load_usize(f12)
    let ha0_a: bool = ab_a as u32 > 0 as u32
    let ha1_a: bool = inv_a == 0
    let ha2_a: bool = texs_a != 0
    let do_alpha_a: bool = (ha0_a && ha1_a) && ha2_a
    let pl_a: rec.Vec3f = codec.read_vec3f(pt_a)
    let nl_a: rec.Vec3f = codec.read_vec3f(pn_a)
    if do_alpha_a {
        let atid_a: i32 = ab_a - 1
        let uva_v: rec.Vec2f = codec.read_vec2f(uv_a)
        let aval_a: f64 = materials.eval_texture_float_full(texs_a, atid_a, 1.0, pl_a, tidx, uva_v, nl_a)
        if !(aval_a >= 1.0) {
            if !(aval_a > 0.0) {
                return rec.zero_f64_f64_result()
            }
            let hu_a: f64 = light_hash_pt(pl_a)
            if hu_a > aval_a {
                return rec.zero_f64_f64_result()
            }
        }
    }
    if out_uv != 0 {
        let uv_out: rec.Vec2f = codec.read_vec2f(uv_a)
        codec.write_vec2f(out_uv, uv_out)
    }
    let density = mem.load_f64(pos_pdf)
    let r0: rec.F64F64Result = rec.F64F64Result { a: density, b: 0.0 }
    let r: rec.F64F64Result = vec.with_f64_f64_result_1(r0, direction_pdf)
    return r
}

// Path pairs the projected triangle with pbrt_path_area_pdf at continuation
// hits. BDPT uses the same incident proposal but the full infinite-light PDF
// and carries the sampled endpoint normal into its reverse path densities.
pub fn path_sample_li(light: usize, meshes: usize, ref_p: rec.Vec3f, ref_n: rec.Vec3f, u: rec.Vec2f, u_tri: f64, lams: rec.F64x4) -> rec.LightLiSample {
    let r: rec.LightLiSample = sample_li(light, meshes, ref_p, ref_n, u, u_tri, lams, 1, true, 0, 0)
    return r
}

pub fn light_sample_li(light: usize, meshes: usize, ref_p: rec.Vec3f, ref_n: rec.Vec3f, u: rec.Vec2f, u_tri: f64, lams: rec.F64x4, allow_inc: i32) -> rec.LightLiSample {
    let r: rec.LightLiSample = sample_li(light, meshes, ref_p, ref_n, u, u_tri, lams, allow_inc, false, 0, 0)
    return r
}

// VolPath needs the same incident distribution as Path (allow incomplete
// PDFs), but also the interaction at the sampled light, as in BDPT.
pub fn volpath_sample_li(light: usize, meshes: usize, ref_p: rec.Vec3f, ref_n: rec.Vec3f, u: rec.Vec2f, u_tri: f64, lams: rec.F64x4, out_n: usize, out_err: usize) -> rec.LightLiSample {
    codec.write_vec3f(out_err, rec.zero_vec3f())
    codec.write_vec3f(out_n, rec.zero_vec3f())
    let r: rec.LightLiSample = sample_li(light, meshes, ref_p, ref_n, u, u_tri, lams, 1, true, out_n, out_err)
    return r
}

pub fn bdpt_sample_li(light: usize, meshes: usize, ref_p: rec.Vec3f, ref_n: rec.Vec3f, u: rec.Vec2f, u_tri: f64, lams: rec.F64x4, out_n: usize, out_err: usize) -> rec.LightLiSample {
    codec.write_vec3f(out_err, rec.zero_vec3f())
    codec.write_vec3f(out_n, rec.zero_vec3f())
    let r: rec.LightLiSample = sample_li(light, meshes, ref_p, ref_n, u, u_tri, lams, 0, true, out_n, out_err)
    return r
}

fn sample_li(light: usize, meshes: usize, ref_p: rec.Vec3f, ref_n: rec.Vec3f, u: rec.Vec2f, u_tri: f64, lams: rec.F64x4, allow_inc: i32, incident: bool, out_n: usize, out_err: usize) -> rec.LightLiSample {
    let pt_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let pn_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let err_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let uv_a: usize = mem.stack(layout.VEC2F_SIZE, 8)
    let map_pdf: usize = mem.stack(8, 8)
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f4: usize = light + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let f5: usize = light + layout.PBRT_LIGHT_DIRECTION
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f11: usize = light + layout.PBRT_LIGHT_AUX
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f13: usize = light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let rgb: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    match kind {
        0 => {
            let pos_p: rec.Vec3f = codec.read_vec3f(f4)
            let dv_p: rec.Vec3f = linalg_shims.vec3_sub(pos_p, ref_p)
            let d2_p: f64 = linalg_shims.vec3_len_sq(dv_p)
            if d2_p <= 0.0 {
                return rec.zero_light_li_sample()
            }
            let wi_p: rec.Vec3f = linalg_shims.vec3_normalize(dv_p)
            let spec_p: rec.F64x4 = light_eval_illum4(light, rgb, lams)
            // CPU v4 rounds intensity before inverse-square attenuation.
            let intensity = vec.fmul_f64x4(splat4(scale), spec_p)
            let rp0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), vec.fdiv_f64x4(intensity, splat4(d2_p)))
            let rp1: rec.LightLiSample = vec.with_light_li_sample_1(rp0, wi_p)
            let rp2: rec.LightLiSample = vec.with_light_li_sample_2(rp1, 1.0)
            let rp3: rec.LightLiSample = vec.with_light_li_sample_3(rp2, pos_p)
            let rp4: rec.LightLiSample = vec.with_light_li_sample_4(rp3, 1)
            let rp5: rec.LightLiSample = vec.with_light_li_sample_5(rp4, 1)
            return rp5
        }
        1 => {
            let pos_s: rec.Vec3f = codec.read_vec3f(f4)
            let ax_s: rec.Vec3f = codec.read_vec3f(f5)
            let c_tot: f64 = mem.load_f64(f6)
            let c_fall: f64 = mem.load_f64(f7)
            let dv_s: rec.Vec3f = linalg_shims.vec3_sub(pos_s, ref_p)
            let d2_s: f64 = linalg_shims.vec3_len_sq(dv_s)
            if d2_s <= 0.0 {
                return rec.zero_light_li_sample()
            }
            let wi_s: rec.Vec3f = linalg_shims.vec3_normalize(dv_s)
            let nwi_s: rec.Vec3f = linalg_shims.vec3_neg(wi_s)
            let ct_s: f64 = linalg_shims.vec3_dot(nwi_s, ax_s)
            if ct_s < c_tot {
                return rec.zero_light_li_sample()
            }
            let in_core: bool = ct_s >= c_fall
            let num_f: f64 = ct_s - c_tot
            let den_f: f64 = c_fall - c_tot
            let df_ok: bool = den_f > 0.0
            let d0_f: f64 = if df_ok { num_f / den_f } else { 1.0 }
            let d2_f: f64 = d0_f * d0_f
            let fall: f64 = if in_core { 1.0 } else { d2_f * (3.0 - (2.0 * d0_f)) }
            let spec_s: rec.F64x4 = light_eval_illum4(light, rgb, lams)
            let intensity = vec.fmul_f64x4(splat4(fall * scale), spec_s)
            let rs0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), vec.fdiv_f64x4(intensity, splat4(d2_s)))
            let rs1: rec.LightLiSample = vec.with_light_li_sample_1(rs0, wi_s)
            let rs2: rec.LightLiSample = vec.with_light_li_sample_2(rs1, 1.0)
            let rs3: rec.LightLiSample = vec.with_light_li_sample_3(rs2, pos_s)
            let rs4: rec.LightLiSample = vec.with_light_li_sample_4(rs3, 1)
            let rs5: rec.LightLiSample = vec.with_light_li_sample_5(rs4, 1)
            return rs5
        }
        2 => {
            let wi_d: rec.Vec3f = codec.read_vec3f(f4)
            let rad_d: f64 = mem.load_f64(f6)
            let pl_d: rec.Vec3f = infinite_light_point(ref_p, wi_d, rad_d)
            let spec_d: rec.F64x4 = light_eval_illum4(light, rgb, lams)
            let vsd: rec.F64x4 = splat4(scale)
            let rd0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), vec.fmul_f64x4(spec_d, vsd))
            let rd1: rec.LightLiSample = vec.with_light_li_sample_1(rd0, wi_d)
            let rd2: rec.LightLiSample = vec.with_light_li_sample_2(rd1, 1.0)
            let rd3: rec.LightLiSample = vec.with_light_li_sample_3(rd2, pl_d)
            let rd4: rec.LightLiSample = vec.with_light_li_sample_4(rd3, 1)
            let rd5: rec.LightLiSample = vec.with_light_li_sample_5(rd4, 1)
            return rd5
        }
        3 => {
            let ts: i32 = mem.load_i32(f9)
            let ap: rec.F64F64Result = area_position(light, meshes, u, u_tri, pt_a, pn_a, err_a, uv_a, true, incident, ref_p, ref_n)
            let pos_pdf: f64 = ap.a
            let dir_pdf: f64 = ap.b
            if !(pos_pdf > 0.0) {
                return rec.zero_light_li_sample()
            }
            let pl_a: rec.Vec3f = codec.read_vec3f(pt_a)
            let nl_a: rec.Vec3f = codec.read_vec3f(pn_a)
            let dv_a: rec.Vec3f = linalg_shims.vec3_sub(pl_a, ref_p)
            let d2_a: f64 = linalg_shims.shading_dot(dv_a, dv_a)
            if d2_a <= 0.0 {
                return rec.zero_light_li_sample()
            }
            let wi_a: rec.Vec3f = linalg_shims.shading_normalize(dv_a)
            let nwi_a: rec.Vec3f = linalg_shims.vec3_neg(wi_a)
            let cos_l: f64 = linalg_shims.dot_normal(nwi_a, nl_a)
            let is_ts: bool = (ts & 1) != 0
            let abs_cl: f64 = ffi.fabs_f64(cos_l)
            if (if is_ts { abs_cl } else { cos_l }) <= 0.0 {
                return rec.zero_light_li_sample()
            }
            if out_n != 0 {
                let pe_a: rec.Vec3f = codec.read_vec3f(err_a)
                codec.write_vec3f(out_err, pe_a)
                codec.write_vec3f(out_n, nl_a)
            }
            let area_pdf: f64 = pos_pdf / (abs_cl / d2_a)
            let pdf_a: f64 = if dir_pdf > 0.0 { dir_pdf } else { area_pdf }
            if !(pdf_a > 0.0 && pdf_a < mem.f64_from_bits(0x7ff0000000000000)) {
                return rec.zero_light_li_sample()
            }
            let uv_val_a: rec.Vec2f = codec.read_vec2f(uv_a)
            let L_a: rec.F64x4 = area_eval_emission(light, uv_val_a, lams)
            let nz0: bool = L_a.x < 0.0 || L_a.x > 0.0
            let nz1: bool = L_a.y < 0.0 || L_a.y > 0.0
            let nz2: bool = L_a.z < 0.0 || L_a.z > 0.0
            let nz3: bool = L_a.w < 0.0 || L_a.w > 0.0
            let nz01: bool = nz0 || nz1
            if !(nz01 || (nz2 || nz3)) {
                return rec.zero_light_li_sample()
            }
            let ra0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), L_a)
            let ra1: rec.LightLiSample = vec.with_light_li_sample_1(ra0, wi_a)
            let ra2: rec.LightLiSample = vec.with_light_li_sample_2(ra1, pdf_a)
            let ra3: rec.LightLiSample = vec.with_light_li_sample_3(ra2, pl_a)
            let ra4: rec.LightLiSample = vec.with_light_li_sample_4(ra3, (ts as u32 >> 1 as u32) as i32 & 1)
            let ra5: rec.LightLiSample = vec.with_light_li_sample_5(ra4, 1)
            return ra5
        }
        4 => {
            if allow_inc != 0 {
                return rec.zero_light_li_sample()
            }
            let wi_u: rec.Vec3f = sampling.sample_uniform_sphere(u)
            let rad_u: f64 = mem.load_f64(f6)
            let pl_u: rec.Vec3f = infinite_light_point(ref_p, wi_u, rad_u)
            let spec_u: rec.F64x4 = light_eval_illum4(light, rgb, lams)
            let vsu: rec.F64x4 = splat4(scale)
            let ru0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), vec.fmul_f64x4(spec_u, vsu))
            let ru1: rec.LightLiSample = vec.with_light_li_sample_1(ru0, wi_u)
            let ru2: rec.LightLiSample = vec.with_light_li_sample_2(ru1, 0.07957747154594767)
            let ru3: rec.LightLiSample = vec.with_light_li_sample_3(ru2, pl_u)
            let ru4: rec.LightLiSample = vec.with_light_li_sample_4(ru3, 0)
            let ru5: rec.LightLiSample = vec.with_light_li_sample_5(ru4, 1)
            return ru5
        }
        5 => {
            let pc2_f: usize = mem.load_usize(f12)
            let pc2_c: usize = mem.load_usize(f13)
            let pc2: usize = if allow_inc != 0 { pc2_c } else { pc2_f }
            if pc2 == 0 {
                return rec.zero_light_li_sample()
            }
            let uv_i: rec.Vec2f = pc2d_sample(pc2, u, map_pdf)
            let mpdf: f64 = mem.load_f64(map_pdf)
            if mpdf <= 0.0 {
                return rec.zero_light_li_sample()
            }
            let wl_i: rec.Vec3f = env_map.equal_area_square_to_sphere(uv_i)
            let wi_i: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_MATRIX, wl_i)
            let pdf_i: f64 = mpdf / 12.566370614359172
            let L_i: rec.F64x4 = image_infinite_le_uv(light, pc2, uv_i, lams)
            let rad_i: f64 = mem.load_f64(f6)
            let pl_i: rec.Vec3f = infinite_light_point(ref_p, wi_i, rad_i)
            let ri0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), L_i)
            let ri1: rec.LightLiSample = vec.with_light_li_sample_1(ri0, wi_i)
            let ri2: rec.LightLiSample = vec.with_light_li_sample_2(ri1, pdf_i)
            let ri3: rec.LightLiSample = vec.with_light_li_sample_3(ri2, pl_i)
            let ri4: rec.LightLiSample = vec.with_light_li_sample_4(ri3, 0)
            let ri5: rec.LightLiSample = vec.with_light_li_sample_5(ri4, 1)
            return ri5
        }
        6 => {
            let pos_pr: rec.Vec3f = codec.read_vec3f(f4)
            let dv_pr: rec.Vec3f = linalg_shims.vec3_sub(pos_pr, ref_p)
            let d2_pr: f64 = linalg_shims.vec3_len_sq(dv_pr)
            if d2_pr <= 0.0 {
                return rec.zero_light_li_sample()
            }
            let wi_pr: rec.Vec3f = linalg_shims.vec3_normalize(dv_pr)
            let nwi_pr: rec.Vec3f = linalg_shims.vec3_neg(wi_pr)
            let wl_pr0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, nwi_pr)
            let wl_pr: rec.Vec3f = linalg_shims.vec3_normalize(wl_pr0)
            let wlz: f64 = wl_pr.z
            if wlz <= 0.001 {
                return rec.zero_light_li_sample()
            }
            let thf: f64 = mem.load_f64(f6)
            let asp: f64 = mem.load_f64(f7)
            let wlx: f64 = wl_pr.x
            let wly: f64 = wl_pr.y
            let den_p: f64 = wlz * thf
            let dp_bad: bool = !(den_p > 0.0)
            if dp_bad || !(asp > 0.0) {
                return rec.zero_light_li_sample()
            }
            let sx: f64 = wlx / den_p
            let sy: f64 = wly / den_p
            let ag1: bool = asp > 1.0
            let iasp: f64 = 1.0 / asp
            let bx: f64 = if ag1 { asp } else { 1.0 }
            let by: f64 = if ag1 { 1.0 } else { iasp }
            let asx: f64 = ffi.fabs_f64(sx)
            let asy: f64 = ffi.fabs_f64(sy)
            let ox: bool = asx > bx
            if ox || (asy > by) {
                return rec.zero_light_li_sample()
            }
            let u_pr0: f64 = sx / bx
            let v_pr0: f64 = sy / by
            let u_pr1: f64 = u_pr0 + 1.0
            let v_pr1: f64 = 1.0 - v_pr0
            let u_pr: f64 = 0.5 * u_pr1
            let v_pr: f64 = 0.5 * v_pr1
            let uv_pr0: rec.Vec2f = rec.Vec2f { x: u_pr, y: 0.0 }
            let uv_pr: rec.Vec2f = vec.with_vec2f_1(uv_pr0, v_pr)
            let img_pr: usize = mem.load_usize(f11)
            if img_pr == 0 {
                return rec.zero_light_li_sample()
            }
            let intensity = image_le_uv(img_pr, 0, false, scale, uv_pr, lams)
            let L_pr = vec.fdiv_f64x4(intensity, splat4(d2_pr))
            let rpr0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), L_pr)
            let rpr1: rec.LightLiSample = vec.with_light_li_sample_1(rpr0, wi_pr)
            let rpr2: rec.LightLiSample = vec.with_light_li_sample_2(rpr1, 1.0)
            let rpr3: rec.LightLiSample = vec.with_light_li_sample_3(rpr2, pos_pr)
            let rpr4: rec.LightLiSample = vec.with_light_li_sample_4(rpr3, 1)
            let rpr5: rec.LightLiSample = vec.with_light_li_sample_5(rpr4, 1)
            return rpr5
        }
        7 => {
            let pos_gn: rec.Vec3f = codec.read_vec3f(f4)
            let dv_gn: rec.Vec3f = linalg_shims.vec3_sub(pos_gn, ref_p)
            let d2_gn: f64 = linalg_shims.vec3_len_sq(dv_gn)
            if d2_gn <= 0.0 {
                return rec.zero_light_li_sample()
            }
            var visit_sgn_const: bool = false
            let wi_gn: rec.Vec3f = linalg_shims.vec3_normalize(dv_gn)
            let img_gn: usize = mem.load_usize(f11)
            var gmult: f64 = 0.0
            if img_gn != 0 {
                let nwi_gn: rec.Vec3f = linalg_shims.vec3_neg(wi_gn)
                let wl_gn0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, nwi_gn)
                let wl_gn1: rec.Vec3f = linalg_shims.vec3_normalize(wl_gn0)
                let wl_gn: rec.Vec3f = linalg_shims.vec3_make(wl_gn1.x, wl_gn1.z, wl_gn1.y)
                let uv_gn: rec.Vec2f = equal_area_sphere_to_square(wl_gn)
                let wg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_WIDTH)
                let hg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_HEIGHT)
                let wgb: bool = wg <= 0
                if wgb || (hg <= 0) {
                    visit_sgn_const = true
                } else {
                    let xg0: f64 = uv_gn.x * wg as f64
                    let yg0: f64 = uv_gn.y * hg as f64
                    let xgf: f64 = ffi.floor_f64(xg0)
                    let ygf: f64 = ffi.floor_f64(yg0)
                    let wgm1: i32 = wg - 1
                    let hgm1: i32 = hg - 1
                    let ixg: i32 = safe_fptosi_clamped(xgf, wgm1)
                    let iyg: i32 = safe_fptosi_clamped(ygf, hgm1)
                    let cg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_CHANNELS)
                    let gv0: f64 = image_io.image_get_channel(img_gn, ixg, iyg, 0, 3)
                    if cg >= 3 {
                        let gv1: f64 = image_io.image_get_channel(img_gn, ixg, iyg, 1, 3)
                        let gv2: f64 = image_io.image_get_channel(img_gn, ixg, iyg, 2, 3)
                        let gv_avg: f64 = ((gv0 + gv1) + gv2) * 0.3333333333333333
                        let gv_r: f64 = ffi.maxnum_f64(gv_avg, 0.0)
                        gmult = gv_r
                    } else {
                        let gv_g: f64 = ffi.maxnum_f64(gv0, 0.0)
                        gmult = gv_g
                    }
                }
            } else {
                visit_sgn_const = true
            }
            if visit_sgn_const {
                gmult = 1.0
            }
            let spec_gn: rec.F64x4 = light_eval_illum4(light, rgb, lams)
            let base = vec.fmul_f64x4(splat4(scale), spec_gn)
            let intensity = vec.fmul_f64x4(base, splat4(gmult))
            let rgn0: rec.LightLiSample = vec.with_light_li_sample_0(rec.zero_light_li_sample(), vec.fdiv_f64x4(intensity, splat4(d2_gn)))
            let rgn1: rec.LightLiSample = vec.with_light_li_sample_1(rgn0, wi_gn)
            let rgn2: rec.LightLiSample = vec.with_light_li_sample_2(rgn1, 1.0)
            let rgn3: rec.LightLiSample = vec.with_light_li_sample_3(rgn2, pos_gn)
            let rgn4: rec.LightLiSample = vec.with_light_li_sample_4(rgn3, 1)
            let rgn5: rec.LightLiSample = vec.with_light_li_sample_5(rgn4, 1)
            return rgn5
        }
        8 => {
            let ptl_sample: rec.LightLiSample = portal_sample(light, ref_p, u, lams, false)
            return ptl_sample
        }
        _ => {
            return rec.zero_light_li_sample()
        }
    }
}

// MIS only. A light subpath may have been emitted outside the origin's
// visible window. Keep the direct-light PDF and ray visibility clipped.
pub fn light_infinite_origin_pdf(light: usize, origin: rec.Vec3f, wi: rec.Vec3f) -> f64 {
    let kind: i32 = mem.load_i32(light)
    if kind == 8 {
        let q: rec.PortalSample = portal_get(light, origin, rec.zero_vec2f(), wi, false, false, true)
        return q.pdf
    }
    let r: f64 = light_pdf_li(light, origin, rec.zero_vec3f(), rec.zero_vec3f(), wi, 0, rec.zero_vec2f())
    return r
}

// Known hit, so the face comes from the SurfaceInteraction, not a new ray.
// A face is a light. Only the integrator multiplies by its light PMF.
pub fn path_area_pdf(light: usize, meshes: usize, face: i32, ref_p: rec.Vec3f, ref_n: rec.Vec3f, hit_p: rec.Vec3f, hit_n: rec.Vec3f, wi: rec.Vec3f, hit_uv: rec.Vec2f) -> f64 {
    let mid: i32 = mem.load_i32(light + layout.PBRT_LIGHT_MESH_ID)
    let shape: usize = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let no_shape: bool = shape == 0
    let has_index: bool = mid >= 0
    if (has_index && (meshes != 0)) && no_shape {
        let mesh: usize = meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let selected: i32 = mem.load_i32(light + layout.PBRT_LIGHT_P1)
        if face != selected {
            return 0.0
        }
        let result: rec.Vec3fF64Result = spherical_triangle.tri_spherical(mesh, face, ref_p, ref_n, rec.zero_vec2f(), wi, false)
        let conditional: f64 = result.b
        if conditional > 0.0 {
            return conditional
        }
    } else {
        if !no_shape {
            let kind: i32 = mem.load_i32(shape)
            if kind == 3 {
                let data_value: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
                let rect: rec.Vec3fVec2fF64Result = spherical_rectangle.patch_incident(data_value, ref_p, ref_n, rec.zero_vec2f(), hit_p, false)
                let rect_pdf: f64 = rect.c
                if !(rect_pdf < 0.0) {
                    return rect_pdf
                }
            }
        }
    }
    let fallback: f64 = light_pdf_li(light, ref_p, hit_p, hit_n, wi, 1, hit_uv)
    return fallback
}

pub fn light_pdf_li(light: usize, ref_p: rec.Vec3f, hit_p: rec.Vec3f, hit_n: rec.Vec3f, wi: rec.Vec3f, allow_inc: i32, hit_uv: rec.Vec2f) -> f64 {
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f13: usize = light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    match kind {
        3 => {
            let shape: usize = mem.load_usize(f13)
            if shape != 0 {
                let cone: f64 = shapes.sphere_cone(shape, ref_p, rec.zero_vec2f(), 0, 0, 0, 0)
                if cone > 0.0 {
                    return cone
                }
            }
            let inv_area = area_pdf(light, hit_uv)
            let dv: rec.Vec3f = linalg_shims.vec3_sub(hit_p, ref_p)
            let d2: f64 = linalg_shims.vec3_len_sq(dv)
            let ac = linalg_shims.abs_dot_normal(wi, hit_n)
            // BilinearPatch::PDF multiplies by the inverse Jacobian.
            let patch = shape != 0 && mem.load_i32(shape) == 3
            let pdf = if patch { inv_area * (d2 / ac) } else { inv_area / (ac / d2) }
            return if pdf > 0.0 && pdf < mem.f64_from_bits(0x7ff0000000000000) { pdf } else { 0.0 as f64 }
        }
        4 => {
            return if allow_inc != 0 { 0.0 } else { 0.07957747154594767 }
        }
        5 => {
            let pc2_f: usize = mem.load_usize(f12)
            let pc2_c: usize = mem.load_usize(f13)
            let pc2: usize = if allow_inc != 0 { pc2_c } else { pc2_f }
            if pc2 == 0 {
                return 0.0
            }
            let wl0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, wi)
            let wl: rec.Vec3f = linalg_shims.vec3_normalize(wl0)
            let uv: rec.Vec2f = equal_area_sphere_to_square(wl)
            let mp: f64 = pc2d_pdf(pc2, uv)
            return mp / 12.566370614359172
        }
        8 => {
            let ptl_sample: rec.PortalSample = portal_get(light, ref_p, rec.zero_vec2f(), wi, false, false, false)
            return ptl_sample.pdf
        }
        _ => {
            return 0.0
        }
    }
}

fn lb_axis(v: rec.Vec3f, ax: i32) -> f64 {
    let i0: bool = ax == 0
    let r: f64 = if i0 { v.x } else { if ax == 1 { v.y } else { v.z } }
    return r
}

fn lb_load_v3(arr: usize, vi: i32) -> rec.Vec3f {
    let o0: i64 = vi as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let x: f64 = mem.load_f64(arr + o0 as usize * 8)
    let y: f64 = mem.load_f64(arr + o1 as usize * 8)
    let z: f64 = mem.load_f64(arr + o2 as usize * 8)
    let r: rec.Vec3f = linalg_shims.vec3_make(x, y, z)
    return r
}

fn lb_norm_or_z(v: rec.Vec3f) -> rec.Vec3f {
    if linalg_shims.vec3_len_sq(v) > 0.0 { return linalg_shims.vec3_normalize(v) }
    return linalg_shims.vec3_make(0.0, 0.0, 1.0)
}

// LightBase::LookupSpectrum forms a DenselySampledSpectrum before Bounds().
// Evaluate the same integers as emission, not max(R,G,B) or the product of
// independent polynomial and illuminant maxima. Only used at sampler build.
fn lb_emission_peak(light: usize) -> f64 {
    let mode: i32 = mem.load_i32(light + layout.PBRT_LIGHT_SPECTRUM_KIND)
    let slot: usize = light + layout.PBRT_LIGHT_SPECTRUM_TABLE
    if mode == 2 {
        let table: usize = mem.load_usize(slot)
        let peak: f64 = mem.load_f64(table + layout.PBRT_EMISSION_PEAK)
        return peak
    }
    let space: usize = spectrum.rgb_source_space(slot)
    var poly: rec.F64x4 = rec.zero_f64x4()
    if mode == 1 {
        let cached: rec.F64x4 = codec.read_f64x4(light + layout.PBRT_LIGHT_POLYNOMIAL)
        poly = cached
    } else {
        let color: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
        let fresh: rec.F64x4 = spectrum.rgb_unbounded_bake_in_space(space, color)
        poly = fresh
    }
    var nm: rec.F64x4 = rec.F64x4 { x: 360.0, y: 361.0, z: 362.0, w: 363.0 }
    var max: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var larger: rec.F64x4 = rec.zero_f64x4()
    loop {
        let bins: rec.F64x4 = ffi.minnum_v4f64(nm, rec.F64x4 { x: 830.0, y: 830.0, z: 830.0, w: 830.0 })
        let s: rec.F64x4 = spectrum.rgb_poly4_illum_eval_in_space(space, poly, bins)
        larger = ffi.maxnum_v4f64(max, s)
        let next: rec.F64x4 = vec.fadd_f64x4(nm, rec.F64x4 { x: 4.0, y: 4.0, z: 4.0, w: 4.0 })
        if !(next.x <= 830.0) {
            break
        }
        nm = next
        max = larger
    }
    let result: f64 = ffi.vector_reduce_fmax_v4f64(larger)
    return result
}

// Exact pbrt-v4 DirectionCone::Union
fn lb_dir_cone_union(a: rec.DirectionCone, b: rec.DirectionCone) -> rec.DirectionCone {
    let ca: f64 = a.cos_theta
    let cb: f64 = b.cos_theta
    if ca == mem.f64_from_bits(0x7ff0000000000000) {
        return b
    }
    if cb == mem.f64_from_bits(0x7ff0000000000000) {
        return a
    }
    let wa: rec.Vec3f = a.axis
    let wb: rec.Vec3f = b.axis
    let ta: f64 = float_bits.safe_acosf(ca)
    let tb: f64 = float_bits.safe_acosf(cb)
    let td: f64 = linalg_shims.angle_between_unit_vectors_rad(wa, wb)
    let mb: f64 = ffi.minnum_f64(td + tb, 3.141592653589793)
    if mb <= ta {
        return a
    }
    let ma: f64 = ffi.minnum_f64(td + ta, 3.141592653589793)
    if ma <= tb {
        return b
    }
    let to: f64 = ((ta + td) + tb) * 0.5
    if !(to >= 3.141592653589793) {
        let wr: rec.Vec3f = linalg_shims.vec3_cross(wa, wb)
        let wrl2: f64 = linalg_shims.vec3_len_sq(wr)
        if wrl2 > 0.0 {
            let tr: f64 = to - ta
            let wrl: f64 = ffi.sqrt_f64(wrl2)
            let u: rec.Vec3f = linalg_shims.vec3_scale(wr, 1.0 / wrl)
            let vp: rec.Vec3f = linalg_shims.vec3_cross(u, wa)
            let tr_sc_pair: rec.F64F64Result = scattering.sincos(tr)
            let w0: rec.Vec3f = linalg_shims.vec3_scale(wa, tr_sc_pair.b)
            let w1: rec.Vec3f = linalg_shims.vec3_scale(vp, tr_sc_pair.a)
            let w_raw: rec.Vec3f = linalg_shims.vec3_add(w0, w1)
            let w_fin: rec.Vec3f = lb_norm_or_z(w_raw)
            let co0: f64 = ffi.lml_cos(to)
            let co: f64 = float_bits.clampf(co0, -1.0, 1.0)
            let r0: rec.DirectionCone = rec.DirectionCone { axis: w_fin, cos_theta: 0.0 }
            let r1: rec.DirectionCone = vec.with_direction_cone_1(r0, co)
            return r1
        }
    }
    let z1: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let s0: rec.DirectionCone = rec.DirectionCone { axis: z1, cos_theta: 0.0 }
    let s1: rec.DirectionCone = vec.with_direction_cone_1(s0, -1.0)
    return s1
}

pub fn lb_empty() -> rec.LightBounds {
    let be: rec.Bounds3f = linalg_shims.bounds3_empty()
    let z1: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let r0: rec.LightBounds = vec.with_light_bounds_0(rec.zero_light_bounds(), be)
    let r1: rec.LightBounds = vec.with_light_bounds_1(r0, z1)
    let r2: rec.LightBounds = vec.with_light_bounds_2(r1, 0.0)
    let r3: rec.LightBounds = vec.with_light_bounds_3(r2, 1.0)
    let r4: rec.LightBounds = vec.with_light_bounds_4(r3, 0.0)
    let r5: rec.LightBounds = vec.with_light_bounds_5(r4, 0)
    return r5
}

fn lb_union(a: rec.LightBounds, b: rec.LightBounds) -> rec.LightBounds {
    let pa: f64 = a.flux
    let pb: f64 = b.flux
    if !(pa > 0.0) {
        return b
    }
    if !(pb > 0.0) {
        return a
    }
    let ca0: rec.DirectionCone = rec.DirectionCone { axis: a.direction, cos_theta: 0.0 }
    let ca: rec.DirectionCone = vec.with_direction_cone_1(ca0, a.cos_theta_o)
    let cb0: rec.DirectionCone = rec.DirectionCone { axis: b.direction, cos_theta: 0.0 }
    let cb: rec.DirectionCone = vec.with_direction_cone_1(cb0, b.cos_theta_o)
    let cone: rec.DirectionCone = lb_dir_cone_union(ca, cb)
    let bu: rec.Bounds3f = linalg_shims.bounds3_union_box(a.bounds, b.bounds)
    let phi: f64 = pa + pb
    let ce: f64 = ffi.minnum_f64(a.cos_theta_e, b.cos_theta_e)
    let ts: i32 = a.two_sided | b.two_sided
    let r0: rec.LightBounds = vec.with_light_bounds_0(rec.zero_light_bounds(), bu)
    let r1: rec.LightBounds = vec.with_light_bounds_1(r0, cone.axis)
    let r2: rec.LightBounds = vec.with_light_bounds_2(r1, phi)
    let r3: rec.LightBounds = vec.with_light_bounds_3(r2, cone.cos_theta)
    let r4: rec.LightBounds = vec.with_light_bounds_4(r3, ce)
    let r5: rec.LightBounds = vec.with_light_bounds_5(r4, ts)
    return r5
}

fn lb_centroid(b: rec.Bounds3f) -> rec.Vec3f {
    let s: rec.Vec3f = linalg_shims.vec3_add(b.lo, b.hi)
    let c: rec.Vec3f = linalg_shims.vec3_scale(s, 0.5)
    return c
}

// Exact upstream pbrt-v4 BVHLightSampler::EvaluateCost
fn lb_eval_cost(b: rec.LightBounds, pbounds: rec.Bounds3f, dim: i32) -> f64 {
    let phi: f64 = b.flux
    if !(phi > 0.0) {
        return 0.0
    }
    let co: f64 = b.cos_theta_o
    let to: f64 = float_bits.safe_acosf(co)
    let te: f64 = float_bits.safe_acosf(b.cos_theta_e)
    let tw: f64 = ffi.minnum_f64(to + te, 3.141592653589793)
    let so: f64 = ffi.lml_safe_sqrt_f64(1.0 - (co * co))
    let m0: f64 = 6.283185307179586 * (1.0 - co)
    let tw2: f64 = 2.0 * tw
    let c_ang: f64 = ffi.lml_cos(to - tw2)
    let t1b: f64 = (tw2 * so) - c_ang
    let mw: f64 = m0 + (1.5707963267948966 * ((t1b - ((2.0 * to) * so)) + co))
    let diag: rec.Vec3f = linalg_shims.vec3_sub(pbounds.hi, pbounds.lo)
    let md0: f64 = env_map.fmax_z(diag.x, diag.y)
    let md: f64 = env_map.fmax_z(md0, diag.z)
    let dd: f64 = lb_axis(diag, dim)
    let dd_pos: bool = dd > 0.0
    let kr: f64 = if dd_pos { md / dd } else { 1.0 }
    let sa: f64 = linalg_shims.bounds3_surface_area(b.bounds)
    return ((phi * mw) * kr) * sa
}

// BVH traversal uses CompactLightBounds, not the original LightBounds used
// during SAH construction and by Exhaustive. Decode once when caching siblings.
fn lb_compact_coord(x: f64, lo: f64, hi: f64, upper: bool) -> f64 {
    if lo == hi {
        return lo
    }
    let width: f64 = hi - lo
    let clamp: f64 = float_bits.clampf((x - lo) / width, 0.0, 1.0)
    let scaled: f64 = clamp * 65535.0
    let down: f64 = ffi.floor_f64(scaled)
    let up: f64 = ffi.ceil_f64(scaled)
    let q = if upper { up } else { down }
    let t = linalg_shims.decode_light_coordinate(q, 65535.0, false)
    let a: f64 = (1.0 - t) * lo
    return a + (t * hi)
}

fn lb_compact_cos(cos: f64) -> f64 {
    let v: f64 = float_bits.clampf(cos, -1.0, 1.0)
    let q: f64 = ffi.floor_f64(((v + 1.0) * 0.5) * 32767.0)
    return linalg_shims.decode_light_coordinate(q, 32767.0, true)
}

pub fn lb_compact(lb: rec.LightBounds, all_value: rec.Bounds3f) -> rec.LightBounds {
    let lo0: f64 = all_value.lo.x
    let hi0: f64 = all_value.hi.x
    let lo1: f64 = all_value.lo.y
    let hi1: f64 = all_value.hi.y
    let lo2: f64 = all_value.lo.z
    let hi2: f64 = all_value.hi.z
    let q0: f64 = lb_compact_coord(lb.bounds.lo.x, lo0, hi0, false)
    let b0: rec.LightBounds = vec.with_light_bounds_0_0_0(lb, q0)
    let q1: f64 = lb_compact_coord(lb.bounds.lo.y, lo1, hi1, false)
    let b1: rec.LightBounds = vec.with_light_bounds_0_0_1(b0, q1)
    let q2: f64 = lb_compact_coord(lb.bounds.lo.z, lo2, hi2, false)
    let b2: rec.LightBounds = vec.with_light_bounds_0_0_2(b1, q2)
    let q3: f64 = lb_compact_coord(lb.bounds.hi.x, lo0, hi0, true)
    let b3: rec.LightBounds = vec.with_light_bounds_0_1_0(b2, q3)
    let q4: f64 = lb_compact_coord(lb.bounds.hi.y, lo1, hi1, true)
    let b4: rec.LightBounds = vec.with_light_bounds_0_1_1(b3, q4)
    let q5: f64 = lb_compact_coord(lb.bounds.hi.z, lo2, hi2, true)
    let b5: rec.LightBounds = vec.with_light_bounds_0_1_2(b4, q5)
    let unit: rec.Vec3f = lb_norm_or_z(lb.direction)
    let oct: i32 = linalg_shims.octahedral_encode(unit)
    let w: rec.Vec3f = linalg_shims.octahedral_decode(oct)
    let qo: f64 = lb_compact_cos(lb.cos_theta_o)
    let qe: f64 = lb_compact_cos(lb.cos_theta_e)
    let wbound: rec.LightBounds = vec.with_light_bounds_1(b5, w)
    let obound: rec.LightBounds = vec.with_light_bounds_3(wbound, qo)
    let out: rec.LightBounds = vec.with_light_bounds_4(obound, qe)
    return out
}

// Cache two decoded bounds (or the original bounds for Exhaustive).
pub fn lb_fill_sibling_pair(pair: usize, lb0: rec.LightBounds, lb1: rec.LightBounds, c0: i32, c1: i32) {
    let p0_raw: f64 = lb0.flux
    let ok0: bool = p0_raw > 0.0
    let b0: rec.Bounds3f = lb0.bounds
    let mn0: rec.Vec3f = b0.lo
    let mx0: rec.Vec3f = b0.hi
    let sum0: rec.Vec3f = linalg_shims.vec3_add(mn0, mx0)
    let ctr0_r: rec.Vec3f = linalg_shims.vec3_scale(sum0, 0.5)
    let dif0: rec.Vec3f = linalg_shims.vec3_sub(mx0, mn0)
    let diag0: f64 = linalg_shims.vec3_len(dif0)
    let rad0_r: f64 = diag0 * 0.5
    let arm0: rec.Vec3f = linalg_shims.vec3_sub(mx0, ctr0_r)
    let sphere0: f64 = bounding_radius(arm0)
    let r2_0p: f64 = sphere0 * sphere0
    let co0_r: f64 = float_bits.clampf(lb0.cos_theta_o, -1.0, 1.0)
    let so0_r: f64 = ffi.lml_safe_sqrt_f64(1.0 - (co0_r * co0_r))
    let ce0_r: f64 = float_bits.clampf(lb0.cos_theta_e, -1.0, 1.0)
    let ts0_r: f64 = if lb0.two_sided != 0 { 1.0 } else { 0.0 }
    let z3: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 0.0)
    let uz: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let ctr0: rec.Vec3f = if ok0 { ctr0_r } else { z3 }
    let r2_0: f64 = if ok0 { r2_0p } else { 0.0 }
    let rad0: f64 = if ok0 { rad0_r } else { 0.0 }
    let w0: rec.Vec3f = if ok0 { lb0.direction } else { uz }
    let co0: f64 = if ok0 { co0_r } else { 1.0 }
    let so0: f64 = if ok0 { so0_r } else { 0.0 }
    let ce0: f64 = if ok0 { ce0_r } else { 0.0 }
    let phi0: f64 = if ok0 { p0_raw } else { 0.0 }
    let ts0: f64 = if ok0 { ts0_r } else { 0.0 }
    let p1_raw: f64 = lb1.flux
    let ok1: bool = p1_raw > 0.0
    let b1: rec.Bounds3f = lb1.bounds
    let mn1: rec.Vec3f = b1.lo
    let mx1: rec.Vec3f = b1.hi
    let sum1: rec.Vec3f = linalg_shims.vec3_add(mn1, mx1)
    let ctr1_r: rec.Vec3f = linalg_shims.vec3_scale(sum1, 0.5)
    let dif1: rec.Vec3f = linalg_shims.vec3_sub(mx1, mn1)
    let diag1: f64 = linalg_shims.vec3_len(dif1)
    let rad1_r: f64 = diag1 * 0.5
    let arm1: rec.Vec3f = linalg_shims.vec3_sub(mx1, ctr1_r)
    let sphere1: f64 = bounding_radius(arm1)
    let r2_1p: f64 = sphere1 * sphere1
    let co1_r: f64 = float_bits.clampf(lb1.cos_theta_o, -1.0, 1.0)
    let so1_r: f64 = ffi.lml_safe_sqrt_f64(1.0 - (co1_r * co1_r))
    let ce1_r: f64 = float_bits.clampf(lb1.cos_theta_e, -1.0, 1.0)
    let ts1_r: f64 = if lb1.two_sided != 0 { 1.0 } else { 0.0 }
    let ctr1: rec.Vec3f = if ok1 { ctr1_r } else { z3 }
    let r2_1: f64 = if ok1 { r2_1p } else { 0.0 }
    let rad1: f64 = if ok1 { rad1_r } else { 0.0 }
    let w1: rec.Vec3f = if ok1 { lb1.direction } else { uz }
    let co1: f64 = if ok1 { co1_r } else { 1.0 }
    let so1: f64 = if ok1 { so1_r } else { 0.0 }
    let ce1: f64 = if ok1 { ce1_r } else { 0.0 }
    let phi1: f64 = if ok1 { p1_raw } else { 0.0 }
    let ts1: f64 = if ok1 { ts1_r } else { 0.0 }
    let vcx0: rec.F64x2 = rec.F64x2 { x: ctr0.x, y: 0.0 }
    let vcx: rec.F64x2 = vec.with_f64x2_1(vcx0, ctr1.x)
    let vcy0: rec.F64x2 = rec.F64x2 { x: ctr0.y, y: 0.0 }
    let vcy: rec.F64x2 = vec.with_f64x2_1(vcy0, ctr1.y)
    let vcz0: rec.F64x2 = rec.F64x2 { x: ctr0.z, y: 0.0 }
    let vcz: rec.F64x2 = vec.with_f64x2_1(vcz0, ctr1.z)
    let vr20: rec.F64x2 = rec.F64x2 { x: r2_0, y: 0.0 }
    let vr2: rec.F64x2 = vec.with_f64x2_1(vr20, r2_1)
    let vrd0: rec.F64x2 = rec.F64x2 { x: rad0, y: 0.0 }
    let vrd: rec.F64x2 = vec.with_f64x2_1(vrd0, rad1)
    let vwx0: rec.F64x2 = rec.F64x2 { x: w0.x, y: 0.0 }
    let vwx: rec.F64x2 = vec.with_f64x2_1(vwx0, w1.x)
    let vwy0: rec.F64x2 = rec.F64x2 { x: w0.y, y: 0.0 }
    let vwy: rec.F64x2 = vec.with_f64x2_1(vwy0, w1.y)
    let vwz0: rec.F64x2 = rec.F64x2 { x: w0.z, y: 0.0 }
    let vwz: rec.F64x2 = vec.with_f64x2_1(vwz0, w1.z)
    let vco0: rec.F64x2 = rec.F64x2 { x: co0, y: 0.0 }
    let vco: rec.F64x2 = vec.with_f64x2_1(vco0, co1)
    let vso0: rec.F64x2 = rec.F64x2 { x: so0, y: 0.0 }
    let vso: rec.F64x2 = vec.with_f64x2_1(vso0, so1)
    let vce0: rec.F64x2 = rec.F64x2 { x: ce0, y: 0.0 }
    let vce: rec.F64x2 = vec.with_f64x2_1(vce0, ce1)
    let vph0: rec.F64x2 = rec.F64x2 { x: phi0, y: 0.0 }
    let vph: rec.F64x2 = vec.with_f64x2_1(vph0, phi1)
    let vts0: rec.F64x2 = rec.F64x2 { x: ts0, y: 0.0 }
    let vts: rec.F64x2 = vec.with_f64x2_1(vts0, ts1)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CX, vcx)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CY, vcy)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CZ, vcz)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_RAD2, vr2)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_RADIUS, vrd)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WX, vwx)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WY, vwy)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WZ, vwz)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_COS_O, vco)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_SIN_O, vso)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_COS_E, vce)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_PHI, vph)
    codec.write_f64x2(pair + layout.LIGHT_SIBLING_PAIR_TWO_SIDED, vts)
    mem.store_i32(pair + layout.LIGHT_SIBLING_PAIR_C0_CHILD, c0)
    mem.store_i32(pair + layout.LIGHT_SIBLING_PAIR_C1_CHILD, c1)
    codec.write_i32_array4(pair + layout.LIGHT_SIBLING_PAIR_PAD, rec.zero_i32_array4())
}

// Compute exact upstream LightBounds for one PbrtLight.
// Exact v4 DiffuseAreaLight::Bounds(): average image channel value across (y, x, c=0..2).
fn area_image_avg_channel(img: usize) -> f64 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let w_bad: bool = w <= 0
    if w_bad || (h <= 0) {
        return 0.0
    }
    var y: i32 = 0
    var sum_y: f64 = 0.0
    while !(y >= h) {
        var x: i32 = 0
        var sum_x0: f64 = sum_y
        var sum_x: f64 = 0.0
        loop {
            let c0: f64 = image_io.image_get_channel(img, x, y, 0, 1)
            let s0: f64 = sum_x0 + c0
            let c1: f64 = image_io.image_get_channel(img, x, y, 1, 1)
            let s1: f64 = s0 + c1
            let c2: f64 = image_io.image_get_channel(img, x, y, 2, 1)
            sum_x = s1 + c2
            let x1: i32 = x + 1
            if !(x1 < w) {
                break
            }
            x = x1
            sum_x0 = sum_x
        }
        let y1: i32 = y + 1
        y = y1
        sum_y = sum_x
    }
    let denom_f: f64 = ((w as u32 as i64 * h as u32 as i64) * 3) as u64 as f64
    return sum_y / denom_f
}

// Returns: 0 = infinite/unbounded, 1 = finite with phi > 0 (written to *out_lb), 2 = finite with phi <= 0.
pub fn lbvh_compute_light_bounds(light: usize, meshes: usize, out_lb: usize, cache_img: usize, cache_avg: usize) -> i32 {
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f4: usize = light + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let f5: usize = light + layout.PBRT_LIGHT_DIRECTION
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f8: usize = light + layout.PBRT_LIGHT_MESH_ID
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f11: usize = light + layout.PBRT_LIGHT_AUX
    let f15: usize = light + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    var eb: rec.Bounds3f = rec.zero_bounds3f()
    var ew: rec.Vec3f = rec.zero_vec3f()
    var ephi: f64 = 0.0
    var eco: f64 = 0.0
    var ece: f64 = 0.0
    var ets: i32 = 0
    match kind {
        0 => {
            let pos_p: rec.Vec3f = codec.read_vec3f(f4)
            let peak_p: f64 = lb_emission_peak(light)
            let phi_p: f64 = (scale * 12.566370614359172) * peak_p
            let bp0: rec.Bounds3f = rec.Bounds3f { lo: pos_p, hi: rec.zero_vec3f() }
            let bp: rec.Bounds3f = vec.with_bounds3f_1(bp0, pos_p)
            let wp: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
            eb = bp
            ew = wp
            ephi = phi_p
            eco = -1.0
            ece = ffi.lml_cos(1.5707963267948966)
            ets = 0
        }
        1 => {
            let pos_s: rec.Vec3f = codec.read_vec3f(f4)
            let dir_s0: rec.Vec3f = codec.read_vec3f(f5)
            let ws: rec.Vec3f = lb_norm_or_z(dir_s0)
            let ctot_r: f64 = mem.load_f64(f6)
            let cfal_r: f64 = mem.load_f64(f7)
            let ctot: f64 = float_bits.clampf(ctot_r, -1.0, 1.0)
            let cfal: f64 = float_bits.clampf(cfal_r, -1.0, 1.0)
            let peak_s: f64 = lb_emission_peak(light)
            let phi_s: f64 = (scale * peak_s) * 12.566370614359172
            let t_tot: f64 = float_bits.safe_acosf(ctot)
            let t_fal: f64 = float_bits.safe_acosf(cfal)
            let dt_s: f64 = env_map.fmax_z(t_tot - t_fal, 0.0)
            let ce_s0: f64 = ffi.lml_cos(dt_s)
            let at_one: bool = ce_s0 == 1.0
            let ce_s: f64 = if at_one && (ctot < cfal || ctot > cfal) { 0.999 } else { ce_s0 }
            let bs0: rec.Bounds3f = rec.Bounds3f { lo: pos_s, hi: rec.zero_vec3f() }
            let bs: rec.Bounds3f = vec.with_bounds3f_1(bs0, pos_s)
            eb = bs
            ew = ws
            ephi = phi_s
            eco = cfal
            ece = ce_s
            ets = 0
        }
        2 => {
            return 0
        }
        4 => {
            return 0
        }
        5 => {
            return 0
        }
        8 => {
            return 0
        }
        3 => {
            let img_a: usize = mem.load_usize(f11)
            var peak_a: f64 = 0.0
            if img_a != 0 {
                let c_img_a: usize = mem.load_usize(cache_img)
                if img_a == c_img_a {
                    let avg_hit: f64 = mem.load_f64(cache_avg)
                    peak_a = avg_hit
                } else {
                    let avg_miss: f64 = area_image_avg_channel(img_a)
                    mem.store_usize(cache_img, img_a)
                    mem.store_f64(cache_avg, avg_miss)
                    peak_a = avg_miss
                }
            } else {
                let peak_c: f64 = lb_emission_peak(light)
                peak_a = peak_c
            }
            let sh: usize = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
            if sh != 0 {
                let sb: rec.Bounds3f = shapes.shape_bounds(sh)
                let sw: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
                let sa_sh: f64 = mem.load_f64(f6)
                let sp: f64 = peak_a * ((scale * sa_sh) * 3.141592653589793)
                let sts0: i32 = mem.load_i32(f9)
                let sts: i32 = sts0 & 1
                eb = sb
                ew = sw
                ephi = sp
                eco = -1.0
                ece = ffi.lml_cos(1.5707963267948966)
                ets = sts
            } else {
                let mid_a: i32 = mem.load_i32(f8)
                let mid_bad: bool = mid_a < 0
                if mid_bad || (meshes == 0) {
                    return 2
                }
                let mesh_a: usize = meshes + mid_a as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                let nt_a: i32 = mem.load_i32(mesh_a + layout.PBRT_TRI_MESH_N_TRIS)
                let P_a: usize = mem.load_usize(mesh_a + layout.PBRT_TRI_MESH_POSITIONS)
                let N_a: usize = mem.load_usize(mesh_a + layout.PBRT_TRI_MESH_NORMALS)
                let idx_a: usize = mem.load_usize(mesh_a + layout.PBRT_TRI_MESH_INDICES)
                let rev_a_raw: i32 = mem.load_i32(mesh_a + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
                let is_rev_a: bool = (rev_a_raw & 1) != 0
                let has_N_a: bool = N_a != 0
                let ti_a: i32 = mem.load_i32(f7)
                let nt_bad: bool = ti_a as u32 >= nt_a as u32
                let P_null: bool = P_a == 0
                let idx_null: bool = idx_a == 0
                if (nt_bad || P_null) || idx_null {
                    return 2
                }
                let ba: rec.Bounds3f = linalg_shims.bounds3_empty()
                let to0: i64 = ti_a as i64 * 3
                let to1: i64 = to0 + 1
                let to2: i64 = to0 + 2
                let i0: i32 = mem.load_i32(idx_a + to0 as usize * 4)
                let i1: i32 = mem.load_i32(idx_a + to1 as usize * 4)
                let i2: i32 = mem.load_i32(idx_a + to2 as usize * 4)
                let v0: rec.Vec3f = lb_load_v3(P_a, i0)
                let v1: rec.Vec3f = lb_load_v3(P_a, i1)
                let v2: rec.Vec3f = lb_load_v3(P_a, i2)
                let ba1: rec.Bounds3f = linalg_shims.bounds3_union_pt(ba, v0)
                let ba2: rec.Bounds3f = linalg_shims.bounds3_union_pt(ba1, v1)
                let ba3: rec.Bounds3f = linalg_shims.bounds3_union_pt(ba2, v2)
                let e1: rec.Vec3f = linalg_shims.vec3_sub(v1, v0)
                let e2: rec.Vec3f = linalg_shims.vec3_sub(v2, v0)
                let cr: rec.Vec3f = linalg_shims.vec3_cross(e1, e2)
                let cr_l2: f64 = linalg_shims.vec3_len_sq(cr)
                if !(cr_l2 > 0.0) {
                    return 2
                }
                let cr_len: f64 = ffi.sqrt_f64(cr_l2)
                let gn0: rec.Vec3f = linalg_shims.vec3_normalize(cr)
                let gn_neg: rec.Vec3f = linalg_shims.vec3_neg(gn0)
                let gn_base: rec.Vec3f = if is_rev_a { gn_neg } else { gn0 }
                var gn_f: rec.Vec3f = rec.zero_vec3f()
                if has_N_a {
                    let vn0: rec.Vec3f = lb_load_v3(N_a, i0)
                    let vn1: rec.Vec3f = lb_load_v3(N_a, i1)
                    let vn2: rec.Vec3f = lb_load_v3(N_a, i2)
                    let vns0: rec.Vec3f = linalg_shims.vec3_add(vn0, vn1)
                    let vns: rec.Vec3f = linalg_shims.vec3_add(vns0, vn2)
                    let vns_l2: f64 = linalg_shims.vec3_len_sq(vns)
                    let vns_ok: bool = vns_l2 > 0.0
                    let gn_ff: rec.Vec3f = linalg_shims.vec3_face_forward(gn_base, vns)
                    let gn_v: rec.Vec3f = if vns_ok { gn_ff } else { gn_base }
                    gn_f = gn_v
                } else {
                    gn_f = gn_base
                }
                let gn_cone: rec.Vec3f = linalg_shims.vec3_normalize(gn_f)
                let gn_axis: rec.Vec3f = linalg_shims.vec3_normalize(gn_cone)
                let phi_a: f64 = peak_a * ((scale * (0.5 * cr_len)) * 3.141592653589793)
                let ts_raw: i32 = mem.load_i32(f9)
                let ts_a: i32 = ts_raw & 1
                eb = ba3
                ew = gn_axis
                ephi = phi_a
                eco = 1.0
                ece = ffi.lml_cos(1.5707963267948966)
                ets = ts_a
            }
        }
        6 => {
            var visit_proj_fb: bool = false
            let pos_pr: rec.Vec3f = codec.read_vec3f(f4)
            let z1_pr: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
            let w_pr0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_MATRIX, z1_pr)
            let w_pr: rec.Vec3f = lb_norm_or_z(w_pr0)
            let thf: f64 = mem.load_f64(f6)
            let asp: f64 = mem.load_f64(f7)
            let asp_g1: bool = asp > 1.0
            let asp_cl: f64 = env_map.fmax_z(asp, 1e-6)
            let iasp: f64 = 1.0 / asp_cl
            let bx_pr: f64 = if asp_g1 { asp } else { 1.0 }
            let by_pr: f64 = if asp_g1 { 1.0 } else { iasp }
            let tx_pr: f64 = bx_pr * thf
            let ty_pr: f64 = by_pr * thf
            let tx2: f64 = tx_pr * tx_pr
            let tlen: f64 = ffi.sqrt_f64((tx2 + (ty_pr * ty_pr)) + 1.0)
            let ctw_pr: f64 = 1.0 / tlen
            let img_pr: usize = mem.load_usize(f11)
            var phi_pr: f64 = 0.0
            if img_pr != 0 {
                let pr_w: i32 = mem.load_i32(img_pr + layout.PBRT_IMAGE_WIDTH)
                let pr_h: i32 = mem.load_i32(img_pr + layout.PBRT_IMAGE_HEIGHT)
                let pr_wb: bool = pr_w <= 0
                if pr_wb || (pr_h <= 0) {
                    visit_proj_fb = true
                } else {
                    var py: i32 = 0
                    var psum_y: f64 = 0.0
                    while !(py >= pr_h) {
                        var px: i32 = 0
                        var psum_x0: f64 = psum_y
                        var psum_x: f64 = 0.0
                        loop {
                            let pr_r: f64 = image_io.image_get_channel(img_pr, px, py, 0, 0)
                            let pr_g: f64 = image_io.image_get_channel(img_pr, px, py, 1, 0)
                            let pr_b: f64 = image_io.image_get_channel(img_pr, px, py, 2, 0)
                            let gb: f64 = env_map.fmax_z(pr_g, pr_b)
                            let pr_max: f64 = env_map.fmax_z(pr_r, gb)
                            psum_x = psum_x0 + pr_max
                            let px1: i32 = px + 1
                            if !(px1 < pr_w) {
                                break
                            }
                            px = px1
                            psum_x0 = psum_x
                        }
                        let py1: i32 = py + 1
                        py = py1
                        psum_y = psum_x
                    }
                    let phi_pr_i: f64 = (scale * psum_y) / (pr_w as i64 * pr_h as i64) as f64
                    phi_pr = phi_pr_i
                }
            } else {
                visit_proj_fb = true
            }
            if visit_proj_fb {
                let phi_pr_f: f64 = mem.load_f64(f15)
                phi_pr = phi_pr_f
            }
            let bpr0: rec.Bounds3f = rec.Bounds3f { lo: pos_pr, hi: rec.zero_vec3f() }
            let bpr: rec.Bounds3f = vec.with_bounds3f_1(bpr0, pos_pr)
            eb = bpr
            ew = w_pr
            ephi = phi_pr
            eco = 1.0
            ece = ctw_pr
            ets = 0
        }
        7 => {
            var visit_gonio_fb: bool = false
            let peak_gn: f64 = lb_emission_peak(light)
            let gn_phi: f64 = (scale * peak_gn) * 12.566370614359172
            let pos_gn: rec.Vec3f = codec.read_vec3f(f4)
            let img_gn: usize = mem.load_usize(f11)
            var phi_gn: f64 = 0.0
            if img_gn != 0 {
                let gn_w: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_WIDTH)
                let gn_h: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_HEIGHT)
                let gn_wb: bool = gn_w <= 0
                if gn_wb || (gn_h <= 0) {
                    visit_gonio_fb = true
                } else {
                    var gy: i32 = 0
                    var gsum_y: f64 = 0.0
                    while !(gy >= gn_h) {
                        var gx: i32 = 0
                        var gsum_x0: f64 = gsum_y
                        var gsum_x: f64 = 0.0
                        loop {
                            let gv: f64 = image_io.image_get_channel(img_gn, gx, gy, 0, 0)
                            gsum_x = gsum_x0 + gv
                            let gx1: i32 = gx + 1
                            if !(gx1 < gn_w) {
                                break
                            }
                            gx = gx1
                            gsum_x0 = gsum_x
                        }
                        let gy1: i32 = gy + 1
                        gy = gy1
                        gsum_y = gsum_x
                    }
                    let phi_gn_i: f64 = (gn_phi * gsum_y) / (gn_w as i64 * gn_h as i64) as f64
                    phi_gn = phi_gn_i
                }
            } else {
                visit_gonio_fb = true
            }
            if visit_gonio_fb {
                phi_gn = gn_phi
            }
            let bgn0: rec.Bounds3f = rec.Bounds3f { lo: pos_gn, hi: rec.zero_vec3f() }
            let bgn: rec.Bounds3f = vec.with_bounds3f_1(bgn0, pos_gn)
            let wgn: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
            eb = bgn
            ew = wgn
            ephi = phi_gn
            eco = -1.0
            ece = ffi.lml_cos(1.5707963267948966)
            ets = 0
        }
        _ => {
            return 2
        }
    }
    if !(ephi > 0.0) {
        return 2
    }
    let lb0: rec.LightBounds = vec.with_light_bounds_0(rec.zero_light_bounds(), eb)
    let lb1: rec.LightBounds = vec.with_light_bounds_1(lb0, ew)
    let lb2: rec.LightBounds = vec.with_light_bounds_2(lb1, ephi)
    let lb3: rec.LightBounds = vec.with_light_bounds_3(lb2, eco)
    let lb4: rec.LightBounds = vec.with_light_bounds_4(lb3, ece)
    let lb5: rec.LightBounds = vec.with_light_bounds_5(lb4, ets)
    codec.write_light_bounds(out_lb, lb5)
    return 1
}

// The Float division precedes multiplication in Bounds3f::Offset. Use the
// identical expression for binning and both partition scans.
fn lb_bucket(lb: rec.LightBounds, dim: i32, lo: f64, extent: f64) -> i32 {
    let p: rec.Vec3f = lb_centroid(lb.bounds)
    let v: f64 = lb_axis(p, dim)
    let idx: i32 = safe_fptosi_clamped(((v - lo) / extent) * 12.0, 11)
    return idx
}

// Recursive 12-bucket modified-SAH LightBVH builder producing precomputed LightSiblingPair[].
// Returns: < 0 => leaf (~light_idx), >= 0 => interior pair index in pairs[].
pub fn lbvh_build_rec(prims: usize, s: i32, e: i32, pairs: usize, pcnt: usize, trails: usize, depths: usize, trail: i64, depth: i32, out_lb: usize, all_value: rec.Bounds3f) -> i32 {
    let buckets: usize = mem.stack(1248, 8)
    let c0_lb_a: usize = mem.stack(layout.LIGHT_BOUNDS_SIZE, 8)
    let c1_lb_a: usize = mem.stack(layout.LIGHT_BOUNDS_SIZE, 8)
    let cnt: i32 = e - s
    if cnt <= 1 {
        let pp: usize = prims + s as i64 as usize * layout.LB_PRIM_SIZE
        let lidx: i32 = mem.load_i32(pp + layout.LB_PRIM_INDEX)
        let lb: rec.LightBounds = codec.read_light_bounds(pp + layout.LB_PRIM_BOUNDS)
        codec.write_light_bounds(out_lb, lb)
        let li64: i64 = lidx as i64
        mem.store_i64(trails + li64 as usize * 8, trail)
        mem.store_i32(depths + li64 as usize * 4, depth)
        return lidx ^ - 1
    }
    let be: rec.Bounds3f = linalg_shims.bounds3_empty()
    var bi: i32 = s
    var box: rec.Bounds3f = be
    var cbox: rec.Bounds3f = be
    var box1: rec.Bounds3f = rec.zero_bounds3f()
    var cbox1: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        let bbp: usize = (prims + bi as i64 as usize * layout.LB_PRIM_SIZE) + layout.LB_PRIM_BOUNDS + layout.LIGHT_BOUNDS_BOUNDS
        let bb: rec.Bounds3f = codec.read_bounds3f(bbp)
        let bc: rec.Vec3f = lb_centroid(bb)
        box1 = linalg_shims.bounds3_union_box(box, bb)
        cbox1 = linalg_shims.bounds3_union_pt(cbox, bc)
        let bi1: i32 = bi + 1
        if !(bi1 < e) {
            break
        }
        bi = bi1
        box = box1
        cbox = cbox1
    }
    var visit_eq_split: bool = false
    var mid_f: i32 = 0
    if depth >= 30 {
        visit_eq_split = true
    } else {
        let cmin_v: rec.Vec3f = cbox1.lo
        let cmax_v: rec.Vec3f = cbox1.hi
        let lbe: rec.LightBounds = lb_empty()
        var dim: i32 = 0
        var min_cost: f64 = mem.f64_from_bits(0x7ff0000000000000)
        var min_bkt: i32 = -1
        var min_dim: i32 = -1
        while !(dim >= 3) {
            let clo: f64 = lb_axis(cmin_v, dim)
            let chi: f64 = lb_axis(cmax_v, dim)
            let cext: f64 = chi - clo
            var mc_n: f64 = 0.0
            var mb_n: i32 = 0
            var md_n: i32 = 0
            if !(cext > 0.0) {
                mc_n = min_cost
                mb_n = min_bkt
                md_n = min_dim
            } else {
                var ci_c: i32 = 0
                var fi: i32 = 0
                loop {
                    let bcp: usize = buckets + ci_c as u32 as i64 as usize * layout.LIGHT_BOUNDS_SIZE
                    codec.write_light_bounds(bcp, lbe)
                    let ci_c1: i32 = ci_c + 1
                    if ci_c1 < 12 {
                        ci_c = ci_c1
                        continue
                    }
                    fi = s
                    break
                }
                loop {
                    let flb_p: usize = (prims + fi as i64 as usize * layout.LB_PRIM_SIZE) + layout.LB_PRIM_BOUNDS
                    let flb: rec.LightBounds = codec.read_light_bounds(flb_p)
                    let fb: i32 = lb_bucket(flb, dim, clo, cext)
                    let bfp: usize = buckets + fb as i64 as usize * layout.LIGHT_BOUNDS_SIZE
                    let bcur: rec.LightBounds = codec.read_light_bounds(bfp)
                    let bnew: rec.LightBounds = lb_union(bcur, flb)
                    codec.write_light_bounds(bfp, bnew)
                    let fi1: i32 = fi + 1
                    if !(fi1 < e) {
                        break
                    }
                    fi = fi1
                }
                let first: rec.LightBounds = codec.read_light_bounds(buckets)
                var ej: i32 = 1
                var pacc: rec.LightBounds = first
                var mc_e: f64 = min_cost
                var mb_e: i32 = min_bkt
                var md_e: i32 = min_dim
                loop {
                    let ebv: rec.LightBounds = codec.read_light_bounds(buckets + ej as usize * layout.LIGHT_BOUNDS_SIZE)
                    let pacc1: rec.LightBounds = lb_union(pacc, ebv)
                    let ej1: i32 = ej + 1
                    var j: i32 = ej1
                    var right: rec.LightBounds = lbe
                    var esv: rec.LightBounds = rec.zero_light_bounds()
                    loop {
                        let bv_right: rec.LightBounds = codec.read_light_bounds(buckets + j as usize * layout.LIGHT_BOUNDS_SIZE)
                        esv = lb_union(right, bv_right)
                        let jn: i32 = j + 1
                        if jn == 12 {
                            break
                        }
                        j = jn
                        right = esv
                    }
                    let cl_e: f64 = lb_eval_cost(pacc1, box1, dim)
                    let cr_e: f64 = lb_eval_cost(esv, box1, dim)
                    let ctot_e: f64 = cl_e + cr_e
                    let c_pos: bool = ctot_e > 0.0
                    let c_bet: bool = c_pos && (ctot_e < mc_e)
                    let mc_e1: f64 = if c_bet { ctot_e } else { mc_e }
                    let mb_e1: i32 = if c_bet { ej } else { mb_e }
                    let md_e1: i32 = if c_bet { dim } else { md_e }
                    if !(ej1 < 11) {
                        mc_n = mc_e1
                        mb_n = mb_e1
                        md_n = md_e1
                        break
                    }
                    ej = ej1
                    pacc = pacc1
                    mc_e = mc_e1
                    mb_e = mb_e1
                    md_e = md_e1
                }
            }
            let dim1: i32 = dim + 1
            dim = dim1
            min_cost = mc_n
            min_bkt = mb_n
            min_dim = md_n
        }
        if min_dim < 0 {
            visit_eq_split = true
        } else {
            let plo: f64 = lb_axis(cmin_v, min_dim)
            let phi_v: f64 = lb_axis(cmax_v, min_dim)
            let pext: f64 = phi_v - plo
            var mi: i32 = s
            var hi: i32 = e
            while mi != hi {
                let left_p: usize = prims + mi as usize * layout.LB_PRIM_SIZE
                let left_item: rec.LBPrim = codec.read_lbprim(left_p)
                let left_i: i32 = lb_bucket(left_item.bounds, min_dim, plo, pext)
                var hi_next: i32 = 0
                if left_i <= min_bkt {
                    hi_next = hi
                } else {
                    var end_i: i32 = hi
                    var ri: i32 = 0
                    var exit_part_right: i32 = 0
                    var right_p: usize = 0
                    var right_item: rec.LBPrim = rec.zero_lbprim()
                    loop {
                        ri = end_i - 1
                        if mi == ri {
                            exit_part_right = 0
                            break
                        }
                        right_p = prims + ri as usize * layout.LB_PRIM_SIZE
                        right_item = codec.read_lbprim(right_p)
                        let right_i: i32 = lb_bucket(right_item.bounds, min_dim, plo, pext)
                        if right_i > min_bkt {
                            end_i = ri
                            continue
                        }
                        exit_part_right = 1
                        break
                    }
                    if exit_part_right == 0 {
                        break
                    }
                    codec.write_lbprim(right_p, left_item)
                    codec.write_lbprim(left_p, right_item)
                    hi_next = ri
                }
                let mi_next: i32 = mi + 1
                mi = mi_next
                hi = hi_next
            }
            let bl: bool = mi == s
            let bad: bool = bl || (mi == e)
            let mid_sp: i32 = if bad { s + (cnt >> 1) } else { mi }
            mid_f = mid_sp
        }
    }
    if visit_eq_split {
        let mid_eq: i32 = s + (cnt >> 1)
        mid_f = mid_eq
    }
    let my: i32 = mem.load_i32(pcnt)
    mem.store_i32(pcnt, my + 1)
    let d1: i32 = depth + 1
    let trail_r: i64 = trail | (1 << depth as u32 as i64)
    let c0_ref: i32 = lbvh_build_rec(prims, s, mid_f, pairs, pcnt, trails, depths, trail, d1, c0_lb_a, all_value)
    let c1_ref: i32 = lbvh_build_rec(prims, mid_f, e, pairs, pcnt, trails, depths, trail_r, d1, c1_lb_a, all_value)
    let c0_lb: rec.LightBounds = codec.read_light_bounds(c0_lb_a)
    let c1_lb: rec.LightBounds = codec.read_light_bounds(c1_lb_a)
    let cached0: rec.LightBounds = lb_compact(c0_lb, all_value)
    let cached1: rec.LightBounds = lb_compact(c1_lb, all_value)
    lb_fill_sibling_pair(pairs + my as i64 as usize * layout.LIGHT_SIBLING_PAIR_SIZE, cached0, cached1, c0_ref, c1_ref)
    let merged_lb: rec.LightBounds = lb_union(c0_lb, c1_lb)
    codec.write_light_bounds(out_lb, merged_lb)
    return my
}

// 2-wide SIMD exact upstream pbrt-v4 LightBounds::Importance evaluated simultaneously for both siblings.
// Shared identically by pbrt_light_sampler_sample and pbrt_light_sampler_pmf.
// Computes: bounds distance clamp max(d^2, half_diag), BoundSubtendedDirections (with inside-sphere fallback),
// directional emission cone cos(max(0, theta_w - theta_o - theta_b)) tested against cosTheta_e,
// twoSided handling, and receiving surface normal cos(max(0, theta_i - theta_b)) when |n| > 0.
fn lbvh_pair_imp2(pair: usize, px2: rec.F64x2, py2: rec.F64x2, pz2: rec.F64x2, nx2: rec.F64x2, ny2: rec.F64x2, nz2: rec.F64x2, has_n: bool) -> rec.F64x2 {
    let cx: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CX)
    let cy: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CY)
    let cz: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_CZ)
    let rad2: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_RAD2)
    let radius: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_RADIUS)
    let wx: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WX)
    let wy: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WY)
    let wz: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_WZ)
    let dx: rec.F64x2 = vec.fsub_f64x2(px2, cx)
    let dy: rec.F64x2 = vec.fsub_f64x2(py2, cy)
    let dz: rec.F64x2 = vec.fsub_f64x2(pz2, cz)
    let dx2: rec.F64x2 = vec.fmul_f64x2(dx, dx)
    let dxy2: rec.F64x2 = vec.fadd_f64x2(dx2, vec.fmul_f64x2(dy, dy))
    let d2: rec.F64x2 = vec.fadd_f64x2(dxy2, vec.fmul_f64x2(dz, dz))
    let d2_safe: rec.F64x2 = vec.select_f64x2(vec.ogt_f64x2_to_flagx2(d2, rec.F64x2 { x: 0.0, y: 0.0 }), d2, rec.F64x2 { x: 1.0, y: 1.0 })
    let dist: rec.F64x2 = ffi.sqrt_v2f64(d2_safe)
    let wix: rec.F64x2 = vec.fdiv_f64x2(dx, dist)
    let wiy: rec.F64x2 = vec.fdiv_f64x2(dy, dist)
    let wiz: rec.F64x2 = vec.fdiv_f64x2(dz, dist)
    let cos_o: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_COS_O)
    let sin_o: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_SIN_O)
    let cos_e: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_COS_E)
    let phi: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_PHI)
    let two_s: rec.F64x2 = codec.read_f64x2(pair + layout.LIGHT_SIBLING_PAIR_TWO_SIDED)
    let cw0: rec.F64x2 = vec.fmul_f64x2(wx, wix)
    let cw1: rec.F64x2 = vec.fadd_f64x2(cw0, vec.fmul_f64x2(wy, wiy))
    let cw_raw: rec.F64x2 = vec.fadd_f64x2(cw1, vec.fmul_f64x2(wz, wiz))
    let acw: rec.F64x2 = ffi.fabs_v2f64(cw_raw)
    let cw_ts: rec.F64x2 = vec.select_f64x2(vec.ogt_f64x2_to_flagx2(two_s, rec.F64x2 { x: 0.0, y: 0.0 }), acw, cw_raw)
    let cw_c0: rec.F64x2 = ffi.maxnum_v2f64(cw_ts, rec.F64x2 { x: -1.0, y: -1.0 })
    let cw: rec.F64x2 = ffi.minnum_v2f64(cw_c0, rec.F64x2 { x: 1.0, y: 1.0 })
    let cb2: rec.F64x2 = vec.fsub_f64x2(rec.F64x2 { x: 1.0, y: 1.0 }, vec.fdiv_f64x2(rad2, d2_safe))
    let sq4_0: rec.F64x4 = vec.swizzle_f64x2_0_1_2_3(vec.fsub_f64x2(rec.F64x2 { x: 1.0, y: 1.0 }, vec.fmul_f64x2(cw, cw)), cb2)
    let sq4_p: rec.F64x4 = ffi.maxnum_v4f64(sq4_0, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let rt4: rec.F64x4 = ffi.sqrt_v4f64(sq4_p)
    let sw: rec.F64x2 = vec.swizzle_f64x4_0_1(rt4, rec.zero_f64x4())
    let cb_out: rec.F64x2 = vec.swizzle_f64x4_2_3(rt4, rec.zero_f64x4())
    let cb: rec.F64x2 = vec.select_f64x2(vec.olt_f64x2_to_flagx2(d2, rad2), rec.F64x2 { x: -1.0, y: -1.0 }, cb_out)
    let sb: rec.F64x2 = ffi.sqrt_v2f64(vec.fsub_f64x2(rec.F64x2 { x: 1.0, y: 1.0 }, vec.fmul_f64x2(cb, cb)))
    let gt_o: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(cw, cos_o)
    let cxc0: rec.F64x2 = vec.fmul_f64x2(cw, cos_o)
    let cx_sub: rec.F64x2 = vec.fadd_f64x2(cxc0, vec.fmul_f64x2(sw, sin_o))
    let sxc0: rec.F64x2 = vec.fmul_f64x2(sw, cos_o)
    let sx_sub: rec.F64x2 = vec.fsub_f64x2(sxc0, vec.fmul_f64x2(cw, sin_o))
    let cos_x: rec.F64x2 = vec.select_f64x2(gt_o, rec.F64x2 { x: 1.0, y: 1.0 }, cx_sub)
    let sin_x: rec.F64x2 = vec.select_f64x2(gt_o, rec.F64x2 { x: 0.0, y: 0.0 }, sx_sub)
    let gt_b: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(cos_x, cb)
    let cpc0: rec.F64x2 = vec.fmul_f64x2(cos_x, cb)
    let cp: rec.F64x2 = vec.select_f64x2(gt_b, rec.F64x2 { x: 1.0, y: 1.0 }, vec.fadd_f64x2(cpc0, vec.fmul_f64x2(sin_x, sb)))
    var cpi: rec.F64x2 = rec.zero_f64x2()
    if has_n {
        // The receiver normal is shared by both children.
        let normal = linalg_shims.vec3_make(nx2.x, ny2.x, nz2.x)
        let first = linalg_shims.vec3_make(wix.x, wiy.x, wiz.x)
        let second = linalg_shims.vec3_make(wix.y, wiy.y, wiz.y)
        let ci_abs = rec.F64x2 {
            x: linalg_shims.abs_dot_normal(first, normal),
            y: linalg_shims.abs_dot_normal(second, normal)
        }
        let ci: rec.F64x2 = ffi.minnum_v2f64(ci_abs, rec.F64x2 { x: 1.0, y: 1.0 })
        let si2_p: rec.F64x2 = ffi.maxnum_v2f64(vec.fsub_f64x2(rec.F64x2 { x: 1.0, y: 1.0 }, vec.fmul_f64x2(ci, ci)), rec.F64x2 { x: 0.0, y: 0.0 })
        let si: rec.F64x2 = ffi.sqrt_v2f64(si2_p)
        let gt_i: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(ci, cb)
        let cic0: rec.F64x2 = vec.fmul_f64x2(ci, cb)
        let cpi_n: rec.F64x2 = vec.select_f64x2(gt_i, rec.F64x2 { x: 1.0, y: 1.0 }, vec.fadd_f64x2(cic0, vec.fmul_f64x2(si, sb)))
        cpi = cpi_n
    } else {
        cpi = rec.F64x2 { x: 1.0, y: 1.0 }
    }
    let ok_phi: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(phi, rec.F64x2 { x: 0.0, y: 0.0 })
    let ok_ce: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(cp, cos_e)
    let ok_cp: rec.Flagx2 = vec.ogt_f64x2_to_flagx2(cp, rec.F64x2 { x: 0.0, y: 0.0 })
    let ok_value: rec.Flagx2 = vec.and_flagx2(vec.and_flagx2(ok_phi, ok_ce), ok_cp)
    let num: rec.F64x2 = vec.select_f64x2(ok_value, vec.fmul_f64x2(phi, cp), rec.F64x2 { x: 0.0, y: 0.0 })
    let den0: rec.F64x2 = ffi.maxnum_v2f64(d2, radius)
    let den: rec.F64x2 = vec.select_f64x2(vec.ogt_f64x2_to_flagx2(den0, rec.F64x2 { x: 0.0, y: 0.0 }), den0, rec.F64x2 { x: 1e-12, y: 1e-12 })
    let quotient: rec.F64x2 = ffi.minnum_v2f64(vec.fdiv_f64x2(num, den), rec.F64x2 { x: 1.7976931348623157e308, y: 1.7976931348623157e308 })
    let imp0: rec.F64x2 = vec.fmul_f64x2(quotient, cpi)
    let imp: rec.F64x2 = vec.select_f64x2(vec.ogt_f64x2_to_flagx2(imp0, rec.F64x2 { x: 0.0, y: 0.0 }), imp0, rec.F64x2 { x: 0.0, y: 0.0 })
    return imp
}

// v4 ExhaustiveLightSampler uses ctx.n; BVHLightSampler uses ctx.ns.
pub fn light_context_normal(ls: usize, ng: rec.Vec3f, ns: rec.Vec3f) -> rec.Vec3f {
    let kind: i32 = mem.load_i32(ls)
    let n: rec.Vec3f = if kind == 3 { ng } else { ns }
    return n
}

// ExhaustiveLightSampler uses full, unsorted LightBounds and one PCG draw per
// bounded light (including black lights). Sample and PMF sum in the same order.
// A null RNG asks for the conditional PMF of a specified light ID instead.
fn exhaustive_bounded(prims: usize, count: i32, p: rec.Vec3f, n: rec.Vec3f, rng: usize, query: i32) -> rec.I32F64Result {
    let pair: usize = mem.stack(layout.LIGHT_SIBLING_PAIR_SIZE, 64)
    let sample: bool = rng != 0
    let n2: f64 = linalg_shims.vec3_len_sq(n)
    let has_n: bool = n2 > 0.0
    let px_i: rec.F64x2 = rec.F64x2 { x: p.x, y: 0.0 }
    let px2: rec.F64x2 = vec.swizzle_f64x2_0_0(px_i, rec.zero_f64x2())
    let py_i: rec.F64x2 = rec.F64x2 { x: p.y, y: 0.0 }
    let py2: rec.F64x2 = vec.swizzle_f64x2_0_0(py_i, rec.zero_f64x2())
    let pz_i: rec.F64x2 = rec.F64x2 { x: p.z, y: 0.0 }
    let pz2: rec.F64x2 = vec.swizzle_f64x2_0_0(pz_i, rec.zero_f64x2())
    let nx_i: rec.F64x2 = rec.F64x2 { x: n.x, y: 0.0 }
    let nx2: rec.F64x2 = vec.swizzle_f64x2_0_0(nx_i, rec.zero_f64x2())
    let ny_i: rec.F64x2 = rec.F64x2 { x: n.y, y: 0.0 }
    let ny2: rec.F64x2 = vec.swizzle_f64x2_0_0(ny_i, rec.zero_f64x2())
    let nz_i: rec.F64x2 = rec.F64x2 { x: n.z, y: 0.0 }
    let nz2: rec.F64x2 = vec.swizzle_f64x2_0_0(nz_i, rec.zero_f64x2())
    var i: i32 = 0
    var sum: f64 = 0.0
    var id: i32 = -1
    var w: f64 = 0.0
    var sum1: f64 = 0.0
    var id1: i32 = 0
    var w1: f64 = 0.0
    loop {
        let prim: usize = prims + i as usize * layout.LB_PRIM_SIZE
        let light: i32 = mem.load_i32(prim)
        let lb: rec.LightBounds = codec.read_light_bounds(prim + layout.LB_PRIM_BOUNDS)
        lb_fill_sibling_pair(pair, lb, rec.zero_light_bounds(), 0, 0)
        let imp: rec.F64x2 = lbvh_pair_imp2(pair, px2, py2, pz2, nx2, ny2, nz2, has_n)
        let weight: f64 = imp.x
        sum1 = sum + weight
        let hit: bool = light == query
        var accept: bool = false
        if sample {
            let u: f64 = film_camera.rng_uniform_f32(rng)
            let take_value: bool = u < (weight / (if sum1 > 0.0 { sum1 } else { 1.0 }))
            accept = take_value
        } else {
            accept = hit
        }
        id1 = if accept { light } else { id }
        w1 = if accept { weight } else { w }
        let i1: i32 = i + 1
        if !(i1 < count) {
            break
        }
        i = i1
        sum = sum1
        id = id1
        w = w1
    }
    let prob: f64 = w1 / (if sum1 > 0.0 { sum1 } else { 1.0 })
    let r0: rec.I32F64Result = rec.I32F64Result { a: id1, b: 0.0 }
    let r: rec.I32F64Result = vec.with_i32_f64_result_1(r0, prob)
    return r
}

// ImageInfinite stores full-resolution linear RGB in the distribution after
// releasing the image allocation. A projection retains its original image.
// Each pixel is reconstructed spectrally before summing, in scan order.
pub fn image_phi(img: usize, packed: usize, lambda: rec.F64x4, scale: f64, p0: f64, p1: f64, project: bool) -> rec.F64x4 {
    if img == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let width: bool = w > 0
    if !(width && (h > 0)) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let has_pack: bool = packed != 0
    let wf: f64 = w as f64
    let hf: f64 = h as f64
    let p02: f64 = p0 * p0
    let aspect: f64 = if project { p1 } else { 1.0 }
    let ia: f64 = 1.0 / aspect
    let wide: bool = aspect > 1.0
    let bx: f64 = if wide { aspect } else { 1.0 }
    let by: f64 = if wide { 1.0 } else { ia }
    let extent: f64 = if wide { aspect } else { ia }
    let proj_scale: f64 = scale * ((4.0 * p02) * extent)
    let factor: f64 = if project { proj_scale } else { ((12.566370614359172 * 3.141592653589793) * p02) * scale }
    var x: i32 = 0
    var y: i32 = 0
    var i: i64 = 0
    var acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var sum: rec.F64x4 = rec.zero_f64x4()
    var inc: i64 = 0
    loop {
        var r0: f64 = 0.0
        var g0: f64 = 0.0
        var b0: f64 = 0.0
        if has_pack {
            let texel: rec.F64x4 = codec.read_f64x4(packed + i as usize * 32)
            let rp: f64 = texel.x
            let gp: f64 = texel.y
            let bp: f64 = texel.z
            r0 = rp
            g0 = gp
            b0 = bp
        } else {
            let rr: f64 = image_io.image_get_channel(img, x, y, 0, 0)
            let gr: f64 = image_io.image_get_channel(img, x, y, 1, 0)
            let br: f64 = image_io.image_get_channel(img, x, y, 2, 0)
            r0 = rr
            g0 = gr
            b0 = br
        }
        let r: f64 = ffi.maxnum_f64(r0, 0.0)
        let g: f64 = ffi.maxnum_f64(g0, 0.0)
        let b: f64 = ffi.maxnum_f64(b0, 0.0)
        let rgb: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
        let L: rec.F64x4 = image_illuminant(img, rgb, lambda)
        var value: rec.F64x4 = rec.zero_f64x4()
        if project {
            let xf: f64 = x as u32 as f64
            let yf: f64 = y as u32 as f64
            let xc: f64 = xf + 0.5
            let yc: f64 = yf + 0.5
            let u: f64 = xc / wf
            let v: f64 = yc / hf
            let um: f64 = 1.0 - u
            let vm: f64 = 1.0 - v
            let x0: f64 = um * bx
            let x1: f64 = u * bx
            let y0: f64 = vm * by
            let y1: f64 = v * by
            let xs: f64 = x1 - x0
            let ys: f64 = y1 - y0
            let dx: f64 = xs * p0
            let dy: f64 = ys * p0
            let xx: f64 = dx * dx
            let length: f64 = ffi.sqrt_f64((xx + (dy * dy)) + 1.0)
            let ct: f64 = 1.0 / length
            let jac4: rec.F64x4 = splat4((ct * ct) * ct)
            let proj: rec.F64x4 = vec.fmul_f64x4(L, jac4)
            value = proj
        } else {
            value = L
        }
        sum = vec.fadd_f64x4(acc, value)
        inc = i + 1
        let xn: i32 = x + 1
        let endrow: bool = xn == w
        let xnext: i32 = if endrow { 0 } else { xn }
        let ynext: i32 = y + endrow as i32
        if !(ynext as u32 < h as u32) {
            break
        }
        x = xnext
        y = ynext
        i = inc
        acc = sum
    }
    let divisor: rec.F64x4 = splat4(inc as u64 as f64)
    let scale4: rec.F64x4 = splat4(factor)
    return vec.fdiv_f64x4(vec.fmul_f64x4(scale4, sum), divisor)
}

// The first channel of a goniometric map modulates the emitter spectrum.
pub fn gonio_phi(img: usize, I: rec.F64x4) -> rec.F64x4 {
    let i4: rec.F64x4 = splat4(4.0)
    let pi: rec.F64x4 = splat4(3.141592653589793)
    let base: rec.F64x4 = vec.fmul_f64x4(vec.fmul_f64x4(I, i4), pi)
    if img == 0 {
        return base
    }
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let width: bool = w > 0
    if !(width && (h > 0)) {
        return base
    }
    var x: i32 = 0
    var y: i32 = 0
    var acc: f64 = 0.0
    var sum: f64 = 0.0
    loop {
        let g: f64 = image_io.image_get_channel(img, x, y, 0, 0)
        sum = acc + g
        let xn: i32 = x + 1
        let endrow: bool = xn == w
        let xnext: i32 = if endrow { 0 } else { xn }
        let ynext: i32 = y + endrow as i32
        if !(ynext as u32 < h as u32) {
            break
        }
        x = xnext
        y = ynext
        acc = sum
    }
    let count: f64 = (w as u32 as i64 * h as u32 as i64) as u64 as f64
    let d: rec.F64x4 = splat4(count)
    let s: rec.F64x4 = splat4(sum)
    return vec.fdiv_f64x4(vec.fmul_f64x4(base, s), d)
}

// Exact v4 DiffuseAreaLight::Phi(): sum ClampZero(rgb) illuminant spectra in (y, x) scan order.
pub fn area_image_phi_sum(img: usize, lambda: rec.F64x4) -> rec.F64x4 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let bw: bool = w <= 0
    if bw || (h <= 0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    var y: i32 = 0
    var sum_y: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    while !(y >= h) {
        var x: i32 = 0
        var sum_x0: rec.F64x4 = sum_y
        var sum_x: rec.F64x4 = rec.zero_f64x4()
        loop {
            let r0: f64 = image_io.image_get_channel(img, x, y, 0, 1)
            let g0: f64 = image_io.image_get_channel(img, x, y, 1, 1)
            let b0: f64 = image_io.image_get_channel(img, x, y, 2, 1)
            let r: f64 = env_map.fmax_z(r0, 0.0)
            let g: f64 = env_map.fmax_z(g0, 0.0)
            let b: f64 = env_map.fmax_z(b0, 0.0)
            let rgb: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
            let s: rec.F64x4 = image_illuminant(img, rgb, lambda)
            sum_x = vec.fadd_f64x4(sum_x0, s)
            let x1: i32 = x + 1
            if !(x1 < w) {
                break
            }
            x = x1
            sum_x0 = sum_x
        }
        let y1: i32 = y + 1
        y = y1
        sum_y = sum_x
    }
    return sum_y
}

pub fn area_image_phi_from_sum(light: usize, img: usize, sum: rec.F64x4) -> rec.F64x4 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let bw: bool = w <= 0
    if bw || (h <= 0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let scale: f64 = mem.load_f64(light + layout.PBRT_LIGHT_SCALE)
    let area: f64 = mem.load_f64(light + layout.PBRT_LIGHT_P0)
    let flags: i32 = mem.load_i32(light + layout.PBRT_LIGHT_FLAGS)
    let npix_f: f64 = (w as u32 as i64 * h as u32 as i64) as u64 as f64
    let vsc: rec.F64x4 = splat4(scale / npix_f)
    let L: rec.F64x4 = vec.fmul_f64x4(sum, vsc)
    let k: f64 = if (flags & 1) != 0 { 6.283185307179586 } else { 3.141592653589793 }
    let m: rec.F64x4 = splat4(k * area)
    return vec.fmul_f64x4(L, m)
}

// UniformLightSampler and the infinite-light PMF use a binary32 numerator.
pub fn uniform_light_pmf(count: i32) -> f64 {
    return (1.0 as f32 / count as f32) as f64
}

// writes PMF into *out_pmf; returns -1 if no light has nonzero importance.
pub fn light_sampler_sample(ls: usize, p: rec.Vec3f, n: rec.Vec3f, u_in: f64, out_pmf: usize) -> i32 {
    let pick: rec.I32F64Result = light_sampler_sample_remapped(ls, p, n, u_in, out_pmf)
    return pick.a
}

// Conditional on picking light i in [a,b), (u-a)/(b-a) is uniform.
// Each triangle is already a light, so its sample requires no extra dimension.
pub fn light_sampler_sample_remapped(ls: usize, p: rec.Vec3f, n: rec.Vec3f, u_in: f64, out_pmf: usize) -> rec.I32F64Result {
    let ex_rng: usize = mem.stack(16, 8)
    let fraction_p: usize = mem.stack(8, 8)
    let f3: usize = ls + layout.PBRT_LIGHT_SAMPLER_POWER
    let f4: usize = ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA
    let f5: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_PAIRS
    let f6: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_INDICES
    let f7: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_INFINITE
    let kind: i32 = mem.load_i32(ls + layout.PBRT_LIGHT_SAMPLER_KIND)
    let nl: i32 = mem.load_i32(ls + layout.PBRT_LIGHT_SAMPLER_N_LIGHTS)
    if !(nl <= 0) {
        var visit_selected: bool = false
        var id: i32 = 0
        var fraction: f64 = 0.0
        var bdata: usize = 0
        var np: i32 = 0
        var n_inf: i32 = 0
        var has_bd: bool = false
        var np_pos: bool = false
        var is_ex: bool = false
        var has_bvh: bool = false
        var tot_top: i32 = 0
        var u_cl: f64 = 0.0
        var n_inf_f: f64 = 0.0
        var tot_top_f: f64 = 0.0
        var p_inf: f64 = 0.0
        var no_bvh: bool = false
        var inf_arr: usize = 0
        var inf_bad0: bool = false
        var pinf_pos: bool = false
        var u_inf: f64 = 0.0
        var ii_f: f64 = 0.0
        var ii: i32 = 0
        var lid_i: i32 = 0
        var rem_inf: f64 = 0.0
        var p_tree: f64 = 0.0
        var u_t: f64 = 0.0
        var prims: usize = 0
        var seq: i64 = 0
        var offset: i64 = 0
        var ex: rec.I32F64Result = rec.zero_i32_f64_result()
        var eid: i32 = 0
        var face: f64 = 0.0
        var pairs: usize = 0
        var sli: i32 = 0
        var px_i: rec.F64x2 = rec.zero_f64x2()
        var px2: rec.F64x2 = rec.zero_f64x2()
        var py_i: rec.F64x2 = rec.zero_f64x2()
        var py2: rec.F64x2 = rec.zero_f64x2()
        var pz_i: rec.F64x2 = rec.zero_f64x2()
        var pz2: rec.F64x2 = rec.zero_f64x2()
        var nl2: f64 = 0.0
        var has_n: bool = false
        var nlen: f64 = 0.0
        var nn: rec.Vec3f = rec.zero_vec3f()
        var nx_i: rec.F64x2 = rec.zero_f64x2()
        var nx2_v: rec.F64x2 = rec.zero_f64x2()
        var ny_i: rec.F64x2 = rec.zero_f64x2()
        var ny2_v: rec.F64x2 = rec.zero_f64x2()
        var nz_i: rec.F64x2 = rec.zero_f64x2()
        var nz2_v: rec.F64x2 = rec.zero_f64x2()
        var nx2: rec.F64x2 = rec.zero_f64x2()
        var ny2: rec.F64x2 = rec.zero_f64x2()
        var nz2: rec.F64x2 = rec.zero_f64x2()
        var vimp_s: rec.F64x2 = rec.zero_f64x2()
        var cur: i32 = 0
        var u_cur: f64 = 0.0
        var pmf_cur: f64 = 0.0
        var pair: usize = 0
        var vimp: rec.F64x2 = rec.zero_f64x2()
        var ci0_raw: f64 = 0.0
        var ci1_raw: f64 = 0.0
        var sum_raw: f64 = 0.0
        var sum_inf: bool = false
        var ci0_h: f64 = 0.0
        var ci1_h: f64 = 0.0
        var sum_h: f64 = 0.0
        var ci0: f64 = 0.0
        var ci1: f64 = 0.0
        var sum_w: f64 = 0.0
        var exit_descend: i32 = 0
        var up0: f64 = 0.0
        var up_dn: f64 = 0.0
        var up: f64 = 0.0
        var go_l: bool = false
        var imp_sel: f64 = 0.0
        var u_num: f64 = 0.0
        var node_pmf: f64 = 0.0
        var pmf_next: f64 = 0.0
        var u_next: f64 = 0.0
        var c0_ref: i32 = 0
        var c1_ref: i32 = 0
        var next_ref: i32 = 0
        var lid_leaf: i32 = 0
        match kind {
            1 => {
                let dist: rec.PowerAlias = codec.read_power_alias(f3)
                let u_pw: f64 = float_bits.clampf(u_in, 0.0, 0.9999999999999999)
                let idx_pw: i32 = sampling.alias_sample(dist.thresholds, dist.indices, nl, u_pw, fraction_p)
                let pmf_pw: f64 = mem.load_f64(dist.pmf + idx_pw as usize * 8)
                mem.store_f64(out_pmf, pmf_pw)
                let rem_p: f64 = mem.load_f64(fraction_p)
                id = idx_pw
                fraction = rem_p
                visit_selected = true
            }
            2 => {
                bdata = mem.load_usize(f4)
                np = mem.load_i32(f5)
                n_inf = mem.load_i32(f7)
                has_bd = bdata != 0
                np_pos = np > 0
                is_ex = kind == 3
                has_bvh = (is_ex || has_bd) && np_pos
                tot_top = n_inf + has_bvh as i32
                if !(tot_top <= 0) {
                    u_cl = float_bits.clampf(u_in, 0.0, 0.9999999999999999)
                    n_inf_f = n_inf as f64
                    tot_top_f = tot_top as f64
                    p_inf = n_inf_f / tot_top_f
                    no_bvh = !has_bvh
                    if no_bvh || (u_cl < p_inf) {
                        inf_arr = mem.load_usize(f6)
                        inf_bad0 = inf_arr == 0
                        if !(inf_bad0 || (n_inf <= 0)) {
                            pinf_pos = p_inf > 0.0
                            u_inf = ffi.minnum_f64(if pinf_pos { u_cl / p_inf } else { 0.0 }, 0.9999999999999999)
                            ii_f = u_inf * n_inf_f
                            ii = safe_fptosi_clamped(ii_f, n_inf - 1)
                            lid_i = mem.load_i32(inf_arr + ii as i64 as usize * 4)
                            mem.store_f64(out_pmf, p_inf / n_inf_f)
                            rem_inf = ii_f - ii as f64
                            id = lid_i
                            fraction = rem_inf
                            visit_selected = true
                        }
                    } else {
                        p_tree = 1.0 - p_inf
                        if p_tree > 0.0 {
                            u_t = float_bits.clampf((u_cl - p_inf) / p_tree, 0.0, 0.9999999999999999)
                            if is_ex {
                                prims = mem.load_usize(ls + layout.PBRT_LIGHT_SAMPLER_BIT_TRAILS)
                                seq = ffi.lml_mix_bits(mem.f64_bits(u_t) as i64)
                                offset = ffi.lml_mix_bits(seq)
                                ffi.lml_rng_set_sequence(ex_rng, seq, offset)
                                ex = exhaustive_bounded(prims, np, p, n, ex_rng, -1)
                                eid = ex.a
                                mem.store_f64(out_pmf, p_tree * ex.b)
                                face = film_camera.rng_uniform_f32(ex_rng)
                                if eid >= 0 {
                                    id = eid
                                    fraction = face
                                    visit_selected = true
                                }
                            } else {
                                pairs = mem.load_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS)
                                sli = mem.load_i32(bdata + layout.LIGHT_BVH_DATA_SINGLE_LIGHT_ID)
                                px_i = rec.F64x2 { x: p.x, y: 0.0 }
                                px2 = vec.swizzle_f64x2_0_0(px_i, rec.zero_f64x2())
                                py_i = rec.F64x2 { x: p.y, y: 0.0 }
                                py2 = vec.swizzle_f64x2_0_0(py_i, rec.zero_f64x2())
                                pz_i = rec.F64x2 { x: p.z, y: 0.0 }
                                pz2 = vec.swizzle_f64x2_0_0(pz_i, rec.zero_f64x2())
                                nl2 = linalg_shims.vec3_len_sq(n)
                                has_n = nl2 > 0.0
                                if has_n {
                                    nlen = ffi.sqrt_f64(nl2)
                                    nn = linalg_shims.vec3_scale(n, 1.0 / nlen)
                                    nx_i = rec.F64x2 { x: nn.x, y: 0.0 }
                                    nx2_v = vec.swizzle_f64x2_0_0(nx_i, rec.zero_f64x2())
                                    ny_i = rec.F64x2 { x: nn.y, y: 0.0 }
                                    ny2_v = vec.swizzle_f64x2_0_0(ny_i, rec.zero_f64x2())
                                    nz_i = rec.F64x2 { x: nn.z, y: 0.0 }
                                    nz2_v = vec.swizzle_f64x2_0_0(nz_i, rec.zero_f64x2())
                                    nx2 = nx2_v
                                    ny2 = ny2_v
                                    nz2 = nz2_v
                                } else {
                                    nx2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                    ny2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                    nz2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                }
                                if sli >= 0 {
                                    vimp_s = lbvh_pair_imp2(pairs, px2, py2, pz2, nx2, ny2, nz2, has_n)
                                    if vimp_s.x > 0.0 {
                                        mem.store_f64(out_pmf, p_tree)
                                        id = sli
                                        fraction = u_t
                                        visit_selected = true
                                    }
                                } else {
                                    cur = 0
                                    u_cur = u_t
                                    pmf_cur = p_tree
                                    loop {
                                        pair = pairs + cur as i64 as usize * layout.LIGHT_SIBLING_PAIR_SIZE
                                        vimp = lbvh_pair_imp2(pair, px2, py2, pz2, nx2, ny2, nz2, has_n)
                                        ci0_raw = vimp.x
                                        ci1_raw = vimp.y
                                        sum_raw = ci0_raw + ci1_raw
                                        sum_inf = sum_raw == mem.f64_from_bits(0x7ff0000000000000)
                                        ci0_h = ci0_raw * 0.5
                                        ci1_h = ci1_raw * 0.5
                                        sum_h = ci0_h + ci1_h
                                        ci0 = if sum_inf { ci0_h } else { ci0_raw }
                                        ci1 = if sum_inf { ci1_h } else { ci1_raw }
                                        sum_w = if sum_inf { sum_h } else { sum_raw }
                                        if !(sum_w > 0.0) {
                                            exit_descend = 0
                                            break
                                        }
                                        up0 = u_cur * sum_w
                                        if up0 == sum_w {
                                            up_dn = ffi.lml_next_double_down(up0)
                                            up = up_dn
                                        } else {
                                            up = up0
                                        }
                                        go_l = ci0 > up
                                        imp_sel = if go_l { ci0 } else { ci1 }
                                        u_num = if go_l { up } else { up - ci0 }
                                        node_pmf = imp_sel / sum_w
                                        if !(node_pmf > 0.0) {
                                            exit_descend = 0
                                            break
                                        }
                                        pmf_next = pmf_cur * node_pmf
                                        u_next = float_bits.clampf(u_num / imp_sel, 0.0, 0.9999999999999999)
                                        c0_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C0_CHILD)
                                        c1_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C1_CHILD)
                                        next_ref = if go_l { c0_ref } else { c1_ref }
                                        if next_ref < 0 {
                                            exit_descend = 1
                                            break
                                        }
                                        cur = next_ref
                                        u_cur = u_next
                                        pmf_cur = pmf_next
                                    }
                                    if exit_descend != 0 {
                                        lid_leaf = next_ref ^ - 1
                                        mem.store_f64(out_pmf, pmf_next)
                                        id = lid_leaf
                                        fraction = u_next
                                        visit_selected = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            3 => {
                bdata = mem.load_usize(f4)
                np = mem.load_i32(f5)
                n_inf = mem.load_i32(f7)
                has_bd = bdata != 0
                np_pos = np > 0
                is_ex = kind == 3
                has_bvh = (is_ex || has_bd) && np_pos
                tot_top = n_inf + has_bvh as i32
                if !(tot_top <= 0) {
                    u_cl = float_bits.clampf(u_in, 0.0, 0.9999999999999999)
                    n_inf_f = n_inf as f64
                    tot_top_f = tot_top as f64
                    p_inf = n_inf_f / tot_top_f
                    no_bvh = !has_bvh
                    if no_bvh || (u_cl < p_inf) {
                        inf_arr = mem.load_usize(f6)
                        inf_bad0 = inf_arr == 0
                        if !(inf_bad0 || (n_inf <= 0)) {
                            pinf_pos = p_inf > 0.0
                            u_inf = ffi.minnum_f64(if pinf_pos { u_cl / p_inf } else { 0.0 }, 0.9999999999999999)
                            ii_f = u_inf * n_inf_f
                            ii = safe_fptosi_clamped(ii_f, n_inf - 1)
                            lid_i = mem.load_i32(inf_arr + ii as i64 as usize * 4)
                            mem.store_f64(out_pmf, p_inf / n_inf_f)
                            rem_inf = ii_f - ii as f64
                            id = lid_i
                            fraction = rem_inf
                            visit_selected = true
                        }
                    } else {
                        p_tree = 1.0 - p_inf
                        if p_tree > 0.0 {
                            u_t = float_bits.clampf((u_cl - p_inf) / p_tree, 0.0, 0.9999999999999999)
                            if is_ex {
                                prims = mem.load_usize(ls + layout.PBRT_LIGHT_SAMPLER_BIT_TRAILS)
                                seq = ffi.lml_mix_bits(mem.f64_bits(u_t) as i64)
                                offset = ffi.lml_mix_bits(seq)
                                ffi.lml_rng_set_sequence(ex_rng, seq, offset)
                                ex = exhaustive_bounded(prims, np, p, n, ex_rng, -1)
                                eid = ex.a
                                mem.store_f64(out_pmf, p_tree * ex.b)
                                face = film_camera.rng_uniform_f32(ex_rng)
                                if eid >= 0 {
                                    id = eid
                                    fraction = face
                                    visit_selected = true
                                }
                            } else {
                                pairs = mem.load_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS)
                                sli = mem.load_i32(bdata + layout.LIGHT_BVH_DATA_SINGLE_LIGHT_ID)
                                px_i = rec.F64x2 { x: p.x, y: 0.0 }
                                px2 = vec.swizzle_f64x2_0_0(px_i, rec.zero_f64x2())
                                py_i = rec.F64x2 { x: p.y, y: 0.0 }
                                py2 = vec.swizzle_f64x2_0_0(py_i, rec.zero_f64x2())
                                pz_i = rec.F64x2 { x: p.z, y: 0.0 }
                                pz2 = vec.swizzle_f64x2_0_0(pz_i, rec.zero_f64x2())
                                nl2 = linalg_shims.vec3_len_sq(n)
                                has_n = nl2 > 0.0
                                if has_n {
                                    nlen = ffi.sqrt_f64(nl2)
                                    nn = linalg_shims.vec3_scale(n, 1.0 / nlen)
                                    nx_i = rec.F64x2 { x: nn.x, y: 0.0 }
                                    nx2_v = vec.swizzle_f64x2_0_0(nx_i, rec.zero_f64x2())
                                    ny_i = rec.F64x2 { x: nn.y, y: 0.0 }
                                    ny2_v = vec.swizzle_f64x2_0_0(ny_i, rec.zero_f64x2())
                                    nz_i = rec.F64x2 { x: nn.z, y: 0.0 }
                                    nz2_v = vec.swizzle_f64x2_0_0(nz_i, rec.zero_f64x2())
                                    nx2 = nx2_v
                                    ny2 = ny2_v
                                    nz2 = nz2_v
                                } else {
                                    nx2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                    ny2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                    nz2 = rec.F64x2 { x: 0.0, y: 0.0 }
                                }
                                if sli >= 0 {
                                    vimp_s = lbvh_pair_imp2(pairs, px2, py2, pz2, nx2, ny2, nz2, has_n)
                                    if vimp_s.x > 0.0 {
                                        mem.store_f64(out_pmf, p_tree)
                                        id = sli
                                        fraction = u_t
                                        visit_selected = true
                                    }
                                } else {
                                    cur = 0
                                    u_cur = u_t
                                    pmf_cur = p_tree
                                    loop {
                                        pair = pairs + cur as i64 as usize * layout.LIGHT_SIBLING_PAIR_SIZE
                                        vimp = lbvh_pair_imp2(pair, px2, py2, pz2, nx2, ny2, nz2, has_n)
                                        ci0_raw = vimp.x
                                        ci1_raw = vimp.y
                                        sum_raw = ci0_raw + ci1_raw
                                        sum_inf = sum_raw == mem.f64_from_bits(0x7ff0000000000000)
                                        ci0_h = ci0_raw * 0.5
                                        ci1_h = ci1_raw * 0.5
                                        sum_h = ci0_h + ci1_h
                                        ci0 = if sum_inf { ci0_h } else { ci0_raw }
                                        ci1 = if sum_inf { ci1_h } else { ci1_raw }
                                        sum_w = if sum_inf { sum_h } else { sum_raw }
                                        if !(sum_w > 0.0) {
                                            exit_descend = 0
                                            break
                                        }
                                        up0 = u_cur * sum_w
                                        if up0 == sum_w {
                                            up_dn = ffi.lml_next_double_down(up0)
                                            up = up_dn
                                        } else {
                                            up = up0
                                        }
                                        go_l = ci0 > up
                                        imp_sel = if go_l { ci0 } else { ci1 }
                                        u_num = if go_l { up } else { up - ci0 }
                                        node_pmf = imp_sel / sum_w
                                        if !(node_pmf > 0.0) {
                                            exit_descend = 0
                                            break
                                        }
                                        pmf_next = pmf_cur * node_pmf
                                        u_next = float_bits.clampf(u_num / imp_sel, 0.0, 0.9999999999999999)
                                        c0_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C0_CHILD)
                                        c1_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C1_CHILD)
                                        next_ref = if go_l { c0_ref } else { c1_ref }
                                        if next_ref < 0 {
                                            exit_descend = 1
                                            break
                                        }
                                        cur = next_ref
                                        u_cur = u_next
                                        pmf_cur = pmf_next
                                    }
                                    if exit_descend != 0 {
                                        lid_leaf = next_ref ^ - 1
                                        mem.store_f64(out_pmf, pmf_next)
                                        id = lid_leaf
                                        fraction = u_next
                                        visit_selected = true
                                    }
                                }
                            }
                        }
                    }
                }
            }
            _ => {
                let nlf: f64 = nl as f64
                let uf: f64 = u_in * nlf
                let idx: i32 = safe_fptosi_clamped(uf, nl - 1)
                mem.store_f64(out_pmf, uniform_light_pmf(nl))
                let rem_u: f64 = uf - idx as f64
                id = idx
                fraction = rem_u
                visit_selected = true
            }
        }
        if visit_selected {
            let u_face: f64 = float_bits.clampf(fraction, 0.0, 0.9999999999999999)
            let r0: rec.I32F64Result = rec.I32F64Result { a: id, b: 0.0 }
            let r: rec.I32F64Result = vec.with_i32_f64_result_1(r0, u_face)
            return r
        }
    }
    mem.store_f64(out_pmf, 0.0)
    return rec.I32F64Result { a: -1, b: 0.0 }
}

// Evaluate exact sampling PMF of light_id at receiving position p and shading normal n ((0,0,0) for media).
pub fn light_sampler_pmf(ls: usize, p: rec.Vec3f, n: rec.Vec3f, light_id: i32) -> f64 {
    let f3: usize = ls + layout.PBRT_LIGHT_SAMPLER_POWER
    let f4: usize = ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA
    let f5: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_PAIRS
    let f7: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_INFINITE
    let f8: usize = ls + layout.PBRT_LIGHT_SAMPLER_BIT_TRAILS
    let f10: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_FLAGS
    let kind: i32 = mem.load_i32(ls + layout.PBRT_LIGHT_SAMPLER_KIND)
    let nl: i32 = mem.load_i32(ls + layout.PBRT_LIGHT_SAMPLER_N_LIGHTS)
    let bad0: bool = nl <= 0
    let bad1: bool = light_id < 0
    let bad2: bool = light_id >= nl
    if (bad0 || bad1) || bad2 {
        return 0.0
    }
    var bdata: usize = 0
    var np: i32 = 0
    var n_inf: i32 = 0
    var is_inf_arr: usize = 0
    var has_bd: bool = false
    var np_pos: bool = false
    var is_ex: bool = false
    var has_bvh: bool = false
    var tot_top: i32 = 0
    var tot_top_f: f64 = 0.0
    var lid64: i64 = 0
    var flag: i32 = 0
    var trails: usize = 0
    var tr_n: bool = false
    var ex: rec.I32F64Result = rec.zero_i32_f64_result()
    var ex_share: f64 = 0.0
    var pairs: usize = 0
    var sli: i32 = 0
    var p_tree: f64 = 0.0
    var px_i: rec.F64x2 = rec.zero_f64x2()
    var px2: rec.F64x2 = rec.zero_f64x2()
    var py_i: rec.F64x2 = rec.zero_f64x2()
    var py2: rec.F64x2 = rec.zero_f64x2()
    var pz_i: rec.F64x2 = rec.zero_f64x2()
    var pz2: rec.F64x2 = rec.zero_f64x2()
    var nl2: f64 = 0.0
    var has_n: bool = false
    var nlen: f64 = 0.0
    var nn: rec.Vec3f = rec.zero_vec3f()
    var nx_i: rec.F64x2 = rec.zero_f64x2()
    var nx2_v: rec.F64x2 = rec.zero_f64x2()
    var ny_i: rec.F64x2 = rec.zero_f64x2()
    var ny2_v: rec.F64x2 = rec.zero_f64x2()
    var nz_i: rec.F64x2 = rec.zero_f64x2()
    var nz2_v: rec.F64x2 = rec.zero_f64x2()
    var nx2: rec.F64x2 = rec.zero_f64x2()
    var ny2: rec.F64x2 = rec.zero_f64x2()
    var nz2: rec.F64x2 = rec.zero_f64x2()
    var vimp_s: rec.F64x2 = rec.zero_f64x2()
    var trail: i64 = 0
    var cur: i32 = 0
    var d: i32 = 0
    var pmf: f64 = 0.0
    var pair: usize = 0
    var vimp: rec.F64x2 = rec.zero_f64x2()
    var ci0_raw: f64 = 0.0
    var ci1_raw: f64 = 0.0
    var sum_raw: f64 = 0.0
    var sum_inf: bool = false
    var ci0_h: f64 = 0.0
    var ci1_h: f64 = 0.0
    var sum_h: f64 = 0.0
    var ci0: f64 = 0.0
    var ci1: f64 = 0.0
    var sum_w: f64 = 0.0
    var go_r: bool = false
    var imp_sel: f64 = 0.0
    var ws_ok: bool = false
    var exit_walk: i32 = 0
    var pmf_n: f64 = 0.0
    var c0_ref: i32 = 0
    var c1_ref: i32 = 0
    var next_ref: i32 = 0
    var d1: i32 = 0
    match kind {
        1 => {
            let pmfs: usize = mem.load_usize(f3)
            let pmf_lookup: f64 = mem.load_f64(pmfs + light_id as usize * 8)
            return pmf_lookup
        }
        2 => {
            bdata = mem.load_usize(f4)
            np = mem.load_i32(f5)
            n_inf = mem.load_i32(f7)
            is_inf_arr = mem.load_usize(f10)
            if is_inf_arr == 0 {
                return 0.0
            }
            has_bd = bdata != 0
            np_pos = np > 0
            is_ex = kind == 3
            has_bvh = (is_ex || has_bd) && np_pos
            tot_top = n_inf + has_bvh as i32
            if tot_top <= 0 {
                return 0.0
            }
            tot_top_f = tot_top as f64
            lid64 = light_id as i64
            flag = mem.load_i32(is_inf_arr + lid64 as usize * 4)
            match flag {
                0 => {
                    trails = mem.load_usize(f8)
                    tr_n = trails == 0
                    if tr_n || !has_bvh {
                        return 0.0
                    }
                    if is_ex {
                        ex = exhaustive_bounded(trails, np, p, n, 0, light_id)
                        ex_share = 1.0 - (n_inf as f64 / tot_top_f)
                        return ex.b * ex_share
                    }
                    pairs = mem.load_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS)
                    sli = mem.load_i32(bdata + layout.LIGHT_BVH_DATA_SINGLE_LIGHT_ID)
                    p_tree = 1.0 - (n_inf as f64 / tot_top_f)
                    px_i = rec.F64x2 { x: p.x, y: 0.0 }
                    px2 = vec.swizzle_f64x2_0_0(px_i, rec.zero_f64x2())
                    py_i = rec.F64x2 { x: p.y, y: 0.0 }
                    py2 = vec.swizzle_f64x2_0_0(py_i, rec.zero_f64x2())
                    pz_i = rec.F64x2 { x: p.z, y: 0.0 }
                    pz2 = vec.swizzle_f64x2_0_0(pz_i, rec.zero_f64x2())
                    nl2 = linalg_shims.vec3_len_sq(n)
                    has_n = nl2 > 0.0
                    if has_n {
                        nlen = ffi.sqrt_f64(nl2)
                        nn = linalg_shims.vec3_scale(n, 1.0 / nlen)
                        nx_i = rec.F64x2 { x: nn.x, y: 0.0 }
                        nx2_v = vec.swizzle_f64x2_0_0(nx_i, rec.zero_f64x2())
                        ny_i = rec.F64x2 { x: nn.y, y: 0.0 }
                        ny2_v = vec.swizzle_f64x2_0_0(ny_i, rec.zero_f64x2())
                        nz_i = rec.F64x2 { x: nn.z, y: 0.0 }
                        nz2_v = vec.swizzle_f64x2_0_0(nz_i, rec.zero_f64x2())
                        nx2 = nx2_v
                        ny2 = ny2_v
                        nz2 = nz2_v
                    } else {
                        nx2 = rec.F64x2 { x: 0.0, y: 0.0 }
                        ny2 = rec.F64x2 { x: 0.0, y: 0.0 }
                        nz2 = rec.F64x2 { x: 0.0, y: 0.0 }
                    }
                    if sli >= 0 {
                        vimp_s = lbvh_pair_imp2(pairs, px2, py2, pz2, nx2, ny2, nz2, has_n)
                        return if vimp_s.x > 0.0 { p_tree } else { 0.0 }
                    }
                    trail = mem.load_i64(trails + lid64 as usize * 8)
                    cur = 0
                    d = 0
                    pmf = p_tree
                    loop {
                        pair = pairs + cur as i64 as usize * layout.LIGHT_SIBLING_PAIR_SIZE
                        vimp = lbvh_pair_imp2(pair, px2, py2, pz2, nx2, ny2, nz2, has_n)
                        ci0_raw = vimp.x
                        ci1_raw = vimp.y
                        sum_raw = ci0_raw + ci1_raw
                        sum_inf = sum_raw == mem.f64_from_bits(0x7ff0000000000000)
                        ci0_h = ci0_raw * 0.5
                        ci1_h = ci1_raw * 0.5
                        sum_h = ci0_h + ci1_h
                        ci0 = if sum_inf { ci0_h } else { ci0_raw }
                        ci1 = if sum_inf { ci1_h } else { ci1_raw }
                        sum_w = if sum_inf { sum_h } else { sum_raw }
                        go_r = ((trail as u64 >> d as u32 as i64 as u64) as i64 & 1) != 0
                        imp_sel = if go_r { ci1 } else { ci0 }
                        ws_ok = sum_w > 0.0
                        if !(ws_ok && (imp_sel > 0.0)) {
                            exit_walk = 0
                            break
                        }
                        pmf_n = pmf * (imp_sel / sum_w)
                        c0_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C0_CHILD)
                        c1_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C1_CHILD)
                        next_ref = if go_r { c1_ref } else { c0_ref }
                        if next_ref < 0 {
                            exit_walk = 1
                            break
                        }
                        d1 = d + 1
                        cur = next_ref
                        d = d1
                        pmf = pmf_n
                    }
                    return if exit_walk == 0 { 0.0 } else { pmf_n }
                }
                1 => {
                    return uniform_light_pmf(tot_top)
                }
                _ => {
                    return 0.0
                }
            }
        }
        3 => {
            bdata = mem.load_usize(f4)
            np = mem.load_i32(f5)
            n_inf = mem.load_i32(f7)
            is_inf_arr = mem.load_usize(f10)
            if is_inf_arr == 0 {
                return 0.0
            }
            has_bd = bdata != 0
            np_pos = np > 0
            is_ex = kind == 3
            has_bvh = (is_ex || has_bd) && np_pos
            tot_top = n_inf + has_bvh as i32
            if tot_top <= 0 {
                return 0.0
            }
            tot_top_f = tot_top as f64
            lid64 = light_id as i64
            flag = mem.load_i32(is_inf_arr + lid64 as usize * 4)
            match flag {
                0 => {
                    trails = mem.load_usize(f8)
                    tr_n = trails == 0
                    if tr_n || !has_bvh {
                        return 0.0
                    }
                    if is_ex {
                        ex = exhaustive_bounded(trails, np, p, n, 0, light_id)
                        ex_share = 1.0 - (n_inf as f64 / tot_top_f)
                        return ex.b * ex_share
                    }
                    pairs = mem.load_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS)
                    sli = mem.load_i32(bdata + layout.LIGHT_BVH_DATA_SINGLE_LIGHT_ID)
                    p_tree = 1.0 - (n_inf as f64 / tot_top_f)
                    px_i = rec.F64x2 { x: p.x, y: 0.0 }
                    px2 = vec.swizzle_f64x2_0_0(px_i, rec.zero_f64x2())
                    py_i = rec.F64x2 { x: p.y, y: 0.0 }
                    py2 = vec.swizzle_f64x2_0_0(py_i, rec.zero_f64x2())
                    pz_i = rec.F64x2 { x: p.z, y: 0.0 }
                    pz2 = vec.swizzle_f64x2_0_0(pz_i, rec.zero_f64x2())
                    nl2 = linalg_shims.vec3_len_sq(n)
                    has_n = nl2 > 0.0
                    if has_n {
                        nlen = ffi.sqrt_f64(nl2)
                        nn = linalg_shims.vec3_scale(n, 1.0 / nlen)
                        nx_i = rec.F64x2 { x: nn.x, y: 0.0 }
                        nx2_v = vec.swizzle_f64x2_0_0(nx_i, rec.zero_f64x2())
                        ny_i = rec.F64x2 { x: nn.y, y: 0.0 }
                        ny2_v = vec.swizzle_f64x2_0_0(ny_i, rec.zero_f64x2())
                        nz_i = rec.F64x2 { x: nn.z, y: 0.0 }
                        nz2_v = vec.swizzle_f64x2_0_0(nz_i, rec.zero_f64x2())
                        nx2 = nx2_v
                        ny2 = ny2_v
                        nz2 = nz2_v
                    } else {
                        nx2 = rec.F64x2 { x: 0.0, y: 0.0 }
                        ny2 = rec.F64x2 { x: 0.0, y: 0.0 }
                        nz2 = rec.F64x2 { x: 0.0, y: 0.0 }
                    }
                    if sli >= 0 {
                        vimp_s = lbvh_pair_imp2(pairs, px2, py2, pz2, nx2, ny2, nz2, has_n)
                        return if vimp_s.x > 0.0 { p_tree } else { 0.0 }
                    }
                    trail = mem.load_i64(trails + lid64 as usize * 8)
                    cur = 0
                    d = 0
                    pmf = p_tree
                    loop {
                        pair = pairs + cur as i64 as usize * layout.LIGHT_SIBLING_PAIR_SIZE
                        vimp = lbvh_pair_imp2(pair, px2, py2, pz2, nx2, ny2, nz2, has_n)
                        ci0_raw = vimp.x
                        ci1_raw = vimp.y
                        sum_raw = ci0_raw + ci1_raw
                        sum_inf = sum_raw == mem.f64_from_bits(0x7ff0000000000000)
                        ci0_h = ci0_raw * 0.5
                        ci1_h = ci1_raw * 0.5
                        sum_h = ci0_h + ci1_h
                        ci0 = if sum_inf { ci0_h } else { ci0_raw }
                        ci1 = if sum_inf { ci1_h } else { ci1_raw }
                        sum_w = if sum_inf { sum_h } else { sum_raw }
                        go_r = ((trail as u64 >> d as u32 as i64 as u64) as i64 & 1) != 0
                        imp_sel = if go_r { ci1 } else { ci0 }
                        ws_ok = sum_w > 0.0
                        if !(ws_ok && (imp_sel > 0.0)) {
                            exit_walk = 0
                            break
                        }
                        pmf_n = pmf * (imp_sel / sum_w)
                        c0_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C0_CHILD)
                        c1_ref = mem.load_i32(pair + layout.LIGHT_SIBLING_PAIR_C1_CHILD)
                        next_ref = if go_r { c1_ref } else { c0_ref }
                        if next_ref < 0 {
                            exit_walk = 1
                            break
                        }
                        d1 = d + 1
                        cur = next_ref
                        d = d1
                        pmf = pmf_n
                    }
                    return if exit_walk == 0 { 0.0 } else { pmf_n }
                }
                1 => {
                    return uniform_light_pmf(tot_top)
                }
                _ => {
                    return 0.0
                }
            }
        }
        _ => {
            return uniform_light_pmf(nl)
        }
    }
}

pub fn light_is_delta(light: usize) -> i32 {
    let k: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    // Zero-alpha area emitters illuminate other surfaces but are invisible
    // to the camera. v4 classifies them as delta-position lights for MIS.
    if k == 3 {
        return (mem.load_i32(light + layout.PBRT_LIGHT_FLAGS) >> 1) & 1
    }
    let k0: bool = k == 0
    let k1: bool = k == 1
    let k2: bool = k == 2
    let k6: bool = k == 6
    let k7: bool = k == 7
    let a: bool = k0 || k1
    return ((a || (k2 || k6)) || k7) as i32
}
