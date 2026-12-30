// AnimatedTransform keeps the original endpoints for exact clamping.
// All per-ray work uses stack temporaries. The decomposition is immutable.
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims as mat
use std.native as mem

// Two transforms (including inverses), two scale/shear matrices, two
// quaternions and one row of timing/angle data. Translation is the last
// column of each original transform.
const STEP: usize = 8
const FINISH: usize = 256
const SCALE0: usize = 512
const SCALE1: usize = 640
const ROTATION0: usize = 768
const ROTATION1: usize = 800
const TIME0: usize = 832
const TIME1: usize = 840
const ANGLE: usize = 848
const SINC: usize = 856

pub const SIZE: usize = 864

pub const CAMERA_WORLD: i32 = 0

pub const WORLD: i32 = 1

pub const CAMERA: i32 = 2

fn entry(m: usize, row: usize, column: usize) -> f64 {
    return mem.load_f64(m + (row * 4 + column) * STEP)
}

fn put(m: usize, row: usize, column: usize, value: f64) {
    mem.store_f64(m + (row * 4 + column) * STEP, value)
}

pub fn differs(start: usize, finish: usize) -> bool {
    var off: usize = 0
    while off < layout.SQUARE_MATRIX4_SIZE {
        if mem.load_f64(start + off) != mem.load_f64(finish + off) {
            return true
        }
        off = off + STEP
    }
    return false
}

fn quaternion(m: usize) -> rec.F64x4 {
    let trace = entry(m, 0, 0) + entry(m, 1, 1) + entry(m, 2, 2)
    if trace > 0.0 {
        let root = ffi.sqrt_f64(trace + 1.0)
        let s = 0.5 as f64 / root
        return rec.F64x4 {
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
    let root = ffi.sqrt_f64(ffi.maxnum_f64(0.0, d))
    let s = if root == 0.0 { root } else { 0.5 as f64 / root }
    var q = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: (entry(m, k, j) - entry(m, j, k)) * s }
    q = vec.replace_f64x4(q, root * 0.5, i as i32)
    q = vec.replace_f64x4(q, (entry(m, j, i) + entry(m, i, j)) * s, j as i32)
    return vec.replace_f64x4(q, (entry(m, k, i) + entry(m, i, k)) * s, k as i32)
}

// Match v4's matrix product in the animated camera path. Accumulating
// four FMAs in column order matters when the render frame is derived
// from the midpoint. A different rounding there can reverse a near-180
// degree rotation after the second polar decomposition.
fn matrix_product(a: usize, b: usize, result: usize) {
    var i: usize = 0
    while i < 4 {
        var row = rec.zero_f64x4()
        var k: usize = 0
        while k < 4 {
            let x = entry(a, i, k)
            let left = rec.F64x4 { x, y: x, z: x, w: x }
            let right = codec.read_f64x4(b + k * 4 * STEP)
            row = ffi.fma_v4f64(left, right, row)
            k = k + 1
        }
        codec.write_f64x4(result + i * 4 * STEP, row)
        i = i + 1
    }
}

// Compose scene or camera transforms using separate output storage.
pub fn compose(a: usize, b: usize, result: usize) {
    matrix_product(a, b, result)
    matrix_product(b + layout.TRANSFORM_INVERSE, a + layout.TRANSFORM_INVERSE, result + layout.TRANSFORM_INVERSE)
}

// A decomposed camera matrix is block diagonal with a 3x3 linear
// block and one homogeneous coordinate. v4 forms its minors with
// DifferenceOfProducts and its adjugate with compensated dot products.
// Keeping those roundings distinct preserves the camera's rotation arc.
type Product {
    value: f64
    error: f64
}

fn product(a: f64, b: f64) -> Product {
    let v = a * b
    return Product { value: v, error: ffi.fma_f64(a, b, -v) }
}

fn prepend(a: f64, b: f64, tail: Product) -> Product {
    let head = product(a, b)
    let value = head.value + tail.value
    let delta = value - head.value
    let error = (head.value - (value - delta)) + (tail.value - delta)
    return Product { value, error: head.error + (tail.error + error) }
}

fn inner2(a: f64, b: f64, c: f64, d: f64) -> f64 {
    let s = prepend(a, b, product(c, d))
    return s.value + s.error
}

fn inner3(a: f64, b: f64, c: f64, d: f64, e: f64, f: f64) -> f64 {
    let s = prepend(a, b, prepend(c, d, product(e, f)))
    return s.value + s.error
}

fn inverse_linear(m: usize, result: usize) -> i32 {
    let a = entry(m, 0, 0)
    let b = entry(m, 0, 1)
    let c = entry(m, 0, 2)
    let d = entry(m, 1, 0)
    let e = entry(m, 1, 1)
    let f = entry(m, 1, 2)
    let g = entry(m, 2, 0)
    let h = entry(m, 2, 1)
    let i = entry(m, 2, 2)
    let w = entry(m, 3, 3)
    let s0 = float_bits.diff_of_products(a, e, d, b)
    let s1 = float_bits.diff_of_products(a, f, d, c)
    let s3 = float_bits.diff_of_products(b, f, e, c)
    let c2 = g * w
    let c4 = h * w
    let c5 = i * w
    let det = inner3(s0, c5, -s1, c4, s3, c2)
    if det == 0.0 {
        return mat.mat4_invert(m, result)
    }
    let scale = 1.0 as f64 / det
    if !(ffi.fabs_f64(scale) < mem.f64_from_bits(0x7ff0000000000000)) || scale == 0.0 {
        return mat.mat4_invert(m, result)
    }
    mat.mat4_identity(result)
    put(result, 0, 0, scale * inner2(e, c5, -f, c4))
    put(result, 0, 1, scale * inner2(-b, c5, c, c4))
    put(result, 0, 2, scale * (w * s3))
    put(result, 1, 0, scale * inner2(-d, c5, f, c2))
    put(result, 1, 1, scale * inner2(a, c5, -c, c2))
    put(result, 1, 2, scale * (-w * s1))
    put(result, 2, 0, scale * inner2(d, c4, -e, c2))
    put(result, 2, 1, scale * inner2(-a, c4, b, c2))
    put(result, 2, 2, scale * (w * s0))
    put(result, 3, 3, scale * inner3(g, s3, i, s0, -h, s1))
    // Let the balanced solver handle an extreme linear scale for which
    // the unscaled cofactor calculation overflowed.
    var off: usize = 0
    while off < layout.SQUARE_MATRIX4_SIZE {
        if !(ffi.fabs_f64(mem.load_f64(result + off)) < mem.f64_from_bits(0x7ff0000000000000)) {
            return mat.mat4_invert(m, result)
        }
        off = off + STEP
    }
    return 1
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
        if inverse_linear(transpose, inverse) == 0 {
            return false
        }
        var norm: f64 = 0.0
        var row: usize = 0
        while row < 4 {
            var change: f64 = 0.0
            var column: usize = 0
            while column < 4 {
                let old = entry(r, row, column)
                let next = (old + entry(inverse, row, column)) * 0.5
                put(r, row, column, next)
                if column < 3 {
                    change = change + ffi.fabs_f64(old - next)
                }
                column = column + 1
            }
            if row < 3 {
                norm = ffi.maxnum_f64(norm, change)
            }
            row = row + 1
        }
        if norm as f64 <= 0.0001 {
            break
        }
        iteration = iteration + 1
    }
    if inverse_linear(r, inverse) == 0 {
        return false
    }
    matrix_product(inverse, linear, scale)
    codec.write_f64x4(rotation, quaternion(r))
    return true
}

fn dot(a: rec.F64x4, b: rec.F64x4) -> f64 {
    return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
}

fn sinc(x: f64) -> f64 {
    if 1.0 as f64 - x * x == 1.0 {
        return 1.0
    }
    return ffi.lml_sin(x) / x
}

pub fn init(anim: usize, start: usize, finish: usize, t0: f64, t1: f64) -> bool {
    mem.copy(anim, start, layout.TRANSFORM_SIZE)
    mem.copy(anim + FINISH, finish, layout.TRANSFORM_SIZE)
    mem.store_f64(anim + TIME0, t0)
    mem.store_f64(anim + TIME1, t1)
    if !differs(start, finish) {
        // Shortest-path interpolation has a strictly positive sinc.
        mem.store_f64(anim + SINC, 0.0)
        return true
    }
    if !decompose(start, anim + ROTATION0, anim + SCALE0) || !decompose(finish, anim + ROTATION1, anim + SCALE1) {
        return false
    }
    let a = codec.read_f64x4(anim + ROTATION0)
    var b = codec.read_f64x4(anim + ROTATION1)
    if dot(a, b) < 0.0 {
        b = rec.F64x4 { x: -b.x, y: -b.y, z: -b.z, w: -b.w }
        codec.write_f64x4(anim + ROTATION1, b)
    }
    let delta = vec.fsub_f64x4(b, a)
    let theta = 2.0 as f64 * ffi.lml_safe_asin_f64(ffi.sqrt_f64(dot(delta, delta)) * 0.5)
    mem.store_f64(anim + ANGLE, theta)
    mem.store_f64(anim + SINC, sinc(theta))
    return true
}

// Preserve Slerp's operation order even when the rotations nearly agree.
fn slerp_part(a: rec.F64x4, t: f64, theta: f64, denominator: f64) -> rec.F64x4 {
    let scale = sinc(t * theta)
    return rec.F64x4 {
        x: a.x * t * scale / denominator,
        y: a.y * t * scale / denominator,
        z: a.z * t * scale / denominator,
        w: a.w * t * scale / denominator
    }
}

fn rotate(q: rec.F64x4, transform: usize) {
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
    let two: f64 = 2.0
    let one: f64 = 1.0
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

fn blend_translation(anim: usize, row: usize, u: f64, v: f64) -> f64 {
    return u * entry(anim, row, 3) + v * entry(anim + FINISH, row, 3)
}

pub fn interpolate(anim: usize, time: f64, result: usize) {
    let t0 = mem.load_f64(anim + TIME0)
    let t1 = mem.load_f64(anim + TIME1)
    let denominator = mem.load_f64(anim + SINC)
    if denominator == 0.0 || time <= t0 {
        mem.copy(result, anim, layout.TRANSFORM_SIZE)
        return
    }
    if time >= t1 {
        mem.copy(result, anim + FINISH, layout.TRANSFORM_SIZE)
        return
    }

    let v = (time - t0) / (t1 - t0)
    let u = 1.0 as f64 - v
    let trans = mem.stack(layout.TRANSFORM_SIZE, 16)
    let rot = mem.stack(layout.TRANSFORM_SIZE, 16)
    let scale = mem.stack(layout.TRANSFORM_SIZE, 16)
    let tr = mem.stack(layout.TRANSFORM_SIZE, 16)
    let offset = mat.vec3_make(blend_translation(anim, 0, u, v), blend_translation(anim, 1, u, v), blend_translation(anim, 2, u, v))
    mat.xform_translate(offset, trans)
    let theta = mem.load_f64(anim + ANGLE)
    let a = slerp_part(codec.read_f64x4(anim + ROTATION0), u, theta, denominator)
    let b = slerp_part(codec.read_f64x4(anim + ROTATION1), v, theta, denominator)
    rotate(vec.fadd_f64x4(a, b), rot)

    var off: usize = 0
    while off < layout.SQUARE_MATRIX4_SIZE {
        let s = u * mem.load_f64(anim + SCALE0 + off) + v * mem.load_f64(anim + SCALE1 + off)
        mem.store_f64(scale + off, s)
        off = off + STEP
    }
    if inverse_linear(scale, scale + layout.TRANSFORM_INVERSE) == 0 {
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
    let t0 = mem.load_f64(world_from_camera + TIME0)
    let t1 = mem.load_f64(world_from_camera + TIME1)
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
    return motion != 0 && mem.load_f64(motion + SINC) != 0.0
}

// The returned transform is borrowed either from the camera itself
// (stationary) or the caller's scratch storage (animated).
pub fn transform_at(cam: usize, time: f64, scratch: usize) -> usize {
    if !moving(cam) {
        return cam + layout.PBRT_CAMERA_RENDER_FROM_CAMERA
    }
    interpolate(mem.load_usize(cam + layout.PBRT_CAMERA_MOTION), time, scratch)
    return scratch
}

// v4 records the camera at shutter open, even for an animated exposure.
// The EXR m44f attributes always store row-major single-precision matrices.
fn store_m44f(dst: usize, matrix: usize) {
    var i: usize = 0
    while i < 16 {
        mem.store_f32(dst + i * 4, mem.load_f64(matrix + i * STEP) as f32)
        i = i + 1
    }
}

// The caller supplies space for two m44f attributes. Return whether this
// camera has a projective mapping and therefore a worldToNDC attribute.
pub fn camera_metadata(cam: usize, world_to_camera: usize, world_to_ndc: usize) -> bool {
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 16)
    let fallback = mem.stack(layout.TRANSFORM_SIZE, 16)
    let time = mem.load_f64(cam + layout.PBRT_CAMERA_SHUTTER_OPEN)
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
        let inv_tan: f64 = 1.0 / mem.load_f64(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
        let near: f64 = 0.01 as f32 as f64
        let far: f64 = 1000.0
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

// One coordinate of the derivative has the form
// a + (b + c*t) * cos(2*theta*t) + (d + e*t) * sin(2*theta*t).
// The coefficients are linear in a point's three local coordinates.
type MotionTerms {
    a: f64
    b: f64
    c: f64
    d: f64
    e: f64
}

// Differentiate the quaternion arc times the interpolated scale and
// shear. Evaluate one column at a time in the order used by PBRT.
fn motion_column(anim: usize, q: rec.F64x4, perp: rec.F64x4, theta: f64, axis: usize, column: usize) -> MotionTerms {
    let q0x = q.x
    let q0y = q.y
    let q0z = q.z
    let q0w = q.w
    let qperpx = perp.x
    let qperpy = perp.y
    let qperpz = perp.z
    let qperpw = perp.w
    let s00 = entry(anim + SCALE0, 0, column)
    let s01 = entry(anim + SCALE0, 1, column)
    let s02 = entry(anim + SCALE0, 2, column)
    let s10 = entry(anim + SCALE1, 0, column)
    let s11 = entry(anim + SCALE1, 1, column)
    let s12 = entry(anim + SCALE1, 2, column)
    if axis == 0 {
        let a = (-1.0 + q0y * q0y + q0z * q0z + qperpy * qperpy + qperpz * qperpz) * s00 + q0w * q0z * s01 -
        qperpx * qperpy * s01 + qperpw * qperpz * s01 - q0w * q0y * s02 - qperpw * qperpy * s02 -
        qperpx * qperpz * s02 + s10 - q0y * q0y * s10 - q0z * q0z * s10 - qperpy * qperpy * s10 -
        qperpz * qperpz * s10 - q0w * q0z * s11 + qperpx * qperpy * s11 - qperpw * qperpz * s11 +
        q0w * q0y * s12 + qperpw * qperpy * s12 + qperpx * qperpz * s12 + q0x * (- (q0y * s01) - q0z * s02 +
            q0y * s11 + q0z * s12)
        let b = - (qperpy * qperpy * s00) - qperpz * qperpz * s00 + qperpx * qperpy * s01 -
        qperpw * qperpz * s01 + qperpw * qperpy * s02 + qperpx * qperpz * s02 + q0y * q0y * (s00 - s10) +
        q0z * q0z * (s00 - s10) + qperpy * qperpy * s10 + qperpz * qperpz * s10 - qperpx * qperpy * s11 +
        qperpw * qperpz * s11 - qperpw * qperpy * s12 - qperpx * qperpz * s12 +
        2.0 * q0x * qperpy * s01 * theta - 2.0 * q0w * qperpz * s01 * theta +
        2.0 * q0w * qperpy * s02 * theta + 2.0 * q0x * qperpz * s02 * theta + q0y * (q0x * (-s01 + s11) +
            q0w * (-s02 + s12) + 2.0 * (-2.0 * qperpy * s00 + qperpx * s01 + qperpw * s02) * theta) +
        q0z * (q0w * (s01 - s11) + q0x * (-s02 + s12) - 2.0 * (2.0 * qperpz * s00 + qperpw * s01 -
                qperpx * s02) * theta)
        let c = -2.0 * (q0x * qperpy * s01 - q0w * qperpz * s01 + q0w * qperpy * s02 + q0x * qperpz * s02 -
            q0x * qperpy * s11 + q0w * qperpz * s11 - q0w * qperpy * s12 - q0x * qperpz * s12 +
            q0y * (-2.0 * qperpy * s00 + qperpx * s01 + qperpw * s02 + 2.0 * qperpy * s10 - qperpx * s11 -
                qperpw * s12) + q0z * (-2.0 * qperpz * s00 - qperpw * s01 + qperpx * s02 + 2.0 * qperpz * s10 +
                qperpw * s11 - qperpx * s12)) * theta
        let d = - (q0x * qperpy * s01) + q0w * qperpz * s01 - q0w * qperpy * s02 - q0x * qperpz * s02 +
        q0x * qperpy * s11 - q0w * qperpz * s11 + q0w * qperpy * s12 + q0x * qperpz * s12 +
        2.0 * q0y * q0y * s00 * theta + 2.0 * q0z * q0z * s00 * theta -
        2.0 * qperpy * qperpy * s00 * theta - 2.0 * qperpz * qperpz * s00 * theta +
        2.0 * qperpx * qperpy * s01 * theta - 2.0 * qperpw * qperpz * s01 * theta +
        2.0 * qperpw * qperpy * s02 * theta + 2.0 * qperpx * qperpz * s02 * theta +
        q0y * (- (qperpx * s01) - qperpw * s02 + 2.0 * qperpy * (s00 - s10) + qperpx * s11 + qperpw * s12 -
            2.0 * q0x * s01 * theta - 2.0 * q0w * s02 * theta) + q0z * (2.0 * qperpz * s00 + qperpw * s01 -
            qperpx * s02 - 2.0 * qperpz * s10 - qperpw * s11 + qperpx * s12 + 2.0 * q0w * s01 * theta -
            2.0 * q0x * s02 * theta)
        let e = 2.0 * (qperpy * qperpy * s00 + qperpz * qperpz * s00 - qperpx * qperpy * s01 +
            qperpw * qperpz * s01 - qperpw * qperpy * s02 - qperpx * qperpz * s02 - qperpy * qperpy * s10 -
            qperpz * qperpz * s10 + q0y * q0y * (-s00 + s10) + q0z * q0z * (-s00 + s10) +
            qperpx * qperpy * s11 - qperpw * qperpz * s11 + q0y * (q0x * (s01 - s11) + q0w * (s02 - s12)) +
            qperpw * qperpy * s12 + qperpx * qperpz * s12 + q0z * (- (q0w * s01) + q0x * s02 + q0w * s11 -
                q0x * s12)) * theta
        return MotionTerms { a, b, c, d, e }
    }
    if axis == 1 {
        let a = - (qperpx * qperpy * s00) - qperpw * qperpz * s00 - s01 + q0z * q0z * s01 +
        qperpx * qperpx * s01 + qperpz * qperpz * s01 - q0y * q0z * s02 + qperpw * qperpx * s02 -
        qperpy * qperpz * s02 + qperpx * qperpy * s10 + qperpw * qperpz * s10 + q0w * q0z * (-s00 + s10) +
        q0x * q0x * (s01 - s11) + s11 - q0z * q0z * s11 - qperpx * qperpx * s11 - qperpz * qperpz * s11 +
        q0x * (q0y * (-s00 + s10) + q0w * (s02 - s12)) + q0y * q0z * s12 - qperpw * qperpx * s12 +
        qperpy * qperpz * s12
        let b = qperpx * qperpy * s00 + qperpw * qperpz * s00 + q0z * q0z * s01 - qperpx * qperpx * s01 -
        qperpz * qperpz * s01 - q0y * q0z * s02 - qperpw * qperpx * s02 + qperpy * qperpz * s02 -
        qperpx * qperpy * s10 - qperpw * qperpz * s10 + q0x * q0x * (s01 - s11) - q0z * q0z * s11 +
        qperpx * qperpx * s11 + qperpz * qperpz * s11 + q0y * q0z * s12 + qperpw * qperpx * s12 -
        qperpy * qperpz * s12 + 2.0 * q0z * qperpw * s00 * theta + 2.0 * q0y * qperpx * s00 * theta -
        4.0 * q0z * qperpz * s01 * theta + 2.0 * q0z * qperpy * s02 * theta +
        2.0 * q0y * qperpz * s02 * theta + q0x * (q0w * s02 + q0y * (-s00 + s10) - q0w * s12 +
            2.0 * qperpy * s00 * theta - 4.0 * qperpx * s01 * theta - 2.0 * qperpw * s02 * theta) +
        q0w * (- (q0z * s00) + q0z * s10 + 2.0 * qperpz * s00 * theta - 2.0 * qperpx * s02 * theta)
        let c = 2.0 * (- (q0x * qperpy * s00) - q0w * qperpz * s00 + 2.0 * q0x * qperpx * s01 +
            q0x * qperpw * s02 + q0w * qperpx * s02 + q0x * qperpy * s10 + q0w * qperpz * s10 -
            2.0 * q0x * qperpx * s11 - q0x * qperpw * s12 - q0w * qperpx * s12 + q0z * (2.0 * qperpz * s01 -
                qperpy * s02 + qperpw * (-s00 + s10) - 2.0 * qperpz * s11 + qperpy * s12) +
            q0y * (- (qperpx * s00) - qperpz * s02 + qperpx * s10 + qperpz * s12)) * theta
        let d = - (q0x * qperpy * s00) - q0w * qperpz * s00 + 2.0 * q0x * qperpx * s01 + q0x * qperpw * s02 +
        q0w * qperpx * s02 + q0x * qperpy * s10 + q0w * qperpz * s10 - 2.0 * q0x * qperpx * s11 -
        q0x * qperpw * s12 - q0w * qperpx * s12 + 2.0 * qperpx * qperpy * s00 * theta +
        2.0 * qperpw * qperpz * s00 * theta + 2.0 * q0x * q0x * s01 * theta +
        2.0 * q0z * q0z * s01 * theta - 2.0 * qperpx * qperpx * s01 * theta -
        2.0 * qperpz * qperpz * s01 * theta + 2.0 * q0w * q0x * s02 * theta -
        2.0 * qperpw * qperpx * s02 * theta + 2.0 * qperpy * qperpz * s02 * theta +
        q0y * (- (qperpx * s00) - qperpz * s02 + qperpx * s10 + qperpz * s12 - 2.0 * q0x * s00 * theta) +
        q0z * (2.0 * qperpz * s01 - qperpy * s02 + qperpw * (-s00 + s10) - 2.0 * qperpz * s11 +
            qperpy * s12 - 2.0 * q0w * s00 * theta - 2.0 * q0y * s02 * theta)
        let e = -2.0 * (qperpx * qperpy * s00 + qperpw * qperpz * s00 + q0z * q0z * s01 -
            qperpx * qperpx * s01 - qperpz * qperpz * s01 - q0y * q0z * s02 - qperpw * qperpx * s02 +
            qperpy * qperpz * s02 - qperpx * qperpy * s10 - qperpw * qperpz * s10 + q0w * q0z * (-s00 + s10) +
            q0x * q0x * (s01 - s11) - q0z * q0z * s11 + qperpx * qperpx * s11 + qperpz * qperpz * s11 +
            q0x * (q0y * (-s00 + s10) + q0w * (s02 - s12)) + q0y * q0z * s12 + qperpw * qperpx * s12 -
            qperpy * qperpz * s12) * theta
        return MotionTerms { a, b, c, d, e }
    }
    let a = (qperpw * qperpy * s00 - qperpx * qperpz * s00 - q0y * q0z * s01 - qperpw * qperpx * s01 -
        qperpy * qperpz * s01 - s02 + q0y * q0y * s02 + qperpx * qperpx * s02 + qperpy * qperpy * s02 -
        qperpw * qperpy * s10 + qperpx * qperpz * s10 + q0x * q0z * (-s00 + s10) + q0y * q0z * s11 +
        qperpw * qperpx * s11 + qperpy * qperpz * s11 + q0w * (q0y * (s00 - s10) + q0x * (-s01 + s11)) +
        q0x * q0x * (s02 - s12) + s12 - q0y * q0y * s12 - qperpx * qperpx * s12 - qperpy * qperpy * s12)
    let b = (q0w * q0y * s00 - q0x * q0z * s00 - qperpw * qperpy * s00 + qperpx * qperpz * s00 -
        q0w * q0x * s01 - q0y * q0z * s01 + qperpw * qperpx * s01 + qperpy * qperpz * s01 + q0x * q0x * s02 +
        q0y * q0y * s02 - qperpx * qperpx * s02 - qperpy * qperpy * s02 - q0w * q0y * s10 + q0x * q0z * s10 +
        qperpw * qperpy * s10 - qperpx * qperpz * s10 + q0w * q0x * s11 + q0y * q0z * s11 -
        qperpw * qperpx * s11 - qperpy * qperpz * s11 - q0x * q0x * s12 - q0y * q0y * s12 +
        qperpx * qperpx * s12 + qperpy * qperpy * s12 - 2.0 * q0y * qperpw * s00 * theta +
        2.0 * q0z * qperpx * s00 * theta - 2.0 * q0w * qperpy * s00 * theta +
        2.0 * q0x * qperpz * s00 * theta + 2.0 * q0x * qperpw * s01 * theta +
        2.0 * q0w * qperpx * s01 * theta + 2.0 * q0z * qperpy * s01 * theta +
        2.0 * q0y * qperpz * s01 * theta - 4.0 * q0x * qperpx * s02 * theta - 4.0 * q0y * qperpy * s02 * theta)
    let c = -2.0 * (- (q0w * qperpy * s00) + q0x * qperpz * s00 + q0x * qperpw * s01 + q0w * qperpx * s01 -
        2.0 * q0x * qperpx * s02 + q0w * qperpy * s10 - q0x * qperpz * s10 - q0x * qperpw * s11 -
        q0w * qperpx * s11 + q0z * (qperpx * s00 + qperpy * s01 - qperpx * s10 - qperpy * s11) +
        2.0 * q0x * qperpx * s12 + q0y * (qperpz * s01 - 2.0 * qperpy * s02 + qperpw * (-s00 + s10) -
            qperpz * s11 + 2.0 * qperpy * s12)) * theta
    let d = q0w * qperpy * s00 - q0x * qperpz * s00 - q0x * qperpw * s01 - q0w * qperpx * s01 +
    2.0 * q0x * qperpx * s02 - q0w * qperpy * s10 + q0x * qperpz * s10 + q0x * qperpw * s11 +
    q0w * qperpx * s11 - 2.0 * q0x * qperpx * s12 - 2.0 * qperpw * qperpy * s00 * theta +
    2.0 * qperpx * qperpz * s00 * theta - 2.0 * q0w * q0x * s01 * theta +
    2.0 * qperpw * qperpx * s01 * theta + 2.0 * qperpy * qperpz * s01 * theta +
    2.0 * q0x * q0x * s02 * theta + 2.0 * q0y * q0y * s02 * theta - 2.0 * qperpx * qperpx * s02 * theta -
    2.0 * qperpy * qperpy * s02 * theta + q0z * (- (qperpx * s00) - qperpy * s01 + qperpx * s10 +
        qperpy * s11 - 2.0 * q0x * s00 * theta) + q0y * (- (qperpz * s01) + 2.0 * qperpy * s02 + qperpw * (s00 -
            s10) + qperpz * s11 - 2.0 * qperpy * s12 + 2.0 * q0w * s00 * theta - 2.0 * q0z * s01 * theta)
    let e = 2.0 * (qperpw * qperpy * s00 - qperpx * qperpz * s00 + q0y * q0z * s01 - qperpw * qperpx * s01 -
        qperpy * qperpz * s01 - q0y * q0y * s02 + qperpx * qperpx * s02 + qperpy * qperpy * s02 +
        q0x * q0z * (s00 - s10) - qperpw * qperpy * s10 + qperpx * qperpz * s10 + q0w * (q0y * (-s00 + s10) +
            q0x * (s01 - s11)) - q0y * q0z * s11 + qperpw * qperpx * s11 + qperpy * qperpz * s11 +
        q0y * q0y * s12 - qperpx * qperpx * s12 - qperpy * qperpy * s12 + q0x * q0x * (-s02 + s12)) * theta
    return MotionTerms { a, b, c, d, e }
}

fn range_add(x: rec.Vec2f, y: rec.Vec2f) -> rec.Vec2f {
    return rec.Vec2f { x: ffi.lml_next_double_down(x.x + y.x), y: ffi.lml_next_double_up(x.y + y.y) }
}

fn range_mul(x: rec.Vec2f, y: rec.Vec2f) -> rec.Vec2f {
    let a = x.x * y.x
    let b = x.y * y.x
    let c = x.x * y.y
    let d = x.y * y.y
    let low = ffi.minnum_f64(ffi.minnum_f64(a, b), ffi.minnum_f64(c, d))
    let high = ffi.maxnum_f64(ffi.maxnum_f64(a, b), ffi.maxnum_f64(c, d))
    return rec.Vec2f { x: ffi.lml_next_double_down(low), y: ffi.lml_next_double_up(high) }
}

fn exact(value: f64) -> rec.Vec2f {
    return rec.Vec2f { x: value, y: value }
}

fn range_trig(interval: rec.Vec2f, sine: bool) -> rec.Vec2f {
    let start = ffi.maxnum_f64(0.0, interval.x)
    let a = if sine { ffi.lml_sin(start) } else { ffi.lml_cos(start) }
    let b = if sine { ffi.lml_sin(interval.y) } else { ffi.lml_cos(interval.y) }
    var low = ffi.maxnum_f64(-1.0, ffi.lml_next_double_down(ffi.minnum_f64(a, b)))
    var high = ffi.minnum_f64(1.0, ffi.lml_next_double_up(ffi.maxnum_f64(a, b)))
    let pi = 3.141592653589793 as f64
    let bottom = if sine { pi * 1.5 } else { pi }
    if interval.x <= bottom && bottom <= interval.y {
        low = -1.0
    }
    if sine && interval.x <= pi * 0.5 && pi * 0.5 <= interval.y {
        high = 1.0
    }
    return rec.Vec2f { x: low, y: high }
}

// Exclude intervals whose derivative cannot be zero. Refine remaining
// candidates with four Newton steps and keep at most eight per axis.
fn motion_roots(k: MotionTerms, theta: f64, t: rec.Vec2f, depth: i32, roots: usize, count: i32) -> i32 {
    if count >= 8 {
        return count
    }
    let angle = range_mul(exact(2.0 as f64 * theta), t)
    let cos_term = range_mul(range_add(exact(k.b), range_mul(exact(k.c), t)), range_trig(angle, false))
    let sin_term = range_mul(range_add(exact(k.d), range_mul(exact(k.e), t)), range_trig(angle, true))
    let rate = range_add(range_add(exact(k.a), cos_term), sin_term)
    if rate.x > 0.0 || rate.y < 0.0 || rate.x == rate.y {
        return count
    }

    let mid = (t.x + t.y) * 0.5
    if depth > 0 && rate.y - rate.x > 0.001 {
        let left = motion_roots(k, theta, rec.Vec2f { x: t.x, y: mid }, depth - 1, roots, count)
        return motion_roots(k, theta, rec.Vec2f { x: mid, y: t.y }, depth - 1, roots, left)
    }
    var u = mid
    var step: i32 = 0
    while step < 4 {
        let ct = ffi.lml_cos(2.0 as f64 * theta * u)
        let st = ffi.lml_sin(2.0 as f64 * theta * u)
        let b = k.b + k.c * u
        let d = k.d + k.e * u
        let value = k.a + b * ct + d * st
        let slope = (k.c + 2.0 as f64 * d * theta) * ct + (k.e - 2.0 as f64 * b * theta) * st
        if value == 0.0 || slope == 0.0 {
            break
        }
        u = u - value / slope
        step = step + 1
    }
    let tolerance = 0.001 as f32 as f64
    if u >= t.x - tolerance && u < t.y + tolerance {
        mem.store_f64(roots + count as usize * STEP, u)
        return count + 1
    }
    return count
}

fn motion_terms(x: MotionTerms, y: MotionTerms, z: MotionTerms, p: rec.Vec3f, delta: f64) -> MotionTerms {
    return MotionTerms {
        a: delta + x.a * p.x + y.a * p.y + z.a * p.z,
        b: x.b * p.x + y.b * p.y + z.b * p.z,
        c: x.c * p.x + y.c * p.y + z.c * p.z,
        d: x.d * p.x + y.d * p.y + z.d * p.z,
        e: x.e * p.x + y.e * p.y + z.e * p.z
    }
}

// Translations and fixed rotations are bounded by the endpoint union.
// A moving rotation may attain an interior extremum for any box corner.
pub fn rotation_bounds(anim: usize, box: rec.Bounds3f, endpoints: rec.Bounds3f) -> rec.Bounds3f {
    if mem.load_f64(anim + SINC) == 0.0 {
        return endpoints
    }
    let q = codec.read_f64x4(anim + ROTATION0)
    let q1 = codec.read_f64x4(anim + ROTATION1)
    let cosine = dot(q, q1)
    if cosine >= 0.9995 as f32 as f64 {
        return endpoints
    }
    let theta = ffi.lml_acos(ffi.maxnum_f64(-1.0, ffi.minnum_f64(cosine, 1.0)))
    let projection = rec.F64x4 { x: q1.x - q.x * cosine, y: q1.y - q.y * cosine, z: q1.z - q.z * cosine, w: q1.w - q.w * cosine }
    let length = ffi.sqrt_f64(dot(projection, projection))
    let perp = rec.F64x4 { x: projection.x / length, y: projection.y / length, z: projection.z / length, w: projection.w / length }
    let t0 = mem.load_f64(anim + TIME0)
    let t1 = mem.load_f64(anim + TIME1)
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 32)
    let roots = mem.stack(64, 8)
    var bounds = endpoints
    var axis: usize = 0
    while axis < 3 {
        let x = motion_column(anim, q, perp, theta, axis, 0)
        let y = motion_column(anim, q, perp, theta, axis, 1)
        let z = motion_column(anim, q, perp, theta, axis, 2)
        let delta = entry(anim + FINISH, axis, 3) - entry(anim, axis, 3)
        var corner: i32 = 0
        while corner < 8 {
            let p = rec.Vec3f {
                x: if (corner & 1) == 0 { box.lo.x } else { box.hi.x },
                y: if (corner & 2) == 0 { box.lo.y } else { box.hi.y },
                z: if (corner & 4) == 0 { box.lo.z } else { box.hi.z }
            }
            let k = motion_terms(x, y, z, p, delta)
            let count = motion_roots(k, theta, rec.Vec2f { x: 0.0, y: 1.0 }, 8, roots, 0)
            var index: i32 = 0
            while index < count {
                let u = mem.load_f64(roots + index as usize * STEP)
                let time = (1.0 as f64 - u) * t0 + u * t1
                interpolate(anim, time, scratch)
                bounds = mat.bounds3_union_pt(bounds, mat.mat4_apply_point(scratch, p))
                index = index + 1
            }
            corner = corner + 1
        }
        axis = axis + 1
    }
    return bounds
}
