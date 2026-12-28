// AnimatedTransform keeps the original endpoints for exact clamping.
// All per-ray work uses stack temporaries. The decomposition is immutable.
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims as mat
use std.native as mem

// Two transforms (including inverses), two scale/shear matrices, two
// quaternions and one row of timing/angle data. Translation is the last
// column of each original transform.
const STEP: usize = 4
const FINISH: usize = 128
const SCALE0: usize = 256
const SCALE1: usize = 320
const ROTATION0: usize = 384
const ROTATION1: usize = 400
const TIME0: usize = 416
const TIME1: usize = 420
const ANGLE: usize = 424
const SINC: usize = 428

pub const SIZE: usize = 432

pub const CAMERA_WORLD: i32 = 0

pub const WORLD: i32 = 1

pub const CAMERA: i32 = 2

fn entry(m: usize, row: usize, column: usize) -> f32 {
    return mem.load_f32(m + (row * 4 + column) * STEP)
}

fn put(m: usize, row: usize, column: usize, value: f32) {
    mem.store_f32(m + (row * 4 + column) * STEP, value)
}

pub fn differs(start: usize, finish: usize) -> bool {
    var off: usize = 0
    while off < layout.SQUARE_MATRIX4_SIZE {
        if mem.load_f32(start + off) != mem.load_f32(finish + off) {
            return true
        }
        off = off + STEP
    }
    return false
}

fn quaternion(m: usize) -> rec.F32x4 {
    let trace = entry(m, 0, 0) + entry(m, 1, 1) + entry(m, 2, 2)
    if trace > 0.0 {
        let root = ffi.sqrt_f32(trace + 1.0)
        let s = 0.5 as f32 / root
        return rec.F32x4 {
            x: (entry(m, 2, 1) - entry(m, 1, 2)) * s,
            y: (entry(m, 0, 2) - entry(m, 2, 0)) * s,
            z: (entry(m, 1, 0) - entry(m, 0, 1)) * s,
            w: root * 0.5
        }
    }
    // Near a half turn, compute the largest vector component first.
    var i: usize = 0
    if entry(m, 1, 1) > entry(m, 0, 0) {
        i = 1
    }
    if entry(m, 2, 2) > entry(m, i, i) {
        i = 2
    }
    let j = (i + 1) % 3
    let k = (j + 1) % 3
    let d = entry(m, i, i) - (entry(m, j, j) + entry(m, k, k)) + 1.0
    let root = ffi.sqrt_f32(ffi.maxnum_f32(0.0, d))
    let s = if root == 0.0 { root } else { 0.5 as f32 / root }
    var q = rec.F32x4 { x: 0.0, y: 0.0, z: 0.0, w: (entry(m, k, j) - entry(m, j, k)) * s }
    q = vec.replace_f32x4(q, root * 0.5, i as i32)
    q = vec.replace_f32x4(q, (entry(m, j, i) + entry(m, i, j)) * s, j as i32)
    return vec.replace_f32x4(q, (entry(m, k, i) + entry(m, i, k)) * s, k as i32)
}

// Match v4's matrix product in the animated camera path. Accumulating
// four FMAs in column order matters when the render frame is derived
// from the midpoint. A different rounding there can reverse a near-180
// degree rotation after the second polar decomposition.
fn matrix_product(a: usize, b: usize, result: usize) {
    var i: usize = 0
    while i < 4 {
        var row = rec.zero_f32x4()
        var k: usize = 0
        while k < 4 {
            let x = entry(a, i, k)
            let left = rec.F32x4 { x, y: x, z: x, w: x }
            let right = codec.read_f32x4(b + k * 4 * STEP)
            row = ffi.fma_v4f32(left, right, row)
            k = k + 1
        }
        codec.write_f32x4(result + i * 4 * STEP, row)
        i = i + 1
    }
}

// Compose scene or camera transforms using separate output storage.
pub fn compose(a: usize, b: usize, result: usize) {
    matrix_product(a, b, result)
    matrix_product(b + layout.TRANSFORM_INVERSE, a + layout.TRANSFORM_INVERSE, result + layout.TRANSFORM_INVERSE)
}

fn decompose(transform: usize, rotation: usize, scale: usize) -> bool {
    let linear = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let r = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let transpose = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let inverse = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    mem.copy(linear, transform, layout.SQUARE_MATRIX4_SIZE)
    var i: usize = 0
    while i < 3 {
        put(linear, i, 3, 0.0)
        put(linear, 3, i, 0.0)
        i = i + 1
    }
    put(linear, 3, 3, 1.0)
    mem.copy(r, linear, layout.SQUARE_MATRIX4_SIZE)

    // Polar decomposition. Use v4's row norm and stopping criterion in
    // both precisions. Each step needs the inverse of the transpose.
    var iteration: i32 = 0
    while iteration < 100 {
        mat.mat4_transpose(r, transpose)
        if mat.mat4_invert(transpose, inverse) == 0 {
            return false
        }
        var norm: f32 = 0.0
        var row: usize = 0
        while row < 4 {
            var change: f32 = 0.0
            var column: usize = 0
            while column < 4 {
                let old = entry(r, row, column)
                let next = (old + entry(inverse, row, column)) * 0.5
                put(r, row, column, next)
                if column < 3 {
                    change = change + ffi.fabs_f32(old - next)
                }
                column = column + 1
            }
            if row < 3 {
                norm = ffi.maxnum_f32(norm, change)
            }
            row = row + 1
        }
        if norm as f64 <= 0.0001 {
            break
        }
        iteration = iteration + 1
    }
    if mat.mat4_invert(r, inverse) == 0 {
        return false
    }
    matrix_product(inverse, linear, scale)
    codec.write_f32x4(rotation, quaternion(r))
    return true
}

fn dot(a: rec.F32x4, b: rec.F32x4) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
}

fn sinc(x: f32) -> f32 {
    if 1.0 as f32 - x * x == 1.0 {
        return 1.0
    }
    return ffi.lml_sinf(x) / x
}

pub fn init(anim: usize, start: usize, finish: usize, t0: f32, t1: f32) -> bool {
    mem.copy(anim, start, layout.TRANSFORM_SIZE)
    mem.copy(anim + FINISH, finish, layout.TRANSFORM_SIZE)
    mem.store_f32(anim + TIME0, t0)
    mem.store_f32(anim + TIME1, t1)
    if !differs(start, finish) {
        // Shortest-path interpolation has a strictly positive sinc.
        mem.store_f32(anim + SINC, 0.0)
        return true
    }
    if !decompose(start, anim + ROTATION0, anim + SCALE0) || !decompose(finish, anim + ROTATION1, anim + SCALE1) {
        return false
    }
    let a = codec.read_f32x4(anim + ROTATION0)
    var b = codec.read_f32x4(anim + ROTATION1)
    if dot(a, b) < 0.0 {
        b = rec.F32x4 { x: -b.x, y: -b.y, z: -b.z, w: -b.w }
        codec.write_f32x4(anim + ROTATION1, b)
    }
    let delta = vec.fsub_f32x4(b, a)
    // Round the inverse sine once at camera setup. In binary32 near a
    // half turn, the last bit can change the interpolated camera frame.
    let half_chord = ffi.sqrt_f32(dot(delta, delta)) * 0.5
    let theta = 2.0 as f32 * (ffi.lml_safe_asin_f64(half_chord as f64) as f32)
    mem.store_f32(anim + ANGLE, theta)
    mem.store_f32(anim + SINC, sinc(theta))
    return true
}

// Preserve Slerp's operation order even when the rotations nearly agree.
fn slerp_part(a: rec.F32x4, t: f32, theta: f32, denominator: f32) -> rec.F32x4 {
    let scale = sinc(t * theta)
    return rec.F32x4 {
        x: a.x * t * scale / denominator,
        y: a.y * t * scale / denominator,
        z: a.z * t * scale / denominator,
        w: a.w * t * scale / denominator
    }
}

fn rotate(q: rec.F32x4, transform: usize) {
    let xx = q.x * q.x
    let yy = q.y * q.y
    let zz = q.z * q.z
    let xy = q.x * q.y
    let xz = q.x * q.z
    let yz = q.y * q.z
    let wx = q.x * q.w
    let wy = q.y * q.w
    let wz = q.z * q.w
    let inverse = transform + layout.TRANSFORM_INVERSE
    let two: f32 = 2.0
    let one: f32 = 1.0
    mat.mat4_identity(inverse)
    put(inverse, 0, 0, one - two * (yy + zz))
    put(inverse, 0, 1, two * (xy + wz))
    put(inverse, 0, 2, two * (xz - wy))
    put(inverse, 1, 0, two * (xy - wz))
    put(inverse, 1, 1, one - two * (xx + zz))
    put(inverse, 1, 2, two * (yz + wx))
    put(inverse, 2, 0, two * (xz + wy))
    put(inverse, 2, 1, two * (yz - wx))
    put(inverse, 2, 2, one - two * (xx + yy))
    // PBRT's left-handed coordinates use the transpose for the forward map.
    mat.mat4_transpose(inverse, transform)
}

fn blend_translation(anim: usize, row: usize, u: f32, v: f32) -> f32 {
    return u * entry(anim, row, 3) + v * entry(anim + FINISH, row, 3)
}

pub fn interpolate(anim: usize, time: f32, result: usize) {
    let t0 = mem.load_f32(anim + TIME0)
    let t1 = mem.load_f32(anim + TIME1)
    let denominator = mem.load_f32(anim + SINC)
    if denominator == 0.0 || time <= t0 {
        mem.copy(result, anim, layout.TRANSFORM_SIZE)
        return
    }
    if time >= t1 {
        mem.copy(result, anim + FINISH, layout.TRANSFORM_SIZE)
        return
    }

    let v = (time - t0) / (t1 - t0)
    let u = 1.0 as f32 - v
    let trans = mem.stack(layout.TRANSFORM_SIZE, 16)
    let rot = mem.stack(layout.TRANSFORM_SIZE, 16)
    let scale = mem.stack(layout.TRANSFORM_SIZE, 16)
    let tr = mem.stack(layout.TRANSFORM_SIZE, 16)
    let offset = mat.vec3_make(blend_translation(anim, 0, u, v), blend_translation(anim, 1, u, v), blend_translation(anim, 2, u, v))
    mat.xform_translate(offset, trans)
    let theta = mem.load_f32(anim + ANGLE)
    let a = slerp_part(codec.read_f32x4(anim + ROTATION0), u, theta, denominator)
    let b = slerp_part(codec.read_f32x4(anim + ROTATION1), v, theta, denominator)
    rotate(vec.fadd_f32x4(a, b), rot)

    var off: usize = 0
    while off < layout.SQUARE_MATRIX4_SIZE {
        let s = u * mem.load_f32(anim + SCALE0 + off) + v * mem.load_f32(anim + SCALE1 + off)
        mem.store_f32(scale + off, s)
        off = off + STEP
    }
    if mat.mat4_invert(scale, scale + layout.TRANSFORM_INVERSE) == 0 {
        // A singular intermediate transform has no inverse. As with v4's
        // Transform(matrix), keep the forward mapping and flag its inverse.
        mem.fill(scale + layout.TRANSFORM_INVERSE, 255, layout.SQUARE_MATRIX4_SIZE)
    }
    compose(trans, rot, tr)
    compose(tr, scale, result)
}

// Pick one render frame at the midpoint of TransformTimes, independently
// of the camera shutter. Re-decompose both endpoints in that frame. In
// general the interpolation does not commute with the change of basis.
pub fn camera_frame(world_from_camera: usize, mode: i32, render_from_camera: usize, world_from_render: usize) -> bool {
    let t0 = mem.load_f32(world_from_camera + TIME0)
    let t1 = mem.load_f32(world_from_camera + TIME1)
    if mode == WORLD {
        mat.xform_identity(world_from_render)
    } else {
        let mid = (t0 + t1) * 0.5
        interpolate(world_from_camera, mid, world_from_render)
        if mode == CAMERA_WORLD {
            let origin = mat.mat4_apply_point(world_from_render, rec.zero_vec3f())
            mat.xform_translate(origin, world_from_render)
        } else if mode != CAMERA {
            return false
        }
    }
    let render_from_world = mem.stack(layout.TRANSFORM_SIZE, 16)
    let start = mem.stack(layout.TRANSFORM_SIZE, 16)
    let finish = mem.stack(layout.TRANSFORM_SIZE, 16)
    mem.copy(render_from_world, world_from_render + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE)
    mem.copy(render_from_world + layout.TRANSFORM_INVERSE, world_from_render, layout.SQUARE_MATRIX4_SIZE)
    compose(render_from_world, world_from_camera, start)
    compose(render_from_world, world_from_camera + FINISH, finish)
    return init(render_from_camera, start, finish, t0, t1)
}

// A scene owns this immutable camera payload. The optional transform
// following the animation is the fixed world frame used by G-buffer output.
pub fn world_frame(cam: usize) -> usize {
    let motion = mem.load_usize(cam + layout.PBRT_CAMERA_MOTION)
    return if motion == 0 { 0 } else { motion + SIZE }
}

pub fn moving(cam: usize) -> bool {
    let motion = mem.load_usize(cam + layout.PBRT_CAMERA_MOTION)
    return motion != 0 && mem.load_f32(motion + SINC) != 0.0
}

// The returned transform is borrowed either from the camera itself
// (stationary) or the caller's scratch storage (animated).
pub fn transform_at(cam: usize, time: f32, scratch: usize) -> usize {
    if !moving(cam) {
        return cam + layout.PBRT_CAMERA_RENDER_FROM_CAMERA
    }
    interpolate(mem.load_usize(cam + layout.PBRT_CAMERA_MOTION), time, scratch)
    return scratch
}

// v4 records the camera at shutter open, even for an animated exposure.
// The EXR m44f attributes always store row-major single-precision matrices.
fn store_m44f(dst: usize, matrix: usize) {
    mem.copy(dst, matrix, 64)
}

// The caller supplies space for two m44f attributes. Return whether this
// camera has a projective mapping and therefore a worldToNDC attribute.
pub fn camera_metadata(cam: usize, world_to_camera: usize, world_to_ndc: usize) -> bool {
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 16)
    let fallback = mem.stack(layout.TRANSFORM_SIZE, 16)
    let time = mem.load_f32(cam + layout.PBRT_CAMERA_SHUTTER_OPEN)
    let render_from_camera = transform_at(cam, time, scratch)
    var world_from_render = world_frame(cam)
    if world_from_render == 0 {
        let origin = codec.read_vec3f(cam + layout.PBRT_CAMERA_RENDER_ORIGIN)
        mat.xform_translate(origin, fallback)
        world_from_render = fallback
    }
    let view = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    matrix_product(render_from_camera + layout.TRANSFORM_INVERSE, world_from_render + layout.TRANSFORM_INVERSE, view)
    store_m44f(world_to_camera, view)

    let kind = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    if kind != 0 && kind != 1 {
        return false
    }
    // Orthographic(0, 1) is the identity. Perspective uses v4's Float
    // projection, with the near plane initially specified as a float.
    let screen = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    mat.mat4_identity(screen)
    if kind == 0 {
        let inv_tan: f32 = 1.0 / mem.load_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
        let near: f32 = 0.01
        let far: f32 = 1000.0
        put(screen, 0, 0, inv_tan)
        put(screen, 1, 1, inv_tan)
        put(screen, 2, 2, far / (far - near))
        put(screen, 2, 3, -far * near / (far - near))
        put(screen, 3, 2, 1.0)
        put(screen, 3, 3, 0.0)
    }
    let bias = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    mat.mat4_identity(bias)
    var i: usize = 0
    while i < 3 {
        put(bias, i, i, 0.5)
        put(bias, i, 3, 0.5)
        i = i + 1
    }
    let projected = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let ndc = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    matrix_product(bias, screen, projected)
    matrix_product(projected, view, ndc)
    store_m44f(world_to_ndc, ndc)
    return true
}
