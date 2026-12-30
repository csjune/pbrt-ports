use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use render.materials
use render.procedural
use std.native as mem

// RGB-to-spectrum reconstruction is nonlinear. Resolve a child's own source
// color space before interpolation, including nested checker/mix/scale DAGs.
fn child_albedo(texs: usize, parent: i32, id: i32, space: usize, fallback: rec.Vec3f, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32, lams: rec.F32x4) -> rec.F32x4 {
    if !(id as u32 < parent as u32) {
        let color: rec.F32x4 = materials.albedo_in_space(space, fallback, lams)
        return color
    }
    let slot: usize = texs + id as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_RGB_SPACE
    let cs: usize = spectrum.rgb_source_space(slot)
    let r: rec.F32x4 = texture_albedo(texs, id, cs, fallback, p, n, uv, footprint, face_idx, lams)
    return r
}

fn weighted(c: rec.F32x4, w: f32) -> rec.F32x4 {
    return vec.fmul_f32x4(c, rec.F32x4 { x: w, y: w, z: w, w })
}

pub fn texture_albedo(texs: usize, tid: i32, space: usize, fallback: rec.Vec3f, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32, lams: rec.F32x4) -> rec.F32x4 {
    let have: bool = texs != 0
    var color: rec.Vec3f = rec.zero_vec3f()
    if have && (tid >= 0) {
        let tp: usize = texs + tid as usize * layout.PBRT_TEXTURE_SIZE
        let kind: i32 = mem.load_i32(tp)
        if kind == 13 {
            return spectrum.curve_sample(mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA), lams)
        }
        if (kind - 2) as u32 <= 3 as u32 || kind == 10 || kind == 11 {
            let d: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA)
            if d != 0 {
                let a: i32 = mem.load_i32(d)
                let b: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                let a0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                let b0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                var w: f32 = 0.0
                match kind {
                    2 => {
                        let coord = procedural.proc_coordinates(tp, d, p, uv, footprint)
                        let weights = procedural.bilerp_weights(coord)
                        let v10 = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V10)
                        let v11 = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V11)
                        let id10 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_C)
                        let id11 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM)
                        let s00 = weighted(child_albedo(texs, tid, a, space, a0, p, n, uv, footprint, face_idx, lams), weights.x)
                        let s10 = weighted(child_albedo(texs, tid, id10, space, v10, p, n, uv, footprint, face_idx, lams), weights.y)
                        let s01 = weighted(child_albedo(texs, tid, b, space, b0, p, n, uv, footprint, face_idx, lams), weights.z)
                        let s11 = weighted(child_albedo(texs, tid, id11, space, v11, p, n, uv, footprint, face_idx, lams), weights.w)
                        let top = vec.fadd_f32x4(s00, s10)
                        return vec.fadd_f32x4(vec.fadd_f32x4(top, s01), s11)
                    }
                    10 => {
                        let st = procedural.proc_coordinates(tp, d, p, uv, footprint)
                        if procedural.inside_dot(st) {
                            return child_albedo(texs, tid, a, space, a0, p, n, uv, footprint, face_idx, lams)
                        }
                        return child_albedo(texs, tid, b, space, b0, p, n, uv, footprint, face_idx, lams)
                    }
                    11 => {
                        let amount = procedural.direction_weight(d, n, footprint)
                        let va = child_albedo(texs, tid, a, space, a0, p, n, uv, footprint, face_idx, lams)
                        let vb = child_albedo(texs, tid, b, space, b0, p, n, uv, footprint, face_idx, lams)
                        let first = weighted(va, amount)
                        return vec.fadd_f32x4(first, weighted(vb, 1.0 as f32 - amount))
                    }
                    4 => {
                        let k: f32 = procedural.eval_child_float(texs, b, b0.x, p, n, uv, footprint, face_idx, tid)
                        let invert = procedural.scale_inverts(d)
                        if k == 0.0 && !invert {
                            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                        }
                        if a as u32 < tid as u32 {
                            let child_ptr: usize = texs + a as usize * layout.PBRT_TEXTURE_SIZE
                            let child_kind: i32 = mem.load_i32(child_ptr)
                            if child_kind == 1 {
                                var visit_scale_rgb: bool = false
                                if b as u32 < tid as u32 {
                                    let factor_type: i32 = mem.load_i32(texs + b as usize * layout.PBRT_TEXTURE_SIZE)
                                    if factor_type == 0 {
                                        visit_scale_rgb = true
                                    }
                                } else {
                                    visit_scale_rgb = true
                                }
                                if visit_scale_rgb {
                                    let image_space: usize = spectrum.rgb_source_space(child_ptr + layout.PBRT_TEXTURE_RGB_SPACE)
                                    let raw: rec.Vec3f = procedural.proc_tex_eval_rec(texs, a, p, n, uv, footprint, face_idx)
                                    let scaled_rgb = procedural.finish_scale(linalg_shims.vec3_scale(raw, k), invert)
                                    let image_spec: rec.F32x4 = materials.albedo_in_space(image_space, scaled_rgb, lams)
                                    return image_spec
                                }
                            }
                        }
                        let base: rec.F32x4 = child_albedo(texs, tid, a, space, a0, p, n, uv, footprint, face_idx, lams)
                        let k0: rec.F32x4 = rec.F32x4 { x: k, y: 0.0, z: 0.0, w: 0.0 }
                        let k4: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(k0, rec.zero_f32x4())
                        return vec.fmul_f32x4(k4, base)
                    }
                    5 => {
                        let c: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_C)
                        let c0: f32 = mem.load_f32(d + layout.PBRT_PROC_TEX_DATA_P0)
                        let amount: f32 = procedural.eval_child_float(texs, c, c0, p, n, uv, footprint, face_idx, tid)
                        w = amount
                    }
                    _ => {
                        let weight: f32 = procedural.checker_weight(tp, d, p, uv, footprint)
                        w = weight
                    }
                }
                var first: rec.F32x4 = rec.zero_f32x4()
                if w == 1.0 as f32 {
                    first = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                } else {
                    let ca: rec.F32x4 = child_albedo(texs, tid, a, space, a0, p, n, uv, footprint, face_idx, lams)
                    if w == 0.0 as f32 {
                        return ca
                    }
                    first = ca
                }
                let cb: rec.F32x4 = child_albedo(texs, tid, b, space, b0, p, n, uv, footprint, face_idx, lams)
                let w0: rec.F32x4 = rec.F32x4 { x: w, y: 0.0, z: 0.0, w: 0.0 }
                let w4: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(w0, rec.zero_f32x4())
                let inv: rec.F32x4 = vec.fsub_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, w4)
                let x: rec.F32x4 = vec.fmul_f32x4(inv, first)
                return vec.fadd_f32x4(x, vec.fmul_f32x4(w4, cb))
            }
        }
        let rgb: rec.Vec3f = procedural.proc_tex_eval_rec(texs, tid, p, n, uv, footprint, face_idx)
        if kind == 9 {
            return materials.albedo_in_space(spectrum.colorspace_srgb(), rgb, lams)
        }
        color = rgb
    } else {
        color = fallback
    }
    let spec: rec.F32x4 = materials.albedo_in_space(space, color, lams)
    return spec
}
