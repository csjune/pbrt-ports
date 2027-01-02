use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use common.image_output
use integrators.diffuse
use integrators.path as path_integrator
use formats.image
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bvh
use render.bxdf
use render.env_map
use render.film_aux
use render.film_camera
use render.light_setup
use render.lights
use render.portal
use render.materials
use render.media
use render.realistic_cam
use render.ray_interaction
use runtime.args_log
use scene.scene
use std.native as mem

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn bdpt_compute_splat_scale(sc: usize, continuous: bool) -> f32 {
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let fw: i32 = mem.load_i32(film)
    let fh: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let cw: i32 = x1 - x0
    let ch: i32 = y1 - y0
    let fa: f32 = fw as f32 * fh as f32
    var ca = (cw as i64 * ch as i64) as f32
    if continuous {
        let bounds = film_camera.film_sample_bounds(film)
        ca = (bounds.z - bounds.x) * (bounds.w - bounds.y)
    }
    let ca_ok: bool = ca > 0.0 as f32
    let splat_sc: f32 = if ca_ok { fa / ca } else { 1.0 as f32 }
    return splat_sc
}

// Veach shading-normal non-symmetry correction factor for TransportMode::Importance (D3-M1)
fn bdpt_correct_shading_normal(ng: rec.Vec3f, ns: rec.Vec3f, wo: rec.Vec3f, wi: rec.Vec3f, mode: i32) -> f32 {
    if mode == 0 {
        return 1.0 as f32
    }
    let wo_ns: f32 = linalg_shims.abs_dot_normal(wo, ns)
    let wi_ng: f32 = linalg_shims.abs_dot_normal(wi, ng)
    let wo_ng: f32 = linalg_shims.abs_dot_normal(wo, ng)
    let wi_ns: f32 = linalg_shims.abs_dot_normal(wi, ns)
    let den: f32 = wo_ng * wi_ns
    if !(den > 0.0 as f32) {
        return 0.0 as f32
    }
    let q: f32 = (wo_ns * wi_ng) / den
    let r: f32 = if (q - q) == 0.0 as f32 { q } else { 0.0 as f32 }
    return r
}

pub fn mat_is_delta(mats: usize, mat_id: i32) -> i32 {
    let r: i32 = bxdf.mat_is_pure_delta(mats, 2147483647, mat_id)
    return r
}

fn bsdf_f_mode(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F32x4, mode: i32) -> rec.F32x4 {
    let p0: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let r: rec.F32x4 = bxdf.bsdf_f_full(mats, mat_id, textures, p0, 0, ns, dpdu, uv, wo, wi, lams, mode)
    return r
}

fn bsdf_sample_mode(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32) -> rec.BSDFSample {
    let p0: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let bs: rec.BSDFSample = bxdf.bsdf_sample_full(mats, mat_id, textures, p0, 0, ns, dpdu, uv, wo, uc, u, lams, mode)
    return bs
}

// We, PDF_We and SampleWi must agree on the same shutter transform, crop
// and filter support, including all raster preimages on spherical seams.
fn no_camera_sample() -> realistic_cam.CameraEvaluation {
    return realistic_cam.CameraEvaluation { weight: 0.0, position_pdf: 0.0, direction_pdf: 0.0, raster: rec.zero_vec2f() }
}

fn camera_inside(bounds: rec.F32x4, p: rec.Vec2f) -> bool {
    return p.x >= bounds.x && p.x <= bounds.z && p.y >= bounds.y && p.y <= bounds.w
}

fn camera_max_abs(v: rec.Vec3f) -> f32 {
    return ffi.maxnum_f32(ffi.fabs_f32(v.x), ffi.maxnum_f32(ffi.fabs_f32(v.y), ffi.fabs_f32(v.z)))
}

fn camera_direction(v: rec.Vec3f) -> rec.Vec3f {
    let d2 = linalg_shims.vec3_len_sq(v)
    if d2 < 1.1754943508222875e-38 || !(d2 < mem.f32_from_bits(0x7f800000)) {
        let scale = camera_max_abs(v)
        if !(scale > 0.0) {
            return rec.zero_vec3f()
        }
        return linalg_shims.vec3_normalize(linalg_shims.vec3_make(v.x / scale, v.y / scale, v.z / scale))
    }
    return linalg_shims.vec3_normalize(v)
}

fn camera_lens_area(radius: f32) -> f32 {
    if radius == 0.0 {
        return 1.0
    }
    return 3.141592653589793 as f32 * (radius * radius)
}

fn projective_eval(cam: usize, frame: usize, bounds: rec.F32x4, ro: rec.Vec3f, rd: rec.Vec3f) -> realistic_cam.CameraEvaluation {
    let inverse = frame + layout.TRANSFORM_INVERSE
    let perspective = mem.load_i32(cam + layout.PBRT_CAMERA_KIND) == 0
    let x0 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let x1 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let y0 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let y1 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let radius = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let focus = mem.load_f32(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE)
    let w = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X) as f32
    let h = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y) as f32
    let inv_x = 1.0 as f32 / (x1 - x0)
    let inv_y = 1.0 as f32 / (y1 - y0)
    let mx = w * inv_x
    let my = -h * inv_y
    let tx = w * (inv_x * -x0)
    let ty = -h * (inv_y * -y1)
    var p = rec.zero_vec3f()
    var pos: f32 = 0.0
    var dir: f32 = 0.0
    var weight: f32 = 0.0
    var raster = rec.zero_vec2f()
    if perspective {
        // A cone through one corner can reject valid shifted windows and lenses.
        let forward = linalg_shims.mat4_apply_vec(frame, linalg_shims.vec3_make(0.0, 0.0, 1.0))
        let c = linalg_shims.vec3_dot(rd, forward)
        if !(c > 0.0) {
            return no_camera_sample()
        }
        let distance = (if radius > 0.0 { focus } else { 1.0 as f32 }) / c
        if !((distance - distance) == 0.0) {
            return no_camera_sample()
        }
        let target = linalg_shims.vec3_add(ro, linalg_shims.vec3_scale(rd, distance))
        p = linalg_shims.mat4_apply_inverse_point(inverse, target)
        let th = mem.load_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
        let lo = film_camera.perspective_raster_point(th, x0, x1, y0, y1, w, h, 0.0, 0.0, 0)
        let hi = film_camera.perspective_raster_point(th, x0, x1, y0, y1, w, h, w, h, 0)
        let area = ffi.fabs_f32((hi.x / hi.z - lo.x / lo.z) * (hi.y / hi.z - lo.y / lo.z))
        let aperture = camera_lens_area(radius)
        let c2 = c * c
        pos = 1.0 / aperture
        dir = 1.0 / (area * (c2 * c))
        weight = 1.0 / (area * aperture * (c2 * c2))
        let projection = 1.0 as f32 / th
        raster = rec.Vec2f { x: ((mx * projection) * p.x + tx * p.z) / p.z, y: ((my * projection) * p.y + ty * p.z) / p.z }
    } else {
        // EvaluateRay applies the inverse matrix as a forward transform.
        let o = linalg_shims.mat4_apply_point(inverse, ro)
        let d = camera_direction(linalg_shims.mat4_apply_vec(inverse, rd))
        let tol = float_bits.gamma(32) * ffi.maxnum_f32(1.0, camera_max_abs(ro))
        let area = ffi.fabs_f32((x1 - x0) * (y1 - y0))
        if ffi.fabs_f32(o.z) > tol || !(area > 0.0) {
            return no_camera_sample()
        }
        if radius <= 0.0 {
            if !(d.z > 0.0) || ffi.fabs_f32(d.x) > float_bits.gamma(32) || ffi.fabs_f32(d.y) > float_bits.gamma(32) {
                return no_camera_sample()
            }
            p = o
            pos = 1.0 / area
            dir = 1.0
            weight = pos
        } else {
            let aperture = radius + tol
            if !(d.z * focus > 0.0) || o.x * o.x + o.y * o.y > aperture * aperture {
                return no_camera_sample()
            }
            let distance = (focus - o.z) / d.z
            if !((distance - distance) == 0.0) {
                return no_camera_sample()
            }
            p = linalg_shims.vec3_add(o, linalg_shims.vec3_scale(d, distance))
            let c = ffi.fabs_f32(d.z)
            let f = focus / c
            pos = 1.0 / camera_lens_area(radius)
            dir = (f * f) / (area * c)
            weight = pos * dir / c
        }
        raster = rec.Vec2f { x: mx * p.x + tx, y: my * p.y + ty }
    }
    if !camera_inside(bounds, raster) || !(weight > 0.0 && dir > 0.0 && weight - weight == 0.0 && dir - dir == 0.0) {
        return realistic_cam.CameraEvaluation { weight: 0.0, position_pdf: 0.0, direction_pdf: 0.0, raster }
    }
    return realistic_cam.CameraEvaluation { weight, position_pdf: pos, direction_pdf: dir, raster }
}

fn spherical_raster(p: rec.Vec2f, w: f32, h: f32, bounds: rec.F32x4, latlong: bool, u: f32, pdf: f32) -> realistic_cam.CameraEvaluation {
    let dx = ffi.maxnum_f32(-bounds.x, bounds.z - w)
    let dy = ffi.maxnum_f32(-bounds.y, bounds.w - h)
    if camera_inside(bounds, p) && (dx <= 0.0 || (p.x > dx && p.x < w - dx)) && (dy <= 0.0 || (p.y > dy && p.y < h - dy)) {
        return realistic_cam.CameraEvaluation { weight: pdf, position_pdf: 1.0, direction_pdf: pdf, raster: p }
    }
    // The lattice periods are one or two image widths, and two heights.
    // Store each family's first raster coordinate, row width and total size.
    let groups = mem.stack(64, 32)
    let n: i32 = if latlong { 2 } else { 4 }
    let xp = if latlong { w } else { 2.0 as f32 * w }
    let yp = 2.0 as f32 * h
    var i: i32 = 0
    var total: f32 = 0.0
    while i < n {
        var q = p
        if i == 1 {
            q = if latlong { rec.Vec2f { x: p.x + w / 2.0, y: -p.y } } else { rec.Vec2f { x: -p.x, y: h - p.y } }
        } else if i == 2 {
            q = rec.Vec2f { x: w - p.x, y: -p.y }
        } else if i == 3 {
            q = rec.Vec2f { x: p.x + w, y: p.y + h }
        }
        let x = q.x + xp * ffi.ceil_f32((bounds.x - q.x) / xp)
        let y = q.y + yp * ffi.ceil_f32((bounds.y - q.y) / yp)
        let nx = ffi.floor_f32((bounds.z - x) / xp) + 1.0
        let ny = ffi.floor_f32((bounds.w - y) / yp) + 1.0
        var count = nx * ny
        var j: i32 = 0
        while j < i {
            let prev = codec.read_f32x4(groups + j as usize * layout.BOUNDS2F_SIZE)
            if prev.x == x && prev.y == y {
                count = 0.0
            }
            j = j + 1
        }
        codec.write_f32x4(groups + i as usize * layout.BOUNDS2F_SIZE, rec.F32x4 { x, y, z: nx, w: count })
        total = total + count
        i = i + 1
    }
    let density = total * pdf
    if !(density > 0.0 && density - density == 0.0) {
        return no_camera_sample()
    }
    var index = ffi.minnum_f32(ffi.floor_f32(u * total), total - 1.0)
    i = 0
    while i < n {
        let row = codec.read_f32x4(groups + i as usize * layout.BOUNDS2F_SIZE)
        if index < row.w {
            let y = ffi.floor_f32(index / row.z)
            let x = index - y * row.z
            let raster = rec.Vec2f { x: row.x + x * xp, y: row.y + y * yp }
            return realistic_cam.CameraEvaluation { weight: density, position_pdf: 1.0, direction_pdf: density, raster }
        }
        index = index - row.w
        i = i + 1
    }
    return no_camera_sample()
}

fn spherical_eval(cam: usize, frame: usize, bounds: rec.F32x4, ro: rec.Vec3f, rd: rec.Vec3f, u: f32) -> realistic_cam.CameraEvaluation {
    let inverse = frame + layout.TRANSFORM_INVERSE
    let o = linalg_shims.mat4_apply_point(inverse, ro)
    if camera_max_abs(o) > float_bits.gamma(32) * ffi.maxnum_f32(1.0, camera_max_abs(ro)) {
        return no_camera_sample()
    }
    let d = camera_direction(linalg_shims.mat4_apply_vec(inverse, rd))
    if linalg_shims.vec3_len_sq(d) == 0.0 {
        return no_camera_sample()
    }
    let x = ffi.fabs_f32(d.x)
    let y = ffi.fabs_f32(d.z)
    let hi = ffi.maxnum_f32(x, y)
    let lo = ffi.minnum_f32(x, y)
    let ratio = if hi == 0.0 { 0.0 as f32 } else { lo / hi }
    let st = hi * ffi.sqrt_f32(1.0 + ratio * ratio)
    let pi: f32 = 3.141592653589793
    let latlong = mem.load_f32(cam + layout.PBRT_CAMERA_FOV) < 0.0
    var ux: f32 = 0.0
    var uy: f32 = 0.0
    var pdf: f32 = 0.0
    if latlong {
        if st == 0.0 {
            return no_camera_sample()
        }
        let phi = ffi.lml_atan2f(d.z, d.x)
        ux = (if phi < 0.0 { phi + 2.0 * pi } else { phi }) / (2.0 * pi)
        uy = ffi.lml_atan2f(st, d.y) / pi
        pdf = 1.0 / (2.0 * (pi * pi) * st)
    } else {
        // Stable at the poles even when 1 - abs(d.y) would round to zero.
        let r = ffi.minnum_f32(1.0, st / ffi.sqrt_f32(1.0 + ffi.fabs_f32(d.y)))
        var b = if r == 0.0 { 0.0 as f32 } else { r * (2.0 / pi) * ffi.lml_atan2f(y, x) }
        var a = r - b
        if d.y < 0.0 {
            let old_a = a
            a = 1.0 - b
            b = 1.0 - old_a
        }
        ux = (1.0 + ffi.copysign_f32(a, d.x)) / 2.0
        uy = (1.0 + ffi.copysign_f32(b, d.z)) / 2.0
        pdf = 0.07957747154594767
    }
    if !(pdf > 0.0 && pdf - pdf == 0.0) {
        return no_camera_sample()
    }
    let w = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X) as f32
    let h = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y) as f32
    return spherical_raster(rec.Vec2f { x: ux * w, y: uy * h }, w, h, bounds, latlong, u, pdf)
}

fn camera_eval(cam: usize, film: usize, time: f32, ro: rec.Vec3f, rd: rec.Vec3f, u: f32) -> realistic_cam.CameraEvaluation {
    if cam == 0 || film == 0 {
        return no_camera_sample()
    }
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 16)
    let frame = animated.transform_at(cam, time, scratch)
    let bounds = film_camera.film_sample_bounds(film)
    let kind = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    if kind == 2 {
        return spherical_eval(cam, frame, bounds, ro, rd, u)
    }
    if kind >= 3 {
        let inverse = frame + layout.TRANSFORM_INVERSE
        let o = linalg_shims.mat4_apply_point(inverse, ro)
        let d = camera_direction(linalg_shims.mat4_apply_vec(inverse, rd))
        let tol = float_bits.gamma(32) * ffi.maxnum_f32(1.0, camera_max_abs(ro))
        return realistic_cam.camera_eval(cam, bounds, o, d, tol)
    }
    return projective_eval(cam, frame, bounds, ro, rd)
}

pub fn bdpt_camera_we(cam: usize, film: usize, time: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_praster: usize) -> f32 {
    let v = camera_eval(cam, film, time, ro, rd, 0.0)
    if out_praster != 0 {
        codec.write_vec2f(out_praster, v.raster)
    }
    return v.weight
}

pub fn bdpt_camera_pdf_we(cam: usize, film: usize, time: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_pdf_pos: usize, out_pdf_dir: usize) {
    let v = camera_eval(cam, film, time, ro, rd, 0.0)
    mem.store_f32(out_pdf_pos, v.position_pdf)
    mem.store_f32(out_pdf_dir, v.direction_pdf)
}

pub fn bdpt_camera_sample_wi(cam: usize, film: usize, time: f32, ref_p: rec.Vec3f, u: rec.Vec2f, out_sample: usize) -> i32 {
    if cam == 0 || film == 0 {
        return 0
    }
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 16)
    let frame = animated.transform_at(cam, time, scratch)
    let kind = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    let radius = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let parallel = kind == 1 && radius <= 0.0
    var local = rec.zero_vec3f()
    var n = linalg_shims.mat4_apply_vec(frame, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    if parallel {
        let p = linalg_shims.mat4_apply_inverse_point(frame + layout.TRANSFORM_INVERSE, ref_p)
        if !(p.z > 0.0) {
            return 0
        }
        local = linalg_shims.vec3_make(p.x, p.y, 0.0)
        n = linalg_shims.vec3_normalize(n)
    } else if kind >= 3 {
        return realistic_cam.camera_sample_wi(cam, frame, film_camera.film_sample_bounds(film), ref_p, u, out_sample)
    } else if kind != 2 {
        let disk = sampling.sample_uniform_disk_concentric(u)
        local = linalg_shims.vec3_make(disk.x * radius, disk.y * radius, 0.0)
        if kind == 1 {
            let inverted = mem.load_f32(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE) < 0.0
            n = linalg_shims.vec3_normalize(if inverted { linalg_shims.vec3_neg(n) } else { n })
        }
    }
    let lens = linalg_shims.mat4_apply_point(frame, local)
    var wi = linalg_shims.vec3_neg(n)
    var pdf: f32 = 1.0
    if !parallel {
        let delta = linalg_shims.vec3_sub(lens, ref_p)
        let d2 = linalg_shims.vec3_len_sq(delta)
        if !(d2 > 0.0 && d2 - d2 == 0.0) {
            return 0
        }
        let d = ffi.sqrt_f32(d2)
        wi = linalg_shims.vec3_make(delta.x / d, delta.y / d, delta.z / d)
        if kind == 2 {
            n = linalg_shims.vec3_neg(wi)
            pdf = d2
        } else if kind == 0 {
            let cosine = linalg_shims.abs_dot_normal(wi, n)
            pdf = d * d / (cosine * camera_lens_area(radius))
        } else {
            let cosine = -linalg_shims.vec3_dot(wi, n)
            pdf = d2 / (cosine * 3.141592653589793 as f32 * (radius * radius))
        }
        if !(pdf > 0.0 && pdf - pdf == 0.0) {
            return 0
        }
    }
    let v = camera_eval(cam, film, time, lens, linalg_shims.vec3_neg(wi), u.x)
    if !(v.weight > 0.0) {
        return 0
    }
    mem.store_f32(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT, v.weight)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_WI, wi)
    mem.store_f32(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_PDF, pdf)
    codec.write_vec2f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_RASTER, v.raster)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS, lens)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL, n)
    mem.store_f32(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF, v.direction_pdf)
    return 1
}

fn light_is_infinite(light: usize) -> i32 {
    let k: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let k2: bool = k == 2
    let k4: bool = k == 4
    let k5: bool = k == 5
    let k8: bool = k == 8
    let a: bool = k2 || k4
    return (a || (k5 || k8)) as i32
}

fn spot_smooth_pdf(x: f32, a: f32, b: f32) -> f32 {
    if x < a || x > b || a >= b {
        return 0.0
    }
    return (2.0 as f32 / (b - a)) * lights.spot_falloff(x, a, b)
}

// Invert the normalized smoothstep CDF in cosine space. Test the reduced
// bracket before the Newton step, matching the CPU's NewtonBisection.
fn spot_sample_smoothstep(u: f32, a: f32, b: f32) -> f32 {
    let tol = 1e-6 as f32
    if u < tol || !(a < b) {
        return a
    }
    if 1.0 as f32 - u < tol {
        return b
    }
    var lo = a
    var hi = b
    var x = a + (b - a) * u
    var i: i32 = 0
    loop {
        if !(lo < x && x < hi) {
            x = (lo + hi) * 0.5
        }
        let t = (x - a) / (b - a)
        let t2 = t * t
        let f = (2.0 as f32 * (t2 * t) - t2 * t2) - u
        if f < 0.0 {
            lo = x
        } else {
            hi = x
        }
        i = i + 1
        if hi - lo < tol || ffi.fabs_f32(f) < tol || i == 64 {
            return x
        }
        x = x - f / spot_smooth_pdf(x, a, b)
    }
}

// Choose the bright cone or its falloff with u2.x, independently of u1.
fn spot_direction(u1: rec.Vec2f, u2: rec.Vec2f, a: f32, b: f32, pdf: usize) -> rec.Vec3f {
    let core = 1.0 as f32 - b
    let tail = (b - a) * 0.5
    let total = core + tail
    if !(total > 0.0) {
        mem.store_f32(pdf, 0.0)
        return rec.zero_vec3f()
    }
    let pick = u2.x * total
    let sample = if pick == total { ffi.lml_next_float_down(total) } else { pick }
    if sample < core {
        mem.store_f32(pdf, sampling.uniform_cone_pdf(b) * (core / total))
        return sampling.sample_uniform_cone(u1, b)
    }
    let ct = spot_sample_smoothstep(u1.x, a, b)
    let density = spot_smooth_pdf(ct, a, b) * (tail / total)
    mem.store_f32(pdf, density / 6.283185307179586)
    return sampling.uniform_direction(ct, u1.y)
}

pub fn light_sample_le(light: usize, meshes: usize, u1: rec.Vec2f, u2: rec.Vec2f, u_tri: f32, lams: rec.F32x4, out_s: usize) -> i32 {
    var visit_sky_disk: bool = false
    var visit_store_out: bool = false
    let out_err: usize = out_s + layout.LIGHT_LE_SAMPLE_POSITION_ERROR
    codec.write_vec3f(out_err, rec.zero_vec3f())
    let pt_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let pn_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv_a: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let map_pdf: usize = mem.stack(4, 4)
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f4: usize = light + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f11: usize = light + layout.PBRT_LIGHT_AUX
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f14: usize = light + layout.PBRT_LIGHT_SCENE_CENTER
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let rgb: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
    let scale: f32 = mem.load_f32(light + layout.PBRT_LIGHT_SCALE)
    var out_L: rec.F32x4 = rec.zero_f32x4()
    var out_p: rec.Vec3f = rec.zero_vec3f()
    var out_d: rec.Vec3f = rec.zero_vec3f()
    var out_n: rec.Vec3f = rec.zero_vec3f()
    var out_pp: f32 = 0.0
    var out_pd: f32 = 0.0
    var out_hn: i32 = 0
    var out_uv: rec.Vec2f = rec.zero_vec2f()
    var dir_u: rec.Vec3f = rec.zero_vec3f()
    var L_u: rec.F32x4 = rec.zero_f32x4()
    var pdir_u: f32 = 0.0
    match kind {
        0 => {
            let pos_p: rec.Vec3f = codec.read_vec3f(f4)
            let dir_p: rec.Vec3f = sampling.sample_uniform_sphere(u1)
            let spec_p: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsc_p: rec.F32x4 = splat4(scale)
            let L_p: rec.F32x4 = vec.fmul_f32x4(spec_p, vsc_p)
            out_L = L_p
            out_p = pos_p
            out_d = dir_p
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = 0.07957747 as f32
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        1 => {
            let ctot_s = mem.load_f32(f6)
            let cfall_s = mem.load_f32(f7)
            let wl_s = spot_direction(u1, u2, ctot_s, cfall_s, map_pdf)
            let pdir_s = mem.load_f32(map_pdf)
            if !(pdir_s > 0.0) {
                mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 0)
                return 0
            }
            let fall_s = lights.spot_falloff(wl_s.z, ctot_s, cfall_s)
            let far = mem.f32_from_bits(0x7f800000)
            linalg_shims.mat4_apply_ray_tmax(f1, rec.zero_vec3f(), wl_s, far, pt_a, pn_a, map_pdf)
            let pos_s = codec.read_vec3f(pt_a)
            let dir_s = codec.read_vec3f(pn_a)
            let spec_s: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsf_s: rec.F32x4 = splat4(scale * fall_s)
            let L_s: rec.F32x4 = vec.fmul_f32x4(spec_s, vsf_s)
            out_L = L_s
            out_p = pos_s
            out_d = dir_s
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = pdir_s
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        2 => {
            let wi_d: rec.Vec3f = codec.read_vec3f(f4)
            let rad_d0: f32 = mem.load_f32(f6)
            let rad_d: f32 = if rad_d0 > 0.0 as f32 { rad_d0 } else { 1.0 as f32 }
            let ctr_d: rec.Vec3f = codec.read_vec3f(f14)
            let fr_d: rec.Frame = linalg_shims.frame_from_unit_z(wi_d)
            let cd_d: rec.Vec2f = sampling.sample_uniform_disk_concentric(u1)
            let dl_d: rec.Vec3f = linalg_shims.vec3_make(cd_d.x, cd_d.y, 0.0 as f32)
            let dw_d: rec.Vec3f = linalg_shims.frame_from_local(fr_d, dl_d)
            let off1_d: rec.Vec3f = linalg_shims.vec3_scale(dw_d, rad_d)
            let pdisk_d: rec.Vec3f = linalg_shims.vec3_add(ctr_d, off1_d)
            let off2_d: rec.Vec3f = linalg_shims.vec3_scale(wi_d, rad_d)
            let pos_d: rec.Vec3f = linalg_shims.vec3_add(pdisk_d, off2_d)
            let dir_d: rec.Vec3f = linalg_shims.vec3_neg(wi_d)
            let ppos_d: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_d * rad_d))
            let spec_d: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsc_d: rec.F32x4 = splat4(scale)
            let L_d: rec.F32x4 = vec.fmul_f32x4(spec_d, vsc_d)
            out_L = L_d
            out_p = pos_d
            out_d = dir_d
            out_n = rec.zero_vec3f()
            out_pp = ppos_d
            out_pd = 1.0 as f32
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        3 => {
            let ts_raw: i32 = mem.load_i32(f9)
            let ts_a: i32 = ts_raw & 1
            let ppos_a: f32 = lights.sample_area_pdf(light, meshes, u1, u_tri, pt_a, pn_a, out_err, uv_a)
            if ppos_a > 0.0 as f32 {
                let pl_a: rec.Vec3f = codec.read_vec3f(pt_a)
                let nl_a: rec.Vec3f = codec.read_vec3f(pn_a)
                var wl_a: rec.Vec3f = rec.zero_vec3f()
                var pdir_a: f32 = 0.0
                if ts_a != 0 {
                    let u2x: f32 = u2.x
                    let lt_h: bool = u2x < 0.5 as f32
                    let r_lo0: f32 = u2x * 2.0 as f32
                    let rx_raw: f32 = if lt_h { r_lo0 } else { (u2x - 0.5 as f32) * 2.0 as f32 }
                    let rx_cl: f32 = if rx_raw < 0.99999994 as f32 { rx_raw } else { 0.99999994 as f32 }
                    let u2_r0: rec.Vec2f = rec.Vec2f { x: rx_cl, y: 0.0 }
                    let u2_r: rec.Vec2f = vec.with_vec2f_1(u2_r0, u2.y)
                    let wl_20: rec.Vec3f = sampling.sample_cosine_hemisphere(u2_r)
                    let w2z: f32 = wl_20.z
                    let w2zf: f32 = if lt_h { w2z } else { -w2z }
                    let wl_2: rec.Vec3f = linalg_shims.vec3_make(wl_20.x, wl_20.y, w2zf)
                    let pd_20: f32 = sampling.cosine_hemisphere_pdf(w2z)
                    let pd_2: f32 = pd_20 * 0.5 as f32
                    wl_a = wl_2
                    pdir_a = pd_2
                } else {
                    let wl_1: rec.Vec3f = sampling.sample_cosine_hemisphere(u2)
                    let pd_1: f32 = sampling.cosine_hemisphere_pdf(wl_1.z)
                    wl_a = wl_1
                    pdir_a = pd_1
                }
                if !(pdir_a <= 0.0 as f32) {
                    let fr_a: rec.Frame = linalg_shims.frame_from_unit_z(nl_a)
                    let dir_a: rec.Vec3f = linalg_shims.frame_from_local(fr_a, wl_a)
                    let uv_val: rec.Vec2f = codec.read_vec2f(uv_a)
                    let L_a: rec.F32x4 = lights.light_area_l(light, nl_a, uv_val, dir_a, lams)
                    out_L = L_a
                    out_p = pl_a
                    out_d = dir_a
                    out_n = nl_a
                    out_pp = ppos_a
                    out_pd = pdir_a
                    out_hn = 1
                    out_uv = uv_val
                    visit_store_out = true
                }
            }
        }
        4 => {
            let dir_ui: rec.Vec3f = sampling.sample_uniform_sphere(u1)
            let d_ui: rec.Vec3f = linalg_shims.vec3_neg(dir_ui)
            let l_ui: rec.F32x4 = lights.light_le(light, d_ui, lams)
            dir_u = dir_ui
            L_u = l_ui
            pdir_u = 0.07957747 as f32
            visit_sky_disk = true
        }
        5 => {
            let pc2_i: usize = mem.load_usize(f12)
            if pc2_i != 0 {
                let uv_i: rec.Vec2f = lights.pc2d_sample(pc2_i, u1, map_pdf)
                let mp_i: f32 = mem.load_f32(map_pdf)
                if !(mp_i <= 0.0 as f32) {
                    let wl_i: rec.Vec3f = env_map.equal_area_square_to_sphere(uv_i)
                    let wi_i: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_MATRIX, wl_i)
                    let dir_i: rec.Vec3f = linalg_shims.vec3_neg(wi_i)
                    let rad_i0: f32 = mem.load_f32(f6)
                    let rad_i: f32 = if rad_i0 > 0.0 as f32 { rad_i0 } else { 1.0 as f32 }
                    let ctr_i: rec.Vec3f = codec.read_vec3f(f14)
                    let fr_i: rec.Frame = linalg_shims.frame_from_unit_z(wi_i)
                    let cd_i: rec.Vec2f = sampling.sample_uniform_disk_concentric(u2)
                    let dl_i: rec.Vec3f = linalg_shims.vec3_make(cd_i.x, cd_i.y, 0.0 as f32)
                    let dw_i: rec.Vec3f = linalg_shims.frame_from_local(fr_i, dl_i)
                    let off1_i: rec.Vec3f = linalg_shims.vec3_scale(dw_i, rad_i)
                    let pdisk_i: rec.Vec3f = linalg_shims.vec3_add(ctr_i, off1_i)
                    let off2_i: rec.Vec3f = linalg_shims.vec3_scale(wi_i, rad_i)
                    let pos_i: rec.Vec3f = linalg_shims.vec3_add(pdisk_i, off2_i)
                    let ppos_i: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_i * rad_i))
                    let pdir_i: f32 = mp_i / 12.566371 as f32
                    let L_i: rec.F32x4 = lights.image_infinite_le_uv(light, pc2_i, uv_i, lams)
                    out_L = L_i
                    out_p = pos_i
                    out_d = dir_i
                    out_n = rec.zero_vec3f()
                    out_pp = ppos_i
                    out_pd = pdir_i
                    out_hn = 0
                    out_uv = rec.zero_vec2f()
                    visit_store_out = true
                }
            }
        }
        6 => {
            let img = mem.load_usize(f11)
            let dist = mem.load_usize(f12)
            let tangent = mem.load_f32(f6)
            let aspect = mem.load_f32(f7)
            let uv = lights.pc2d_sample(dist, u1, map_pdf)
            let density = mem.load_f32(map_pdf)
            if img != 0 && density > 0.0 && tangent > 0.0 && aspect > 0.0 {
                let ps = lights.projection_screen(uv, aspect)
                let wl = lights.projection_ray(ps, tangent)
                let far = mem.f32_from_bits(0x7f800000)
                linalg_shims.mat4_apply_ray_tmax(f1, rec.zero_vec3f(), wl, far, pt_a, pn_a, map_pdf)
                out_L = lights.image_le_uv(img, 0, false, scale, lights.projection_offset(ps, aspect), lams)
                out_p = codec.read_vec3f(pt_a)
                out_d = codec.read_vec3f(pn_a)
                out_n = rec.zero_vec3f()
                out_pp = 1.0
                out_pd = lights.projection_pdf(density, wl.z, tangent, aspect)
                out_hn = 0
                out_uv = rec.zero_vec2f()
                visit_store_out = true
            }
        }
        7 => {
            let dist = mem.load_usize(f12)
            var wl = rec.zero_vec3f()
            var density: f32 = 0.0
            if dist == 0 {
                wl = sampling.sample_uniform_sphere(u1)
                density = 0.07957747154594767
            } else {
                let uv = lights.pc2d_sample(dist, u1, map_pdf)
                let weight = mem.load_f32(map_pdf)
                if !(weight > 0.0) {
                    mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 0)
                    return 0
                }
                wl = env_map.equal_area_square_to_sphere(uv)
                density = weight / 12.566370614359172
            }
            let far = mem.f32_from_bits(0x7f800000)
            linalg_shims.mat4_apply_ray_tmax(f1, rec.zero_vec3f(), wl, far, pt_a, pn_a, map_pdf)
            let pos_gn = codec.read_vec3f(pt_a)
            let dir_gn = codec.read_vec3f(pn_a)
            let gmult = lights.gonio_value(mem.load_usize(f11), wl)
            let spec_gn: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let base_gn = vec.fmul_f32x4(splat4(scale), spec_gn)
            let L_gn = vec.fmul_f32x4(base_gn, splat4(gmult))
            out_L = L_gn
            out_p = pos_gn
            out_d = dir_gn
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = density
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        8 => {
            let ps: rec.LightLiSample = lights.portal_sample(light, rec.zero_vec3f(), u1, lams, true)
            let pd_portal: f32 = ps.pdf
            let dir_ptl: rec.Vec3f = linalg_shims.vec3_neg(ps.wi)
            let l_ptl: rec.F32x4 = ps.radiance
            if pd_portal > 0.0 as f32 {
                dir_u = dir_ptl
                L_u = l_ptl
                pdir_u = pd_portal
                visit_sky_disk = true
            }
        }
        _ => {
        }
    }
    if visit_sky_disk {
        let rad_u0: f32 = mem.load_f32(f6)
        let rad_u: f32 = if rad_u0 > 0.0 as f32 { rad_u0 } else { 1.0 as f32 }
        let ctr_u: rec.Vec3f = codec.read_vec3f(f14)
        let ndir_u: rec.Vec3f = linalg_shims.vec3_neg(dir_u)
        let fr_u: rec.Frame = linalg_shims.frame_from_unit_z(ndir_u)
        let cd_u: rec.Vec2f = sampling.sample_uniform_disk_concentric(u2)
        let dl_u: rec.Vec3f = linalg_shims.vec3_make(cd_u.x, cd_u.y, 0.0 as f32)
        let dw_u: rec.Vec3f = linalg_shims.frame_from_local(fr_u, dl_u)
        let off1_u: rec.Vec3f = linalg_shims.vec3_scale(dw_u, rad_u)
        let pdisk_u: rec.Vec3f = linalg_shims.vec3_add(ctr_u, off1_u)
        let off2_u: rec.Vec3f = linalg_shims.vec3_scale(ndir_u, rad_u)
        let pos_u: rec.Vec3f = linalg_shims.vec3_add(pdisk_u, off2_u)
        let ppos_u: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_u * rad_u))
        // Keep the full-disk proposal and PDFs even for a blocked line.
        out_L = if kind == 8 && !portal.contains_emission_line(light, pos_u, ndir_u) { rec.zero_f32x4() } else { L_u }
        out_p = pos_u
        out_d = dir_u
        out_n = rec.zero_vec3f()
        out_pp = ppos_u
        out_pd = pdir_u
        out_hn = 0
        out_uv = rec.zero_vec2f()
        visit_store_out = true
    }
    if visit_store_out {
        codec.write_f32x4(out_s + layout.LIGHT_LE_SAMPLE_RADIANCE, out_L)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_POINT, out_p)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_DIRECTION, out_d)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_NORMAL, out_n)
        mem.store_f32(out_s + layout.LIGHT_LE_SAMPLE_POSITION_PDF, out_pp)
        mem.store_f32(out_s + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF, out_pd)
        mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_HAS_NORMAL, out_hn)
        mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 1)
        codec.write_vec2f(out_s + layout.LIGHT_LE_SAMPLE_UV, out_uv)
        return 1
    }
    mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 0)
    return 0
}

pub fn light_pdf_le(light: usize, p: rec.Vec3f, n: rec.Vec3f, d: rec.Vec3f, has_n: i32, out_pdf_pos: usize, out_pdf_dir: usize, hit_uv: rec.Vec2f) {
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    if kind == 4 || kind == 5 || kind == 8 {
        let dir_pdf = lights.light_infinite_origin_pdf(light, rec.zero_vec3f(), linalg_shims.vec3_neg(d))
        if kind == 8 && !(dir_pdf > 0.0) {
            mem.store_f32(out_pdf_pos, 0.0)
            mem.store_f32(out_pdf_dir, 0.0)
            return
        }
        let rad_u0: f32 = mem.load_f32(f6)
        let rad_u: f32 = if rad_u0 > 0.0 as f32 { rad_u0 } else { 1.0 as f32 }
        mem.store_f32(out_pdf_pos, 1.0 as f32 / (3.1415927 as f32 * (rad_u * rad_u)))
        mem.store_f32(out_pdf_dir, dir_pdf)
        return
    }
    match kind {
        0 => {
            mem.store_f32(out_pdf_pos, 0.0 as f32)
            mem.store_f32(out_pdf_dir, 0.07957747 as f32)
            return
        }
        7 => {
            let dist = mem.load_usize(f12)
            var density: f32 = 0.07957747154594767
            if dist != 0 {
                let local = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, d)
                let uv = lights.equal_area_sphere_to_square(linalg_shims.vec3_normalize(local))
                density = lights.pc2d_pdf(dist, uv) / 12.566370614359172
            }
            mem.store_f32(out_pdf_pos, 0.0)
            mem.store_f32(out_pdf_dir, density)
            return
        }
        1 => {
            let a = mem.load_f32(f6)
            let b = mem.load_f32(f7)
            let core = 1.0 as f32 - b
            let tail = (b - a) * 0.5
            let total = core + tail
            var density: f32 = 0.0
            if total > 0.0 {
                let local = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, d)
                if local.z >= b {
                    density = sampling.uniform_cone_pdf(b) * core / total
                } else {
                    density = spot_smooth_pdf(local.z, a, b) * tail / (total * 6.283185307179586)
                }
            }
            mem.store_f32(out_pdf_pos, 0.0)
            mem.store_f32(out_pdf_dir, density)
            return
        }
        2 => {
            let rad_d0: f32 = mem.load_f32(f6)
            let rad_d: f32 = if rad_d0 > 0.0 as f32 { rad_d0 } else { 1.0 as f32 }
            mem.store_f32(out_pdf_pos, 1.0 as f32 / (3.1415927 as f32 * rad_d * rad_d))
            mem.store_f32(out_pdf_dir, 0.0 as f32)
            return
        }
        3 => {
            let pp_a = lights.area_pdf(light, hit_uv)
            let ts_raw: i32 = mem.load_i32(f9)
            let ts_a: i32 = ts_raw & 1
            if pp_a > 0.0 as f32 {
                let dn_a: f32 = linalg_shims.dot_normal(d, n)
                let adn_a: f32 = ffi.fabs_f32(dn_a)
                let is_ts: bool = ts_a != 0
                let cos_eff: f32 = if is_ts { adn_a } else { dn_a }
                let pos_c: bool = cos_eff > 0.0 as f32
                let cp_a0: f32 = sampling.cosine_hemisphere_pdf(cos_eff)
                let cp_a1: f32 = if is_ts { cp_a0 * 0.5 as f32 } else { cp_a0 }
                let pd_a: f32 = if pos_c { cp_a1 } else { 0.0 as f32 }
                mem.store_f32(out_pdf_pos, pp_a)
                mem.store_f32(out_pdf_dir, pd_a)
                return
            }
        }
        6 => {
            let wl_p0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, d)
            let wl_p: rec.Vec3f = linalg_shims.vec3_normalize(wl_p0)
            let tangent = mem.load_f32(f6)
            let aspect = mem.load_f32(f7)
            let uv = lights.projection_uv(wl_p, tangent, aspect)
            var pdf: f32 = 0.0
            if uv.x >= 0.0 {
                let density = lights.pc2d_pdf(mem.load_usize(f12), uv)
                if density > 0.0 { pdf = lights.projection_pdf(density, wl_p.z, tangent, aspect) }
            }
            mem.store_f32(out_pdf_pos, 0.0)
            mem.store_f32(out_pdf_dir, pdf)
            return
        }
        _ => {
        }
    }
    mem.store_f32(out_pdf_pos, 0.0 as f32)
    mem.store_f32(out_pdf_dir, 0.0 as f32)
}

fn infinite_light_density(sc: usize, power_ls: usize, w_into_scene: rec.Vec3f) -> f32 {
    return infinite_mixture(sc, power_ls, rec.zero_vec3f(), linalg_shims.vec3_neg(w_into_scene), true, -1, 0.0)
}

// Emission samples the entire image. Direct light samples condition on ref.
// Use the actual selected density so that a UV round trip cannot lose it.
fn infinite_mixture(sc: usize, power_ls: usize, ref: rec.Vec3f, sky: rec.Vec3f, emission: bool, selected: i32, sample_pdf: f32) -> f32 {
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let nl_b: bool = lights_2 == 0
    if nl_b || (inf_ids == 0) {
        return 0.0 as f32
    }
    var i: i32 = 0
    var sum: f32 = 0.0 as f32
    while !(i >= n_inf) {
        let lid: i32 = mem.load_i32(inf_ids + i as i64 as usize * 4)
        let lok0: bool = lid >= 0
        var sum1: f32 = 0.0
        if lok0 && (lid < n_lights) {
            let light = lights_2 + lid as usize * layout.PBRT_LIGHT_SIZE
            var lpdf = sample_pdf
            if emission {
                lpdf = lights.light_infinite_origin_pdf(light, ref, sky)
            } else if lid != selected {
                lpdf = lights.light_pdf_li(light, ref, rec.zero_vec3f(), rec.zero_vec3f(), sky, 0, rec.zero_vec2f())
            }
            let pmf: f32 = lights.light_sampler_pmf(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), lid)
            let sum_a: f32 = sum + (lpdf * pmf)
            sum1 = sum_a
        } else {
            sum1 = sum
        }
        let i1: i32 = i + 1
        i = i1
        sum = sum1
    }
    return sum
}

fn camera_area(cam: usize) -> f32 {
    if mem.load_i32(cam + layout.PBRT_CAMERA_KIND) != 1 || mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS) > 0.0 {
        return 0.0
    }
    let dx = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X1) - mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let dy = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y1) - mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    return ffi.fabs_f32(dx * dy)
}

pub fn vertex_convert_density(cur: usize, pdf: f32, next: usize) -> f32 {
    let n_inf: i32 = mem.load_i32(next + layout.BDPT_VERTEX_IS_INFINITE)
    if n_inf != 0 {
        return pdf
    }
    let nng_p: usize = next + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
    let nos_p: usize = next + layout.BDPT_VERTEX_ON_SURFACE
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let inv_d2: f32 = 1.0 as f32 / d2
    let nos: i32 = mem.load_i32(nos_p)
    var projected = pdf
    if nos != 0 {
        let wn = linalg_shims.vec3_scale(w, ffi.sqrt_f32(inv_d2))
        let n = codec.read_vec3f(nng_p)
        projected = projected * linalg_shims.abs_dot_normal(n, wn)
    }
    // Parallel camera endpoints do not have inverse-square falloff.
    if mem.load_i32(cur + layout.BDPT_VERTEX_KIND) == 0 {
        let area = mem.load_f32(cur + layout.BDPT_VERTEX_ORTHO_AREA)
        if area > 0.0 {
            return projected / area
        }
    }
    return projected * inv_d2
}

pub fn vertex_is_connectible(sc: usize, v: usize, lams: rec.F32x4) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    match t {
        0 => {
            return true
        }
        1 => {
            let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
            let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
            let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let has_l0: bool = lid >= 0
            let has_l1: bool = lid < n_lights
            let has_l2: bool = lights_2 != 0
            if !((has_l0 && has_l1) && has_l2) {
                return false
            }
            let kp: usize = (lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE) + layout.PBRT_LIGHT_KIND
            let lk: i32 = mem.load_i32(kp)
            return lk != 2
        }
        2 => {
            let mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
            let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
            let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
            let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
            let tex: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
            let pos: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
            let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
            let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
            let face: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
            let footprint: rec.TextureDiffs = codec.read_vertex_texture_diffs(v)
            if mats == 0 || mid as u32 >= n_mats as u32 {
                return false
            }
            if diffuse.enabled(sc) {
                return spectrum.spec_is_black(footprint.uv) == 0
            }
            // A black diffuse vertex has no scattering flags in v4. It
            // cannot be connected, so it must not consume a light sample.
            let kind = mem.load_i32(mats + mid as usize * layout.PBRT_MATERIAL_SIZE)
            if kind == 0 || kind == 3 {
                let wo = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
                let dpdu = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
                return bxdf.bsdf_refl_trans(mats, mid, tex, pos, face, ns, dpdu, uv, footprint, wo, lams) != 0
            }
            let is_d: i32 = bxdf.mat_is_pure_delta_at(mats, n_mats, mid, regularize, tex, pos, face, ns, uv, footprint, lams)
            return is_d == 0
        }
        3 => {
            return true
        }
        _ => {
            return false
        }
    }
}

fn vertex_is_light(v: usize) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
    let is_lt: bool = t == 1
    let is_sf: bool = t == 2
    return is_lt || (is_sf && (lid >= 0))
}

fn vertex_is_delta_light(sc: usize, v: usize) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let is_l: bool = t == 1
    let ok_id0: bool = lid >= 0
    let ok_id1: bool = lid < n_lights
    let ok_lp: bool = lights_2 != 0
    let ok0: bool = is_l && ok_id0
    if !(ok0 && (ok_id1 && ok_lp)) {
        return false
    }
    let dl: i32 = lights.light_is_delta(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE)
    return dl != 0
}

// SampleLi may see an offset origin. Check emission toward the actual
// camera-path vertex before tracing a shadow segment or computing MIS.
pub fn direct_sample_valid(light: usize, pt: usize, sample: rec.LightLiSample, n: rec.Vec3f) -> bool {
    if sample.valid == 0 || !(sample.pdf > 0.0) || spectrum.spec_is_black(sample.radiance) != 0 {
        return false
    }
    if mem.load_i32(light) == 3 && (mem.load_i32(light + layout.PBRT_LIGHT_FLAGS) & 1) == 0 {
        let receiver = codec.read_vec3f(pt + layout.BDPT_VERTEX_POSITION)
        let w = linalg_shims.vec3_sub(receiver, sample.point)
        return !(linalg_shims.dot_normal(w, n) < 0.0)
    }
    return true
}

// CPU ConnectBDPT, s=1. Only SampleLi sees the offset. Vertex fields 5..8
// are the SurfaceInteraction prefix (p, error, wo, ng) read by the shared
// direct-light helper. The walk already resolved Mix and bump mapping.
pub fn bdpt_light_origin(sc: usize, v: usize, lams: rec.F32x4) -> rec.Vec3f {
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let pp: usize = v + layout.BDPT_VERTEX_POSITION
    let p: rec.Vec3f = codec.read_vec3f(pp)
    let type_value: i32 = mem.load_i32(v)
    if type_value != 2 {
        return p
    }
    let mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let has: bool = mats != 0
    if !(has && (mid as u32 < n as u32)) {
        return p
    }
    let mat: usize = mats + mid as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = if diffuse.enabled(sc) { 0 } else { bxdf.surface_kind(mem.load_i32(mat)) }
    var bsdf: usize = 0
    if kind == 2 || kind == 3 {
        let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let wo: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
        let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
        let dpdu: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
        let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
        let tri: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
        let uvd: rec.TextureDiffs = codec.read_vertex_texture_diffs(v)
        let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
        let ready: i32 = bxdf.bsdf_prepare(mats, mid, texs, p, tri, ns, dpdu, uv, uvd, wo, lams, regularize, prep)
        if ready == 0 {
            return p
        }
        bsdf = prep
    } else {
        bsdf = 0
    }
    let ctx: rec.Vec3f = bxdf.direct_light_origin(pp, bsdf, kind)
    return ctx
}

fn vertex_f(sc: usize, v: usize, next: usize, lams: rec.F32x4, mode: i32) -> rec.F32x4 {
    let vp: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(np, vp)
    let d2: f32 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    if t == 3 {
        let wo_phase = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
        return splat4(scattering.hg_p(linalg_shims.vec3_dot(wo_phase, wi), mem.load_f32(v + layout.BDPT_VERTEX_PHASE_G)))
    }
    if t != 2 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wo: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
    let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
    let dpdu: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
    let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
    var mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
    var mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mok0: bool = mid >= 0
    let mok1: bool = mid < n_mats
    let mok2: bool = mats != 0
    if !((mok0 && mok1) && mok2) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let tri: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
    let uvd: rec.TextureDiffs = codec.read_vertex_texture_diffs(v)
    if diffuse.enabled(sc) {
        mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
        bxdf.diffuse_spectrum(mats, uvd.uv)
        mid = 0
    }
    let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
    let f: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, mid, texs, vp, tri, ns, dpdu, uv, uvd, wo, wi, lams, mode, regularize, 0)
    return f
}

fn vertex_le(sc: usize, v: usize, prev: usize, lams: rec.F32x4) -> rec.F32x4 {
    let isl: bool = vertex_is_light(v)
    if !isl {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let vp: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
    let pp: rec.Vec3f = codec.read_vec3f(prev + layout.BDPT_VERTEX_POSITION)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(pp, vp)
    let d2: f32 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let w: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let is_inf_i: i32 = mem.load_i32(v + layout.BDPT_VERTEX_IS_INFINITE)
    if is_inf_i == 0 {
        let lid_a: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
        let lights_a: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let n_lights_a: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
        let ok_a0: bool = lid_a >= 0
        let ok_a1: bool = lid_a < n_lights_a
        let ok_a2: bool = lights_a != 0
        if !((ok_a0 && ok_a1) && ok_a2) {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let ng_a: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
        let uv_a: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
        let le_a: rec.F32x4 = lights.light_area_hit(lights_a + lid_a as i64 as usize * layout.PBRT_LIGHT_SIZE, mem.load_usize(sc + layout.PBRT_SCENE_MESHES), vp, ng_a, uv_a, w, lams)
        return le_a
    }
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let nl_b: bool = lights_2 == 0
    if nl_b || (inf_ids == 0) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let ray_d: rec.Vec3f = linalg_shims.vec3_neg(w)
    var i: i32 = 0
    var sum: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    while !(i >= n_inf) {
        let lid: i32 = mem.load_i32(inf_ids + i as i64 as usize * 4)
        let lok0: bool = lid >= 0
        var sum1: rec.F32x4 = rec.zero_f32x4()
        if lok0 && (lid < n_lights) {
            let le_i: rec.F32x4 = lights.light_le_ray(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, vp, ray_d, lams)
            let sum_a: rec.F32x4 = vec.fadd_f32x4(sum, le_i)
            sum1 = sum_a
        } else {
            sum1 = sum
        }
        let i1: i32 = i + 1
        i = i1
        sum = sum1
    }
    return sum
}

fn vertex_pdf_light(sc: usize, cur: usize, next: usize) -> f32 {
    let pp: usize = mem.stack(4, 4)
    let pd: usize = mem.stack(4, 4)
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w0)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let inv_d2: f32 = 1.0 as f32 / d2
    let inv_d: f32 = ffi.sqrt_f32(inv_d2)
    let w: rec.Vec3f = linalg_shims.vec3_scale(w0, inv_d)
    let is_inf_i: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_IS_INFINITE)
    var pdf0: f32 = 0.0
    if is_inf_i != 0 {
        let wb: rec.Bounds3f = codec.read_bounds3f(sc + layout.PBRT_SCENE_BVH + layout.PBRT_BVH_WORLD_BOUNDS)
        let mn: rec.Vec3f = wb.lo
        let mx: rec.Vec3f = wb.hi
        let wb_empty: bool = !(mn.x <= mx.x)
        let sum: rec.Vec3f = linalg_shims.vec3_add(mn, mx)
        let ctr: rec.Vec3f = linalg_shims.vec3_scale(sum, 0.5 as f32)
        let diag: rec.Vec3f = linalg_shims.vec3_sub(mx, ctr)
        let rad0: f32 = linalg_shims.vec3_len(diag)
        let rad1: f32 = if rad0 > 0.0 as f32 { rad0 } else { 1.0 as f32 }
        let rad: f32 = if wb_empty || !((rad1 - rad1) == 0.0 as f32) { 1.0 as f32 } else { rad1 }
        let pdf_inf: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad * rad))
        pdf0 = pdf_inf
    } else {
        let lid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_LIGHT_ID)
        let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
        let ok_l0: bool = lid >= 0
        let ok_l1: bool = lid < n_lights
        let ok_l2: bool = lights_2 != 0
        if !((ok_l0 && ok_l1) && ok_l2) {
            return 0.0 as f32
        }
        let ng: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
        let os: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_ON_SURFACE)
        light_pdf_le(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, cp, ng, w, os, pp, pd, codec.read_vec2f(cur + layout.BDPT_VERTEX_UV))
        let pdir: f32 = mem.load_f32(pd)
        let pdf_fin: f32 = pdir * inv_d2
        pdf0 = pdf_fin
    }
    let nos: i32 = mem.load_i32(next + layout.BDPT_VERTEX_ON_SURFACE)
    if nos == 0 {
        return pdf0
    }
    let nng: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    let ac: f32 = linalg_shims.abs_dot_normal(nng, w)
    return pdf0 * ac
}

fn vertex_pdf_light_origin(sc: usize, power_ls: usize, cur: usize, next: usize) -> f32 {
    let pp: usize = mem.stack(4, 4)
    let pd: usize = mem.stack(4, 4)
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w0)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let w: rec.Vec3f = linalg_shims.vec3_normalize(w0)
    let is_inf_i: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_IS_INFINITE)
    if is_inf_i != 0 {
        let r_inf: f32 = infinite_light_density(sc, power_ls, w)
        return r_inf
    }
    let lid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_LIGHT_ID)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ok_l0: bool = lid >= 0
    let ok_l1: bool = lid < n_lights
    let ok_l2: bool = lights_2 != 0
    if !((ok_l0 && ok_l1) && ok_l2) {
        return 0.0 as f32
    }
    let ng: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    let os: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_ON_SURFACE)
    light_pdf_le(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, cp, ng, w, os, pp, pd, codec.read_vec2f(cur + layout.BDPT_VERTEX_UV))
    let ppos: f32 = mem.load_f32(pp)
    let pmf: f32 = lights.light_sampler_pmf(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), lid)
    return ppos * pmf
}

fn vertex_pdf(sc: usize, cur: usize, prev: usize, next: usize, lams: rec.F32x4) -> f32 {
    let cam_pp: usize = mem.stack(4, 4)
    let cam_pd: usize = mem.stack(4, 4)
    let t: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_KIND)
    if t == 1 {
        let rl: f32 = vertex_pdf_light(sc, cur, next)
        return rl
    }
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let wn0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let dn2: f32 = linalg_shims.vec3_len_sq(wn0)
    if !(dn2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let wn: rec.Vec3f = linalg_shims.vec3_normalize(wn0)
    if t == 0 {
        let cam: usize = sc + layout.PBRT_SCENE_CAMERA
        bdpt_camera_pdf_we(cam, sc + layout.PBRT_SCENE_FILM, mem.load_f32(cur + layout.BDPT_VERTEX_TIME), cp, wn, cam_pp, cam_pd)
        return vertex_convert_density(cur, mem.load_f32(cam_pd), next)
    }
    if prev == 0 {
        return 0.0 as f32
    }
    let pp: rec.Vec3f = codec.read_vec3f(prev + layout.BDPT_VERTEX_POSITION)
    let wp0: rec.Vec3f = linalg_shims.vec3_sub(pp, cp)
    let dp2: f32 = linalg_shims.vec3_len_sq(wp0)
    if !(dp2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let wp: rec.Vec3f = linalg_shims.vec3_normalize(wp0)
    if t == 3 {
        let pdf = scattering.hg_p(linalg_shims.vec3_dot(wp, wn), mem.load_f32(cur + layout.BDPT_VERTEX_PHASE_G))
        return vertex_convert_density(cur, pdf, next)
    }
    let ns: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_SHADING_NORMAL)
    let dpdu: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_DPDU)
    let uv: rec.Vec2f = codec.read_vec2f(cur + layout.BDPT_VERTEX_UV)
    var mid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_MATERIAL_ID)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    var mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let mok0: bool = mid >= 0
    let mok1: bool = mid < n_mats
    let mok2: bool = mats != 0
    if !((mok0 && mok1) && mok2) {
        return 0.0 as f32
    }
    let tri: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_TRIANGLE)
    let uvd: rec.TextureDiffs = codec.read_vertex_texture_diffs(cur)
    if diffuse.enabled(sc) {
        mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
        bxdf.diffuse_spectrum(mats, uvd.uv)
        mid = 0
    }
    let regularize: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_REGULARIZE)
    let bpdf: f32 = bxdf.bsdf_pdf_diff_reg(mats, mid, texs, cp, tri, ns, dpdu, uv, uvd, wp, wn, lams, regularize)
    let rs: f32 = vertex_convert_density(cur, bpdf, next)
    return rs
}

// Shared shadow-ray helper skipping Interface (kind == 6) null-scattering boundaries
pub fn scene_has_interface(sc: usize) -> i32 {
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let empty0: bool = nm <= 0
    if empty0 || (mats == 0) {
        return 0
    }
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= nm {
            exit_loop = 0
            break
        }
        let k: i32 = mem.load_i32(mats + i as i64 as usize * layout.PBRT_MATERIAL_SIZE)
        if k == 6 {
            exit_loop = 1
            break
        }
        let i1: i32 = i + 1
        i = i1
    }
    return (exit_loop != 0) as i32
}

fn bdpt_shadow_occluded_slow(sc: usize, ro0: rec.Vec3f, rd: rec.Vec3f, tmax0: f32, ray_time: f32) -> i32 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    var ro: rec.Vec3f = ro0
    var rem_t: f32 = tmax0
    var exit_loop: i32 = 0
    loop {
        if !(rem_t > 0.0 as f32) {
            exit_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, rem_t, si, ray_time)
        if hit == 0 {
            exit_loop = 0
            break
        }
        let mid: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let vm0: bool = mid >= 0
        let vm1: bool = mid < n_mats
        let vm2: bool = mats != 0
        if !((vm0 && vm1) && vm2) {
            exit_loop = 1
            break
        }
        let mk: i32 = mem.load_i32(mats + mid as i64 as usize * layout.PBRT_MATERIAL_SIZE)
        if mk != 6 {
            exit_loop = 1
            break
        }
        let thit: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
        let rem_next: f32 = rem_t - thit
        let nray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let nro: rec.Vec3f = nray.origin
        ro = nro
        rem_t = rem_next
    }
    return (exit_loop != 0) as i32
}

pub fn shadow_occluded_ex(sc: usize, ro0: rec.Vec3f, rd: rec.Vec3f, tmax0: f32, has_iface: i32, ray_time: f32) -> i32 {
    let no_if: bool = has_iface == 0
    if no_if {
        let occ_f: i32 = bvh.bvh_intersect_p_at(sc + layout.PBRT_SCENE_BVH, ro0, rd, tmax0, ray_time)
        return occ_f
    }
    let occ_s: i32 = bdpt_shadow_occluded_slow(sc, ro0, rd, tmax0, ray_time)
    return occ_s
}

fn shadow_occluded(sc: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    let hi: i32 = scene_has_interface(sc)
    let r: i32 = shadow_occluded_ex(sc, ro, rd, tmax, hi, 0.0)
    return r
}

fn set_vertex_medium(v: usize, medium: i32) {
    mem.store_i32(v + layout.BDPT_VERTEX_MEDIUM_INSIDE, medium)
    mem.store_i32(v + layout.BDPT_VERTEX_MEDIUM_OUTSIDE, medium)
}

fn seed_tracking_rng(rng: usize, samp_ctx: usize, fn_1d: usize) {
    let seq = ffi.sample_f32(fn_1d, samp_ctx)
    let offset = ffi.sample_f32(fn_1d, samp_ctx)
    sampling.seed_medium_rng(rng, seq, offset)
}

fn majorant_attenuation(sigma: rec.F32x4, distance: f32) -> rec.F32x4 {
    let dt = if distance < 3.4028235e38 as f32 { distance } else { 3.4028235e38 as f32 }
    return spectrum.fast_exp4(vec.fmul_f32x4(sigma, splat4(-dt)))
}

// SampleT_maj without emission. For a walk, sample modes on the sampler
// stream and return -1 for termination, 1 for scattering or 0 for escape
// from this segment. A shadow uses only null events and accumulates an
// additional spectral weight, normalized once after the last boundary.
fn track_segment(med: usize, ro: rec.Vec3f, rd: rec.Vec3f, limit: f32, lams: rec.F32x4, rng: usize, u0: f32, weight: usize, inv_weight: usize, samp_ctx: usize, fn_1d: usize, point: usize) -> i32 {
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 32)
    let cache = mem.stack(layout.MED_RAY_CACHE_SIZE, 32)
    let acc_d = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let acc_t = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let ray = media.normalize_majorant_ray(rd, limit)
    media.medium_nvdb_accs_init(med, acc_d, acc_t)
    media.medium_iter_init_cached(med, ro, ray.d, ray.t_max, lams, iter, cache, 0)
    let shadow = inv_weight != 0
    let one = splat4(1.0)
    var tm = one
    var beta = codec.read_f32x4(weight)
    var inv = one
    if shadow {
        inv = codec.read_f32x4(inv_weight)
    }
    var u = u0
    loop {
        let seg = media.medium_iter_next(iter)
        if seg.valid == 0 {
            break
        }
        let maj = seg.sigma_maj
        var t = seg.t_min
        if maj.x > 0.0 as f32 {
            loop {
                let next = t + sampling.sample_exponential(u, maj.x)
                u = film_camera.rng_uniform_f32(rng)
                if !(next < seg.t_max) {
                    break
                }
                tm = vec.fmul_f32x4(tm, majorant_attenuation(maj, next - t))
                let mp = media.medium_sample_point_ray(med, ro, ray.d, next, lams, acc_d, acc_t, cache)
                var scatter = false
                if !shadow {
                    let mode = media.medium_event_mode(mp.sigma_a.x, mp.sigma_s.x, maj.x, ffi.sample_f32(fn_1d, samp_ctx))
                    if mode == 0 {
                        return -1
                    }
                    scatter = mode == 1
                }
                var sigma = mp.sigma_s
                if !scatter {
                    sigma = spectrum.spec_clamp_zero(vec.fsub_f32x4(vec.fsub_f32x4(maj, mp.sigma_a), mp.sigma_s))
                }
                let pdf = tm.x * (if shadow { maj.x } else { sigma.x })
                if !(pdf > 0.0 as f32) {
                    return -1
                }
                let den = splat4(pdf)
                beta = vec.fmul_f32x4(beta, vec.fdiv_f32x4(vec.fmul_f32x4(tm, sigma), den))
                if scatter {
                    codec.write_f32x4(weight, beta)
                    codec.write_vec3f(point, ray_interaction.ray_at(ro, ray.d, next))
                    return 1
                }
                if shadow {
                    inv = vec.fmul_f32x4(inv, vec.fdiv_f32x4(vec.fmul_f32x4(tm, maj), den))
                }
                if spectrum.spec_is_black(beta) != 0 || spectrum.spec_is_black(inv) != 0 {
                    return -1
                }
                t = next
                tm = one
            }
        }
        tm = vec.fmul_f32x4(tm, majorant_attenuation(maj, seg.t_max - t))
    }
    if !(tm.x > 0.0 as f32) {
        return -1
    }
    let tail = vec.fdiv_f32x4(tm, splat4(tm.x))
    beta = vec.fmul_f32x4(beta, tail)
    if spectrum.spec_is_black(beta) != 0 {
        return -1
    }
    codec.write_f32x4(weight, beta)
    if shadow {
        inv = vec.fmul_f32x4(inv, tail)
        if spectrum.spec_is_black(inv) != 0 {
            return -1
        }
        codec.write_f32x4(inv_weight, inv)
    }
    return 0
}

pub fn bdpt_transmittance(sc: usize, v0: usize, v1: usize, lams: rec.F32x4, samp_ctx: usize, fn_1d: usize, has_iface: i32) -> rec.F32x4 {
    let ray_time = mem.load_f32(v0 + layout.BDPT_VERTEX_TIME)
    let p0 = codec.read_vec3f(v0 + layout.BDPT_VERTEX_POSITION)
    let e0 = codec.read_vec3f(v0 + layout.BDPT_VERTEX_POSITION_ERROR)
    let n0 = codec.read_vec3f(v0 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    let p1 = codec.read_vec3f(v1 + layout.BDPT_VERTEX_POSITION)
    let e1 = codec.read_vec3f(v1 + layout.BDPT_VERTEX_POSITION_ERROR)
    let n1 = codec.read_vec3f(v1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    var ro = ray_interaction.offset_ray_origin(p0, e0, n0, linalg_shims.vec3_sub(p1, p0))
    var rd = ray_interaction.shadow_direction(ro, p1, e1, n1)
    let one = splat4(1.0)
    if rd.x == 0.0 as f32 && rd.y == 0.0 as f32 && rd.z == 0.0 as f32 {
        return one
    }
    let inside = mem.load_i32(v0 + layout.BDPT_VERTEX_MEDIUM_INSIDE)
    let outside = mem.load_i32(v0 + layout.BDPT_VERTEX_MEDIUM_OUTSIDE)
    var medium = if linalg_shims.dot_normal(rd, n0) > 0.0 as f32 { outside } else { inside }
    let tree = sc + layout.PBRT_SCENE_BVH
    let nmedia = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let tmax = ray_interaction.shadow_t_max()
    if has_iface == 0 && (medium < 0 || medium >= nmedia) {
        if bvh.bvh_intersect_p_at(tree, ro, rd, tmax, ray_time) != 0 {
            return rec.zero_f32x4()
        }
        return one
    }
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let tr = mem.stack(32, 32)
    let inv = mem.stack(32, 32)
    let bound = mem.stack(8, 8)
    codec.write_f32x4(tr, one)
    codec.write_f32x4(inv, one)
    var seeded = false
    loop {
        let hit = bvh.bvh_intersect_at(tree, ro, rd, tmax, si, ray_time)
        var end = tmax
        if hit != 0 {
            let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
            let id = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
            if id < 0 || id >= mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS) || mats == 0 || mem.load_i32(mats + id as usize * layout.PBRT_MATERIAL_SIZE) != 6 {
                return rec.zero_f32x4()
            }
            end = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
        }
        if medium >= 0 && medium < nmedia {
            if !seeded {
                seed_tracking_rng(rng, samp_ctx, fn_1d)
                seeded = true
            }
            let med = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA) + medium as usize * layout.PBRT_MEDIUM_SIZE
            let delta = linalg_shims.vec3_sub(ray_interaction.ray_at(ro, rd, end), ro)
            let u = film_camera.rng_uniform_f32(rng)
            if track_segment(med, ro, delta, 1.0, lams, rng, u, tr, inv, samp_ctx, fn_1d, 0) < 0 {
                return rec.zero_f32x4()
            }
        }
        if hit == 0 {
            break
        }
        ray_interaction.inherit_medium(si, medium)
        let ray = ray_interaction.spawn_ray_to_interaction(si, p1, e1, n1, bound)
        ro = ray.origin
        rd = ray.direction
        medium = ray.medium
    }
    return vec.fdiv_f32x4(codec.read_f32x4(tr), splat4(spectrum.spec_avg(codec.read_f32x4(inv))))
}

fn bdpt_geometry(v0: usize, v1: usize) -> f32 {
    let p0: rec.Vec3f = codec.read_vec3f(v0 + layout.BDPT_VERTEX_POSITION)
    let p1: rec.Vec3f = codec.read_vec3f(v1 + layout.BDPT_VERTEX_POSITION)
    let d: rec.Vec3f = linalg_shims.vec3_sub(p0, p1)
    let d2: f32 = linalg_shims.vec3_len_sq(d)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let g0: f32 = 1.0 as f32 / d2
    let inv_d: f32 = ffi.sqrt_f32(g0)
    let dn: rec.Vec3f = linalg_shims.vec3_scale(d, inv_d)
    let s0: i32 = mem.load_i32(v0 + layout.BDPT_VERTEX_ON_SURFACE)
    var ga: f32 = 0.0
    if s0 != 0 {
        let ns0: rec.Vec3f = codec.read_vec3f(v0 + layout.BDPT_VERTEX_SHADING_NORMAL)
        let ac0: f32 = linalg_shims.abs_dot_normal(ns0, dn)
        let g1: f32 = g0 * ac0
        ga = g1
    } else {
        ga = g0
    }
    let s1: i32 = mem.load_i32(v1 + layout.BDPT_VERTEX_ON_SURFACE)
    var gf: f32 = 0.0
    if s1 != 0 {
        let ns1: rec.Vec3f = codec.read_vec3f(v1 + layout.BDPT_VERTEX_SHADING_NORMAL)
        let ac1: f32 = linalg_shims.abs_dot_normal(ns1, dn)
        let g2: f32 = ga * ac1
        gf = g2
    } else {
        gf = ga
    }
    return gf
}

// Trace bounces starting at path[1..max_verts-1]; path[0] is already initialized.
// Returns total vertex count in path (1 + bounces).
// Alwaysinline core specialized for direct sampler_get_1d/2d (BDPT) and generic callbacks (MLT).
fn bdpt_random_walk_core(sc: usize, packet: usize, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, fn_1d: usize, fn_2d: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, emitter: usize) -> i32 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let projected_ray: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    if !(max_verts > 1) {
        return 1
    }
    let lams = codec.read_f32x4(packet + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let walk_reg: i32 = mem.load_i32(sc + layout.PBRT_SCENE_REGULARIZE)
    let has_textures: bool = texs != 0
    // Eye and light subpaths share a shutter sample. Keep it on each
    // vertex for later reverse PDFs and lens connections.
    let path_time = mem.load_f32(path + layout.BDPT_VERTEX_TIME)
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let weight = mem.stack(32, 32)
    let point = mem.stack(layout.VEC3F_SIZE, 8)
    let phase_wi = mem.stack(layout.VEC3F_SIZE, 8)
    var medium = mem.load_i32(path + layout.BDPT_VERTEX_MEDIUM_INSIDE)
    let starts_live: bool = ray_diff != 0
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    var live: bool = starts_live
    var regularize: i32 = 0
    var idx: i32 = 1
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var beta: rec.F32x4 = beta0
    var pdf_fwd: f32 = pdf0
    var exit_loop: i32 = 0
    var idx_next: i32 = 0
    loop {
        let blk: i32 = spectrum.spec_is_black(beta)
        if blk != 0 {
            exit_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si, path_time)
        if medium >= 0 && medium < mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA) {
            let med = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA) + medium as usize * layout.PBRT_MEDIUM_SIZE
            let limit = if hit == 0 { mem.f32_from_bits(0x7f800000) } else { mem.load_f32(si + layout.SURFACE_INTERACTION_T) }
            seed_tracking_rng(rng, samp_ctx, fn_1d)
            let u = ffi.sample_f32(fn_1d, samp_ctx)
            codec.write_f32x4(weight, beta)
            let status = track_segment(med, ro, rd, limit, lams, rng, u, weight, 0, samp_ctx, fn_1d, point)
            if status < 0 {
                return idx
            }
            beta = codec.read_f32x4(weight)
            if status == 1 {
                let vertex = path + idx as usize * layout.BDPT_VERTEX_SIZE
                let previous = vertex - layout.BDPT_VERTEX_SIZE
                let p = codec.read_vec3f(point)
                if emitter != 0 && idx == 1 && !portal.accepts_first_scatter(emitter, p) {
                    return idx
                }
                let wo = linalg_shims.vec3_neg(rd)
                let g = mem.load_f32(med + layout.PBRT_MEDIUM_G)
                mem.fill(vertex, 0, layout.BDPT_VERTEX_SIZE)
                mem.store_i32(vertex + layout.BDPT_VERTEX_KIND, 3)
                mem.store_i32(vertex + layout.BDPT_VERTEX_MATERIAL_ID, -1)
                mem.store_i32(vertex + layout.BDPT_VERTEX_LIGHT_ID, -1)
                mem.store_f32(vertex + layout.BDPT_VERTEX_TIME, path_time)
                mem.store_f32(vertex + layout.BDPT_VERTEX_PHASE_G, g)
                set_vertex_medium(vertex, medium)
                codec.write_f32x4(vertex + layout.BDPT_VERTEX_BETA, beta)
                codec.write_vec3f(vertex + layout.BDPT_VERTEX_POSITION, p)
                codec.write_vec3f(vertex + layout.BDPT_VERTEX_WO, wo)
                mem.store_f32(vertex + layout.BDPT_VERTEX_PDF_FORWARD, vertex_convert_density(previous, pdf_fwd, vertex))
                idx = idx + 1
                if idx >= max_verts {
                    return idx
                }
                let phase_sample = ffi.sample_vec2f(fn_2d, samp_ctx)
                let pdf = scattering.hg_sample(wo, g, phase_sample, phase_wi)
                if !(pdf > 0.0 as f32) {
                    return idx
                }
                mem.store_f32(previous + layout.BDPT_VERTEX_PDF_REVERSE, vertex_convert_density(vertex, pdf, previous))
                // The HG phase value equals its sampling PDF.
                pdf_fwd = pdf
                ro = p
                rd = codec.read_vec3f(phase_wi)
                regularize = walk_reg
                live = false
                continue
            }
        }
        if hit != 0 {
            ray_interaction.inherit_medium(si, medium)
        }
        if hit == 0 {
            exit_loop = 1
            break
        }
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let m_ok0: bool = mat_id0 >= 0
        let m_ok1: bool = mat_id0 < n_mats
        let m_ok2: bool = mats != 0
        let m_ok: bool = (m_ok0 && m_ok1) && m_ok2
        var uvd: rec.TextureDiffs = rec.zero_texture_diffs()
        var can_carry: bool = false
        if m_ok && has_textures {
            var visit_approximate: bool = false
            if live {
                let incoming: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(ray_diff)
                codec.write_pbrt_ray_diff(projected_ray, incoming)
                let proj: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, projected_ray)
                let uv_proj: rec.TextureDiffs = proj.value
                if proj.flag {
                    uvd = uv_proj
                    can_carry = true
                } else {
                    visit_approximate = true
                }
            } else {
                visit_approximate = true
            }
            if visit_approximate {
                let uv_approx: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam, path_time, cam_md, diff_scale, si)
                uvd = uv_approx
                can_carry = false
            }
        } else {
            uvd = rec.zero_texture_diffs()
            can_carry = false
        }
        var mat_id: i32 = 0
        if m_ok {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            let is_mix_e: bool = mk0 == 9
            var mat_id_r: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if is_mix_e {
                let mat_id_rm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, texs, si, uvd)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id_r = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                } else {
                    mat_id = mat_id_rm
                }
            } else {
                mat_id_r = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk == 6 {
                    if live {
                        ray_interaction.skip_ray_diffs(si, ray_diff)
                    }
                    let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
                    medium = iray.medium
                    let iro: rec.Vec3f = iray.origin
                    ro = iro
                    continue
                }
                // GetBSDF selects the wavelength on the resolved material,
                // even at the depth limit or before a portal rejection.
                path_integrator.prepare_surface(mp, packet, false, false)
                let f17: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                let hb: bool = (f17 & - 16) != 0
                if hb {
                    materials.apply_bump_map_diff(mats, n_mats, texs, si, uvd)
                    mat_id = mat_id_r
                } else {
                    mat_id = mat_id_r
                }
            }
        } else {
            mat_id = mat_id0
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si)
        let si_pe: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
        let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let i64_value: i64 = idx as i64
        let im1: i64 = i64_value - 1
        let v: usize = path + i64_value as usize * layout.BDPT_VERTEX_SIZE
        let prev: usize = path + im1 as usize * layout.BDPT_VERTEX_SIZE
        let v1: usize = v + layout.BDPT_VERTEX_DELTA
        mem.store_i32(v + layout.BDPT_VERTEX_KIND, 2)
        mem.store_i32(v + layout.BDPT_VERTEX_MEDIUM_INSIDE, mem.load_i32(si + layout.SURFACE_INTERACTION_INSIDE))
        mem.store_i32(v + layout.BDPT_VERTEX_MEDIUM_OUTSIDE, mem.load_i32(si + layout.SURFACE_INTERACTION_OUTSIDE))
        mem.store_f32(v + layout.BDPT_VERTEX_TIME, path_time)
        mem.store_i32(v1, 0)
        codec.write_f32x4(v + layout.BDPT_VERTEX_BETA, beta)
        mem.store_f32(v + layout.BDPT_VERTEX_PDF_REVERSE, 0.0 as f32)
        codec.write_vec3f(v + layout.BDPT_VERTEX_POSITION, si_p)
        codec.write_vec3f(v + layout.BDPT_VERTEX_POSITION_ERROR, si_pe)
        codec.write_vec3f(v + layout.BDPT_VERTEX_WO, si_wo)
        codec.write_vec3f(v + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, si_n)
        codec.write_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL, si_ns)
        codec.write_vec3f(v + layout.BDPT_VERTEX_DPDU, si_dp)
        codec.write_vec2f(v + layout.BDPT_VERTEX_UV, si_uv)
        mem.store_i32(v + layout.BDPT_VERTEX_MATERIAL_ID, mat_id)
        mem.store_i32(v + layout.BDPT_VERTEX_LIGHT_ID, al_id)
        mem.store_i32(v + layout.BDPT_VERTEX_ON_SURFACE, 1)
        mem.store_i32(v + layout.BDPT_VERTEX_REGULARIZE, regularize)
        mem.store_i32(v + layout.BDPT_VERTEX_TRIANGLE, si_tri)
        if m_ok && diffuse.enabled(sc) {
            // Count even a terminal vertex's dimensions. Later connections
            // must see this same BSDF without advancing the sampler again.
            let rho_uc = ffi.sample_f32(fn_1d, samp_ctx)
            let rho_u = ffi.sample_vec2f(fn_2d, samp_ctx)
            let rho = bxdf.rho_sample(mats, mat_id, texs, si, uvd, lams, rho_uc, rho_u)
            mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
            bxdf.diffuse_spectrum(mats, rho)
            mat_id = 0
            // A sampled diffuse spectrum is texture independent. Use the
            // four UV differential lanes for it while the override is active.
            let cached = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rho, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
            codec.write_vertex_texture_diffs(v, cached)
        } else {
            codec.write_vertex_texture_diffs(v, uvd)
        }
        // Keep GetBSDF dimensions in sync even when the first surface is rejected.
        if emitter != 0 && idx == 1 && !portal.accepts_first_scatter(emitter, si_p) {
            return idx
        }
        mem.store_i32(v + layout.BDPT_VERTEX_IS_INFINITE, 0)
        let pf_conv: f32 = vertex_convert_density(prev, pdf_fwd, v)
        mem.store_f32(v + layout.BDPT_VERTEX_PDF_FORWARD, pf_conv)
        idx_next = idx + 1
        let reached: bool = idx_next >= max_verts
        if reached || !m_ok {
            exit_loop = 2
            break
        }
        let uc: f32 = ffi.sample_f32(fn_1d, samp_ctx)
        let u2: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
        let bs: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, u2, lams, mode, regularize)
        let bs_f: rec.F32x4 = bs.f
        let bs_wi: rec.Vec3f = bs.wi
        let bs_pdf: f32 = bs.pdf
        let bs_fl: i32 = bs.flags
        let fl_ok: bool = bs_fl != 0
        let pdf_ok: bool = bs_pdf > 0.0 as f32
        let fblk: i32 = spectrum.spec_is_black(bs_f)
        let nfblk: bool = fblk == 0
        if !((fl_ok && pdf_ok) && nfblk) {
            exit_loop = 2
            break
        }
        let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
        let csn: f32 = bdpt_correct_shading_normal(si_n, si_ns, si_wo, bs_wi, mode)
        let cos4_b: rec.F32x4 = splat4(cos_b)
        let pdf4_b: rec.F32x4 = splat4(bs_pdf)
        let weight_b: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b)
        let correction: rec.F32x4 = splat4(csn)
        let beta_next: rec.F32x4 = vec.fmul_f32x4(beta, vec.fmul_f32x4(weight_b, correction))
        let is_sp: bool = (bs_fl & 4) != 0
        var keep: bool = false
        var pdf_fwd_next: f32 = 0.0
        var pdf_rev_use: f32 = 0.0
        if is_sp {
            mem.store_i32(v1, 1)
            var carried: bool = false
            if can_carry {
                let spawned: bool = ray_interaction.specular_ray_diffs(si, projected_ray, uvd.uv, bs_wi, bs_fl, bs.eta)
                let continued: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(projected_ray)
                codec.write_pbrt_ray_diff(ray_diff, continued)
                carried = spawned
            } else {
                carried = false
            }
            keep = carried
            pdf_fwd_next = 0.0 as f32
            pdf_rev_use = 0.0 as f32
        } else {
            var pf_raw: f32 = 0.0
            if (bs_fl & 8) != 0 {
                let pf_p: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, bs_wi, lams, regularize)
                pf_raw = pf_p
            } else {
                pf_raw = bs_pdf
            }
            let pr_raw: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, bs_wi, si_wo, lams, regularize)
            keep = false
            pdf_fwd_next = pf_raw
            pdf_rev_use = pr_raw
        }
        let reg_next: i32 = if is_sp { regularize } else { walk_reg }
        let pr_conv: f32 = vertex_convert_density(v, pdf_rev_use, prev)
        mem.store_f32(prev + layout.BDPT_VERTEX_PDF_REVERSE, pr_conv)
        let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
        medium = nray.medium
        let nro: rec.Vec3f = nray.origin
        let nrd: rec.Vec3f = nray.direction
        live = keep
        regularize = reg_next
        idx = idx_next
        ro = nro
        rd = nrd
        beta = beta_next
        pdf_fwd = pdf_fwd_next
    }
    match exit_loop {
        0 => {
            return idx
        }
        1 => {
            if mode != 0 {
                return idx
            }
            let ve: usize = path + idx as i64 as usize * layout.BDPT_VERTEX_SIZE
            mem.fill(ve, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
            let e_pos: rec.Vec3f = linalg_shims.vec3_add(ro, rd)
            let e_n: rec.Vec3f = linalg_shims.vec3_neg(rd)
            mem.store_i32(ve + layout.BDPT_VERTEX_KIND, 1)
            set_vertex_medium(ve, medium)
            mem.store_f32(ve + layout.BDPT_VERTEX_TIME, path_time)
            codec.write_f32x4(ve + layout.BDPT_VERTEX_BETA, beta)
            mem.store_f32(ve + layout.BDPT_VERTEX_PDF_FORWARD, pdf_fwd)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_POSITION, e_pos)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, e_n)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_SHADING_NORMAL, e_n)
            mem.store_i32(ve + layout.BDPT_VERTEX_MATERIAL_ID, -1)
            mem.store_i32(ve + layout.BDPT_VERTEX_LIGHT_ID, -2)
            mem.store_i32(ve + layout.BDPT_VERTEX_IS_INFINITE, 1)
            return idx + 1
        }
        _ => {
            return idx_next
        }
    }
}

fn bdpt_random_walk_direct(sc: usize, packet: usize, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, emitter: usize) -> i32 {
    let r: i32 = bdpt_random_walk_core(sc, packet, ro0, rd0, samp_ctx, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), beta0, pdf0, max_verts, mode, path, cam_md, diff_scale, ray_diff, emitter)
    return r
}

fn bdpt_random_walk_generic(sc: usize, packet: usize, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, fn_1d: usize, fn_2d: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, emitter: usize) -> i32 {
    let r: i32 = bdpt_random_walk_core(sc, packet, ro0, rd0, samp_ctx, fn_1d, fn_2d, beta0, pdf0, max_verts, mode, path, cam_md, diff_scale, ray_diff, emitter)
    return r
}

// Camera differentials exist only on the eye walk. Raw-ray callers and
// light paths start with the camera-based approximation instead.
pub fn bdpt_camera_diffs(sc: usize, ray: rec.Ray, pf: rec.Vec2f, lens: rec.Vec2f, time: f32, scale: f32, storage_value: usize) -> usize {
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    if texs == 0 {
        return 0
    }
    film_camera.camera_ray_diffs(sc + layout.PBRT_SCENE_CAMERA, pf, lens, time, scale, ray.origin, ray.direction, storage_value)
    return storage_value
}

fn bdpt_gen_camera_subpath_core(sc: usize, ray: rec.Ray, packet: usize, samp_ctx: usize, fn_1d: usize, fn_2d: usize, use_direct: bool, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, cached: f32) -> i32 {
    let pdf_pos: usize = mem.stack(4, 4)
    let pdf_dir: usize = mem.stack(4, 4)
    if max_verts <= 0 {
        return 0
    }
    let rd: rec.Vec3f = ray.direction
    let rd_lsq: f32 = linalg_shims.vec3_len_sq(rd)
    if !(rd_lsq > 0.0 as f32) {
        return 0
    }
    mem.fill(path, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
    let ro: rec.Vec3f = ray.origin
    let one4: rec.F32x4 = splat4(1.0 as f32)
    mem.store_i32(path + layout.BDPT_VERTEX_KIND, 0)
    set_vertex_medium(path, ray.medium)
    mem.store_f32(path + layout.BDPT_VERTEX_TIME, ray.time)
    codec.write_f32x4(path + layout.BDPT_VERTEX_BETA, one4)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION, ro)
    mem.store_i32(path + layout.BDPT_VERTEX_MATERIAL_ID, -1)
    mem.store_i32(path + layout.BDPT_VERTEX_LIGHT_ID, -1)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    mem.store_f32(path + layout.BDPT_VERTEX_ORTHO_AREA, camera_area(cam))
    var pdir = cached
    if cached == 0.0 {
        bdpt_camera_pdf_we(cam, sc + layout.PBRT_SCENE_FILM, ray.time, ro, rd, pdf_pos, pdf_dir)
        pdir = mem.load_f32(pdf_dir)
    }
    var n: i32 = 0
    if use_direct {
        let nd: i32 = bdpt_random_walk_direct(sc, packet, ro, rd, samp_ctx, one4, pdir, max_verts, 0, path, cam_md, diff_scale, ray_diff, 0)
        n = nd
    } else {
        let ng: i32 = bdpt_random_walk_generic(sc, packet, ro, rd, samp_ctx, fn_1d, fn_2d, one4, pdir, max_verts, 0, path, cam_md, diff_scale, ray_diff, 0)
        n = ng
    }
    return n
}

fn bdpt_gen_camera_subpath_direct(sc: usize, ray: rec.Ray, packet: usize, samp: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, cached: f32) -> i32 {
    let r: i32 = bdpt_gen_camera_subpath_core(sc, ray, packet, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), true, max_verts, path, cam_md, diff_scale, ray_diff, cached)
    return r
}

pub fn bdpt_gen_camera_subpath_cached(sc: usize, ray: rec.Ray, packet: usize, samp_ctx: usize, fn_1d: usize, fn_2d: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, cached: f32) -> i32 {
    let r: i32 = bdpt_gen_camera_subpath_core(sc, ray, packet, samp_ctx, fn_1d, fn_2d, false, max_verts, path, cam_md, diff_scale, ray_diff, cached)
    return r
}

pub fn bdpt_gen_camera_subpath(sc: usize, ray: rec.Ray, packet: usize, samp_ctx: usize, fn_1d: usize, fn_2d: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let r: i32 = bdpt_gen_camera_subpath_cached(sc, ray, packet, samp_ctx, fn_1d, fn_2d, max_verts, path, cam_md, diff_scale, ray_diff, 0.0)
    return r
}

fn bdpt_gen_light_subpath_core(sc: usize, power_ls: usize, time: f32, packet: usize, samp_ctx: usize, fn_1d: usize, fn_2d: usize, use_direct: bool, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let p_l_a: usize = mem.stack(4, 4)
    let les: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    if max_verts <= 0 {
        return 0
    }
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if n_lights <= 0 {
        return 0
    }
    let u_ls: f32 = ffi.sample_f32(fn_1d, samp_ctx)
    let pick: rec.I32F32Result = lights.light_sampler_sample_remapped(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), u_ls, p_l_a)
    let lid: i32 = pick.a
    let p_l: f32 = mem.load_f32(p_l_a)
    let l_ok0: bool = lid >= 0
    let l_ok1: bool = lid < n_lights
    let l_ok2: bool = p_l > 0.0 as f32
    if !((l_ok0 && l_ok1) && l_ok2) {
        return 0
    }
    let ul0: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
    let ul1: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
    let u_tri: f32 = pick.b
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    if lights_2 == 0 {
        return 0
    }
    let lt: usize = lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE
    let lams = codec.read_f32x4(packet + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let ok_le: i32 = light_sample_le(lt, meshes, ul0, ul1, u_tri, lams, les)
    if ok_le == 0 {
        return 0
    }
    let le_L: rec.F32x4 = codec.read_f32x4(les + layout.LIGHT_LE_SAMPLE_RADIANCE)
    let le_p: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POINT)
    let le_d: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_DIRECTION)
    let le_n: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_NORMAL)
    let le_pp: f32 = mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF)
    let le_pd: f32 = mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF)
    let le_hn: i32 = mem.load_i32(les + layout.LIGHT_LE_SAMPLE_HAS_NORMAL)
    let pp_pos: bool = le_pp > 0.0 as f32
    let pd_pos: bool = le_pd > 0.0 as f32
    let lblk: i32 = spectrum.spec_is_black(le_L)
    let nlblk: bool = lblk == 0
    if !((pp_pos && pd_pos) && nlblk) {
        return 0
    }
    mem.fill(path, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
    let is_inf_l: i32 = light_is_infinite(lt)
    let pl_pos: f32 = p_l * le_pp
    let perr: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POSITION_ERROR)
    let le_uv: rec.Vec2f = codec.read_vec2f(les + layout.LIGHT_LE_SAMPLE_UV)
    let v3: usize = path + layout.BDPT_VERTEX_PDF_FORWARD
    mem.store_i32(path + layout.BDPT_VERTEX_KIND, 1)
    set_vertex_medium(path, if is_inf_l != 0 { -1 } else { mem.load_i32(lt + layout.PBRT_LIGHT_MEDIUM_ID) })
    mem.store_f32(path + layout.BDPT_VERTEX_TIME, time)
    codec.write_f32x4(path + layout.BDPT_VERTEX_BETA, le_L)
    mem.store_f32(v3, pl_pos)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION, le_p)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION_ERROR, perr)
    codec.write_vec3f(path + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, le_n)
    codec.write_vec3f(path + layout.BDPT_VERTEX_SHADING_NORMAL, le_n)
    codec.write_vec2f(path + layout.BDPT_VERTEX_UV, le_uv)
    mem.store_i32(path + layout.BDPT_VERTEX_MATERIAL_ID, -1)
    mem.store_i32(path + layout.BDPT_VERTEX_LIGHT_ID, lid)
    mem.store_i32(path + layout.BDPT_VERTEX_ON_SURFACE, le_hn)
    mem.store_i32(path + layout.BDPT_VERTEX_IS_INFINITE, is_inf_l)
    var acos: f32 = 0.0
    var ro_start: rec.Vec3f = rec.zero_vec3f()
    if le_hn != 0 {
        let acos_a: f32 = linalg_shims.abs_dot_normal(le_n, le_d)
        let ro_a: rec.Vec3f = ray_interaction.offset_ray_origin(le_p, perr, le_n, le_d)
        acos = acos_a
        ro_start = ro_a
    } else {
        acos = 1.0 as f32
        ro_start = le_p
    }
    let emitted = vec.fmul_f32x4(le_L, splat4(acos))
    let beta0 = vec.fdiv_f32x4(emitted, splat4(pl_pos * le_pd))
    var nv: i32 = 0
    if use_direct {
        let nvd: i32 = bdpt_random_walk_direct(sc, packet, ro_start, le_d, samp_ctx, beta0, le_pd, max_verts, 1, path, cam_md, diff_scale, 0, lt)
        nv = nvd
    } else {
        let nvg: i32 = bdpt_random_walk_generic(sc, packet, ro_start, le_d, samp_ctx, fn_1d, fn_2d, beta0, le_pd, max_verts, 1, path, cam_md, diff_scale, 0, lt)
        nv = nvg
    }
    if is_inf_l == 0 {
        return nv
    }
    if nv > 1 {
        let p1: usize = path + layout.BDPT_VERTEX_SIZE
        let p1_pf: usize = p1 + layout.BDPT_VERTEX_PDF_FORWARD
        let p1_ng_p: usize = p1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
        let p1_os: i32 = mem.load_i32(p1 + layout.BDPT_VERTEX_ON_SURFACE)
        var pf_i1_f: f32 = 0.0
        if p1_os != 0 {
            let p1_ng: rec.Vec3f = codec.read_vec3f(p1_ng_p)
            let ac_i1: f32 = linalg_shims.abs_dot_normal(le_d, p1_ng)
            let pf_i1: f32 = le_pp * ac_i1
            pf_i1_f = pf_i1
        } else {
            pf_i1_f = le_pp
        }
        mem.store_f32(p1_pf, pf_i1_f)
    }
    let inf_d: f32 = infinite_light_density(sc, power_ls, le_d)
    mem.store_f32(v3, inf_d)
    return nv
}

fn bdpt_gen_light_subpath_direct(sc: usize, power_ls: usize, time: f32, packet: usize, samp: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let r: i32 = bdpt_gen_light_subpath_core(sc, power_ls, time, packet, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), true, max_verts, path, cam_md, diff_scale)
    return r
}

pub fn bdpt_gen_light_subpath(sc: usize, power_ls: usize, time: f32, packet: usize, samp_ctx: usize, fn_1d: usize, fn_2d: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let r: i32 = bdpt_gen_light_subpath_core(sc, power_ls, time, packet, samp_ctx, fn_1d, fn_2d, false, max_verts, path, cam_md, diff_scale)
    return r
}

fn remap0(f: f32) -> f32 {
    let r: f32 = if (f < 0.0 as f32 || f > 0.0 as f32) { f } else { 1.0 as f32 }
    return r
}

// A distant light is also marked infinite, but has a delta direction.
fn portal_endpoint(sc: usize, endpoint: usize) -> bool {
    if mem.load_i32(endpoint + layout.BDPT_VERTEX_IS_INFINITE) == 0 || vertex_is_delta_light(sc, endpoint) {
        return false
    }
    let ids = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let base = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    if ids == 0 || base == 0 { return false }
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let n = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    var i: i32 = 0
    while i < count {
        let id = mem.load_i32(ids + i as usize * 4)
        if id >= 0 && id < n && mem.load_i32(base + id as usize * layout.PBRT_LIGHT_SIZE) == 8 {
            return true
        }
        i = i + 1
    }
    return false
}

// A valid factor may underflow to zero. Test D itself for support.
type DirectRatio {
    possible: bool
    factor: f32
}

// Only the s=1 technique uses the direct density D. All other strategies
// keep the original emission density E in the chain of probability ratios.
fn portal_ratio(sc: usize, power_ls: usize, light_verts: usize, pt: usize, ptm: usize, sampled: usize, s: i32, lams: rec.F32x4, direct_pdf: f32) -> DirectRatio {
    let neutral = DirectRatio { possible: true, factor: 1.0 }
    let excluded = DirectRatio { possible: false, factor: 1.0 }
    if s == 1 {
        if direct_pdf < 0.0 { return neutral }
        if !(direct_pdf > 0.0) { return excluded }
        let e = remap0(mem.load_f32(sampled + layout.BDPT_VERTEX_PDF_FORWARD))
        return DirectRatio { possible: true, factor: e / direct_pdf }
    }
    let endpoint = if s == 0 { pt } else { light_verts }
    if !portal_endpoint(sc, endpoint) { return neutral }
    var receiver = ptm
    var wi = rec.zero_vec3f()
    var emission: f32 = 0.0
    if s == 0 {
        wi = linalg_shims.vec3_neg(codec.read_vec3f(pt + layout.BDPT_VERTEX_GEOMETRIC_NORMAL))
        emission = mem.load_f32(pt + layout.BDPT_VERTEX_PDF_REVERSE)
    } else {
        let first = light_verts + layout.BDPT_VERTEX_SIZE
        let next = if s == 2 { pt } else { first + layout.BDPT_VERTEX_SIZE }
        wi = codec.read_vec3f(first + layout.BDPT_VERTEX_WO)
        emission = mem.load_f32(light_verts + layout.BDPT_VERTEX_PDF_FORWARD)
        // Reconstruct the camera-facing side for the direct-light offset
        // without changing the outgoing direction in the sampled light path.
        let p = codec.read_vec3f(first + layout.BDPT_VERTEX_POSITION)
        let q = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
        let temp = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
        mem.copy(temp, first, layout.BDPT_VERTEX_SIZE)
        codec.write_vec3f(temp + layout.BDPT_VERTEX_WO, linalg_shims.vec3_sub(q, p))
        receiver = temp
    }
    let ref = bdpt_light_origin(sc, receiver, lams)
    let direct = infinite_mixture(sc, power_ls, ref, wi, false, -1, 0.0)
    if !(direct > 0.0) { return excluded }
    return DirectRatio { possible: true, factor: direct / remap0(emission) }
}

pub fn bdpt_mis_weight(sc: usize, power_ls: usize, light_verts: usize, cam_verts: usize, sampled: usize, s: i32, t: i32, lams: rec.F32x4, splat_sc: f32, camera_pdf: f32, direct_pdf: f32) -> f32 {
    if (s + t) == 2 {
        return 1.0 as f32
    }
    let has_qs: bool = s > 0
    let has_pt: bool = t > 0
    let has_qsm: bool = s > 1
    let has_ptm: bool = t > 1
    let sm1: i32 = s - 1
    let tm1: i32 = t - 1
    let sm2: i32 = s - 2
    let tm2: i32 = t - 2
    let qs_arr: usize = if has_qs { light_verts + sm1 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let pt_arr: usize = if has_pt { cam_verts + tm1 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let qsm: usize = if has_qsm { light_verts + sm2 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let ptm: usize = if has_ptm { cam_verts + tm2 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let is_s1: bool = s == 1
    let is_t1: bool = t == 1
    let qs: usize = if is_s1 { sampled } else { qs_arr }
    let pt: usize = if is_t1 { sampled } else { pt_arr }
    var saved_pt_d: i32 = 0
    if has_pt {
        let pt_dp: usize = pt + layout.BDPT_VERTEX_DELTA
        let bak_pt_d: i32 = mem.load_i32(pt_dp)
        mem.store_i32(pt_dp, 0)
        saved_pt_d = bak_pt_d
    } else {
        saved_pt_d = 0
    }
    var saved_qs_d: i32 = 0
    if has_qs {
        let qs_dp: usize = qs + layout.BDPT_VERTEX_DELTA
        let bak_qs_d: i32 = mem.load_i32(qs_dp)
        mem.store_i32(qs_dp, 0)
        saved_qs_d = bak_qs_d
    } else {
        saved_qs_d = 0
    }
    var saved_pt_pr: f32 = 0.0
    if has_pt {
        let pt_prp: usize = pt + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_pt_pr: f32 = mem.load_f32(pt_prp)
        var np_pt: f32 = 0.0
        if has_qs {
            // Vertex::PDF reconstructs both directions from vertex positions.
            // The BSDF value used the stored outgoing direction. Even one
            // different bit can select a different layered PDF sample.
            np_pt = vertex_pdf(sc, qs, qsm, pt, lams)
        } else {
            let np_pt_0: f32 = vertex_pdf_light_origin(sc, power_ls, pt, ptm)
            np_pt = np_pt_0
        }
        mem.store_f32(pt_prp, np_pt)
        saved_pt_pr = bak_pt_pr
    } else {
        saved_pt_pr = 0.0 as f32
    }
    var saved_ptm_pr: f32 = 0.0
    if has_ptm {
        let ptm_prp: usize = ptm + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_ptm_pr: f32 = mem.load_f32(ptm_prp)
        var np_ptm: f32 = 0.0
        if has_qs {
            let np_ptm_s: f32 = vertex_pdf(sc, pt, qs, ptm, lams)
            np_ptm = np_ptm_s
        } else {
            let np_ptm_0: f32 = vertex_pdf_light(sc, pt, ptm)
            np_ptm = np_ptm_0
        }
        mem.store_f32(ptm_prp, np_ptm)
        saved_ptm_pr = bak_ptm_pr
    } else {
        saved_ptm_pr = 0.0 as f32
    }
    var saved_qs_pr: f32 = 0.0
    if has_qs {
        let qs_prp: usize = qs + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_qs_pr: f32 = mem.load_f32(qs_prp)
        let np_qs = if is_t1 { vertex_convert_density(pt, camera_pdf, qs) } else { vertex_pdf(sc, pt, ptm, qs, lams) }
        mem.store_f32(qs_prp, np_qs)
        saved_qs_pr = bak_qs_pr
    } else {
        saved_qs_pr = 0.0 as f32
    }
    var saved_qsm_pr: f32 = 0.0
    if has_qsm {
        let qsm_prp: usize = qsm + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_qsm_pr: f32 = mem.load_f32(qsm_prp)
        let np_qsm: f32 = vertex_pdf(sc, qs, pt, qsm, lams)
        mem.store_f32(qsm_prp, np_qsm)
        saved_qsm_pr = bak_qsm_pr
    } else {
        saved_qsm_pr = 0.0 as f32
    }
    let correction = portal_ratio(sc, power_ls, light_verts, pt, ptm, sampled, s, lams, direct_pdf)
    let ratio = correction.factor
    var ci: i32 = tm1
    var ri_c: f32 = 1.0 as f32
    var sum_c: f32 = 0.0 as f32
    var li: i32 = 0
    var ri_l: f32 = 0.0
    var sum_l: f32 = 0.0
    loop {
        if ci <= 0 {
            li = sm1
            ri_l = 1.0 as f32
            sum_l = sum_c
            break
        }
        let ci64: i64 = ci as i64
        let cim1: i64 = ci64 - 1
        let cv: usize = cam_verts + ci64 as usize * layout.BDPT_VERTEX_SIZE
        let cvm_dp: usize = (cam_verts + cim1 as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_DELTA
        let cv_pf: f32 = mem.load_f32(cv + layout.BDPT_VERTEX_PDF_FORWARD)
        let cv_pr: f32 = mem.load_f32(cv + layout.BDPT_VERTEX_PDF_REVERSE)
        let cv_d: i32 = mem.load_i32(cv + layout.BDPT_VERTEX_DELTA)
        let cvm_d: i32 = mem.load_i32(cvm_dp)
        let r_num: f32 = remap0(cv_pr)
        let r_den: f32 = remap0(cv_pf)
        let ri_c1 = ri_c * (r_num / r_den)
        let ri_c2 = if ci == 1 { ri_c1 / splat_sc } else { ri_c1 }
        let nd0: bool = cv_d == 0
        let both_nd: bool = nd0 && (cvm_d == 0)
        let direct_alt = s == 0 && ci == tm1
        let term = if direct_alt { ri_c2 * ratio } else { ri_c2 }
        let sum_c1: f32 = if both_nd && (!direct_alt || correction.possible) { sum_c + term } else { sum_c }
        let ci_next: i32 = ci - 1
        ci = ci_next
        ri_c = ri_c2
        sum_c = sum_c1
    }
    while !(li < 0) {
        let li64: i64 = li as i64
        let lv: usize = if is_s1 { sampled } else { light_verts + li64 as usize * layout.BDPT_VERTEX_SIZE }
        let lv_pf: f32 = mem.load_f32(lv + layout.BDPT_VERTEX_PDF_FORWARD)
        let lv_pr: f32 = mem.load_f32(lv + layout.BDPT_VERTEX_PDF_REVERSE)
        let lv_d: i32 = mem.load_i32(lv + layout.BDPT_VERTEX_DELTA)
        let lr_num: f32 = remap0(lv_pr)
        let lr_den: f32 = remap0(lv_pf)
        let ri_l1: f32 = ri_l * (lr_num / lr_den)
        var dl_prev_b: bool = false
        if li > 0 {
            let lvm_dp: usize = (light_verts + (li64 - 1) as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_DELTA
            let lvm_d: i32 = mem.load_i32(lvm_dp)
            let dlp_b: bool = lvm_d != 0
            dl_prev_b = dlp_b
        } else {
            let dl0_b: bool = vertex_is_delta_light(sc, lv)
            dl_prev_b = dl0_b
        }
        let lnd0: bool = lv_d == 0
        let lboth: bool = lnd0 && !dl_prev_b
        let direct_alt = li == 1
        let term = if direct_alt { ri_l1 * ratio } else { ri_l1 }
        let sum_l1: f32 = if lboth && (!direct_alt || correction.possible) { sum_l + term } else { sum_l }
        let li_next: i32 = li - 1
        li = li_next
        ri_l = ri_l1
        sum_l = sum_l1
    }
    let corrected = if is_s1 { sum_l * ratio } else { sum_l }
    let sum_fin: f32 = if is_t1 { corrected * splat_sc } else { corrected }
    let w_raw: f32 = 1.0 as f32 / (1.0 as f32 + sum_fin)
    let w_fin: f32 = if (w_raw - w_raw) == 0.0 as f32 && (!is_s1 || correction.possible) { w_raw } else { 0.0 as f32 }
    if has_qsm {
        mem.store_f32(qsm + layout.BDPT_VERTEX_PDF_REVERSE, saved_qsm_pr)
    }
    if has_qs {
        mem.store_f32(qs + layout.BDPT_VERTEX_PDF_REVERSE, saved_qs_pr)
    }
    if has_ptm {
        mem.store_f32(ptm + layout.BDPT_VERTEX_PDF_REVERSE, saved_ptm_pr)
    }
    if has_pt {
        mem.store_f32(pt + layout.BDPT_VERTEX_PDF_REVERSE, saved_pt_pr)
    }
    if has_qs {
        mem.store_i32(qs + layout.BDPT_VERTEX_DELTA, saved_qs_d)
    }
    if !has_pt {
        return w_fin
    }
    mem.store_i32(pt + layout.BDPT_VERTEX_DELTA, saved_pt_d)
    return w_fin
}

fn bdpt_connect_core(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize, has_iface: i32, splat_sc: f32, out_mis: usize) -> rec.F32x4 {
    var camera_pdf: f32 = 0.0
    // Negative means that the sampled strategy needs no portal correction.
    var direct_pdf: f32 = -1.0
    let sampled: usize = mem.stack(layout.BDPT_VERTEX_SIZE, 16)
    let cs: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let p_l_a: usize = mem.stack(4, 4)
    let err_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let nl_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    mem.store_i32(out_has_praster, 0)
    let s_neg: bool = s < 0
    let t_lt1: bool = t < 1
    let s0_t1_a: bool = s == 0
    let s0_bad: bool = s0_t1_a && (t < 2)
    let s1_t1_a: bool = s == 1
    let s11_bad: bool = s1_t1_a && (t == 1)
    let st_b0: bool = s_neg || t_lt1
    if st_b0 || (s0_bad || s11_bad) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let t_gt1: bool = t > 1
    if t_gt1 && (s != 0) {
        let ct_tp: usize = (cam_verts + (t - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_KIND
        let ct_t: i32 = mem.load_i32(ct_tp)
        if ct_t == 1 {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
    }
    var L_raw: rec.F32x4 = rec.zero_f32x4()
    if s == 0 {
        let tm1_0: i32 = t - 1
        let tm2_0: i32 = t - 2
        let pt_0: usize = cam_verts + tm1_0 as i64 as usize * layout.BDPT_VERTEX_SIZE
        let ptm_0: usize = cam_verts + tm2_0 as i64 as usize * layout.BDPT_VERTEX_SIZE
        let pt0_isl: bool = vertex_is_light(pt_0)
        if !pt0_isl {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let le_0: rec.F32x4 = vertex_le(sc, pt_0, ptm_0, lams)
        let b_0: rec.F32x4 = codec.read_f32x4(pt_0 + layout.BDPT_VERTEX_BETA)
        let L_s0: rec.F32x4 = vec.fmul_f32x4(le_0, b_0)
        L_raw = L_s0
    } else {
        if t == 1 {
            let qs_1: usize = light_verts + (s - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE
            let qs1_c: bool = vertex_is_connectible(sc, qs_1, lams)
            if !qs1_c {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let u_c1: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
            let cam: usize = sc + layout.PBRT_SCENE_CAMERA
            let qs1_p: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_POSITION)
            let ok_c1: i32 = bdpt_camera_sample_wi(cam, sc + layout.PBRT_SCENE_FILM, mem.load_f32(qs_1 + layout.BDPT_VERTEX_TIME), qs1_p, u_c1, cs)
            if ok_c1 == 0 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let cs_Wi: f32 = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT)
            let cs_dir: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_WI)
            let cs_pdf: f32 = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_PDF)
            let cs_pr: rec.Vec2f = codec.read_vec2f(cs + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
            let cs_pl: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
            let cs_nl: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL)
            if !(cs_pdf > 0.0 as f32) {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            mem.fill(sampled, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
            codec.write_vec2f(out_praster, cs_pr)
            mem.store_i32(out_has_praster, 1)
            camera_pdf = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF)
            mem.store_f32(sampled + layout.BDPT_VERTEX_ORTHO_AREA, camera_area(cam))
            let c_beta: rec.F32x4 = splat4(cs_Wi / cs_pdf)
            mem.store_i32(sampled + layout.BDPT_VERTEX_KIND, 0)
            set_vertex_medium(sampled, mem.load_i32(cam + layout.PBRT_CAMERA_MEDIUM_ID))
            mem.store_f32(sampled + layout.BDPT_VERTEX_TIME, mem.load_f32(qs_1 + layout.BDPT_VERTEX_TIME))
            codec.write_f32x4(sampled + layout.BDPT_VERTEX_BETA, c_beta)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION, cs_pl)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, cs_nl)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_SHADING_NORMAL, cs_nl)
            mem.store_i32(sampled + layout.BDPT_VERTEX_MATERIAL_ID, -1)
            mem.store_i32(sampled + layout.BDPT_VERTEX_LIGHT_ID, -1)
            mem.store_i32(sampled + layout.BDPT_VERTEX_ON_SURFACE, 1)
            let qs1_b: rec.F32x4 = codec.read_f32x4(qs_1 + layout.BDPT_VERTEX_BETA)
            let qs1_f: rec.F32x4 = vertex_f(sc, qs_1, sampled, lams, 1)
            let lt1_1: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(qs1_b, qs1_f), c_beta)
            let qs1_os: i32 = mem.load_i32(qs_1 + layout.BDPT_VERTEX_ON_SURFACE)
            var lt1_2: rec.F32x4 = rec.zero_f32x4()
            if qs1_os != 0 {
                let qs1_wo: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_WO)
                let qs1_ng: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
                let qs1_ns: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_SHADING_NORMAL)
                let ac_t1: f32 = linalg_shims.abs_dot_normal(cs_dir, qs1_ns)
                let csn_t1: f32 = bdpt_correct_shading_normal(qs1_ng, qs1_ns, qs1_wo, cs_dir, 1)
                let projected = vec.fmul_f32x4(lt1_1, splat4(ac_t1))
                lt1_2 = vec.fmul_f32x4(projected, splat4(csn_t1))
            } else {
                lt1_2 = lt1_1
            }
            let t1_blk: i32 = spectrum.spec_is_black(lt1_2)
            if t1_blk != 0 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let tr_t1 = bdpt_transmittance(sc, qs_1, sampled, lams, samp_ctx, fn_1d, has_iface)
            let vcsc: rec.F32x4 = splat4(splat_sc)
            let L_t1: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(lt1_2, tr_t1), vcsc)
            L_raw = L_t1
        } else {
            if s == 1 {
                let pt_1: usize = cam_verts + (t - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE
                let pt1_c: bool = vertex_is_connectible(sc, pt_1, lams)
                if !pt1_c {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let u_ls1: f32 = ffi.sample_f32(fn_1d, samp_ctx)
                let pick1: rec.I32F32Result = lights.light_sampler_sample_remapped(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), u_ls1, p_l_a)
                let lid1: i32 = pick1.a
                let p_l1: f32 = mem.load_f32(p_l_a)
                let n_lights1: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
                let ok_l10: bool = lid1 >= 0
                let ok_l10b: bool = lid1 < n_lights1
                let ok_l11: bool = p_l1 > 0.0 as f32
                if !((ok_l10 && ok_l10b) && ok_l11) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let u_l2: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
                let u_lt1: f32 = pick1.b
                let lights1: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let meshes1: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                if lights1 == 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let lt1: usize = lights1 + lid1 as i64 as usize * layout.PBRT_LIGHT_SIZE
                let pt1_p: rec.Vec3f = bdpt_light_origin(sc, pt_1, lams)
                let pt1_ns: rec.Vec3f = codec.read_vec3f(pt_1 + layout.BDPT_VERTEX_SHADING_NORMAL)
                mem.fill(sampled, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
                let ls1: rec.LightLiSample = lights.bdpt_sample_li_uv(lt1, meshes1, pt1_p, pt1_ns, u_l2, u_lt1, lams, nl_a, err_a, sampled + layout.BDPT_VERTEX_UV)
                let ls1_L: rec.F32x4 = ls1.radiance
                let ls1_wi: rec.Vec3f = ls1.wi
                let ls1_pdf: f32 = ls1.pdf
                let ls1_pl: rec.Vec3f = ls1.point
                let nl1 = codec.read_vec3f(nl_a)
                if !direct_sample_valid(lt1, pt_1, ls1, nl1) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let kind1: i32 = mem.load_i32(lt1)
                let is_inf1: i32 = light_is_infinite(lt1)
                let perr1: rec.Vec3f = codec.read_vec3f(err_a)
                let l_beta1 = vec.fdiv_f32x4(ls1_L, splat4(ls1_pdf * p_l1))
                mem.store_i32(sampled + layout.BDPT_VERTEX_KIND, 1)
                set_vertex_medium(sampled, if is_inf1 != 0 { -1 } else { mem.load_i32(lt1 + layout.PBRT_LIGHT_MEDIUM_ID) })
                mem.store_f32(sampled + layout.BDPT_VERTEX_TIME, mem.load_f32(cam_verts + layout.BDPT_VERTEX_TIME))
                codec.write_f32x4(sampled + layout.BDPT_VERTEX_BETA, l_beta1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION, ls1_pl)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION_ERROR, perr1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, nl1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_SHADING_NORMAL, nl1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_MATERIAL_ID, -1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_LIGHT_ID, lid1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_ON_SURFACE, (kind1 == 3) as i32)
                mem.store_i32(sampled + layout.BDPT_VERTEX_IS_INFINITE, is_inf1)
                let pf_s1: f32 = vertex_pdf_light_origin(sc, power_ls, sampled, pt_1)
                mem.store_f32(sampled + layout.BDPT_VERTEX_PDF_FORWARD, pf_s1)
                let pt1_b: rec.F32x4 = codec.read_f32x4(pt_1 + layout.BDPT_VERTEX_BETA)
                let pt1_f: rec.F32x4 = vertex_f(sc, pt_1, sampled, lams, 0)
                let ls1_1: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(pt1_b, pt1_f), l_beta1)
                let pt1_os: i32 = mem.load_i32(pt_1 + layout.BDPT_VERTEX_ON_SURFACE)
                var L_s1: rec.F32x4 = rec.zero_f32x4()
                if pt1_os != 0 {
                    let ac_s1: f32 = linalg_shims.abs_dot_normal(ls1_wi, pt1_ns)
                    let vac_s1: rec.F32x4 = splat4(ac_s1)
                    let ls1_c: rec.F32x4 = vec.fmul_f32x4(ls1_1, vac_s1)
                    L_s1 = ls1_c
                } else {
                    L_s1 = ls1_1
                }
                let s1_blk: i32 = spectrum.spec_is_black(L_s1)
                if s1_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let tr_s1 = bdpt_transmittance(sc, pt_1, sampled, lams, samp_ctx, fn_1d, has_iface)
                L_raw = vec.fmul_f32x4(L_s1, tr_s1)
                if portal_endpoint(sc, sampled) {
                    direct_pdf = infinite_mixture(sc, power_ls, pt1_p, ls1_wi, false, lid1, ls1_pdf)
                }
            } else {
                let sm1_g: i32 = s - 1
                let tm1_g: i32 = t - 1
                let qs_g: usize = light_verts + sm1_g as i64 as usize * layout.BDPT_VERTEX_SIZE
                let pt_g: usize = cam_verts + tm1_g as i64 as usize * layout.BDPT_VERTEX_SIZE
                let qsg_c: bool = vertex_is_connectible(sc, qs_g, lams)
                let ptg_c: bool = vertex_is_connectible(sc, pt_g, lams)
                if !(qsg_c && ptg_c) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let qsg_b: rec.F32x4 = codec.read_f32x4(qs_g + layout.BDPT_VERTEX_BETA)
                let ptg_b: rec.F32x4 = codec.read_f32x4(pt_g + layout.BDPT_VERTEX_BETA)
                let fq: rec.F32x4 = vertex_f(sc, qs_g, pt_g, lams, 1)
                let fq_blk: i32 = spectrum.spec_is_black(fq)
                if fq_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let fp: rec.F32x4 = vertex_f(sc, pt_g, qs_g, lams, 0)
                let lg2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(qsg_b, fq), fp), ptg_b)
                let g_blk: i32 = spectrum.spec_is_black(lg2)
                if g_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let gv: f32 = bdpt_geometry(qs_g, pt_g)
                if !(gv > 0.0 as f32) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let qsg_os: i32 = mem.load_i32(qs_g + layout.BDPT_VERTEX_ON_SURFACE)
                var corrected = lg2
                if qsg_os != 0 {
                    let qsg_p: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_POSITION)
                    let ptg_p: rec.Vec3f = codec.read_vec3f(pt_g + layout.BDPT_VERTEX_POSITION)
                    let qsg_wo: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_WO)
                    let qsg_ng: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
                    let qsg_ns: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_SHADING_NORMAL)
                    let dq2p: rec.Vec3f = linalg_shims.vec3_sub(ptg_p, qsg_p)
                    let wq2p: rec.Vec3f = linalg_shims.vec3_normalize(dq2p)
                    let csn_g: f32 = bdpt_correct_shading_normal(qsg_ng, qsg_ns, qsg_wo, wq2p, 1)
                    corrected = vec.fmul_f32x4(lg2, splat4(csn_g))
                    if spectrum.spec_is_black(corrected) != 0 {
                        return rec.zero_f32x4()
                    }
                }
                let tr_g = bdpt_transmittance(sc, qs_g, pt_g, lams, samp_ctx, fn_1d, has_iface)
                let vgv = vec.fmul_f32x4(splat4(gv), tr_g)
                let L_gen: rec.F32x4 = vec.fmul_f32x4(corrected, vgv)
                L_raw = L_gen
            }
        }
    }
    let r_blk: i32 = spectrum.spec_is_black(L_raw)
    if r_blk != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let mw: f32 = bdpt_mis_weight(sc, power_ls, light_verts, cam_verts, sampled, s, t, lams, splat_sc, camera_pdf, direct_pdf)
    if out_mis != 0 {
        mem.store_f32(out_mis, mw)
    }
    let vmw: rec.F32x4 = splat4(mw)
    return vec.fmul_f32x4(L_raw, vmw)
}

fn bdpt_connect_direct(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp: usize, out_praster: usize, out_has_praster: usize, has_iface: i32, splat_sc: f32, out_mis: usize) -> rec.F32x4 {
    let r: rec.F32x4 = bdpt_connect_core(sc, power_ls, lams, light_verts, cam_verts, s, t, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), out_praster, out_has_praster, has_iface, splat_sc, out_mis)
    return r
}

pub fn bdpt_connect_ex(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize, has_iface: i32) -> rec.F32x4 {
    let splat_scale = bdpt_compute_splat_scale(sc, mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 8)
    let r: rec.F32x4 = bdpt_connect_core(sc, power_ls, lams, light_verts, cam_verts, s, t, samp_ctx, fn_1d, fn_2d, out_praster, out_has_praster, has_iface, splat_scale, 0)
    return r
}

fn bdpt_connect(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize) -> rec.F32x4 {
    let hi: i32 = scene_has_interface(sc)
    let r: rec.F32x4 = bdpt_connect_ex(sc, power_ls, lams, light_verts, cam_verts, s, t, samp_ctx, fn_1d, fn_2d, out_praster, out_has_praster, hi)
    return r
}

// Return {camera, light, allocation}. The two disjoint paths each have room
// for maxDepth + 2 vertices. Stack space is only an optimization, not a limit.
pub fn bdpt_paths(local: usize, depth: i32) -> rec.AddrAddrAddrResult {
    let md: i32 = if depth < 0 { 0 } else { depth }
    if !(md > 2147483644) {
        var visit_paths: bool = false
        let count: i64 = md as u32 as i64 + 2
        var cam: usize = 0
        var heap: usize = 0
        if count as usize <= layout.BDPT_LOCAL_PATH_BYTES / (2 * layout.BDPT_VERTEX_SIZE) {
            cam = local
            heap = 0
            visit_paths = true
        } else {
            let mem_value: usize = ffi.lml_alloc(((count << 1) as usize * layout.BDPT_VERTEX_SIZE) as i64)
            if mem_value != 0 {
                cam = mem_value
                heap = mem_value
                visit_paths = true
            }
        }
        if visit_paths {
            let a: rec.AddrAddrAddrResult = rec.AddrAddrAddrResult { a: cam, b: 0, c: 0 }
            let b: rec.AddrAddrAddrResult = vec.with_addr_addr_addr_result_1(a, cam + count as usize * layout.BDPT_VERTEX_SIZE)
            let result: rec.AddrAddrAddrResult = vec.with_addr_addr_addr_result_2(b, heap)
            return result
        }
    }
    args_log.error_exit(mem.literal("BDPT path storage exceeds the available size"))
    return rec.zero_addr_addr_addr_result()
}

// Strategy films share the main film's crop, response, filter, color space
// and output precision. Each owns only its RGB accumulation buffers.
pub fn strategy_index(s: i32, t: i32) -> usize {
    let depth = s + t - 2
    return (s + depth * (5 + depth) / 2) as usize
}

// Diagnostic depth is capped at five, so every index fits a digit.
fn strategy_name(name: usize, depth: i32, s: i32, t: i32) {
    mem.copy(name, mem.literal("bdpt_d00_s00_t00.exr"), 21)
    mem.store_u8(name + 7, (48 + depth) as u8)
    mem.store_u8(name + 11, (48 + s) as u8)
    mem.store_u8(name + 15, (48 + t) as u8)
}

fn strategy_failed(sc: usize, films: usize, depth: i32, s: i32, t: i32, reason: usize) -> bool {
    let name = mem.stack(32, 8)
    strategy_name(name, depth, s, t)
    image_output.report(name, reason)
    finish_strategies(sc, films, 1.0, false)
    return false
}

// A null output is valid only when visualization is disabled. Publish the
// array after all requested films have their own accumulation buffers.
pub fn strategy_films(sc: usize, out: usize) -> bool {
    mem.store_usize(out, 0)
    let flags = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let max_depth = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    if (flags & 3) == 0 || max_depth < 0 || max_depth > 5 {
        return true
    }
    let slots = (1 + max_depth) * (6 + max_depth) / 2
    let films = ffi.lml_alloc_zero(slots as i64 * layout.PBRT_FILM_SIZE as i64)
    if films == 0 {
        return strategy_failed(sc, films, 0, 0, 2, mem.literal("could not allocate BDPT strategy films"))
    }
    let source = sc + layout.PBRT_SCENE_FILM
    let width = mem.load_i32(source + layout.PBRT_FILM_WIDTH)
    let height = mem.load_i32(source + layout.PBRT_FILM_HEIGHT)
    // Use the same pixel limit as film_init before scaling to byte counts.
    let count = width as i64 * height as i64
    if width <= 0 || height <= 0 || count > 268435456 {
        return strategy_failed(sc, films, 0, 0, 2, mem.literal("invalid BDPT strategy film size"))
    }
    let output_flags = mem.load_i32(source + layout.PBRT_FILM_FLAGS) & - 2056
    var depth: i32 = 0
    while depth <= max_depth {
        var s: i32 = 0
        while s <= depth + 1 {
            let t = depth + 2 - s
            if s != 1 || t != 1 {
                let film = films + strategy_index(s, t) * layout.PBRT_FILM_SIZE
                let pixels = ffi.lml_alloc_zero_with_hugepage_hint(count << 5)
                if pixels == 0 {
                    return strategy_failed(sc, films, depth, s, t, mem.literal("could not allocate BDPT strategy pixels"))
                }
                mem.copy(film, source, layout.PBRT_FILM_SIZE)
                mem.store_i32(film + layout.PBRT_FILM_FLAGS, output_flags)
                mem.store_usize(film + layout.PBRT_FILM_PIXELS, pixels)
                mem.store_usize(film + layout.PBRT_FILM_SPLATS, 0)
                mem.store_usize(film + layout.PBRT_FILM_AUX, 0)
                if t == 1 {
                    film_camera.film_alloc_splats(film)
                    if mem.load_usize(film + layout.PBRT_FILM_SPLATS) == 0 {
                        return strategy_failed(sc, films, depth, s, t, mem.literal("could not allocate BDPT strategy splats"))
                    }
                }
            }
            s = s + 1
        }
        depth = depth + 1
    }
    mem.store_usize(out, films)
    return true
}

pub fn finish_strategies(sc: usize, films: usize, scale: f32, write: bool) -> bool {
    if films == 0 {
        return true
    }
    var saved = true
    let temp = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let name = mem.stack(32, 8)
    mem.copy(temp, sc, layout.PBRT_SCENE_SIZE)
    let max_depth = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    var depth: i32 = 0
    while depth <= max_depth {
        var s: i32 = 0
        while s <= depth + 1 {
            let t = depth + 2 - s
            let film = films + strategy_index(s, t) * layout.PBRT_FILM_SIZE
            if mem.load_usize(film + layout.PBRT_FILM_PIXELS) != 0 {
                if write && saved {
                    strategy_name(name, depth, s, t)
                    mem.copy(temp + layout.PBRT_SCENE_FILM, film, layout.PBRT_FILM_SIZE)
                    if scene.scene_write_film(temp, name, scale) == 0 {
                        saved = false
                    }
                }
                film_camera.film_free(film)
            }
            s = s + 1
        }
        depth = depth + 1
    }
    ffi.lml_free(films)
    return saved
}

fn finite_spectrum(v: rec.F32x4) -> bool {
    return v.x - v.x == 0.0 && v.y - v.y == 0.0 && v.z - v.z == 0.0 && v.w - v.w == 0.0
}

fn bdpt_li_ex(sc: usize, power_ls: usize, ray: rec.Ray, packet: usize, samp: usize, has_iface: i32, splat_sc: f32, cam_verts: usize, light_verts: usize, cam_md: usize, diff_scale: f32, ray_diff: usize, cached: f32, camera_weight: f32, strategies: usize, px: i32, py: i32, filter_weight: f32) -> rec.F32x4 {
    let pr_new = mem.stack(layout.VEC2F_SIZE, 8)
    let has_pr = mem.stack(4, 8)
    let mis = mem.stack(4, 4)
    let md = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let max_depth = if md < 0 { 0 } else { md }
    let max_cam = max_depth + 2
    let max_light = max_depth + 1
    var n_cam: i32 = 1
    if camera_weight > 0.0 {
        n_cam = bdpt_gen_camera_subpath_direct(sc, ray, packet, samp, max_cam, cam_verts, cam_md, diff_scale, ray_diff, cached)
    } else {
        // A vignetted primary ray does not preclude a sampled t=1 connection.
        mem.fill(cam_verts, 0, layout.BDPT_VERTEX_SIZE)
        mem.store_f32(cam_verts + layout.BDPT_VERTEX_TIME, ray.time)
    }
    let emitted = bdpt_gen_light_subpath_direct(sc, power_ls, ray.time, packet, samp, max_light, light_verts, cam_md, diff_scale)
    // Both walks share the wavelength PDF. All strategies, including the
    // independent s=1 draw, use the packet after the light walk.
    let swl = codec.read_sampled_wavelengths(packet)
    let lams = swl.lambda
    // Direct illumination samples its own light even if emission failed.
    let n_light = if emitted < 1 { 1 } else { emitted }
    let film = sc + layout.PBRT_SCENE_FILM
    let weights = (mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT) & 2) != 0
    let last_cam = if strategies != 0 { max_cam } else { n_cam }
    var total = rec.zero_f32x4()
    var t: i32 = 1
    while t <= last_cam {
        let last_light = if strategies != 0 && t > 1 { max_cam - t } else { n_light }
        var s: i32 = 0
        while s <= last_light {
            let depth = s + t - 2
            if depth >= 0 && depth <= max_depth && (s != 1 || t != 1) {
                mem.store_i32(has_pr, 0)
                mem.store_f32(mis, 0.0)
                var path = rec.zero_f32x4()
                if t <= n_cam && s <= n_light {
                    path = bdpt_connect_direct(sc, power_ls, lams, light_verts, cam_verts, s, t, samp, pr_new, has_pr, has_iface, splat_sc, mis)
                }
                let splat = t == 1 && mem.load_i32(has_pr) != 0 && spectrum.spec_is_black(path) == 0 && finite_spectrum(path)
                if strategies != 0 {
                    let output = strategies + strategy_index(s, t) * layout.PBRT_FILM_SIZE
                    if mem.load_usize(output + layout.PBRT_FILM_PIXELS) != 0 {
                        let mw = mem.load_f32(mis)
                        let value = if weights || mw == 0.0 { path } else { vec.fdiv_f32x4(path, splat4(mw)) }
                        if t == 1 {
                            if splat && finite_spectrum(value) {
                                film_camera.film_add_splat_f(output, codec.read_vec2f(pr_new), value, swl)
                            }
                        } else {
                            // Include zero-valued samples in the filter denominator.
                            film_camera.film_add_sample(output, px, py, vec.fmul_f32x4(value, splat4(camera_weight)), swl, filter_weight)
                        }
                    }
                }
                if t != 1 {
                    total = vec.fadd_f32x4(total, path)
                } else if splat {
                    film_camera.film_add_splat_f(film, codec.read_vec2f(pr_new), path, swl)
                }
            }
            s = s + 1
        }
        t = t + 1
    }
    let scaled = vec.fmul_f32x4(total, splat4(camera_weight))
    return if finite_spectrum(scaled) { scaled } else { rec.zero_f32x4() }
}

pub fn bdpt_li(sc: usize, power_ls: usize, ray: rec.Ray, packet: usize, samp: usize) -> rec.F32x4 {
    let local_paths: usize = mem.stack(layout.BDPT_LOCAL_PATH_BYTES, 16)
    let min_diffs: usize = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 4)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, min_diffs)
    let count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let scale: f32 = film_camera.camera_diff_scale(count)
    let fixed: bool = scene.scene_jitter_disabled(sc, 1)
    let ds: f32 = if fixed { 1.0 as f32 } else { scale }
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let paths: rec.AddrAddrAddrResult = bdpt_paths(local_paths, max_depth)
    let hi: i32 = scene_has_interface(sc)
    let splat_scale = bdpt_compute_splat_scale(sc, false)
    let r: rec.F32x4 = bdpt_li_ex(sc, power_ls, ray, packet, samp, hi, splat_scale, paths.a, paths.b, min_diffs, ds, 0, 0.0, 1.0, 0, 0, 0, 1.0)
    ffi.lml_free(paths.c)
    return r
}

fn bdpt_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let rd_storage: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let local_paths: usize = mem.stack(layout.BDPT_LOCAL_PATH_BYTES, 16)
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let cached = mem.stack(4, 4)
    let w_cam_a: usize = mem.stack(4, 4)
    let cmd_p: usize = vctx + layout.BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS
    let sc: usize = mem.load_usize(vctx + layout.BDPT_RENDER_CTX_SCENE)
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let paths: rec.AddrAddrAddrResult = bdpt_paths(local_paths, max_depth)
    let cam_verts: usize = paths.a
    let light_verts: usize = paths.b
    let heap: usize = paths.c
    let power_ls: usize = mem.load_usize(vctx + layout.BDPT_RENDER_CTX_POWER_SAMPLER)
    let has_iface: i32 = mem.load_i32(vctx + layout.BDPT_RENDER_CTX_HAS_INTERFACE)
    let splat_sc: f32 = mem.load_f32(vctx + layout.BDPT_RENDER_CTX_SPLAT_SCALE)
    let strategies = mem.load_usize(vctx + layout.BDPT_RENDER_CTX_STRATEGIES)
    let diff_scale: f32 = mem.load_f32(vctx + layout.BDPT_RENDER_CTX_DIFFERENTIAL_SCALE)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let ir0: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir0 > 0.0 as f32 { ir0 } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let fpix_ok: bool = film_pix != 0
    let fw64: i64 = fw_sr as i64
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    film_camera.sampler_set_resolution(samp, fw_sr, fh_sr)
    var py: i32 = y0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        let py_ge0: bool = py >= 0
        let py_ok: bool = (py_ge0 && (py < fh_sr)) && fpix_ok
        let frow: i64 = py as i64 * fw64
        var px: i32 = x0
        while !(px >= x1) {
            let pxf: f32 = px as f32
            var s: i32 = 0
            var acc_rgbw: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
            while !(s >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, s, 0)
                let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
                let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                codec.write_sampled_wavelengths(packet, film_aux.film_wavelengths(film, u_lam))
                let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
                let foff: rec.Vec2f = cs_sample.offset
                let fw: f32 = cs_sample.weight
                let fx: f32 = (pxf + foff.x) + 0.5 as f32
                let fy: f32 = (pyf + foff.y) + 0.5 as f32
                let p_film0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let p_film: rec.Vec2f = vec.with_vec2f_1(p_film0, fy)
                let u_time: f32 = cs_sample.time
                let u_lens: rec.Vec2f = cs_sample.lens
                let ray = film_camera.camera_generate_ray_pdf(cam, p_film, u_lens, u_time, w_cam_a, cached)
                let w_cam = mem.load_f32(w_cam_a)
                var ray_diff: usize = 0
                if w_cam > 0.0 {
                    ray_diff = bdpt_camera_diffs(sc, ray, p_film, u_lens, u_time, diff_scale, rd_storage)
                }
                let L = bdpt_li_ex(sc, power_ls, ray, packet, samp, has_iface, splat_sc, cam_verts, light_verts, cmd_p, diff_scale,
                    ray_diff, mem.load_f32(cached), w_cam, strategies, px, py, fw)
                let swl = codec.read_sampled_wavelengths(packet)
                film_aux.spectral_sample(film, px, py, L, swl, fw)
                let acc_next: rec.F64x4 = film_camera.film_accum_sample(acc_rgbw, sensor_lut, L, swl, fw, ir, mc)
                let s1: i32 = s + 1
                s = s1
                acc_rgbw = acc_next
            }
            let px_ge0: bool = px >= 0
            if (px_ge0 && (px < fw_sr)) && py_ok {
                let fp: usize = film_pix + (frow + px as i64) as usize * 32
                let cur4: rec.F64x4 = codec.read_f64x4(fp)
                codec.write_f64x4(fp, vec.fadd_f64x4(cur4, acc_rgbw))
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
    ffi.lml_free(heap)
}

// Apply the integrator scale without narrowing the accumulated splats.
pub fn film_scale_splats(film: usize, scale: f32) {
    let f0: usize = film + layout.PBRT_FILM_WIDTH
    let f1: usize = film + layout.PBRT_FILM_HEIGHT
    let spl: usize = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
    if spl == 0 {
        return
    }
    let w: i32 = mem.load_i32(f0)
    let h: i32 = mem.load_i32(f1)
    let np: i64 = w as i64 * h as i64
    let n3: i64 = np * 3
    let factor: f64 = scale as f64
    film_aux.spectral_scale(film, np, factor)
    var i: i64 = 0
    while !(i >= n3) {
        let p: usize = spl + i as usize * 8
        let v: f64 = mem.load_f64(p)
        mem.store_f64(p, v * factor)
        let next: i64 = i + 1
        i = next
    }
}

type RenderResult {
    seconds: f32
    strategies_saved: bool
}

fn render_images(sc: usize) -> RenderResult {
    let power_ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ctx: usize = mem.stack(layout.BDPT_RENDER_CTX_SIZE, 8)
    if !strategy_films(sc, ctx + layout.BDPT_RENDER_CTX_STRATEGIES) {
        return RenderResult { seconds: 0.0, strategies_saved: false }
    }
    let strategies = mem.load_usize(ctx + layout.BDPT_RENDER_CTX_STRATEGIES)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    film_camera.film_alloc_splats(film)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    mem.fill(power_ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE as i64 as usize)
    light_setup.light_sampler_init(power_ls, 1, lights_2, n_lights, meshes)
    let has_iface: i32 = scene_has_interface(sc)
    let splat_scale = bdpt_compute_splat_scale(sc, false)
    mem.store_usize(ctx + layout.BDPT_RENDER_CTX_SCENE, sc)
    mem.store_usize(ctx + layout.BDPT_RENDER_CTX_POWER_SAMPLER, power_ls)
    mem.store_i32(ctx + layout.BDPT_RENDER_CTX_HAS_INTERFACE, has_iface)
    mem.store_f32(ctx + layout.BDPT_RENDER_CTX_SPLAT_SCALE, splat_scale)
    let spp_d: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let ds_sampled: f32 = film_camera.camera_diff_scale(spp_d)
    let fixed_pixel: bool = scene.scene_jitter_disabled(sc, 1)
    let ds_init: f32 = if fixed_pixel { 1.0 as f32 } else { ds_sampled }
    mem.store_f32(ctx + layout.BDPT_RENDER_CTX_DIFFERENTIAL_SCALE, ds_init)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS)
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(bdpt_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    light_setup.light_sampler_free(power_ls)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let scale = 1.0 as f32 / (if spp > 0 { spp } else { 1 }) as f32
    film_scale_splats(film, scale)
    let saved = finish_strategies(sc, strategies, scale, true)
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return RenderResult { seconds: sec, strategies_saved: saved }
}

pub fn render_bdpt_film(sc: usize) -> f32 {
    return render_images(sc).seconds
}

pub fn render_bdpt(sc: usize, out_override: usize) -> i32 {
    let result = render_images(sc)
    if !result.strategies_saved { return 0 }
    return scene.scene_write_film(sc, out_override, 1.0)
}
