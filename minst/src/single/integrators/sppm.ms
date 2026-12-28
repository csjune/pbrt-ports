use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use integrators.footprint
use formats.image
use integrators.bdpt
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bvh
use render.bxdf
use render.film_aux
use render.film_camera
use render.light_setup
use render.lights
use render.materials
use render.ray_interaction
use scene.scene
use std.native as mem

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn spec4_max(s: rec.F32x4) -> f32 {
    let s0: f32 = s.x
    let s1: f32 = s.y
    let s2: f32 = s.z
    let s3: f32 = s.w
    let m01: f32 = if s0 > s1 { s0 } else { s1 }
    let m23: f32 = if s2 > s3 { s2 } else { s3 }
    let m: f32 = if m01 > m23 { m01 } else { m23 }
    return m
}

fn sppm_dot4(a: rec.F32x4, b: rec.F32x4) -> f32 {
    let p: rec.F32x4 = vec.fmul_f32x4(a, b)
    let s01: f32 = p.x + p.y
    return s01 + (p.z + p.w)
}

fn sppm_spec_to_rgb_mat(L: rec.F32x4, row_r: rec.F32x4, row_g: rec.F32x4, row_b: rec.F32x4) -> rec.Vec3f {
    let r: f32 = sppm_dot4(L, row_r)
    let g: f32 = sppm_dot4(L, row_g)
    let b: f32 = sppm_dot4(L, row_b)
    let v0: rec.Vec3f = rec.Vec3f { x: r, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, g)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, b)
    return v2
}

fn sppm_deposit(accs: usize, pixel: i32, delta: rec.Vec3f) {
    let acc: usize = accs + pixel as u32 as i64 as usize * layout.SPPM_PHOTON_ACC_SIZE
    let count: usize = acc + layout.SPPM_PHOTON_ACC_COUNT
    let prev: rec.Vec3f = codec.read_vec3f(acc)
    let sum: rec.Vec3f = linalg_shims.vec3_add(prev, delta)
    codec.write_vec3f(acc, sum)
    let m: i32 = mem.load_i32(count)
    mem.store_i32(count, m + 1)
}

// NaN/Inf-safe clamped fptosi into [lo, hi] (D3-H17)
fn sppm_safe_clamp_i32(v: f32, lo: i32, hi: i32) -> i32 {
    if !((v - v) == 0.0 as f32) {
        return lo
    }
    if v <= lo as f32 {
        return lo
    }
    if v >= hi as f32 {
        return hi
    }
    let iv: i32 = v as i32
    let iv1: i32 = if iv < lo { lo } else { iv }
    return if iv1 > hi { hi } else { iv1 }
}

fn sppm_add_ld(dst_rgb: usize, L: rec.F32x4, row_r: rec.F32x4, row_g: rec.F32x4, row_b: rec.F32x4) {
    let blk: i32 = spectrum.spec_is_black(L)
    if blk != 0 {
        return
    }
    let rgb0: rec.Vec3f = sppm_spec_to_rgb_mat(L, row_r, row_g, row_b)
    let r: f32 = rgb0.x
    let g: f32 = rgb0.y
    let b: f32 = rgb0.z
    let sr: f32 = r - r
    let sg: f32 = g - g
    let sb: f32 = b - b
    let o0: bool = sr == 0.0 as f32
    let o1: bool = sg == 0.0 as f32
    let o2: bool = sb == 0.0 as f32
    if !((o0 && o1) && o2) {
        return
    }
    let cur: rec.Vec3f = codec.read_vec3f(dst_rgb)
    let nr: rec.Vec3f = linalg_shims.vec3_add(cur, rgb0)
    codec.write_vec3f(dst_rgb, nr)
}

// NaN/Inf-safe 1D grid coordinate mapping with exact in-range flag (D3-H17)
fn sppm_safe_grid_coord(rel: f32, diag: f32, res: i32, out_ok: usize) -> i32 {
    let res_ok: bool = res > 0
    if res_ok && (diag > 0.0 as f32) {
        let resf: f32 = res as f32
        let fl: f32 = ffi.trunc_f32((rel / diag) * resf)
        if (fl - fl) == 0.0 as f32 {
            let rm1: i32 = res - 1
            if fl < 0.0 as f32 {
                mem.store_i32(out_ok, 0)
                return 0
            }
            if fl >= resf {
                mem.store_i32(out_ok, 0)
                return rm1
            }
            let iv: i32 = fl as i32
            let iv1: i32 = if iv < 0 { 0 } else { iv }
            let iv2: i32 = if iv1 > rm1 { rm1 } else { iv1 }
            mem.store_i32(out_ok, 1)
            return iv2
        }
    }
    mem.store_i32(out_ok, 0)
    return 0
}

fn sppm_to_grid(p: rec.Vec3f, bounds: rec.Bounds3f, grid_res: usize, out_ix: usize, out_iy: usize, out_iz: usize) -> i32 {
    let okx_a: usize = mem.stack(4, 4)
    let oky_a: usize = mem.stack(4, 4)
    let okz_a: usize = mem.stack(4, 4)
    let mn: rec.Vec3f = bounds.lo
    let diag: rec.Vec3f = linalg_shims.vec3_sub(bounds.hi, mn)
    let rel: rec.Vec3f = linalg_shims.vec3_sub(p, mn)
    let gr0: i32 = mem.load_i32(grid_res)
    let gr1: i32 = mem.load_i32(grid_res + 4)
    let gr2: i32 = mem.load_i32(grid_res + 8)
    let ix: i32 = sppm_safe_grid_coord(rel.x, diag.x, gr0, okx_a)
    let iy: i32 = sppm_safe_grid_coord(rel.y, diag.y, gr1, oky_a)
    let iz: i32 = sppm_safe_grid_coord(rel.z, diag.z, gr2, okz_a)
    let okx: i32 = mem.load_i32(okx_a)
    let oky: i32 = mem.load_i32(oky_a)
    let okz: i32 = mem.load_i32(okz_a)
    mem.store_i32(out_ix, ix)
    mem.store_i32(out_iy, iy)
    mem.store_i32(out_iz, iz)
    return (okx & oky) & okz
}

fn sppm_grid_hash(ix: i32, iy: i32, iz: i32, hash_size: i32) -> i32 {
    let coords: usize = mem.stack(12, 8)
    mem.store_i32(coords, ix)
    mem.store_i32(coords + 4, iy)
    mem.store_i32(coords + 8, iz)
    let h: i64 = ffi.lml_murmur_hash64a(coords, 12, 0)
    let id: i32 = (h as u64 % hash_size as u32 as i64 as u64) as i64 as i32
    return id
}

// Same result as NextPrime(nPixels), including 1 -> 1 and 2 -> 3.
fn sppm_hash_table_size(pixels: i32) -> i32 {
    let odd: i32 = pixels | 1
    var n: i32 = odd
    loop {
        let n64: i64 = n as u32 as i64
        var d: i64 = 3
        var exit_loop: i32 = 0
        loop {
            if (d * d) as u64 > n64 as u64 {
                exit_loop = 0
                break
            }
            let divisible: bool = (n64 as u64 % d as u64) as i64 == 0
            let d2: i64 = d + 2
            if divisible {
                exit_loop = 1
                break
            }
            d = d2
        }
        if exit_loop == 0 {
            break
        }
        let next: i32 = n + 2
        n = next
    }
    return n
}

// ComputeRadicalInversePermutations(seed) is shared by all photon blocks.
fn sppm_halton_sample(dim: i32, idx: i64, seed: i32) -> f32 {
    let u: f32 = sampling.halton_scrambled_radical_inverse_preinitialized((dim as u32 % 1000 as u32) as i32, idx, seed)
    return u
}

fn sppm_sample_ld(sc: usize, si: usize, mats: usize, mat_id: i32, lams: rec.F32x4, samp: usize, uvd: rec.TextureDiffs) -> rec.F32x4 {
    let p_l_a: usize = mem.stack(4, 4)
    let stmax_a: usize = mem.stack(4, 4)
    let meshes_p: usize = sc + layout.PBRT_SCENE_MESHES
    let texs_p: usize = sc + layout.PBRT_SCENE_TEXTURES
    let nm_p: usize = sc + layout.PBRT_SCENE_N_MATERIALS
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let nol0: bool = n_lights <= 0
    if nol0 || (lights_2 == 0) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let si_p: rec.Vec3f = codec.read_vec3f(si)
    let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let ls_n: rec.Vec3f = lights.light_context_normal(lsamp, si_n, si_ns)
    let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
    let n_mats: i32 = mem.load_i32(nm_p)
    let mok0: bool = mat_id >= 0
    let mok1: bool = mat_id < n_mats
    let mok2: bool = mats != 0
    if !((mok0 && mok1) && mok2) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let u_ls: f32 = film_camera.sampler_get_1d(samp)
    let u_l2: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let pick: rec.I32F32Result = lights.light_sampler_sample_remapped(lsamp, si_p, ls_n, u_ls, p_l_a)
    let lid: i32 = pick.a
    let p_l: f32 = mem.load_f32(p_l_a)
    let ok0: bool = lid >= 0
    let ok0b: bool = lid < n_lights
    let ok1: bool = p_l > 0.0 as f32
    if !((ok0 && ok0b) && ok1) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let meshes: usize = mem.load_usize(meshes_p)
    let ls: rec.LightLiSample = lights.path_sample_li(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, si_p, si_ns, u_l2, pick.b, lams)
    let ls_L: rec.F32x4 = ls.radiance
    let ls_wi: rec.Vec3f = ls.wi
    let ls_pdf: f32 = ls.pdf
    let ls_pl: rec.Vec3f = ls.point
    let ls_delta: i32 = ls.is_delta
    let v_ok: bool = ls.valid != 0
    let p_ok: bool = ls_pdf > 0.0 as f32
    let lblk: i32 = spectrum.spec_is_black(ls_L)
    let nlblk: bool = lblk == 0
    if !((v_ok && p_ok) && nlblk) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let textures: usize = mem.load_usize(texs_p)
    let f: rec.F32x4 = bxdf.bsdf_f_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, ls_wi, lams, 0)
    let cos_n: f32 = linalg_shims.abs_dot_normal(ls_wi, si_ns)
    let vcos: rec.F32x4 = splat4(cos_n)
    let fcos: rec.F32x4 = vec.fmul_f32x4(f, vcos)
    let fblk: i32 = spectrum.spec_is_black(fcos)
    if fblk != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let sray: rec.Ray = ray_interaction.spawn_ray_to(si, ls_pl, stmax_a)
    let stmax: f32 = mem.load_f32(stmax_a)
    let occ: i32 = bvh.bvh_intersect_p(bvh_2, sray.origin, sray.direction, stmax)
    if occ != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let p_light: f32 = p_l * ls_pdf
    var w: f32 = 0.0
    if ls_delta != 0 {
        w = 1.0 as f32
    } else {
        let bpdf: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, ls_wi, lams, 0)
        let w_m: f32 = sampling.power_heuristic(1, p_light, 1, bpdf)
        w = w_m
    }
    let vsc: rec.F32x4 = splat4(w / p_light)
    return vec.fmul_f32x4(vec.fmul_f32x4(fcos, ls_L), vsc)
}

fn sampler_for_worker(ctx: usize, tid: i32) -> usize {
    let slots = mem.load_usize(ctx + layout.SPPM_CTX_SAMPLERS)
    let nt = mem.load_i32(ctx + layout.SPPM_CTX_N_ARENAS)
    if slots == 0 || tid < 0 || tid >= nt {
        return 0
    }
    return slots + tid as usize * layout.PBRT_SAMPLER_SIZE
}

fn replay_sampler(ctx: usize, index: i64) -> usize {
    let slots = mem.load_usize(ctx + layout.SPPM_CTX_REPLAY)
    if slots == 0 {
        return 0
    }
    return slots + index as usize * layout.PBRT_SAMPLER_SIZE
}

fn sppm_camera_worker(tx0: i32, ty0: i32, tx1: i32, ty1: i32, tid: i32, vctx: usize) {
    let saved = sampler_for_worker(vctx, tid)
    let scratch = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let samp = if saved != 0 { saved } else { scratch }
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let w_cam_a: usize = mem.stack(4, 4)
    let sc: usize = mem.load_usize(vctx + layout.SPPM_CTX_SC)
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let bx0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_X0)
    let by0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_Y0)
    let cw: i32 = mem.load_i32(vctx + layout.SPPM_CTX_CW)
    let iter: i32 = mem.load_i32(vctx + layout.SPPM_CTX_ITER)
    let time: f32 = sampling.radical_inverse_indexed(2, iter as u32 as i64)
    let max_depth: i32 = mem.load_i32(vctx + layout.SPPM_CTX_MAX_DEPTH)
    let pass_swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(vctx + layout.SPPM_CTX_PASS_SWL)
    let row_r: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT)
    let row_g: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT + 16)
    let row_b: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT + 32)
    let lams: rec.F32x4 = pass_swl.lambda
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let flt: usize = (sc + layout.PBRT_SCENE_FILM) + layout.PBRT_FILM_PIXEL_FILTER
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let ray_diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 8)
    let projected = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 8)
    let projection = vctx + layout.SPPM_CTX_PROJECTION
    let stored_diffs = mem.load_usize(vctx + layout.SPPM_CTX_VP_DIFFS)
    // v4 scales SPPM camera rays by 1/sqrt(iterations) without clamping.
    // Its camera fallback still uses the clamped sample footprint.
    let scale = if scene.scene_jitter_disabled(sc, 1) { 1.0 as f32 } else { (1.0 as f64 / ffi.sqrt_f64(spp as f64)) as f32 }
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    let res_x: i32 = mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_WIDTH)
    let res_y: i32 = mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_HEIGHT)
    film_camera.sampler_set_resolution(samp, res_x, res_y)
    let cw64: i64 = cw as i64
    var py: i32 = ty0
    while !(py >= ty1) {
        let pyf: f32 = py as f32
        let row: i64 = (py - by0) as i64 * cw64
        var px: i32 = tx0
        while !(px >= tx1) {
            film_camera.sampler_start_pixel(samp, px, py, iter, 0)
            let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
            let foff: rec.Vec2f = cs_sample.offset
            let fx: f32 = (px as f32 + foff.x) + 0.5 as f32
            let fy: f32 = (pyf + foff.y) + 0.5 as f32
            let pf0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
            let pf: rec.Vec2f = vec.with_vec2f_1(pf0, fy)
            let ray0: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf, cs_sample.lens, time, w_cam_a)
            let w_cam: f32 = mem.load_f32(w_cam_a)
            let ro0: rec.Vec3f = ray0.origin
            let rd0: rec.Vec3f = ray0.direction
            let beta0: rec.F32x4 = splat4(w_cam)
            let pix: usize = pixels + (row + (px - bx0) as i64) as usize * layout.SPPM_PIXEL_SIZE
            let pix_ld: usize = pix + layout.SPPM_PIXEL_LD
            let rd0_lsq: f32 = linalg_shims.vec3_len_sq(rd0)
            let rd0_z: bool = !(rd0_lsq > 0.0 as f32)
            if !(rd0_z || !(w_cam > 0.0 as f32)) {
                var live = textures != 0
                if live {
                    film_camera.camera_ray_diffs(cam, pf, cs_sample.lens, time, scale, ro0, rd0, ray_diff)
                }
                var depth: i32 = 0
                var beta: rec.F32x4 = beta0
                var eta_sc: f32 = 1.0 as f32
                var spec_b: i32 = 1
                var have_vp: i32 = 0
                var local_prev_pdf: f32 = 0.0 as f32
                var local_prev_p: rec.Vec3f = ro0
                var local_prev_n: rec.Vec3f = rec.zero_vec3f()
                var local_prev_ns: rec.Vec3f = rec.zero_vec3f()
                var ro: rec.Vec3f = ro0
                var rd: rec.Vec3f = rd0
                var exit_bounce: i32 = 0
                loop {
                    let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si)
                    if hit == 0 {
                        exit_bounce = 0
                        break
                    }
                    let si_p: rec.Vec3f = codec.read_vec3f(si)
                    // v4 uses the original ray for this BSDF sample. The transformed
                    // interaction normalizes wo again, changing layered seeds and roulette.
                    let si_wo = linalg_shims.vec3_neg(rd)
                    let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
                    let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
                    var mats: usize = scene_mats
                    let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
                    let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
                    let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
                    // Keep the incoming directions intact until a material is
                    // selected. Null interfaces skip the original ray instead.
                    var uvd = rec.zero_texture_diffs()
                    var can_carry = false
                    if live {
                        codec.write_pbrt_ray_diff(projected, codec.read_pbrt_ray_diff(ray_diff))
                        let result = film_camera.project_ray_diffs(si, projected)
                        can_carry = result.flag
                        uvd = result.value
                    }
                    if !can_carry {
                        uvd = footprint.at_hit(projection, si, ray0.time, 0)
                    }
                    let cm_ok0: bool = mat_id0 >= 0
                    let cm_ok1: bool = mat_id0 < n_mats
                    let cm_ok2: bool = mats != 0
                    var mat_id: i32 = 0
                    var cm_ok: bool = false
                    if (cm_ok0 && cm_ok1) && cm_ok2 {
                        var visit_cam_after_mix: bool = false
                        let mk0: i32 = mem.load_i32(mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                        var mat_id_c: i32 = 0
                        var mk: i32 = 0
                        if mk0 == 9 {
                            let mid_crm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, textures, si, uvd)
                            let crm_ok0: bool = mid_crm >= 0
                            if crm_ok0 && (mid_crm < n_mats) {
                                let mk_crm: i32 = mem.load_i32(mats + mid_crm as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                                mat_id_c = mid_crm
                                mk = mk_crm
                                visit_cam_after_mix = true
                            } else {
                                mat_id = mid_crm
                                cm_ok = false
                            }
                        } else {
                            mat_id_c = mat_id0
                            mk = mk0
                            visit_cam_after_mix = true
                        }
                        if visit_cam_after_mix {
                            if mk == 6 {
                                if live { ray_interaction.skip_ray_diffs(si, ray_diff) }
                                let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
                                let iro: rec.Vec3f = iray.origin
                                ro = iro
                                continue
                            }
                            mat_id = mat_id_c
                            cm_ok = true
                        }
                    } else {
                        mat_id = mat_id0
                        cm_ok = false
                    }
                    let hal0: bool = al_id >= 0
                    let hal1: bool = al_id < n_lights
                    let hal2: bool = lights_2 != 0
                    if (hal0 && hal1) && hal2 {
                        let alt: usize = lights_2 + al_id as i64 as usize * layout.PBRT_LIGHT_SIZE
                        let Le_a: rec.F32x4 = lights.light_area_l(alt, si_n, si_uv, si_wo, lams)
                        let ablk: i32 = spectrum.spec_is_black(Le_a)
                        if ablk == 0 {
                            let d0_a: bool = depth == 0
                            var wa_f: f32 = 0.0
                            if d0_a || (spec_b != 0) {
                                wa_f = 1.0 as f32
                            } else {
                                let pl_a: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, al_id)
                                let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                                let lpdf_a: f32 = lights.path_area_pdf(alt, meshes, si_tri, local_prev_p, local_prev_ns, si_p, si_n, rd)
                                let w_a: f32 = sampling.power_heuristic(1, local_prev_pdf, 1, pl_a * lpdf_a)
                                wa_f = w_a
                            }
                            let vwa: rec.F32x4 = splat4(wa_f)
                            sppm_add_ld(pix_ld, vec.fmul_f32x4(vec.fmul_f32x4(beta, Le_a), vwa), row_r, row_g, row_b)
                        }
                    }
                    let hit_max: bool = depth >= max_depth
                    let got_vp: bool = have_vp != 0
                    let cm_bad: bool = !cm_ok
                    if cm_bad || ((hit_max || got_vp) && saved == 0) {
                        exit_bounce = 1
                        break
                    }
                    let mp_d: usize = mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    var mk_d: i32 = bxdf.surface_kind(mem.load_i32(mp_d))
                    let f17_d: i32 = mem.load_i32(mp_d + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let hb_d: bool = (f17_d & - 16) != 0
                    if hb_d {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uvd)
                    }
                    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                    let ls_n: rec.Vec3f = lights.light_context_normal(lsamp, si_n, si_ns)
                    let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                    let depth_next: i32 = depth + 1
                    var visible_diffuse = false
                    var visible_glossy = false
                    if saved != 0 {
                        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                        diffuse.prepare(forced, mats, mat_id, textures, si, uvd, lams, samp)
                        if hit_max || got_vp {
                            exit_bounce = 1
                            break
                        }
                        let reflectance = codec.read_f32x4(forced + layout.PBRT_MATERIAL_BAKED0)
                        let rho = mem.load_usize(vctx + layout.SPPM_CTX_RHO)
                        codec.write_f32x4(rho + (row + (px - bx0) as i64) as usize * 16, reflectance)
                        visible_diffuse = spectrum.spec_is_black(reflectance) == 0
                        mats = forced
                        mat_id = 0
                        mk_d = 0
                    } else if mk_d == 0 || mk_d == 3 {
                        // A black diffuse patch has no scattering flags and
                        // must not change the progressive photon grid.
                        visible_diffuse = bxdf.bsdf_refl_trans(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, lams) != 0
                    } else if mk_d == 4 || mk_d == 5 {
                        let kind = bxdf.coating_class(mp_d, mk_d, 0, textures, si_p, si_tri, si_ns, si_uv, uvd, lams)
                        visible_diffuse = kind == 2
                        visible_glossy = kind == 1 && depth_next == max_depth
                    } else if depth_next == max_depth {
                        visible_glossy = bxdf.mat_is_pure_delta_at(mats, n_mats, mat_id, 0, textures, si_p, si_tri, si_ns, si_uv, uvd, lams) == 0
                    }
                    // The light and its position are sampled even for a delta
                    // interface. Its zero BSDF contribution is discarded later.
                    let Ld: rec.F32x4 = sppm_sample_ld(sc, si, mats, mat_id, lams, samp, uvd)
                    sppm_add_ld(pix_ld, vec.fmul_f32x4(beta, Ld), row_r, row_g, row_b)
                    var have_vp_next: i32 = 0
                    if visible_diffuse || visible_glossy {
                        mem.store_i32(pix + layout.SPPM_PIXEL_VP_VALID, 1)
                        codec.write_vec3f(pix + layout.SPPM_PIXEL_VP_P, si_p)
                        codec.write_vec3f(pix + layout.SPPM_PIXEL_VP_WO, si_wo)
                        codec.write_vec3f(pix + layout.SPPM_PIXEL_VP_NS, si_ns)
                        codec.write_vec3f(pix + layout.SPPM_PIXEL_VP_DPDU, si_dp)
                        codec.write_vec2f(pix + layout.SPPM_PIXEL_VP_UV, si_uv)
                        mem.store_i32(pix + layout.SPPM_PIXEL_VP_MAT_ID, mat_id)
                        mem.store_i32(pix + layout.SPPM_PIXEL_VP_TRI_IDX, si_tri)
                        codec.write_f32x4(pix + layout.SPPM_PIXEL_VP_BETA, beta)
                        if stored_diffs != 0 {
                            let index = (row + (px - bx0) as i64) as usize
                            codec.write_texture_diffs(stored_diffs + index * layout.TEXTURE_DIFFS_SIZE, uvd)
                        }
                        have_vp_next = 1
                    } else {
                        have_vp_next = have_vp
                    }
                    let uc: f32 = film_camera.sampler_get_1d(samp)
                    let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                    let bs: rec.BSDFSample = bxdf.bsdf_sample_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, u_bs, lams, 0)
                    let bs_f: rec.F32x4 = bs.f
                    let bs_wi: rec.Vec3f = bs.wi
                    let bs_pdf: f32 = bs.pdf
                    let bs_fl: i32 = bs.flags
                    let bs_eta: f32 = bs.eta
                    let fl_ok: bool = bs_fl != 0
                    let bp_ok: bool = bs_pdf > 0.0 as f32
                    let bf_blk: i32 = spectrum.spec_is_black(bs_f)
                    let nbf: bool = bf_blk == 0
                    if !((fl_ok && bp_ok) && nbf) {
                        exit_bounce = 1
                        break
                    }
                    let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                    let cos4_b: rec.F32x4 = splat4(cos_b)
                    let pdf4_b: rec.F32x4 = splat4(bs_pdf)
                    let beta_up: rec.F32x4 = vec.fmul_f32x4(beta, vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b))
                    let spec_b_next: i32 = ((bs_fl & 4) != 0) as i32
                    let is_tr: bool = (bs_fl & 2) != 0
                    let eta_sc_next: f32 = if is_tr { eta_sc * (bs_eta * bs_eta) } else { eta_sc }
                    var local_prev_pdf_next: f32 = 0.0
                    if (bs_fl & 8) != 0 {
                        let pp_c: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, bs_wi, lams, 0)
                        local_prev_pdf_next = pp_c
                    } else {
                        local_prev_pdf_next = bs_pdf
                    }
                    let ves: rec.F32x4 = splat4(eta_sc_next)
                    let mrr: f32 = spec4_max(vec.fmul_f32x4(beta_up, ves))
                    var beta_next: rec.F32x4 = rec.zero_f32x4()
                    if mrr < 1.0 as f32 {
                        let q0: f32 = 1.0 as f32 - mrr
                        let q: f32 = if q0 > 0.05 as f32 { q0 } else { 0.05 as f32 }
                        let urr: f32 = film_camera.sampler_get_1d(samp)
                        if !(urr >= q) {
                            exit_bounce = 1
                            break
                        }
                        let omq: f32 = 1.0 as f32 - q
                        if !(omq > 0.0 as f32) {
                            exit_bounce = 1
                            break
                        }
                        let survival: rec.F32x4 = splat4(omq)
                        let beta_rr: rec.F32x4 = vec.fdiv_f32x4(beta_up, survival)
                        beta_next = beta_rr
                    } else {
                        beta_next = beta_up
                    }
                    live = false
                    if can_carry && spec_b_next != 0 {
                        live = ray_interaction.specular_ray_diffs(si, projected, uvd.uv, bs_wi, bs_fl, bs_eta)
                        if live { codec.write_pbrt_ray_diff(ray_diff, codec.read_pbrt_ray_diff(projected)) }
                    }
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
                    let nro: rec.Vec3f = nray.origin
                    let nrd: rec.Vec3f = nray.direction
                    depth = depth_next
                    beta = beta_next
                    eta_sc = eta_sc_next
                    spec_b = spec_b_next
                    have_vp = have_vp_next
                    local_prev_pdf = local_prev_pdf_next
                    local_prev_p = si_p
                    local_prev_n = ls_n
                    local_prev_ns = si_ns
                    ro = nro
                    rd = nrd
                }
                if exit_bounce == 0 {
                    let hi0: bool = n_inf > 0
                    let hi1: bool = inf_ids != 0
                    let hi2: bool = lights_2 != 0
                    if (hi0 && hi1) && hi2 {
                        var ii: i32 = 0
                        var L_inf: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                        while !(ii >= n_inf) {
                            let ilid: i32 = mem.load_i32(inf_ids + ii as i64 as usize * 4)
                            let il_ok0: bool = ilid >= 0
                            var L_inf1: rec.F32x4 = rec.zero_f32x4()
                            if il_ok0 && (ilid < n_lights) {
                                let ilt: usize = lights_2 + ilid as i64 as usize * layout.PBRT_LIGHT_SIZE
                                let Le_i: rec.F32x4 = lights.light_le_ray(ilt, ro, rd, lams)
                                let iblk: i32 = spectrum.spec_is_black(Le_i)
                                if iblk != 0 {
                                    L_inf1 = L_inf
                                } else {
                                    let d0_i: bool = depth == 0
                                    var wi_f: f32 = 0.0
                                    if d0_i || (spec_b != 0) {
                                        wi_f = 1.0 as f32
                                    } else {
                                        let pl_i: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, ilid)
                                        let lpdf_i: f32 = lights.light_pdf_li(ilt, local_prev_p, local_prev_p, local_prev_n, rd, 1)
                                        let w_i: f32 = sampling.power_heuristic(1, local_prev_pdf, 1, pl_i * lpdf_i)
                                        wi_f = w_i
                                    }
                                    let vwi: rec.F32x4 = splat4(wi_f)
                                    let L_ia: rec.F32x4 = vec.fadd_f32x4(L_inf, vec.fmul_f32x4(vec.fmul_f32x4(beta, Le_i), vwi))
                                    L_inf1 = L_ia
                                }
                            } else {
                                L_inf1 = L_inf
                            }
                            let ii1: i32 = ii + 1
                            ii = ii1
                            L_inf = L_inf1
                        }
                        sppm_add_ld(pix_ld, L_inf, row_r, row_g, row_b)
                    }
                }
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

fn sppm_grid_insert_worker(tx0: i32, ty0: i32, tx1: i32, ty1: i32, tid: i32, vctx: usize) {
    let min_x: usize = mem.stack(4, 4)
    let min_y: usize = mem.stack(4, 4)
    let min_z: usize = mem.stack(4, 4)
    let max_x: usize = mem.stack(4, 4)
    let max_y: usize = mem.stack(4, 4)
    let max_z: usize = mem.stack(4, 4)
    let gr_p: usize = vctx + layout.SPPM_CTX_GRID_RES
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let grid: usize = mem.load_usize(vctx + layout.SPPM_CTX_GRID)
    let arenas: usize = mem.load_usize(vctx + layout.SPPM_CTX_ARENAS)
    let n_ar: i32 = mem.load_i32(vctx + layout.SPPM_CTX_N_ARENAS)
    let bx0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_X0)
    let by0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_Y0)
    let cw: i32 = mem.load_i32(vctx + layout.SPPM_CTX_CW)
    let hash_size: i32 = mem.load_i32(vctx + layout.SPPM_CTX_HASH_SIZE)
    let gbounds: rec.Bounds3f = codec.read_bounds3f(vctx + layout.SPPM_CTX_GRID_BOUNDS)
    let tid_ok: bool = tid >= 0
    let my_arena: usize = arenas + (if tid_ok && (tid < n_ar) { tid } else { 0 }) as i64 as usize * layout.PBRT_ARENA_SIZE
    let cw64: i64 = cw as i64
    var py: i32 = ty0
    while !(py >= ty1) {
        let row: i64 = (py - by0) as i64 * cw64
        var px: i32 = tx0
        while !(px >= tx1) {
            let pidx: i64 = row + (px - bx0) as i64
            let pidx32: i32 = pidx as i32
            let pix: usize = pixels + pidx as usize * layout.SPPM_PIXEL_SIZE
            let vp_v: i32 = mem.load_i32(pix + layout.SPPM_PIXEL_VP_VALID)
            if vp_v != 0 {
                let r: f32 = mem.load_f32(pix + layout.SPPM_PIXEL_RADIUS)
                let vp_p: rec.Vec3f = codec.read_vec3f(pix + layout.SPPM_PIXEL_VP_P)
                let rv: rec.Vec3f = linalg_shims.vec3_make(r, r, r)
                let pmin_w: rec.Vec3f = linalg_shims.vec3_sub(vp_p, rv)
                let pmax_w: rec.Vec3f = linalg_shims.vec3_add(vp_p, rv)
                sppm_to_grid(pmin_w, gbounds, gr_p, min_x, min_y, min_z)
                sppm_to_grid(pmax_w, gbounds, gr_p, max_x, max_y, max_z)
                let xlo: i32 = mem.load_i32(min_x)
                let ylo: i32 = mem.load_i32(min_y)
                let zlo: i32 = mem.load_i32(min_z)
                let xhi: i32 = mem.load_i32(max_x)
                let yhi: i32 = mem.load_i32(max_y)
                let zhi: i32 = mem.load_i32(max_z)
                var gz: i32 = zlo
                while !(gz > zhi) {
                    var gy: i32 = ylo
                    while !(gy > yhi) {
                        var gx: i32 = xlo
                        while !(gx > xhi) {
                            let h: i32 = sppm_grid_hash(gx, gy, gz, hash_size)
                            let head_p: usize = grid + h as u32 as i64 as usize * 8
                            let node: usize = ffi.lml_arena_alloc(my_arena, layout.SPPM_GRID_NODE_SIZE as i64, 8)
                            if node != 0 {
                                let n0: usize = node + layout.SPPM_GRID_NODE_NEXT
                                mem.store_i32(node + layout.SPPM_GRID_NODE_PIDX, pidx32)
                                let old0: usize = mem.atomic_load_i64(head_p) as usize
                                var old: usize = old0
                                loop {
                                    mem.store_usize(n0, old)
                                    let cr: rec.AddrFlagResult = vec.exchange_addr(head_p, old, node)
                                    if cr.flag {
                                        break
                                    }
                                    old = cr.value
                                }
                            }
                            let gx1: i32 = gx + 1
                            gx = gx1
                        }
                        let gy1: i32 = gy + 1
                        gy = gy1
                    }
                    let gz1: i32 = gz + 1
                    gz = gz1
                }
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

fn sppm_trace_block(start: i64, end: i64, log: usize, vctx: usize, sampler: usize) {
    let p_l_a: usize = mem.stack(4, 4)
    let les: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let gx_a: usize = mem.stack(4, 4)
    let gy_a: usize = mem.stack(4, 4)
    let gz_a: usize = mem.stack(4, 4)
    let gr_p: usize = vctx + layout.SPPM_CTX_GRID_RES
    let sc: usize = mem.load_usize(vctx + layout.SPPM_CTX_SC)
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let shoot_ls: usize = mem.load_usize(vctx + layout.SPPM_CTX_SHOOT_LS)
    let grid: usize = mem.load_usize(vctx + layout.SPPM_CTX_GRID)
    let iter: i32 = mem.load_i32(vctx + layout.SPPM_CTX_ITER)
    let projection = vctx + layout.SPPM_CTX_PROJECTION
    let stored_diffs = mem.load_usize(vctx + layout.SPPM_CTX_VP_DIFFS)
    let u_time = sampling.radical_inverse_indexed(2, iter as u32 as i64)
    let path_time = film_camera.camera_sample_time(sc + layout.PBRT_SCENE_CAMERA, u_time)
    let max_depth: i32 = mem.load_i32(vctx + layout.SPPM_CTX_MAX_DEPTH)
    let ppi: i64 = mem.load_i64(vctx + layout.SPPM_CTX_PHOTONS_PER_ITER)
    let hash_size: i32 = mem.load_i32(vctx + layout.SPPM_CTX_HASH_SIZE)
    let gbounds: rec.Bounds3f = codec.read_bounds3f(vctx + layout.SPPM_CTX_GRID_BOUNDS)
    let pass_swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(vctx + layout.SPPM_CTX_PASS_SWL)
    let seed: i32 = mem.load_i32(vctx + layout.SPPM_CTX_SEED)
    let accs: usize = mem.load_usize(vctx + layout.SPPM_CTX_ACCS)
    let row_r: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT)
    let row_g: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT + 16)
    let row_b: rec.F32x4 = codec.read_f32x4(vctx + layout.SPPM_CTX_RGB_MAT + 32)
    let lams: rec.F32x4 = pass_swl.lambda
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let hbase: i64 = iter as i64 * ppi
    if lights_2 == 0 {
        return
    }
    var pi: i64 = start
    while !(pi >= end) {
        let hidx: i64 = hbase + pi
        let ul: f32 = sppm_halton_sample(0, hidx, seed)
        let pick: rec.I32F32Result = lights.light_sampler_sample_remapped(shoot_ls, rec.zero_vec3f(), rec.zero_vec3f(), ul, p_l_a)
        let lid: i32 = pick.a
        let p_l: f32 = mem.load_f32(p_l_a)
        let lok0: bool = lid >= 0
        let lok0b: bool = lid < n_lights
        let lok1: bool = p_l > 0.0 as f32
        if (lok0 && lok0b) && lok1 {
            let u0x: f32 = sppm_halton_sample(1, hidx, seed)
            let u0y: f32 = sppm_halton_sample(2, hidx, seed)
            let u1x: f32 = sppm_halton_sample(3, hidx, seed)
            let u1y: f32 = sppm_halton_sample(4, hidx, seed)
            let ul0_0: rec.Vec2f = rec.Vec2f { x: u0x, y: 0.0 }
            let ul0: rec.Vec2f = vec.with_vec2f_1(ul0_0, u0y)
            let ul1_0: rec.Vec2f = rec.Vec2f { x: u1x, y: 0.0 }
            let ul1: rec.Vec2f = vec.with_vec2f_1(ul1_0, u1y)
            let ok_le: i32 = bdpt.light_sample_le(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, ul0, ul1, pick.b, lams, les)
            if ok_le != 0 {
                let le_L: rec.F32x4 = codec.read_f32x4(les)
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
                if (pp_pos && pd_pos) && nlblk {
                    var acos: f32 = 0.0
                    var ro0: rec.Vec3f = rec.zero_vec3f()
                    if le_hn != 0 {
                        let acos_a: f32 = linalg_shims.abs_dot_normal(le_n, le_d)
                        let pe: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POSITION_ERROR)
                        let ro_a: rec.Vec3f = ray_interaction.offset_ray_origin(le_p, pe, le_n, le_d)
                        acos = acos_a
                        ro0 = ro_a
                    } else {
                        acos = 1.0 as f32
                        ro0 = le_p
                    }
                    let vbsc: rec.F32x4 = splat4(acos / ((p_l * le_pp) * le_pd))
                    let beta0: rec.F32x4 = vec.fmul_f32x4(le_L, vbsc)
                    var depth: i32 = 0
                    var hdim: i32 = 5
                    var beta: rec.F32x4 = beta0
                    var ro: rec.Vec3f = ro0
                    var rd: rec.Vec3f = le_d
                    var exit_b_loop: i32 = 0
                    loop {
                        if depth >= max_depth {
                            exit_b_loop = 0
                            break
                        }
                        let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si)
                        if hit == 0 {
                            exit_b_loop = 0
                            break
                        }
                        let si_p: rec.Vec3f = codec.read_vec3f(si)
                        // v4 uses the original ray for this BSDF sample. The transformed
                        // interaction normalizes wo again, changing layered seeds and roulette.
                        let si_wo = linalg_shims.vec3_neg(rd)
                        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
                        var mats: usize = scene_mats
                        let uvd = footprint.at_hit(projection, si, path_time, 0)
                        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
                        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
                        let pm_ok0: bool = mat_id0 >= 0
                        let pm_ok1: bool = mat_id0 < n_mats
                        let pm_ok2: bool = mats != 0
                        if !((pm_ok0 && pm_ok1) && pm_ok2) {
                            exit_b_loop = 0
                            break
                        }
                        let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
                        let mk0: i32 = mem.load_i32(mp0)
                        var mat_id: i32 = 0
                        var mp: usize = 0
                        var mk: i32 = 0
                        if mk0 == 9 {
                            let mid_prm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, textures, si, uvd)
                            let prm_ok0: bool = mid_prm >= 0
                            if !(prm_ok0 && (mid_prm < n_mats)) {
                                exit_b_loop = 0
                                break
                            }
                            let mp_prm: usize = mats + mid_prm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                            let mk_prm: i32 = mem.load_i32(mp_prm)
                            mat_id = mid_prm
                            mp = mp_prm
                            mk = mk_prm
                        } else {
                            mat_id = mat_id0
                            mp = mp0
                            mk = mk0
                        }
                        if mk == 6 {
                            let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
                            let iro: rec.Vec3f = iray.origin
                            ro = iro
                            continue
                        }
                        if depth > 0 {
                            let in_g: i32 = sppm_to_grid(si_p, gbounds, gr_p, gx_a, gy_a, gz_a)
                            if in_g != 0 {
                                let gx: i32 = mem.load_i32(gx_a)
                                let gy: i32 = mem.load_i32(gy_a)
                                let gz: i32 = mem.load_i32(gz_a)
                                let h: i32 = sppm_grid_hash(gx, gy, gz, hash_size)
                                let head: usize = mem.load_usize(grid + h as u32 as i64 as usize * 8)
                                let wi_ph: rec.Vec3f = linalg_shims.vec3_neg(rd)
                                var node: usize = head
                                var exit_node_loop: i32 = 0
                                loop {
                                    if node == 0 {
                                        exit_node_loop = 0
                                        break
                                    }
                                    let next_node: usize = mem.load_usize(node + layout.SPPM_GRID_NODE_NEXT)
                                    let pidx32: i32 = mem.load_i32(node + layout.SPPM_GRID_NODE_PIDX)
                                    let pix: usize = pixels + pidx32 as u32 as i64 as usize * layout.SPPM_PIXEL_SIZE
                                    let rad: f32 = mem.load_f32(pix + layout.SPPM_PIXEL_RADIUS)
                                    let vp_p: rec.Vec3f = codec.read_vec3f(pix + layout.SPPM_PIXEL_VP_P)
                                    let diff: rec.Vec3f = linalg_shims.vec3_sub(vp_p, si_p)
                                    let d2: f32 = linalg_shims.vec3_len_sq(diff)
                                    if d2 <= (rad * rad) {
                                        let vp_wo: rec.Vec3f = codec.read_vec3f(pix + layout.SPPM_PIXEL_VP_WO)
                                        let vp_ns: rec.Vec3f = codec.read_vec3f(pix + layout.SPPM_PIXEL_VP_NS)
                                        let vp_dp: rec.Vec3f = codec.read_vec3f(pix + layout.SPPM_PIXEL_VP_DPDU)
                                        let vp_uv: rec.Vec2f = codec.read_vec2f(pix + layout.SPPM_PIXEL_VP_UV)
                                        let vp_mid: i32 = mem.load_i32(pix + layout.SPPM_PIXEL_VP_MAT_ID)
                                        let vp_beta: rec.F32x4 = codec.read_f32x4(pix + layout.SPPM_PIXEL_VP_BETA)
                                        let vp_tri: i32 = mem.load_i32(pix + layout.SPPM_PIXEL_VP_TRI_IDX)
                                        let vpm_ok0: bool = vp_mid >= 0
                                        var hit_rgb: rec.Vec3f = rec.zero_vec3f()
                                        if vpm_ok0 && (vp_mid < n_mats) {
                                            var vp_mats = scene_mats
                                            if sampler != 0 {
                                                let rho = mem.load_usize(vctx + layout.SPPM_CTX_RHO)
                                                let reflectance = codec.read_f32x4(rho + pidx32 as usize * 16)
                                                vp_mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                                                bxdf.diffuse_spectrum(vp_mats, reflectance)
                                            }
                                            // Evaluate the visible point with the camera's
                                            // original texture filter across photon deposits.
                                            var vp_uvd = rec.zero_texture_diffs()
                                            if stored_diffs != 0 {
                                                vp_uvd = codec.read_texture_diffs(stored_diffs + pidx32 as usize * layout.TEXTURE_DIFFS_SIZE)
                                            }
                                            let f_vp: rec.F32x4 = bxdf.bsdf_f_diff(vp_mats, vp_mid, textures, vp_p, vp_tri, vp_ns, vp_dp, vp_uv, vp_uvd, vp_wo, wi_ph, lams, 0)
                                            let phi0: rec.F32x4 = vec.fmul_f32x4(beta, f_vp)
                                            let pblk: i32 = spectrum.spec_is_black(phi0)
                                            if pblk == 0 {
                                                let rgb: rec.Vec3f = sppm_spec_to_rgb_mat(vec.fmul_f32x4(vp_beta, phi0), row_r, row_g, row_b)
                                                let cr: f32 = rgb.x
                                                let cg: f32 = rgb.y
                                                let cb: f32 = rgb.z
                                                let sr: f32 = cr - cr
                                                let sg: f32 = cg - cg
                                                let sb: f32 = cb - cb
                                                let o0: bool = sr == 0.0 as f32
                                                let o1: bool = sg == 0.0 as f32
                                                let o2: bool = sb == 0.0 as f32
                                                let finite: rec.Vec3f = if (o0 && o1) && o2 { rgb } else { rec.zero_vec3f() }
                                                hit_rgb = finite
                                            } else {
                                                hit_rgb = rec.zero_vec3f()
                                            }
                                        } else {
                                            hit_rgb = rec.zero_vec3f()
                                        }
                                        if log == 0 {
                                            sppm_deposit(accs, pidx32, hit_rgb)
                                        } else {
                                            let used: i32 = mem.load_i32(log)
                                            mem.store_i32(log, used + 1)
                                            if !(used as u32 < 4096 as u32) {
                                                // A replay will supply the deposits. Complete the remaining
                                                // paths to advance this worker's sampler in the same order.
                                                if sampler != 0 {
                                                    mem.store_i32(log, 4097)
                                                    break
                                                }
                                                exit_node_loop = 1
                                                break
                                            }
                                            let entry_ptr: usize = log + layout.SPPM_BLOCK_HITS + used as usize * layout.SPPM_DEPOSIT_SIZE
                                            let event0: rec.SPPMDeposit = rec.SPPMDeposit { pixel: pidx32, value: rec.zero_vec3f() }
                                            let event: rec.SPPMDeposit = vec.with_sppmdeposit_1(event0, hit_rgb)
                                            codec.write_sppmdeposit(entry_ptr, event)
                                        }
                                    }
                                    node = next_node
                                }
                                if exit_node_loop != 0 {
                                    exit_b_loop = 1
                                    break
                                }
                            }
                        }
                        let f17_p: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let hb_p: bool = (f17_p & - 16) != 0
                        if hb_p {
                            materials.apply_bump_map_diff(mats, n_mats, textures, si, uvd)
                        }
                        let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                        let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                        if sampler != 0 {
                            let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                            diffuse.prepare(forced, mats, mat_id, textures, si, uvd, lams, sampler)
                            mats = forced
                            mat_id = 0
                        }
                        let hd1: i32 = hdim + 1
                        let hd2: i32 = hdim + 2
                        let hd3: i32 = hdim + 3
                        let hdim_next: i32 = hdim + 4
                        let uc: f32 = sppm_halton_sample(hdim, hidx, seed)
                        let ux: f32 = sppm_halton_sample(hd1, hidx, seed)
                        let uy: f32 = sppm_halton_sample(hd2, hidx, seed)
                        let ub0: rec.Vec2f = rec.Vec2f { x: ux, y: 0.0 }
                        let ub: rec.Vec2f = vec.with_vec2f_1(ub0, uy)
                        let bs: rec.BSDFSample = bxdf.bsdf_sample_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, ub, lams, 1)
                        let bs_f: rec.F32x4 = bs.f
                        let bs_wi: rec.Vec3f = bs.wi
                        let bs_pdf: f32 = bs.pdf
                        let fl_ok: bool = bs.flags != 0
                        let bp_ok: bool = bs_pdf > 0.0 as f32
                        let bf_blk: i32 = spectrum.spec_is_black(bs_f)
                        let nbf: bool = bf_blk == 0
                        if !((fl_ok && bp_ok) && nbf) {
                            exit_b_loop = 0
                            break
                        }
                        let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                        let cos4_b: rec.F32x4 = splat4(cos_b)
                        let pdf4_b: rec.F32x4 = splat4(bs_pdf)
                        let bnew: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(beta, bs_f), cos4_b), pdf4_b)
                        let mb_old: f32 = spec4_max(beta)
                        let mb_new: f32 = spec4_max(bnew)
                        let old_pos: bool = mb_old > 0.0 as f32
                        if !(old_pos && (mb_new > 0.0 as f32)) {
                            exit_b_loop = 0
                            break
                        }
                        let rat: f32 = mb_new / mb_old
                        var beta_next: rec.F32x4 = rec.zero_f32x4()
                        if rat < 1.0 as f32 {
                            let q: f32 = 1.0 as f32 - rat
                            let urr: f32 = sppm_halton_sample(hd3, hidx, seed)
                            if !(urr >= q) {
                                exit_b_loop = 0
                                break
                            }
                            let omq: f32 = 1.0 as f32 - q
                            if !(omq > 0.0 as f32) {
                                exit_b_loop = 0
                                break
                            }
                            let survival: rec.F32x4 = splat4(omq)
                            let bnew_rr: rec.F32x4 = vec.fdiv_f32x4(bnew, survival)
                            beta_next = bnew_rr
                        } else {
                            beta_next = bnew
                        }
                        let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
                        let nro: rec.Vec3f = nray.origin
                        let nrd: rec.Vec3f = nray.direction
                        let depth1: i32 = depth + 1
                        depth = depth1
                        hdim = hdim_next
                        beta = beta_next
                        ro = nro
                        rd = nrd
                    }
                    if exit_b_loop != 0 {
                        break
                    }
                }
            }
        }
        let pi1: i64 = pi + 1
        pi = pi1
    }
}

// Each task owns a contiguous interval of 64 Halton indices. The batch is
// bounded to 128 blocks (8192 photons); only the last block may be short.
fn sppm_block_count(photons: i64) -> i64 {
    let count: i64 = ffi.umin_i64(((photons - 1) as u64 >> 6 as u64) as i64 + 1, 128)
    return count
}

fn sppm_photon_worker(start: i64, end: i64, tid: i32, batch: usize) {
    let first: i64 = mem.load_i64(batch + layout.SPPM_BATCH_FIRST)
    let logs: usize = mem.load_usize(batch + layout.SPPM_BATCH_LOGS)
    let ctx: usize = mem.load_usize(batch)
    let ppi: i64 = mem.load_i64(ctx + layout.SPPM_CTX_PHOTONS_PER_ITER)
    var i: i64 = start
    while i as u64 < end as u64 {
        let log: usize = logs + i as usize * layout.SPPM_BLOCK_SIZE
        mem.store_i32(log, 0)
        let lo: i64 = first + (i << 6)
        let hi: i64 = ffi.umin_i64(lo + 64, ppi)
        let sampler = sampler_for_worker(ctx, tid)
        if sampler != 0 {
            mem.copy(replay_sampler(ctx, i), sampler, layout.PBRT_SAMPLER_SIZE)
        }
        sppm_trace_block(lo, hi, log, ctx, sampler)
        let next: i64 = i + 1
        i = next
    }
}

fn sppm_shoot_photons(ctx: usize, logs: usize, accs: usize, ppi: i64) {
    let batch: usize = mem.stack(layout.SPPM_BATCH_SIZE, 8)
    if logs == 0 {
        sppm_trace_block(0, ppi, 0, ctx, sampler_for_worker(ctx, 0))
        return
    }
    let basep: usize = batch + layout.SPPM_BATCH_FIRST
    mem.store_usize(batch, ctx)
    mem.store_usize(batch + layout.SPPM_BATCH_LOGS, logs)
    var first: i64 = 0
    loop {
        mem.store_i64(basep, first)
        let count: i64 = sppm_block_count(ppi - first)
        ffi.lml_parallel_for(0, count, 1, mem.function(sppm_photon_worker), batch)
        var i: i64 = 0
        loop {
            let log: usize = logs + i as usize * layout.SPPM_BLOCK_SIZE
            let n: i32 = mem.load_i32(log)
            if n as u32 > 4096 as u32 {
                let lo: i64 = first + (i << 6)
                let hi: i64 = ffi.umin_i64(lo + 64, ppi)
                sppm_trace_block(lo, hi, 0, ctx, replay_sampler(ctx, i))
            } else {
                var j: i32 = 0
                while j as u32 < n as u32 {
                    let hit: rec.SPPMDeposit = codec.read_sppmdeposit(log + layout.SPPM_BLOCK_HITS + j as usize * layout.SPPM_DEPOSIT_SIZE)
                    sppm_deposit(accs, hit.pixel, hit.value)
                    let j1: i32 = j + 1
                    j = j1
                }
            }
            let next: i64 = i + 1
            if !(next as u64 < count as u64) {
                break
            }
            i = next
        }
        let nextbatch: i64 = first + 8192
        if !(nextbatch as u64 < ppi as u64) {
            break
        }
        first = nextbatch
    }
}

fn sppm_bounds_worker(start: i64, end: i64, tid: i32, vctx: usize) {
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let b_red: usize = mem.load_usize(vctx + layout.SPPM_CTX_B_RED)
    let npix: i64 = mem.load_i64(vctx + layout.SPPM_CTX_NPIX)
    let b_chunks: i64 = mem.load_i64(vctx + layout.SPPM_CTX_B_CHUNKS)
    let empty_b: rec.Bounds3f = linalg_shims.bounds3_empty()
    var ci: i64 = start
    while !(ci >= end) {
        let ci1: i64 = ci + 1
        let lo: i64 = (ci * npix) / b_chunks
        let hi: i64 = (ci1 * npix) / b_chunks
        var bi: i64 = lo
        var gbox: rec.Bounds3f = empty_b
        var max_r: f32 = 0.0 as f32
        var any_vp: i32 = 0
        while !(bi >= hi) {
            let bp: usize = pixels + bi as usize * layout.SPPM_PIXEL_SIZE
            let bvp: i32 = mem.load_i32(bp + layout.SPPM_PIXEL_VP_VALID)
            var gbox_n: rec.Bounds3f = rec.zero_bounds3f()
            var max_r_n: f32 = 0.0
            var any_vp_n: i32 = 0
            if bvp != 0 {
                let br: f32 = mem.load_f32(bp + layout.SPPM_PIXEL_RADIUS)
                let bpp: rec.Vec3f = codec.read_vec3f(bp + layout.SPPM_PIXEL_VP_P)
                let brv: rec.Vec3f = linalg_shims.vec3_make(br, br, br)
                let bmn: rec.Vec3f = linalg_shims.vec3_sub(bpp, brv)
                let bmx: rec.Vec3f = linalg_shims.vec3_add(bpp, brv)
                let gb1: rec.Bounds3f = linalg_shims.bounds3_union_pt(gbox, bmn)
                let gb2: rec.Bounds3f = linalg_shims.bounds3_union_pt(gb1, bmx)
                let mr1: f32 = if br > max_r { br } else { max_r }
                gbox_n = gb2
                max_r_n = mr1
                any_vp_n = 1
            } else {
                gbox_n = gbox
                max_r_n = max_r
                any_vp_n = any_vp
            }
            let bi1: i64 = bi + 1
            bi = bi1
            gbox = gbox_n
            max_r = max_r_n
            any_vp = any_vp_n
        }
        let slot: usize = b_red + ci as usize * layout.SPPM_BOUNDS_RED_SIZE
        codec.write_bounds3f(slot + layout.SPPM_BOUNDS_RED_BOUNDS, gbox)
        mem.store_f32(slot + layout.SPPM_BOUNDS_RED_MAXIMUM_RADIUS, max_r)
        mem.store_i32(slot + layout.SPPM_BOUNDS_RED_ANY_HIT, any_vp)
        ci = ci1
    }
}

fn sppm_upd_pixels_worker(start: i64, end: i64, tid: i32, vctx: usize) {
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let accs: usize = mem.load_usize(vctx + layout.SPPM_CTX_ACCS)
    var ui: i64 = start
    while !(ui >= end) {
        let up: usize = pixels + ui as usize * layout.SPPM_PIXEL_SIZE
        let ua: usize = accs + ui as usize * layout.SPPM_PHOTON_ACC_SIZE
        let um_p: usize = ua + layout.SPPM_PHOTON_ACC_COUNT
        let uvp_p: usize = up + layout.SPPM_PIXEL_VP_VALID
        let m: i32 = mem.load_i32(um_p)
        if m > 0 {
            let ur_p: usize = up + layout.SPPM_PIXEL_RADIUS
            let ut_p: usize = up + layout.SPPM_PIXEL_TAU
            let un_p: usize = up + layout.SPPM_PIXEL_N
            let up0: usize = ua + layout.SPPM_PHOTON_ACC_RADIANCE
            let up1: usize = ua + layout.SPPM_PHOTON_ACC_RADIANCE + 4
            let up2: usize = ua + layout.SPPM_PHOTON_ACC_RADIANCE + 8
            let r_old: f32 = mem.load_f32(ur_p)
            let n_old: f32 = mem.load_f32(un_p)
            let tau_old: rec.Vec3f = codec.read_vec3f(ut_p)
            let p0: f32 = mem.load_f32(up0)
            let p1: f32 = mem.load_f32(up1)
            let p2: f32 = mem.load_f32(up2)
            let phi_v: rec.Vec3f = linalg_shims.vec3_make(p0, p1, p2)
            let mf: f32 = m as f32
            let n_new: f32 = n_old + (0.6666667 as f32 * mf)
            let sq_rat: f32 = ffi.sqrt_f32(n_new / (n_old + mf))
            let r_new: f32 = r_old * sq_rat
            let tau_sum: rec.Vec3f = linalg_shims.vec3_add(tau_old, phi_v)
            let r2_new: f32 = r_new * r_new
            let r2_old: f32 = r_old * r_old
            let tx2: f32 = tau_sum.x * r2_new
            let ty2: f32 = tau_sum.y * r2_new
            let tz2: f32 = tau_sum.z * r2_new
            let tx1: f32 = tx2 / r2_old
            let ty1: f32 = ty2 / r2_old
            let tau_new: rec.Vec3f = linalg_shims.vec3_make(tx1, ty1, tz2 / r2_old)
            mem.store_f32(ur_p, r_new)
            mem.store_f32(un_p, n_new)
            codec.write_vec3f(ut_p, tau_new)
            mem.store_i32(um_p, 0)
            mem.store_f32(up0, 0.0 as f32)
            mem.store_f32(up1, 0.0 as f32)
            mem.store_f32(up2, 0.0 as f32)
        }
        mem.store_i32(uvp_p, 0)
        let ui1: i64 = ui + 1
        ui = ui1
    }
}

fn sppm_write_film_worker(start: i64, end: i64, tid: i32, vctx: usize) {
    let pixels: usize = mem.load_usize(vctx + layout.SPPM_CTX_PIXELS)
    let x0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_X0)
    let y0: i32 = mem.load_i32(vctx + layout.SPPM_CTX_Y0)
    let cw: i32 = mem.load_i32(vctx + layout.SPPM_CTX_CW)
    let ppi: i64 = mem.load_i64(vctx + layout.SPPM_CTX_PHOTONS_PER_ITER)
    let x1: i32 = mem.load_i32(vctx + layout.SPPM_CTX_X1)
    let full_w: i32 = mem.load_i32(vctx + layout.SPPM_CTX_FULL_W)
    let full_h: i32 = mem.load_i32(vctx + layout.SPPM_CTX_FULL_H)
    let max_comp: f32 = mem.load_f32(vctx + layout.SPPM_CTX_MAX_COMP)
    let film_pix: usize = mem.load_usize(vctx + layout.SPPM_CTX_FILM_PIX)
    let n_mc: f32 = -max_comp
    let iterations: i32 = mem.load_i32(vctx + layout.SPPM_CTX_ITER)
    let photons: f32 = (iterations as u32 as i64 * ppi) as u64 as f32
    let nf: f32 = iterations as u32 as f32
    let np_pi: f32 = photons * 3.1415927 as f32
    let cw64: i64 = cw as i64
    let fw64: i64 = full_w as i64
    let y_start: i32 = start as i32
    let y_end: i32 = end as i32
    let p_ok: bool = film_pix != 0
    var wy: i32 = y_start
    while !(wy >= y_end) {
        let wrow: i64 = (wy - y0) as i64 * cw64
        let frow: i64 = wy as i64 * fw64
        let h_ok0: bool = wy >= 0
        let hp_ok: bool = (h_ok0 && (wy < full_h)) && p_ok
        var wx: i32 = x0
        while !(wx >= x1) {
            let wpix: usize = pixels + (wrow + (wx - x0) as i64) as usize * layout.SPPM_PIXEL_SIZE
            let wrad: f32 = mem.load_f32(wpix + layout.SPPM_PIXEL_RADIUS)
            let wld: rec.Vec3f = codec.read_vec3f(wpix + layout.SPPM_PIXEL_LD)
            let wtau: rec.Vec3f = codec.read_vec3f(wpix + layout.SPPM_PIXEL_TAU)
            let den: f32 = np_pi * (wrad * wrad)
            let den_pos: bool = den > 0.0 as f32
            let safe_den: f32 = if den_pos { den } else { 1.0 as f32 }
            let r_dir: f32 = wld.x / nf
            let r_ind: f32 = if den_pos { wtau.x / safe_den } else { 0.0 as f32 }
            let r0: f32 = r_dir + r_ind
            let g_dir: f32 = wld.y / nf
            let g_ind: f32 = if den_pos { wtau.y / safe_den } else { 0.0 as f32 }
            let g0: f32 = g_dir + g_ind
            let b_dir: f32 = wld.z / nf
            let b_ind: f32 = if den_pos { wtau.z / safe_den } else { 0.0 as f32 }
            let b0: f32 = b_dir + b_ind
            let r1: f32 = if r0 < max_comp { r0 } else { max_comp }
            let g1: f32 = if g0 < max_comp { g0 } else { max_comp }
            let b1: f32 = if b0 < max_comp { b0 } else { max_comp }
            let rf: f32 = if r1 > n_mc { r1 } else { n_mc }
            let gf: f32 = if g1 > n_mc { g1 } else { n_mc }
            let bf: f32 = if b1 > n_mc { b1 } else { n_mc }
            let w_ok0: bool = wx >= 0
            if (w_ok0 && (wx < full_w)) && hp_ok {
                let v0: rec.F32x4 = rec.F32x4 { x: rf, y: 0.0, z: 0.0, w: 0.0 }
                let v1: rec.F32x4 = vec.with_f32x4_1(v0, gf)
                let v2: rec.F32x4 = vec.with_f32x4_2(v1, bf)
                let v3: rec.F32x4 = vec.with_f32x4_3(v2, 1.0 as f32)
                codec.write_f64x4(film_pix + (frow + wx as i64) as usize * 32, vec.fpext_f32x4_to_f64x4(v3))
            }
            let wx1: i32 = wx + 1
            wx = wx1
        }
        let wy1: i32 = wy + 1
        wy = wy1
    }
}

pub fn render_sppm_film(sc: usize) -> f32 {
    let shoot_ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ctx: usize = mem.stack(layout.SPPM_CTX_SIZE, 16)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let full_w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let full_h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let x0_r: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0_r: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1_r: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1_r: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir_eff: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let ir_v: rec.F32x4 = splat4(ir_eff)
    let max_comp: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let fwb: bool = full_w <= 0
    let fhb: bool = full_h <= 0
    let fpn: bool = film_pix == 0
    if !((fwb || fhb) || fpn) {
        let x0_a: i32 = if x0_r < 0 { 0 } else { x0_r }
        let x0: i32 = if x0_a > full_w { full_w } else { x0_a }
        let x1_a: i32 = if x1_r < 0 { 0 } else { x1_r }
        let x1: i32 = if x1_a > full_w { full_w } else { x1_a }
        let y0_a: i32 = if y0_r < 0 { 0 } else { y0_r }
        let y0: i32 = if y0_a > full_h { full_h } else { y0_a }
        let y1_a: i32 = if y1_r < 0 { 0 } else { y1_r }
        let y1: i32 = if y1_a > full_h { full_h } else { y1_a }
        let cw: i32 = x1 - x0
        let ch: i32 = y1 - y0
        let cw_b: bool = cw <= 0
        if !(cw_b || (ch <= 0)) {
            let npix: i64 = cw as i64 * ch as i64
            let np_b0: bool = npix <= 0
            if !(np_b0 || (npix > 2147483647)) {
                let spp_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
                let md_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
                let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
                let wb: rec.Bounds3f = codec.read_bounds3f(sc + layout.PBRT_SCENE_BVH + layout.PBRT_BVH_WORLD_BOUNDS)
                let kind: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
                let is_sppm: bool = kind == 9
                let permutation_p: usize = if is_sppm { sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED } else { sc + layout.PBRT_SCENE_SEED }
                let seed: i32 = mem.load_i32(permutation_p)
                let ei: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
                let ef: f32 = mem.load_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT)
                let n_iters: i32 = if spp_r > 0 { spp_r } else { 1 }
                let max_depth: i32 = if md_r > 0 { md_r } else { 0 }
                let wmn: rec.Vec3f = wb.lo
                let wmx: rec.Vec3f = wb.hi
                let wb_emp: bool = !(wmn.x <= wmx.x)
                let wdiag: rec.Vec3f = linalg_shims.vec3_sub(wmx, wmn)
                let wdlen0: f32 = linalg_shims.vec3_len(wdiag)
                let wdlen1: f32 = if wb_emp || !((wdlen0 - wdlen0) == 0.0 as f32) { 1.0 as f32 } else { wdlen0 }
                let wdlen: f32 = if wdlen1 > 0.1 as f32 { wdlen1 } else { 0.1 as f32 }
                let r_auto: f32 = wdlen * 0.025 as f32
                let init_rad: f32 = if ef > 0.0 as f32 { ef } else { r_auto }
                let has_ppi: bool = ei > 0
                let ppi: i64 = if has_ppi { ei as i64 } else { npix }
                let pixels: usize = ffi.lml_alloc_zero(npix * layout.SPPM_PIXEL_SIZE as i64)
                if pixels != 0 {
                    let accs: usize = ffi.lml_alloc_zero(npix * layout.SPPM_PHOTON_ACC_SIZE as i64)
                    if accs == 0 {
                        ffi.lml_free(pixels)
                    } else {
                        var ip: i64 = 0
                        loop {
                            let pp_i: usize = pixels + ip as usize * layout.SPPM_PIXEL_SIZE + layout.SPPM_PIXEL_RADIUS
                            mem.store_f32(pp_i, init_rad)
                            let ip1: i64 = ip + 1
                            if !(ip1 < npix) {
                                break
                            }
                            ip = ip1
                        }
                        mem.fill(shoot_ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE as i64 as usize)
                        sampling.halton_lut_init()
                        light_setup.light_sampler_init(shoot_ls, 1, lights_2, n_lights, meshes)
                        let hash_size: i32 = sppm_hash_table_size(npix as i32)
                        let gbytes: i64 = hash_size as u32 as i64 << 3
                        let grid: usize = ffi.lml_alloc_zero(gbytes)
                        if grid == 0 {
                            ffi.lml_free(accs)
                            ffi.lml_free(pixels)
                            light_setup.light_sampler_free(shoot_ls)
                        } else {
                            let nt0: i32 = ffi.lml_parallel_num_threads()
                            let nt: i32 = if nt0 > 0 { nt0 } else { 1 }
                            let nt64: i64 = nt as i64
                            let arenas: usize = ffi.lml_alloc_zero(nt64 * layout.PBRT_ARENA_SIZE as i64)
                            if arenas == 0 {
                                ffi.lml_free(grid)
                                ffi.lml_free(accs)
                                ffi.lml_free(pixels)
                                light_setup.light_sampler_free(shoot_ls)
                            } else {
                                let bounds_bytes = nt64 * layout.SPPM_BOUNDS_RED_SIZE as i64
                                // Stash one sampled BSDF per visible point and the per-worker
                                // camera sampler used by GetBSDF during photon shooting.
                                let force = diffuse.enabled(sc)
                                // The forced diffuse spectrum already contains the
                                // filtered result. Otherwise retain the projection
                                // until the photon pass has evaluated the BSDF.
                                let store_diffs = !force && mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) != 0
                                let diff_bytes = if store_diffs { npix * layout.TEXTURE_DIFFS_SIZE as i64 } else { 0 as i64 }
                                let extra = if force { npix * 16 + (nt64 + 128) * layout.PBRT_SAMPLER_SIZE as i64 } else { 0 as i64 }
                                let b_red = ffi.lml_alloc_zero(bounds_bytes + extra + diff_bytes)
                                if b_red != 0 {
                                    var ia: i32 = 0
                                    loop {
                                        ffi.lml_arena_init(arenas + ia as i64 as usize * layout.PBRT_ARENA_SIZE, 65536)
                                        let ia1: i32 = ia + 1
                                        if !(ia1 < nt) {
                                            break
                                        }
                                        ia = ia1
                                    }
                                    let blocks_value: i64 = sppm_block_count(ppi)
                                    let many: bool = blocks_value as u64 > 1 as u64
                                    var logs: usize = 0
                                    if (nt as u32 > 1 as u32) && many {
                                        let buffer: usize = ffi.lml_alloc((blocks_value as usize * layout.SPPM_BLOCK_SIZE) as i64)
                                        logs = buffer
                                    } else {
                                        logs = 0
                                    }
                                    let np_div: i64 = npix / 4096
                                    let bc0: i64 = if np_div > 0 { np_div } else { 1 }
                                    let b_chunks: i64 = if bc0 < nt64 { bc0 } else { nt64 }
                                    let c10: usize = ctx + layout.SPPM_CTX_ITER
                                    let c14: usize = ctx + layout.SPPM_CTX_GRID_BOUNDS
                                    let c15_0: usize = ctx + layout.SPPM_CTX_GRID_RES
                                    let c15_1: usize = ctx + layout.SPPM_CTX_GRID_RES + 4
                                    let c15_2: usize = ctx + layout.SPPM_CTX_GRID_RES + 8
                                    let c16: usize = ctx + layout.SPPM_CTX_PASS_SWL
                                    let c22_0: usize = ctx + layout.SPPM_CTX_RGB_MAT
                                    let c22_1: usize = ctx + layout.SPPM_CTX_RGB_MAT + 16
                                    let c22_2: usize = ctx + layout.SPPM_CTX_RGB_MAT + 32
                                    mem.store_usize(ctx + layout.SPPM_CTX_SC, sc)
                                    mem.store_usize(ctx + layout.SPPM_CTX_PIXELS, pixels)
                                    mem.store_usize(ctx + layout.SPPM_CTX_SHOOT_LS, shoot_ls)
                                    mem.store_usize(ctx + layout.SPPM_CTX_GRID, grid)
                                    mem.store_usize(ctx + layout.SPPM_CTX_ARENAS, arenas)
                                    mem.store_i32(ctx + layout.SPPM_CTX_N_ARENAS, nt)
                                    footprint.init(sc, ctx + layout.SPPM_CTX_PROJECTION)
                                    let stored_diffs = if store_diffs { b_red + bounds_bytes as usize } else { 0 as usize }
                                    mem.store_usize(ctx + layout.SPPM_CTX_VP_DIFFS, stored_diffs)
                                    mem.store_usize(ctx + layout.SPPM_CTX_RHO, 0)
                                    mem.store_usize(ctx + layout.SPPM_CTX_SAMPLERS, 0)
                                    mem.store_usize(ctx + layout.SPPM_CTX_REPLAY, 0)
                                    if force {
                                        let rho = b_red + bounds_bytes as usize
                                        let slots = rho + npix as usize * 16
                                        let replay = slots + nt as usize * layout.PBRT_SAMPLER_SIZE
                                        mem.store_usize(ctx + layout.SPPM_CTX_RHO, rho)
                                        mem.store_usize(ctx + layout.SPPM_CTX_SAMPLERS, slots)
                                        mem.store_usize(ctx + layout.SPPM_CTX_REPLAY, replay)
                                        let sk = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
                                        let spp = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
                                        let sampler_seed = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
                                        var worker: i32 = 0
                                        while worker < nt {
                                            let slot = slots + worker as usize * layout.PBRT_SAMPLER_SIZE
                                            scene.scene_init_sampler(sc, slot, sk, spp, sampler_seed)
                                            film_camera.sampler_set_resolution(slot, full_w, full_h)
                                            film_camera.sampler_start_pixel(slot, 0, 0, 0, 0)
                                            worker = worker + 1
                                        }
                                    }
                                    mem.store_i32(ctx + layout.SPPM_CTX_X0, x0)
                                    mem.store_i32(ctx + layout.SPPM_CTX_Y0, y0)
                                    mem.store_i32(ctx + layout.SPPM_CTX_CW, cw)
                                    mem.store_i32(ctx + layout.SPPM_CTX_CH, ch)
                                    mem.store_i32(ctx + layout.SPPM_CTX_MAX_DEPTH, max_depth)
                                    mem.store_i64(ctx + layout.SPPM_CTX_PHOTONS_PER_ITER, ppi)
                                    mem.store_i32(ctx + layout.SPPM_CTX_HASH_SIZE, hash_size)
                                    mem.store_i32(ctx + layout.SPPM_CTX_SEED, seed)
                                    mem.store_usize(ctx + layout.SPPM_CTX_ACCS, accs)
                                    mem.store_usize(ctx + layout.SPPM_CTX_B_RED, b_red)
                                    mem.store_i64(ctx + layout.SPPM_CTX_NPIX, npix)
                                    mem.store_i64(ctx + layout.SPPM_CTX_B_CHUNKS, b_chunks)
                                    mem.store_i32(ctx + layout.SPPM_CTX_X1, x1)
                                    mem.store_i32(ctx + layout.SPPM_CTX_FULL_W, full_w)
                                    mem.store_i32(ctx + layout.SPPM_CTX_FULL_H, full_h)
                                    mem.store_f32(ctx + layout.SPPM_CTX_MAX_COMP, max_comp)
                                    mem.store_usize(ctx + layout.SPPM_CTX_FILM_PIX, film_pix)
                                    var iter: i32 = 0
                                    while !(iter >= n_iters) {
                                        mem.store_i32(c10, iter)
                                        let sampled_lam: f32 = sampling.radical_inverse_indexed(1, iter as u32 as i64)
                                        let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                                        let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                                        let pass_swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
                                        codec.write_sampled_wavelengths(c16, pass_swl)
                                        let rgb_e0: rec.Vec3f = film_camera.film_spectrum_to_sensor_rgb(film, rec.F32x4 { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, pass_swl)
                                        let rgb_e1: rec.Vec3f = film_camera.film_spectrum_to_sensor_rgb(film, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, pass_swl)
                                        let rgb_e2: rec.Vec3f = film_camera.film_spectrum_to_sensor_rgb(film, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32, w: 0.0 as f32 }, pass_swl)
                                        let rgb_e3: rec.Vec3f = film_camera.film_spectrum_to_sensor_rgb(film, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 }, pass_swl)
                                        let rr_0: rec.F32x4 = rec.F32x4 { x: rgb_e0.x, y: 0.0, z: 0.0, w: 0.0 }
                                        let rr_1: rec.F32x4 = vec.with_f32x4_1(rr_0, rgb_e1.x)
                                        let rr_2: rec.F32x4 = vec.with_f32x4_2(rr_1, rgb_e2.x)
                                        let rr_3: rec.F32x4 = vec.with_f32x4_3(rr_2, rgb_e3.x)
                                        let rg_0: rec.F32x4 = rec.F32x4 { x: rgb_e0.y, y: 0.0, z: 0.0, w: 0.0 }
                                        let rg_1: rec.F32x4 = vec.with_f32x4_1(rg_0, rgb_e1.y)
                                        let rg_2: rec.F32x4 = vec.with_f32x4_2(rg_1, rgb_e2.y)
                                        let rg_3: rec.F32x4 = vec.with_f32x4_3(rg_2, rgb_e3.y)
                                        let rb_0: rec.F32x4 = rec.F32x4 { x: rgb_e0.z, y: 0.0, z: 0.0, w: 0.0 }
                                        let rb_1: rec.F32x4 = vec.with_f32x4_1(rb_0, rgb_e1.z)
                                        let rb_2: rec.F32x4 = vec.with_f32x4_2(rb_1, rgb_e2.z)
                                        let rb_3: rec.F32x4 = vec.with_f32x4_3(rb_2, rgb_e3.z)
                                        let rr_s: rec.F32x4 = vec.fmul_f32x4(rr_3, ir_v)
                                        let rg_s: rec.F32x4 = vec.fmul_f32x4(rg_3, ir_v)
                                        let rb_s: rec.F32x4 = vec.fmul_f32x4(rb_3, ir_v)
                                        codec.write_f32x4(c22_0, rr_s)
                                        codec.write_f32x4(c22_1, rg_s)
                                        codec.write_f32x4(c22_2, rb_s)
                                        ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(sppm_camera_worker), ctx)
                                        ffi.lml_parallel_for(0, b_chunks, 1, mem.function(sppm_bounds_worker), ctx)
                                        let empty_b: rec.Bounds3f = linalg_shims.bounds3_empty()
                                        var ci: i64 = 0
                                        var gbox: rec.Bounds3f = empty_b
                                        var max_r: f32 = 0.0 as f32
                                        var any_vp: i32 = 0
                                        while !(ci >= b_chunks) {
                                            let rslot: usize = b_red + ci as usize * layout.SPPM_BOUNDS_RED_SIZE
                                            let rany: i32 = mem.load_i32(rslot + layout.SPPM_BOUNDS_RED_ANY_HIT)
                                            var gbox_n: rec.Bounds3f = rec.zero_bounds3f()
                                            var max_r_n: f32 = 0.0
                                            var any_vp_n: i32 = 0
                                            if rany != 0 {
                                                let rbox: rec.Bounds3f = codec.read_bounds3f(rslot + layout.SPPM_BOUNDS_RED_BOUNDS)
                                                let rmr: f32 = mem.load_f32(rslot + layout.SPPM_BOUNDS_RED_MAXIMUM_RADIUS)
                                                let gb1: rec.Bounds3f = linalg_shims.bounds3_union_pt(gbox, rbox.lo)
                                                let gb2: rec.Bounds3f = linalg_shims.bounds3_union_pt(gb1, rbox.hi)
                                                let mr1: f32 = if rmr > max_r { rmr } else { max_r }
                                                gbox_n = gb2
                                                max_r_n = mr1
                                                any_vp_n = 1
                                            } else {
                                                gbox_n = gbox
                                                max_r_n = max_r
                                                any_vp_n = any_vp
                                            }
                                            let ci1: i64 = ci + 1
                                            ci = ci1
                                            gbox = gbox_n
                                            max_r = max_r_n
                                            any_vp = any_vp_n
                                        }
                                        let has_any: bool = any_vp != 0
                                        let has_lt: bool = n_lights > 0
                                        let mr_pos: bool = max_r > 0.0 as f32
                                        if (has_any && has_lt) && mr_pos {
                                            mem.fill(grid, 0, gbytes as usize)
                                            codec.write_bounds3f(c14, gbox)
                                            let gdi: rec.Vec3f = linalg_shims.vec3_sub(gbox.hi, gbox.lo)
                                            let gx_d: f32 = gdi.x
                                            let gy_d: f32 = gdi.y
                                            let gz_d: f32 = gdi.z
                                            let md01: f32 = if gx_d > gy_d { gx_d } else { gy_d }
                                            let max_d: f32 = if md01 > gz_d { md01 } else { gz_d }
                                            var rxi: i32 = 0
                                            var ryi: i32 = 0
                                            var rzi: i32 = 0
                                            if max_d > 0.0 as f32 {
                                                let bgr: i32 = sppm_safe_clamp_i32(max_d / max_r, 1, 2147483647)
                                                let bgrf: f32 = bgr as f32
                                                let rx0: f32 = bgrf * gx_d
                                                let ry0: f32 = bgrf * gy_d
                                                let rz0: f32 = bgrf * gz_d
                                                let rx1: f32 = rx0 / max_d
                                                let ry1: f32 = ry0 / max_d
                                                let rz1: f32 = rz0 / max_d
                                                let rxi_c: i32 = sppm_safe_clamp_i32(rx1, 1, 2147483647)
                                                let ryi_c: i32 = sppm_safe_clamp_i32(ry1, 1, 2147483647)
                                                let rzi_c: i32 = sppm_safe_clamp_i32(rz1, 1, 2147483647)
                                                rxi = rxi_c
                                                ryi = ryi_c
                                                rzi = rzi_c
                                            } else {
                                                rxi = 1
                                                ryi = 1
                                                rzi = 1
                                            }
                                            mem.store_i32(c15_0, rxi)
                                            mem.store_i32(c15_1, ryi)
                                            mem.store_i32(c15_2, rzi)
                                            ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(sppm_grid_insert_worker), ctx)
                                            sppm_shoot_photons(ctx, logs, accs, ppi)
                                            var ra: i32 = 0
                                            loop {
                                                ffi.lml_arena_reset(arenas + ra as i64 as usize * layout.PBRT_ARENA_SIZE)
                                                let ra1: i32 = ra + 1
                                                if !(ra1 < nt) {
                                                    break
                                                }
                                                ra = ra1
                                            }
                                        }
                                        ffi.lml_parallel_for(0, npix, 4096, mem.function(sppm_upd_pixels_worker), ctx)
                                        let iter1: i32 = iter + 1
                                        iter = iter1
                                    }
                                    mem.store_i32(c10, n_iters)
                                    ffi.lml_parallel_for(y0 as i64, y1 as i64, 16, mem.function(sppm_write_film_worker), ctx)
                                    var fa: i32 = 0
                                    loop {
                                        ffi.lml_arena_free(arenas + fa as i64 as usize * layout.PBRT_ARENA_SIZE)
                                        let fa1: i32 = fa + 1
                                        if !(fa1 < nt) {
                                            break
                                        }
                                        fa = fa1
                                    }
                                    ffi.lml_free(logs)
                                    ffi.lml_free(b_red)
                                    ffi.lml_free(arenas)
                                    ffi.lml_free(grid)
                                    ffi.lml_free(accs)
                                    ffi.lml_free(pixels)
                                    light_setup.light_sampler_free(shoot_ls)
                                    let t1: i64 = ffi.lml_time_monotonic_ns()
                                    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
                                    image.exr_set_default_render_time_sec(sec)
                                    return sec
                                }
                                ffi.lml_free(arenas)
                                ffi.lml_free(grid)
                                ffi.lml_free(accs)
                                ffi.lml_free(pixels)
                                light_setup.light_sampler_free(shoot_ls)
                            }
                        }
                    }
                }
            }
        }
    }
    let te: i64 = ffi.lml_time_monotonic_ns()
    let sece: f32 = ((te - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sece)
    return sece
}

pub fn render_sppm(sc: usize, out_override: usize) -> i32 {
    render_sppm_film(sc)
    let wok: i32 = scene.scene_write_sppm(sc, out_override)
    return wok
}
