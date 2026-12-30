use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.animated
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use render.bxdf
use render.film_camera
use std.native as mem
use tables.storage as data

fn rho(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, tri: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, derivs: rec.TextureDiffs, wo: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    var i: i64 = 0
    var sum: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var total: rec.F32x4 = rec.zero_f32x4()
    loop {
        let uc: f32 = mem.load_f32(data.uc_rho() + i as usize * 4)
        let u: rec.Vec2f = codec.read_vec2f(data.u_rho() + i as usize * layout.VEC2F_SIZE)
        let sample: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, textures, p, tri, ns, dpdu, uv, derivs, wo, uc, u, lams, 0, 0)
        let pdf: f32 = sample.pdf
        let valid: bool = sample.flags != 0
        if valid && (pdf > 0.0 as f32) {
            let cos0: f32 = linalg_shims.vec3_dot(ns, sample.wi)
            let cos: f32 = ffi.fabs_f32(cos0)
            let c1: rec.F32x4 = rec.F32x4 { x: cos, y: 0.0, z: 0.0, w: 0.0 }
            let cs: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(c1, rec.zero_f32x4())
            let p1: rec.F32x4 = rec.F32x4 { x: pdf, y: 0.0, z: 0.0, w: 0.0 }
            let ps: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(p1, rec.zero_f32x4())
            let more: rec.F32x4 = vec.fadd_f32x4(sum, vec.fdiv_f32x4(vec.fmul_f32x4(sample.f, cs), ps))
            total = more
        } else {
            total = sum
        }
        let next: i64 = i + 1
        if next == 16 {
            break
        }
        i = next
        sum = total
    }
    let value: rec.F32x4 = vec.fmul_f32x4(total, rec.F32x4 { x: 0.0625 as f32, y: 0.0625 as f32, z: 0.0625 as f32, w: 0.0625 as f32 })
    return value
}

// Ray differential origins already lie in the tangent plane after projection.
pub fn visible_capture(visible: usize, film: usize, cam: usize, time: f32, si: usize, diff: usize, projected: bool, mats: usize, id: i32, textures: usize, uvd: rec.TextureDiffs, lams: rec.F32x4) {
    let normal_mat: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let s: rec.SurfaceInteraction = codec.read_surface_interaction(si)
    let p: rec.Vec3f = s.p
    let wo: rec.Vec3f = s.wo
    let ns: rec.Vec3f = s.shading_normal
    let uv: rec.Vec2f = s.uv
    let albedo: rec.F32x4 = rho(mats, id, textures, p, s.face, ns, s.shading_dpdu, uv, uvd, wo, lams)
    let n0: rec.Vec3f = linalg_shims.vec3_face_forward(s.normal, wo)
    let ns0: rec.Vec3f = linalg_shims.vec3_face_forward(ns, wo)
    var dx: rec.Vec3f = rec.zero_vec3f()
    var dy: rec.Vec3f = rec.zero_vec3f()
    if projected {
        let rx: rec.Vec3f = codec.read_vec3f(diff)
        let ry: rec.Vec3f = codec.read_vec3f(diff + layout.PBRT_RAY_DIFF_RY_ORIGIN)
        let dx0: rec.Vec3f = linalg_shims.vec3_sub(rx, p)
        let dy0: rec.Vec3f = linalg_shims.vec3_sub(ry, p)
        dx = dx0
        dy = dy0
    } else {
        dx = rec.zero_vec3f()
        dy = rec.zero_vec3f()
    }
    let flags: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    var pos: rec.Vec3f = rec.zero_vec3f()
    var normal: rec.Vec3f = rec.zero_vec3f()
    var shading: rec.Vec3f = rec.zero_vec3f()
    var x: rec.Vec3f = rec.zero_vec3f()
    var y: rec.Vec3f = rec.zero_vec3f()
    if (flags & 512) != 0 {
        let world = animated.world_frame(cam)
        if world == 0 {
            let origin = codec.read_vec3f(cam + layout.PBRT_CAMERA_RENDER_ORIGIN)
            pos = linalg_shims.vec3_add(p, origin)
            normal = n0
            shading = ns0
            x = dx
            y = dy
        } else {
            // The world frame stays fixed even as the camera moves.
            pos = linalg_shims.mat4_apply_point(world, p)
            normal = linalg_shims.xform_apply_normal(world, n0)
            shading = linalg_shims.xform_apply_normal(world, ns0)
            x = linalg_shims.mat4_apply_vec(world, dx)
            y = linalg_shims.mat4_apply_vec(world, dy)
        }
    } else {
        let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
        let xf = animated.transform_at(cam, time, frame)
        let inv = xf + layout.TRANSFORM_INVERSE
        linalg_shims.mat4_transpose(xf, normal_mat)
        let cp: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(inv, p)
        let cn: rec.Vec3f = linalg_shims.mat4_apply_vec(normal_mat, n0)
        let cns: rec.Vec3f = linalg_shims.mat4_apply_vec(normal_mat, ns0)
        let cx: rec.Vec3f = linalg_shims.mat4_apply_vec(inv, dx)
        let cy: rec.Vec3f = linalg_shims.mat4_apply_vec(inv, dy)
        pos = cp
        normal = cn
        shading = cns
        x = cx
        y = cy
    }
    mem.store_i32(visible, 1)
    codec.write_vec3f(visible + layout.VISIBLE_GEOMETRY, pos)
    mem.store_f32(visible + layout.VISIBLE_GEOMETRY + 12, x.z)
    mem.store_f32(visible + layout.VISIBLE_GEOMETRY + 16, y.z)
    codec.write_vec3f(visible + layout.VISIBLE_GEOMETRY + 20, normal)
    codec.write_vec3f(visible + layout.VISIBLE_GEOMETRY + 32, shading)
    codec.write_vec2f(visible + layout.VISIBLE_GEOMETRY + 44, uv)
    codec.write_f32x4(visible + layout.VISIBLE_RHO, albedo)
}

// Tile-local Welford statistics use the unclipped-by-filter sensor value,
// not the final output-space RGB or a photon contribution.
pub fn gbuffer_add(film: usize, visible: usize, x: i32, y: i32, lut: usize, L: rec.F32x4, swl: rec.SampledWavelengths, weight: f32, ir: f32, mc: f32) {
    let flag: i32 = mem.load_i32(visible)
    let hit: bool = flag != 0
    let aux: usize = mem.load_usize(film + layout.PBRT_FILM_AUX)
    if !(hit && (aux != 0)) {
        return
    }
    let width: i32 = mem.load_i32(film)
    let p: usize = aux + ((width * y) + x) as usize * layout.G_PIXEL_SIZE
    let w: f64 = mem.load_f64(p)
    mem.store_f64(p, w + weight as f64)
    let address: usize = p + layout.G_PIXEL_SAMPLES
    let old_n: i64 = mem.load_i64(address)
    let n: i64 = old_n + 1
    mem.store_i64(address, n)
    let nf: f32 = n as u64 as f32
    let cs0: usize = mem.load_usize(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE)
    let is_null: bool = cs0 == 0
    let default: usize = spectrum.colorspace_srgb()
    let cs: usize = if is_null { default } else { cs0 }
    let lut471: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let ill: rec.F32x4 = spectrum.densely_sampled_eval4(lut471, swl.lambda)
    let rho_2: rec.F32x4 = codec.read_f32x4(visible + layout.VISIBLE_RHO)
    let xyz: rec.Vec3f = spectrum.swl_to_xyz(vec.fmul_f32x4(rho_2, ill), swl)
    let rgb: rec.Vec3f = linalg_shims.mat3_mul_vec3(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, xyz)
    let rgb0: rec.F32x3 = rec.F32x3 { x: rgb.x, y: 0.0, z: 0.0 }
    let rgb1: rec.F32x3 = vec.with_f32x3_1(rgb0, rgb.y)
    let color: rec.F32x3 = vec.with_f32x3_2(rgb1, rgb.z)
    let sensor: rec.F64x4 = film_camera.film_accum_sample(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, lut, L, swl, 1.0 as f32, ir, mc)
    var c: i32 = 0
    var i: i32 = 0
    loop {
        let ad: usize = p + layout.G_PIXEL_ALBEDO + c as usize * 8
        let mp: usize = p + layout.G_PIXEL_MEAN + c as usize * 4
        let sp: usize = p + layout.G_PIXEL_S + c as usize * 4
        let prev: f64 = mem.load_f64(ad)
        mem.store_f64(ad, prev + (vec.at_f32x3(color, c as i32) * weight) as f64)
        let v: f32 = vec.at_f64x4(sensor, c as i32) as f32
        let m0: f32 = mem.load_f32(mp)
        let s0: f32 = mem.load_f32(sp)
        let d: f32 = v - m0
        let m: f32 = m0 + (d / nf)
        let s: f32 = s0 + (d * (v - m))
        mem.store_f32(mp, m)
        mem.store_f32(sp, s)
        let cn: i32 = c + 1
        if cn == 3 {
            i = 0
            break
        }
        c = cn
    }
    loop {
        let dst: usize = p + layout.G_PIXEL_GEOMETRY + i as usize * 4
        let f: f32 = mem.load_f32(visible + layout.VISIBLE_GEOMETRY + i as usize * 4)
        let before: f32 = mem.load_f32(dst)
        mem.store_f32(dst, before + (weight * f))
        let j: i32 = i + 1
        if j == 13 {
            break
        }
        i = j
    }
}
