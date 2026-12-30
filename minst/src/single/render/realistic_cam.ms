use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use runtime.args_log
use std.native as mem
use tables.storage as data

// Each live camera owns one slot and its aperture image. Reusing slots
// prevents a sequence of independent scenes from exhausting the table.
fn reserve_lens() -> i32 {
    var used = mem.atomic_load_i32(data.lens_slots())
    loop {
        var id: i32 = 0
        while id < 16 && (used & (1 << id)) != 0 {
            id = id + 1
        }
        if id == 16 {
            return -1
        }
        let slot = vec.exchange_i32(data.lens_slots(), used, used | (1 << id))
        if slot.flag {
            return id
        }
        used = slot.value
    }
}

pub fn realistic_lens_release(id: i32) {
    if id < 0 || id >= 16 {
        return
    }
    let stk = data.lens_stacks() + id as usize * layout.LENS_STACK_SIZE
    ffi.lml_free(mem.load_usize(stk + layout.LENS_STACK_MASK))
    mem.fill(stk, 0, layout.LENS_STACK_SIZE)
    var used = mem.atomic_load_i32(data.lens_slots())
    loop {
        let slot = vec.exchange_i32(data.lens_slots(), used, used & (65535 ^ (1 << id)))
        if slot.flag {
            return
        }
        used = slot.value
    }
}

pub fn builtin_aperture(name: usize) -> bool {
    return ffi.lml_str_eq(name, mem.literal("gaussian")) != 0 ||
        ffi.lml_str_eq(name, mem.literal("square")) != 0 ||
        ffi.lml_str_eq(name, mem.literal("pentagon")) != 0 ||
        ffi.lml_str_eq(name, mem.literal("star")) != 0
}

fn aperture_polygon(vertices: usize, star: bool) -> i32 {
    let pi: f32 = 3.141592653589793
    let inner = ffi.lml_cosf(pi * 72.0 / 180.0) / ffi.lml_cosf(pi * 36.0 / 180.0)
    let n: i32 = if star { 10 } else { 5 }
    var i: i32 = 0
    while i < n {
        var p = rec.zero_vec2f()
        if star {
            let j = n - 1 - i
            let radius = if (j & 1) == 1 { 1.0 as f32 } else { inner }
            let angle = pi * j as f32 / 5.0
            p = rec.Vec2f { x: radius * ffi.lml_cosf(angle), y: radius * ffi.lml_sinf(angle) }
        } else {
            let angle = 2.0 * pi * i as f32 / 5.0
            p = rec.Vec2f { x: 0.8 * ffi.lml_sinf(angle), y: 0.8 * ffi.lml_cosf(angle) }
        }
        codec.write_vec2f(vertices + i as usize * layout.VEC2F_SIZE, p)
        i = i + 1
    }
    return n
}

fn aperture_shape(x: f32, y: f32, gaussian: bool, vertices: usize, n: i32) -> f32 {
    if gaussian {
        return ffi.maxnum_f32(0.0, ffi.lml_expf(-(x * x + y * y)) - ffi.lml_expf(-1.0))
    }
    if n == 0 {
        return if ffi.fabs_f32(x) < 0.5 && ffi.fabs_f32(y) < 0.5 { 4.0 } else { 0.0 }
    }
    var winding: i32 = 0
    var i: i32 = 0
    var a = codec.read_vec2f(vertices + (n - 1) as usize * layout.VEC2F_SIZE)
    while i < n {
        let b = codec.read_vec2f(vertices + i as usize * layout.VEC2F_SIZE)
        let e = (x - a.x) * (b.y - a.y) - (y - a.y) * (b.x - a.x)
        if a.y <= y && b.y > y && e > 0.0 {
            winding = winding + 1
        } else if a.y > y && b.y <= y && e < 0.0 {
            winding = winding - 1
        }
        a = b
        i = i + 1
    }
    return if winding != 0 { 1.0 } else { 0.0 }
}

fn load_aperture(stk: usize, name: usize) -> bool {
    let vertices = mem.stack(80, 8)
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.fill(image, 0, layout.PBRT_IMAGE_SIZE)
    var w: i32 = 256
    var h: i32 = 256
    var channels: i32 = 0
    var n: i32 = 0
    let gaussian = ffi.lml_str_eq(name, mem.literal("gaussian")) != 0
    let star = ffi.lml_str_eq(name, mem.literal("star")) != 0
    if star || ffi.lml_str_eq(name, mem.literal("pentagon")) != 0 {
        n = aperture_polygon(vertices, star)
    } else if !gaussian && ffi.lml_str_eq(name, mem.literal("square")) == 0 {
        let loaded = image_io.image_read(name, image)
        w = mem.load_i32(image + layout.PBRT_IMAGE_WIDTH)
        h = mem.load_i32(image + layout.PBRT_IMAGE_HEIGHT)
        channels = mem.load_i32(image + layout.PBRT_IMAGE_CHANNELS)
        if loaded == 0 || w <= 0 || h <= 0 || (channels != 1 && channels < 3) {
            ffi.lml_img_free(image)
            return false
        }
    }
    let count = w as i64 * h as i64
    if count > 2305843009213693951 {
        ffi.lml_img_free(image)
        return false
    }
    let pixels = ffi.lml_alloc(count * 4)
    if pixels == 0 {
        ffi.lml_img_free(image)
        return false
    }
    var sum: f32 = 0.0
    var limit2: f32 = 0.0
    var y: i32 = 0
    while y < h {
        let sy = h - 1 - y
        let v = -1.0 as f32 + (2.0 * sy as f32 + 1.0) / h as f32
        var x: i32 = 0
        while x < w {
            var value: f32 = 0.0
            if channels > 0 {
                value = image_io.image_get_channel(image, x, sy, 0, 0)
                if channels >= 3 {
                    value = (value + image_io.image_get_channel(image, x, sy, 1, 0) + image_io.image_get_channel(image, x, sy, 2, 0)) / 3.0
                }
            } else {
                let u = -1.0 as f32 + (2.0 * x as f32 + 1.0) / w as f32
                value = aperture_shape(u, v, gaussian, vertices, n)
            }
            // The aperture texture itself always stores single precision texels.
            let entry = pixels + (y as usize * w as usize + x as usize) * 4
            mem.store_f32(entry, value)
            sum = sum + mem.load_f32(entry)
            if value != 0.0 {
                let dx = (ffi.fabs_f32(2.0 * x as f32 + 1.0 - w as f32) + 2.0) / w as f32
                let dy = (ffi.fabs_f32(2.0 * y as f32 + 1.0 - h as f32) + 2.0) / h as f32
                limit2 = ffi.maxnum_f32(limit2, dx * dx + dy * dy)
            }
            x = x + 1
        }
        y = y + 1
    }
    ffi.lml_img_free(image)
    if !(sum > 0.0 && sum - sum == 0.0) {
        ffi.lml_free(pixels)
        return false
    }
    let scale = 0.7853981633974483 as f32 / (sum / count as f32)
    var i: i64 = 0
    while i < count {
        let entry = pixels + i as usize * 4
        mem.store_f32(entry, mem.load_f32(entry) * scale)
        i = i + 1
    }
    mem.store_usize(stk + layout.LENS_STACK_MASK, pixels)
    mem.store_i32(stk + layout.LENS_STACK_MASK_WIDTH, w)
    mem.store_i32(stk + layout.LENS_STACK_MASK_HEIGHT, h)
    mem.store_f32(stk + layout.LENS_STACK_MASK_RADIUS, ffi.lml_add_then_next_up(ffi.sqrt_f32(limit2), 0.0))
    return true
}

fn aperture_texel(pixels: usize, w: i32, h: i32, x: i32, y: i32) -> f32 {
    if x < 0 || y < 0 || x >= w || y >= h {
        return 0.0
    }
    let entry = pixels + (y as usize * w as usize + x as usize) * 4
    return mem.load_f32(entry)
}

fn stop_transmission(stk: usize, p: rec.Vec3f, radius: f32) -> f32 {
    let support = mem.load_f32(stk + layout.LENS_STACK_MASK_RADIUS) * radius
    if !(radius > 0.0 && p.x * p.x + p.y * p.y <= support * support) {
        return 0.0
    }
    let pixels = mem.load_usize(stk + layout.LENS_STACK_MASK)
    let w = mem.load_i32(stk + layout.LENS_STACK_MASK_WIDTH)
    let h = mem.load_i32(stk + layout.LENS_STACK_MASK_HEIGHT)
    let x = (p.x / radius + 1.0) * 0.5 * w as f32 - 0.5
    let y = (p.y / radius + 1.0) * 0.5 * h as f32 - 0.5
    if !(x > -1.0 && y > -1.0 && x < w as f32 && y < h as f32) {
        return 0.0
    }
    let ix = ffi.floor_f32(x) as i32
    let iy = ffi.floor_f32(y) as i32
    let dx = x - ix as f32
    let dy = y - iy as f32
    let a = (1.0 - dx) * (1.0 - dy) * aperture_texel(pixels, w, h, ix, iy)
    let b = dx * (1.0 - dy) * aperture_texel(pixels, w, h, ix + 1, iy)
    let c = (1.0 - dx) * dy * aperture_texel(pixels, w, h, ix, iy + 1)
    let d = dx * dy * aperture_texel(pixels, w, h, ix + 1, iy + 1)
    return a + b + c + d
}

// A file is a flat sequence of radius, thickness, refractive index and
// aperture diameter. Comments and line breaks may occur between fields.
fn read_elements(buf: usize, size: usize, aperture_diam: f32, elements: usize) -> i32 {
    let stop = buf + size
    let next = mem.stack(8, 8)
    let value = mem.stack(4, 4)
    let row = mem.stack(layout.LENS_ELEMENT_SIZE, 8)
    var p = buf
    var column: usize = 0
    var count: i32 = 0
    while p < stop {
        let ch = mem.load_u8(p)
        if ch == 35 {
            while p < stop && mem.load_u8(p) != 10 {
                p = p + 1
            }
        } else if ch == 32 || (ch >= 9 && ch <= 13) {
            p = p + 1
        } else {
            if count >= 32 || ffi.lml_parse_f32(p, next, value) == 0 {
                return -1
            }
            let end = mem.load_usize(next)
            let x = mem.load_f32(value)
            if end <= p || end > stop || !(ffi.fabs_f32(x) < mem.f32_from_bits(0x7f800000)) {
                return -1
            }
            if end < stop {
                let sep = mem.load_u8(end)
                if sep != 35 && sep != 32 && (sep < 9 || sep > 13) {
                    return -1
                }
            }
            p = end
            mem.store_f32(row + column * 4, x)
            column = column + 1
            if column == 4 {
                let radius = mem.load_f32(row) / 1000.0
                let thickness = mem.load_f32(row + 4) / 1000.0
                let eta = mem.load_f32(row + 8)
                var diameter = mem.load_f32(row + 12) / 1000.0
                if radius == 0.0 && aperture_diam > 0.0 {
                    diameter = ffi.minnum_f32(diameter, aperture_diam / 1000.0)
                }
                let el = elements + count as usize * layout.LENS_ELEMENT_SIZE
                mem.store_f32(el + layout.LENS_ELEMENT_RADIUS, radius)
                mem.store_f32(el + layout.LENS_ELEMENT_THICKNESS, thickness)
                mem.store_f32(el + layout.LENS_ELEMENT_ETA, eta)
                mem.store_f32(el + layout.LENS_ELEMENT_APERTURE, diameter * 0.5)
                count = count + 1
                column = 0
            }
        }
    }
    return if column == 0 { count } else { -1 }
}

pub fn realistic_lens_load(path: usize, aperture_diam: f32, focus_dist: f32) -> i32 {
    return realistic_lens_load_film(path, aperture_diam, focus_dist, 35.0)
}

// Focus and bound the exit pupil once, using the actual film diagonal in mm.
pub fn realistic_lens_load_film(path: usize, aperture_diam: f32, focus_dist: f32, diagonal: f32) -> i32 {
    return realistic_lens_load_mask(path, aperture_diam, focus_dist, diagonal, 0)
}

pub fn realistic_lens_load_mask(path: usize, aperture_diam: f32, focus_dist: f32, diagonal: f32, mask: usize) -> i32 {
    if !(diagonal > 0.0 && diagonal < mem.f32_from_bits(0x7f800000)) {
        return -1
    }
    if path == 0 || mem.load_u8(path) == 0 {
        return -1
    }
    let size = mem.stack(8, 8)
    let buf = image_io.read_entire_file(path, size)
    if buf == 0 {
        return -1
    }
    // Validate the complete file before reserving a lens in the scene.
    let elements = mem.stack(layout.LENS_STACK_COUNT, 16)
    let count = read_elements(buf, mem.load_usize(size), aperture_diam, elements)
    ffi.lml_free(buf)
    if count <= 0 {
        return -1
    }
    let id = reserve_lens()
    if id < 0 {
        return -1
    }
    let stk = data.lens_stacks() + id as usize * layout.LENS_STACK_SIZE
    mem.copy(stk + layout.LENS_STACK_ELEMENTS, elements, count as usize * layout.LENS_ELEMENT_SIZE)
    let rear = elements + (count - 1) as usize * layout.LENS_ELEMENT_SIZE
    let thickness = mem.load_f32(rear + layout.LENS_ELEMENT_THICKNESS)
    let radius = mem.load_f32(rear + layout.LENS_ELEMENT_APERTURE)
    mem.store_i32(stk + layout.LENS_STACK_COUNT, count)
    mem.store_f32(stk + layout.LENS_STACK_REAR_Z, thickness)
    mem.store_f32(stk + layout.LENS_STACK_REAR_RADIUS, radius)
    mem.store_f32(stk + layout.LENS_STACK_THICKNESS, thickness)
    mem.store_f32(stk + layout.LENS_STACK_FOCUS_DISTANCE, focus_dist)
    mem.store_f32(stk + layout.LENS_STACK_FILM_DIAGONAL, diagonal * 0.001)
    mem.store_f32(stk + layout.LENS_STACK_MASK_RADIUS, 1.0)
    if mask != 0 && !load_aperture(stk, mask) {
        args_log.warn(mem.literal("Could not load aperture image, using circular stops."))
    }
    focus_thick_lens(stk, focus_dist)
    compute_exit_pupil_bounds(stk)
    return id
}

pub fn realistic_lens_set_diagonal(lens_id: i32, diag_mm: f32) {
    let ok0: bool = lens_id >= 0
    let ok1: bool = lens_id < 16
    let ok_d: bool = diag_mm > 0.0 as f32
    if !((ok0 && ok1) && ok_d) {
        return
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let diag_p: usize = stk + layout.LENS_STACK_FILM_DIAGONAL
    let old_diag: f32 = mem.load_f32(diag_p)
    let diag_m: f32 = diag_mm * 0.001 as f32
    if !(diag_m < old_diag || diag_m > old_diag) {
        return
    }
    mem.store_f32(diag_p, diag_m)
    let fd_p: usize = stk + layout.LENS_STACK_FOCUS_DISTANCE
    let orz: f32 = mem.load_f32(stk + layout.LENS_STACK_THICKNESS)
    mem.store_f32(stk + layout.LENS_STACK_REAR_Z, orz)
    let cnt: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if cnt > 0 {
        let lth_p: usize = stk + layout.LENS_STACK_ELEMENTS + (cnt - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        mem.store_f32(lth_p, orz)
    }
    let fdist: f32 = mem.load_f32(fd_p)
    focus_thick_lens(stk, fdist)
    compute_exit_pupil_bounds(stk)
}

pub fn realistic_lens_rear_z(lens_id: i32) -> f32 {
    let ok0: bool = lens_id >= 0
    if !(ok0 && (lens_id < 16)) {
        return 0.0 as f32
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let rz: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    return rz
}

// Intersect ray with spherical lens element centered at (0, 0, zCenter) of radius R
fn lens_intersect_sphere(R: f32, zCenter: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_t: usize, out_n: usize) -> i32 {
    let ox: f32 = ro.x
    let oy: f32 = ro.y
    let oz: f32 = ro.z - zCenter
    let dx: f32 = rd.x
    let dy: f32 = rd.y
    let dz: f32 = rd.z
    let a0: f32 = dx * dx
    let a1: f32 = a0 + (dy * dy)
    let a: f32 = a1 + (dz * dz)
    if !(a > 0.0 as f32) {
        return 0
    }
    let b0: f32 = dx * ox
    let b1: f32 = b0 + (dy * oy)
    let b: f32 = 2.0 as f32 * (b1 + (dz * oz))
    let c0: f32 = ox * ox
    let c1: f32 = c0 + (oy * oy)
    let c2: f32 = c1 + (oz * oz)
    let c: f32 = c2 - (R * R)
    let disc = float_bits.diff_of_products(b, b, 4.0 as f32 * a, c)
    if !(disc >= 0.0) {
        return 0
    }
    let root = ffi.sqrt_f32(disc)
    let q = -0.5 as f32 * (b + ffi.copysign_f32(root, b))
    let t0a: f32 = q / a
    let qz: bool = q == 0.0 as f32
    let t1a: f32 = if qz { t0a } else { c / q }
    let sw: bool = t0a > t1a
    let t0: f32 = if sw { t1a } else { t0a }
    let t1: f32 = if sw { t0a } else { t1a }
    let dz_pos: bool = dz > 0.0 as f32
    let t: f32 = if dz_pos != (R > 0.0 as f32) { t0 } else { t1 }
    if !(t >= 0.0) {
        return 0
    }
    let hx: f32 = ox + (t * dx)
    let hy: f32 = oy + (t * dy)
    let n0: rec.Vec3f = linalg_shims.vec3_make(hx, hy, oz + (t * dz))
    let n1: rec.Vec3f = linalg_shims.vec3_normalize(n0)
    let dot: f32 = linalg_shims.dot_normal(n1, rd)
    let flip: bool = dot > 0.0 as f32
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n1)
    let nf: rec.Vec3f = if flip { nn } else { n1 }
    mem.store_f32(out_t, t)
    codec.write_vec3f(out_n, nf)
    return 1
}

// Trace in camera space (+z towards the scene). From the scene a sampled
// front cap already supplies its intersection and must not be hit twice.
fn trace_lenses(stk: usize, ro_in: rec.Vec3f, rd_in: rec.Vec3f, from_film: bool, front_z: f32,
                front_normal: usize, bound: bool, out_ro: usize, out_rd: usize) -> f32 {
    let t_hit = mem.stack(4, 4)
    let normal = mem.stack(layout.VEC3F_SIZE, 8)
    let wt = mem.stack(layout.VEC3F_SIZE, 8)
    let etap = mem.stack(4, 4)
    let count = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    var z = if from_film { 0.0 as f32 } else { front_z }
    var ro = ro_in
    var rd = rd_in
    var weight: f32 = 1.0
    var i: i32 = 0
    while i < count {
        let index = if from_film { count - 1 - i } else { i }
        let el = stk + layout.LENS_STACK_ELEMENTS + index as usize * layout.LENS_ELEMENT_SIZE
        let radius = mem.load_f32(el + layout.LENS_ELEMENT_RADIUS)
        let thickness = mem.load_f32(el + layout.LENS_ELEMENT_THICKNESS)
        var aperture = mem.load_f32(el + layout.LENS_ELEMENT_APERTURE)
        if from_film {
            z = z + thickness
        }
        if i == 0 && front_normal != 0 {
            codec.write_vec3f(normal, codec.read_vec3f(front_normal))
        } else {
            var t: f32 = 0.0
            if radius == 0.0 {
                if rd.z == 0.0 {
                    return 0.0
                }
                t = (z - ro.z) / rd.z
                if !(t >= 0.0) {
                    return 0.0
                }
            } else {
                if lens_intersect_sphere(radius, z - radius, ro, rd, t_hit, normal) == 0 {
                    return 0.0
                }
                t = mem.load_f32(t_hit)
            }
            ro = linalg_shims.vec3_add(ro, linalg_shims.vec3_scale(rd, t))
        }
        if radius == 0.0 && mem.load_usize(stk + layout.LENS_STACK_MASK) != 0 && !bound && (from_film || front_normal != 0) {
            weight = weight * stop_transmission(stk, ro, aperture)
            if weight == 0.0 {
                return 0.0
            }
        } else {
            if radius == 0.0 && bound {
                // Enclose the entire rotating footprint, including bilinear taps.
                aperture = aperture * mem.load_f32(stk + layout.LENS_STACK_MASK_RADIUS)
            }
            if ro.x * ro.x + ro.y * ro.y > aperture * aperture {
                return 0.0
            }
        }
        if radius != 0.0 {
            var before: f32 = 1.0
            if index > 0 {
                let previous = mem.load_f32(el - layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_ETA)
                if previous != 0.0 {
                    before = previous
                }
            }
            let eta = mem.load_f32(el + layout.LENS_ELEMENT_ETA)
            let after = if eta == 0.0 { 1.0 as f32 } else { eta }
            let ratio = if from_film { before / after } else { after / before }
            let wi = linalg_shims.vec3_normalize(linalg_shims.vec3_neg(rd))
            if scattering.refract(wi, codec.read_vec3f(normal), ratio, etap, wt) == 0 {
                return 0.0
            }
            rd = codec.read_vec3f(wt)
        }
        if !from_film {
            z = z - thickness
        }
        i = i + 1
    }
    if out_ro != 0 {
        codec.write_vec3f(out_ro, ro)
        codec.write_vec3f(out_rd, rd)
    }
    return weight
}

fn prepare_front(stk: usize) {
    let count = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    var i: i32 = 0
    var z: f32 = 0.0
    while i < count {
        z = z + mem.load_f32(stk + layout.LENS_STACK_ELEMENTS + i as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS)
        i = i + 1
    }
    let pi: f32 = 3.141592653589793
    let r = ffi.fabs_f32(mem.load_f32(stk + layout.LENS_ELEMENT_RADIUS))
    var aperture = mem.load_f32(stk + layout.LENS_ELEMENT_APERTURE)
    var height: f32 = 0.0
    var area: f32 = 0.0
    if r == 0.0 {
        aperture = aperture * mem.load_f32(stk + layout.LENS_STACK_MASK_RADIUS)
        area = pi * (aperture * aperture)
    } else {
        aperture = ffi.minnum_f32(r, aperture)
        height = aperture * aperture / (r + ffi.sqrt_f32(ffi.maxnum_f32(0.0, (r - aperture) * (r + aperture))))
        area = 2.0 * pi * r * height
    }
    mem.store_f32(stk + layout.LENS_STACK_FRONT_Z, z)
    mem.store_f32(stk + layout.LENS_STACK_FRONT_APERTURE, aperture)
    mem.store_f32(stk + layout.LENS_STACK_FRONT_HEIGHT, height)
    mem.store_f32(stk + layout.LENS_STACK_FRONT_AREA, area)
}

fn front_normal(stk: usize, p: rec.Vec3f) -> rec.Vec3f {
    let r = mem.load_f32(stk + layout.LENS_ELEMENT_RADIUS)
    if r == 0.0 {
        return linalg_shims.vec3_make(0.0, 0.0, 1.0)
    }
    let z = mem.load_f32(stk + layout.LENS_STACK_FRONT_Z)
    return linalg_shims.vec3_normalize(linalg_shims.vec3_make(p.x / r, p.y / r, 1.0 + (p.z - z) / r))
}

fn direction_pdf(stk: usize, sensor_area: f32, cos_scene: f32, cos_film: f32, pupil_pdf: f32) -> f32 {
    let rear_z = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    let c2 = cos_film * cos_film
    let joint = (rear_z * rear_z) * cos_scene * pupil_pdf / (sensor_area * (c2 * c2))
    return joint * mem.load_f32(stk + layout.LENS_STACK_FRONT_AREA)
}

// Blend only the outer sixteenth of each radial interval towards its
// neighbor's union. A reversed ray may round to either side of a seam.
fn pupil_bounds(stk: usize, radius: f32) -> rec.Bounds2f {
    let diag = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let index = ffi.minnum_f32(64.0, radius / (diag * 0.5) * 64.0)
    let i = if index >= 64.0 { 63 } else { index as i32 }
    let bounds = stk + layout.LENS_STACK_PUPIL_BOUNDS
    let b = codec.read_bounds2f(bounds + i as usize * layout.BOUNDS2F_SIZE)
    let f = index - i as f32
    let width: f32 = 0.0625
    if (f >= width && f <= 1.0 - width) || b.x_min >= b.x_max || b.y_min >= b.y_max {
        return b
    }
    let j = if f < width { i - 1 } else { i + 1 }
    if j < 0 || j > 63 {
        return b
    }
    let a = codec.read_bounds2f(bounds + j as usize * layout.BOUNDS2F_SIZE)
    if a.x_min >= a.x_max || a.y_min >= a.y_max {
        return b
    }
    let u = ffi.minnum_f32(f, 1.0 - f) / width
    let t = u * u * (3.0 - 2.0 * u)
    let x_min = ffi.minnum_f32(b.x_min, float_bits.lerp(t, ffi.minnum_f32(a.x_min, b.x_min), b.x_min))
    let y_min = ffi.minnum_f32(b.y_min, float_bits.lerp(t, ffi.minnum_f32(a.y_min, b.y_min), b.y_min))
    let x_max = ffi.maxnum_f32(b.x_max, float_bits.lerp(t, ffi.maxnum_f32(a.x_max, b.x_max), b.x_max))
    let y_max = ffi.maxnum_f32(b.y_max, float_bits.lerp(t, ffi.maxnum_f32(a.y_max, b.y_max), b.y_max))
    return rec.Bounds2f { x_min, y_min, x_max, y_max }
}

fn focus_thick_lens(stk: usize, focus_dist: f32) {
    let ro1: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd1: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let ro2: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd2: usize = mem.stack(layout.VEC3F_SIZE, 4)
    if !(focus_dist > 0.0 as f32) {
        return
    }
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if !(ne > 0) {
        return
    }
    var zi: i32 = 0
    var fz_acc: f32 = 0.0 as f32
    var fz_acc1: f32 = 0.0
    loop {
        let zp: usize = stk + layout.LENS_STACK_ELEMENTS + zi as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        let zth: f32 = mem.load_f32(zp)
        fz_acc1 = fz_acc + zth
        let zi1: i32 = zi + 1
        if !(zi1 < ne) {
            break
        }
        zi = zi1
        fz_acc = fz_acc1
    }
    let rz_p: usize = stk + layout.LENS_STACK_REAR_Z
    let rear_z: f32 = mem.load_f32(rz_p)
    let film_diag: f32 = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let parax_x: f32 = film_diag * 0.001 as f32
    let ro_sc: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0 as f32, fz_acc1 + 1.0 as f32)
    let rd_sc: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    // v4 applies Scale(1, 1, -1) to this ray, including its error
    // offset. We already trace with camera-space z, so keep the offset
    // and cancel the reflection by using the identity transform.
    let identity = mem.stack(layout.TRANSFORM_SIZE, 16)
    let unused = mem.stack(8, 8)
    linalg_shims.xform_identity(identity)
    linalg_shims.mat4_apply_ray_tmax(identity + layout.TRANSFORM_MATRIX, ro_sc, rd_sc, 0.0, ro1, rd1, unused)
    let shifted = codec.read_vec3f(ro1)
    let ok1 = trace_lenses(stk, shifted, rd_sc, false, fz_acc1, 0, false, ro1, rd1)
    if ok1 == 0.0 {
        return
    }
    let ro_fl: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0 as f32, rear_z - 1.0 as f32)
    let rd_fl: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let ok2 = trace_lenses(stk, ro_fl, rd_fl, true, 0.0, 0, false, ro2, rd2)
    if ok2 == 0.0 {
        return
    }
    let o1: rec.Vec3f = codec.read_vec3f(ro1)
    let d1: rec.Vec3f = codec.read_vec3f(rd1)
    let o2: rec.Vec3f = codec.read_vec3f(ro2)
    let d2: rec.Vec3f = codec.read_vec3f(rd2)
    let d1x: f32 = d1.x
    let d2x: f32 = d2.x
    let ad1x: f32 = ffi.fabs_f32(d1x)
    let ad2x: f32 = ffi.fabs_f32(d2x)
    let g1: bool = ad1x > 1e-12 as f32
    if !(g1 && (ad2x > 1e-12 as f32)) {
        return
    }
    let o1x: f32 = o1.x
    let o1z: f32 = o1.z
    let d1z: f32 = d1.z
    let fz0: f32 = - (o1z + ((-o1x / d1x) * d1z))
    let pz0: f32 = - (o1z + (((parax_x - o1x) / d1x) * d1z))
    let pz1: f32 = - (o2.z + (((parax_x - o2.x) / d2x) * d2.z))
    let f_len: f32 = fz0 - pz0
    let t_a0: f32 = pz1 - -focus_dist
    let t_a: f32 = t_a0 - pz0
    let c_val = t_a * (t_a0 - 4.0 as f32 * f_len - pz0)
    if !(c_val > 0.0 as f32) {
        return
    }
    let rc: f32 = ffi.sqrt_f32(c_val)
    let new_rz: f32 = rear_z + (0.5 as f32 * ((t_a0 + pz0) - rc))
    if !(new_rz > 0.001 as f32) {
        return
    }
    let last_th_p: usize = stk + layout.LENS_STACK_ELEMENTS + (ne - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
    mem.store_f32(last_th_p, new_rz)
    mem.store_f32(rz_p, new_rz)
}

// The v4 exit pupil estimate uses a 1024 x 1024 low-discrepancy
// sequence in each of the 64 radial film intervals.
const PUPIL_SAMPLES: i32 = 1048576

fn bound_exit_pupil(stk: usize, film_x0: f32, film_x1: f32) -> rec.Bounds2f {
    let rear_z: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    let rear_r: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_RADIUS)
    let last = mem.load_i32(stk + layout.LENS_STACK_COUNT) - 1
    let stop = mem.load_f32(stk + last as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_RADIUS) == 0.0
    let scale = if stop { ffi.maxnum_f32(1.0, mem.load_f32(stk + layout.LENS_STACK_MASK_RADIUS)) } else { 1.0 as f32 }
    let proj_r = rear_r * scale * 1.5
    let proj_w: f32 = proj_r * 2.0 as f32
    let neg_proj_r: f32 = -proj_r
    var i: i32 = 0
    var min_x: f32 = mem.f32_from_bits(0x7f800000)
    var min_y: f32 = mem.f32_from_bits(0x7f800000)
    var max_x: f32 = mem.f32_from_bits(0xff800000)
    var max_y: f32 = mem.f32_from_bits(0xff800000)
    while i < PUPIL_SAMPLES {
        let i64_value: i64 = i as u32 as i64
        let u0: f32 = sampling.radical_inverse_indexed(0, i64_value)
        let u1: f32 = sampling.radical_inverse_indexed(1, i64_value)
        let rx_a: f32 = (1.0 as f32 - u0) * neg_proj_r
        let rx: f32 = rx_a + (u0 * proj_r)
        let ry_a: f32 = (1.0 as f32 - u1) * neg_proj_r
        let ry: f32 = ry_a + (u1 * proj_r)
        let in_x0: bool = rx >= min_x
        let in_x1: bool = rx <= max_x
        let in_y0: bool = ry >= min_y
        let in_y1: bool = ry <= max_y
        let in_x: bool = in_x0 && in_x1
        var min_x_n: f32 = 0.0
        var min_y_n: f32 = 0.0
        var max_x_n: f32 = 0.0
        var max_y_n: f32 = 0.0
        if in_x && (in_y0 && in_y1) {
            min_x_n = min_x
            min_y_n = min_y
            max_x_n = max_x
            max_y_n = max_y
        } else {
            let t_fx = (i as f32 + 0.5) / (PUPIL_SAMPLES as f32)
            let fx_a: f32 = (1.0 as f32 - t_fx) * film_x0
            let pf: rec.Vec3f = linalg_shims.vec3_make(fx_a + (t_fx * film_x1), 0.0 as f32, 0.0 as f32)
            let pr: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rear_z)
            let d = linalg_shims.vec3_sub(pr, pf)
            if trace_lenses(stk, pf, d, true, 0.0, 0, true, 0, 0) > 0.0 {
                let nx0: f32 = ffi.minnum_f32(min_x, rx)
                let ny0: f32 = ffi.minnum_f32(min_y, ry)
                let nx1: f32 = ffi.maxnum_f32(max_x, rx)
                let ny1: f32 = ffi.maxnum_f32(max_y, ry)
                min_x_n = nx0
                min_y_n = ny0
                max_x_n = nx1
                max_y_n = ny1
            } else {
                min_x_n = min_x
                min_y_n = min_y
                max_x_n = max_x
                max_y_n = max_y
            }
        }
        let i1: i32 = i + 1
        i = i1
        min_x = min_x_n
        min_y = min_y_n
        max_x = max_x_n
        max_y = max_y_n
    }
    let vx: bool = min_x <= max_x
    if !(vx && (min_y <= max_y)) {
        let e0: rec.Bounds2f = rec.Bounds2f { x_min: 1.0 as f32, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
        let e1: rec.Bounds2f = vec.with_bounds2f_1(e0, 1.0 as f32)
        let e2: rec.Bounds2f = vec.with_bounds2f_2(e1, -1.0 as f32)
        let e3: rec.Bounds2f = vec.with_bounds2f_3(e2, -1.0 as f32)
        return e3
    }
    let pw2: f32 = proj_w * proj_w
    let diag: f32 = ffi.sqrt_f32(pw2 + pw2)
    let exp = (diag * 2.0) / ffi.sqrt_f32(PUPIL_SAMPLES as f32)
    let bx0: f32 = min_x - exp
    let by0: f32 = min_y - exp
    let bx1: f32 = max_x + exp
    let by1: f32 = max_y + exp
    let b0: rec.Bounds2f = rec.Bounds2f { x_min: bx0, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
    let b1: rec.Bounds2f = vec.with_bounds2f_1(b0, by0)
    let b2: rec.Bounds2f = vec.with_bounds2f_2(b1, bx1)
    let b3: rec.Bounds2f = vec.with_bounds2f_3(b2, by1)
    return b3
}

fn sample_film_intervals(first: i64, end: i64, tid: i32, stk: usize) {
    let diagonal = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    var i = first
    while i < end {
        let r0 = (i as f32 / 64.0) * diagonal * 0.5
        let r1 = ((i + 1) as f32 / 64.0) * diagonal * 0.5
        let bounds = bound_exit_pupil(stk, r0, r1)
        codec.write_bounds2f(stk + layout.LENS_STACK_PUPIL_BOUNDS + i as usize * layout.BOUNDS2F_SIZE, bounds)
        i = i + 1
    }
}

fn compute_exit_pupil_bounds(stk: usize) {
    prepare_front(stk)
    ffi.lml_parallel_for(0, 64, 1, mem.function(sample_film_intervals), stk)
}

pub fn realistic_generate_ray_weighted(cam: usize, lens_id: i32, p_film: rec.Vec2f, u_lens: rec.Vec2f, time: f32, med_id: i32, out_weight: usize, out_pdf_dir: usize) -> rec.Ray {
    let ro_out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd_out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m_p = animated.transform_at(cam, time, frame)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let lid_ok0: bool = lens_id >= 0
    if lid_ok0 && (lens_id < 16) {
        let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
        let rear_z: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
        let px: f32 = p_film.x
        let py: f32 = p_film.y
        let rxf: f32 = rx as f32
        let ryf: f32 = ry as f32
        if rx > 0 && ry > 0 {
            let film_diag = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
            let aspect = ryf / rxf
            let width = ffi.sqrt_f32((film_diag * film_diag) / (1.0 as f32 + aspect * aspect))
            let height = aspect * width
            let u = px / rxf
            let v = py / ryf
            let fx = - ((1.0 as f32 - u) * (-width * 0.5) + u * (width * 0.5))
            let fy = (1.0 as f32 - v) * (-height * 0.5) + v * (height * 0.5)
            let p_sens: rec.Vec3f = linalg_shims.vec3_make(fx, fy, 0.0 as f32)
            let rf2_0: f32 = fx * fx
            let r_film: f32 = ffi.sqrt_f32(rf2_0 + (fy * fy))
            let pb = pupil_bounds(stk, r_film)
            let bx0: f32 = pb.x_min
            let by0: f32 = pb.y_min
            let bx1: f32 = pb.x_max
            let by1: f32 = pb.y_max
            let bdx: f32 = bx1 - bx0
            let bdy: f32 = by1 - by0
            let area: f32 = bdx * bdy
            let dx_ok: bool = bdx > 0.0 as f32
            let dy_ok: bool = bdy > 0.0 as f32
            let ar_ok: bool = area > 0.0 as f32
            if (dx_ok && dy_ok) && ar_ok {
                let pdf_ep: f32 = 1.0 as f32 / area
                let ux: f32 = u_lens.x
                let uy: f32 = u_lens.y
                let plx_a: f32 = (1.0 as f32 - ux) * bx0
                let plx: f32 = plx_a + (ux * bx1)
                let ply_a: f32 = (1.0 as f32 - uy) * by0
                let ply: f32 = ply_a + (uy * by1)
                let rf_nz: bool = r_film < 0.0 as f32 || r_film > 0.0 as f32
                let sin_raw: f32 = fy / r_film
                let cos_raw: f32 = fx / r_film
                let sin_t: f32 = if rf_nz { sin_raw } else { 0.0 as f32 }
                let cos_t: f32 = if rf_nz { cos_raw } else { 1.0 as f32 }
                let rot_x0: f32 = -sin_t * ply
                let rot_x: f32 = rot_x0 + (cos_t * plx)
                let rot_y0: f32 = cos_t * ply
                let p_pupil: rec.Vec3f = linalg_shims.vec3_make(rot_x, rot_y0 + (sin_t * plx), rear_z)
                let d_init = linalg_shims.vec3_sub(p_pupil, p_sens)
                let transmission = trace_lenses(stk, p_sens, d_init, true, 0.0, 0, false, ro_out, rd_out)
                if transmission != 0.0 {
                    let ro = codec.read_vec3f(ro_out)
                    let rd = codec.read_vec3f(rd_out)
                    let cosine = linalg_shims.vec3_normalize(d_init).z
                    if out_weight != 0 {
                        let c2 = cosine * cosine
                        let denom = pdf_ep * (rear_z * rear_z)
                        mem.store_f32(out_weight, transmission * (c2 * c2 / denom))
                    }
                    if out_pdf_dir != 0 {
                        let scene_cos = linalg_shims.dot_normal(linalg_shims.vec3_normalize(rd), front_normal(stk, ro))
                        mem.store_f32(out_pdf_dir, direction_pdf(stk, width * height, scene_cos, cosine, pdf_ep))
                    }
                    // RealisticCamera applies the same origin offset as other
                    // cameras but explicitly normalizes its final direction.
                    let limit = mem.stack(4, 8)
                    linalg_shims.mat4_apply_ray_tmax(m_p, ro, rd, 0.0, ro_out, rd_out, limit)
                    let ow = codec.read_vec3f(ro_out)
                    let dw0 = codec.read_vec3f(rd_out)
                    let dw: rec.Vec3f = linalg_shims.vec3_normalize(dw0)
                    let r0: rec.Ray = rec.Ray { origin: ow, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
                    let r1: rec.Ray = vec.with_ray_1(r0, dw)
                    let r2: rec.Ray = vec.with_ray_2(r1, time)
                    let r3: rec.Ray = vec.with_ray_3(r2, med_id)
                    return r3
                }
            }
        }
    }
    if out_weight != 0 {
        mem.store_f32(out_weight, 0.0 as f32)
    }
    let rz0: rec.Ray = rec.Ray { origin: rec.zero_vec3f(), direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let rz1: rec.Ray = vec.with_ray_1(rz0, rec.zero_vec3f())
    let rz2: rec.Ray = vec.with_ray_2(rz1, time)
    let rz3: rec.Ray = vec.with_ray_3(rz2, med_id)
    return rz3
}

pub type CameraEvaluation {
    pub weight: f32
    pub position_pdf: f32
    pub direction_pdf: f32
    pub raster: rec.Vec2f
}

fn rejected(raster: rec.Vec2f) -> CameraEvaluation {
    return CameraEvaluation { weight: 0.0, position_pdf: 0.0, direction_pdf: 0.0, raster }
}

fn front_eval(cam: usize, stk: usize, bounds: rec.F32x4, p: rec.Vec3f, w: rec.Vec3f) -> CameraEvaluation {
    let n = front_normal(stk, p)
    let cosine = linalg_shims.dot_normal(w, n)
    if !(cosine > 0.0) {
        return rejected(rec.zero_vec2f())
    }
    let origin = mem.stack(layout.VEC3F_SIZE, 8)
    let direction = mem.stack(layout.VEC3F_SIZE, 8)
    let normal = mem.stack(layout.VEC3F_SIZE, 8)
    codec.write_vec3f(normal, n)
    let front_z = mem.load_f32(stk + layout.LENS_STACK_FRONT_Z)
    let transmission = trace_lenses(stk, p, linalg_shims.vec3_neg(w), false, front_z, normal, false, origin, direction)
    if !(transmission > 0.0) {
        return rejected(rec.zero_vec2f())
    }
    let ro = codec.read_vec3f(origin)
    let rd = codec.read_vec3f(direction)
    let t = -ro.z / rd.z
    if !(rd.z < 0.0 && t > 0.0 && t - t == 0.0) {
        return rejected(rec.zero_vec2f())
    }
    let pf = linalg_shims.vec3_add(ro, linalg_shims.vec3_scale(rd, t))
    let width = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X) as f32
    let height = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y) as f32
    let diag = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let aspect = height / width
    let sx = ffi.sqrt_f32((diag * diag) / (1.0 + aspect * aspect))
    let sy = aspect * sx
    let raster = rec.Vec2f { x: ((-pf.x + sx * 0.5) / sx) * width, y: ((pf.y + sy * 0.5) / sy) * height }
    if !(raster.x >= bounds.x && raster.x <= bounds.z && raster.y >= bounds.y && raster.y <= bounds.w) {
        return rejected(raster)
    }
    let r = ffi.sqrt_f32(pf.x * pf.x + pf.y * pf.y)
    let b = pupil_bounds(stk, r)
    if !(b.x_max > b.x_min && b.y_max > b.y_min) {
        return rejected(raster)
    }
    let area = (b.x_max - b.x_min) * (b.y_max - b.y_min)
    let rear_z = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    let pr = linalg_shims.vec3_add(ro, linalg_shims.vec3_scale(rd, (rear_z - ro.z) / rd.z))
    let c = if r == 0.0 { 1.0 as f32 } else { pf.x / r }
    let s = if r == 0.0 { 0.0 as f32 } else { pf.y / r }
    let x = c * pr.x + s * pr.y
    let y = -s * pr.x + c * pr.y
    if !(x >= b.x_min && x <= b.x_max && y >= b.y_min && y <= b.y_max) {
        return rejected(raster)
    }
    let sensor_area = sx * sy
    let pdf = direction_pdf(stk, sensor_area, cosine, -linalg_shims.vec3_normalize(rd).z, 1.0 / area)
    if !(pdf > 0.0 && pdf - pdf == 0.0) {
        return rejected(raster)
    }
    let position = 1.0 as f32 / mem.load_f32(stk + layout.LENS_STACK_FRONT_AREA)
    return CameraEvaluation { weight: transmission / sensor_area, position_pdf: position, direction_pdf: pdf, raster }
}

pub fn camera_eval(cam: usize, bounds: rec.F32x4, origin: rec.Vec3f, w: rec.Vec3f, tolerance: f32) -> CameraEvaluation {
    let id = mem.load_i32(cam + layout.PBRT_CAMERA_KIND) - 3
    if id < 0 || id >= 16 {
        return rejected(rec.zero_vec2f())
    }
    let stk = data.lens_stacks() + id as usize * layout.LENS_STACK_SIZE
    let area = mem.load_f32(stk + layout.LENS_STACK_FRONT_AREA)
    let aperture = mem.load_f32(stk + layout.LENS_STACK_FRONT_APERTURE) + tolerance
    var p = origin
    if !(area > 0.0) || p.x * p.x + p.y * p.y > aperture * aperture {
        return rejected(rec.zero_vec2f())
    }
    let radius = mem.load_f32(stk + layout.LENS_ELEMENT_RADIUS)
    let z = mem.load_f32(stk + layout.LENS_STACK_FRONT_Z)
    if radius == 0.0 {
        if ffi.fabs_f32(p.z - z) > tolerance {
            return rejected(rec.zero_vec2f())
        }
        p = linalg_shims.vec3_make(p.x, p.y, z)
    } else {
        let r = ffi.fabs_f32(radius)
        let op = linalg_shims.vec3_make(p.x, p.y, (p.z - z) + radius)
        let length = linalg_shims.vec3_len(op)
        if !(length > 0.0) || ffi.fabs_f32(length - r) > tolerance || op.z * radius < 0.0 {
            return rejected(rec.zero_vec2f())
        }
        p = linalg_shims.vec3_add(p, linalg_shims.vec3_scale(op, (r - length) / length))
    }
    return front_eval(cam, stk, bounds, p, w)
}

// Uniform area on a spherical cap is uniform height, for either curvature.
fn sample_front(stk: usize, u: rec.Vec2f) -> rec.Vec3f {
    let disk = sampling.sample_uniform_disk_concentric(u)
    let radius = mem.load_f32(stk + layout.LENS_ELEMENT_RADIUS)
    let z = mem.load_f32(stk + layout.LENS_STACK_FRONT_Z)
    if radius == 0.0 {
        let aperture = mem.load_f32(stk + layout.LENS_STACK_FRONT_APERTURE)
        return linalg_shims.vec3_make(aperture * disk.x, aperture * disk.y, z)
    }
    let height = mem.load_f32(stk + layout.LENS_STACK_FRONT_HEIGHT)
    let s = height * (disk.x * disk.x + disk.y * disk.y)
    let k = ffi.sqrt_f32(ffi.maxnum_f32(0.0, height * (2.0 * ffi.fabs_f32(radius) - s)))
    return linalg_shims.vec3_make(disk.x * k, disk.y * k, z - ffi.copysign_f32(s, radius))
}

pub fn camera_sample_wi(cam: usize, frame: usize, bounds: rec.F32x4, ref_p: rec.Vec3f, u: rec.Vec2f, out_sample: usize) -> i32 {
    let id = mem.load_i32(cam + layout.PBRT_CAMERA_KIND) - 3
    if id < 0 || id >= 16 {
        return 0
    }
    let stk = data.lens_stacks() + id as usize * layout.LENS_STACK_SIZE
    let area = mem.load_f32(stk + layout.LENS_STACK_FRONT_AREA)
    if !(area > 0.0) {
        return 0
    }
    let local = sample_front(stk, u)
    let n = linalg_shims.vec3_normalize(linalg_shims.xform_apply_normal(frame, front_normal(stk, local)))
    let lens = linalg_shims.mat4_apply_point(frame, local)
    let delta = linalg_shims.vec3_sub(lens, ref_p)
    let d2 = linalg_shims.vec3_len_sq(delta)
    if !(d2 > 0.0 && d2 - d2 == 0.0) {
        return 0
    }
    let d = ffi.sqrt_f32(d2)
    let wi = linalg_shims.vec3_make(delta.x / d, delta.y / d, delta.z / d)
    let cosine = -linalg_shims.dot_normal(wi, n)
    let pdf = d2 / (area * cosine)
    if !(pdf > 0.0 && pdf - pdf == 0.0) {
        return 0
    }
    // Preserve the sampled point exactly at thin stop edges.
    let w = linalg_shims.vec3_normalize(linalg_shims.mat4_apply_vec(frame + layout.TRANSFORM_INVERSE, linalg_shims.vec3_neg(wi)))
    let v = front_eval(cam, stk, bounds, local, w)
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
