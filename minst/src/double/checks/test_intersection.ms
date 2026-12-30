use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.linalg_shims as vec
use checks.scene_files
use render.bvh
use render.accel_extra
use scene.parser
use scene.scene
use tables.rgb2spec_init
use render.shapes
use std.native as mem

fn build(tree: usize, mesh: usize, points: usize, indices: usize, count: i32) -> bool {
    var i: i32 = 0
    while i < 3 * count {
        mem.store_i32(indices + i as usize * 4, i)
        i = i + 1
    }
    return build_indexed(tree, mesh, points, indices, 3 * count, count)
}

fn build_indexed(tree: usize, mesh: usize, points: usize, indices: usize, nverts: i32, count: i32) -> bool {
    init_mesh(mesh, points, indices, nverts, count)
    return bvh.bvh_build(tree, mesh, 1) != 0
}

fn init_mesh(mesh: usize, points: usize, indices: usize, nverts: i32, count: i32) {
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, nverts)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, count)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, points)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, indices)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, 7)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, -1)
}

fn point(base: usize, i: usize, x: f64, y: f64, z: f64) {
    let p: usize = base + i * layout.VEC3F_SIZE
    mem.store_f64(p, x)
    mem.store_f64(p + 8, y)
    mem.store_f64(p + 16, z)
}

// Closest-hit and shadow rays use the same closed initial endpoint.
fn check_ray(tree: usize, ro: rec.Vec3f, rd: rec.Vec3f, t: f64, face: i32) -> bool {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let hit: i32 = bvh.bvh_intersect(tree, ro, rd, t, si)
    if hit != bvh.bvh_intersect_p(tree, ro, rd, t) { return false }
    if bvh.bvh_intersect_p(tree, ro, rd, ffi.lml_next_double_down(t)) != 0 { return false }
    if face < 0 { return hit == 0 }
    if hit == 0 || mem.load_f64(si + layout.SURFACE_INTERACTION_T) != t || mem.load_i32(si + layout.SURFACE_INTERACTION_FACE) != face { return false }
    if bvh.bvh_intersect(tree, ro, rd, 100.0 as f64, si) == 0 { return false }
    return mem.load_f64(si + layout.SURFACE_INTERACTION_T) == t && mem.load_i32(si + layout.SURFACE_INTERACTION_FACE) == face
}

fn slab_ray(tree: usize, o: i32, d: i32, face: i32) -> bool {
    // A nonzero direction whose reciprocal overflows can still cross x=0.
    let bits: usize = mem.stack(8, 8)
    mem.store_i64(bits, 281474976710656)
    let delta: f64 = mem.load_f64(bits)
    let z: f64 = 0.0
    let ro: rec.Vec3f = vec.vec3_make(o as f64 * delta, z, z)
    let rd: rec.Vec3f = vec.vec3_make(d as f64 * delta, 1.0 as f64, z)
    return check_ray(tree, ro, rd, 2.0 as f64, face)
}

fn check_slabs(kd: bool) -> bool {
    let points: usize = mem.stack(72, 16)
    let indices: usize = mem.stack(12, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    point(points, 0, 0.0 as f64, 2.0 as f64, -1.0 as f64)
    point(points, 1, 1.0 as f64, 2.0 as f64, 0.0 as f64)
    point(points, 2, 0.0 as f64, 2.0 as f64, 1.0 as f64)
    if kd {
        mem.store_i32(indices, 0)
        mem.store_i32(indices + 4, 1)
        mem.store_i32(indices + 8, 2)
        init_mesh(mesh, points, indices, 3, 1)
        bvh.kdtree_build(tree, mesh, 1, 0, 0, 0, 0)
    } else {
        if !build(tree, mesh, points, indices, 1) { return false }
    }
    let across: bool = slab_ray(tree, -1, 1, 0) && slab_ray(tree, 1, -1, -1) && slab_ray(tree, 3, -1, 0)
    let boundary: bool = slab_ray(tree, 0, 1, 0) && slab_ray(tree, 0, -1, -1)
    let parallel: bool = slab_ray(tree, 0, 0, 0) && slab_ray(tree, -1, 0, -1)
    bvh.bvh_free(tree)
    return across && boundary && parallel
}

// A far pending child cannot hide a closer coplanar sibling.
fn kd_siblings() -> bool {
    let points: usize = mem.stack(288, 16)
    let indices: usize = mem.stack(48, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let zero: f64 = 0.0
    let one: f64 = 1.0
    var i: i32 = 0
    while i < 4 {
        let y: f64 = if i == 0 { 2.0 as f64 } else { (2 * i + 1) as f64 }
        let w: f64 = if i == 0 { one } else { -8.0 as f64 }
        let idx: usize = (3 * i) as usize
        point(points, idx, zero, y, -one)
        point(points, idx + 1, w, y, zero)
        point(points, idx + 2, zero, y, one)
        i = i + 1
    }
    i = 0
    while i < 12 {
        mem.store_i32(indices + i as usize * 4, i)
        i = i + 1
    }
    init_mesh(mesh, points, indices, 12, 4)
    bvh.kdtree_build(tree, mesh, 1, 0, 0, 0, 0)
    let rd: rec.Vec3f = vec.vec3_make(zero, one, zero)
    let center: bool = check_ray(tree, rec.zero_vec3f(), rd, 2.0 as f64, 0)
    let left: bool = check_ray(tree, vec.vec3_make(-0.125 as f64, zero, zero), rd, 3.0 as f64, 1)
    let right: bool = check_ray(tree, vec.vec3_make(0.125 as f64, zero, zero), rd, 2.0 as f64, 0)
    bvh.bvh_free(tree)
    return center && left && right
}

fn check_tie(tilted: bool) -> bool {
    let points: usize = mem.stack(144, 16)
    let indices: usize = mem.stack(24, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let z: f64 = 0.0
    let t: f64 = 4.0
    let slope: f64 = if tilted { 0.5 as f64 } else { z }
    point(points, 0, -3.0 as f64, -1.0 as f64, t - 3.0 as f64 * slope)
    point(points, 1, 1.0 as f64, -1.0 as f64, t + slope)
    point(points, 2, z, 2.0 as f64, t)
    point(points, 3, -1.0 as f64, -1.0 as f64, t - slope)
    point(points, 4, 3.0 as f64, -1.0 as f64, t + 3.0 as f64 * slope)
    point(points, 5, z, 2.0 as f64, t)
    if !build(tree, mesh, points, indices, 2) { return false }
    // A flat second leaf starts at the current limit. A tilted one can replace it.
    let left: i32 = if tilted { 1 } else { 0 }
    let a: bool = check_ray(tree, vec.vec3_make(-1.0 as f64, z, z), vec.vec3_make(0.25 as f64, z, 1.0 as f64), t, left)
    let b: bool = check_ray(tree, vec.vec3_make(1.0 as f64, z, z), vec.vec3_make(-0.25 as f64, z, 1.0 as f64), t, 1 - left)
    bvh.bvh_free(tree)
    return a && b
}

// A width below the translation ulp requires the compensated shear. The
// expected area and normals exercise each exponent independently of traversal.
fn projected(power: i32) -> bool {
    let points: usize = mem.stack(72, 16)
    let indices: usize = mem.stack(12, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let pt: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let normal: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let z: f64 = 0.0
    let one: f64 = 1.0
    let two: f64 = 2.0
    let h: f64 = ffi.lml_ldexp(one, power)
    point(points, 0, -h, -h, two)
    point(points, 1, h, -h, two)
    point(points, 2, z, h, two)
    if !build(tree, mesh, points, indices, 1) { return false }
    let u: rec.Vec2f = rec.Vec2f { x: 0.25 as f64, y: 0.5 as f64 }
    let pdf: f64 = shapes.tri_sample_area(mesh, 0, u, pt, normal)
    let area: f64 = ffi.lml_ldexp(two, 2 * power)
    let sample: bool = shapes.tri_area(mesh, 0) == area && pdf == one / area && mem.load_f64(normal + 16) == one
    let ro: rec.Vec3f = vec.vec3_make(z, -one, z)
    let rd: rec.Vec3f = vec.vec3_make(z, one, two)
    let miss: rec.Vec3f = vec.vec3_make(h, -one, z)
    let direct: bool = shapes.tri_intersect(mesh, 0, 0, ro, rd, one, si) != 0 && mem.load_f64(si + layout.SURFACE_INTERACTION_T) == one && mem.load_f64(si + layout.SURFACE_INTERACTION_NORMAL + 16) == one
    let endpoints: bool = shapes.tri_intersect_p(mesh, 0, ro, rd, ffi.lml_next_double_down(one)) == 0 && shapes.tri_intersect_p(mesh, 0, miss, rd, one) == 0
    let oblique: bool = check_ray(tree, ro, rd, one, 0) && check_ray(tree, miss, rd, one, -1)
    let axial: bool = check_ray(tree, vec.vec3_make(z, z, z), vec.vec3_make(z, z, one), two, 0)
    bvh.bvh_free(tree)
    return sample && direct && endpoints && oblique && axial
}

// The two central hits lie in separate subtrees. Other triangles force the
// builder to emit several wide nodes. Coincident faces share one leaf.
fn many(count: i32, same: bool) -> bool {
    let points: usize = mem.stack(9216, 16)
    let indices: usize = mem.stack(1536, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let z: f64 = 0.0
    let one: f64 = 1.0
    let t: f64 = 4.0
    var i: i32 = 0
    while i < count {
        let sign: i32 = if (i & 1) == 0 { -1 } else { 1 }
        let x: f64 = if same { z } else { (sign * (1 + 4 * (i / 2))) as f64 }
        point(points, 3 * i as usize, x - 2.0 as f64, -one, t)
        point(points, 3 * i as usize + 1, x + 2.0 as f64, -one, t)
        point(points, 3 * i as usize + 2, if i < 2 { z } else { x }, 2.0 as f64, t)
        i = i + 1
    }
    if !build(tree, mesh, points, indices, count) { return false }
    let a: i32 = if same { count - 1 } else { 0 }
    let b: i32 = if same { count - 1 } else { 1 }
    let left: bool = check_ray(tree, vec.vec3_make(-one, z, z), vec.vec3_make(0.25 as f64, z, one), t, a)
    let right: bool = check_ray(tree, vec.vec3_make(one, z, z), vec.vec3_make(-0.25 as f64, z, one), t, b)
    bvh.bvh_free(tree)
    return left && right
}

// The world-space hit remains two units away when the local ray's
// squared length becomes subnormal, zero or infinite.
fn scaled_instance(power: i32, policy: i32) -> bool {
    let points: usize = mem.stack(9 * 8, 16)
    let indices: usize = mem.stack(12, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let proto: usize = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let instance: usize = mem.stack(layout.PBRT_INSTANCE_SIZE, 32)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let zero: f64 = 0.0
    let one: f64 = 1.0
    let scale: f64 = ffi.lml_ldexp(one, power)
    let h: f64 = ffi.lml_ldexp(one, 1 - power)
    point(points, 0, -one, -one, h)
    point(points, 1, one, -one, h)
    point(points, 2, zero, one, h)
    if !build(proto, mesh, points, indices, 1) { return false }
    mem.fill(instance, 0, layout.PBRT_INSTANCE_SIZE)
    mem.store_usize(instance + layout.PBRT_INSTANCE_PROTOTYPE_BVH, proto)
    vec.xform_scale(one, one, scale, instance + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT)
    let built: i32 = bvh.bvh_build_config(tree, 0, 0, 0, 0, 0, 0, instance, 1, 0, policy, 0)
    var passed: bool = false
    if built != 0 {
        let ro: rec.Vec3f = rec.zero_vec3f()
        let rd: rec.Vec3f = vec.vec3_make(zero, zero, one)
        if check_ray(tree, ro, rd, 2.0 as f64, 0) && bvh.bvh_intersect(tree, ro, rd, 4.0 as f64, si) != 0 {
            let z: usize = 2 * 8
            let pos: f64 = mem.load_f64(si + layout.SURFACE_INTERACTION_P + z)
            let wo: f64 = mem.load_f64(si + layout.SURFACE_INTERACTION_WO + z)
            let gn: f64 = mem.load_f64(si + layout.SURFACE_INTERACTION_NORMAL + z)
            let sn: f64 = mem.load_f64(si + layout.SURFACE_INTERACTION_SHADING_NORMAL + z)
            passed = pos == 2.0 as f64 && wo == -one && gn == one && sn == one
        }
        bvh.bvh_free(tree)
    }
    bvh.bvh_free(proto)
    return passed
}

// The squared length underflows, but the ray reaches the triangle at t=2.
fn tiny_direction() -> bool {
    let points: usize = mem.stack(9 * 8, 16)
    let indices: usize = mem.stack(12, 8)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let z: f64 = 0.0
    let one: f64 = 1.0
    let d: f64 = ffi.lml_ldexp(one, -550)
    point(points, 0, -one, -one, d + d)
    point(points, 1, one, -one, d + d)
    point(points, 2, z, one, d + d)
    if !build(tree, mesh, points, indices, 1) { return false }
    let ro: rec.Vec3f = vec.vec3_make(z, z, z)
    let seen: bool = check_ray(tree, ro, vec.vec3_make(z, z, d), 2.0 as f64, 0)
    let zero: bool = check_ray(tree, ro, ro, 2.0 as f64, -1)
    bvh.bvh_free(tree)
    return seen && zero
}

// The two misplaced triangles trade places in a global Hoare partition.
// The larger centroid group has 65537 faces belonging to one binary leaf.
// The root span, and the sum of the two positive endpoint coordinates,
// overflow even though each center is representable. Keep all three cells.
fn hlbvh_wide() -> bool {
    let prims = mem.stack(3 * 8 * 8, 32)
    let nodes = mem.stack(5 * (6 * 8 + 8), 16)
    let ordered = mem.stack(3 * 8, 8)
    let limit = ffi.lml_next_double_down(mem.f64_from_bits(0x7ff0000000000000))
    let high = limit * 0.875 as f64
    let middle = limit * 0.625 as f64
    var i: i32 = 0
    mem.fill(prims, 0, 3 * layout.BVH_BUILD_PRIM_SIZE)
    while i < 3 {
        let x = if i == 0 { high } else { if i == 1 { -high } else { middle } }
        let prim = prims + i as usize * layout.BVH_BUILD_PRIM_SIZE
        let lo = prim + layout.BVH_BUILD_PRIM_PMIN_MID
        let hi = prim + layout.BVH_BUILD_PRIM_PMAX_TID
        mem.store_f64(lo, x)
        mem.store_f64(hi, x)
        mem.store_f64(lo + 8, -1.0)
        mem.store_f64(hi + 8, 1.0)
        mem.store_f64(lo + 2 * 8, -1.0)
        mem.store_f64(hi + 2 * 8, 1.0)
        i = i + 1
    }
    if accel_extra.build_hlbvh(prims, 3, nodes, ordered, 0) != 5 { return false }
    return mem.load_u8(nodes + layout.LINEAR_BVH_NODE_AXIS) == 0 &&
    mem.load_u8(nodes + 2 * layout.LINEAR_BVH_NODE_SIZE + layout.LINEAR_BVH_NODE_AXIS) == 0 &&
    mem.load_f64(nodes + 3 * layout.LINEAR_BVH_NODE_SIZE) == middle
}

fn partition(workers: i32, policy: i32) -> bool {
    let count: i32 = 65539
    let points: usize = mem.stack(18 * 8, 16)
    let indices: usize = ffi.lml_alloc(count as i64 * 12)
    if indices == 0 { return false }
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tree: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let z: f64 = 0.0
    let one: f64 = 1.0
    let t: f64 = 4.0
    let x: f64 = 10.0
    point(points, 0, -one, -one, t)
    point(points, 1, one, -one, t)
    point(points, 2, z, one, t)
    point(points, 3, x - one, -one, t)
    point(points, 4, x + one, -one, t)
    point(points, 5, x, one, t)
    var i: i32 = 0
    while i < count {
        let v: i32 = if i == 1 || i + 1 == count { 0 } else { 3 }
        let base: usize = indices + i as usize * 12
        mem.store_i32(base, v)
        mem.store_i32(base + 4, v + 1)
        mem.store_i32(base + 8, v + 2)
        i = i + 1
    }
    ffi.lml_parallel_init(workers)
    init_mesh(mesh, points, indices, 6, count)
    let built = bvh.bvh_build_config(tree, mesh, 1, 0, 0, 0, 0, 0, 0, 0, policy, 0) != 0
    ffi.lml_parallel_cleanup()
    var passed: bool = false
    if built {
        // Hoare ordering ends in faces 1 and 0, stable Morton in 65538 and 65537.
        let left: i32 = if policy == -3 { count - 1 } else { 1 }
        let right: i32 = if policy == -3 { count - 2 } else { 0 }
        let rd: rec.Vec3f = vec.vec3_make(z, z, one)
        let a: bool = check_ray(tree, vec.vec3_make(z, z, z), rd, t, left)
        let b: bool = check_ray(tree, vec.vec3_make(x, z, z), rd, t, right)
        let c: bool = check_ray(tree, vec.vec3_make(x + one, z, z), vec.vec3_make(-0.25 as f64, z, one), t, right)
        passed = a && b && c
        bvh.bvh_free(tree)
    }
    ffi.lml_free(indices)
    return passed
}

// The first two triangles share the diagonal hit by the primary ray.
// Off-axis faces force a median partition or an 18-event edge sort.
// Finalize both scene paths without starting either integrator.
fn edge_scene(source: usize, face: i32) -> bool {
    return fixture_scene(source, face, -1)
}

fn fixture_scene(source: usize, face: i32, owner: i32) -> bool {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let path: usize = mem.literal("build/test_edge_ties.pbrt")
    if scene_files.write_text(path, source) == 0 { return false }
    scene.scene_init(sc)
    var good: bool = parser.parse_scene_file(path, sc) != 0
    var wave: i32 = 0
    while good && wave < 2 {
        mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, wave)
        let z: f64 = 0.0
        let ray: rec.Vec3f = vec.vec3_make(z, z, 1.0 as f64)
        good = scene.scene_finalize(sc) != 0
        if good {
            let tree = sc + layout.PBRT_SCENE_BVH
            if owner < 0 {
                good = check_ray(tree, rec.zero_vec3f(), ray, 4.0 as f64, face)
            } else {
                good = bvh.bvh_intersect(tree, rec.zero_vec3f(), ray, 100.0, si) != 0 &&
                mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL) == owner &&
                mem.load_f64(si + layout.SURFACE_INTERACTION_T) == 2.0
            }
        }
        wave = wave + 1
    }
    scene.scene_free(sc)
    return good
}

pub fn test_intersection() {
    rgb2spec_init.colorspace_init_builtins()
    // Equal hits inside a leaf follow declaration order. Disk alone excludes tMax.
    let triangle_first = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nMakeNamedMaterial \"red\" \"string type\" \"diffuse\" \"rgb reflectance\" [1 0 0]\nMakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [0 1 0]\nAttributeBegin\nNamedMaterial \"red\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 2 1 -1 2 0 1 2]\nAttributeEnd\nAttributeBegin\nNamedMaterial \"green\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/triangle_first"), fixture_scene(triangle_first, 0, 2) as i32)
    let curve_first = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nMakeNamedMaterial \"red\" \"string type\" \"diffuse\" \"rgb reflectance\" [1 0 0]\nMakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [0 1 0]\nAttributeBegin\nNamedMaterial \"green\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\nAttributeEnd\nAttributeBegin\nNamedMaterial \"red\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 2 1 -1 2 0 1 2]\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/curve_first"), fixture_scene(curve_first, 0, 1) as i32)
    let instance_order = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nMakeNamedMaterial \"red\" \"string type\" \"diffuse\" \"rgb reflectance\" [1 0 0]\nMakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [0 1 0]\nObjectBegin \"pair\"\nAttributeBegin\nNamedMaterial \"green\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 2 0 -0.5 2 0 0.5 2 0 1.5 2]\nAttributeEnd\nAttributeBegin\nNamedMaterial \"red\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 2 1 -1 2 0 1 2]\nAttributeEnd\nObjectEnd\nObjectInstance \"pair\"\n")
    ffi.lml_test_record(mem.literal("intersection/instance_order"), fixture_scene(instance_order, 0, 1) as i32)
    let disk_first = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nMakeNamedMaterial \"red\" \"string type\" \"diffuse\" \"rgb reflectance\" [1 0 0]\nMakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [0 1 0]\nAttributeBegin\nNamedMaterial \"green\"\nTranslate 0 0 2\nShape \"disk\" \"float radius\" 1\nAttributeEnd\nAttributeBegin\nNamedMaterial \"red\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 2 1 -1 2 0 1 2]\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/disk_first"), fixture_scene(disk_first, 0, 1) as i32)
    let disk_last = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nMakeNamedMaterial \"red\" \"string type\" \"diffuse\" \"rgb reflectance\" [1 0 0]\nMakeNamedMaterial \"green\" \"string type\" \"diffuse\" \"rgb reflectance\" [0 1 0]\nAttributeBegin\nNamedMaterial \"red\"\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-1 -1 2 1 -1 2 0 1 2]\nAttributeEnd\nAttributeBegin\nNamedMaterial \"green\"\nTranslate 0 0 2\nShape \"disk\" \"float radius\" 1\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/disk_last"), fixture_scene(disk_last, 0, 1) as i32)
    // Test all builders against the same world-space queries.
    let bvh_scaled: bool = scaled_instance(537, 4) && scaled_instance(538, 4) && scaled_instance(560, 4) && scaled_instance(-560, 4)
    ffi.lml_test_record(mem.literal("intersection/bvh_scaled_instance"), bvh_scaled as i32)
    let hlbvh_scaled: bool = scaled_instance(537, -3) && scaled_instance(538, -3) && scaled_instance(560, -3) && scaled_instance(-560, -3)
    ffi.lml_test_record(mem.literal("intersection/hlbvh_scaled_instance"), hlbvh_scaled as i32)
    let kd_scaled: bool = scaled_instance(537, -4) && scaled_instance(538, -4) && scaled_instance(560, -4) && scaled_instance(-560, -4)
    ffi.lml_test_record(mem.literal("intersection/kd_scaled_instance"), kd_scaled as i32)
    // Object placement and alpha cutouts must also work without the SAH builder.
    let bvh_instance: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\"\nWorldBegin\nObjectBegin \"target\"\nShape \"trianglemesh\" \"point3 P\" [-1 -1 1 1 -1 1 0 1 1] \"integer indices\" [0 1 2] \"integer faceIndices\" [73]\nObjectEnd\nAttributeBegin\nScale 1 1 4\nObjectInstance \"target\"\nAttributeEnd\n")
    let implicit = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-6 -3 4 0 3 4 6 -3 4]\n")
    ffi.lml_test_record(mem.literal("intersection/implicit_triangle"), edge_scene(implicit, 0) as i32)
    ffi.lml_test_record(mem.literal("intersection/bvh_instance"), edge_scene(bvh_instance, 73) as i32)
    let bvh_alpha: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\"\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 2 1 -1 2 0 1 2] \"integer indices\" [0 1 2] \"float alpha\" 0\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4] \"integer indices\" [0 1 2]\n")
    ffi.lml_test_record(mem.literal("intersection/bvh_alpha"), edge_scene(bvh_alpha, 0) as i32)
    let hlbvh_instance: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\"\nWorldBegin\nObjectBegin \"target\"\nShape \"trianglemesh\" \"point3 P\" [-1 -1 1 1 -1 1 0 1 1] \"integer indices\" [0 1 2] \"integer faceIndices\" [73]\nObjectEnd\nAttributeBegin\nScale 1 1 4\nObjectInstance \"target\"\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_instance"), edge_scene(hlbvh_instance, 73) as i32)
    let hlbvh_alpha: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\"\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 2 1 -1 2 0 1 2] \"integer indices\" [0 1 2] \"float alpha\" 0\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4] \"integer indices\" [0 1 2]\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_alpha"), edge_scene(hlbvh_alpha, 0) as i32)
    let kdtree_instance: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"kdtree\"\nWorldBegin\nObjectBegin \"target\"\nShape \"trianglemesh\" \"point3 P\" [-1 -1 1 1 -1 1 0 1 1] \"integer indices\" [0 1 2] \"integer faceIndices\" [73]\nObjectEnd\nAttributeBegin\nScale 1 1 4\nObjectInstance \"target\"\nAttributeEnd\n")
    ffi.lml_test_record(mem.literal("intersection/kdtree_instance"), edge_scene(kdtree_instance, 73) as i32)
    let kdtree_alpha: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"kdtree\"\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 2 1 -1 2 0 1 2] \"integer indices\" [0 1 2] \"float alpha\" 0\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4] \"integer indices\" [0 1 2]\n")
    ffi.lml_test_record(mem.literal("intersection/kdtree_alpha"), edge_scene(kdtree_alpha, 0) as i32)
    let default_face: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"middle\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11]\n")
    ffi.lml_test_record(mem.literal("intersection/default_face"), edge_scene(default_face, 0) as i32)
    let incomplete_faces: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"middle\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11] \"integer faceIndices\" [17]\n")
    ffi.lml_test_record(mem.literal("intersection/incomplete_faces"), edge_scene(incomplete_faces, 0) as i32)
    let equal_scene: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"equal\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11] \"integer faceIndices\" [17 18 19 20]\n")
    ffi.lml_test_record(mem.literal("intersection/edge_equal"), edge_scene(equal_scene, 17) as i32)
    let middle_scene: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"middle\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11] \"integer faceIndices\" [17 18 19 20]\n")
    ffi.lml_test_record(mem.literal("intersection/edge_middle"), edge_scene(middle_scene, 18) as i32)
    let kd_scene: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"kdtree\" \"integer maxprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4 5 -1 4 7 -1 4 6 1 4 6 -1 4 8 -1 4 7 1 4 7 -1 4 9 -1 4 8 1 4 8 -1 4 10 -1 4 9 1 4 9 -1 4 11 -1 4 10 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26] \"integer faceIndices\" [17 18 19 20 21 22 23 24 25]\n")
    ffi.lml_test_record(mem.literal("intersection/edge_kd"), edge_scene(kd_scene, 17) as i32)
    let kd_leaf_scene: usize = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"kdtree\" \"integer maxprims\" 9\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 1 1 4 -1 -1 4 1 1 4 -1 1 4 3 -1 4 5 -1 4 4 1 4 4 -1 4 6 -1 4 5 1 4 5 -1 4 7 -1 4 6 1 4 6 -1 4 8 -1 4 7 1 4 7 -1 4 9 -1 4 8 1 4 8 -1 4 10 -1 4 9 1 4 9 -1 4 11 -1 4 10 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26] \"integer faceIndices\" [17 18 19 20 21 22 23 24 25]\n")
    ffi.lml_test_record(mem.literal("intersection/edge_kd_leaf"), edge_scene(kd_leaf_scene, 18) as i32)
    ffi.lml_test_record(mem.literal("intersection/tiny_direction"), tiny_direction() as i32)
    ffi.lml_test_record(mem.literal("intersection/hlbvh_wide"), hlbvh_wide() as i32)
    // Two same-cell faces must remain together. Distinct treelets use upper SAH
    // (x here), even when the high Morton bit orders them by y and the cap is 255.
    let instance_parameter = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nObjectBegin \"item\"\nShape \"trianglemesh\" \"point3 P\" [-2 -2 8388612 2 -2 8388612 0 2 8388612] \"integer faceIndices\" [17]\nObjectEnd\nTranslate 0 0 -8388608\nObjectInstance \"item\"\n")
    ffi.lml_test_record(mem.literal("intersection/instance_parameter"), edge_scene(instance_parameter, 17) as i32)
    let animated_edge = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nObjectBegin \"item\"\nShape \"trianglemesh\" \"point3 P\" [-2 -2 8388612 2 -2 8388612 0 2 8388612] \"integer faceIndices\" [17]\nObjectEnd\nTranslate 0 0 -8388608\nActiveTransform StartTime Translate -1 0 0 ActiveTransform EndTime Translate 1 0 0 ActiveTransform All\nObjectInstance \"item\"\n")
    ffi.lml_test_record(mem.literal("intersection/animated_edge"), edge_scene(animated_edge, 17) as i32)
    let instance_behind = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-2 -2 4 2 -2 4 0 2 4] \"integer faceIndices\" [31]\nObjectBegin \"item\"\nShape \"trianglemesh\" \"point3 P\" [-2 -2 8388613 2 -2 8388613 0 2 8388613] \"integer faceIndices\" [17]\nObjectEnd\nTranslate 0 0 -8388608\nObjectInstance \"item\"\n")
    ffi.lml_test_record(mem.literal("intersection/instance_behind"), edge_scene(instance_behind, 31) as i32)
    let curve_parameter = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nObjectBegin \"strand\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 1048580 0 -0.5 1048580 0 0.5 1048580 0 1.5 1048580]\nObjectEnd\nTranslate 0 0 -1048576\nObjectInstance \"strand\"\n")
    ffi.lml_test_record(mem.literal("intersection/curve_parameter"), edge_scene(curve_parameter, 0) as i32)
    let curve_close = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nObjectBegin \"strand\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 4503599627370500 0 -0.5 4503599627370500 0 0.5 4503599627370500 0 1.5 4503599627370500]\nObjectEnd\nTranslate 0 0 -4503599627370496\nObjectInstance \"strand\"\n")
    ffi.lml_test_record(mem.literal("intersection/curve_close"), edge_scene(curve_close, 0) as i32)
    let curve_motion_close = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nObjectBegin \"strand\"\nShape \"curve\" \"string type\" \"flat\" \"integer splitdepth\" 0 \"float width\" 0.5 \"point3 P\" [0 -1.5 9007199254740996 0 -0.5 9007199254740996 0 0.5 9007199254740996 0 1.5 9007199254740996]\nObjectEnd\nTranslate 0 0 -9007199254740992\nActiveTransform EndTime Translate 1 0 0 ActiveTransform All\nObjectInstance \"strand\"\n")
    ffi.lml_test_record(mem.literal("intersection/curve_motion_close"), edge_scene(curve_motion_close, 0) as i32)
    let sah_world_order = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"sah\" \"integer maxnodeprims\" 255\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \"integer indices\" [0 1 2 3 4 5 6 7 8] \"integer faceIndices\" [31 41 51]\n")
    ffi.lml_test_record(mem.literal("intersection/sah_world_order"), edge_scene(sah_world_order, 51) as i32)
    let sah_prototype_order = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"sah\" \"integer maxnodeprims\" 255\nWorldBegin\nObjectBegin \"item\"\nShape \"trianglemesh\" \"point3 P\" [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \"integer indices\" [0 1 2 3 4 5 6 7 8] \"integer faceIndices\" [31 41 51]\nObjectEnd\nObjectInstance \"item\"\n")
    ffi.lml_test_record(mem.literal("intersection/sah_prototype_order"), edge_scene(sah_prototype_order, 31) as i32)
    let sah_animated_order = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"sah\" \"integer maxnodeprims\" 255\nWorldBegin\nActiveTransform EndTime Translate 1 0 0 ActiveTransform All\nShape \"trianglemesh\" \"point3 P\" [-4.25 -4 4 3.75 -4 4 -0.25 4 4 -4 -4 4 4 -4 4 0 4 4 -3.75 -4 4 4.25 -4 4 0.25 4 4] \"integer indices\" [0 1 2 3 4 5 6 7 8] \"integer faceIndices\" [31 41 51]\n")
    ffi.lml_test_record(mem.literal("intersection/sah_animated_order"), edge_scene(sah_animated_order, 31) as i32)
    let hlbvh_cell = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4 -0.75 -1 4 1.25 -1 4 0.25 1 4 2047 -1 4 2049 -1 4 2048 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8] \"integer faceIndices\" [31 41 51]\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_cell"), edge_scene(hlbvh_cell, 41) as i32)
    let hlbvh_mesh_order = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4] \"integer indices\" [0 1 2] \"integer faceIndices\" [31]\nShape \"trianglemesh\" \"point3 P\" [-0.75 -1 4 1.25 -1 4 0.25 1 4] \"integer indices\" [0 1 2] \"integer faceIndices\" [41]\nShape \"trianglemesh\" \"point3 P\" [2047 -1 4 2049 -1 4 2048 1 4] \"integer indices\" [0 1 2] \"integer faceIndices\" [51]\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_mesh_order"), edge_scene(hlbvh_mesh_order, 41) as i32)
    let sah_cell = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"sah\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-1 -1 4 1 -1 4 0 1 4 -0.75 -1 4 1.25 -1 4 0.25 1 4 2047 -1 4 2049 -1 4 2048 1 4] \"integer indices\" [0 1 2 3 4 5 6 7 8] \"integer faceIndices\" [31 41 51]\n")
    ffi.lml_test_record(mem.literal("intersection/sah_cell"), edge_scene(sah_cell, 31) as i32)
    let hlbvh_upper_sah = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\" \"integer maxnodeprims\" 1\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-2 -1 4 1 -1 4 -0.5 1.5 4 -1 -1.5 4 2 -1.5 4 0.5 1 4] \"integer indices\" [0 1 2 3 4 5] \"integer faceIndices\" [31 41]\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_upper_sah"), edge_scene(hlbvh_upper_sah, 31) as i32)
    let hlbvh_treelet_cap = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nAccelerator \"bvh\" \"string splitmethod\" \"hlbvh\" \"integer maxnodeprims\" 255\nWorldBegin\nShape \"trianglemesh\" \"point3 P\" [-2 -1 4 1 -1 4 -0.5 1.5 4] \"integer indices\" [0 1 2] \"integer faceIndices\" [31]\nShape \"trianglemesh\" \"point3 P\" [-1 -1.5 4 2 -1.5 4 0.5 1 4] \"integer indices\" [0 1 2] \"integer faceIndices\" [41]\n")
    ffi.lml_test_record(mem.literal("intersection/hlbvh_treelet_cap"), edge_scene(hlbvh_treelet_cap, 31) as i32)
    ffi.lml_test_record(mem.literal("intersection/hlbvh_serial"), partition(1, -3) as i32)
    ffi.lml_test_record(mem.literal("intersection/hlbvh_parallel"), partition(4, -3) as i32)
    ffi.lml_test_record(mem.literal("intersection/partition_serial"), partition(1, 4) as i32)
    ffi.lml_test_record(mem.literal("intersection/partition_parallel"), partition(4, 4) as i32)
    ffi.lml_test_record(mem.literal("intersection/oblique_small"), projected(-280) as i32)
    ffi.lml_test_record(mem.literal("intersection/oblique_large"), projected(280) as i32)
    ffi.lml_test_record(mem.literal("intersection/wide_order"), (many(16, false) && many(128, false)) as i32)
    ffi.lml_test_record(mem.literal("intersection/shared_leaf"), (many(5, true) && many(17, true)) as i32)
    ffi.lml_test_record(mem.literal("intersection/subnormal_slabs"), check_slabs(false) as i32)
    ffi.lml_test_record(mem.literal("intersection/kd_subnormal_slabs"), check_slabs(true) as i32)
    ffi.lml_test_record(mem.literal("intersection/kd_coplanar_siblings"), kd_siblings() as i32)
    ffi.lml_test_record(mem.literal("intersection/tie_flat"), check_tie(false) as i32)
    ffi.lml_test_record(mem.literal("intersection/tie_slope"), check_tie(true) as i32)
}
