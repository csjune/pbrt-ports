use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.env_map
use render.lights
use render.portal_map
use render.shapes
use std.native as mem

fn pc2d_store_packed_px(packed: usize, weights: usize, idx: i64, r0: f32, g0: f32, b0: f32) {
    let r_ok0: bool = r0 > 0.0 as f32
    let r: f32 = if r_ok0 && (r0 < mem.f32_from_bits(0x7f800000)) { r0 } else { 0.0 as f32 }
    let g_ok0: bool = g0 > 0.0 as f32
    let g: f32 = if g_ok0 && (g0 < mem.f32_from_bits(0x7f800000)) { g0 } else { 0.0 as f32 }
    let b_ok0: bool = b0 > 0.0 as f32
    let b: f32 = if b_ok0 && (b0 < mem.f32_from_bits(0x7f800000)) { b0 } else { 0.0 as f32 }
    let weight: f32 = mem.load_f32(weights + idx as usize * 4)
    let v0: rec.F32x4 = rec.F32x4 { x: r, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F32x4 = vec.with_f32x4_1(v0, g)
    let v2: rec.F32x4 = vec.with_f32x4_2(v1, b)
    let v4: rec.F32x4 = vec.with_f32x4_3(v2, weight)
    codec.write_f32x4(packed + idx as usize * 16, v4)
}

fn pc2d_pack_rows(packed: usize, weights: usize, ipix: usize, img: usize, nu64: i64, ich64: i64, mode: i32, y0: i64, y1: i64) {
    if y0 >= y1 {
        return
    }
    match mode {
        2 => {
            var iy32: i64 = y0
            loop {
                let ro32: i64 = iy32 * nu64
                var ix32: i64 = 0
                loop {
                    let idx32: i64 = ro32 + ix32
                    let fp0: usize = ipix + (idx32 * ich64) as usize * 4
                    let cr32: f32 = mem.load_f32(fp0)
                    let cg32: f32 = mem.load_f32(fp0 + 4)
                    let cb32: f32 = mem.load_f32(fp0 + 8)
                    pc2d_store_packed_px(packed, weights, idx32, cr32, cg32, cb32)
                    let ix32_n: i64 = ix32 + 1
                    if !(ix32_n < nu64) {
                        break
                    }
                    ix32 = ix32_n
                }
                let iy32_n: i64 = iy32 + 1
                if !(iy32_n < y1) {
                    break
                }
                iy32 = iy32_n
            }
            return
        }
        1 => {
            var iy16: i64 = y0
            loop {
                let ro16: i64 = iy16 * nu64
                var ix16: i64 = 0
                loop {
                    let idx16: i64 = ro16 + ix16
                    let hp0: usize = ipix + (idx16 * ich64) as usize * 2
                    let hr0: i16 = mem.load_i16(hp0)
                    let hg0: i16 = mem.load_i16(hp0 + 2)
                    let hb0: i16 = mem.load_i16(hp0 + 4)
                    pc2d_store_packed_px(packed, weights, idx16, ffi.lml_half_to_f32(hr0) as f32, ffi.lml_half_to_f32(hg0) as f32, ffi.lml_half_to_f32(hb0) as f32)
                    let ix16_n: i64 = ix16 + 1
                    if !(ix16_n < nu64) {
                        break
                    }
                    ix16 = ix16_n
                }
                let iy16_n: i64 = iy16 + 1
                if !(iy16_n < y1) {
                    break
                }
                iy16 = iy16_n
            }
            return
        }
        _ => {
            var iys: i64 = y0
            loop {
                let ros: i64 = iys * nu64
                let iys32: i32 = iys as i32
                var ixs: i64 = 0
                loop {
                    let idxs: i64 = ros + ixs
                    let ixs32: i32 = ixs as i32
                    let crs: f32 = image_io.image_get_channel(img, ixs32, iys32, 0, 3)
                    let cgs: f32 = image_io.image_get_channel(img, ixs32, iys32, 1, 3)
                    let cbs: f32 = image_io.image_get_channel(img, ixs32, iys32, 2, 3)
                    pc2d_store_packed_px(packed, weights, idxs, crs, cgs, cbs)
                    let ixs_n: i64 = ixs + 1
                    if !(ixs_n < nu64) {
                        break
                    }
                    ixs = ixs_n
                }
                let iys_n: i64 = iys + 1
                if !(iys_n < y1) {
                    break
                }
                iys = iys_n
            }
            return
        }
    }
}

fn pc2d_pack_worker(y0: i64, y1: i64, tid: i32, ctx: usize) {
    let packed: usize = mem.load_usize(ctx + layout.PC2D_PACK_CTX_PACKED)
    let weights: usize = mem.load_usize(ctx + layout.PC2D_PACK_CTX_WEIGHTS)
    let ipix: usize = mem.load_usize(ctx + layout.PC2D_PACK_CTX_PIXELS)
    let img: usize = mem.load_usize(ctx + layout.PC2D_PACK_CTX_IMAGE)
    let nu64: i64 = mem.load_i64(ctx + layout.PC2D_PACK_CTX_WIDTH)
    let ich64: i64 = mem.load_i64(ctx + layout.PC2D_PACK_CTX_CHANNELS)
    let mode: i32 = mem.load_i32(ctx + layout.PC2D_PACK_CTX_MODE)
    pc2d_pack_rows(packed, weights, ipix, img, nu64, ich64, mode, y0, y1)
}

// Pack RGB and the raw weight, then release the separate weight grid.
fn pc2d_attach_rgb_pack(pc2: usize, img: usize) {
    let pctx: usize = mem.stack(layout.PC2D_PACK_CTX_SIZE, 8)
    let p_null: bool = pc2 == 0
    if p_null || (img == 0) {
        return
    }
    let f6: usize = pc2 + layout.PIECEWISE_CONSTANT2D_WEIGHTS
    let f8: usize = pc2 + layout.PIECEWISE_CONSTANT2D_FLAGS
    let f11: usize = pc2 + layout.PIECEWISE_CONSTANT2D_PACKED_PIX
    let nu: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NU)
    let nv: i32 = mem.load_i32(pc2 + layout.PIECEWISE_CONSTANT2D_NV)
    let weights: usize = mem.load_usize(f6)
    let flags: i32 = mem.load_i32(f8)
    let nu_b: bool = nu <= 0
    let nv_b: bool = nv <= 0
    let weight_n: bool = weights == 0
    if (nu_b || nv_b) || weight_n {
        return
    }
    let nu64: i64 = nu as i64
    let nv64: i64 = nv as i64
    let npix: i64 = nu64 * nv64
    let packed: usize = ffi.lml_alloc(npix * 16 as i64)
    if packed == 0 {
        return
    }
    let ich: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let ifmt: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
    let ipix: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let ich_ok: bool = ich >= 3
    let idirect: bool = ich_ok && (ipix != 0)
    let ich64: i64 = ich as i64
    let is_if32: bool = ifmt == 2
    let is_if16: bool = ifmt == 1
    let fast_if32: bool = idirect && is_if32
    let mode: i32 = if fast_if32 { 2 } else { (idirect && is_if16) as i32 }
    let nthr: i32 = ffi.lml_parallel_num_threads()
    let p0: bool = npix >= 16384
    let p1: bool = nv > 1
    let p2: bool = nthr > 1
    if (p0 && p1) && p2 {
        mem.store_usize(pctx + layout.PC2D_PACK_CTX_PACKED, packed)
        mem.store_usize(pctx + layout.PC2D_PACK_CTX_WEIGHTS, weights)
        mem.store_usize(pctx + layout.PC2D_PACK_CTX_PIXELS, ipix)
        mem.store_usize(pctx + layout.PC2D_PACK_CTX_IMAGE, img)
        mem.store_i64(pctx + layout.PC2D_PACK_CTX_WIDTH, nu64)
        mem.store_i64(pctx + layout.PC2D_PACK_CTX_CHANNELS, ich64)
        mem.store_i32(pctx + layout.PC2D_PACK_CTX_MODE, mode)
        let ch0: i64 = nv64 / (nthr as i64 << 2)
        let chunk: i64 = if ch0 < 1 { 1 } else { ch0 }
        ffi.lml_parallel_for(0, nv64, chunk, mem.function(pc2d_pack_worker), pctx)
    } else {
        pc2d_pack_rows(packed, weights, ipix, img, nu64, ich64, mode, 0, nv64)
    }
    ffi.lml_free(weights)
    mem.store_usize(f6, 0)
    mem.store_usize(f11, packed)
    mem.store_i32(f8, flags | 2)
}

// v4 PiecewiseConstant1D over [0,1]: divide before adding each term,
// then divide the rounded prefix sums by the rounded integral. The same
// routine builds every conditional CDF and the marginal over row integrals.
fn pc2d_build_cdf(src: usize, weight: usize, cdf: usize, n: i32, span: f32) -> f32 {
    let count: i64 = n as u32 as i64
    let nf: f32 = n as f32
    mem.store_f32(cdf, 0.0 as f32)
    var i: i64 = 0
    var acc: f32 = 0.0 as f32
    var total: f32 = 0.0
    loop {
        let raw: f32 = mem.load_f32(src + i as usize * 4)
        let av: f32 = ffi.fabs_f32(raw)
        let val: f32 = if av < mem.f32_from_bits(0x7f800000) { av } else { 0.0 as f32 }
        mem.store_f32(weight + i as usize * 4, val)
        total = acc + ((val * span) / nf)
        let next: i64 = i + 1
        mem.store_f32(cdf + next as usize * 4, total)
        if !(next as u64 < count as u64) {
            break
        }
        i = next
        acc = total
    }
    let pos: bool = total > 0.0 as f32
    let usable: bool = pos && (total < mem.f32_from_bits(0x7f800000))
    let den: f32 = if usable { total } else { nf }
    var j: i64 = 1
    loop {
        let ptr_value: usize = cdf + j as usize * 4
        let prefix: f32 = mem.load_f32(ptr_value)
        let num: f32 = if usable { prefix } else { j as u64 as f32 }
        mem.store_f32(ptr_value, num / den)
        let j1: i64 = j + 1
        if !(j as u64 < count as u64) {
            break
        }
        j = j1
    }
    let integral: f32 = if usable { total } else { 0.0 as f32 }
    return integral
}

fn pc2d_cdf_rows(values: usize, c_weights: usize, c_ccdf: usize, c_marg_w: usize, c_cg: usize, nu: i32, use_cg: bool, span_x: f32, v0: i64, v1: i64) {
    let nu64: i64 = nu as i64
    let nu_p1: i64 = nu64 + 1
    var cv64: i64 = v0
    while !(cv64 >= v1) {
        let c_row_px: i64 = cv64 * nu64
        let c_row_cdf: usize = c_ccdf + (cv64 * nu_p1) as usize * 4
        let integral: f32 = pc2d_build_cdf(values + c_row_px as usize * 4, c_weights + c_row_px as usize * 4, c_row_cdf, nu, span_x)
        if use_cg {
            lights.cdf_build_guide(c_row_cdf, nu, c_cg + (cv64 * 129) as usize * 2)
        }
        mem.store_f32(c_marg_w + cv64 as usize * 4, integral)
        let cv64_n: i64 = cv64 + 1
        cv64 = cv64_n
    }
}

fn pc2d_cdf_rows_worker(v0: i64, v1: i64, tid: i32, ctx: usize) {
    let values: usize = mem.load_usize(ctx + layout.PC2D_CDF_ROW_CTX_VALUES)
    let c_weights: usize = mem.load_usize(ctx + layout.PC2D_CDF_ROW_CTX_WEIGHTS)
    let c_ccdf: usize = mem.load_usize(ctx + layout.PC2D_CDF_ROW_CTX_CONDITIONAL_CDF)
    let c_marg_w: usize = mem.load_usize(ctx + layout.PC2D_CDF_ROW_CTX_MARGINAL_WEIGHTS)
    let c_cg: usize = mem.load_usize(ctx + layout.PC2D_CDF_ROW_CTX_CONDITIONAL_GUIDE)
    let nu: i32 = mem.load_i32(ctx + layout.PC2D_CDF_ROW_CTX_WIDTH)
    let span_x = mem.load_f32(ctx + layout.PC2D_CDF_ROW_CTX_SPAN_X)
    let ucg_i: i32 = mem.load_i32(ctx + layout.PC2D_CDF_ROW_CTX_USE_GUIDE)
    pc2d_cdf_rows(values, c_weights, c_ccdf, c_marg_w, c_cg, nu, ucg_i != 0, span_x, v0, v1)
}

pub fn pc2d_init(pc2: usize, values: usize, nu: i32, nv: i32) -> i32 {
    return pc2d_init_domain(pc2, values, nu, nv, 1.0, 1.0)
}

// Integrate each axis over its actual domain before normalizing the CDF.
fn pc2d_init_domain(pc2: usize, values: usize, nu: i32, nv: i32, span_x: f32, span_y: f32) -> i32 {
    let rctx: usize = mem.stack(layout.PC2D_CDF_ROW_CTX_SIZE, 8)
    if pc2 == 0 {
        return 0
    }
    let f0: usize = pc2 + layout.PIECEWISE_CONSTANT2D_NU
    let f1: usize = pc2 + layout.PIECEWISE_CONSTANT2D_NV
    let f2: usize = pc2 + layout.PIECEWISE_CONSTANT2D_INV_NU
    let f3: usize = pc2 + layout.PIECEWISE_CONSTANT2D_INV_NV
    let f4: usize = pc2 + layout.PIECEWISE_CONSTANT2D_MARG_PTR
    let f5: usize = pc2 + layout.PIECEWISE_CONSTANT2D_COND_PTR
    let f6: usize = pc2 + layout.PIECEWISE_CONSTANT2D_WEIGHTS
    let f7: usize = pc2 + layout.PIECEWISE_CONSTANT2D_INTEGRAL
    let f8: usize = pc2 + layout.PIECEWISE_CONSTANT2D_FLAGS
    let f9: usize = pc2 + layout.PIECEWISE_CONSTANT2D_MARG_GUIDE
    let f10: usize = pc2 + layout.PIECEWISE_CONSTANT2D_COND_GUIDE
    let f11: usize = pc2 + layout.PIECEWISE_CONSTANT2D_PACKED_PIX
    let f12: usize = pc2 + layout.PIECEWISE_CONSTANT2D_ROW_INTEGRALS
    mem.store_i32(f0, 0)
    mem.store_i32(f1, 0)
    mem.store_f32(f2, 0.0 as f32)
    mem.store_f32(f3, 0.0 as f32)
    mem.store_usize(f4, 0)
    mem.store_usize(f5, 0)
    mem.store_usize(f6, 0)
    mem.store_f32(f7, 0.0 as f32)
    mem.store_i32(f8, 0)
    mem.store_usize(f9, 0)
    mem.store_usize(f10, 0)
    mem.store_usize(f11, 0)
    mem.store_usize(f12, 0)
    let nu_bad: bool = nu <= 0
    let nv_bad: bool = nv <= 0
    let vp_bad: bool = values == 0
    if (nu_bad || nv_bad) || vp_bad {
        return 0
    }
    let nu64: i64 = nu as i64
    let nv64: i64 = nv as i64
    let npix: i64 = nu64 * nv64
    let np_lo: bool = npix <= 0
    if np_lo || (npix > 268435456) {
        return 0
    }
    let nu_p1: i64 = nu64 + 1
    let mcdf_bytes: i64 = (nv64 + 1) * 4 as i64
    let ccdf_bytes: i64 = (nv64 * nu_p1) * 4 as i64
    let cpdf_bytes: i64 = npix * 4 as i64
    let cmw_bytes: i64 = nv64 * 4 as i64
    let mg_lo: bool = nv > 16
    let use_mg: bool = mg_lo && (nv <= 65535)
    let cg_lo: bool = nu > 16
    let use_cg: bool = cg_lo && (nu <= 65535)
    let c_mcdf: usize = ffi.lml_alloc_zero_with_hugepage_hint(mcdf_bytes)
    let c_ccdf: usize = ffi.lml_alloc_zero_with_hugepage_hint(ccdf_bytes)
    let c_weights: usize = ffi.lml_alloc_zero_with_hugepage_hint(cpdf_bytes)
    let c_marg_w: usize = ffi.lml_alloc_zero_with_hugepage_hint(cmw_bytes)
    var c_mg: usize = 0
    if use_mg {
        let mg_alloc: usize = ffi.lml_alloc_zero(258)
        c_mg = mg_alloc
    } else {
        c_mg = 0
    }
    var c_cg: usize = 0
    if use_cg {
        let cg_alloc: usize = ffi.lml_alloc_zero_with_hugepage_hint(nv64 * 258)
        c_cg = cg_alloc
    } else {
        c_cg = 0
    }
    let co0: bool = c_mcdf == 0
    let co1: bool = c_ccdf == 0
    let co2: bool = c_weights == 0
    let co3: bool = c_marg_w == 0
    let mg_fail: bool = use_mg && (c_mg == 0)
    let cg_fail: bool = use_cg && (c_cg == 0)
    let co01: bool = co0 || co1
    let co23: bool = co2 || co3
    let co45: bool = mg_fail || cg_fail
    if (co01 || co23) || co45 {
        ffi.lml_free(c_mcdf)
        ffi.lml_free(c_ccdf)
        ffi.lml_free(c_weights)
        ffi.lml_free(c_marg_w)
        ffi.lml_free(c_mg)
        ffi.lml_free(c_cg)
        return 0
    }
    let cdf_thr: i32 = ffi.lml_parallel_num_threads()
    let cp0: bool = npix >= 16384
    let cp1: bool = nv > 1
    let cp2: bool = cdf_thr > 1
    if (cp0 && cp1) && cp2 {
        mem.store_usize(rctx + layout.PC2D_CDF_ROW_CTX_VALUES, values)
        mem.store_usize(rctx + layout.PC2D_CDF_ROW_CTX_WEIGHTS, c_weights)
        mem.store_usize(rctx + layout.PC2D_CDF_ROW_CTX_CONDITIONAL_CDF, c_ccdf)
        mem.store_usize(rctx + layout.PC2D_CDF_ROW_CTX_MARGINAL_WEIGHTS, c_marg_w)
        mem.store_usize(rctx + layout.PC2D_CDF_ROW_CTX_CONDITIONAL_GUIDE, c_cg)
        mem.store_i32(rctx + layout.PC2D_CDF_ROW_CTX_WIDTH, nu)
        mem.store_f32(rctx + layout.PC2D_CDF_ROW_CTX_SPAN_X, span_x)
        mem.store_i32(rctx + layout.PC2D_CDF_ROW_CTX_USE_GUIDE, use_cg as i32)
        let cch0: i64 = nv64 / (cdf_thr as i64 << 2)
        let cchunk: i64 = if cch0 < 1 { 1 } else { cch0 }
        ffi.lml_parallel_for(0, nv64, cchunk, mem.function(pc2d_cdf_rows_worker), rctx)
    } else {
        pc2d_cdf_rows(values, c_weights, c_ccdf, c_marg_w, c_cg, nu, use_cg, span_x, 0, nv64)
    }
    let integral: f32 = pc2d_build_cdf(c_marg_w, c_marg_w, c_mcdf, nv, span_y)
    if use_mg {
        lights.cdf_build_guide(c_mcdf, nv, c_mg)
    }
    let inv_nu_c: f32 = 1.0 as f32 / nu as f32
    let inv_nv_c: f32 = 1.0 as f32 / nv as f32
    let fl_mg: i32 = if use_mg { 8 } else { 0 }
    let fl_cg: i32 = if use_cg { 16 } else { 0 }
    let fl_c: i32 = (1 | fl_mg) | fl_cg
    mem.store_i32(f0, nu)
    mem.store_i32(f1, nv)
    mem.store_f32(f2, inv_nu_c)
    mem.store_f32(f3, inv_nv_c)
    mem.store_usize(f4, c_mcdf)
    mem.store_usize(f5, c_ccdf)
    mem.store_usize(f6, c_weights)
    mem.store_f32(f7, integral)
    mem.store_i32(f8, fl_c)
    mem.store_usize(f9, c_mg)
    mem.store_usize(f10, c_cg)
    mem.store_usize(f11, 0)
    mem.store_usize(f12, c_marg_w)
    return 1
}

fn rgb_lum(rgb: rec.Vec3f) -> f32 {
    let a0: f32 = rgb.x * 0.2126 as f32
    let a1: f32 = a0 + (rgb.y * 0.7152 as f32)
    return a1 + (rgb.z * 0.0722 as f32)
}

// Projection maps weight the mean radiance by the solid angle per unit
// screen area. Goniometric maps already use equal-area coordinates.
fn direction_distribution(img: usize, project: bool, tangent: f32, aspect: f32) -> usize {
    if img == 0 { return 0 }
    let w = mem.load_i32(img)
    let h = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let count = w as i64 * h as i64
    if w <= 0 || h <= 0 || count > 268435456 { return 0 }
    let values = ffi.lml_alloc(count * 4)
    if values == 0 { return 0 }
    var y: i32 = 0
    while y < h {
        var x: i32 = 0
        while x < w {
            var weight = image_io.image_get_channel(img, x, y, 0, 1)
            if project {
                let g = image_io.image_get_channel(img, x, y, 1, 1)
                let b = image_io.image_get_channel(img, x, y, 2, 1)
                let mean = ((weight + g) + b) / 3.0 as f32
                weight = mean * lights.projection_jacobian(x, y, w, h, tangent, aspect)
            }
            mem.store_f32(values + (y as usize * w as usize + x as usize) * 4, weight)
            x = x + 1
        }
        y = y + 1
    }
    let dist = ffi.lml_alloc_zero(layout.PIECEWISE_CONSTANT2D_SIZE as i64)
    let bounds = lights.projection_extent(aspect)
    let sx = if project { 2.0 as f32 * bounds.x } else { 1.0 as f32 }
    let sy = if project { 2.0 as f32 * bounds.y } else { 1.0 as f32 }
    let built = pc2d_init_domain(dist, values, w, h, sx, sy)
    ffi.lml_free(values)
    if built == 0 {
        ffi.lml_free(dist)
        return 0
    }
    return dist
}

pub fn light_preprocess(light: usize, meshes: usize, world_bounds: rec.Bounds3f) {
    let ep_ctx: usize = mem.stack(layout.ENV_PREP_CTX_SIZE, 8)
    let ec_ctx: usize = mem.stack(layout.ENV_COMP_CTX_SIZE, 8)
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f8: usize = light + layout.PBRT_LIGHT_MESH_ID
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f11: usize = light + layout.PBRT_LIGHT_AUX
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f13: usize = light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION
    let f15: usize = light + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY
    let mn: rec.Vec3f = world_bounds.lo
    let mx: rec.Vec3f = world_bounds.hi
    let mnx: f32 = mn.x
    let mny: f32 = mn.y
    let mnz: f32 = mn.z
    let mxx: f32 = mx.x
    let mxy: f32 = mx.y
    let mxz: f32 = mx.z
    let wb_e0: bool = !(mnx <= mxx)
    let wb_e1: bool = !(mny <= mxy)
    let wb_e2: bool = !(mnz <= mxz)
    let wb_f0: f32 = mnx - mnx
    let wb_f1: f32 = mxx - mxx
    let wb_f2: f32 = mny - mny
    let wb_f3: f32 = mxy - mxy
    let wb_f4: f32 = mnz - mnz
    let wb_f5: f32 = mxz - mxz
    let nf0: bool = !(wb_f0 == 0.0 as f32)
    let nf1: bool = !(wb_f1 == 0.0 as f32)
    let nf2: bool = !(wb_f2 == 0.0 as f32)
    let nf3: bool = !(wb_f3 == 0.0 as f32)
    let nf4: bool = !(wb_f4 == 0.0 as f32)
    let nf5: bool = !(wb_f5 == 0.0 as f32)
    let we02: bool = (wb_e0 || wb_e1) || wb_e2
    let wn01: bool = nf0 || nf1
    let wn23: bool = nf2 || nf3
    let wn45: bool = nf4 || nf5
    let wb_empty: bool = we02 || ((wn01 || wn23) || wn45)
    let sum: rec.Vec3f = linalg_shims.vec3_add(mn, mx)
    let ctr0: rec.Vec3f = linalg_shims.vec3_scale(sum, 0.5 as f32)
    let diag: rec.Vec3f = linalg_shims.vec3_sub(mx, ctr0)
    let rad0: f32 = lights.bounding_radius(diag)
    let rad1: f32 = if rad0 > 0.0 as f32 { rad0 } else { 1.0 as f32 }
    let use_def_wb: bool = wb_empty || !((rad1 - rad1) == 0.0 as f32)
    let ctr: rec.Vec3f = if use_def_wb { rec.zero_vec3f() } else { ctr0 }
    let rad: f32 = if use_def_wb { 1.0 as f32 } else { rad1 }
    codec.write_vec3f(light + layout.PBRT_LIGHT_SCENE_CENTER, ctr)
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let rgb: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
    let scale: f32 = mem.load_f32(light + layout.PBRT_LIGHT_SCALE)
    let f17_l: usize = light + layout.PBRT_LIGHT_SPECTRUM_KIND
    let mode: i32 = mem.load_i32(f17_l)
    var lum: f32 = 0.0
    if mode == 2 {
        let table: usize = mem.load_usize(light + layout.PBRT_LIGHT_SPECTRUM_TABLE)
        let photometric: f32 = mem.load_f32(table + layout.PBRT_EMISSION_LUMINANCE)
        let lum_dense: f32 = photometric * scale
        lum = lum_dense
    } else {
        let rgb_space: usize = spectrum.rgb_source_space(light + layout.PBRT_LIGHT_SPECTRUM_TABLE)
        let baked_l: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(rgb_space, rgb)
        codec.write_f32x4(light + layout.PBRT_LIGHT_POLYNOMIAL, baked_l)
        mem.store_i32(f17_l, 1)
        let lum0: f32 = rgb_lum(rgb)
        let lum_rgb: f32 = (lum0 * scale) * 106.856895 as f32
        lum = lum_rgb
    }
    match kind {
        0 => {
            mem.store_f32(f15, lum * 12.566371 as f32)
            return
        }
        1 => {
            mem.store_f32(f15, lum * 6.2831855 as f32)
            return
        }
        2 => {
            mem.store_f32(f6, rad)
            mem.store_f32(f15, lum * (3.1415927 as f32 * (rad * rad)))
            return
        }
        3 => {
            let sh: usize = mem.load_usize(f13)
            var measure: f32 = 0.0
            if sh != 0 {
                let sh_area: f32 = shapes.shape_area(sh)
                mem.store_f32(f6, sh_area)
                measure = sh_area
            } else {
                var visit_ka_empty: bool = false
                let mid: i32 = mem.load_i32(f8)
                let mid_bad: bool = mid < 0
                if mid_bad || (meshes == 0) {
                    visit_ka_empty = true
                } else {
                    let mp: usize = meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                    let nt: i32 = mem.load_i32(mp + layout.PBRT_TRI_MESH_N_TRIS)
                    let face: i32 = mem.load_i32(light + layout.PBRT_LIGHT_P1)
                    if face as u32 < nt as u32 {
                        let area: f32 = shapes.tri_area(mp, face)
                        mem.store_f32(f6, area)
                        measure = area
                    } else {
                        visit_ka_empty = true
                    }
                }
                if visit_ka_empty {
                    mem.store_f32(f6, 0.0 as f32)
                    mem.store_usize(f11, 0)
                    mem.store_f32(f15, 0.0 as f32)
                    return
                }
            }
            let ts: i32 = mem.load_i32(f9)
            let ts_m: f32 = if (ts & 1) != 0 { 2.0 as f32 } else { 1.0 as f32 }
            mem.store_f32(f15, ((lum * measure) * 3.1415927 as f32) * ts_m)
            return
        }
        4 => {
            mem.store_f32(f6, rad)
            mem.store_f32(f15, lum * (39.478416 as f32 * (rad * rad)))
            return
        }
        5 => {
            mem.store_f32(f6, rad)
            let img: usize = mem.load_usize(f11)
            if img == 0 {
                return
            }
            let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
            let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
            let w_bad: bool = w <= 0
            if w_bad || (h <= 0) {
                return
            }
            let w64: i64 = w as i64
            let h64: i64 = h as i64
            let npix: i64 = w64 * h64
            let npix_bad0: bool = npix <= 0
            if npix_bad0 || (npix > 268435456) {
                return
            }
            let darr: usize = ffi.lml_alloc(npix * 4 as i64)
            let rs_b: i64 = h64 << 3
            let rm_b: i64 = h64 * 4 as i64
            let row_sums: usize = ffi.lml_alloc(rs_b)
            let row_maxs: usize = ffi.lml_alloc(rm_b)
            let da_null: bool = darr == 0
            let rs_null: bool = row_sums == 0
            let rm_null: bool = row_maxs == 0
            if (da_null || rs_null) || rm_null {
                ffi.lml_free(darr)
                ffi.lml_free(row_sums)
                ffi.lml_free(row_maxs)
                return
            }
            let ipix_p: usize = img + layout.PBRT_IMAGE_PIXELS
            let ich: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
            let ifmt: i32 = mem.load_i32(img + layout.PBRT_IMAGE_FORMAT)
            let ipix: usize = mem.load_usize(ipix_p)
            let ich_ok: bool = ich >= 3
            let idirect: bool = ich_ok && (ipix != 0)
            let ich64: i64 = ich as i64
            let is_if32: bool = ifmt == 2
            let is_if16: bool = ifmt == 1
            let fast_if32: bool = idirect && is_if32
            let emode: i32 = if fast_if32 { 2 } else { (idirect && is_if16) as i32 }
            let ethr: i32 = ffi.lml_parallel_num_threads()
            let ep0: bool = npix >= 16384
            let ep1: bool = h > 1
            let ep2: bool = ethr > 1
            let epar: bool = (ep0 && ep1) && ep2
            var ry: i64 = 0
            var dsum_d0: f64 = 0.0
            var mrgb0: f32 = 0.0
            if epar {
                mem.store_usize(ep_ctx + layout.ENV_PREP_CTX_DISTRIBUTION, darr)
                mem.store_usize(ep_ctx + layout.ENV_PREP_CTX_PIXELS, ipix)
                mem.store_usize(ep_ctx + layout.ENV_PREP_CTX_IMAGE, img)
                mem.store_usize(ep_ctx + layout.ENV_PREP_CTX_ROW_SUMS, row_sums)
                mem.store_usize(ep_ctx + layout.ENV_PREP_CTX_ROW_MAXIMA, row_maxs)
                mem.store_i64(ep_ctx + layout.ENV_PREP_CTX_WIDTH, w64)
                mem.store_i64(ep_ctx + layout.ENV_PREP_CTX_CHANNELS, ich64)
                mem.store_i32(ep_ctx + layout.ENV_PREP_CTX_MODE, emode)
                let ech0: i64 = h64 / (ethr as i64 << 2)
                let echunk: i64 = if ech0 < 1 { 1 } else { ech0 }
                ffi.lml_parallel_for(0, h64, echunk, mem.function(env_map.env_prep_worker), ep_ctx)
                ry = 0
                dsum_d0 = 0.0
                mrgb0 = 0.0 as f32
            } else {
                env_map.env_prep_rows(darr, ipix, img, row_sums, row_maxs, w64, ich64, emode, 0, h64)
                ry = 0
                dsum_d0 = 0.0
                mrgb0 = 0.0 as f32
            }
            var dsum_d: f64 = 0.0
            loop {
                let rsv: f64 = mem.load_f64(row_sums + ry as usize * 8)
                let rmv: f32 = mem.load_f32(row_maxs + ry as usize * 4)
                dsum_d = dsum_d0 + rsv
                let mrgb: f32 = env_map.fmax_z(mrgb0, rmv)
                let ry_n: i64 = ry + 1
                if !(ry_n < h64) {
                    break
                }
                ry = ry_n
                dsum_d0 = dsum_d
                mrgb0 = mrgb
            }
            ffi.lml_free(row_sums)
            let pc2_sz: i64 = layout.PIECEWISE_CONSTANT2D_SIZE as i64
            let pc2_full: usize = ffi.lml_alloc_zero_with_hugepage_hint(pc2_sz)
            if pc2_full == 0 {
                ffi.lml_free(row_maxs)
                ffi.lml_free(darr)
                mem.store_usize(f12, 0)
                mem.store_usize(f13, 0)
                return
            }
            let ok_f: i32 = pc2d_init(pc2_full, darr, w, h)
            if ok_f == 0 {
                ffi.lml_free(row_maxs)
                ffi.lml_free(pc2_full)
                ffi.lml_free(darr)
                mem.store_usize(f12, 0)
                mem.store_usize(f13, 0)
                return
            }
            pc2d_attach_rgb_pack(pc2_full, img)
            mem.store_usize(f12, pc2_full)
            let avg: f32 = (dsum_d / npix as f64) as f32
            var cy: i64 = 0
            var any_pos0: i32 = 0
            if epar {
                mem.store_usize(ec_ctx + layout.ENV_COMP_CTX_DISTRIBUTION, darr)
                mem.store_usize(ec_ctx + layout.ENV_COMP_CTX_ROW_ACTIVE, row_maxs)
                mem.store_i64(ec_ctx + layout.ENV_COMP_CTX_WIDTH, w64)
                mem.store_f32(ec_ctx + layout.ENV_COMP_CTX_AVERAGE, avg)
                let cch0_c: i64 = h64 / (ethr as i64 << 2)
                let cchunk_c: i64 = if cch0_c < 1 { 1 } else { cch0_c }
                ffi.lml_parallel_for(0, h64, cchunk_c, mem.function(env_map.env_comp_worker), ec_ctx)
                cy = 0
                any_pos0 = 0
            } else {
                env_map.env_comp_rows(darr, row_maxs, w64, avg, 0, h64)
                cy = 0
                any_pos0 = 0
            }
            var any_pos: i32 = 0
            loop {
                let cav_i: i32 = mem.load_i32(row_maxs + cy as usize * 4)
                any_pos = any_pos0 | cav_i
                let cy_n: i64 = cy + 1
                if !(cy_n < h64) {
                    break
                }
                cy = cy_n
                any_pos0 = any_pos
            }
            ffi.lml_free(row_maxs)
            if any_pos == 0 {
                var oi: i64 = 0
                loop {
                    mem.store_f32(darr + oi as usize * 4, 1.0 as f32)
                    let oi1: i64 = oi + 1
                    if !(oi1 < npix) {
                        break
                    }
                    oi = oi1
                }
            }
            let pc2_comp: usize = ffi.lml_alloc_zero_with_hugepage_hint(pc2_sz)
            if pc2_comp == 0 {
                ffi.lml_free(darr)
                mem.store_usize(f13, 0)
            } else {
                let ok_c: i32 = pc2d_init(pc2_comp, darr, w, h)
                if ok_c == 0 {
                    ffi.lml_free(pc2_comp)
                    ffi.lml_free(darr)
                    mem.store_usize(f13, 0)
                } else {
                    pc2d_attach_rgb_pack(pc2_comp, img)
                    mem.store_usize(f13, pc2_comp)
                    ffi.lml_free(darr)
                    let pf_fl: i32 = mem.load_i32(pc2_full + layout.PIECEWISE_CONSTANT2D_FLAGS)
                    let pf_pk: usize = mem.load_usize(pc2_full + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
                    let pc_fl: i32 = mem.load_i32(pc2_comp + layout.PIECEWISE_CONSTANT2D_FLAGS)
                    let pc_pk: usize = mem.load_usize(pc2_comp + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
                    let pf_b2: i32 = pf_fl & 2
                    let pc_b2: i32 = pc_fl & 2
                    let pf_ok0: bool = pf_b2 != 0
                    let pf_ok1: bool = pf_pk != 0
                    let pc_ok0: bool = pc_b2 != 0
                    let pc_ok1: bool = pc_pk != 0
                    let pf_ok: bool = pf_ok0 && pf_ok1
                    if pf_ok && (pc_ok0 && pc_ok1) {
                        let raw_pix: usize = mem.load_usize(ipix_p)
                        if raw_pix != 0 {
                            ffi.lml_free(raw_pix)
                            mem.store_usize(ipix_p, 0)
                        }
                    }
                }
            }
            let r2_i: f32 = rad * rad
            mem.store_f32(f15, (((avg * scale) * 106.856895 as f32) * 39.478416 as f32) * r2_i)
            return
        }
        6 => {
            let old = mem.load_usize(f12)
            lights.pc2d_free(old)
            ffi.lml_free(old)
            let tangent = mem.load_f32(f6)
            let aspect = mem.load_f32(light + layout.PBRT_LIGHT_P1)
            mem.store_usize(f12, direction_distribution(mem.load_usize(f11), true, tangent, aspect))
            mem.store_f32(f15, lum * 6.2831855 as f32)
            return
        }
        7 => {
            let old = mem.load_usize(f12)
            lights.pc2d_free(old)
            ffi.lml_free(old)
            mem.store_usize(f12, direction_distribution(mem.load_usize(f11), false, 1.0, 1.0))
            mem.store_f32(f15, lum * 12.566371 as f32)
            return
        }
        8 => {
            let pt_points: usize = mem.load_usize(f13)
            let pt_image: usize = mem.load_usize(f11)
            let old_pt: usize = mem.load_usize(f12)
            ffi.lml_free(old_pt)
            let pt: usize = portal_map.portal_init(pt_points, pt_image, light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT + layout.TRANSFORM_INVERSE)
            mem.store_usize(f12, pt)
            mem.store_f32(f6, rad)
            mem.store_f32(f15, lum * (12.566371 as f32 * (rad * rad)))
            return
        }
        _ => {
            return
        }
    }
}

pub fn light_phi(light: usize, lambda: rec.F32x4) -> rec.F32x4 {
    let kind: i32 = mem.load_i32(light)
    let f2: usize = light + layout.PBRT_LIGHT_RGB
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f13: usize = light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION
    let scale: f32 = mem.load_f32(light + layout.PBRT_LIGHT_SCALE)
    let p0: f32 = mem.load_f32(light + layout.PBRT_LIGHT_P0)
    let p1: f32 = mem.load_f32(light + layout.PBRT_LIGHT_P1)
    let image: usize = mem.load_usize(light + layout.PBRT_LIGHT_AUX)
    let data_value: usize = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    match kind {
        3 => {
            if image != 0 {
                let asum: rec.F32x4 = lights.area_image_phi_sum(image, lambda)
                let aphi: rec.F32x4 = lights.area_image_phi_from_sum(light, image, asum)
                return aphi
            }
        }
        5 => {
            var packed: usize = 0
            if data_value != 0 {
                let pack: usize = mem.load_usize(data_value + layout.PIECEWISE_CONSTANT2D_PACKED_PIX)
                packed = pack
            } else {
                packed = 0
            }
            let inf: rec.F32x4 = lights.image_phi(image, packed, lambda, scale, p0, 1.0 as f32, false)
            return inf
        }
        6 => {
            let projection: rec.F32x4 = lights.image_phi(image, 0, lambda, scale, p0, p1, true)
            return projection
        }
        8 => {
            let points: usize = mem.load_usize(f13)
            let pt: rec.F32x4 = portal_map.portal_phi(data_value, points, image, scale, lambda)
            return pt
        }
        _ => {
        }
    }
    let rgb: rec.Vec3f = codec.read_vec3f(f2)
    let S: rec.F32x4 = lights.light_eval_illum4(light, rgb, lambda)
    let sf: rec.F32x4 = lights.splat4(scale)
    let I: rec.F32x4 = vec.fmul_f32x4(S, sf)
    let pi: rec.F32x4 = lights.splat4(3.1415927 as f32)
    let r2: f32 = p0 * p0
    match kind {
        1 => {
            let inner: f32 = 1.0 as f32 - p1
            let cone4: rec.F32x4 = lights.splat4(inner + ((p1 - p0) * 0.5 as f32))
            return vec.fmul_f32x4(vec.fmul_f32x4(vec.fadd_f32x4(I, I), pi), cone4)
        }
        2 => {
            let radiance: rec.F32x4 = vec.fmul_f32x4(I, pi)
            let r4: rec.F32x4 = lights.splat4(r2)
            return vec.fmul_f32x4(radiance, r4)
        }
        3 => {
            let flags: i32 = mem.load_i32(f9)
            let k: f32 = if (flags & 1) != 0 { 6.2831855 as f32 } else { 3.1415927 as f32 }
            let m: rec.F32x4 = lights.splat4(k * p0)
            return vec.fmul_f32x4(I, m)
        }
        4 => {
            let u: rec.F32x4 = lights.splat4(((12.566371 as f32 * 3.1415927 as f32) * r2) * scale)
            return vec.fmul_f32x4(u, S)
        }
        7 => {
            let gn: rec.F32x4 = lights.gonio_phi(image, I)
            return gn
        }
        _ => {
            let fp: rec.F32x4 = lights.splat4(12.566371 as f32 * scale)
            return vec.fmul_f32x4(fp, S)
        }
    }
}

pub fn light_sampler_init(ls: usize, kind: i32, lights_2: usize, n_lights: i32, meshes: usize) {
    let pcnt: usize = mem.stack(4, 4)
    let tmp_lb: usize = mem.stack(layout.LIGHT_BOUNDS_SIZE, 4)
    let root_lb: usize = mem.stack(layout.LIGHT_BOUNDS_SIZE, 4)
    let phi_cache_img: usize = mem.stack(8, 8)
    let phi_cache_sum: usize = mem.stack(16, 16)
    let lb_cache_img: usize = mem.stack(8, 8)
    let lb_cache_avg: usize = mem.stack(4, 4)
    mem.store_usize(phi_cache_img, 0)
    codec.write_f32x4(phi_cache_sum, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    mem.store_usize(lb_cache_img, 0)
    mem.store_f32(lb_cache_avg, 0.0 as f32)
    let f0: usize = ls + layout.PBRT_LIGHT_SAMPLER_KIND
    let f3: usize = ls + layout.PBRT_LIGHT_SAMPLER_POWER
    let f4: usize = ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA
    let f5: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_PAIRS
    let f6: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_INDICES
    let f7: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_INFINITE
    let f8: usize = ls + layout.PBRT_LIGHT_SAMPLER_BIT_TRAILS
    let f9: usize = ls + layout.PBRT_LIGHT_SAMPLER_TRAIL_DEPTHS
    let f10: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_FLAGS
    mem.store_i32(f0, kind)
    mem.store_i32(ls + layout.PBRT_LIGHT_SAMPLER_N_LIGHTS, n_lights)
    mem.store_usize(ls + layout.PBRT_LIGHT_SAMPLER_LIGHTS, lights_2)
    mem.store_usize(f4, 0)
    mem.store_i32(f5, 0)
    mem.store_usize(f6, 0)
    mem.store_i32(f7, 0)
    mem.store_usize(f8, 0)
    mem.store_usize(f9, 0)
    mem.store_usize(f10, 0)
    codec.write_power_alias(f3, rec.zero_power_alias())
    if n_lights <= 0 {
        return
    }
    let n64: i64 = n_lights as u32 as i64
    let pb: i64 = n64 * 4 as i64
    if kind == 1 {
        let wavelengths: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
        let lambda: rec.F32x4 = wavelengths.lambda
        let pdf: rec.F32x4 = wavelengths.density
        let pmf: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb * 3)
        let thresholds: usize = pmf + n64 as usize * 4
        let aliases: usize = thresholds + n64 as usize * 4
        if pmf != 0 {
            var pi: i64 = 0
            var acc: f64 = 0.0
            var sum: f64 = 0.0
            loop {
                var visit_pl_std_phi: bool = false
                let light: usize = lights_2 + pi as usize * layout.PBRT_LIGHT_SIZE
                let pl_k: i32 = mem.load_i32(light)
                var flux: rec.F32x4 = rec.zero_f32x4()
                if pl_k == 3 {
                    let pl_img: usize = mem.load_usize(light + layout.PBRT_LIGHT_AUX)
                    if pl_img != 0 {
                        let pc_img: usize = mem.load_usize(phi_cache_img)
                        var use_sum: rec.F32x4 = rec.zero_f32x4()
                        if pl_img == pc_img {
                            let pc_sum: rec.F32x4 = codec.read_f32x4(phi_cache_sum)
                            use_sum = pc_sum
                        } else {
                            let new_sum: rec.F32x4 = lights.area_image_phi_sum(pl_img, lambda)
                            mem.store_usize(phi_cache_img, pl_img)
                            codec.write_f32x4(phi_cache_sum, new_sum)
                            use_sum = new_sum
                        }
                        let flux_img: rec.F32x4 = lights.area_image_phi_from_sum(light, pl_img, use_sum)
                        flux = flux_img
                    } else {
                        visit_pl_std_phi = true
                    }
                } else {
                    visit_pl_std_phi = true
                }
                if visit_pl_std_phi {
                    let flux_std: rec.F32x4 = light_phi(light, lambda)
                    flux = flux_std
                }
                let corrected: rec.F32x4 = spectrum.spec_safe_div(flux, pdf)
                let pw: f32 = (((corrected.x + corrected.y) + corrected.z) + corrected.w) * 0.25 as f32
                mem.store_f32(thresholds + pi as usize * 4, pw)
                sum = acc + pw as f64
                let pi1: i64 = pi + 1
                if pi1 == n64 {
                    break
                }
                pi = pi1
                acc = sum
            }
            let finite: bool = sum < mem.f64_from_bits(0x7ff0000000000000)
            if finite && (sum > 0.0) {
                let built: bool = sampling.alias_build(thresholds, aliases, n_lights, sum, pmf)
                if built {
                    let power_desc0: rec.PowerAlias = rec.PowerAlias { pmf, thresholds: 0, indices: 0, sum: 0.0 }
                    let power_desc1: rec.PowerAlias = vec.with_power_alias_1(power_desc0, thresholds)
                    let power_desc2: rec.PowerAlias = vec.with_power_alias_2(power_desc1, aliases)
                    let dist: rec.PowerAlias = vec.with_power_alias_3(power_desc2, sum)
                    codec.write_power_alias(f3, dist)
                    return
                }
            }
            ffi.lml_free(pmf)
        }
        mem.store_i32(f0, 0)
        return
    }
    let is_bvh: bool = kind == 2
    let is_ex: bool = kind == 3
    if !(is_ex || is_bvh) {
        return
    }
    let pb64: i64 = n64 << 3
    let inf_arr: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb)
    let trails: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb64)
    let depths: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb)
    let is_inf: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb)
    let lbprims: usize = ffi.lml_alloc_zero_with_hugepage_hint(n64 * layout.LB_PRIM_SIZE as i64)
    let ia_n: bool = inf_arr == 0
    let tr_n: bool = trails == 0
    let dp_n: bool = depths == 0
    let ii_n: bool = is_inf == 0
    let lp_n: bool = lbprims == 0
    let bn01: bool = ia_n || tr_n
    if (bn01 || (dp_n || ii_n)) || lp_n {
        ffi.lml_free(inf_arr)
        ffi.lml_free(trails)
        ffi.lml_free(depths)
        ffi.lml_free(is_inf)
        ffi.lml_free(lbprims)
        mem.store_i32(f0, 0)
        return
    }
    mem.store_usize(f6, inf_arr)
    mem.store_usize(f8, trails)
    mem.store_usize(f9, depths)
    mem.store_usize(f10, is_inf)
    var ci: i32 = 0
    var n_inf: i32 = 0
    var n_fin: i32 = 0
    while !(ci >= n_lights) {
        var visit_add_fin: bool = false
        let ci64: i64 = ci as i64
        let cat: i32 = lights.lbvh_compute_light_bounds(lights_2 + ci64 as usize * layout.PBRT_LIGHT_SIZE, meshes, tmp_lb, lb_cache_img, lb_cache_avg)
        var n_inf_n: i32 = 0
        var n_fin_n: i32 = 0
        if is_ex && (cat == 2) {
            codec.write_light_bounds(tmp_lb, rec.zero_light_bounds())
            visit_add_fin = true
        } else {
            match cat {
                0 => {
                    mem.store_i32(inf_arr + n_inf as i64 as usize * 4, ci)
                    mem.store_i32(is_inf + ci64 as usize * 4, 1)
                    let n_inf1: i32 = n_inf + 1
                    n_inf_n = n_inf1
                    n_fin_n = n_fin
                }
                1 => {
                    visit_add_fin = true
                }
                _ => {
                    mem.store_i32(is_inf + ci64 as usize * 4, 2)
                    mem.store_i32(depths + ci64 as usize * 4, -1)
                    n_inf_n = n_inf
                    n_fin_n = n_fin
                }
            }
        }
        if visit_add_fin {
            let dst_p: usize = lbprims + n_fin as i64 as usize * layout.LB_PRIM_SIZE
            let lb_v: rec.LightBounds = codec.read_light_bounds(tmp_lb)
            mem.store_i32(dst_p + layout.LB_PRIM_INDEX, ci)
            codec.write_light_bounds(dst_p + layout.LB_PRIM_BOUNDS, lb_v)
            mem.store_i32(is_inf + ci64 as usize * 4, 0)
            let n_fin1: i32 = n_fin + 1
            n_inf_n = n_inf
            n_fin_n = n_fin1
        }
        let ci1: i32 = ci + 1
        ci = ci1
        n_inf = n_inf_n
        n_fin = n_fin_n
    }
    mem.store_i32(f7, n_inf)
    if is_ex {
        ffi.lml_free(trails)
        ffi.lml_free(depths)
        mem.store_usize(f9, 0)
        mem.store_usize(f8, lbprims)
        mem.store_i32(f5, n_fin)
        return
    }
    if n_fin > 0 {
        let is_single: bool = n_fin == 1
        let pbytes0: i64 = (if is_single { 1 } else { n_fin - 1 }) as i64 * layout.LIGHT_SIBLING_PAIR_SIZE as i64
        let pbytes: i64 = pbytes0 + 64
        let bdata: usize = ffi.lml_alloc_zero(layout.LIGHT_BVH_DATA_SIZE as i64)
        let pairs_raw: usize = ffi.lml_alloc_zero_with_hugepage_hint(pbytes)
        let bd_n: bool = bdata == 0
        if bd_n || (pairs_raw == 0) {
            ffi.lml_free(bdata)
            ffi.lml_free(pairs_raw)
            mem.store_i32(f0, 0)
        } else {
            let pairs: usize = ((pairs_raw as i64 + 63) & - 64) as usize
            let bd2: usize = bdata + layout.LIGHT_BVH_DATA_N_PAIRS
            let bd3: usize = bdata + layout.LIGHT_BVH_DATA_SINGLE_LIGHT_ID
            mem.store_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS, pairs)
            mem.store_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS_RAW, pairs_raw)
            if is_single {
                let sl_id: i32 = mem.load_i32(lbprims + layout.LB_PRIM_INDEX)
                let sl_lb: rec.LightBounds = codec.read_light_bounds(lbprims + layout.LB_PRIM_BOUNDS)
                let sl_compact: rec.LightBounds = lights.lb_compact(sl_lb, sl_lb.bounds)
                let sl_emp: rec.LightBounds = lights.lb_empty()
                lights.lb_fill_sibling_pair(pairs, sl_compact, sl_emp, sl_id ^ - 1, 0)
                let sl64: i64 = sl_id as i64
                mem.store_i64(trails + sl64 as usize * 8, 0)
                mem.store_i32(depths + sl64 as usize * 4, 0)
                mem.store_i32(bd2, 1)
                mem.store_i32(bd3, sl_id)
                mem.store_usize(f4, bdata)
                mem.store_i32(f5, 1)
            } else {
                let empty_global: rec.Bounds3f = linalg_shims.bounds3_empty()
                var ai: i32 = 0
                var box: rec.Bounds3f = empty_global
                var all_value: rec.Bounds3f = rec.zero_bounds3f()
                loop {
                    let ap: usize = lbprims + ai as usize * layout.LB_PRIM_SIZE + layout.LB_PRIM_BOUNDS + layout.LIGHT_BOUNDS_BOUNDS
                    let finite_box: rec.Bounds3f = codec.read_bounds3f(ap)
                    all_value = linalg_shims.bounds3_union_box(box, finite_box)
                    let next_ai: i32 = ai + 1
                    if next_ai == n_fin {
                        break
                    }
                    ai = next_ai
                    box = all_value
                }
                mem.store_i32(pcnt, 0)
                lights.lbvh_build_rec(lbprims, 0, n_fin, pairs, pcnt, trails, depths, 0, 0, root_lb, all_value)
                let nc: i32 = mem.load_i32(pcnt)
                mem.store_i32(bd2, nc)
                mem.store_i32(bd3, -1)
                mem.store_usize(f4, bdata)
                mem.store_i32(f5, nc)
            }
        }
    }
    ffi.lml_free(lbprims)
}

pub fn light_sampler_free(ls: usize) {
    let f3: usize = ls + layout.PBRT_LIGHT_SAMPLER_POWER
    let f4: usize = ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA
    let f5: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_PAIRS
    let f6: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_INDICES
    let f7: usize = ls + layout.PBRT_LIGHT_SAMPLER_N_INFINITE
    let f8: usize = ls + layout.PBRT_LIGHT_SAMPLER_BIT_TRAILS
    let f9: usize = ls + layout.PBRT_LIGHT_SAMPLER_TRAIL_DEPTHS
    let f10: usize = ls + layout.PBRT_LIGHT_SAMPLER_INFINITE_FLAGS
    let pmf: usize = mem.load_usize(f3)
    ffi.lml_free(pmf)
    codec.write_power_alias(f3, rec.zero_power_alias())
    let bdata: usize = mem.load_usize(f4)
    if bdata != 0 {
        let pr: usize = mem.load_usize(bdata + layout.LIGHT_BVH_DATA_PAIRS_RAW)
        ffi.lml_free(pr)
        ffi.lml_free(bdata)
        mem.store_usize(f4, 0)
        mem.store_i32(f5, 0)
    }
    let p6: usize = mem.load_usize(f6)
    let p8: usize = mem.load_usize(f8)
    let p9: usize = mem.load_usize(f9)
    let p10: usize = mem.load_usize(f10)
    ffi.lml_free(p6)
    ffi.lml_free(p8)
    ffi.lml_free(p9)
    ffi.lml_free(p10)
    mem.store_usize(f6, 0)
    mem.store_i32(f7, 0)
    mem.store_usize(f8, 0)
    mem.store_usize(f9, 0)
    mem.store_usize(f10, 0)
}
